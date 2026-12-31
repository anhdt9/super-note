import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../platform/safe_name.dart';
import 'models.dart';

typedef Progress = void Function(int received);

/// File đã tải về, để lần sau mở không cần mạng tải lại.
///
/// Khóa gồm id và mã băm nội dung, nên file bị sửa ở máy khác sẽ được tải lại.
/// Mục không có mã băm thì luôn tải mới.
class DiskCache {
  DiskCache(this.root, {this.limit = 2 * 1024 * 1024 * 1024});
  final Directory root;

  /// Vượt mức này thì bỏ những file lâu không mở nhất.
  final int limit;

  final _running = <String, Future<File>>{};
  int _generation = 0;

  /// Tổng dung lượng, đếm một lần rồi cộng dồn thay vì quét lại mọi file.
  int? _total;
  Future<void> _cleaning = Future.value();

  /// Xong khi việc dọn dẹp chạy nền đã xong.
  Future<void> get settled => _cleaning;

  void _grew(int bytes, {String? keep}) {
    _cleaning = _cleaning.then((_) async {
      final total = _total;
      if (total != null) _total = total + bytes;
      if (total == null || total + bytes > limit) await trim(keep: keep);
    }).catchError((Object _) {
      _total = null; // Lần sau đếm lại.
    });
  }

  Directory get _files => Directory(p.join(root.path, 'files'));
  static String _key(Item item) =>
      safeFileName('${item.id}-${item.hash ?? 'x'}');
  Directory _dir(Item item) => Directory(p.join(_files.path, _key(item)));
  File _thumb(Item item) =>
      File(p.join(root.path, 'thumbs', '${_key(item)}.jpg'));

  /// null nếu chưa tải lần nào.
  Future<File?> find(Item item) async {
    if (item.hash == null) return null;
    final dir = _dir(item);
    if (!await dir.exists()) return null;
    final name = safeFileName(item.name);
    await for (final entry in dir.list()) {
      if (entry is! File || entry.path.endsWith('.part')) continue;
      if (await entry.length() != item.size) continue;
      await _touch(entry);
      if (p.basename(entry.path) == name) return entry;
      // Đổi tên trên Drive không cần tải lại nội dung.
      return entry.rename(p.join(dir.path, name));
    }
    return null;
  }

  Future<File> fetch(Item item, Future<Stream<List<int>>> Function() download,
      [Progress? onProgress]) {
    final key = _key(item);
    return _running[key] ??= _fetch(item, download, onProgress)
        .whenComplete(() {
      // Không trả về future vừa gỡ, nếu không nó sẽ tự chờ chính nó.
      _running.remove(key);
    });
  }

  Future<File> _fetch(Item item, Future<Stream<List<int>>> Function() download,
      Progress? onProgress) async {
    final found = await find(item);
    if (found != null) return found;
    final generation = _generation;
    final file = File(p.join(_dir(item).path, safeFileName(item.name)));
    await file.parent.create(recursive: true);
    await writeFile(await download(), file, item.size, onProgress);
    if (generation != _generation) {
      // Đã đăng xuất hoặc xóa bộ nhớ đệm trong lúc tải: không để lại file.
      await _delete(file);
      throw const FileSystemException('Đã xóa bộ nhớ đệm trong lúc tải');
    }
    _grew(item.size, keep: file.path);
    return file;
  }

  Future<Uint8List?> thumbnail(
      Item item, Future<Uint8List?> Function() load) async {
    if (item.hash == null) return load();
    final file = _thumb(item);
    try {
      if (await file.exists()) {
        final bytes = await file.readAsBytes();
        if (bytes.isNotEmpty) {
          await _touch(file);
          return bytes;
        }
      }
    } on FileSystemException {
      // Đọc không được thì tải lại.
    }
    final generation = _generation;
    final bytes = await load();
    if (bytes != null && generation == _generation) {
      try {
        await file.parent.create(recursive: true);
        final partial = File('${file.path}.part');
        await partial.writeAsBytes(bytes);
        await partial.rename(file.path);
        if (generation != _generation) {
          await _delete(file);
        } else {
          _grew(bytes.length, keep: file.path);
        }
      } on FileSystemException {
        // Hết chỗ: vẫn hiện ảnh, chỉ là không giữ lại.
      }
    }
    return bytes;
  }

  Future<List<(File, FileStat)>> _entries() async {
    if (!await root.exists()) return [];
    return [
      await for (final entry in root.list(recursive: true))
        if (entry is File) (entry, await entry.stat())
    ];
  }

  Future<int> size() async =>
      (await _entries()).fold<int>(0, (sum, e) => sum + e.$2.size);

  Future<void> trim({String? keep}) async {
    final entries = await _entries();
    var total = entries.fold(0, (sum, e) => sum + e.$2.size);
    _total = total;
    if (total <= limit) return;
    entries.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
    for (final (file, stat) in entries) {
      if (total <= limit) break;
      if (file.path == keep || file.path.endsWith('.part')) continue;
      if (await _delete(file)) total -= stat.size;
    }
    _total = total;
  }

  Future<void> clear() async {
    _generation++;
    _total = null;
    for (final (file, _) in await _entries()) {
      await _delete(file);
    }
  }

  static Future<void> _touch(File file) async {
    try {
      await file.setLastModified(DateTime.now());
    } on FileSystemException {
      // Chỉ ảnh hưởng thứ tự dọn dẹp.
    }
  }

  /// false nếu file đang được dùng (Windows không cho xóa file đang mở).
  static Future<bool> _delete(File file) async {
    try {
      await file.delete();
      return true;
    } on FileSystemException {
      return false;
    }
  }
}

Future<void> writeFile(Stream<List<int>> stream, File target, int expected,
    [Progress? onProgress]) async {
  // Ghi ra file tạm trước: đứt mạng không để lại file dở mang tên thật.
  final partial = File('${target.path}.part');
  final sink = partial.openWrite();
  var received = 0;
  try {
    await sink.addStream(stream.map((chunk) {
      received += chunk.length;
      onProgress?.call(received);
      return chunk;
    }));
    await sink.close();
    if (received != expected) {
      throw const FileSystemException('Tải về chưa đủ dữ liệu, hãy thử lại');
    }
    await partial.rename(target.path);
  } catch (_) {
    await sink.close().catchError((_) {});
    if (await partial.exists()) await partial.delete();
    rethrow;
  }
}
