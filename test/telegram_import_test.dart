import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:super_note/data/demo_store.dart';
import 'package:super_note/data/models.dart';
import 'package:super_note/data/telegram_import.dart';

Map<String, dynamic> msg(int id, int time, Map<String, dynamic> extra) => {
      'id': id, 'type': 'message', 'date': '2020-01-01T00:00:00',
      'date_unixtime': '$time', 'from': 'Tôi', 'from_id': 'user1',
      'text': '', ...extra,
    };

final export = {
  'personal_information': {'user_id': 1},
  'chats': {
    'list': [
      {
        'type': 'saved_messages', 'id': 1,
        'messages': [
          msg(1, 1000, {'text_entities': [
            {'type': 'bold', 'text': 'Đậm'},
            {'type': 'plain', 'text': ' xem '},
            {'type': 'text_link', 'text': 'đây', 'href': 'https://a.b'},
          ]}),
          msg(2, 1000, {'text': 'trả lời', 'reply_to_message_id': 1}),
          msg(3, 2000, {'photo': 'photos/a.jpg', 'text': 'chú thích'}),
          msg(4, 2000, {'photo': 'photos/b.jpg'}),
          msg(5, 3000, {'file': 'voice/v.ogg', 'media_type': 'voice_message',
              'mime_type': 'audio/ogg', 'duration_seconds': 7}),
          msg(6, 4000, {'file': '(File not included. Change data exporting settings to download.)',
              'file_name': 'to.zip'}),
          msg(7, 5000, {'file': '../../bi-mat.txt'}),
          msg(8, 6000, {'location_information': {'latitude': 1.5, 'longitude': 2.5}}),
          {'id': 9, 'type': 'service', 'date': '2020-01-01T00:00:00', 'action': 'pin_message', 'message_id': 1},
        ],
      },
      {
        'type': 'personal_chat', 'id': 2, 'name': 'Lan',
        'messages': [
          msg(1, 10, {'text': 'chào', 'from': 'Lan', 'from_id': 'user2'}),
          msg(2, 20, {'text': 'ừ'}),
        ],
      },
      {
        'type': 'private_supergroup', 'id': 9, 'name': 'Nhóm',
        'messages': [
          {'id': 1, 'type': 'service', 'date': '2020-01-01T00:00:00', 'action': 'topic_created', 'title': 'Cũ'},
          {'id': 2, 'type': 'service', 'date': '2020-01-01T00:00:00', 'action': 'topic_edit', 'new_title': 'Nhật ký', 'reply_to_message_id': 1},
          msg(3, 100, {'text': 'trong chủ đề', 'reply_to_message_id': 1, 'from': 'Nhóm', 'from_id': 'channel9'}),
          msg(4, 200, {'text': 'trả lời tiếp', 'reply_to_message_id': 3}),
          msg(5, 300, {'text': 'phần chung'}),
        ],
      },
      {'type': 'personal_chat', 'id': 3, 'name': 'Trống', 'messages': <Object>[]},
    ]
  }
};

class FlakyStore extends DemoStore {
  FlakyStore() : super(seed: false);
  int calls = 0;

  @override
  Future<Item> addNote(String channelId, String text,
      {String? replyTo, DateTime? createdAt, String? importId, bool pinned = false}) async {
    final item = await super.addNote(channelId, text, replyTo: replyTo,
        createdAt: createdAt, importId: importId, pinned: pinned);
    // Drive đã nhận nhưng phản hồi bị mất.
    if (++calls == 1) throw http.ClientException('đứt mạng');
    return item;
  }
}

