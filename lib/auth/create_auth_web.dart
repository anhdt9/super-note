import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math';

import 'package:google_identity_services_web/loader.dart' as gis;
import 'package:google_identity_services_web/oauth2.dart';
import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;

import '../config.dart';
import '../prefs.dart';
import 'google_auth.dart';
import 'web_token.dart';

GoogleAuth createGoogleAuth() => _WebAuth();

/// Trình duyệt không được cấp refresh token, chỉ có token sống khoảng 1 giờ.
/// Token nằm trong localStorage tới khi đăng xuất. Sắp hết hạn thì xin token
/// mới ngay trong cú bấm kế tiếp, vì chỉ lúc đó trình duyệt mới cho mở popup.
/// Mở lại app khi token đã hết hạn thì đi vòng qua trang Google rồi quay về.
class _WebAuth implements GoogleAuth {
  _WebAuth() {
    web.window.addEventListener(
        'pointerup', ((web.Event _) => _renewIfNeeded()).toJS, true.toJS);
    // Đăng xuất hay gia hạn ở tab khác thì tab này theo cùng.
    web.window.addEventListener(
        'storage',
        ((web.StorageEvent event) {
          if (event.key == _key || event.key == null) {
            _token = WebToken.decode(event.newValue);
          }
        }).toJS);
  }

  static const _key = 'super_note.session';
  static const _stateKey = 'super_note.oauth_state';
  static const _responseKey = 'super_note.oauth';
  WebToken? _token;
  Future<void>? _renewing;
  DateTime? _nextRenewal;
  bool _ready = false;

  void _save(WebToken? token) {
    _token = token;
    try {
      token == null
          ? web.window.localStorage.removeItem(_key)
          : web.window.localStorage.setItem(_key, token.encode());
    } catch (_) {
      // Trình duyệt chặn lưu trữ: phiên chỉ còn trong bộ nhớ.
    }
  }

  @override
  Future<bool> restore() async {
    // Nạp sẵn để popup mở ngay trong cú bấm, không bị trình duyệt chặn.
    unawaited(_load().then((_) {}, onError: (_) {}));
    try {
      final local = web.window.localStorage, tab = web.window.sessionStorage;
      final response = tab.getItem(_responseKey), state = tab.getItem(_stateKey);
      tab
        ..removeItem(_responseKey)
        ..removeItem(_stateKey);
      final saved = local.getItem(_key);
      _token = WebToken.decode(saved);
      if (_token != null) return true;
      // Không có bản lưu nghĩa là chưa đăng nhập hoặc đã đăng xuất.
      if (saved == null) return false;
      if (WebToken.fromRedirect(response, state) case final token?) {
        _save(token);
        return true;
      }
      // Vừa thử mà Google không cho thì để người dùng bấm, tránh lặp vô hạn.
      if (state != null || !_canRedirect) return false;
      return await _redirect(tab);
    } catch (_) {
      return _token != null;
    }
  }

  /// Email để Google khỏi hỏi chọn tài khoản: chỉ biết sau lần đăng nhập đầu,
  /// vì bản web không mang sẵn địa chỉ.
  static String get _hint => AppConfig.ownerEmail.isEmpty
      ? Prefs.instance.account
      : AppConfig.ownerEmail;

  static bool get _canRedirect =>
      web.window.location.protocol == 'https:' && web.window.navigator.onLine;

  /// Rời trang nên bình thường không trả về; quá lâu thì coi như không được.
  Future<bool> _redirect(web.Storage tab) {
    final random = Random.secure();
    final state = [
      for (var i = 0; i < 16; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0')
    ].join();
    tab.setItem(_stateKey, state);
    web.window.location.replace(WebToken.silentUri(
      clientId: AppConfig.clientId,
      scope: AppConfig.driveScope,
      email: _hint,
      redirect: Uri.parse(web.document.baseURI)
          .replace(query: null)
          .removeFragment()
          .toString(),
      state: state,
    ).toString());
    return Future.delayed(const Duration(seconds: 15), () => false);
  }

  Future<void>? _loading;
  Future<void> _load() => _loading ??= gis.loadWebSdk().then((_) {
        _ready = true;
      }, onError: (Object e) {
        _loading = null;
        throw const SignInFailed('Không tải được trang đăng nhập Google.');
      });

  /// [prompt] rỗng: chỉ hỏi khi chưa cấp quyền; `none`: không bao giờ hỏi.
  Future<WebToken> _request(String prompt) {
    final done = Completer<WebToken>();
    oauth2
        .initTokenClient(TokenClientConfig(
          client_id: AppConfig.clientId,
          scope: const [AppConfig.driveScope],
          login_hint: _hint.isEmpty ? null : _hint,
          prompt: prompt,
          callback: (TokenResponse response) {
            if (done.isCompleted) return;
            final token = response.access_token;
            if (token == null) {
              done.completeError(
                  const SignInFailed('Bạn chưa cấp quyền cho app.'));
              return;
            }
            done.complete(WebToken(
                token,
                DateTime.now().add(
                    Duration(seconds: (response.expires_in ?? 3600) - 60))));
          },
          error_callback: (GoogleIdentityServicesError? error) {
            if (done.isCompleted) return;
            done.completeError(const SignInFailed(
                'Cửa sổ đăng nhập bị đóng hoặc bị trình duyệt chặn.'));
          },
        ))
        .requestAccessToken();
    return done.future;
  }

  void _renewIfNeeded() {
    final token = _token, next = _nextRenewal, now = DateTime.now();
    if (!_ready || _renewing != null || token == null) return;
    if (!token.needsRenewal(now) || (next != null && now.isBefore(next))) {
      return;
    }
    // Không gia hạn được thì để yên một lúc, đừng mở popup ở mọi cú bấm.
    _nextRenewal = now.add(const Duration(minutes: 2));
    _renewing = _renew(token)
        .timeout(const Duration(seconds: 20))
        .catchError((_) {})
        .whenComplete(() => _renewing = null);
  }

  Future<void> _renew(WebToken old) async {
    final token = await _request('none');
    // Trình duyệt có nhiều tài khoản: chỉ nhận token của đúng tài khoản chủ.
    final about = await http.get(
        Uri.https('www.googleapis.com', '/drive/v3/about',
            {'fields': 'user(emailAddress)'}),
        headers: {'authorization': 'Bearer ${token.value}'});
    if (about.statusCode != 200) return;
    final email = (jsonDecode(about.body) as Map)['user']?['emailAddress'];
    // Đã đăng xuất trong lúc chờ thì bỏ token này.
    if (email is String && isOwner(email) && identical(_token, old)) {
      _save(token);
    }
  }

  @override
  Future<void> signIn() async {
    final before = _token;
    await _renewing;
    // Vừa gia hạn xong thì khỏi hỏi; token cũ có thể đã bị Google hủy.
    if (!identical(_token, before) && (_token?.isValid() ?? false)) return;
    await _load();
    _save(await _request(''));
  }

  @override
  Future<String> accessToken() async {
    if (!(_token?.isValid() ?? false)) await _renewing;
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
