import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../auth/google_auth.dart';
import 'models.dart';
import 'note_store.dart';
import 'retry.dart';
import 'telegram_import.dart';

/// Nơi cất mã bot, tách ra để test không cần kho bảo mật của hệ điều hành.
abstract class SecretStore {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> clear();
}

class TelegramError implements Exception {
  const TelegramError(this.code, this.message, [this.retryAfter]);
  final int code;
  final String message;
  final int? retryAfter;
  @override
  String toString() => 'Telegram báo lỗi $code: $message';
}

/// Tin không lưu được và sẽ không khá hơn khi thử lại.
class _Unsupported implements Exception {
  const _Unsupported(this.reason);
  final String reason;
  @override
  String toString() => reason;
}

/// Nhận tin mới từ một bot Telegram rồi lưu lên kho khi app đang mở.
///
/// Mã của kênh, chủ đề và tin giống hệt bản nhập từ file export nên hai cách
/// không tạo ra bản trùng. Ai cũng thêm được bot vào nhóm của họ, vì vậy chỉ
/// những cuộc trò chuyện đã có kênh trong app mới được nhận.
class TelegramSync extends ChangeNotifier {
  TelegramSync(this.store, this.secret,
      {http.Client Function()? client, this.onSkipped, List<String>? skipped})
      : _newClient = client ?? http.Client.new,
        skipped = [...?skipped];

  final NoteStore store;
  final SecretStore secret;
  final http.Client Function() _newClient;

  /// Lưu lại [skipped] để còn thấy sau khi mở lại app.
  final void Function(List<String>)? onSkipped;

  /// Bot chỉ tải được file tới 20 MB.
  static const maxFile = 20 * 1024 * 1024;

  @visibleForTesting
  static Duration pause = const Duration(seconds: 5);

  final _items = StreamController<Item>.broadcast();
  final _channelsChanged = StreamController<void>.broadcast();

  /// Mục vừa lưu hoặc vừa sửa.
  Stream<Item> get items => _items.stream;
  Stream<void> get channelsChanged => _channelsChanged.stream;

  String? _token;
  http.Client? _client;
  int _run = 0;
  int? _offset;

  String? botName;
  bool running = false;
  String? error;
  int received = 0;
  DateTime? lastAt;

  /// Cuộc trò chuyện có bot nhưng chưa được phép: mã và thông tin.
  final pending = <String, Map<String, dynamic>>{};

  /// Những tin bot không lấy được, để người dùng nhập bằng bản export.
  final List<String> skipped;

  bool get connected => _token != null;

  /// Mở app: chạy tiếp nếu đã có mã bot.
  Future<void> resume() async {
    if (running) return;
    final token = await secret.read();
    if (token == null || token.isEmpty || running) return;
    _token = token;
    _start();
  }

  /// Kiểm tra mã bot với Telegram rồi lưu và bắt đầu nhận tin.
  Future<void> connect(String token) async {
    token = token.trim();
    if (!RegExp(r'^\d+:[\w-]{30,}$').hasMatch(token)) {
      throw const FormatException('Mã bot không đúng dạng.');
    }
    final client = _newClient();
    try {
      final me = await _call(client, token, 'getMe') as Map;
      botName = me['username'] as String?;
    } finally {
      client.close();
    }
    stop();
    await secret.write(token);
    _token = token;
    _start();
  }

  Future<void> disconnect() async {
    stop();
    _token = botName = error = null;
    _offset = null;
    pending.clear();
    await secret.clear();
    notifyListeners();
  }

  void stop() {
    _run++;
    running = false;
    _client?.close();
    _client = null;
    _notify();
  }

  void clearSkipped() {
    skipped.clear();
    onSkipped?.call(skipped);
    _notify();
  }

  /// Cho phép nhận tin của một cuộc trò chuyện đang chờ.
  Future<void> allow(String id) async {
    final chat = pending[id];
    if (chat == null) return;
    await store.createChannel(
        _chatName(chat),
        switch (chat['type']) { 'channel' => '📢', 'private' => '👤', _ => '👥' },
        importId: 'tg$id',
        topics: chat['is_forum'] == true);
    pending.remove(id);
    _channelsChanged.add(null);
    _notify();
  }