void main() {
  late Directory dir;
  setUp(() async {
    TelegramImport.firstPause = Duration.zero;
    dir = await Directory.systemTemp.createTemp('tg_test');
    Future<void> write(String name, List<int> bytes) =>
        File(p.join(dir.path, name)).create(recursive: true).then((f) => f.writeAsBytes(bytes));
    await write('photos/a.jpg', [1]);
    await write('photos/b.jpg', [2, 2]);
    await write('voice/v.ogg', [3, 3, 3]);
    await write('result.json', utf8.encode(jsonEncode(export)));
  });
  tearDown(() => dir.delete(recursive: true));

  test('đọc đúng chữ, media, album, ghim, người gửi', () async {
    final chats = await readTelegramExport(dir.path);
    expect(chats.map((c) => c.name), ['Tin nhắn đã lưu', 'Lan', 'Nhóm']);
    final m = chats[0].messages;
    expect(m[0].text, '**Đậm** xem đây (https://a.b)');
    expect((m[0].pinned, m[1].pinned), (true, false));
    expect(m[1].at.isAfter(m[0].at), isTrue);
    expect(m[2].album, isNotNull);
    expect(m[3].album, m[2].album);
    expect((m[4].kind, m[4].duration, m[4].album), (ItemKind.voice, const Duration(seconds: 7), null));
    expect(m[5].text, contains('to.zip'));
    expect(m[6].file, isNull, reason: 'không đọc file ngoài thư mục export');
    expect(m[7].text, contains('q=1.5,2.5'));
    expect(chats[0].missing, 2);
    expect(chats[1].messages.map((m) => m.text), ['**Lan**\nchào', 'ừ']);
  });

  test('nhập lên kho, chạy lại không trùng', () async {
    final store = DemoStore(seed: false);
    final chats = await readTelegramExport(dir.path);
    final first = TelegramImport(store, chats);
    await first.run();
    expect((first.error, first.done, first.failed, first.finished), (null, 13, 0, true));
    await TelegramImport(store, chats).run();
    final channels = await store.channels();
    expect(channels, hasLength(4));
    final group = channels[2], topic = channels[3];
    expect((group.topics, topic.name, topic.parentId), (true, 'Nhật ký', group.id));
    final inTopic = (await store.items(channelId: topic.id)).items;
    expect(inTopic.map((i) => i.text), ['trả lời tiếp', 'trong chủ đề']);
    expect((inTopic[0].replyTo, inTopic[1].replyTo), (inTopic[1].id, null));
    expect((await store.items(channelId: group.id)).items.single.text, 'phần chung');
    final items = (await store.items(channelId: channels[0].id)).items.reversed.toList();
    expect(items, hasLength(8));
    expect(items[0].pinned, isTrue);
    expect(items[1].replyTo, items[0].id);
    expect(items[2].createdAt, DateTime.fromMillisecondsSinceEpoch(2000 * 1000));
    expect((items[2].text, items[2].name, items[3].size), ('chú thích', 'a.jpg', 2));
  });

  test('cảm xúc, tên và biểu tượng chủ đề, tin của người khác', () async {
    final data = jsonDecode(jsonEncode(export)) as Map<String, dynamic>;
    final list = (data['chats'] as Map)['list'] as List;
    ((list[1] as Map)['messages'] as List)[0]['reactions'] = [
      {'type': 'emoji', 'emoji': '❤', 'count': 1}
    ];
    final chats = parseTelegramExport(data, '.', topicNames: {
      '9': {'1': ['Tên mới', '🔥'], '99': ['không có', '🔥']}
    });
    expect(chats.last.topics, {1: 'Tên mới'});
    final store = DemoStore();
    await TelegramImport(store, chats.sublist(1)).run();
    final channels = await store.channels();
    final topic = channels.singleWhere((c) => c.name == 'Tên mới');
    expect(topic.emoji, '🔥');
    final lan = channels.singleWhere((c) => c.name == 'Lan');
    final item = (await store.items(channelId: lan.id))
        .items
        .singleWhere((i) => i.body == 'chào');
    expect(item.sender, 'Lan');
    expect(item.tags, {'❤️'});
    await store.setTags(item, {}); // lần trước gắn không được
    final again = TelegramImport(store, chats.sublist(1));
    await again.run();
    expect(again.finished, isTrue);
    final items = (await store.items(channelId: lan.id)).items;
    expect(items, hasLength(2));
    expect(items.singleWhere((i) => i.body == 'chào').tags, {'❤️'});
  });

  test('đối chiếu: khớp sau khi nhập, thấy tin mất, sửa và nằm sai chỗ', () async {
    final chats = parseTelegramExport(export, '.');
    final store = DemoStore(seed: false);
    final job = TelegramImport(store, chats.sublist(1));
    await job.run();
    await job.verify();
    expect(job.error, isNull);
    expect(job.problems, isEmpty);
    expect(job.checked, job.total);

    final lan = (await store.channels()).singleWhere((c) => c.name == 'Lan');
    final items = (await store.items(channelId: lan.id)).items;
    await store.setPinned(items.first, true);
    final group = (await store.channels()).singleWhere((c) => c.name == 'Nhật ký');
    final reply = (await store.items(channelId: group.id)).items.singleWhere((i) => i.replyTo != null);
    await store.setReplyTo(reply, null);
    await store.delete(items.last.id);
    await job.verify();
    expect(job.problems, hasLength(3));
    expect(job.problems!.join(), allOf(contains('khác ghim'), contains('có 0 bản'), contains('sai tin được trả lời')));
    await job.run();
    await job.verify();
    expect(job.problems, hasLength(1)); // tin mất và trả lời đã được bù
  });

  test('bản export một nhóm: nhận ra tin của mình nhờ mã người dùng', () {
    final chat = parseTelegramExport({
      'type': 'private_supergroup', 'id': 5, 'name': 'Nhóm',
      'messages': [
        msg(1, 100, {'text': 'của tôi'}),
        msg(2, 200, {'text': 'của Lan', 'from': 'Lan', 'from_id': 'user2'}),
        msg(3, 300, {'text': 'ẩn', 'from': null, 'from_id': 'user3'}),
      ],
    }, '.', topicNames: {'me': 1}).single;
    expect(chat.messages.map((m) => m.incoming), [false, true, true]);
    expect(chat.messages.last.text, contains('Tài khoản đã xóa'));
  });

  test('phần chung có tên riêng, chủ đề thiếu tin tạo', () {
    final chat = parseTelegramExport({
      'type': 'private_supergroup', 'id': 5, 'name': 'Nhóm',
      'messages': [
        {'id': 2, 'type': 'service', 'date': '2020-01-01T00:00:00', 'action': 'topic_created', 'title': 'A'},
        msg(3, 100, {'text': 'chung'}),
        msg(4, 200, {'text': 'riêng', 'reply_to_message_id': 2}),
        msg(8, 300, {'text': 'lạc', 'reply_to_message_id': 7}),
      ],
    }, '.', topicNames: {'5': {'1': ['Phí', '💬'], '7': ['B', '🔥'], '6': ['C', '🔥']}}).single;
    expect(chat.topics, {2: 'A', 7: 'B', 1: 'Phí'});
    expect(chat.messages.map((m) => m.topic), [1, 2, 7]);
  });

  test('mất phản hồi giữa chừng: thử lại mà không tạo bản thứ hai', () async {
    final store = FlakyStore();
    final job = TelegramImport(store, [(await readTelegramExport(dir.path))[1]]);
    await job.run();
    expect((job.done, job.failed), (2, 0));
    expect((await store.items()).items, hasLength(2));
  });

  test('chọn nhầm thư mục thì báo rõ', () {
    expect(readTelegramExport(p.join(dir.path, 'photos')), throwsFormatException);
  });
}
