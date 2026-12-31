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
    this.tags = const {},
    this.duration,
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

  /// Biểu cảm gắn lên mục, dùng như nhãn để lọc.
  final Set<String> tags;
  final Duration? duration;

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
}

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
