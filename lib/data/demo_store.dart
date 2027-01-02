import 'dart:convert';
import 'dart:typed_data';

import 'models.dart';
import 'note_store.dart';

/// Dữ liệu chỉ nằm trong bộ nhớ, để dùng thử giao diện và chạy test.
class DemoStore implements NoteStore {
  DemoStore({bool seed = true}) {
    if (!seed) return;
    final work = _channel('Công việc', '💼');
    final home = _channel('Gia đình', '🏠');
    _channel('Hóa đơn', '🧾');
    final now = DateTime.now();
    void note(String channel, String text, Duration ago) => _put(
        channel, noteTitle(text), utf8.encode(text), 'text/plain', text,
        kind: ItemKind.fromText(text), at: now.subtract(ago));
    note(work, '**Họp nhóm** lúc 9h sáng thứ Hai\n- [x] Chốt kế hoạch quý\n- [ ] Phân công việc',
        const Duration(days: 1, hours: 3));
    note(work, 'Tài liệu tham khảo: https://developers.google.com/drive',
        const Duration(hours: 5));
    _put(work, 'Bao-cao-thang-12.pdf', List.filled(2400000, 0),
        'application/pdf', 'Bản cuối, đã duyệt',
        at: now.subtract(const Duration(hours: 1)));
    for (final (i, color) in [0x4F9DDE, 0xE9A23B, 0x6BBF6A].indexed) {
      _put(home, 'Anh mau ${i + 1}.bmp', _bitmap(color), 'image/bmp',
          i == 0 ? 'Chuyến đi cuối tuần' : '',
          at: now.subtract(Duration(hours: 2, seconds: -i)), albumId: 'mau');
    }
    note(home, 'Mua sữa, trứng, rau cải', const Duration(minutes: 40));
    final diary = _channel('Nhật ký', '📔', topics: true);
    final trip = _channel('Đà Lạt 2027', '🏕️', parentId: diary);
    final books = _channel('Sách đang đọc', '📚', parentId: diary);
    note(trip, 'Đặt phòng trước **15/1**', const Duration(days: 2));
    note(trip, 'Danh sách đồ mang theo:\n- [x] Áo ấm\n- [ ] Sạc dự phòng',
        const Duration(minutes: 90));
    note(books, 'Đọc tới chương 7', const Duration(days: 3));
  }

  /// Ảnh BMP 64x64 một màu, đủ để thấy album mà không cần kèm file ảnh.
  static Uint8List _bitmap(int color) {
    const side = 64, header = 54;
    final bytes = Uint8List(header + side * side * 3);
    ByteData.sublistView(bytes)
      ..setUint16(0, 0x424D)
      ..setUint32(2, bytes.length, Endian.little)
      ..setUint32(10, header, Endian.little)
      ..setUint32(14, 40, Endian.little)
      ..setInt32(18, side, Endian.little)
      ..setInt32(22, side, Endian.little)
      ..setUint16(26, 1, Endian.little)
      ..setUint16(28, 24, Endian.little);
    for (var i = header; i < bytes.length; i += 3) {
      bytes[i] = color & 0xFF;
      bytes[i + 1] = color >> 8 & 0xFF;
      bytes[i + 2] = color >> 16;
    }
    return bytes;
  }

  final _channels = <String, Channel>{};
  final _items = <String, Item>{};
  final _content = <String, Uint8List>{};
  final _trash = <String>{};
  var _next = 0;

  String _channel(String name, String emoji,
      {String? importId, String? parentId, bool topics = false}) {
    final id = 'c${_next++}';
    _channels[id] = Channel(id: id, name: name, emoji: emoji, importId: importId, parentId: parentId, topics: topics);
    return id;
  }

  DateTime _last = DateTime(2000);

  /// Đồng hồ có thể trả về cùng một giá trị cho hai lần gọi liền nhau.
  DateTime _now() {
    final now = DateTime.now();
    return _last = now.isAfter(_last)
        ? now
        : _last.add(const Duration(microseconds: 1));
  }

  Item _put(String channelId, String name, List<int> bytes, String mime,
      String text,
      {ItemKind? kind,
      DateTime? at,
      String? replyTo,
      String? albumId,
      Duration? duration,
      String? waveform,
      String? importId,
      bool pinned = false}) {
    final id = 'i${_next++}';
    _content[id] = Uint8List.fromList(bytes);
    return _items[id] = Item(
      id: id,
      channelId: channelId,
      kind: kind ?? ItemKind.fromMime(mime),
      name: name,
      text: text,
      createdAt: at ?? _now(),
      mimeType: mime,
      size: bytes.length,
      replyTo: replyTo,
      albumId: albumId,
      duration: duration,
      waveform: waveform,
      importId: importId,
      pinned: pinned,
    );
  }

