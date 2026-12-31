import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'google_auth.dart';

abstract class TokenStore {
  Future<String?> read();
  Future<void> write(String token);
  Future<void> clear();
}

/// Bước mở trình duyệt, khác nhau theo nền tảng. Nhận hàm dựng URL từ
/// redirect URI, trả về URL mà Google chuyển hướng về cùng redirect URI đó.
typedef BrowserStep = Future<({Uri result, String redirectUri})> Function(
    Uri Function(String redirectUri) buildUrl, String state);

/// Authorization Code + PKCE cho app cài trên máy.
class OAuthFlow implements GoogleAuth {
  OAuthFlow({
    required this.clientId,
    this.clientSecret = '',
    required this.scope,
    required this.loginHint,
    required this.store,
    required this.browser,
    http.Client? client,
    DateTime Function()? now,
  })  : _http = client ?? http.Client(),
        _now = now ?? DateTime.now;

  static final _authUri =
      Uri.https('accounts.google.com', '/o/oauth2/v2/auth');
  static final _tokenUri = Uri.https('oauth2.googleapis.com', '/token');
  static final _revokeUri = Uri.https('oauth2.googleapis.com', '/revoke');

  final String clientId, clientSecret, scope, loginHint;
  final TokenStore store;
  final BrowserStep browser;
  final http.Client _http;
  final DateTime Function() _now;

  String? _access;
  DateTime? _expiry;
  Future<String>? _refreshing;

  @override
  Future<bool> restore() async => await store.read() != null;

  @override
  Future<void> signIn() async {
    final verifier = _random(64);
    final state = _random(32);
    final challenge = base64UrlEncode(sha256.convert(ascii.encode(verifier)).bytes)
        .replaceAll('=', '');

    final step = await browser(
      (redirectUri) => _authUri.replace(queryParameters: {
        'client_id': clientId,
        'redirect_uri': redirectUri,
        'response_type': 'code',
        'scope': scope,
        'state': state,
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        'access_type': 'offline',
        'prompt': 'consent',
        'login_hint': loginHint,
      }),
      state,
    );

    final params = step.result.queryParameters;
    if (params['state'] != state) {
      throw const SignInFailed('Phản hồi đăng nhập không hợp lệ, hãy thử lại.');
    }
    if (params['error'] != null) {
      throw SignInFailed(params['error'] == 'access_denied'
          ? 'Bạn chưa cấp quyền cho app.'
          : 'Google báo lỗi: ${params['error']}');
    }
    final code = params['code'];
    if (code == null) throw const SignInFailed('Không nhận được mã đăng nhập.');

    final json = await _token({
      'grant_type': 'authorization_code',
      'code': code,
      'code_verifier': verifier,
      'redirect_uri': step.redirectUri,
    });
    final refresh = json['refresh_token'] as String?;
    if (refresh == null) {
      throw const SignInFailed('Google không trả về refresh token.');
    }
    await store.write(refresh);
    _remember(json);
  }

  @override
  Future<String> accessToken() async {
    final token = _access, expiry = _expiry;
    if (token != null && expiry != null && _now().isBefore(expiry)) {
      return token;
    }
    // Nhiều yêu cầu cùng lúc chỉ làm mới token một lần.
    return _refreshing ??= _refresh().whenComplete(() => _refreshing = null);
  }

  Future<String> _refresh() async {
    final refresh = await store.read();
    if (refresh == null) throw const SignInRequired('Bạn chưa đăng nhập.');
    final json =
        await _token({'grant_type': 'refresh_token', 'refresh_token': refresh});
    return _remember(json);
  }

  String _remember(Map<String, dynamic> json) {
    final seconds = (json['expires_in'] as num?)?.toInt() ?? 3600;
    _expiry = _now().add(Duration(seconds: seconds - 60));
    return _access = json['access_token'] as String;
  }

  Future<Map<String, dynamic>> _token(Map<String, String> body) async {
    final response = await _http.post(_tokenUri, body: {
      'client_id': clientId,
      if (clientSecret.isNotEmpty) 'client_secret': clientSecret,
      ...body,
    });
    Map<String, dynamic> json;
    try {
      json = jsonDecode(response.body) as Map<String, dynamic>;
    } on FormatException {
      throw SignInFailed('Máy chủ Google lỗi (${response.statusCode}).');
    }
    if (response.statusCode == 200) return json;
    if (json['error'] == 'invalid_grant') {
      await _clear();
      throw const SignInRequired();
    }
    throw SignInFailed(
        'Đăng nhập lỗi: ${json['error_description'] ?? json['error']}');
  }

  Future<void> _clear() async {
    _access = null;
    _expiry = null;
    await store.clear();
  }

  @override
  Future<void> signOut({bool revoke = false}) async {
    final refresh = await store.read();
    await _clear();
    if (revoke && refresh != null) {
      try {
        await _http.post(_revokeUri, body: {'token': refresh});
      } catch (_) {
        // Token đã xóa khỏi máy; không hủy được từ xa cũng không sao.
      }
    }
  }

  static String _random(int length) {
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
    final random = Random.secure();
    return List.generate(length, (_) => chars[random.nextInt(chars.length)])
        .join();
  }
}