  void _start() {
    final run = ++_run;
    final client = _client = _newClient();
    running = true;
    error = null;
    _notify();
    unawaited(_loop(run, client, _token!));
  }

  Future<void> _loop(int run, http.Client client, String token) async {
    while (run == _run) {
      try {
        botName ??=
            (await _call(client, token, 'getMe') as Map)['username'] as String?;
        final updates = await _call(client, token, 'getUpdates', {
          'offset': ?_offset,
          'timeout': 50,
          'allowed_updates': [
            'message', 'edited_message', 'channel_post', //
            'edited_channel_post', 'message_reaction',
          ],
        }) as List;
        if (run != _run) return;
        if (error != null) {
          error = null;
          _notify();
        }
        if (updates.isEmpty) continue;
        final batch = _Batch(await store.channels());
        for (final update in updates.cast<Map<String, dynamic>>()) {
          await _handle(run, client, token, batch, update);
          if (run != _run) return;
          // Chỉ báo đã nhận sau khi lưu xong, để tắt app giữa chừng không mất.
          _offset = (update['update_id'] as int) + 1;
        }
      } catch (e) {
        if (run != _run) return;
        final (message, wait) = _explain(e, token);
        error = message;
        if (wait == null) {
          running = false;
          _client?.close();
          _notify();
          return;
        }
        _notify();
        await Future<void>.delayed(wait);
      }
    }
  }

  /// Lời giải thích, và khoảng chờ trước khi thử lại; null là phải dừng hẳn.
  static (String, Duration?) _explain(Object e, String token) => switch (e) {
        SignInRequired() => ('Cần đăng nhập lại Google để lưu tin.', null),
        TelegramError(code: 401 || 404) => (
            'Mã bot không còn dùng được. Hãy ngắt kết nối rồi nhập mã mới.',
            null
          ),
        TelegramError(code: 409) => (
            'Bot đang được dùng ở một máy khác hoặc một cửa sổ khác.',
            pause * 6
          ),
        TelegramError(:final retryAfter?) => (
            'Telegram yêu cầu chờ $retryAfter giây.',
            Duration(seconds: retryAfter)
          ),
        _ when isTemporaryError(e) => (
            'Mất kết nối, đang thử lại.',
            pause
          ),
        // Lỗi mạng có thể chứa địa chỉ kèm mã bot.
        _ => ('$e'.replaceAll(token, '***'), pause * 6),
      };

  Future<void> _handle(int run, http.Client client, String token, _Batch batch,
      Map<String, dynamic> update) async {
    for (var attempt = 1;; attempt++) {
      try {
        if (update['message_reaction'] case final Map<String, dynamic> r) {
          return await _reaction(batch, r);
        }
        final edited = update['edited_message'] ?? update['edited_channel_post'];
        final message = edited ?? update['message'] ?? update['channel_post'];
        if (message is! Map<String, dynamic>) return;
        return await _message(client, token, batch, message,
            edited: edited != null);
      } catch (e) {
        if (run != _run) return;
        if (e is SignInRequired || isTemporaryError(e)) rethrow;
        if (e is TelegramError && (e.code == 401 || e.retryAfter != null)) {
          rethrow;
        }
        if (e is! _Unsupported && attempt < 3) {
          await Future<void>.delayed(pause);
          continue;
        }
        final m = (update.values.whereType<Map>().firstOrNull) ?? const {};
        _skip('${_chatName((m['chat'] as Map?) ?? const {})}, tin '
            '${m['message_id']}: ${'$e'.replaceAll(token, '***')}');
        return;
      }
    }
  }

  void _skip(String line) {
    skipped.insert(0, line);
    if (skipped.length > 200) skipped.removeLast();
    onSkipped?.call(skipped);
    _notify();
  }

