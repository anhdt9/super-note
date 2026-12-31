import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'note_store.dart';
import 'retry.dart';

/// Nơi giữ bản sao trên máy, riêng cho từng tài khoản.
abstract interface class SnapshotStorage {
  Future<String?> read();
  Future<void> write(String data);
  Future<void> clear();
}

/// Những gì đã đổi trên kho gốc kể từ một mốc.
class RemoteChanges {
  const RemoteChanges(
      {this.channels = const [],
      this.items = const [],
      this.removed = const {},
      required this.token,
      required this.done});
  final List<Channel> channels;
  final List<Item> items;

  /// id của kênh hoặc mục đã vào thùng rác.
  final Set<String> removed;
  final String token;

  /// false: còn trang tiếp theo, hỏi lại bằng [token].
  final bool done;
}

/// Mốc đã quá cũ, phải đọc lại từ đầu.
class ChangesExpired implements Exception {
  const ChangesExpired();
}

/// Kho gốc biết kể lại những gì đã đổi.
abstract interface class SyncSource implements NoteStore {
  Future<String> changesToken();
  Future<RemoteChanges> changes(String token);
}

/// Giữ bản sao danh sách kênh và mục (không gồm nội dung file) trên máy.
///
/// Đọc thì lấy từ bản sao nên hiện ngay, kể cả khi mất mạng. Ghi thì gửi thẳng
/// lên kho gốc rồi mới chép kết quả về. Khi chưa có bản sao đầy đủ thì mọi việc
/// đọc vẫn đi thẳng lên kho gốc.
class CachedStore implements LiveStore {
  CachedStore(this.remote, this._storage, {DateTime Function()? now})
      : _now = now ?? DateTime.now {
    _loading = _load();
  }

  final SyncSource remote;
  final SnapshotStorage _storage;
  final DateTime Function() _now;

  static const _version = 1;
  static const _prefix = 'm:';

  /// Đọc lại toàn bộ theo chu kỳ, phòng khi có thay đổi bị sót.
  static const _fullEvery = Duration(days: 7);

  final _channels = <String, Channel>{};
  final _items = <String, Item>{};

  /// Kênh đang ở thùng rác; mục bên trong vẫn giữ để khôi phục được ngay.
  final _gone = <String>{};
  String? _token;
  DateTime? _fullAt;
  bool _ready = false;
  int _generation = 0;
  late Future<void> _loading;
  Future<void>? _syncing;
  Timer? _saving;

  /// Danh sách đã sắp xếp theo kênh (null là mọi kênh), dựng lại khi có đổi.
  final _sorted = <String?, List<Item>>{};

  /// Kết quả ghi gần đây, để dữ liệu đọc về muộn không đè lên. null là đã xóa.
  final _written = <String, (DateTime, Object?)>{};

  final _changed = StreamController<Set<String>>.broadcast();

  @override
  Stream<Set<String>> get changed => _changed.stream;

  /// Đã có bản sao đầy đủ trên máy.
  bool get ready => _ready;

  Future<void> _load() async {
    final generation = _generation;
    try {
      final data = await _storage.read();
      if (data == null || generation != _generation) return;
      final json = jsonDecode(data) as Map<String, dynamic>;
      if (json['v'] != _version) return;
      final channels = [
        for (final c in json['channels'] as List)
          Channel.fromJson(c as Map<String, dynamic>)
      ];
      final items = [
        for (final i in json['items'] as List)
          Item.fromJson(i as Map<String, dynamic>)
      ];
      _channels.addAll({for (final c in channels) c.id: c});
      _items.addAll({for (final i in items) i.id: i});
      _gone.addAll((json['gone'] as List).cast<String>());
      _token = json['token'] as String?;
      _fullAt = DateTime.fromMillisecondsSinceEpoch(json['fullAt'] as int);
      _ready = _token != null;
    } catch (e) {
      // Bản sao hỏng thì bỏ, đọc lại từ kho gốc.
      debugPrint('Không đọc được bản sao trên máy: $e');
      _channels.clear();
      _items.clear();
      _gone.clear();
    }
  }

  static String _encode(Map<String, Object?> data) => jsonEncode({
        ...data,
        'channels': [
          for (final c in data['channels']! as List<Channel>) c.toJson()
        ],
        'items': [for (final i in data['items']! as List<Item>) i.toJson()],
      });

  void _save() {
    if (!_ready) return;
    _saving?.cancel();
    _saving = Timer(const Duration(seconds: 2), flush);
  }

