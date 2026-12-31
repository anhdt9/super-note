import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart' show md5;
import 'package:flutter/foundation.dart';
import 'package:googleapis/drive/v3.dart' show DetailedApiRequestError;
import 'package:http/http.dart' show ClientException;
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;

import '../auth/google_auth.dart';
import 'models.dart';
import 'note_store.dart';

class TgMessage {
  const TgMessage({
    required this.id,
    required this.at,
    required this.text,
    this.file,
    this.fileName,
    this.mimeType,
    this.kind,
    this.duration,
    this.size = 0,
    this.replyTo,
    this.album,
    this.pinned = false,
    this.missingFile = false,
    this.topic,
    this.incoming = false,
    this.reactions = const {},
  });

  final Set<String> reactions;

  /// Do người khác gửi; [text] mở đầu bằng tên người đó.
  final bool incoming;

  /// Mã chủ đề chứa tin; null nếu nằm ở phần chung.
  final int? topic;
  final int id;
  final DateTime at;
  final String text;

  /// Đường dẫn đầy đủ tới file trong bản export; null nếu chỉ có chữ.
  final String? file;
  final String? fileName, mimeType;
  final ItemKind? kind;
  final Duration? duration;
  final int size;
  final int? replyTo;
  final String? album;
  final bool pinned, missingFile;
}

class TgChat {
  const TgChat(this.id, this.name, this.emoji, this.messages,
      [this.topics = const {}, this.topicEmojis = const {}]);

  /// Biểu tượng của chủ đề, nếu biết.
  final Map<int, String> topicEmojis;

  /// Mã chủ đề và tên mới nhất của nó.
  final Map<int, String> topics;
  final String id, name, emoji;
  final List<TgMessage> messages;

  int get bytes => messages.fold(0, (sum, m) => sum + m.size);
  int get missing => messages.where((m) => m.missingFile).length;
  String get importId => 'tg$id';
}

/// Bản export ghi việc đổi tên chủ đề mà không ghi là chủ đề nào, và biểu tượng
/// chỉ là mã số. File này, nếu có trong thư mục export, cho biết tên và biểu
/// tượng đúng: `{"<mã nhóm>": {"<mã chủ đề>": ["tên", "🔥"]}}`. Bản export của
/// riêng một nhóm không ghi mình là ai, nên có thể thêm `"me": <mã người dùng>`.
const topicNamesFile = 'super_note_topics.json';

/// Đọc thư mục Telegram Desktop xuất ra ở dạng JSON.
Future<List<TgChat>> readTelegramExport(String folder) => Isolate.run(() {
      final file = File(p.join(folder, 'result.json'));
      if (!file.existsSync()) {
        throw const FormatException(
            'Không thấy result.json trong thư mục này. Khi xuất từ Telegram hãy '
            'chọn định dạng JSON.');
      }
      final data = file
          .openSync()
          .let((f) {
            try {
              return utf8.decoder
                  .fuse(json.decoder)
                  .convert(f.readSync(f.lengthSync()));
            } finally {
              f.closeSync();
            }
          });
      final names = File(p.join(folder, topicNamesFile));
      return parseTelegramExport(data as Map<String, dynamic>, folder,
          topicNames: names.existsSync()
              ? jsonDecode(names.readAsStringSync()) as Map<String, dynamic>
              : const {});
    });

extension<T> on T {
  R let<R>(R Function(T) f) => f(this);
}

List<TgChat> parseTelegramExport(Map<String, dynamic> data, String folder,
    {Map<String, dynamic> topicNames = const {}}) {
  final me = (data['personal_information'] as Map?)?['user_id'] ??
      topicNames['me'];
  final chats = data['messages'] is List
      ? [data]
      : [
          for (final group in ['chats', 'left_chats'])
            ...((data[group] as Map?)?['list'] as List? ?? const [])
        ];
  return [
    for (final chat in chats.cast<Map<String, dynamic>>())
      if (_parseChat(chat, folder, me == null ? null : 'user$me',
              topicNames['${chat['id']}'] as Map<String, dynamic>? ?? const {})
          case final parsed when parsed.messages.isNotEmpty)
        parsed
  ];
}