  Item _replace(Item item,
          {String? name,
          String? text,
          String? channelId,
          bool? pinned,
          bool? edited,
          String? Function()? replyTo,
          Set<String>? tags}) =>
      _items[item.id] = Item(
        id: item.id,
        channelId: channelId ?? item.channelId,
        kind: text != null && item.kind.isText
            ? ItemKind.fromText(text)
            : item.kind,
        name: name ?? item.name,
        text: text ?? item.text,
        createdAt: item.createdAt,
        mimeType: item.mimeType,
        size: item.size,
        replyTo: replyTo == null ? item.replyTo : replyTo(),
        albumId: item.albumId,
        duration: item.duration,
        waveform: item.waveform,
        importId: item.importId,
        pinned: pinned ?? item.pinned,
        edited: edited ?? item.edited,
        tags: tags ?? item.tags,
      );

  @override
  Future<List<Channel>> channels() async =>
      _channels.values.where((c) => !_channelGone(c.id)).toList();

  bool _channelGone(String? id) =>
      id != null &&
      (_trash.contains(id) || _channelGone(_channels[id]?.parentId));

  @override
  Future<Channel> createChannel(String name, String emoji,
          {String? importId, String? parentId, bool topics = false}) async =>
      _channels[_channel(name, emoji,
          importId: importId, parentId: parentId, topics: topics)]!;

  @override
  Future<Item?> findImported(String channelId, String importId) async =>
      _items.values
          .where((i) => i.channelId == channelId && i.importId == importId)
          .firstOrNull;

  @override
  Future<Channel> updateChannel(Channel channel) async =>
      _channels[channel.id] = channel;

  @override
  Future<void> deleteChannel(String id) => delete(id);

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
    final text = query.trim().toLowerCase();
    final all = _items.values
        .where((i) =>
            !_trash.contains(i.id) &&
            !_channelGone(i.channelId) &&
            (channelId == null || i.channelId == channelId) &&
            (kinds.isEmpty || kinds.contains(i.kind)) &&
            (tag == null || i.tags.contains(tag)) &&
            (!pinnedOnly || i.pinned) &&
            (before == null || !i.createdAt.isAfter(before)) &&
            '${i.name}\n${i.text}'.toLowerCase().contains(text))
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final start = int.parse(pageToken ?? '0');
    final end = start + limit;
    return ItemPage(all.skip(start).take(limit).toList(),
        end < all.length ? '$end' : null);
  }

  @override
  Future<Item?> item(String id, {bool fresh = false}) async =>
      _trash.contains(id) ? null : _items[id];

  @override
  Future<Item> addNote(String channelId, String text,
      {String? replyTo,
      DateTime? createdAt,
      String? importId,
      bool pinned = false}) async =>
      _put(channelId, noteTitle(text), utf8.encode(text), 'text/plain', text,
          kind: ItemKind.fromText(text),
          replyTo: replyTo,
          at: createdAt,
          importId: importId,
          pinned: pinned);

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
  }) async {
    final bytes = BytesBuilder();
    await trackUpload(source.open(), onProgress, isCancelled)
        .forEach(bytes.add);
    return _put(
        channelId, source.name, bytes.takeBytes(), source.mimeType, caption,
        kind: source.effectiveKind,
        replyTo: replyTo,
        albumId: albumId,
        duration: source.duration,
        waveform: source.waveform,
        at: createdAt,
        importId: importId,
        pinned: pinned);
  }

  @override
  Future<Item> editText(Item item, String text) async {
    if (item.kind.isText) _content[item.id] = utf8.encode(text);
    return _replace(item,
        text: text, edited: item.edited || rewords(item.text, text));
  }

  @override
  Future<Item> rename(Item item, String name) async =>
      _replace(item, name: name);

  @override
  Future<Item> move(Item item, String channelId) async =>
      _replace(item, channelId: channelId);

  @override
  Future<Item> setPinned(Item item, bool pinned) async =>
      _replace(item, pinned: pinned);

  @override
  Future<Item> setReplyTo(Item item, String? replyTo) async =>
      _replace(item, replyTo: () => replyTo);

  @override
  Future<Item> setTags(Item item, Set<String> tags) async =>
      _replace(item, tags: tags);

  @override
  Future<Item> copyTo(Item item, String channelId, {String? albumId}) async =>
      _put(channelId, item.name, _content[item.id]!, item.mimeType, item.text,
          kind: item.kind, albumId: albumId, duration: item.duration,
          waveform: item.waveform);

  @override
  Future<({String url, Map<String, String> headers})?> streamSource(
          Item item) async =>
      null;

  @override
  Future<({int used, int? total})> storage() async => (
        used: _items.values.fold(0, (sum, i) => sum + i.size),
        total: 15 * 1024 * 1024 * 1024
      );

  @override
  Future<void> delete(String id) async => _trash.add(id);

  @override
  Future<void> restore(String id) async => _trash.remove(id);

  @override
  Future<Uint8List?> thumbnail(Item item) async =>
      item.kind == ItemKind.photo ? _content[item.id] : null;

  @override
  Future<Stream<List<int>>> download(Item item) async =>
      Stream.value(_content[item.id]!);
}
