import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:super_note/data/drive_store.dart';
import 'package:super_note/data/models.dart';
import 'package:super_note/data/note_store.dart';

http.Response json(Object body, [Map<String, String> headers = const {}]) =>
    http.Response(jsonEncode(body), 200, headers: {
      'content-type': 'application/json; charset=utf-8',
      ...headers,
    });

/// Luật thật của Drive, từng làm hỏng việc gắn cảm xúc và chia thư mục.
void checkKeys(Object? properties) {
  for (final MapEntry(:key, :value) in (properties as Map).entries) {
    expect(key, matches(RegExp(r'^[A-Za-z0-9.!@$%^&*()\-_/]+$')));
    expect(utf8.encode('$key${value ?? ''}').length, lessThanOrEqualTo(124));
  }
}

void main() {
  test('tên thư mục và cảm xúc hợp lệ với Drive', () async {
    final store = DriveStore(MockClient((r) async {
      if (r.method == 'GET') return json({'id': 'c', 'name': 'x'});
      final properties = (jsonDecode(r.body) as Map)['properties'];
      checkKeys(properties);
      return json({'id': 'c', 'name': 'x', 'properties': properties});
    }));
    final folders = {'Công việc: 50%', 'ộ' * 24};
    final channel = await store.updateChannel(
        Channel(id: 'c', name: 'x', emoji: '📁', folders: folders));
    expect(channel.folders, folders);
    final item = Item(id: 'i', channelId: 'c', kind: ItemKind.note, name: '',
        text: '', createdAt: DateTime(2026));
    expect((await store.setTags(item, {'❤️', '😁'})).tags, {'❤️', '😁'});
  });

  test('tạo thư mục gốc đúng một lần rồi liệt kê kênh', () async {
    var created = 0;
    final store = DriveStore(MockClient((r) async {
      if (r.method == 'POST') {
        created++;
        return json({'id': 'root'});
      }
      final q = r.url.queryParameters['q']!;
      if (q.contains("value='root'")) return json({'files': []});
      expect(q, contains("value='channel'"));
      return json({
        'files': [
          {'id': 'c1', 'name': 'Nhà', 'parents': ['root'], 'properties': {'emoji': '🏠'}},
          {'id': 't1', 'name': 'Bếp', 'parents': ['c1']},
          {'id': 'x', 'name': 'Lạc', 'parents': ['khac']},
        ]
      });
    }));
    final channels = await store.channels();
    expect(channels.first.emoji, '🏠');
    expect(channels.map((c) => c.parentId), [null, 'c1', null]);
    await store.channels();
    expect(created, 1);
  });

  test('tìm kiếm: thoát ký tự đặc biệt, không kèm orderBy', () async {
    late Uri url;
    final store = DriveStore(MockClient((r) async {
      url = r.url;
      return json({'files': []});
    }));
    await store.items(query: r"a' or name\", kinds: {ItemKind.link});
    expect(url.queryParameters['q'], contains(r"fullText contains 'a\' or name\\'"));
    expect(url.queryParameters['q'], contains("value='link'"));
    expect(url.queryParameters.containsKey('orderBy'), isFalse);
    await store.items(channelId: 'c');
    expect(url.queryParameters['orderBy'], 'createdTime desc');
  });

  test('ghi chú dài: xem trước bị cắt, nội dung đầy đủ nằm trong file', () async {
    late http.Request request;
    final store = DriveStore(MockClient((r) async {
      request = r;
      return json({'id': 'n', 'createdTime': '2026-01-01T00:00:00Z'});
    }));
    final text = 'ạ' * 5000;
    await store.addNote('c', text);
    final parts = request.body;
    final metadata = jsonDecode(RegExp(r'\{.*\}').firstMatch(parts)![0]!) as Map;
    expect((metadata['description'] as String).length, DriveStore.maxPreview);
    expect(metadata['properties']['long'], '1');
    expect(metadata['parents'], ['c']);
    expect(parts, contains(base64.encode(utf8.encode(text)).substring(0, 200)));
  });

  test('file lớn tải theo khúc, có tiến độ và hủy được', () async {
    const size = 9 * 1024 * 1024;
    final ranges = <String>[];
    final store = DriveStore(MockClient((r) async {
      if (r.method == 'POST') {
        return json({}, {'location': 'https://www.googleapis.com/upload/x'});
      }
      ranges.add(r.headers['content-range'] ?? r.headers['Content-Range']!);
      if (ranges.length < 3) return http.Response('', 308);
      return json({
        'id': 'f', 'name': 'v.mp4', 'mimeType': 'video/mp4', 'size': '$size',
        'createdTime': '2026-01-01T00:00:00Z', 'properties': {'kind': 'video'},
      });
    }));
    final source = UploadSource(
      name: 'v.mp4',
      size: size,
      mimeType: 'video/mp4',
      open: () => Stream.fromIterable(
          List.generate(9, (_) => List.filled(1024 * 1024, 1))),
    );
    var sent = 0;
    final item = await store.upload('c', source, onProgress: (s) => sent = s);
    expect(item.kind, ItemKind.video);
    expect(sent, size);
    expect(ranges, hasLength(3));

    await expectLater(store.upload('c', source, isCancelled: () => true),
        throwsA(isA<UploadCancelled>()));
  });

  test('gỡ nhãn và thư mục bằng cách gửi null', () async {
    final bodies = <Map>[];
    final store = DriveStore(MockClient((r) async {
      if (r.method == 'GET') {
        return json({'id': 'c', 'name': 'x', 'properties': {'f.Q8Wp': '1'}});
      }
      bodies.add(jsonDecode(r.body) as Map);
      return json({'id': 'c', 'name': 'x', 'properties': {'f.TeG7m2k': '1', 't.4q2Q': '1'}});
    }));
    final channel = await store.updateChannel(const Channel(
        id: 'c', name: 'x', emoji: '📁', folders: {'Mới'}));
    expect(bodies[0]['properties'],
        {'emoji': '📁', 'pinned': null, 'archived': null, 'f.Q8Wp': null, 'f.TeG7m2k': '1'});
    expect(channel.folders, {'Mới'});
    final item = await store.item('c');
    await store.setTags(
        Item(id: 'i', channelId: 'c', kind: item!.kind, name: '', text: '',
            createdAt: DateTime(2026), tags: const {'👍'}),
        {'⭐'});
    expect(bodies[1]['properties'], {'t.8J-RjQ': null, 't.4q2Q': '1'});
  });

  test('chuyển tiếp: bản sao không mang theo ghim và trả lời', () async {
    final sent = <Map>[];
    final store = DriveStore(MockClient((r) async {
      sent.add(jsonDecode(r.body) as Map);
      return json({'id': 'n', 'properties': {
        if (sent.length == 1) ...{'pinned': '1', 'replyTo': 'z'}
      }});
    }));
    final copy = await store.copyTo(
        Item(id: 'i', channelId: 'a', kind: ItemKind.note, name: 'n', text: 't',
            createdAt: DateTime(2026), pinned: true, replyTo: 'z'),
        'b');
    expect(sent[0]['parents'], ['b']);
    expect(sent[1]['properties'], {'pinned': null, 'replyTo': null});
    expect((copy.pinned, copy.replyTo), (false, null));
  });

  test('xóa là đưa vào thùng rác, không xóa hẳn', () async {
    late http.Request request;
    final store = DriveStore(MockClient((r) async {
      request = r;
      return json({'id': 'x'});
    }));
    await store.delete('x');
    expect(request.method, 'PATCH');
    expect(jsonDecode(request.body), {'trashed': true});
  });
}