TgChat _parseChat(Map<String, dynamic> chat, String folder, String? me,
    Map<String, dynamic> topicNames) {
  final type = chat['type'] as String? ?? '';
  final id = '${chat['id']}';
  final saved = type == 'saved_messages';
  final channel = type.endsWith('channel');
  final raw = (chat['messages'] as List? ?? const []).cast<Map<String, dynamic>>();
  final pinned = {
    for (final m in raw)
      if (m['action'] == 'pin_message') m['message_id']
  };

  // Tin trong một chủ đề trỏ về tin tạo chủ đề, trực tiếp hoặc qua chuỗi trả lời.
  final topics = <int, String>{
    for (final m in raw)
      if (m['action'] == 'topic_created')
        m['id'] as int: m['title'] as String? ?? 'Chủ đề'
  };
  // Tin tạo chủ đề có thể thiếu trong bản export dù tin trả lời vẫn còn.
  final ids = {for (final m in raw) m['id']};
  if (topics.isNotEmpty) {
    for (final m in raw) {
      if (m['reply_to_message_id'] case final int to
          when !ids.contains(to) && topicNames.containsKey('$to')) {
        topics[to] = 'Chủ đề';
      }
    }
  }
  final topicOf = <int, int?>{for (final t in topics.keys) t: t};
  for (final m in raw) {
    if (topics.isEmpty) break;
    final to = m['reply_to_message_id'] ?? m['message_id'];
    topicOf.putIfAbsent(m['id'] as int, () => topicOf[to]);
    final topic = topicOf[m['id']], title = m['new_title'];
    if (m['action'] == 'topic_edit' && topic != null && title is String &&
        title.isNotEmpty) {
      topics[topic] = title;
    }
  }

  final topicEmojis = <int, String>{};
  // Phần chung của Telegram là chủ đề số 1 và có thể được đặt tên riêng.
  final general =
      topics.isNotEmpty && !topics.containsKey(1) && topicNames['1'] != null
          ? 1
          : null;
  if (general != null) topics[general] = 'Chung';
  for (final id in topics.keys) {
    if (topicNames['$id'] case [final String name, final String emoji]) {
      topics[id] = name;
      topicEmojis[id] = emoji;
    }
  }

  // Bản export không ghi mã album, nhưng các ảnh của một album luôn có cùng
  // giây gửi, cùng người gửi và nằm liền nhau.
  final albums = <int, String>{};
  List<Map<String, dynamic>> run = [];
  void closeRun() {
    if (run.length > 1) {
      for (final m in run) {
        albums[m['id'] as int] = 'tg$id-${run.first['id']}';
      }
    }
    run = [];
  }

  for (final m in raw) {
    final visual = m['photo'] != null || m['media_type'] == 'video_file';
    if (!visual) {
      closeRun();
      continue;
    }
    if (run.isNotEmpty &&
        (run.last['date'] != m['date'] ||
            run.last['from_id'] != m['from_id'] ||
            topicOf[run.last['id']] != topicOf[m['id']] ||
            run.length == 10)) {
      closeRun();
    }
    run.add(m);
  }
  closeRun();

  final messages = <TgMessage>[];
  var lastSecond = -1, inSecond = 0;
  for (final m in raw) {
    if (m['type'] != 'message') continue;
    final seconds = int.tryParse('${m['date_unixtime']}') ??
        DateTime.parse(m['date'] as String).millisecondsSinceEpoch ~/ 1000;
    // Giữ đúng thứ tự cho các tin gửi trong cùng một giây.
    inSecond = seconds == lastSecond ? (inSecond + 1).clamp(0, 999) : 0;
    lastSecond = seconds;
    messages.add(parseTelegramMessage(
      m,
      folder,
      at: DateTime.fromMillisecondsSinceEpoch(seconds * 1000 + inSecond),
      topic: topicOf[m['id']] ?? general,
      // Gửi ẩn danh trong nhóm thì người gửi chính là nhóm.
      sender: !saved &&
              !channel &&
              m['from_id'] != 'channel$id' &&
              (me == null || m['from_id'] != me)
          // Tài khoản đã xóa thì bản export không còn tên.
          ? m['from'] as String? ?? 'Tài khoản đã xóa'
          : null,
      album: albums[m['id']],
      pinned: pinned.contains(m['id']),
    ));
  }
  return TgChat(
      id,
      saved ? 'Tin nhắn đã lưu' : chat['name'] as String? ?? 'Không tên',
      saved
          ? '🔖'
          : channel
              ? '📢'
              : type.contains('group')
                  ? '👥'
                  : type == 'bot_chat'
                      ? '🤖'
                      : '👤',
      messages,
      topics,
      topicEmojis);
}