  Future<void> _message(http.Client client, String token, _Batch batch,
      Map<String, dynamic> m, {required bool edited}) async {
    final chat = m['chat'] as Map<String, dynamic>;
    final chatId = exportChatId(chat['id'] as int);
    final main = batch.channel('tg$chatId');
    if (main == null) {
      pending[chatId] = chat;
      _notify();
      return;
    }
    final thread = m['is_topic_message'] == true || _isTopicEvent(m)
        ? m['message_thread_id'] as int? ?? m['message_id'] as int
        : null;
    final place = await _place(client, token, batch, main, chat, thread, m);
    if (_isTopicEvent(m)) return;

    if (m['pinned_message'] case final Map pinned) {
      final target = pinned['message_id'] as int;
      final item = await _find(batch, chatId, target, place);
      if (item != null && !item.pinned) {
        _items.add(batch.known['$chatId/$target'] =
            await store.setPinned(item, true));
      }
      return;
    }
    if (!_content.any(m.containsKey)) return;

    final id = m['message_id'] as int;
    final sender = await _sender(client, token, batch, chat, m);
    final existing = await _find(batch, chatId, id, place);
    if (existing != null && !edited) return;

    final media = _media(m);
    if (existing != null) {
      // Bot không cho biết file có bị thay không, nên chỉ cập nhật phần chữ.
      final parsed = _parse(m, '.', sender: sender, thread: thread, path: null);
      final text = media == null
          ? parsed.text
          : _parse({...m}..removeWhere((k, _) => _mediaKeys.contains(k)), '.',
                  sender: sender, thread: thread, path: null, blank: true)
              .text;
      if (existing.text != text) {
        _saved(batch.known['$chatId/$id'] =
            await store.editText(existing, text));
      }
      return;
    }

    Directory? temp;
    try {
      String? path;
      if (media != null) {
        final (_, info) = media;
        final size = info['file_size'] as int? ?? 0;
        final name = info['file_name'] as String? ?? 'tệp';
        if (size > maxFile) {
          throw _Unsupported('$name nặng ${formatSize(size)}, bot chỉ tải được '
              'tới 20 MB. Hãy nhập tin này bằng bản export.');
        }
        temp = await Directory.systemTemp.createTemp('super_note_tg');
        path = await _download(client, token, info, m, media.$1, temp);
      }
      final parsed = _parse(m, temp?.path ?? '.',
          sender: sender, thread: thread, path: path);
      final reply = parsed.replyTo == null
          ? null
          : await _find(batch, chatId, parsed.replyTo!, place);
      final importId = '$chatId/$id${parsed.incoming ? '@' : ''}';
      final at = batch.time(chatId, m['date'] as int);
      final item = parsed.file == null
          ? await store.addNote(place.id, parsed.text,
              replyTo: reply?.id, createdAt: at, importId: importId)
          : await store.upload(
              place.id,
              UploadSource(
                name: parsed.fileName!,
                size: parsed.size,
                mimeType: parsed.mimeType!,
                kind: parsed.kind,
                duration: parsed.duration,
                open: () => File(parsed.file!).openRead(),
              ),
              caption: parsed.text,
              replyTo: reply?.id,
              albumId: m['media_group_id'] == null
                  ? null
                  : 'tg$chatId-g${m['media_group_id']}',
              createdAt: at,
              importId: importId);
      batch.known['$chatId/$id'] = item;
      _saved(item);
    } finally {
      await temp?.delete(recursive: true).catchError((_) => temp!);
    }
  }

  void _saved(Item item) {
    received++;
    lastAt = DateTime.now();
    _items.add(item);
    _notify();
  }

  Future<void> _reaction(_Batch batch, Map<String, dynamic> r) async {
    final chatId = exportChatId((r['chat'] as Map)['id'] as int);
    final main = batch.channel('tg$chatId');
    if (main == null) return;
    Set<String> emojis(Object? list) => {
          for (final e in (list as List? ?? const []).cast<Map>())
            if (e['emoji'] case final String s) s == '❤' ? '❤️' : s
        };
    final id = r['message_id'] as int;
    Item? item;
    // Cập nhật cảm xúc không cho biết tin nằm ở chủ đề nào.
    for (final place in [main, ...batch.topics(main)]) {
      item = await _find(batch, chatId, id, place);
      if (item != null) break;
    }
    if (item == null) return;
    final tags = {
      ...item.tags.difference(emojis(r['old_reaction'])),
      ...emojis(r['new_reaction']),
    };
    if (!setEquals(tags, item.tags)) {
      _items.add(batch.known['$chatId/$id'] = await store.setTags(item, tags));
    }
  }

