import 'dart:typed_data';

import 'models.dart';

/// File chờ tải lên; [open] có thể gọi lại khi cần thử lại.
class UploadSource {
  const UploadSource({
    required this.name,
    required this.size,
    required this.mimeType,
    required this.open,
    this.kind,
    this.duration,
  });
  final String name, mimeType;
  final int size;
  final Stream<List<int>> Function() open;

  /// Ép loại, ví dụ ghi âm; mặc định suy ra từ [mimeType].
  final ItemKind? kind;
  final Duration? duration;

  ItemKind get effectiveKind => kind ?? ItemKind.fromMime(mimeType);
}

abstract class NoteStore {
  /// Gồm cả các chủ đề, nhận ra bằng [Channel.parentId].
  Future<List<Channel>> channels();
  Future<Channel> createChannel(String name, String emoji,
      {String? importId, String? parentId, bool topics = false});

  /// Lưu tên, biểu tượng, ghim, lưu trữ, thư mục và chế độ chủ đề của [channel].
  Future<Channel> updateChannel(Channel channel);
  Future<void> deleteChannel(String id);

  /// [channelId] null nghĩa là tìm trong mọi kênh.
  Future<ItemPage> items({
    String? channelId,
    String query = '',
    Set<ItemKind> kinds = const {},
    String? tag,
    bool pinnedOnly = false,
    String? pageToken,
    int limit = 50,
  });

  /// null nếu mục đã bị xóa.
  Future<Item?> item(String id);

  Future<Item> addNote(String channelId, String text,
      {String? replyTo,
      DateTime? createdAt,
      String? importId,
      bool pinned = false});

  /// Mục mang [importId] trong kênh; null nếu chưa có.
  Future<Item?> findImported(String channelId, String importId);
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
  });

  Future<Item> editText(Item item, String text);
  Future<Item> rename(Item item, String name);
  Future<Item> move(Item item, String channelId);
  Future<Item> setPinned(Item item, bool pinned);
  Future<Item> setTags(Item item, Set<String> tags);
  Future<Item> setReplyTo(Item item, String? replyTo);

  /// Chuyển tiếp: tạo bản sao ở kênh khác, không kèm ghim và trả lời.
  Future<Item> copyTo(Item item, String channelId, {String? albumId});

  /// Đưa vào thùng rác của Drive, khôi phục được bằng [restore].
  Future<void> delete(String id);
  Future<void> restore(String id);

  Future<Uint8List?> thumbnail(Item item);
  Future<Stream<List<int>>> download(Item item);

  /// Địa chỉ để phát trực tiếp không cần tải hết; null nếu phải tải về trước.
  Future<({String url, Map<String, String> headers})?> streamSource(Item item);

  /// Dung lượng của tài khoản; total null nếu không giới hạn.
  Future<({int used, int? total})> storage();
}

Stream<List<int>> trackUpload(
  Stream<List<int>> source,
  void Function(int sent)? onProgress,
  bool Function()? isCancelled,
) async* {
  var sent = 0;
  await for (final chunk in source) {
    if (isCancelled?.call() ?? false) throw const UploadCancelled();
    yield chunk;
    sent += chunk.length;
    onProgress?.call(sent);
  }
  if (isCancelled?.call() ?? false) throw const UploadCancelled();
}

String noteTitle(String text) {
  final line = text.trim().split('\n').first.trim();
  final runes = line.runes;
  return runes.length <= 60
      ? line
      : '${String.fromCharCodes(runes.take(60))}…';
}
