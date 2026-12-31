import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config.dart';
import 'google_auth.dart';
import 'oauth_flow.dart';

GoogleAuth createGoogleAuth() {
  final mobile = Platform.isAndroid || Platform.isIOS;
  return OAuthFlow(
    clientId: AppConfig.clientId,
    clientSecret: mobile ? '' : AppConfig.desktopClientSecret,
    scope: AppConfig.driveScope,
    loginHint: AppConfig.ownerEmail,
    store: _SecureTokenStore(),
    browser: mobile ? _mobileBrowser : loopbackBrowser,
  );
}

class _SecureTokenStore implements TokenStore {
  static const _key = 'google_refresh_token';
  static const _storage = FlutterSecureStorage(
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  @override
  Future<String?> read() => _storage.read(key: _key);
  @override
  Future<void> write(String token) => _storage.write(key: _key, value: token);
  @override
  Future<void> clear() => _storage.delete(key: _key);
}

Future<({Uri result, String redirectUri})> _mobileBrowser(
    Uri Function(String) buildUrl, String state) async {
  // com.googleusercontent.apps.<id> là client ID viết ngược.
  final scheme = AppConfig.clientId.split('.').reversed.join('.');
  final redirectUri = '$scheme:/oauth2redirect';
  try {
    final result = await FlutterWebAuth2.authenticate(
      url: buildUrl(redirectUri).toString(),
      callbackUrlScheme: scheme,
    );
    return (result: Uri.parse(result), redirectUri: redirectUri);
  } on PlatformException catch (e) {
    if (e.code == 'CANCELED') throw const SignInFailed('Đã hủy đăng nhập.');
    throw SignInFailed('Không mở được trang đăng nhập: ${e.message}');
  }
}

/// Desktop: mở trình duyệt mặc định và chờ Google gọi về 127.0.0.1.
Future<({Uri result, String redirectUri})> loopbackBrowser(
  Uri Function(String) buildUrl,
  String state, {
  Future<bool> Function(Uri)? open,
  Duration timeout = const Duration(minutes: 5),
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  try {
    final redirectUri = 'http://127.0.0.1:${server.port}';
    final opened = await (open ??
        (uri) => launchUrl(uri, mode: LaunchMode.externalApplication))(
        buildUrl(redirectUri));
    if (!opened) throw const SignInFailed('Không mở được trình duyệt.');

    final result = await _waitForCallback(server, state).timeout(timeout,
        onTimeout: () =>
            throw const SignInFailed('Hết thời gian chờ đăng nhập.'));
    return (result: result, redirectUri: redirectUri);
  } finally {
    await server.close();
  }
}

Future<Uri> _waitForCallback(HttpServer server, String state) async {
  await for (final request in server) {
    // Bỏ qua favicon và mọi yêu cầu không mang đúng state của lần này.
    final matches = request.uri.queryParameters['state'] == state;
    request.response
      ..statusCode = matches ? 200 : 404
      ..headers.contentType = ContentType.html;
    if (matches) {
      request.response.write('<!doctype html><meta charset="utf-8">'
          '<title>Super Note</title>'
          '<body style="font-family:sans-serif;text-align:center;padding:4rem">'
          '<h2>Đã xong</h2><p>Bạn có thể đóng tab này và quay lại Super Note.</p>');
    }
    await request.response.close();
    if (matches) return request.uri;
  }
  throw const SignInFailed('Đăng nhập bị gián đoạn.');
}
