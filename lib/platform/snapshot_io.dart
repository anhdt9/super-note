import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../data/cached_store.dart';

/// Bản sao danh sách trong thư mục riêng của app; [name] tách theo tài khoản.
class DeviceSnapshot implements SnapshotStorage {
  DeviceSnapshot(this.name, {this.directory = getApplicationSupportDirectory});
  final String name;
  final Future<Directory> Function() directory;

  Future<File> _file() async =>
      File(p.join((await directory()).path, 'du-lieu', '$name.json'));

  @override
  Future<String?> read() async {
    final file = await _file();
    return await file.exists() ? file.readAsString() : null;
  }

  @override
  Future<void> write(String data) async {
    final file = await _file();
    await file.parent.create(recursive: true);
    // Ghi ra file tạm trước: tắt máy giữa chừng không làm hỏng bản cũ.
    final partial = File('${file.path}.part');
    await partial.writeAsString(data, flush: true);
    await partial.rename(file.path);
  }

  @override
  Future<void> clear() async {
    final file = await _file();
    if (await file.exists()) await file.delete();
  }
}
