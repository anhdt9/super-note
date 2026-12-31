import 'dart:async';
import 'dart:io';

import 'package:googleapis/drive/v3.dart' show DetailedApiRequestError;
import 'package:http/http.dart' show ClientException;

Iterable<String> driveReasons(DetailedApiRequestError e) =>
    e.errors.map((d) => d.reason ?? '');

/// Lỗi mạng hoặc bị giới hạn tốc độ: thử lại sau thì được.
bool isTemporaryError(Object e) =>
    e is SocketException ||
    e is ClientException ||
    e is TimeoutException ||
    e is HttpException ||
    e is DetailedApiRequestError &&
        (e.status == 429 ||
            (e.status ?? 0) >= 500 ||
            e.status == 403 &&
                driveReasons(e)
                    .any((r) => r.toLowerCase().contains('ratelimit')));

/// Thử lại khi gặp lỗi tạm thời, khoảng nghỉ gấp đôi sau mỗi lần.
///
/// Lệnh tạo mới phải có [alreadyDone]: mất phản hồi giữa chừng thì có thể máy
/// chủ đã nhận rồi, gửi lại sẽ thành hai bản.
Future<T> retry<T>(Future<T> Function() action,
    {int times = 6,
    Duration firstPause = const Duration(seconds: 1),
    bool Function()? stopped,
    Future<T?> Function()? alreadyDone}) async {
  var pause = firstPause;
  for (var attempt = 0;; attempt++) {
    try {
      if (attempt > 0 && alreadyDone != null) {
        final existing = await alreadyDone();
        if (existing != null) return existing;
      }
      return await action();
    } catch (e) {
      if ((stopped?.call() ?? false) ||
          attempt >= times ||
          !isTemporaryError(e)) {
        rethrow;
      }
      await Future<void>.delayed(pause);
      pause *= 2;
    }
  }
}
