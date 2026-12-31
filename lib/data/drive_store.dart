import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;

import '../auth/google_auth.dart';
import 'cached_store.dart';
import 'models.dart';
import 'note_store.dart';

/// Drive: thư mục "Super Note" > mỗi kênh một thư mục > mỗi mục một file.
/// Kênh chia chủ đề có thêm một lớp: kênh > chủ đề > mục.
///
/// Đánh dấu bằng `properties` (không phải `appProperties`) để không phụ thuộc
/// OAuth client nào đã tạo file, vì mỗi nền tảng dùng một client riêng.
class DriveStore implements SyncSource {
  DriveStore(this._client, {this.accessToken}) : _api = drive.DriveApi(_client);

  final http.Client _client;

  /// Cho trình phát media, vốn tự gọi mạng nên không đi qua [_client].
  final Future<String> Function()? accessToken;
  final drive.DriveApi _api;

  static const rootName = 'Super Note';
  static const _folder = 'application/vnd.google-apps.folder';
  static const _type = 'superNote';
  static const _kind = 'kind';
  static const _emoji = 'emoji';
  static const _long = 'long';
  static const _pinned = 'pinned';
  static const _archived = 'archived';
  static const _reply = 'replyTo';
  static const _album = 'album';
  static const _duration = 'duration';
  static const _import = 'importId';
  static const _topics = 'topics';

  /// Mỗi thư mục/nhãn là một property riêng, vì Drive giới hạn 124 byte
  /// cho mỗi property và chỉ lọc được theo giá trị khớp hoàn toàn.
  /// Tên property chỉ được có chữ không dấu, số và vài ký hiệu, nên tên thư mục
  /// và cảm xúc phải mã hóa base64url.
  static const _folderPrefix = 'f.';
  static const _tagPrefix = 't.';

  static String _key(String prefix, String value) =>
      '$prefix${base64Url.encode(utf8.encode(value)).replaceAll('=', '')}';

  static Set<String> _withPrefix(Map<String, String?>? props, String prefix) =>
      {
        for (final e in (props ?? const <String, String?>{}).entries)
          if (e.key.startsWith(prefix) && e.value != null)
            ?_decode(e.key.substring(prefix.length))
      };

  static String? _decode(String value) {
    try {
      return utf8.decode(base64Url.decode(base64Url.normalize(value)));
    } on FormatException {
      return null;
    }
  }

  /// `description` giữ bản xem nhanh để liệt kê không cần tải từng ghi chú.
  static const maxPreview = 4000;
  static const _simpleUploadLimit = 256 * 1024;
  static const _maxInlineImage = 10 * 1024 * 1024;

  static const _fields = 'id,name,mimeType,size,md5Checksum,createdTime,description,'
      'parents,properties,thumbnailLink,'
      'imageMediaMetadata(width,height,rotation),videoMediaMetadata(width,height)';

  Future<String>? _root;

  Future<String> email() async =>
      (await _api.about.get($fields: 'user(emailAddress)'))
          .user!
          .emailAddress!;