  /// Ghi bản sao xuống máy ngay.
  Future<void> flush() async {
    _saving?.cancel();
    if (!_ready) return;
    final generation = _generation;
    try {
      final data = await compute(_encode, {
        'v': _version,
        'token': _token,
        'fullAt': _fullAt!.millisecondsSinceEpoch,
        'gone': _gone.toList(),
        'channels': _channels.values.toList(),
        'items': _items.values.toList(),
      });
      if (generation != _generation) return;
      await _storage.write(data);
      if (generation != _generation) await _storage.clear();
    } catch (e) {
      debugPrint('Không ghi được bản sao trên máy: $e');
    }
  }

  /// Xóa bản sao khi đăng xuất.
  Future<void> wipe() async {
    _generation++;
    _saving?.cancel();
    _ready = false;
    _token = null;
    _channels.clear();
    _items.clear();
    _gone.clear();
    _written.clear();
    _sorted.clear();
    await _storage.clear();
  }

  // ---- Đồng bộ ----

  @override
  Future<void> sync() =>
      _syncing ??= _sync().whenComplete(() {
        _syncing = null;
      });

  Future<void> _sync() async {
    await _loading;
    final generation = _generation;
    final now = _now();
    _written.removeWhere(
        (_, w) => now.difference(w.$1) > const Duration(minutes: 5));
    final fullAt = _fullAt;
    var token = _token;
    if (token == null ||
        fullAt == null ||
        now.difference(fullAt) > _fullEvery) {
      return _full(generation);
    }
    final ids = <String>{};
    try {
      for (;;) {
        final page = await remote.changes(token!);
        if (generation != _generation) return;
        ids.addAll(await _apply(page, now));
        if (generation != _generation) return;
        _token = token = page.token;
        if (page.done) break;
      }
    } on ChangesExpired {
      return _full(generation);
    } finally {
      if (ids.isNotEmpty && generation == _generation) {
        _save();
        _emit(ids);
      }
    }
  }

  void _emit(Set<String> ids) {
    if (!_changed.isClosed) _changed.add(ids);
  }

  Future<List<Item>> _all([String? channelId]) async {
    final result = <Item>[];
    String? token;
    do {
      final page = await remote.items(
          channelId: channelId, pageToken: token, limit: 1000);
      result.addAll(page.items);
      token = page.nextToken;
    } while (token != null);
    return result;
  }

  Future<void> _full(int generation) async {
    // Lấy mốc trước khi đọc: thay đổi xảy ra trong lúc đọc sẽ tới ở lần sau.
    final token = await remote.changesToken();
    final channels = await remote.channels();
    final items = await _all();
    if (generation != _generation) return;
    final before = {..._channels, ..._items};
    _channels
      ..clear()
      ..addAll({for (final c in channels) c.id: c});
    _items
      ..clear()
      ..addAll({for (final i in items) i.id: i});
    _gone.clear();
    // Danh sách của Drive có thể chưa kịp thấy những gì vừa ghi.
    for (final MapEntry(key: id, value: (_, value)) in _written.entries) {
      switch (value) {
        case final Item item:
          _items[id] = item;
        case final Channel channel:
          _channels[id] = channel;
        case _:
          _items.remove(id);
          if (_channels.containsKey(id)) _gone.add(id);
      }
    }
    _sorted.clear();
    _token = token;
    _fullAt = _now();
    _ready = true;
    _save();
    final after = {..._channels, ..._items};
    _emit({
      for (final id in {...before.keys, ...after.keys})
        if (!_same(before[id], after[id])) id
    });
  }

  static bool _same(Object? a, Object? b) => switch ((a, b)) {
        (final Item a, final Item b) => a.sameAs(b),
        (final Channel a, final Channel b) => a.sameAs(b),
        _ => a == null && b == null,
      };

  /// Trả về id của những gì thật sự khác đi.
  Future<Set<String>> _apply(RemoteChanges page, DateTime since) async {
    final ids = <String>{};
    // Vừa ghi sau khi lượt này bắt đầu: bản đọc về có thể cũ hơn.
    bool skip(String id) => !(_written[id]?.$1.isBefore(since) ?? true);
    for (final id in page.removed) {
      if (skip(id)) continue;
      if (_channels.containsKey(id)) {
        if (_gone.add(id)) ids.add(id);
      } else if (_items.containsKey(id)) {
        _remove(id);
        ids.add(id);
      }
    }
    final filled = {for (final i in page.items) i.channelId};
    final reread = <String>[];
    for (final channel in page.channels) {
      if (skip(channel.id)) continue;
      final known = _channels[channel.id];
      final back = _gone.remove(channel.id);
      // Kênh được khôi phục: không chắc từng mục bên trong cũng được báo lại.
      if (back || known == null && !filled.contains(channel.id)) {
        reread.add(channel.id);
      }
      if (!back && _same(known, channel)) continue;
      _channels[channel.id] = channel;
      ids.add(channel.id);
    }
    for (final item in page.items) {
      if (skip(item.id)) continue;
      if (!_same(_items[item.id], item)) ids.add(item.id);
      _put(item);
    }
    for (final id in reread) {
      ids.addAll(await _reread(id));
    }
    if (ids.isNotEmpty) _sorted.remove(null);
    return ids;
  }

