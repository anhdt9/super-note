import 'dart:async';

import 'package:cross_file/cross_file.dart';
import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

import '../data/models.dart';
import '../data/note_store.dart';
import '../data/waveform.dart';
import 'file_actions.dart';
import 'sources.dart';

class VoiceRecorder {
  final _recorder = AudioRecorder();
  final _watch = Stopwatch();
  String _name = '', _mime = '';

  /// Độ lớn đo mỗi 100 ms, để vẽ dạng sóng.
  final _levels = <double>[];
  StreamSubscription<Amplitude>? _meter;

  /// Độ lớn hiện tại từ 0 tới 1, cho vòng sóng quanh nút ghi.
  final level = ValueNotifier(.0);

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
    _levels.clear();
    _meter = _recorder
        .onAmplitudeChanged(const Duration(milliseconds: 100))
        .listen((a) {
      _levels.add(a.current);
      level.value = (1 + a.current / 45).clamp(0, 1).toDouble();
    },
            onError: (Object e) => debugPrint('Không đo được độ lớn: $e'));
    return true;
  }

  Future<UploadSource?> finish() async {
    _watch.stop();
    unawaited(_meter?.cancel());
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
      waveform: encodeWaveform(_levels),
      path: kIsWeb ? null : path,
      temporary: !kIsWeb,
    );
  }

  Future<void> cancel() async {
    _watch.stop();
    unawaited(_meter?.cancel());
    await _recorder.cancel();
  }

  void dispose() {
    _recorder.dispose().catchError((Object e) {
      debugPrint('Đóng micro lỗi: $e');
    });
  }
}
