import 'dart:convert';

import '../data/note_store.dart';
import '../data/uploads.dart';
import '../prefs.dart';
import 'sources.dart';

/// Hàng đợi gửi nằm trên máy này, để đóng app hay mất mạng không mất nội dung.
class DeviceOutbox implements Outbox {
  const DeviceOutbox();

  @override
  List<Map<String, Object?>> load() {
    try {
      final saved = jsonDecode(Prefs.instance.outbox);
      return saved is List
          ? saved.whereType<Map<String, Object?>>().toList()
          : const [];
    } on FormatException {
      return const [];
    }
  }

  @override
  void save(List<Map<String, Object?>> tasks) =>
      Prefs.instance.outbox = tasks.isEmpty ? '' : jsonEncode(tasks);

  @override
  Future<UploadSource?> reopen(Map<String, Object?> file) => reopenSource(file);

  /// Các file tạm còn đang chờ gửi, không được dọn.
  Set<String> get paths => {
        for (final t in load())
          if (t['file'] case {'path': final String path}) path
      };
}
