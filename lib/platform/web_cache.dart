import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../data/models.dart';

/// File đã tải trên bản web, nằm trong Cache Storage của trình duyệt nên còn
/// nguyên khi đóng mở lại. Khóa gồm id, mã băm và kích thước như bản máy tính.
class WebCache {
  WebCache({this.name = 'super-note', this.limit = 1024 * 1024 * 1024});
  final String name;

  /// Vượt mức này thì bỏ những file tải về sớm nhất.
  final int limit;

  final _running = <String, Future<web.Blob>>{};
  int _generation = 0;

  Future<web.Cache> _open() => web.window.caches.open(name).toDart;

  static String _url(String kind, Item item) => Uri.parse(web.window.origin)
      .replace(
          path: '/super-note-cache/$kind/${item.id}-${item.hash}',
          queryParameters: {'size': '${item.size}'})
      .toString();

  static int _size(web.Request entry) =>
      int.tryParse(Uri.parse(entry.url).queryParameters['size'] ?? '') ?? 0;

  Future<web.Blob?> _find(String url) async {
    try {
      final hit = await (await _open()).match(url.toJS).toDart;
      return hit == null ? null : await hit.blob().toDart;
    } catch (_) {
      return null; // Trình duyệt chặn lưu trữ: coi như chưa có.
    }
  }

  Future<void> _put(String url, web.Blob blob, int generation) async {
    try {
      final cache = await _open();
      await cache.put(url.toJS, web.Response(blob)).toDart;
      if (generation != _generation) await cache.delete(url.toJS).toDart;
    } catch (_) {
      // Hết chỗ: vẫn mở được file, chỉ là không giữ lại.
    }
  }

  Future<web.Blob> fetch(
      Item item, Future<Stream<List<int>>> Function() download,
      [void Function(int received)? onProgress]) {
    // Không có mã băm thì không biết nội dung đã đổi hay chưa.
    if (item.hash == null) return _download(item, download, onProgress);
    final url = _url('files', item);
    return _running[url] ??= () async {
      final found = await _find(url);
      if (found != null && found.size == item.size) return found;
      final generation = _generation;
      final blob = await _download(item, download, onProgress);
      if (blob.size != item.size) {
        throw StateError('Tải về chưa đủ dữ liệu, hãy thử lại');
      }
      if (generation == _generation && item.size <= limit) {
        await _trim(item.size);
        await _put(url, blob, generation);
      }
      return blob;
    }()
        .whenComplete(() {
      _running.remove(url);
    });
  }

  static Future<web.Blob> _download(
      Item item,
      Future<Stream<List<int>>> Function() download,
      void Function(int received)? onProgress) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in await download()) {
      builder.add(chunk);
      onProgress?.call(builder.length);
    }
    return web.Blob([builder.takeBytes().toJS].toJS);
  }

  Future<Uint8List?> thumbnail(
      Item item, Future<Uint8List?> Function() load) async {
    if (item.hash == null) return load();
    final url = _url('thumbs', item);
    final found = await _find(url);
    if (found != null && found.size > 0) return bytesOf(found);
    final generation = _generation;
    final bytes = await load();
    if (bytes != null && generation == _generation) {
      await _put(url, web.Blob([bytes.toJS].toJS), generation);
    }
    return bytes;
  }

  static Future<Uint8List> bytesOf(web.Blob blob) async =>
      (await blob.arrayBuffer().toDart).toDart.asUint8List();

  /// File đã lưu, cũ trước.
  Future<List<web.Request>> _files() async {
    try {
      return [
        for (final entry in (await (await _open()).keys().toDart).toDart)
          if (entry.url.contains('/super-note-cache/files/')) entry
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<int> size() async =>
      (await _files()).fold<int>(0, (sum, e) => sum + _size(e));

  Future<void> _trim(int incoming) async {
    final files = await _files();
    var total = files.fold(incoming, (sum, e) => sum + _size(e));
    for (final entry in files) {
      if (total <= limit) return;
      await (await _open()).delete(entry).toDart;
      total -= _size(entry);
    }
  }

  Future<void> clear() async {
    _generation++;
    try {
      await web.window.caches.delete(name).toDart;
    } catch (_) {
      // Trình duyệt chặn lưu trữ thì cũng không có gì để xóa.
    }
  }
}
