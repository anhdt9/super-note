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

  List<Item> items = [];
  bool loading = false;
  Object? error;
  String? _nextToken;
  bool _loadedOnce = false;
  bool _disposed = false;

  /// Tăng khi có sửa đổi tại chỗ, để bỏ kết quả làm mới đã cũ.
  int _edits = 0;

  bool get isEmpty => _loadedOnce && items.isEmpty;
  bool get hasMore => _nextToken != null;

  Future<void> loadMore() async {
    if (loading || (_loadedOnce && _nextToken == null)) return;
    loading = true;
    error = null;
    _notify();
    try {
      final page = await _store.items(
          channelId: channelId,
          query: query,
          kinds: kinds,
          tag: tag,
          pageToken: _nextToken);
      final known = items.map((i) => i.id).toSet();
      items = [...items, ...page.items.where((i) => !known.contains(i.id))];
      _nextToken = page.nextToken;
      _loadedOnce = true;
    } catch (e) {
      error = e;
    } finally {
      loading = false;
      _notify();
    }
  }

  /// Tải lùi về quá khứ tới khi [found] đúng; false nếu hết mà không thấy.
  Future<bool> loadUntil(bool Function() found) async {
    while (!found()) {
      if (_disposed) return false;
      if (loading) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        continue;
      }
      if (_loadedOnce && _nextToken == null) return false;
      await loadMore();
      if (error != null) return false;
    }
    return true;
  }

  /// Nạp lại trang đầu để thấy thay đổi từ thiết bị khác.
  Future<void> refresh() async {
    if (loading) return;
    if (!_loadedOnce) return loadMore();
    loading = true;
    final edits = _edits;
    try {
      final page =
          await _store.items(
              channelId: channelId, query: query, kinds: kinds, tag: tag);
      if (edits != _edits) return;
      if (page.nextToken == null || query.isNotEmpty) {
        items = page.items;
        _nextToken = page.nextToken;
      } else {
        // Giữ các mục cũ hơn trang đầu đã tải trước đó.
        final oldest = page.items.last.createdAt;
        final fresh = page.items.map((i) => i.id).toSet();
        final older = items
            .where((i) =>
                !fresh.contains(i.id) && !i.createdAt.isAfter(oldest))
            .toList();
        items = [...page.items, ...older];
        if (older.isEmpty) _nextToken = page.nextToken;
      }
      error = null;
    } catch (e) {
      error = e;
    } finally {
      loading = false;
      _notify();
    }
  }

  void insert(Item item) {
    if (channelId != null && item.channelId != channelId) return;
    if (kinds.isNotEmpty && !kinds.contains(item.kind)) return;
    if (tag != null && !item.tags.contains(tag)) return;
    if (query.isNotEmpty) return;
    _edits++;
    items = [item, ...items.where((i) => i.id != item.id)]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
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
