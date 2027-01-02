import 'package:flutter/foundation.dart';
import 'package:file_selector/file_selector.dart' as selector;
import 'package:image_picker/image_picker.dart';
import 'package:mime/mime.dart';
import 'package:pasteboard/pasteboard.dart';

import '../data/models.dart';
import '../data/note_store.dart';
import 'share_in.dart';

bool get _android =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

Future<List<UploadSource>> pickFiles() async =>
    _android ? pickAndroid() : toSources(await selector.openFiles());

Future<List<UploadSource>> pickMedia() async => _android
    ? pickAndroid(const ['image/*', 'video/*'])
    : toSources(await ImagePicker().pickMultipleMedia());

/// Ảnh vừa chụp chưa có tên, đặt theo giờ chụp như máy ảnh của điện thoại.
String _captureName(XFile file) {
  final now = DateTime.now().toIso8601String().substring(0, 19);
  final dot = file.name.lastIndexOf('.');
  return '${now.replaceAll(RegExp('[-:]'), '').replaceAll('T', '_')}'
      '${dot < 0 ? '' : file.name.substring(dot)}';
}

Future<List<UploadSource>> _captured(XFile? file) async =>
    file == null ? const [] : toSources([file], name: _captureName(file), temporary: true);

Future<List<UploadSource>> takePhoto() async =>
    _captured(await ImagePicker().pickImage(source: ImageSource.camera));

Future<List<UploadSource>> takeVideo() async =>
    _captured(await ImagePicker().pickVideo(source: ImageSource.camera));

/// [name] thay cho tên của file tạm, khi biết tên gốc.
Future<List<UploadSource>> toSources(List<XFile> files,
        {String? name,
        bool temporary = false,
        ItemKind? kind,
        Duration? duration}) async => [
      for (final file in files)
        UploadSource(
          name: name ?? file.name,
          size: await file.length(),
          mimeType: _mime(file, name ?? file.name),
          open: () => readInChunks(file),
          path: kIsWeb ? null : file.path,
          temporary: temporary,
          kind: kind,
          duration: duration,
        ),
    ];

/// Mở lại file của hàng đợi gửi; null nếu file không còn hoặc đã đổi.
Future<UploadSource?> reopenSource(Map<String, Object?> saved) async {
  final file = XFile(saved['path']! as String);
  final size = saved['size']! as int;
  try {
    if (await file.length() != size) return null;
  } catch (_) {
    return null;
  }
  return UploadSource(
    name: saved['name']! as String,
    size: size,
    mimeType: saved['mime']! as String,
    kind: ItemKind.values.asNameMap()[saved['kind']],
    duration: switch (saved['ms']) {
      final int ms => Duration(milliseconds: ms),
      _ => null,
    },
    waveform: saved['wave'] as String?,
    open: () => readInChunks(file),
    path: file.path,
    temporary: saved['temp'] == true,
  );
}

String _mime(XFile file, String name) {
  final given = file.mimeType;
  if (given != null && given.contains('/')) return given;
  return lookupMimeType(name) ?? 'application/octet-stream';
}

/// Đọc từng khúc để file lớn không nằm trọn trong bộ nhớ, kể cả trên web.
Stream<List<int>> readInChunks(XFile file) async* {
  const step = 4 * 1024 * 1024;
  final length = await file.length();
  for (var start = 0; start < length; start += step) {
    final end = start + step < length ? start + step : length;
    yield* file.openRead(start, end);
  }
}

/// Ảnh hoặc file đang nằm trong bộ nhớ tạm; rỗng nếu chỉ có chữ.
Future<List<UploadSource>> clipboardSources() async {
  final paths = kIsWeb ? const <String>[] : await Pasteboard.files();
  if (paths.isNotEmpty) return toSources([for (final p in paths) XFile(p)]);
  final image = await Pasteboard.image;
  if (image == null || image.isEmpty) return const [];
  final time = DateTime.now().toIso8601String().substring(0, 19);
  return [
    UploadSource(
      name: 'Anh dan ${time.replaceAll('T', ' ').replaceAll(':', '-')}.png',
      size: image.length,
      mimeType: 'image/png',
      open: () => Stream.value(image),
    )
  ];
}
