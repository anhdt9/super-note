import 'package:http/http.dart' as http;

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

/// Gắn access token còn hạn vào từng yêu cầu.
class AuthorizedClient extends http.BaseClient {
  AuthorizedClient(this._auth, [http.Client? inner])
      : _inner = inner ?? http.Client();
  final GoogleAuth _auth;
  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    // Không để token lọt ra ngoài máy chủ của Google.
    final host = request.url.host;
    if (request.url.scheme != 'https' ||
        !(host.endsWith('.googleapis.com') ||
            host.endsWith('.googleusercontent.com') ||
            host.endsWith('.google.com'))) {
      throw ArgumentError('Từ chối gửi token tới $host');
    }
    request.headers['authorization'] = 'Bearer ${await _auth.accessToken()}';
    final response = await _inner.send(request);
    if (response.statusCode == 401) throw const SignInRequired();
    return response;
  }

  @override
  void close() => _inner.close();
}
