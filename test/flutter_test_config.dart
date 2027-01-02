import 'dart:async';

import 'package:super_note/ui/tg_motion.dart';

/// Bài kiểm thử tua thời gian từng đoạn dài, nên không giới hạn bước của
/// chuyển động.
Future<void> testExecutable(FutureOr<void> Function() run) async {
  Steady.enabled = false;
  await run();
}
