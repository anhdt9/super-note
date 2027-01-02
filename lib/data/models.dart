import 'package:collection/collection.dart';

const _sets = SetEquality<String>();

enum ItemKind {
  photo('Ảnh'),
  video('Video'),
  audio('Âm thanh'),
  voice('Ghi âm'),
  file('Tệp'),
  link('Link'),
  note('Ghi chú');

  const ItemKind(this.label);
  final String label;

  bool get isVisual => this == photo || this == video;
  bool get isSound => this == audio || this == voice;
  bool get isText => this == note || this == link;

  static ItemKind fromMime(String mime) {
    if (mime.startsWith('image/')) return photo;
    if (mime.startsWith('video/')) return video;
    if (mime.startsWith('audio/')) return audio;
    return file;
  }

  static ItemKind fromText(String text) =>
      urlPattern.hasMatch(text) ? link : note;
}

final urlPattern = RegExp(r'https?://[^\s<>"]+', caseSensitive: false);

class Channel {
  const Channel({
    required this.id,
    required this.name,
    required this.emoji,
    this.pinned = false,
    this.archived = false,
    this.folders = const {},
    this.importId,
    this.parentId,
    this.topics = false,
  });
  final String id, name, emoji;

  /// Kênh cha nếu đây là một chủ đề; null nếu là kênh thường.
  final String? parentId;

  /// Kênh được chia thành các chủ đề, như nhóm có topic của Telegram.
  final bool topics;

  /// Mã cuộc trò chuyện gốc nếu kênh được nhập từ app khác.
  final String? importId;
  final bool pinned, archived;

  /// Tên các thư mục (tab) chứa kênh này.
  final Set<String> folders;

  Channel copyWith({
    String? name,
    String? emoji,
    bool? pinned,
    bool? archived,
    Set<String>? folders,
    bool? topics,
  }) =>
      Channel(
        id: id,
        name: name ?? this.name,
        emoji: emoji ?? this.emoji,
        pinned: pinned ?? this.pinned,
        archived: archived ?? this.archived,
        folders: folders ?? this.folders,
        importId: importId,
        parentId: parentId,
        topics: topics ?? this.topics,
      );

  Channel withParent(String? parentId) => Channel(
      id: id,
      name: name,
      emoji: emoji,
      pinned: pinned,
      archived: archived,
      folders: folders,
      importId: importId,
      topics: topics,
      parentId: parentId);

  bool sameAs(Channel o) =>
      identical(this, o) ||
      id == o.id &&
          name == o.name &&
          emoji == o.emoji &&
          pinned == o.pinned &&
          archived == o.archived &&
          topics == o.topics &&
          importId == o.importId &&
          parentId == o.parentId &&
          _sets.equals(folders, o.folders);

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'emoji': emoji,
        if (pinned) 'pinned': true,
        if (archived) 'archived': true,
        if (topics) 'topics': true,
        if (folders.isNotEmpty) 'folders': folders.toList(),
        'import': ?importId,
        'parent': ?parentId,
      };

  factory Channel.fromJson(Map<String, dynamic> j) => Channel(
      id: j['id'] as String,
      name: j['name'] as String,
      emoji: j['emoji'] as String,
      pinned: j['pinned'] == true,
      archived: j['archived'] == true,
      topics: j['topics'] == true,
      folders: {...?(j['folders'] as List?)?.cast<String>()},
      importId: j['import'] as String?,
      parentId: j['parent'] as String?);
}

class Item {
  const Item({
    required this.id,
    required this.channelId,
    required this.kind,
    required this.name,
    required this.text,
    required this.createdAt,
    this.mimeType = 'application/octet-stream',
    this.size = 0,
    this.truncated = false,
    this.thumbnailUrl,
    this.aspectRatio,
    this.replyTo,
    this.albumId,
    this.pinned = false,
    this.edited = false,
    this.tags = const {},
    this.duration,
    this.waveform,
    this.hash,
    this.importId,
  });

  final String id, channelId, name, mimeType;
  final ItemKind kind;

  /// Nội dung ghi chú, hoặc chú thích của file.
  final String text;

  /// Ghi chú dài: [text] chỉ là phần đầu, phần còn lại nằm trong file.
  final bool truncated;
  final DateTime createdAt;
  final int size;
  final String? thumbnailUrl;
  final double? aspectRatio;

  /// id của mục được trả lời.
  final String? replyTo;

  /// Các ảnh/video gửi cùng lúc có chung albumId.
  final String? albumId;
  final bool pinned;

  /// Chữ đã được sửa sau khi gửi.
  final bool edited;

  /// Biểu cảm gắn lên mục, dùng như nhãn để lọc.
  final Set<String> tags;
  final Duration? duration;

  /// Dạng sóng của tin thoại; null nếu không ghi trong app này.
  final String? waveform;

  /// Mã băm nội dung, đổi khi file bị sửa; null nếu không biết.
  final String? hash;

