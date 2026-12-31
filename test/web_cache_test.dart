@TestOn('browser')
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:super_note/data/models.dart';
import 'package:super_note/platform/web_cache.dart';

Item item(String id, {String? hash = 'h', int size = 3}) => Item(
    id: id, channelId: 'c', kind: ItemKind.file, name: 'a.bin', text: '',
    createdAt: DateTime(2026), size: size, hash: hash);

/// Chạy bằng: flutter test --platform chrome test/web_cache_test.dart
void main() {
  var downloads = 0;
  Future<Stream<List<int>>> download() async {
    downloads++;
    return Stream.value(Uint8List.fromList([1, 2, 3]));
  }

  WebCache cache({int limit = 1000}) => WebCache(name: 'thu', limit: limit);
  setUp(() async {
    downloads = 0;
    await cache().clear();
  });

  test('chỉ tải một lần, kể cả gọi cùng lúc và mở lại trình duyệt', () async {
    final first = cache();
    await Future.wait([
      first.fetch(item('1'), download),
      first.fetch(item('1'), download)
    ]);
    final again = await cache().fetch(item('1'), download);
    expect(downloads, 1);
    expect(await WebCache.bytesOf(again), [1, 2, 3]);
    expect(await cache().size(), 3);
  });

  test('nội dung đổi hoặc không có mã băm thì tải lại', () async {
    await cache().fetch(item('1'), download);
    await cache().fetch(item('1', hash: 'moi'), download);
    await cache().fetch(item('2', hash: null), download);
    await cache().fetch(item('2', hash: null), download);
    expect(downloads, 4);
  });

  test('tải thiếu thì báo lỗi và không giữ lại', () async {
    await expectLater(
        cache().fetch(item('1', size: 9), download), throwsStateError);
    expect(await cache().size(), 0);
  });

  test('vượt giới hạn thì bỏ file cũ nhất', () async {
    for (final id in ['1', '2', '3']) {
      await cache(limit: 7).fetch(item(id), download);
    }
    expect(await cache().size(), 6);
    await cache().fetch(item('3'), download);
    expect(downloads, 3);
    await cache().fetch(item('1'), download);
    expect(downloads, 4);
  });

  test('ảnh thu nhỏ giữ lại', () async {
    var loads = 0;
    Future<Uint8List?> load() async => Uint8List.fromList([++loads]);
    await cache().thumbnail(item('1'), load);
    expect(await cache().thumbnail(item('1'), load), [1]);
  });

  test('đăng xuất trong lúc đang tải: không để lại gì', () async {
    final one = cache();
    final gate = Completer<void>(), started = Completer<void>();
    final pending = one.fetch(item('1'), () async {
      started.complete();
      await gate.future;
      return download();
    });
    await started.future;
    await one.clear();
    gate.complete();
    await pending;
    expect(await one.size(), 0);
  });
}
