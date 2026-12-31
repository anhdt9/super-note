import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:super_note/data/disk_cache.dart';
import 'package:super_note/data/models.dart';

Item item(String id, {String? hash = 'h', String name = 'a.bin', int size = 3}) =>
    Item(id: id, channelId: 'c', kind: ItemKind.file, name: name, text: '',
        createdAt: DateTime(2026), size: size, hash: hash);

void main() {
  late Directory root;
  late int downloads;
  Future<Stream<List<int>>> download() async {
    downloads++;
    return Stream.value([1, 2, 3]);
  }

  setUp(() async {
    downloads = 0;
    root = await Directory.systemTemp.createTemp('cache_test');
  });
  tearDown(() => root.delete(recursive: true));

  test('chỉ tải một lần, kể cả gọi cùng lúc, mở lại app và đổi tên', () async {
    final cache = DiskCache(root);
    await Future.wait([cache.fetch(item('1'), download), cache.fetch(item('1'), download)]);
    final again = await DiskCache(root).fetch(item('1', name: 'b.bin'), download);
    expect(downloads, 1);
    expect(p.basename(again.path), 'b.bin');
    expect(await again.readAsBytes(), [1, 2, 3]);
  });

  test('nội dung đổi hoặc không có mã băm thì tải lại', () async {
    final cache = DiskCache(root);
    await cache.fetch(item('1'), download);
    await cache.fetch(item('1', hash: 'moi'), download);
    expect(downloads, 2);
    await cache.fetch(item('2', hash: null), download);
    await cache.fetch(item('2', hash: null), download);
    expect(downloads, 4);
  });

  test('tải thiếu thì không giữ lại file dở', () async {
    final cache = DiskCache(root);
    await expectLater(cache.fetch(item('1', size: 9), download),
        throwsA(isA<FileSystemException>()));
    expect(await cache.size(), 0);
  });

  test('vượt giới hạn thì bỏ file lâu không mở nhất', () async {
    final cache = DiskCache(root, limit: 7);
    for (final (i, id) in ['1', '2'].indexed) {
      final file = await cache.fetch(item(id), download);
      await cache.settled;
      await file.setLastModified(DateTime(2026, 1, 1 + i));
    }
    await cache.find(item('1')); // vừa mở lại
    await cache.fetch(item('3'), download);
    await cache.settled;
    expect(await cache.find(item('1')), isNotNull);
    expect(await cache.find(item('2')), isNull);
    expect(await cache.find(item('3')), isNotNull);
  });

  test('ảnh thu nhỏ giữ lại trên máy', () async {
    var loads = 0;
    Future<Uint8List?> load() async => Uint8List.fromList([++loads]);
    await DiskCache(root).thumbnail(item('1'), load);
    expect(await DiskCache(root).thumbnail(item('1'), load), [1]);
    expect(loads, 1);
  });

  test('xóa trong lúc đang tải: không để lại gì', () async {
    final cache = DiskCache(root);
    await cache.fetch(item('0'), download);
    final gate = Completer<void>(), started = Completer<void>();
    final pending = cache.fetch(item('1'), () async {
      started.complete();
      await gate.future;
      return Stream.value([1, 2, 3]);
    });
    final failed = expectLater(pending, throwsA(isA<FileSystemException>()));
    await started.future;
    await cache.clear();
    gate.complete();
    await failed;
    expect(await cache.size(), 0);
  });
}
