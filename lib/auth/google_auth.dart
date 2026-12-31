import 'dart:async';

import 'package:http/http.dart' as http;

import '../data/retry.dart';

/// Phiên không còn dùng được, cần chủ tài khoản đăng nhập lại.
class SignInRequired implements Exception {
  const SignInRequired([this.message = 'Phiên đăng nhập đã hết hạn.']);
  final String message;
  @override
  String toString() => message;
}

class SignInFailed implements Exception {
  const SignInFailed(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Phiên Google riêng của app, tách khỏi các tài khoản đăng nhập trên máy.
abstract class GoogleAuth {
  /// Có phiên đã lưu từ lần trước hay không.
  Future<bool> restore();
  Future<void> signIn();

  /// Ném [SignInRequired] khi không lấy được token mà không hỏi người dùng.
  Future<String> accessToken();

  /// Xóa phiên trên thiết bị này. [revoke] hủy luôn quyền đã cấp cho app; chỉ
  /// dùng khi đăng nhập nhầm tài khoản, vì nó có thể ảnh hưởng thiết bị khác.
  Future<void> signOut({bool revoke = false});
}

/// Gắn access token còn hạn vào từng yêu cầu, và không để yêu cầu nào treo mãi.
class AuthorizedClient extends http.BaseClient {
  AuthorizedClient(this._auth,
      [http.Client? inner,
      this.readTimeout = const Duration(seconds: 30),
      this.writeTimeout = const Duration(minutes: 5),
      this.firstPause = const Duration(milliseconds: 500)])
      : _inner = inner ?? http.Client();
  final GoogleAuth _auth;
  final http.Client _inner;

  /// Chờ tối đa bao lâu mà không có dữ liệu mới. File lớn vẫn tải được lâu tùy
  /// ý, miễn là dữ liệu còn chạy.
  final Duration readTimeout, writeTimeout;
  final Duration firstPause;

  static http.ClientException _slow(Uri url) =>
      http.ClientException('Mạng quá chậm hoặc mất kết nối');

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    // Không để token lọt ra ngoài máy chủ của Google.
    final host = request.url.host;
    if (request.url.scheme != 'https' ||
        !(host.endsWith('.googleapis.com') ||
            host.endsWith('.googleusercontent.com') ||
            host.endsWith('.google.com'))) {
      throw ArgumentError('Từ chối gửi token tới $host');
    }
    return request.method == 'GET' ? _read(request) : _write(request);
  }

  Future<void> _authorize(http.BaseRequest request) async {
    final token = await _auth
        .accessToken()
        .timeout(readTimeout * 2, onTimeout: () => throw _slow(request.url));
    request.headers['authorization'] = 'Bearer $token';
  }

  http.StreamedResponse _checked(http.StreamedResponse r) {
    if (r.statusCode == 401) throw const SignInRequired();
    return http.StreamedResponse(
        r.stream.timeout(readTimeout, onTimeout: (sink) {
          sink
            ..addError(_slow(r.request?.url ?? Uri()))
            ..close();
        }),
        r.statusCode,
        contentLength: r.contentLength,
        request: r.request,
        headers: r.headers,
        isRedirect: r.isRedirect,
        persistentConnection: r.persistentConnection,
        reasonPhrase: r.reasonPhrase);
  }

  /// Đọc thì lặp lại được nên tự thử lại; lệnh ghi thì không, tránh tạo trùng.
  Future<http.StreamedResponse> _read(http.BaseRequest request) =>
      retry(times: 2, firstPause: firstPause, () async {
        final copy = http.Request('GET', request.url)
          ..headers.addAll(request.headers)
          ..followRedirects = request.followRedirects;
        await _authorize(copy);
        final response = await _inner
            .send(copy)
            .timeout(readTimeout, onTimeout: () => throw _slow(copy.url));
        final status = response.statusCode;
        if (status == 429 || status >= 500) {
          throw http.ClientException('Google đang bận ($status)');
        }
        return _checked(response);
      });

  Future<http.StreamedResponse> _write(http.BaseRequest request) async {
    await _authorize(request);
    final done = Completer<http.StreamedResponse>();
    Timer? timer;
    void beat() {
      timer?.cancel();
      if (done.isCompleted) return;
      timer = Timer(writeTimeout, () {
        if (!done.isCompleted) done.completeError(_slow(request.url));
      });
    }

    beat();
    unawaited(_inner.send(_Watched(request, beat)).then((r) {
      if (!done.isCompleted) done.complete(r);
    }, onError: (Object e, StackTrace s) {
      if (!done.isCompleted) done.completeError(e, s);
    }));
    try {
      return _checked(await done.future);
    } finally {
      timer?.cancel();
    }
  }

  @override
  void close() => _inner.close();
}

/// Báo mỗi khi có thêm dữ liệu được gửi đi.
class _Watched extends http.BaseRequest {
  _Watched(this._request, this._onData)
      : super(_request.method, _request.url) {
    contentLength = _request.contentLength;
    followRedirects = _request.followRedirects;
    persistentConnection = _request.persistentConnection;
    headers.addAll(_request.headers);
  }
  final http.BaseRequest _request;
  final void Function() _onData;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(_request.finalize().map((chunk) {
      _onData();
      return chunk;
    }));
  }
}
