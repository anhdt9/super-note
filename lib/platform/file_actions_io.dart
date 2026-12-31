import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/disk_cache.dart';
import '../data/models.dart';
import '../data/note_store.dart';
import 'safe_name.dart';

bool get _mobile => Platform.isAndroid || Platform.isIOS;

String get saveLabel => _mobile ? 'Chia sẻ / Lưu' : 'Lưu về máy';

/// Thư mục đệm riêng của app: trên điện thoại app khác không đọc được.
final Future<DiskCache> _cache = () async {
  final dir = await getApplicationCacheDirectory();
  return DiskCache(Directory(p.join(dir.path, 'downloads')));
}();

Future<Directory> _tempRoot() async =>
    Directory(p.join((await getTemporaryDirectory()).path, 'super_note_files'));

/// Video lớn hơn mức này thì phát trực tiếp, không bắt chờ tải hết.
const _maxPreload = 50 * 1024 * 1024;

Future<File> _cached(NoteStore store, Item item, [Progress? onProgress]) async =>
    (await _cache).fetch(item, () => store.download(item), onProgress);

Future<Uint8List> loadBytes(NoteStore store, Item item) async {
  // Không có mã băm (chế độ dùng thử) thì giữ đệm cũng không dùng lại được.
  if (item.hash != null) {
    try {
      return await (await _cached(store, item)).readAsBytes();
    } on FileSystemException {
      // Máy hết chỗ hoặc file đệm hỏng: tải thẳng vào bộ nhớ.
    }
  }
  final builder = BytesBuilder(copy: false);
  await (await store.download(item)).forEach(builder.add);
  return builder.takeBytes();
}

Future<Uint8List?> loadThumbnail(NoteStore store, Item item) async =>
    item.hash == null
        ? store.thumbnail(item)
        : (await _cache).thumbnail(item, () => store.thumbnail(item));

const hasFileCache = true;
Future<int> fileCacheSize() async => (await _cache).size();
Future<void> clearFileCache() async => (await _cache).clear();

Future<void> openItem(NoteStore store, Item item, Progress onProgress) async {
  final file = await _cached(store, item, onProgress);
  if (_mobile) {
    final result = await OpenFilex.open(file.path, type: item.mimeType);
    if (result.type != ResultType.done) {
      throw FileSystemException('Máy không có app mở được loại file này');
    }
  } else if (!await launchUrl(Uri.file(file.path))) {
    throw const FileSystemException('Máy không có app mở được loại file này');
  }
}

/// Nguồn cho trình phát: file đã tải nếu có, tải về rồi phát nếu nhỏ,
/// còn video lớn thì phát trực tiếp.
Future<({String url, Map<String, String>? headers})> playable(
    NoteStore store, Item item) async {
  if (item.kind == ItemKind.video && item.size > _maxPreload) {
    final file = await (await _cache).find(item);
    if (file != null) return (url: file.uri.toString(), headers: null);
    final stream = await store.streamSource(item);
    if (stream != null) return (url: stream.url, headers: stream.headers);
  }
  final file = await _cached(store, item);
  return (url: file.uri.toString(), headers: null);
}

/// Nơi ghi tạm một đoạn ghi âm.
Future<String> recordingPath(String name) async {
  final dir = Directory(p.join((await _tempRoot()).path, 'recordings'));
  await dir.create(recursive: true);
  return p.join(dir.path, name);
}

/// Trả về false nếu người dùng hủy.
Future<bool> saveItem(NoteStore store, Item item, Progress onProgress) async {
  if (_mobile) {
    final file = await _cached(store, item, onProgress);
    await SharePlus.instance.share(
        ShareParams(files: [XFile(file.path, mimeType: item.mimeType)]));
    return true;
  }
  final location =
      await getSaveLocation(suggestedName: safeFileName(item.name));
  if (location == null) return false;
  final file = await _cached(store, item, onProgress);
  await file.copy(location.path);
  return true;
}

/// Bỏ bản tạm mà app đã tạo, sau khi gửi xong hoặc hủy. Không bao giờ đụng
/// tới file gốc của người dùng.
Future<void> discardSource(UploadSource source) async {
  final path = source.path;
  if (path == null || !source.temporary) return;
  try {
    await File(path).delete();
  } on FileSystemException {
    // Không còn hoặc đang được dùng: lần mở app sau dọn tiếp.
  }
}

/// Dọn bản tạm bị bỏ lại từ những lần trước, trừ [keep].
Future<void> cleanTemporary(Set<String> keep, {Directory? root}) async {
  final kept = {for (final path in keep) p.canonicalize(path)};
  final before = DateTime.now().subtract(const Duration(days: 1));
  try {
    final dir = root ?? await _tempRoot();
    if (!await dir.exists()) return;
    await for (final entry in dir.list(recursive: true)) {
      if (entry is! File || kept.contains(p.canonicalize(entry.path))) continue;
      if ((await entry.stat()).modified.isBefore(before)) await entry.delete();
    }
  } on FileSystemException {
    // Lần mở app sau dọn tiếp.
  }
}

/// Xóa mọi file đã tải khỏi thiết bị khi đăng xuất.
Future<void> clearLocalFiles() async {
  await clearFileCache();
  final dir = await _tempRoot();
  if (await dir.exists()) await dir.delete(recursive: true);
}