TgMessage parseTelegramMessage(Map<String, dynamic> m, String folder,
    {required DateTime at,
    String? sender,
    String? album,
    int? topic,
    bool allowEmpty = false,
    required bool pinned}) {
  final media = m['media_type'] as String?;
  final reference = (m['photo'] ?? m['file']) as String?;
  String? path;
  var size = 0;
  if (reference != null) {
    // Chỉ nhận file nằm trong chính thư mục export.
    final full = p.normalize(p.join(folder, reference));
    if (p.isWithin(folder, full)) {
      final stat = FileStat.statSync(full);
      if (stat.type == FileSystemEntityType.file) {
        path = full;
        size = stat.size;
      }
    }
  }
  final fileName = m['file_name'] as String? ??
      (path == null ? null : p.basename(path));
  final mime = path == null
      ? null
      : m['mime_type'] as String? ??
          lookupMimeType(path) ??
          'application/octet-stream';

  final extras = <String>[
    if (sender != null) '**$sender**',
    if (m['forwarded_from'] != null) '↪ Chuyển tiếp từ ${m['forwarded_from']}',
  ];
  final body = telegramText(m['text_entities'] ?? m['text']);
  final details = <String>[
    if (body.isNotEmpty) body,
    if (m['location_information'] case final Map l)
      '📍 ${[
        ?m['place_name'],
        ?m['address'],
        'https://maps.google.com/?q=${l['latitude']},${l['longitude']}',
      ].join('\n')}',
    if (m['contact_information'] case final Map c)
      '👤 ${[
        c['first_name'],
        c['last_name']
      ].where((s) => s != null && s != '').join(' ')}\n${c['phone_number'] ?? ''}',
    if (m['poll'] case final Map poll)
      '📊 ${telegramText(poll['question'])}\n${[
        for (final a in (poll['answers'] as List? ?? const []).cast<Map>())
          '• ${telegramText(a['text'])} (${a['voters'] ?? 0})'
      ].join('\n')}',
  ];
  if (reference != null && path == null) {
    details.add('⚠️ Bản export không kèm tệp${fileName == null ? '' : ': $fileName'}');
  } else if (reference == null && details.isEmpty && !allowEmpty) {
    details.add('⚠️ Loại tin nhắn này chưa nhập được');
  }

  return TgMessage(
    id: m['id'] as int,
    at: at,
    text: [...extras, ...details].join('\n'),
    file: path,
    fileName: fileName,
    mimeType: mime,
    kind: path == null
        ? null
        : switch (media) {
            'voice_message' => ItemKind.voice,
            'audio_file' => ItemKind.audio,
            'video_file' || 'video_message' || 'animation' =>
              mime == 'image/gif' ? ItemKind.photo : ItemKind.video,
            _ => m['photo'] != null ? ItemKind.photo : ItemKind.fromMime(mime!),
          },
    duration: switch (m['duration_seconds']) {
      final int s => Duration(seconds: s),
      _ => null,
    },
    size: size,
    topic: topic,
    incoming: sender != null,
    reactions: {
      for (final r in (m['reactions'] as List? ?? const []).cast<Map>())
        // Telegram bỏ ký tự chọn kiểu màu của trái tim, app thì có.
        if (r['emoji'] case final String e) e == '❤' ? '❤️' : e
    },
    replyTo: m['reply_to_message_id'] == topic
        ? null
        : m['reply_to_message_id'] as int?,
    album: path == null ? null : album,
    pinned: pinned,
    missingFile: reference != null && path == null,
  );
}

