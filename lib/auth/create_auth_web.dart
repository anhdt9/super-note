import 'dart:async';

import 'package:google_identity_services_web/loader.dart' as gis;
import 'package:google_identity_services_web/oauth2.dart';

import '../config.dart';
import 'google_auth.dart';

GoogleAuth createGoogleAuth() => _WebAuth();

/// Trình duyệt không được cấp refresh token: token chỉ nằm trong bộ nhớ,
/// sống khoảng 1 giờ, và mất khi tải lại trang.
class _WebAuth implements GoogleAuth {
  String? _token;
  DateTime? _expiry;

  @override
  Future<bool> restore() async {
    // Nạp sẵn để popup mở ngay trong cú bấm, không bị trình duyệt chặn.
    unawaited(_load().then((_) {}, onError: (_) {}));
    return false;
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
        _token = token;
        _expiry = DateTime.now()
            .add(Duration(seconds: (response.expires_in ?? 3600) - 60));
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
    final token = _token, expiry = _expiry;
    if (token == null || expiry == null || DateTime.now().isAfter(expiry)) {
      throw const SignInRequired();
    }
    return token;
  }

  @override
  Future<void> signOut({bool revoke = false}) async {
    final token = _token;
    _token = null;
    _expiry = null;
    if (revoke && token != null) oauth2.revoke(token);
  }
}
