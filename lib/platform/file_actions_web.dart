import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../data/models.dart';
import '../data/note_store.dart';
import 'safe_name.dart';

typedef Progress = void Function(int received);

String get saveLabel => 'Tải về';

/// Trình duyệt không mở được file bằng app khác, nên mở nghĩa là tải về.
Future<void> openItem(NoteStore store, Item item, Progress onProgress) =>
    saveItem(store, item, onProgress);

Future<bool> saveItem(NoteStore store, Item item, Progress onProgress) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in await store.download(item)) {
    builder.add(chunk);
    onProgress(builder.length);
  }
  final blob = web.Blob([builder.takeBytes().toJS].toJS,
      web.BlobPropertyBag(type: 'application/octet-stream'));
  final url = web.URL.createObjectURL(blob);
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
  final builder = BytesBuilder(copy: false);
  await for (final chunk in await store.download(item)) {
    builder.add(chunk);
  }
  final blob = web.Blob([builder.takeBytes().toJS].toJS,
      web.BlobPropertyBag(type: item.mimeType));
  final previous = _playing;
  if (previous != null) web.URL.revokeObjectURL(previous);
  return (url: _playing = web.URL.createObjectURL(blob), headers: null);
}

Future<String> recordingPath(String name) async => '';

Future<void> clearLocalFiles() async {}

// Bản web chỉ giữ trong bộ nhớ, không ghi file ra máy.
Future<Uint8List> loadBytes(NoteStore store, Item item) async {
  final builder = BytesBuilder(copy: false);
  await (await store.download(item)).forEach(builder.add);
  return builder.takeBytes();
}

Future<Uint8List?> loadThumbnail(NoteStore store, Item item) =>
    store.thumbnail(item);

const hasFileCache = false;
Future<int> fileCacheSize() async => 0;
Future<void> clearFileCache() async {}