/// Chữ của Telegram là chuỗi, hoặc danh sách đoạn có định dạng.
String telegramText(Object? value) {
  if (value is String) return value;
  if (value is! List) return '';
  return value.map((part) {
    if (part is! Map) return '$part';
    final text = part['text'] as String? ?? '';
    if (text.trim().isEmpty) return text;
    String wrap(String mark) => '$mark$text$mark';
    return switch (part['type']) {
      'bold' => wrap('**'),
      'italic' => wrap('__'),
      'strikethrough' => wrap('~~'),
      'spoiler' => wrap('||'),
      'code' => wrap('`'),
      'pre' => '```\n$text\n```',
      'blockquote' => text.split('\n').map((l) => '> $l').join('\n'),
      'text_link' => '$text (${part['href']})',
      _ => text,
    };
  }).join();
}

/// Đẩy các cuộc trò chuyện đã đọc lên kho. Dừng rồi chạy lại thì chỉ làm tiếp
/// phần còn thiếu, vì mỗi mục mang theo mã tin nhắn gốc.
class TelegramImport extends ChangeNotifier {
  TelegramImport(this.store, this.chats, {this.parallel = 4});

  /// Lượt đang chạy hoặc vừa xong; đóng trang vẫn chạy tiếp.
  static TelegramImport? current;

  final NoteStore store;
  final List<TgChat> chats;
  final int parallel;

  late final int total = chats.fold(0, (sum, c) => sum + c.messages.length);
  int done = 0, failed = 0;
  String chatName = '';
  bool running = false;
  Object? error;
  final failures = <String>[];
  bool _stop = false;
  int _failedInRow = 0;

  bool get finished => !running && error == null && done + failed == total;

  void stop() {
    _stop = true;
    notifyListeners();
  }

  bool get stopping => running && _stop;

  Future<void> run() async {
    if (running) return;
    running = true;
    _stop = false;
    error = null;
    done = failed = _failedInRow = 0;
    failures.clear();
    problems = null;
    notifyListeners();
    try {
      final channels = {
        for (final c in await _retry(store.channels))
          if (c.importId != null) c.importId!: c
      };
      for (final chat in chats) {
        if (_stop) break;
        chatName = chat.name;
        notifyListeners();
        final channel = channels[chat.importId] ??
            await store.createChannel(chat.name, chat.emoji,
                importId: chat.importId, topics: chat.topics.isNotEmpty);
        final topics = <int, String>{};
        for (final MapEntry(key: id, value: name) in chat.topics.entries) {
          if (_stop) break;
          final importId = '${chat.importId}/$id';
          final topic = channels[importId] ??
              await store.createChannel(name, chat.topicEmojis[id] ?? '💬',
                  importId: importId, parentId: channel.id);
          topics[id] = topic.id;
        }
        if (_stop) break;
        await _chat(chat, channel.id, topics);
      }
    } catch (e) {
      error = e;
    } finally {
      running = false;
      notifyListeners();
    }
  }

  /// Số tin đã đối chiếu, và những chỗ Drive khác bản export; null nếu chưa
  /// đối chiếu xong.
  int checked = 0;
  bool checking = false;
  List<String>? problems;

