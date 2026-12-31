import 'package:flutter/foundation.dart';

/// Giá trị lấy từ `--dart-define-from-file=config.json` lúc build.
class AppConfig {
  static const ownerEmail = String.fromEnvironment('OWNER_EMAIL');
  static const desktopClientId = String.fromEnvironment('CLIENT_ID_DESKTOP');
  static const desktopClientSecret =
      String.fromEnvironment('CLIENT_SECRET_DESKTOP');
  static const androidClientId = String.fromEnvironment('CLIENT_ID_ANDROID');
  static const iosClientId = String.fromEnvironment('CLIENT_ID_IOS');
  static const webClientId = String.fromEnvironment('CLIENT_ID_WEB');

  /// Chỉ các file do chính app tạo, không đụng tới phần còn lại của Drive.
  static const driveScope = 'https://www.googleapis.com/auth/drive.file';

  static String get clientId {
    if (kIsWeb) return webClientId;
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => androidClientId,
      TargetPlatform.iOS => iosClientId,
      _ => desktopClientId,
    };
  }

  static bool get isConfigured => ownerEmail.isNotEmpty && clientId.isNotEmpty;
}

/// Gmail bỏ qua dấu chấm và phần sau dấu +, nên so sánh theo dạng chuẩn hóa.
String normalizeEmail(String email) {
  final value = email.trim().toLowerCase();
  final at = value.lastIndexOf('@');
  if (at < 0) return value;
  var local = value.substring(0, at);
  final domain = value.substring(at + 1);
  if (domain == 'gmail.com' || domain == 'googlemail.com') {
    local = local.split('+').first.replaceAll('.', '');
    return '$local@gmail.com';
  }
  return '$local@$domain';
}

bool isOwner(String email, {String owner = AppConfig.ownerEmail}) =>
    owner.trim().isNotEmpty && normalizeEmail(email) == normalizeEmail(owner);
