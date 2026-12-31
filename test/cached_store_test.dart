import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:super_note/data/cached_store.dart';
import 'package:super_note/data/demo_store.dart';
import 'package:super_note/data/feed.dart';
import 'package:super_note/data/models.dart';

/// Kho gốc giả: đếm lượt đọc, kể lại thay đổi, và có thể mất mạng.
class FakeRemote extends DemoStore implements SyncSource {
  FakeRemote() : super(seed: false);
  var reads = 0;
  bool offline = false, expired = false;
  final log = <String>[];

  void _net() {
    if (offline) throw http.ClientException('mất mạng');
  }

  @override
  Future<List<Channel>> channels() {
    _net();
    reads++;
    return super.channels();
  }

  @override
  Future<ItemPage> items({String? channelId, String query = '',
      Set<ItemKind> kinds = const {}, String? tag, bool pinnedOnly = false,
      String? pageToken, DateTime? before, int limit = 50}) {
    _net();
    reads++;
    return super.items(channelId: channelId, query: query, kinds: kinds,
        tag: tag, pinnedOnly: pinnedOnly, pageToken: pageToken,
        before: before, limit: limit);
  }

  @override
  Future<String> changesToken() async => '${log.length}';

  @override
  Future<RemoteChanges> changes(String token) async {
    _net();
    if (expired) throw const ChangesExpired();
    final ids = log.sublist(int.parse(token)).toSet();
    final channels = {for (final c in await super.channels()) c.id: c};
    final items = [for (final id in ids) ?await super.item(id)];
    return RemoteChanges(
        channels: [for (final id in ids) ?channels[id]],
        items: items,
        removed: ids.difference({...channels.keys, for (final i in items) i.id}),
        token: '${log.length}',
        done: true);
  }
}

class MemorySnapshot implements SnapshotStorage {
  String? data;
  @override
  Future<String?> read() async => data;
  @override
  Future<void> write(String d) async => data = d;
  @override
  Future<void> clear() async => data = null;
}

