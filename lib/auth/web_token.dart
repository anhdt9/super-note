import 'dart:convert';

/// Access token ngắn hạn của bản web, lưu được qua lần tải lại trang.
class WebToken {
  const WebToken(this.value, this.expiry);
  final String value;
  final DateTime expiry;

  bool isValid([DateTime? now]) => (now ?? DateTime.now()).isBefore(expiry);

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
}