  /// Đọc lại mọi thứ từ kho và so từng tin với bản export, kể cả mã MD5 của
  /// từng file.
  Future<void> verify() async {
    if (running || checking) return;
    checking = true;
    checked = 0;
    problems = null;
    error = null;
    notifyListeners();
    final found = <String>[];
    try {
      final channels = <String, List<Channel>>{};
      for (final c in await _retry(store.channels)) {
        if (c.importId != null) (channels[c.importId!] ??= []).add(c);
      }
      Channel? channel(String importId, String name, String? emoji) {
        final list = channels[importId] ?? const [];
        if (list.length != 1) {
          found.add('$name: có ${list.length} kênh trên Drive');
        }
        final c = list.firstOrNull;
        if (c != null &&
            (c.name != name || emoji != null && c.emoji != emoji)) {
          found.add('$name: trên Drive là ${c.emoji} ${c.name}');
        }
        return c;
      }

      for (final chat in chats) {
        chatName = chat.name;
        notifyListeners();
        final main = channel(chat.importId, chat.name, chat.emoji);
        final places = <int?, String?>{null: main?.id};
        for (final MapEntry(key: id, value: name) in chat.topics.entries) {
          final topic = channel(
              '${chat.importId}/$id', name, chat.topicEmojis[id]);
          if (topic != null && topic.parentId != main?.id) {
            found.add('${chat.name}: chủ đề $name nằm sai nhóm');
          }
          places[id] = topic?.id;
        }
        final items = <String, List<Item>>{};
        for (final id in places.values.nonNulls) {
          String? token;
          do {
            final page = await _retry(() =>
                store.items(channelId: id, pageToken: token, limit: 1000));
            for (final item in page.items) {
              final key = item.importId?.replaceFirst('@', '');
              if (key != null) (items[key] ??= []).add(item);
            }
            token = page.nextToken;
          } while (token != null);
        }
        final hashes = await compute(_hashFiles, [
          for (final m in chat.messages)
            if (m.file != null) m.file!
        ]);
        for (final m in chat.messages) {
          final same = items['${chat.id}/${m.id}'] ?? const [];
          final wrong = same.length != 1
              ? ['có ${same.length} bản trên Drive']
              : _differences(
                  m,
                  same.single,
                  places[m.topic],
                  m.file == null
                      ? '${md5.convert(utf8.encode(m.text))}'
                      : hashes[m.file]!,
                  m.replyTo == null
                      ? null
                      : items['${chat.id}/${m.replyTo}']?.firstOrNull?.id);
          if (wrong.isNotEmpty) {
            found.add('${chat.name}, tin ${m.id}: ${wrong.join(', ')}');
          }
          checked++;
        }
        notifyListeners();
      }
      problems = found;
    } catch (e) {
      error = e;
    } finally {
      checking = false;
      notifyListeners();
    }
  }

  static Map<String, String> _hashFiles(List<String> paths) => {
        for (final path in paths) path: _hashFile(path),
      };

  static String _hashFile(String path) {
    late String result;
    final input = md5.startChunkedConversion(
        ChunkedConversionSink.withCallback((d) => result = '${d.single}'));
    final file = File(path).openSync();
    try {
      for (;;) {
        final bytes = file.readSync(1 << 20);
        if (bytes.isEmpty) break;
        input.add(bytes);
      }
    } finally {
      file.closeSync();
    }
    input.close();
    return result;
  }

  /// Telegram tự đánh số lại `photo_12@…` mỗi lần xuất.
  static String _plainName(String name) =>
      name.replaceFirst(RegExp(r'_\d+@'), '_@');

  static List<String> _differences(TgMessage m, Item item, String? channelId,
          String hash, String? replyTo) =>
      [
        if (item.channelId != channelId) 'sai kênh hoặc chủ đề',
        if (item.truncated
            ? !m.text.startsWith(item.text)
            : item.text != m.text)
          'khác nội dung',
        if (!item.createdAt.isAtSameMomentAs(m.at)) 'khác giờ gửi',
        if (m.file != null && _plainName(item.name) != _plainName(m.fileName!))
          'khác tên file',
        if (m.file != null && item.size != m.size) 'khác dung lượng',
        if (item.hash != null && item.hash != hash) 'khác dữ liệu',
        if (item.replyTo != replyTo) 'sai tin được trả lời',
        if (item.albumId != m.album) 'sai album',
        if (item.pinned != m.pinned) 'khác ghim',
        if (!item.tags.containsAll(m.reactions)) 'thiếu cảm xúc',
        if ((item.sender != null) != m.incoming) 'sai người gửi',
      ];

  Future<void> _chat(
      TgChat chat, String channelId, Map<int, String> topics) async {
    final ids = <String, Future<String?>>{};
    final existing = <String, Item>{};
    for (final id in [channelId, ...topics.values]) {
      String? token;
      do {
        final page = await _retry(
            () => store.items(channelId: id, pageToken: token, limit: 1000));
        for (final item in page.items) {
          if (item.importId != null) {
            final key = item.importId!.replaceFirst('@', '');
            ids[key] = Future.value(item.id);
            existing[key] = item;
          }
        }
        token = page.nextToken;
      } while (token != null && !_stop);
    }

    final active = <Future<void>>{};
    for (final message in chat.messages) {
      if (_stop || error != null) break;
      final key = '${chat.id}/${message.id}';
      if (ids.containsKey(key)) {
        // Lần trước dở dang thì tin đã có vẫn có thể thiếu cảm xúc hay trả lời.
        final item = existing[key];
        if (item != null && !item.tags.containsAll(message.reactions)) {
          await _retry(() =>
              store.setTags(item, {...item.tags, ...message.reactions}));
        }
        final to = message.replyTo == null
            ? null
            : await ids['${chat.id}/${message.replyTo}'];
        if (item != null && to != null && item.replyTo != to) {
          await _retry(() => store.setReplyTo(item, to));
        }
        done++;
        continue;
      }
      // Tin được trả lời luôn đứng trước nên đã được xếp gửi từ trước.
      final reply = message.replyTo == null
          ? null
          : ids['${chat.id}/${message.replyTo}'];
      final sending = _send(
          chat, topics[message.topic] ?? channelId, message, key, reply);
      ids[key] = sending;
      late final Future<void> slot;
      slot = sending.then((_) {
        active.remove(slot);
      });
      active.add(slot);
      if (active.length >= parallel) await Future.any(active);
    }
    await Future.wait(active);
    notifyListeners();
    if (error != null) throw error!;
  }

