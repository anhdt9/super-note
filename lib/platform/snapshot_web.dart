import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../data/cached_store.dart';

/// Bản sao danh sách trong Cache Storage; [name] tách theo tài khoản.
class DeviceSnapshot implements SnapshotStorage {
  DeviceSnapshot(this.name);
  final String name;

  static const _cache = 'super-note-data';
  String get _url => '${web.window.origin}/super-note-data/$name';

  @override
  Future<String?> read() async {
    final cache = await web.window.caches.open(_cache).toDart;
    final hit = await cache.match(_url.toJS).toDart;
    return hit == null ? null : (await hit.text().toDart).toDart;
  }

  @override
  Future<void> write(String data) async {
    final cache = await web.window.caches.open(_cache).toDart;
    await cache.put(_url.toJS, web.Response(data.toJS)).toDart;
  }

  @override
  Future<void> clear() async {
    try {
      await web.window.caches.delete(_cache).toDart;
    } catch (_) {
      // Trình duyệt chặn lưu trữ thì cũng không có gì để xóa.
    }
  }
}