  static bool _isTopicEvent(Map m) =>
      m.containsKey('forum_topic_created') || m.containsKey('forum_topic_edited');

  /// Kênh hoặc chủ đề chứa tin; tạo chủ đề mới, đổi tên khi Telegram đổi.
  Future<Channel> _place(
      http.Client client,
      String token,
      _Batch batch,
      Channel main,
      Map<String, dynamic> chat,
      int? thread,
      Map<String, dynamic> m) async {
    if (thread == null) return batch.channel('${main.importId}/1') ?? main;
    final importId = '${main.importId}/$thread';
    var topic = batch.channel(importId);
    final created = m['forum_topic_created'] ??
        (m['reply_to_message'] as Map?)?['forum_topic_created'];
    final event = m['forum_topic_edited'] ?? created;
    Future<String?> emoji() async {
      final id = (event as Map?)?['icon_custom_emoji_id'] as String?;
      if (id == null || id.isEmpty) return null;
      final stickers = await _call(client, token, 'getCustomEmojiStickers', {
        'custom_emoji_ids': [id]
      }) as List;
      return (stickers.firstOrNull as Map?)?['emoji'] as String?;
    }

    if (topic == null) {
      if (!main.topics) {
        batch.put(await store.updateChannel(main.copyWith(topics: true)));
      }
      topic = await store.createChannel(
          (event as Map?)?['name'] as String? ?? 'Chủ đề',
          await emoji() ?? '💬',
          importId: importId,
          parentId: main.id);
      batch.put(topic);
      _channelsChanged.add(null);
    } else if (m['forum_topic_edited'] case final Map edit) {
      final name = edit['name'] as String?;
      topic = await store.updateChannel(topic.copyWith(
          name: name == null || name.isEmpty ? null : name,
          emoji: await emoji()));
      batch.put(topic);
      _channelsChanged.add(null);
    }
    return topic;
  }

  Future<Item?> _find(_Batch batch, String chatId, int id, Channel place) async {
    final key = '$chatId/$id';
    if (batch.known[key] case final item?) return item;
    final item = await store.findImported(place.id, key) ??
        await store.findImported(place.id, '$key@');
    if (item != null) batch.known[key] = item;
    return item;
  }

  /// Tên người gửi; null nếu là của chính chủ hoặc của nhóm, kênh.
  Future<String?> _sender(http.Client client, String token, _Batch batch,
      Map chat, Map m) async {
    if (chat['type'] == 'channel' || chat['type'] == 'private') return null;
    if (m['sender_chat'] case final Map from) {
      return from['id'] == chat['id'] ? null : _chatName(from);
    }
    final from = m['from'] as Map?;
    if (from == null) return null;
    final owner = _owners[chat['id'] as int] ??= await _owner(client, token, chat);
    return from['id'] == owner ? null : _chatName(from);
  }

  /// Chủ của từng nhóm; người dùng app được coi là chủ nhóm.
  final _owners = <int, int>{};

  Future<int> _owner(http.Client client, String token, Map chat) async {
    try {
      final admins = await _call(client, token, 'getChatAdministrators',
          {'chat_id': chat['id']}) as List;
      return admins
              .cast<Map>()
              .where((a) => a['status'] == 'creator')
              .map((a) => (a['user'] as Map)['id'] as int)
              .firstOrNull ??
          0;
    } on TelegramError catch (e) {
      if (e.retryAfter != null) rethrow;
      return 0;
    }
  }

  static String _chatName(Map chat) => switch (chat['title']) {
        final String title => title,
        _ => [chat['first_name'], chat['last_name']]
            .whereType<String>()
            .join(' ')
            .ifEmpty('Không tên'),
      };

