import 'package:cross_file/cross_file.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/note_store.dart';
import 'sources.dart';

/// Nội dung app khác chia sẻ vào (hiện chỉ có trên Android).
class SharedContent {
  const SharedContent(this.text, this.files);
  final String text;
  final List<UploadSource> files;
}

const _channel = MethodChannel('super_note/share');

/// Lấy nội dung đang chờ (nếu có) và xóa khỏi hàng chờ.
Future<SharedContent?> takeSharedContent() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
  try {
    final data = await _channel.invokeMapMethod<String, Object?>('take');
    if (data == null) return null;
    final files = await toSources([
      for (final f in (data['files'] as List? ?? const []).cast<Map>())
        XFile(f['path'] as String,
            name: f['name'] as String, mimeType: f['mime'] as String?)
    ]);
    final text = (data['text'] as String? ?? '').trim();
    return text.isEmpty && files.isEmpty ? null : SharedContent(text, files);
  } on MissingPluginException {
    return null;
  }
}