  /// Mã tin nhắn gốc nếu được nhập từ app khác. Kết thúc bằng @ nghĩa là tin
  /// của người khác: dòng đầu của [text] là tên người gửi, in đậm.
  final String? importId;

  static final _senderLine = RegExp(r'^\*\*(.+?)\*\*(?:\n|$)');
  RegExpMatch? get _sent => importId?.endsWith('@') ?? false
      ? _senderLine.firstMatch(text)
      : null;

  /// Người gửi; null nếu là của chính mình.
  String? get sender => _sent?[1];

  /// [text] không kèm dòng tên người gửi.
  String get body => text.substring(_sent?.end ?? 0);

  Item withText(String text) => Item(
      id: id,
      channelId: channelId,
      kind: kind,
      name: name,
      text: text,
      createdAt: createdAt,
      mimeType: mimeType,
      size: size,
      truncated: truncated,
      thumbnailUrl: thumbnailUrl,
      aspectRatio: aspectRatio,
      replyTo: replyTo,
      albumId: albumId,
      pinned: pinned,
      edited: edited || rewords(this.text, text),
      tags: tags,
      duration: duration,
      waveform: waveform,
      hash: hash,
      importId: importId);

  /// Cùng nội dung chữ. Ghi chú dài chỉ mang phần đầu trong [text] nên phải so
  /// cả mã băm; chú thích của file thì ngược lại, không làm đổi mã băm.
  bool sameTextAs(Item o) =>
      text == o.text &&
      (!kind.isText || hash == null || o.hash == null || hash == o.hash);

  /// Google đổi địa chỉ ảnh thu nhỏ sau mỗi lần hỏi, nên chỉ so có hay chưa.
  bool sameAs(Item o) =>
      identical(this, o) ||
      id == o.id &&
          channelId == o.channelId &&
          kind == o.kind &&
          name == o.name &&
          text == o.text &&
          createdAt == o.createdAt &&
          mimeType == o.mimeType &&
          size == o.size &&
          truncated == o.truncated &&
          (thumbnailUrl == null) == (o.thumbnailUrl == null) &&
          aspectRatio == o.aspectRatio &&
          replyTo == o.replyTo &&
          albumId == o.albumId &&
          pinned == o.pinned &&
          edited == o.edited &&
          duration == o.duration &&
          waveform == o.waveform &&
          hash == o.hash &&
          importId == o.importId &&
          _sets.equals(tags, o.tags);

  /// Không giữ [thumbnailUrl]: địa chỉ này hết hạn sau vài giờ.
  Map<String, Object?> toJson() => {
        'id': id,
        'channel': channelId,
        'kind': kind.name,
        'name': name,
        if (text.isNotEmpty) 'text': text,
        'at': createdAt.microsecondsSinceEpoch,
        'mime': mimeType,
        'size': size,
        if (truncated) 'long': true,
        'ratio': ?aspectRatio,
        'reply': ?replyTo,
        'album': ?albumId,
        if (pinned) 'pinned': true,
        if (edited) 'edited': true,
        if (tags.isNotEmpty) 'tags': tags.toList(),
        'ms': ?duration?.inMilliseconds,
        'wave': ?waveform,
        'hash': ?hash,
        'import': ?importId,
      };

  factory Item.fromJson(Map<String, dynamic> j) => Item(
      id: j['id'] as String,
      channelId: j['channel'] as String,
      kind: ItemKind.values.byName(j['kind'] as String),
      name: j['name'] as String,
      text: j['text'] as String? ?? '',
      createdAt: DateTime.fromMicrosecondsSinceEpoch(j['at'] as int),
      mimeType: j['mime'] as String,
      size: j['size'] as int,
      truncated: j['long'] == true,
      aspectRatio: (j['ratio'] as num?)?.toDouble(),
      replyTo: j['reply'] as String?,
      albumId: j['album'] as String?,
      pinned: j['pinned'] == true,
      edited: j['edited'] == true,
      tags: {...?(j['tags'] as List?)?.cast<String>()},
      duration: switch (j['ms']) {
        final int ms => Duration(milliseconds: ms),
        _ => null,
      },
      waveform: j['wave'] as String?,
      hash: j['hash'] as String?,
      importId: j['import'] as String?);
}

final _taskMark = RegExp(r'^- \[[ x]\]', multiLine: true);

/// Lời có đổi không. Đánh dấu xong một việc thì không tính là sửa tin.
bool rewords(String before, String after) =>
    before.replaceAll(_taskMark, '') != after.replaceAll(_taskMark, '');

class ItemPage {
  const ItemPage(this.items, [this.nextToken]);

  /// Mới nhất trước.
  final List<Item> items;
  final String? nextToken;
}

class UploadCancelled implements Exception {
  const UploadCancelled();
  @override
  String toString() => 'Đã hủy tải lên.';
}

String formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value < 10 ? 1 : 0)} ${units[unit]}';
}