  Future<Set<String>> _reread(String channelId) async {
    final generation = _generation;
    final found = await _all(channelId);
    if (generation != _generation) return const {};
    final ids = <String>{};
    for (final item in found) {
      if (_same(_items[item.id], item)) continue;
      _put(item);
      ids.add(item.id);
    }
    return ids;
  }

  // ---- Bản sao ----

  void _put(Item item) {
    final old = _items[item.id];
    _items[item.id] = item;
    _sorted
      ..remove(null)
      ..remove(item.channelId)
      ..remove(old?.channelId);
  }

  void _remove(String id) {
    final old = _items.remove(id);
    _sorted
      ..remove(null)
      ..remove(old?.channelId);
  }

  T _wrote<T extends Object>(T value) {
    final id = value is Item ? value.id : (value as Channel).id;
    _written[id] = (_now(), value);
    value is Item ? _put(value) : _channels[id] = value as Channel;
    _save();
    return value;
  }

  bool _hidden(String? channelId) =>
      channelId != null &&
      (_gone.contains(channelId) || _hidden(_channels[channelId]?.parentId));

  static int _newestFirst(Item a, Item b) {
    final byTime = b.createdAt.compareTo(a.createdAt);
    return byTime != 0 ? byTime : b.id.compareTo(a.id);
  }

  List<Item> _list(String? channelId) {
    final known = _sorted[channelId];
    if (known != null) return known;
    if (channelId == null) {
      return _sorted[null] = [
        for (final i in _items.values)
          if (_channels.containsKey(i.channelId)) i
      ]..sort(_newestFirst);
    }
    // Chia cho mọi kênh trong một lượt, vì thường sẽ hỏi hết các kênh.
    final groups = <String, List<Item>>{};
    for (final i in _items.values) {
      if (!_sorted.containsKey(i.channelId)) {
        (groups[i.channelId] ??= []).add(i);
      }
    }
    for (final group in groups.values) {
      group.sort(_newestFirst);
    }
    _sorted.addAll(groups);
    return _sorted[channelId] ??= [];
  }

  // ---- Đọc ----

  @override
  Future<List<Channel>> channels() async {
    await _loading;
    if (!_ready) return remote.channels();
    return [
      for (final c in _channels.values)
        if (!_hidden(c.id))
          c.parentId == null || _channels.containsKey(c.parentId)
              ? c
              : c.withParent(null)
    ];
  }

  @override
  Future<ItemPage> items({
    String? channelId,
    String query = '',
    Set<ItemKind> kinds = const {},
    String? tag,
    bool pinnedOnly = false,
    String? pageToken,
    DateTime? before,
    int limit = 50,
  }) async {
    await _loading;
    Future<ItemPage> ask() => remote.items(
        channelId: channelId,
        query: query,
        kinds: kinds,
        tag: tag,
        pinnedOnly: pinnedOnly,
        pageToken: pageToken,
        before: before,
        limit: limit);
    if (!_ready || pageToken != null && !pageToken.startsWith(_prefix)) {
      return ask();
    }
    final text = query.trim().toLowerCase();
    if (text.isNotEmpty && pageToken == null) {
      // Drive tìm được cả chữ bên trong tệp; mất mạng thì tìm trên bản sao.
      try {
        return await ask();
      } catch (e) {
        if (!isTemporaryError(e)) rethrow;
      }
    }
    var wanted = (Item i) => true;
    if (pageToken != null) {
      final parts = pageToken.split(':');
      final at = int.parse(parts[1]);
      final id = parts.sublist(2).join(':');
      wanted = (i) {
        final t = i.createdAt.microsecondsSinceEpoch;
        return t < at || t == at && i.id.compareTo(id) < 0;
      };
    }
    final page = <Item>[];
    var more = false;
    for (final i in _list(channelId)) {
      if (!wanted(i) ||
          before != null && i.createdAt.isAfter(before) ||
          kinds.isNotEmpty && !kinds.contains(i.kind) ||
          tag != null && !i.tags.contains(tag) ||
          pinnedOnly && !i.pinned ||
          text.isNotEmpty &&
              !'${i.name}\n${i.text}'.toLowerCase().contains(text) ||
          _hidden(i.channelId)) {
        continue;
      }
      if (page.length == limit) {
        more = true;
        break;
      }
      page.add(i);
    }
    final last = page.lastOrNull;
    return ItemPage(
        page,
        more && last != null
            ? '$_prefix${last.createdAt.microsecondsSinceEpoch}:${last.id}'
            : null);
  }

