import 'dart:async';

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'note_store.dart';

/// Danh sách một kênh (hoặc một lượt tìm kiếm), mới nhất trước.
class Feed extends ChangeNotifier {
  Feed(this._store, {this.channelId, this.query = '', this.kinds = const {}, this.tag});

  final NoteStore _store;
  final String? channelId;
  final String query;
  final Set<ItemKind> kinds;
  final String? tag;

  /// Quá số trang này mà chưa gặp tin đã có thì thay cả danh sách.
  static const _maxRefreshPages = 4;
  static const _page = 50;

  List<Item> items = [];
  bool loading = false;
  Object? error;
  String? _nextToken;

  /// Cỡ trang lúc nhận [_nextToken]; đổi cỡ trang thì không dùng lại token.
  int _tokenLimit = _page;
  bool _loadedOnce = false;
  bool _disposed = false;

  /// Tăng khi có sửa đổi tại chỗ, để bỏ kết quả làm mới đã cũ.
  int _edits = 0;

  /// Có thay đổi tới giữa lúc đang tải: tải xong thì làm mới lần nữa.
  bool _stale = false;

  bool get isEmpty => _loadedOnce && items.isEmpty;
  bool get hasMore => _nextToken != null;

  Future<ItemPage> _fetch({String? token, DateTime? before, int limit = _page}) =>
      _store.items(
          channelId: channelId,
          query: query,
          kinds: kinds,
          tag: tag,
          pageToken: token,
          before: before,
          limit: limit);

  Future<void> loadMore({int limit = _page}) async {
    if (loading || (_loadedOnce && _nextToken == null)) return;
    loading = true;
    error = null;
    _notify();
    try {
      // Kết quả tìm kiếm không theo thứ tự thời gian nên phải theo token.
      final byTime = _nextToken != null &&
          limit != _tokenLimit &&
          query.isEmpty &&
          items.isNotEmpty;
      final page = byTime
          ? await _fetch(before: items.last.createdAt, limit: limit)
          : await _fetch(
              token: _nextToken,
              limit: _nextToken == null ? limit : _tokenLimit);
      final known = items.map((i) => i.id).toSet();
      items = [...items, ...page.items.where((i) => !known.contains(i.id))];
      _sort();
      if (byTime || _nextToken == null) _tokenLimit = limit;
      _nextToken = page.nextToken;
      _loadedOnce = true;
    } catch (e) {
      error = e;
    } finally {
      loading = false;
      _notify();
      _catchUp();
    }
  }

  /// Tải lùi về quá khứ tới khi [found] đúng; false nếu hết mà không thấy,
  /// có lỗi hoặc bị [cancelled].
  Future<bool> loadUntil(bool Function() found,
      {bool Function()? cancelled}) async {
    while (!found()) {
      if (_disposed || (cancelled?.call() ?? false)) return false;
      if (loading) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        continue;
      }
      if (_loadedOnce && _nextToken == null) return false;
      await loadMore(limit: 1000);
      if (error != null) return false;
    }
    return true;
  }

  /// Nạp lại phần mới nhất để thấy thay đổi từ thiết bị khác.
  Future<void> refresh() async {
    if (loading) {
      _stale = true;
      return;
    }
    if (!_loadedOnce) return loadMore();
    loading = true;
    final edits = _edits;
    final hadError = error != null;
    var changed = false;
    try {
      final known = items.map((i) => i.id).toSet();
      final fresh = <String, Item>{};
      String? token;
      var met = false;
      for (var pages = 0; pages < _maxRefreshPages; pages++) {
        final page = await _fetch(token: token);
        if (_disposed) return;
        if (edits != _edits) {
          _stale = true;
          return;
        }
        met = met || page.items.any((i) => known.contains(i.id));
        for (final i in page.items) {
          fresh[i.id] = i;
        }
        token = page.nextToken;
        // Tìm kiếm không có thứ tự để ghép; hết trang thì đã có tất cả.
        if (met || token == null || known.isEmpty || query.isNotEmpty) break;
      }
      final newest = fresh.values.toList();
      if (token == null || !met || query.isNotEmpty) {
        changed = _replaceAll(newest);
        _nextToken = token;
        _tokenLimit = _page;
      } else {
        // Hai phần đã giao nhau: giữ các mục cũ hơn phần vừa nạp.
        final oldest = newest.last.createdAt;
        final older = items
            .where((i) =>
                !fresh.containsKey(i.id) && !i.createdAt.isAfter(oldest))
            .toList();
        changed = _replaceAll([...newest, ...older]);
        if (older.isEmpty) {
          _nextToken = token;
          _tokenLimit = _page;
        }
      }
      error = null;
    } catch (e) {
      error = e;
      changed = true;
    } finally {
      loading = false;
      if (changed || hadError) _notify();
      _catchUp();
    }
  }

  void _catchUp() {
    if (!_stale || _disposed) return;
    _stale = false;
    if (error == null) unawaited(refresh());
  }

  /// false nếu danh sách mới giống hệt danh sách cũ.
  bool _replaceAll(List<Item> next) {
    final old = items;
    final known = {for (final i in old) i.id: i};
    // Mục không đổi thì giữ đối tượng cũ, để màn hình biết mà khỏi dựng lại.
    items = [
      for (final i in next)
        switch (known[i.id]) {
          final was? when was.sameAs(i) && was.thumbnailUrl == i.thumbnailUrl =>
            was,
          _ => i,
        }
    ];
    _sort();
    if (old.length != items.length) return true;
    for (var i = 0; i < old.length; i++) {
      if (!old[i].sameAs(items[i])) return true;
    }
    return false;
  }

  void _sort() {
    if (query.isNotEmpty) return;
    for (var i = 1; i < items.length; i++) {
      if (items[i].createdAt.isAfter(items[i - 1].createdAt)) {
        items = _byTime(items);
        return;
      }
    }
  }

  /// Giữ nguyên thứ tự của các mục cùng thời điểm.
  static List<Item> _byTime(List<Item> items) {
    final order = {for (final (n, i) in items.indexed) i.id: n};
    return [...items]..sort((a, b) {
        final byTime = b.createdAt.compareTo(a.createdAt);
        return byTime != 0 ? byTime : order[a.id]!.compareTo(order[b.id]!);
      });
  }

  void insert(Item item) {
    if (channelId != null && item.channelId != channelId) return;
    if (kinds.isNotEmpty && !kinds.contains(item.kind)) return;
    if (tag != null && !item.tags.contains(tag)) return;
    if (query.isNotEmpty) return;
    _edits++;
    items = _byTime([item, ...items.where((i) => i.id != item.id)]);
    _notify();
  }

  void replace(Item item) {
    _edits++;
    items = [for (final i in items) i.id == item.id ? item : i];
    _notify();
  }

  void remove(String id) {
    _edits++;
    items = items.where((i) => i.id != id).toList();
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
