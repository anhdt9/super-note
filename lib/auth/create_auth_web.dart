import 'dart:async';

import 'package:google_identity_services_web/loader.dart' as gis;
import 'package:google_identity_services_web/oauth2.dart';
import 'package:web/web.dart' as web;

import '../config.dart';
import 'google_auth.dart';
import 'web_token.dart';

GoogleAuth createGoogleAuth() => _WebAuth();

/// Trình duyệt không được cấp refresh token, chỉ có token sống khoảng 1 giờ.
/// Token nằm trong sessionStorage: còn khi tải lại trang, mất khi đóng tab.
class _WebAuth implements GoogleAuth {
  static const _key = 'super_note.session';
  WebToken? _token;

  void _save(WebToken? token) {
    _token = token;
    try {
      token == null
          ? web.window.sessionStorage.removeItem(_key)
          : web.window.sessionStorage.setItem(_key, token.encode());
    } catch (_) {
      // Trình duyệt chặn lưu trữ: phiên chỉ còn trong bộ nhớ.
    }
  }

  @override
  Future<bool> restore() async {
    // Nạp sẵn để popup mở ngay trong cú bấm, không bị trình duyệt chặn.
    unawaited(_load().then((_) {}, onError: (_) {}));
    try {
      _token = WebToken.decode(web.window.sessionStorage.getItem(_key));
    } catch (_) {
      _token = null;
    }
    return _token != null;
  }

  Future<void>? _loading;
  Future<void> _load() => _loading ??= gis.loadWebSdk().catchError((Object e) {
        _loading = null;
        throw const SignInFailed('Không tải được trang đăng nhập Google.');
      });

  @override
  Future<void> signIn() async {
    await _load();
    final done = Completer<void>();
    final client = oauth2.initTokenClient(TokenClientConfig(
      client_id: AppConfig.clientId,
      scope: const [AppConfig.driveScope],
      login_hint: AppConfig.ownerEmail,
      callback: (TokenResponse response) {
        if (done.isCompleted) return;
        final token = response.access_token;
        if (token == null) {
          done.completeError(const SignInFailed('Bạn chưa cấp quyền cho app.'));
          return;
        }
        _save(WebToken(
            token,
            DateTime.now()
                .add(Duration(seconds: (response.expires_in ?? 3600) - 60))));
        done.complete();
      },
      error_callback: (GoogleIdentityServicesError? error) {
        if (done.isCompleted) return;
        done.completeError(const SignInFailed(
            'Cửa sổ đăng nhập bị đóng hoặc bị trình duyệt chặn.'));
      },
    ));
    client.requestAccessToken();
    return done.future;
  }

  @override
  Future<String> accessToken() async {
    final token = _token;
    if (token == null || !token.isValid()) throw const SignInRequired();
    return token.value;
  }

  @override
  Future<void> signOut({bool revoke = false}) async {
    final token = _token;
    _save(null);
    if (revoke && token != null) oauth2.revoke(token.value);
  }
}