  /// Bot API thêm -100 trước mã nhóm lớn và kênh, dấu trừ trước nhóm nhỏ.
  static String exportChatId(int id) {
    final text = '$id';
    if (text.startsWith('-100') && text.length > 12) return text.substring(4);
    return text.replaceFirst('-', '');
  }

  static const _mediaTypes = {
    'animation': 'animation',
    'video': 'video_file',
    'video_note': 'video_message',
    'voice': 'voice_message',
    'audio': 'audio_file',
    'sticker': 'sticker',
    'document': null,
  };
  static final _mediaKeys = {'photo', ..._mediaTypes.keys};
  static final _content = {
    'text', ..._mediaKeys, 'location', 'venue', 'contact', 'poll', 'dice', //
  };

  static (String, Map)? _media(Map m) {
    if (m['photo'] case final List sizes when sizes.isNotEmpty) {
      return ('photo', sizes.last as Map);
    }
    for (final key in _mediaTypes.keys) {
      if (m[key] case final Map info) return (key, info);
    }
    return null;
  }

  /// Tải file về [temp]; tên trên máy do app đặt, không theo tên người gửi.
  Future<String> _download(http.Client client, String token, Map info, Map m,
      String kind, Directory temp) async {
    final Map file;
    try {
      file = await _call(client, token, 'getFile', {'file_id': info['file_id']})
          as Map;
    } on TelegramError catch (e) {
      if (e.message.contains('too big')) {
        throw const _Unsupported('File quá 20 MB, bot không tải được. '
            'Hãy nhập tin này bằng bản export.');
      }
      rethrow;
    }
    final remote = file['file_path'] as String;
    final response = await client
        .send(http.Request(
            'GET', Uri.parse('https://api.telegram.org/file/bot$token/$remote')))
        .timeout(const Duration(seconds: 60));
    if (response.statusCode != 200) {
      throw http.ClientException('Tải file lỗi ${response.statusCode}');
    }
    final at = DateTime.fromMillisecondsSinceEpoch((m['date'] as int) * 1000);
    String two(int n) => '$n'.padLeft(2, '0');
    final extension = RegExp(r'^\.\w{1,8}$').hasMatch(p.extension(remote))
        ? p.extension(remote)
        : '';
    final target = File(p.join(
        temp.path,
        '${kind}_${m['message_id']}@${two(at.day)}-${two(at.month)}-${at.year}_'
        '${two(at.hour)}-${two(at.minute)}-${two(at.second)}$extension'));
    await response.stream
        .timeout(const Duration(seconds: 60))
        .pipe(target.openWrite());
    final expected = file['file_size'] as int?;
    if (expected != null && await target.length() != expected) {
      throw http.ClientException('File tải về chưa đủ');
    }
    return target.path;
  }

  /// Đổi tin của Bot API sang dạng của bản export để dùng chung bộ đọc.
  static TgMessage _parse(Map<String, dynamic> m, String folder,
      {required String? sender,
      required int? thread,
      required String? path,
      bool blank = false}) {
    final media = _media(m);
    final info = media?.$2;
    final file = path == null ? null : p.basename(path);
    final location = (m['venue'] as Map?)?['location'] ?? m['location'];
    final reply = (m['reply_to_message'] as Map?)?['message_id'];
    final body = botText((m['text'] ?? m['caption']) as String? ?? '',
        (m['entities'] ?? m['caption_entities']) as List? ?? const []);
    final dice = m['dice'] as Map?;
    final export = <String, dynamic>{
      'id': m['message_id'],
      'text': dice == null ? body : '${dice['emoji']} ${dice['value']}',
      'reply_to_message_id': reply,
      'forwarded_from': _forwardedFrom(m['forward_origin'] as Map?),
      if (media?.$1 == 'photo') 'photo': file else 'file': file,
      'media_type': ?_mediaTypes[media?.$1],
      'file_name': ?info?['file_name'],
      'mime_type': ?info?['mime_type'],
      'duration_seconds': ?info?['duration'],
      if (location != null) ...{
        'location_information': location,
        'place_name': ?(m['venue'] as Map?)?['title'],
        'address': ?(m['venue'] as Map?)?['address'],
      },
      'contact_information': ?m['contact'],
      if (m['poll'] case final Map poll)
        'poll': {
          'question': poll['question'],
          'answers': [
            for (final o in (poll['options'] as List).cast<Map>())
              {'text': o['text'], 'voters': o['voter_count']}
          ],
        },
    };
    return parseTelegramMessage(export, folder,
        at: DateTime.fromMillisecondsSinceEpoch((m['date'] as int) * 1000),
        sender: sender,
        topic: thread,
        allowEmpty: blank,
        pinned: false);
  }

