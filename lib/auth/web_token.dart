import 'dart:convert';

/// Access token ngắn hạn của bản web, lưu được qua lần đóng mở trình duyệt.
class WebToken {
  const WebToken(this.value, this.expiry);
  final String value;
  final DateTime expiry;

  bool isValid([DateTime? now]) => (now ?? DateTime.now()).isBefore(expiry);

  /// Còn dưới 10 phút hoặc đã hết hạn.
  bool needsRenewal([DateTime? now]) => !(now ?? DateTime.now())
      .isBefore(expiry.subtract(const Duration(minutes: 10)));

  String encode() => jsonEncode(
      {'token': value, 'expiry': expiry.millisecondsSinceEpoch});

  /// Null nếu chưa lưu, hỏng hoặc đã hết hạn.
  static WebToken? decode(String? saved, [DateTime? now]) {
    if (saved == null) return null;
    try {
      if (jsonDecode(saved)
          case {'token': final String value, 'expiry': final int expiry}) {
        final token =
            WebToken(value, DateTime.fromMillisecondsSinceEpoch(expiry));
        return token.isValid(now) ? token : null;
      }
    } on FormatException {
      // Dữ liệu hỏng: coi như chưa đăng nhập.
    }
    return null;
  }

  /// Địa chỉ xin token mới mà không hỏi gì, Google trả về ngay [redirect].
  static Uri silentUri(
          {required String clientId,
          required String scope,
          required String email,
          required String redirect,
          required String state}) =>
      Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
        'client_id': clientId,
        'redirect_uri': redirect,
        'response_type': 'token',
        'scope': scope,
        if (email.isNotEmpty) 'login_hint': email,
        'prompt': 'none',
        'state': state,
      });

  /// Đọc phần Google trả về. Null nếu bị từ chối, hoặc [state] không khớp
  /// (không phải do trang này yêu cầu).
  static WebToken? fromRedirect(String? response, String? state,
      [DateTime? now]) {
    if (response == null || state == null || state.isEmpty) return null;
    final Map<String, String> data;
    try {
      data = Uri.splitQueryString(response);
    } on ArgumentError {
      return null;
    }
    final token = data['access_token'] ?? '';
    if (token.isEmpty || data['state'] != state) return null;
    final seconds = int.tryParse(data['expires_in'] ?? '') ?? 3600;
    return WebToken(
        token, (now ?? DateTime.now()).add(Duration(seconds: seconds - 60)));
  }
}