  @override
  Future<Item?> item(String id, {bool fresh = false}) async {
    await _loading;
    final known = _items[id];
    if (_ready && !fresh && known != null) {
      return _hidden(known.channelId) ? null : known;
    }
    final found = await remote.item(id, fresh: fresh);
    if (found == null) {
      _remove(id);
    } else if (_ready && !_same(known, found)) {
      _put(found);
    }
    return found;
  }

  @override
  Future<Item?> findImported(String channelId, String importId) async {
    await _loading;
    return (_ready
            ? _list(channelId)
                .where((i) => i.importId == importId)
                .firstOrNull
            : null) ??
        await remote.findImported(channelId, importId);
  }

  // ---- Ghi ----

  @override
  Future<Channel> createChannel(String name, String emoji,
          {String? importId, String? parentId, bool topics = false}) async =>
      _wrote(await remote.createChannel(name, emoji,
          importId: importId, parentId: parentId, topics: topics));

  @override
  Future<Channel> updateChannel(Channel channel) async =>
      _wrote(await remote.updateChannel(channel));

  @override
  Future<void> deleteChannel(String id) => delete(id);

  @override
  Future<Item> addNote(String channelId, String text,
          {String? replyTo,
          DateTime? createdAt,
          String? importId,
          bool pinned = false}) async =>
      _wrote(await remote.addNote(channelId, text,
          replyTo: replyTo,
          createdAt: createdAt,
          importId: importId,
          pinned: pinned));

  @override
  Future<Item> upload(
    String channelId,
    UploadSource source, {
    String caption = '',
    String? replyTo,
    String? albumId,
    DateTime? createdAt,
    String? importId,
    bool pinned = false,
    void Function(int sent)? onProgress,
    bool Function()? isCancelled,
  }) async =>
      _wrote(await remote.upload(channelId, source,
          caption: caption,
          replyTo: replyTo,
          albumId: albumId,
          createdAt: createdAt,
          importId: importId,
          pinned: pinned,
          onProgress: onProgress,
          isCancelled: isCancelled));

  @override
  Future<Item> editText(Item item, String text) async =>
      _wrote(await remote.editText(item, text));
  @override
  Future<Item> rename(Item item, String name) async =>
      _wrote(await remote.rename(item, name));
  @override
  Future<Item> move(Item item, String channelId) async =>
      _wrote(await remote.move(item, channelId));
  @override
  Future<Item> setPinned(Item item, bool pinned) async =>
      _wrote(await remote.setPinned(item, pinned));
  @override
  Future<Item> setTags(Item item, Set<String> tags) async =>
      _wrote(await remote.setTags(item, tags));
  @override
  Future<Item> setReplyTo(Item item, String? replyTo) async =>
      _wrote(await remote.setReplyTo(item, replyTo));
  @override
  Future<Item> copyTo(Item item, String channelId, {String? albumId}) async =>
      _wrote(await remote.copyTo(item, channelId, albumId: albumId));

  @override
  Future<void> delete(String id) async {
    await remote.delete(id);
    _written[id] = (_now(), null);
    _channels.containsKey(id) ? _gone.add(id) : _remove(id);
    _sorted.remove(null);
    _save();
  }

  @override
  Future<void> restore(String id) async {
    await remote.restore(id);
    _written.remove(id);
    if (_channels.containsKey(id)) {
      _gone.remove(id);
      _sorted.remove(null);
      _save();
    } else if (await remote.item(id, fresh: true) case final item?) {
      _wrote(item);
    }
  }

  @override
  Future<Uint8List?> thumbnail(Item item) => remote.thumbnail(item);
  @override
  Future<Stream<List<int>>> download(Item item) => remote.download(item);
  @override
  Future<({String url, Map<String, String> headers})?> streamSource(
          Item item) =>
      remote.streamSource(item);
  @override
  Future<({int used, int? total})> storage() => remote.storage();
}
