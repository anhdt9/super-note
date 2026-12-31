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

/// Bản tạm có tên ngẫu nhiên, nên tên gốc phải đi kèm riêng.
Future<List<UploadSource>> _sources(List? files) async => [
      for (final f in (files ?? const []).cast<Map>())
        ...(await toSources([
          XFile(f['path'] as String, mimeType: f['mime'] as String?)
        ], name: f['name'] as String, temporary: true))
    ];

/// Chọn file trên Android với đúng tên gốc; [types] rỗng là mọi loại.
Future<List<UploadSource>> pickAndroid([List<String> types = const []]) async =>
    _sources(await _channel.invokeListMethod<Object?>('pick', types));

/// Lấy nội dung đang chờ (nếu có) và xóa khỏi hàng chờ.
Future<SharedContent?> takeSharedContent() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
  try {
    final data = await _channel.invokeMapMethod<String, Object?>('take');
    if (data == null) return null;
    final files = await _sources(data['files'] as List?);
    final text = (data['text'] as String? ?? '').trim();
    return text.isEmpty && files.isEmpty ? null : SharedContent(text, files);
  } on MissingPluginException {
    return null;
  }
}
