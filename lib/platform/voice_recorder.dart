import 'package:cross_file/cross_file.dart';
import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

import '../data/models.dart';
import '../data/note_store.dart';
import 'file_actions.dart';
import 'sources.dart';

class VoiceRecorder {
  final _recorder = AudioRecorder();
  final _watch = Stopwatch();
  String _name = '', _mime = '';

  Duration get elapsed => _watch.elapsed;

  /// false nếu người dùng không cho dùng micro.
  Future<bool> start() async {
    if (!await _recorder.hasPermission()) return false;
    final aac = await _recorder.isEncoderSupported(AudioEncoder.aacLc);
    final now = DateTime.now().toIso8601String().substring(0, 19);
    _name = 'Ghi am ${now.replaceAll('T', ' ').replaceAll(':', '-')}'
        '${aac ? '.m4a' : '.webm'}';
    _mime = aac ? 'audio/mp4' : 'audio/webm';
    await _recorder.start(
      RecordConfig(
          encoder: aac ? AudioEncoder.aacLc : AudioEncoder.opus,
          numChannels: 1,
          bitRate: 64000),
      path: await recordingPath(_name),
    );
    _watch
      ..reset()
      ..start();
    return true;
  }

  Future<UploadSource?> finish() async {
    _watch.stop();
    final path = await _recorder.stop();
    if (path == null) return null;
    final file = XFile(path);
    final size = await file.length();
    if (size == 0) return null;
    return UploadSource(
      name: _name,
      size: size,
      mimeType: _mime,
      open: () => readInChunks(file),
      kind: ItemKind.voice,
      duration: _watch.elapsed,
      path: kIsWeb ? null : path,
      temporary: !kIsWeb,
    );
  }

  Future<void> cancel() async {
    _watch.stop();
    await _recorder.cancel();
  }

  void dispose() => _recorder.dispose().catchError((Object e) {
        debugPrint('Đóng micro lỗi: $e');
      });
}