  static String? _forwardedFrom(Map? origin) => origin == null
      ? null
      : switch (origin['type']) {
          'hidden_user' => origin['sender_user_name'] as String?,
          'user' => _chatName(origin['sender_user'] as Map),
          'chat' => _chatName(origin['sender_chat'] as Map),
          'channel' => _chatName(origin['chat'] as Map),
          _ => null,
        };

  static Future<Object?> _call(http.Client client, String token, String method,
      [Map<String, Object?> params = const {}]) async {
    final response = await client
        .post(Uri.parse('https://api.telegram.org/bot$token/$method'),
            headers: {'content-type': 'application/json'},
            body: jsonEncode(params))
        .timeout(const Duration(seconds: 70));
    if (response.statusCode >= 500) {
      throw http.ClientException('Telegram lỗi ${response.statusCode}');
    }
    final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map;
    if (data['ok'] == true) return data['result'];
    throw TelegramError(
        data['error_code'] as int? ?? response.statusCode,
        data['description'] as String? ?? 'không rõ',
        (data['parameters'] as Map?)?['retry_after'] as int?);
  }

  bool _disposed = false;
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    stop();
    _disposed = true;
    _items.close();
    _channelsChanged.close();
    super.dispose();
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}

/// Kênh và mục đã biết trong một lượt nhận tin.
class _Batch {
  _Batch(List<Channel> channels) {
    channels.forEach(put);
  }
  final _channels = <String, Channel>{};
  final known = <String, Item>{};
  final _last = <String, (int, int)>{};

  Channel? channel(String importId) => _channels[importId];
  Iterable<Channel> topics(Channel main) =>
      _channels.values.where((c) => c.parentId == main.id);
  void put(Channel c) {
    if (c.importId != null) _channels[c.importId!] = c;
  }

  /// Giữ đúng thứ tự cho các tin gửi trong cùng một giây.
  DateTime time(String chatId, int seconds) {
    final (last, count) = _last[chatId] ?? (-1, 0);
    final n = last == seconds ? (count + 1).clamp(0, 999) : 0;
    _last[chatId] = (seconds, n);
    return DateTime.fromMillisecondsSinceEpoch(seconds * 1000 + n);
  }
}

/// Chữ kèm định dạng của Bot API: vị trí tính theo UTF-16, có thể lồng nhau.
String botText(String text, List entities) {
  final sorted = entities.cast<Map>().toList()
    ..sort((a, b) {
      final byStart = (a['offset'] as int).compareTo(b['offset'] as int);
      return byStart != 0
          ? byStart
          : (b['length'] as int).compareTo(a['length'] as int);
    });
  String render(int start, int end, List<Map> inside) {
    final out = StringBuffer();
    var at = start;
    for (var i = 0; i < inside.length; i++) {
      final e = inside[i];
      final from = e['offset'] as int, to = from + (e['length'] as int);
      if (from < at || to > end) continue;
      final nested = <Map>[
        for (final n in inside.skip(i + 1))
          if ((n['offset'] as int) + (n['length'] as int) <= to) n
      ];
      out
        ..write(text.substring(at, from))
        ..write(telegramText([
          {
            'type': e['type'] == 'expandable_blockquote'
                ? 'blockquote'
                : e['type'],
            'text': render(from, to, nested),
            'href': e['url'],
          }
        ]));
      at = to;
    }
    out.write(text.substring(at, end));
    return out.toString();
  }

  return render(0, text.length, sorted);
}