void main() {
  late FakeRemote remote;
  late MemorySnapshot disk;
  late CachedStore store;
  late Channel a;

  setUp(() async {
    remote = FakeRemote();
    disk = MemorySnapshot();
    a = await remote.createChannel('A', '📁', topics: true);
    for (var i = 0; i < 120; i++) {
      await remote.addNote(a.id, 'n$i');
    }
    store = CachedStore(remote, disk);
  });

  Future<List<Item>> all(CachedStore s, String channel) async {
    final result = <Item>[];
    String? token;
    do {
      final page = await s.items(channelId: channel, pageToken: token);
      result.addAll(page.items);
      token = page.nextToken;
    } while (token != null);
    return result;
  }

  test('đọc từ bản sao, đủ và đúng thứ tự, không hỏi mạng', () async {
    await store.sync();
    remote.reads = 0;
    final items = await all(store, a.id);
    expect(items.map((i) => i.text), [for (var i = 119; i >= 0; i--) 'n$i']);
    expect((await store.items(channelId: a.id, before: items[5].createdAt)).items.first.id,
        items[5].id);
    expect(remote.reads, 0);
  });

  test('mở lại app khi mất mạng vẫn xem được, và tìm được', () async {
    await store.sync();
    await store.setTags((await store.items(limit: 1)).items.single, {'⭐'});
    await store.flush();
    remote.offline = true;
    final again = CachedStore(remote, disk);
    expect((await again.channels()).single.name, 'A');
    expect(await all(again, a.id), hasLength(120));
    expect((await again.items(tag: '⭐')).items.single.text, 'n119');
    expect((await again.items(query: 'N77')).items.single.text, 'n77');
    await expectLater(again.sync(), throwsA(isA<http.ClientException>()));
    expect(await all(again, a.id), hasLength(120));
  });

  test('thấy thêm, sửa, xóa từ thiết bị khác và chỉ báo những gì đổi', () async {
    await store.sync();
    final items = await all(store, a.id);
    final added = await remote.addNote(a.id, 'từ máy khác');
    await remote.editText(items[3], 'đã sửa');
    await remote.delete(items[4].id);
    remote.log.addAll([added.id, items[3].id, items[4].id, items[5].id]);
    final changed = store.changed.first;
    await store.sync();
    expect(await changed, {added.id, items[3].id, items[4].id});
    final now = await all(store, a.id);
    expect(now, hasLength(120));
    expect(now.first.text, 'từ máy khác');
    expect((await store.item(items[3].id))!.text, 'đã sửa');
    await store.sync(); // không có gì mới thì không báo
  });

  test('D3: kênh đang mở không thiếu tin khi máy khác thêm nhiều', () async {
    await store.sync();
    final feed = Feed(store, channelId: a.id);
    while (feed.items.length < 120) {
      await feed.loadMore();
    }
    for (var i = 120; i < 520; i++) {
      remote.log.add((await remote.addNote(a.id, 'n$i')).id);
    }
    await store.sync();
    await feed.refresh();
    while (feed.hasMore) {
      await feed.loadMore();
    }
    expect(feed.items.map((i) => i.text), [for (var i = 519; i >= 0; i--) 'n$i']);
  });

  test('ghi xong thấy ngay; xóa rồi khôi phục cả kênh', () async {
    await store.sync();
    final topic = await store.createChannel('T', '💬', parentId: a.id);
    final note = await store.addNote(topic.id, 'mới');
    expect((await store.items(channelId: topic.id)).items.single.id, note.id);
    await store.move(note, a.id);
    expect((await store.items(channelId: topic.id)).items, isEmpty);
    await store.deleteChannel(a.id);
    expect(await store.channels(), isEmpty);
    expect((await store.items()).items, isEmpty);
    await store.restore(a.id);
    expect(await store.channels(), hasLength(2));
    expect(await all(store, a.id), hasLength(121));
    await store.delete(note.id);
    expect(await store.item(note.id), isNull);
    await store.restore(note.id);
    expect((await store.item(note.id))!.channelId, a.id);
  });

  test('kênh bị xóa rồi khôi phục ở máy khác', () async {
    await store.sync();
    await remote.delete(a.id);
    remote.log.add(a.id);
    await store.sync();
    expect(await store.channels(), isEmpty);
    await remote.restore(a.id);
    remote.log.add(a.id);
    await store.sync();
    expect(await all(store, a.id), hasLength(120));
  });

  test('mốc quá cũ hoặc bản sao hỏng thì đọc lại từ đầu', () async {
    await store.sync();
    await remote.addNote(a.id, 'x');
    remote.expired = true;
    await store.sync();
    expect(await all(store, a.id), hasLength(121));
    disk.data = '{"v":1,"channels":[{}]';
    final again = CachedStore(remote, disk);
    expect(await again.channels(), hasLength(1));
    await again.sync();
    expect(again.ready, isTrue);
  });

  test('đăng xuất xóa sạch bản sao', () async {
    await store.sync();
    await store.flush();
    expect(disk.data, isNotNull);
    await store.wipe();
    await store.flush();
    expect(disk.data, isNull);
    expect(store.ready, isFalse);
  });

  test('mục giữ nguyên mọi thuộc tính qua lần ghi ra máy', () {
    final item = Item(
        id: 'i', channelId: 'c', kind: ItemKind.voice, name: 'n', text: 't',
        createdAt: DateTime(2026, 1, 2, 3, 4, 5, 6), mimeType: 'audio/mp4',
        size: 9, truncated: true, aspectRatio: 1.5, replyTo: 'r', albumId: 'b',
        pinned: true, tags: const {'❤️'}, duration: const Duration(seconds: 7),
        hash: 'h', importId: 'm@');
    final back = Item.fromJson(jsonDecode(jsonEncode(item.toJson())) as Map<String, dynamic>);
    expect(back.sameAs(item), isTrue);
    const channel = Channel(id: 'c', name: 'n', emoji: '📁', pinned: true,
        archived: true, folders: {'f'}, importId: 'x', parentId: 'p', topics: true);
    expect(Channel.fromJson(jsonDecode(jsonEncode(channel.toJson())) as Map<String, dynamic>)
        .sameAs(channel), isTrue);
  });
}