  static String escape(String value) =>
      value.replaceAll(r'\', r'\\').replaceAll("'", r"\'");

  static String _has(String key, String value) =>
      "properties has { key='$key' and value='${escape(value)}' }";

  Future<String> _rootId() => _root ??= _findRoot().catchError((Object e) {
        _root = null; // lần sau thử lại
        throw e;
      });

  Future<String> _findRoot() async {
    // Nếu hai máy lỡ cùng tạo, mọi máy đều thống nhất chọn thư mục cũ nhất.
    final found = await _api.files.list(
      q: "mimeType='$_folder' and trashed=false and ${_has(_type, 'root')}",
      orderBy: 'createdTime',
      pageSize: 1,
      $fields: 'files(id)',
    );
    final existing = found.files ?? const [];
    if (existing.isNotEmpty) return existing.first.id!;
    final created = await _api.files.create(
      drive.File(
          name: rootName, mimeType: _folder, properties: {_type: 'root'}),
      $fields: 'id',
    );
    return created.id!;
  }

  @override
  Future<List<Channel>> channels() async {
    final root = await _rootId();
    final result = <Channel>[];
    String? token;
    do {
      final page = await _api.files.list(
        q: "mimeType='$_folder' and trashed=false "
            "and ${_has(_type, 'channel')}",
        orderBy: 'createdTime',
        pageSize: 200,
        pageToken: token,
        $fields: 'nextPageToken,files(id,name,parents,properties)',
      );
      for (final f in page.files ?? const <drive.File>[]) {
        final parent = f.parents?.firstOrNull;
        result.add(_toChannel(f, parent == root ? null : parent));
      }
      token = page.nextPageToken;
    } while (token != null);
    // Thư mục bị chuyển đi nơi khác trên Drive thì coi như kênh thường.
    final ids = {for (final c in result) c.id};
    return [
      for (final c in result)
        c.parentId == null || ids.contains(c.parentId)
            ? c
            : c.withParent(null)
    ];
  }

  static Channel _toChannel(drive.File f, String? parentId) => Channel(
      parentId: parentId,
      topics: f.properties?[_topics] == '1',
      id: f.id!,
      name: f.name ?? '',
      emoji: f.properties?[_emoji] ?? '📁',
      pinned: f.properties?[_pinned] == '1',
      archived: f.properties?[_archived] == '1',
      importId: f.properties?[_import],
      folders: _withPrefix(f.properties, _folderPrefix));

  @override
  Future<Channel> createChannel(String name, String emoji,
          {String? importId, String? parentId, bool topics = false}) async =>
      _toChannel(await _api.files.create(
        drive.File(
          name: name,
          mimeType: _folder,
          parents: [parentId ?? await _rootId()],
          properties: {
            _type: 'channel',
            _emoji: emoji,
            _import: ?importId,
            if (topics) _topics: '1',
          },
        ),
        $fields: 'id,name,properties',
      ), parentId);

  @override
  Future<Channel> updateChannel(Channel channel) async {
    final current = _toChannel(await _api.files
        .get(channel.id, $fields: 'id,name,properties') as drive.File, null);
    return _toChannel(await _api.files.update(
      drive.File(name: channel.name, properties: {
        _emoji: channel.emoji,
        _pinned: channel.pinned ? '1' : null,
        _archived: channel.archived ? '1' : null,
        if (current.topics != channel.topics)
          _topics: channel.topics ? '1' : null,
        for (final f in current.folders.difference(channel.folders))
          _key(_folderPrefix, f): null,
        for (final f in channel.folders) _key(_folderPrefix, f): '1',
      }),
      channel.id,
      $fields: 'id,name,properties',
    ), channel.parentId);
  }

  @override
  Future<void> deleteChannel(String id) => delete(id);

  @override
  Future<ItemPage> items({
    String? channelId,
    String query = '',
    Set<ItemKind> kinds = const {},
    String? tag,
    bool pinnedOnly = false,
    String? pageToken,
    DateTime? before,
    int limit = 50,
  }) async {
    final text = query.trim();
    final page = await _api.files.list(
      q: [
        'trashed=false',
        _has(_type, 'item'),
        if (channelId != null) "'${escape(channelId)}' in parents",
        if (kinds.isNotEmpty)
          '(${kinds.map((k) => _has(_kind, k.name)).join(' or ')})',
        if (tag != null) _has(_key(_tagPrefix, tag), '1'),
        if (pinnedOnly) _has(_pinned, '1'),
        if (before != null)
          "createdTime <= '${before.toUtc().toIso8601String()}'",
        if (text.isNotEmpty) "fullText contains '${escape(text)}'",
      ].join(' and '),
      // Drive không cho sắp xếp khi tìm toàn văn.
      orderBy: text.isEmpty ? 'createdTime desc' : null,
      pageSize: limit,
      pageToken: pageToken,
      $fields: 'nextPageToken,files($_fields)',
    );
    return ItemPage(
        (page.files ?? const []).map(toItem).toList(), page.nextPageToken);
  }

  @override
  Future<Item?> item(String id, {bool fresh = false}) async {
    try {
      final file = await _api.files.get(id, $fields: '$_fields,trashed')
          as drive.File;
      return file.trashed == true ? null : toItem(file);
    } on drive.DetailedApiRequestError catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  @override
  Future<Item?> findImported(String channelId, String importId) async {
    final page = await _api.files.list(
      q: "trashed=false and '${escape(channelId)}' in parents "
          'and ${_has(_import, importId)}',
      pageSize: 1,
      $fields: 'files($_fields)',
    );
    return page.files?.map(toItem).firstOrNull;
  }

  static Item toItem(drive.File f) {
    final mime = f.mimeType ?? 'application/octet-stream';
    final kindName = f.properties?[_kind];
    var width = f.imageMediaMetadata?.width ?? f.videoMediaMetadata?.width;
    var height = f.imageMediaMetadata?.height ?? f.videoMediaMetadata?.height;
    // rotation đếm theo số lần xoay 90 độ.
    if ((f.imageMediaMetadata?.rotation ?? 0).isOdd) {
      (width, height) = (height, width);
    }
    return Item(
      id: f.id!,
      channelId: f.parents?.firstOrNull ?? '',
      kind: ItemKind.values.asNameMap()[kindName] ?? ItemKind.fromMime(mime),
      name: f.name ?? '',
      text: f.description ?? '',
      truncated: f.properties?[_long] == '1',
      createdAt: (f.createdTime ?? DateTime.now()).toLocal(),
      mimeType: mime,
      size: int.tryParse(f.size ?? '') ?? 0,
      hash: f.md5Checksum,
      thumbnailUrl: f.thumbnailLink,
      aspectRatio: width != null && height != null && width > 0 && height > 0
          ? width / height
          : null,
      replyTo: f.properties?[_reply],
      albumId: f.properties?[_album],
      importId: f.properties?[_import],
      pinned: f.properties?[_pinned] == '1',
      tags: _withPrefix(f.properties, _tagPrefix),
      duration: switch (int.tryParse(f.properties?[_duration] ?? '')) {
        final ms? => Duration(milliseconds: ms),
        null => null,
      },
    );
  }

  static String _preview(String text) => text.runes.length <= maxPreview
      ? text
      : String.fromCharCodes(text.runes.take(maxPreview));

  static drive.File _noteMetadata(String text) => drive.File(
        name: '${noteTitle(text)}.txt',
        description: _preview(text),
        properties: {
          _type: 'item',
          _kind: ItemKind.fromText(text).name,
          _long: text.runes.length > maxPreview ? '1' : '0',
        },
      );

  static drive.Media _noteMedia(String text) {
    final bytes = utf8.encode(text);
    return drive.Media(Stream.value(bytes), bytes.length,
        contentType: 'text/plain; charset=utf-8');
  }

  @override
  Future<Item> addNote(String channelId, String text,
      {String? replyTo,
      DateTime? createdAt,
      String? importId,
      bool pinned = false}) async {
    final metadata = _noteMetadata(text)
      ..parents = [channelId]
      ..mimeType = 'text/plain'
      ..createdTime = createdAt?.toUtc();
    metadata.properties!.addAll({
      _reply: ?replyTo,
      _import: ?importId,
      if (pinned) _pinned: '1',
    });
    return toItem(await _api.files.create(
      metadata,
      uploadMedia: _noteMedia(text),
      $fields: _fields,
    ));
  }

  @override
  Future<Item> upload(
    String channelId,
    UploadSource source, {
    String caption = '',
    String? replyTo,
    String? albumId,
    DateTime? createdAt,
    String? importId,
    bool pinned = false,
    void Function(int sent)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final file = await _api.files.create(
      drive.File(
        name: source.name,
        description: caption,
        parents: [channelId],
        mimeType: source.mimeType,
        createdTime: createdAt?.toUtc(),
        properties: {
          _type: 'item',
          _kind: source.effectiveKind.name,
          _reply: ?replyTo,
          _album: ?albumId,
          _import: ?importId,
          if (pinned) _pinned: '1',
          if (source.duration != null)
            _duration: '${source.duration!.inMilliseconds}',
        },
      ),
      uploadMedia: drive.Media(
        trackUpload(source.open(), onProgress, isCancelled),
        source.size,
        contentType: source.mimeType,
      ),
      uploadOptions: source.size <= _simpleUploadLimit
          ? drive.UploadOptions.defaultOptions
          : drive.ResumableUploadOptions(chunkSize: 4 * 1024 * 1024),
      $fields: _fields,
    );
    return toItem(file);
  }

  @override
  Future<Item> editText(Item item, String text) async =>
      toItem(await _api.files.update(
        item.kind.isText ? _noteMetadata(text) : drive.File(description: text),
        item.id,
        uploadMedia: item.kind.isText ? _noteMedia(text) : null,
        $fields: _fields,
      ));

  @override
  Future<Item> rename(Item item, String name) async =>
      toItem(await _api.files
          .update(drive.File(name: name), item.id, $fields: _fields));

  @override
  Future<Item> move(Item item, String channelId) async =>
      toItem(await _api.files.update(
        drive.File(),
        item.id,
        addParents: channelId,
        removeParents: item.channelId,
        $fields: _fields,
      ));

  Future<Item> _setProperties(String id, Map<String, String?> values) async =>
      toItem(await _api.files
          .update(drive.File(properties: values), id, $fields: _fields));

  @override
  Future<Item> setPinned(Item item, bool pinned) =>
      _setProperties(item.id, {_pinned: pinned ? '1' : null});

  @override
  Future<Item> setReplyTo(Item item, String? replyTo) =>
      _setProperties(item.id, {_reply: replyTo});

  @override
  Future<Item> setTags(Item item, Set<String> tags) =>
      _setProperties(item.id, {
        for (final t in item.tags.difference(tags)) _key(_tagPrefix, t): null,
        for (final t in tags) _key(_tagPrefix, t): '1',
      });

  @override
  Future<Item> copyTo(Item item, String channelId, {String? albumId}) async {
    final copy = await _api.files.copy(
      drive.File(
        name: item.name,
        description: item.text,
        parents: [channelId],
        properties: {
          _type: 'item',
          _kind: item.kind.name,
          _long: item.truncated ? '1' : '0',
          _album: ?albumId,
          if (item.duration != null)
            _duration: '${item.duration!.inMilliseconds}',
        },
      ),
      item.id,
      $fields: _fields,
    );
    // Bản sao trên Drive kế thừa property của bản gốc: gỡ những gì không
    // thuộc về bản mới.
    final fresh = toItem(copy);
    final leftovers = <String, String?>{
      if (fresh.pinned) _pinned: null,
      if (fresh.replyTo != null) _reply: null,
      if (fresh.importId != null) _import: null,
      if (albumId == null && fresh.albumId != null) _album: null,
    };
    return leftovers.isEmpty ? fresh : _setProperties(fresh.id, leftovers);
  }

  @override
  Future<({String url, Map<String, String> headers})?> streamSource(
      Item item) async {
    final token = accessToken;
    if (token == null) return null;
    return (
      url: 'https://www.googleapis.com/drive/v3/files/${item.id}?alt=media',
      headers: {'Authorization': 'Bearer ${await token()}'},
    );
  }

  @override
  Future<({int used, int? total})> storage() async {
    final quota =
        (await _api.about.get($fields: 'storageQuota(limit,usage)'))
            .storageQuota;
    return (
      used: int.tryParse(quota?.usage ?? '') ?? 0,
      total: int.tryParse(quota?.limit ?? ''),
    );
  }

  @override
  Future<void> delete(String id) =>
      _api.files.update(drive.File(trashed: true), id, $fields: 'id');

  @override
  Future<void> restore(String id) =>
      _api.files.update(drive.File(trashed: false), id, $fields: 'id');

  @override
  Future<String> changesToken() async =>
      (await _api.changes.getStartPageToken($fields: 'startPageToken'))
          .startPageToken!;

  @override
  Future<RemoteChanges> changes(String token) async {
    final root = await _rootId();
    final drive.ChangeList page;
    try {
      page = await _api.changes.list(token,
          pageSize: 1000,
          $fields: 'nextPageToken,newStartPageToken,'
              'changes(fileId,removed,file(trashed,$_fields))');
    } on drive.DetailedApiRequestError catch (e) {
      if (const {400, 404, 410}.contains(e.status)) {
        throw const ChangesExpired();
      }
      rethrow;
    }
    final channels = <Channel>[], items = <Item>[], removed = <String>{};
    for (final change in page.changes ?? const <drive.Change>[]) {
      final id = change.fileId, file = change.file;
      if (id == null) continue;
      if (change.removed == true || file == null || file.trashed == true) {
        removed.add(id);
        continue;
      }
      switch (file.properties?[_type]) {
        case 'item':
          items.add(toItem(file));
        case 'channel':
          final parent = file.parents?.firstOrNull;
          channels.add(_toChannel(file, parent == root ? null : parent));
      }
    }
    return RemoteChanges(
        channels: channels,
        items: items,
        removed: removed,
        token: page.nextPageToken ?? page.newStartPageToken ?? token,
        done: page.nextPageToken == null);
  }

  /// Trình duyệt không lấy được ảnh thu nhỏ: khỏi thử lại từng ảnh.
  bool _thumbsBlocked = false;

  @override
  Future<Uint8List?> thumbnail(Item item) async {
    var url = item.thumbnailUrl;
    var failed = false, busy = false;
    // Lượt sau xin lại địa chỉ, vì địa chỉ cũ chỉ dùng được vài giờ.
    for (var attempt = 0; attempt < 2 && !_thumbsBlocked; attempt++) {
      if (url == null || attempt > 0) {
        url = (await this.item(item.id))?.thumbnailUrl;
        if (url == null) break;
      }
      try {
        // Mặc định =s220; xin bản lớn hơn cho màn hình nét.
        final sized = url.replaceFirst(RegExp(r'=s\d+$'), '=s800');
        // Máy chủ ảnh từ chối yêu cầu kèm token từ trình duyệt (CORS), nhưng
        // cho đọc khi không kèm; địa chỉ ảnh vốn là địa chỉ riêng, ngắn hạn.
        final response = await (kIsWeb
            ? http
                .get(Uri.parse(sized))
                .timeout(const Duration(seconds: 30))
            : _client.get(Uri.parse(sized)));
        final status = response.statusCode;
        if (status == 200) return response.bodyBytes;
        failed = kIsWeb && attempt > 0;
        busy = status == 429 || status >= 500;
        if (busy) {
          throw http.ClientException('Máy chủ ảnh đang bận ($status)');
        }
      } on SignInRequired {
        // Địa chỉ hết hạn cũng có thể trả về 401.
      } catch (_) {
        // Máy chủ bận hoặc mất mạng: để lần sau, đừng kéo cả ảnh gốc về.
        if (!kIsWeb || busy) rethrow;
        failed = true;
        break;
      }
    }
    if (item.kind == ItemKind.photo && item.size <= _maxInlineImage) {
      final bytes = await _bytes(await download(item));
      // Ảnh gốc tải được mà ảnh nhỏ thì không: do trình duyệt, không do mạng.
      if (failed) _thumbsBlocked = true;
      return bytes;
    }
    return null;
  }

  @override
  Future<Stream<List<int>>> download(Item item) async {
    final media = await _api.files.get(item.id,
        downloadOptions: drive.DownloadOptions.fullMedia) as drive.Media;
    return media.stream;
  }

  static Future<Uint8List> _bytes(Stream<List<int>> stream) async {
    final builder = BytesBuilder(copy: false);
    await stream.forEach(builder.add);
    return builder.takeBytes();
  }
}