  /// null nếu không gửi được; không bao giờ ném lỗi.
  Future<String?> _send(TgChat chat, String channelId, TgMessage m, String key,
      Future<String?>? reply) async {
    final id = m.incoming ? '$key@' : key;
    try {
      final replyTo = await reply;
      final item = await _retry(
        () => m.file == null
            ? store.addNote(channelId, m.text,
                replyTo: replyTo,
                createdAt: m.at,
                importId: id,
                pinned: m.pinned)
            : store.upload(
                channelId,
                UploadSource(
                  name: m.fileName!,
                  size: m.size,
                  mimeType: m.mimeType!,
                  kind: m.kind,
                  duration: m.duration,
                  open: () => File(m.file!).openRead(),
                ),
                caption: m.text,
                replyTo: replyTo,
                albumId: m.album,
                createdAt: m.at,
                importId: id,
                pinned: m.pinned,
                isCancelled: () => _stop,
              ),
        // Mất phản hồi giữa chừng: có thể Drive đã nhận rồi.
        alreadyDone: () => store.findImported(channelId, id),
      );
      if (m.reactions.isNotEmpty) {
        await _retry(() => store.setTags(item, m.reactions));
      }
      done++;
      _failedInRow = 0;
      notifyListeners();
      return item.id;
    } on UploadCancelled {
      return null;
    } catch (e) {
      if (_isFatal(e)) {
        error ??= e;
        return null;
      }
      failed++;
      if (failures.length < 200) {
        failures.add('${chat.name}, tin ${m.id}'
            '${m.fileName == null ? '' : ' (${m.fileName})'}: $e');
      }
      if (++_failedInRow >= 10) error ??= e;
      notifyListeners();
      return null;
    }
  }

  static bool _isFatal(Object e) =>
      e is SignInRequired ||
      e is DetailedApiRequestError &&
          e.status == 403 &&
          _reasons(e).any((r) => r.contains('storageQuota'));

  /// Khoảng nghỉ đầu tiên khi bị chặn vì gửi quá nhanh; mỗi lần sau gấp đôi.
  @visibleForTesting
  static Duration firstPause = const Duration(seconds: 1);

  Future<T> _retry<T>(Future<T> Function() action,
      {Future<T?> Function()? alreadyDone}) async {
    var pause = firstPause;
    for (var attempt = 0;; attempt++) {
      try {
        if (attempt > 0 && alreadyDone != null) {
          final existing = await alreadyDone();
          if (existing != null) return existing;
        }
        return await action();
      } catch (e) {
        if (_stop || attempt >= 6 || !isTemporaryError(e)) rethrow;
        await Future<void>.delayed(pause);
        pause *= 2;
      }
    }
  }
}

Iterable<String> _reasons(DetailedApiRequestError e) =>
    e.errors.map((d) => d.reason ?? '');

/// Lỗi mạng hoặc bị giới hạn tốc độ: thử lại sau thì được.
bool isTemporaryError(Object e) =>
    e is SocketException ||
    e is ClientException ||
    e is TimeoutException ||
    e is HttpException ||
    e is DetailedApiRequestError &&
        (e.status == 429 ||
            (e.status ?? 0) >= 500 ||
            e.status == 403 &&
                _reasons(e).any((r) => r.toLowerCase().contains('ratelimit')));
