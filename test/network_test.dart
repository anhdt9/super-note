import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:super_note/auth/google_auth.dart';
import 'package:super_note/data/cached_store.dart';
import 'package:super_note/data/drive_store.dart';
import 'package:super_note/data/feed.dart';
import 'package:super_note/data/models.dart';
import 'package:super_note/platform/file_actions_io.dart';
import 'package:super_note/data/note_store.dart';

import 'auth_test.dart' show FakeAuth;

http.Response json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body), status,
    headers: {'content-type': 'application/json; charset=utf-8'});

void main() {
  const short = Duration(milliseconds: 60);
  AuthorizedClient client(http.Client inner) =>
      AuthorizedClient(FakeAuth(), inner, short, short, Duration.zero);
  final url = Uri.parse('https://www.googleapis.com/x');

  test('N1: yêu cầu treo không làm kênh đứng im', () async {
    var hang = true, calls = 0;
    final store = DriveStore(client(MockClient((r) async {
      calls++;
      if (hang) await Completer<void>().future;
      return json({'files': [{'id': 'a', 'createdTime': '2026-01-01T00:00:00Z'}]});
    })));
    final feed = Feed(store, channelId: 'c');
    await feed.loadMore();
    expect(feed.error, isA<http.ClientException>());
    expect((feed.loading, calls), (false, 3));
    hang = false;
    await feed.refresh();
    expect((feed.items.length, feed.error), (1, null));
  });

  test('N1: tự thử lại khi đọc gặp 503, không lặp lại lệnh ghi', () async {
    var calls = 0;
    final c = client(MockClient((r) async => ++calls < 3 ? json({}, 503) : json({'ok': 1})));
    expect((await c.get(url)).statusCode, 200);
    expect(calls, 3);
    calls = 0;
    expect((await c.post(url, body: 'x')).statusCode, 503);
    expect(calls, 1);
  });

  test('N1: dữ liệu ngừng chảy giữa chừng thì báo lỗi, gửi chậm mà đều thì không', () async {
    final stuck = client(MockClient.streaming((_, _) async => http.StreamedResponse(
        (StreamController<List<int>>()..add([1])).stream, 200)));
    await expectLater(stuck.get(url), throwsA(isA<http.ClientException>()));
    final slow = client(MockClient.streaming((r, body) async {
      final bytes = await body.toBytes();
      return http.StreamedResponse(Stream.value(bytes), 200);
    }));
    final request = http.StreamedRequest('POST', url);
    () async {
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        request.sink.add([i]);
      }
      request.sink.close();
    }();
    final response = await slow.send(request);
    expect(await response.stream.toBytes(), [0, 1, 2, 3, 4, 5]);
  });

  Item photo(String? url) => Item(id: 'p', channelId: 'c', kind: ItemKind.photo,
      name: 'p.jpg', text: '', createdAt: DateTime(2026), size: 5, thumbnailUrl: url);

  test('N5: ảnh thu nhỏ hết hạn thì xin link mới; máy chủ bận thì không tải ảnh gốc', () async {
    final asked = <String>[];
    var busy = false;
    final store = DriveStore(client(MockClient((r) async {
      asked.add(r.url.toString());
      if (busy) return http.Response('', 429);
      if (r.url.path == '/cu') return http.Response('', 403);
      if (r.url.path.startsWith('/moi')) return http.Response('anh', 200);
      return json({'id': 'p', 'thumbnailLink': 'https://lh3.googleusercontent.com/moi=s220'});
    })));
    expect(utf8.decode((await store.thumbnail(photo('https://lh3.googleusercontent.com/cu')))!), 'anh');
    expect(asked.last, endsWith('/moi=s800'));
    asked.clear();
    busy = true;
    await expectLater(store.thumbnail(photo('https://lh3.googleusercontent.com/cu')), throwsA(anything));
    expect(asked.where((u) => u.contains('alt=media')), isEmpty);
  });

  test('N8: đọc danh sách thay đổi của Drive', () async {
    late Uri asked;
    final store = DriveStore(MockClient((r) async {
      if (!r.url.path.endsWith('/changes')) return json({'files': [{'id': 'root'}]});
      asked = r.url;
      if (r.url.queryParameters['pageToken'] == 'cu') return json({'error': {'code': 410}}, 410);
      return json({
        'newStartPageToken': '9',
        'changes': [
          {'fileId': 'x', 'removed': true},
          {'fileId': 'y', 'file': {'id': 'y', 'trashed': true}},
          {'fileId': 'k', 'file': {'id': 'k', 'name': 'K', 'parents': ['root'], 'properties': {'superNote': 'channel'}}},
          {'fileId': 'i', 'file': {'id': 'i', 'name': 'I', 'parents': ['k'], 'properties': {'superNote': 'item', 'kind': 'note'}}},
          {'fileId': 'root', 'file': {'id': 'root', 'properties': {'superNote': 'root'}}},
        ]
      });
    }));
    final page = await store.changes('5');
    expect((page.token, page.done), ('9', true));
    expect(page.removed, {'x', 'y'});
    expect((page.channels.single.parentId, page.items.single.channelId), (null, 'k'));
    expect(asked.queryParameters[r'fields'], contains('trashed'));
    await expectLater(store.changes('cu'), throwsA(isA<ChangesExpired>()));
  });

  test('U3: chỉ xóa bản tạm của app, và dọn bản cũ không còn chờ gửi', () async {
    final dir = await Directory.systemTemp.createTemp('tam');
    addTearDown(() => dir.delete(recursive: true));
    File file(String name) => File('${dir.path}/$name')..writeAsStringSync('x');
    UploadSource source(File f, bool temporary) => UploadSource(
        name: 'a', size: 1, mimeType: 'a/b', open: f.openRead, path: f.path, temporary: temporary);
    final mine = file('goc'), temp = file('tam');
    await discardSource(source(mine, false));
    await discardSource(source(temp, true));
    expect((mine.existsSync(), temp.existsSync()), (true, false));
    final old = file('cu'), waiting = file('cho'), fresh = file('moi');
    for (final f in [old, waiting]) {
      f.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 3)));
    }
    await cleanTemporary({waiting.path}, root: dir);
    expect([old, waiting, fresh].map((f) => f.existsSync()), [false, true, true]);
  });
}
