import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../data/models.dart';
import '../data/note_store.dart';
import 'safe_name.dart';
import 'web_cache.dart';

typedef Progress = void Function(int received);

String get saveLabel => 'Tải về';

final _cache = WebCache();

Future<web.Blob> _cached(NoteStore store, Item item, [Progress? onProgress]) =>
    _cache.fetch(item, () => store.download(item), onProgress);

/// Cùng dữ liệu nhưng khai báo loại khác, không chép lại nội dung.
web.Blob _typed(web.Blob blob, String type) => blob.slice(0, blob.size, type);

/// Trình duyệt không mở được file bằng app khác, nên mở nghĩa là tải về.
Future<void> openItem(NoteStore store, Item item, Progress onProgress) =>
    saveItem(store, item, onProgress);

Future<bool> saveItem(NoteStore store, Item item, Progress onProgress) async {
  final blob = await _cached(store, item, onProgress);
  final url =
      web.URL.createObjectURL(_typed(blob, 'application/octet-stream'));
  web.HTMLAnchorElement()
    ..href = url
    ..download = safeFileName(item.name)
    ..click();
  // Cho trình duyệt kịp bắt đầu tải trước khi thu hồi.
  Future.delayed(
      const Duration(minutes: 1), () => web.URL.revokeObjectURL(url));
  return true;
}

String? _playing;

/// Thẻ media của trình duyệt không gửi kèm token được, nên phải tải về trước.
Future<({String url, Map<String, String>? headers})> playable(
    NoteStore store, Item item) async {
  final blob = await _cached(store, item);
  final previous = _playing;
  if (previous != null) web.URL.revokeObjectURL(previous);
  return (
    url: _playing = web.URL.createObjectURL(_typed(blob, item.mimeType)),
    headers: null
  );
}

Future<String> recordingPath(String name) async => '';

/// Trình duyệt tự quản lý file đã chọn, không có bản tạm để dọn.
Future<void> discardSource(UploadSource source) async {}
Future<void> cleanTemporary(Set<String> keep) async {}

/// Xóa mọi file đã tải khỏi trình duyệt khi đăng xuất.
Future<void> clearLocalFiles() => clearFileCache();

Future<Uint8List> loadBytes(NoteStore store, Item item) async =>
    WebCache.bytesOf(await _cached(store, item));

Future<Uint8List?> loadThumbnail(NoteStore store, Item item) =>
    _cache.thumbnail(item, () => store.thumbnail(item));

const hasFileCache = true;
Future<int> fileCacheSize() => _cache.size();
Future<void> clearFileCache() => _cache.clear();
