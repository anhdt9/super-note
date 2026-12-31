import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:super_note/data/demo_store.dart';
import 'package:super_note/data/models.dart';
import 'package:super_note/data/telegram_sync.dart';

final token = '1:${'a' * 35}';
const groupId = -1000000000005;

class MemorySecret implements SecretStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> clear() async => value = null;
}

/// Máy chủ Telegram giả: trả từng lượt tin rồi giữ kết nối chờ.
class FakeTelegram {
  final batches = <List<Map<String, dynamic>>>[];
  final offsets = <Object?>[];
  final calls = <String>[];
  var _id = 100;
  final idle = Completer<void>();
  Object? failOnce;

  void send(List<Map<String, dynamic>> updates) => batches
      .add([for (final u in updates) {'update_id': _id++, ...u}]);

  http.Client client() => MockClient((request) async {
        final path = request.url.path;
        if (path.contains('/file/')) return http.Response.bytes([1, 2, 3], 200);
        final method = path.split('/').last;
        calls.add(method);
        final body = jsonDecode(request.body) as Map;
        Object? result;
        switch (method) {
          case 'getMe':
            result = {'username': 'thu_bot'};
          case 'getChatAdministrators':
            result = [{'status': 'creator', 'user': {'id': 7}}];
          case 'getFile':
            result = {'file_path': 'photos/file_1.jpg', 'file_size': 3};
          case 'getCustomEmojiStickers':
            result = [{'emoji': '🔥'}];
          case 'getUpdates':
            offsets.add(body['offset']);
            if (failOnce case final e?) {
              failOnce = null;
              throw e;
            }
            if (batches.isEmpty) {
              if (!idle.isCompleted) idle.complete();
              await Completer<void>().future;
            }
            result = batches.removeAt(0);
        }
        return http.Response(jsonEncode({'ok': true, 'result': result}), 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      });
}

Map<String, dynamic> msg(int id, Map<String, dynamic> extra,
        {int chat = groupId, int from = 7}) =>
    {
      'message_id': id, 'date': 1000 + id,
      'chat': {'id': chat, 'title': 'Nhóm', 'type': 'supergroup', 'is_forum': true},
      'from': {'id': from, 'first_name': from == 7 ? 'Tôi' : 'Lan'},
      ...extra,
    };

void main() {
  late DemoStore store;
  late FakeTelegram telegram;
  late TelegramSync sync;
  late Channel main_;

  setUp(() async {
    TelegramSync.pause = Duration.zero;
    store = DemoStore(seed: false);
    main_ = await store.createChannel('Nhóm', '👥', importId: 'tg5', topics: true);
    telegram = FakeTelegram();
    sync = TelegramSync(store, MemorySecret(), client: telegram.client);
  });
  tearDown(() => sync.dispose());

  Future<List<Item>> run() async {
    await sync.connect(token);
    await telegram.idle.future.timeout(const Duration(seconds: 5));
    return (await store.items()).items.reversed.toList();
  }

  test('mã nhóm khớp với bản export', () {
    expect(TelegramSync.exportChatId(groupId), '0000000005');
    expect(TelegramSync.exportChatId(-1001234567890), '1234567890');
    expect(TelegramSync.exportChatId(-42), '42');
    expect(TelegramSync.exportChatId(42), '42');
  });

  test('chữ có định dạng lồng nhau, emoji và link', () {
    expect(
        botText('😀 đậm nghiêng xem đây', [
          {'type': 'bold', 'offset': 3, 'length': 11},
          {'type': 'italic', 'offset': 7, 'length': 7},
          {'type': 'text_link', 'offset': 19, 'length': 3, 'url': 'https://a.b'},
        ]),
        '😀 **đậm __nghiêng__** xem đây (https://a.b)');
    expect(botText('a\nb', [{'type': 'blockquote', 'offset': 0, 'length': 3}]),
        '> a\n> b');
  });

  group('nhận tin', () {
    late Channel chat;
    setUp(() async {
      chat = await store.createChannel('Nhóm', '👥', importId: 'tg0000000005', topics: true);
    });

    test('chữ, ảnh, trả lời, người gửi, chủ đề, sửa, ghim, cảm xúc', () async {
      final topic = {'is_topic_message': true, 'message_thread_id': 10};
      telegram.send([
        {'message': msg(1, {'text': 'của tôi'})},
        {'message': msg(2, {'text': 'của Lan', 'reply_to_message': {'message_id': 1}}, from: 8)},
        {'message': msg(10, {...topic, 'forum_topic_created': {'name': 'Mới', 'icon_custom_emoji_id': '9'}})},
        {'message': msg(11, {...topic, 'caption': 'chú thích', 'media_group_id': 'x',
          'reply_to_message': {'message_id': 10, 'forum_topic_created': {'name': 'Mới'}},
          'photo': [{'file_id': 's', 'file_size': 1}, {'file_id': 'b', 'file_size': 3}]})},
        {'message': msg(12, {'new_chat_members': <Object>[]})},
      ]);
      telegram.send([
        {'edited_message': msg(1, {'text': 'đã sửa'})},
        {'edited_message': msg(11, {...topic, 'caption': 'chú thích mới',
          'photo': [{'file_id': 'b', 'file_size': 3}]})},
        {'message': msg(13, {'pinned_message': {'message_id': 1}})},
        {'message_reaction': {'chat': {'id': groupId}, 'message_id': 11,
          'old_reaction': <Object>[], 'new_reaction': [{'type': 'emoji', 'emoji': '❤'}]}},
        {'message': msg(14, {...topic, 'forum_topic_edited': {'name': 'Tên khác'}})},
      ]);
      final items = await run();
      expect(sync.skipped, isEmpty);
      expect(items, hasLength(3));
      expect((items[0].text, items[0].sender, items[0].pinned, items[0].importId),
          ('đã sửa', null, true, '0000000005/1'));
      expect((items[1].sender, items[1].body, items[1].replyTo),
          ('Lan', 'của Lan', items[0].id));
      final photo = items[2];
      expect((photo.text, photo.kind, photo.size, photo.replyTo),
          ('chú thích mới', ItemKind.photo, 3, null));
      expect(photo.tags, {'❤️'});
      expect(photo.albumId, isNotNull);
      final t = (await store.channels()).last;
      expect((t.name, t.emoji, t.parentId, t.importId),
          ('Tên khác', '🔥', chat.id, 'tg0000000005/10'));
      expect(photo.channelId, t.id);
      expect(photo.createdAt, DateTime.fromMillisecondsSinceEpoch(1011 * 1000));
    });

    test('nhận lại hoặc đã nhập từ export thì không trùng', () async {
      await store.addNote(chat.id, '**Lan**\ncũ', importId: '0000000005/1@');
      telegram.send([{'message': msg(1, {'text': 'cũ'}, from: 8)}]);
      telegram.send([{'message': msg(2, {'text': 'mới'})}]);
      telegram.send([{'message': msg(2, {'text': 'mới'})}]);
      final items = await run();
      expect(items.map((i) => i.body).toSet(), {'cũ', 'mới'});
      expect(items, hasLength(2));
      expect(telegram.offsets, [null, 101, 102, 103]);
    });

    test('đứt mạng thì thử lại, không lộ mã bot', () async {
      telegram.failOnce = http.ClientException('lỗi',
          Uri.parse('https://api.telegram.org/bot$token/getUpdates'));
      final errors = <String>{};
      sync.addListener(() => errors.addAll([?sync.error]));
      telegram.send([{'message': msg(1, {'text': 'a'})}]);
      expect(await run(), hasLength(1));
      expect(errors, isNotEmpty);
      expect(errors.join(), isNot(contains(token)));
      expect(sync.error, isNull);
    });

    test('file quá 20 MB được ghi vào danh sách, tin sau vẫn nhận', () async {
      telegram.send([
        {'message': msg(1, {'video': {'file_id': 'v', 'file_name': 'to.mp4', 'file_size': 30 << 20}})},
        {'message': msg(2, {'text': 'sau'})},
      ]);
      expect((await run()).single.text, 'sau');
      expect(sync.skipped.single, contains('to.mp4'));
    });
  });

  test('nhóm lạ bị bỏ qua tới khi được cho phép', () async {
    telegram.send([{'message': msg(1, {'text': 'spam'}, chat: -1009999999999)}]);
    expect(await run(), isEmpty);
    expect(sync.pending.keys, ['9999999999']);
    expect(await store.channels(), hasLength(1));
    await sync.allow('9999999999');
    expect((await store.channels()).last.importId, 'tg9999999999');
    expect((sync.pending.isEmpty, main_.importId), (true, 'tg5'));
  });

  test('mã sai dạng bị từ chối', () {
    expect(sync.connect('abc'), throwsFormatException);
  });
}
