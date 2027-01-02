import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:super_note/auth/create_auth_io.dart';
import 'package:super_note/auth/google_auth.dart';
import 'package:super_note/auth/oauth_flow.dart';
import 'package:super_note/auth/session.dart';
import 'package:super_note/config.dart';

class MemoryStore implements TokenStore {
  MemoryStore([this.token]);
  String? token;
  @override
  Future<String?> read() async => token;
  @override
  Future<void> write(String t) async => token = t;
  @override
  Future<void> clear() async => token = null;
}

class FakeAuth implements GoogleAuth {
  bool saved = false, revoked = false;
  @override
  Future<bool> restore() async => saved;
  @override
  Future<void> signIn() async => saved = true;
  @override
  Future<String> accessToken() async => 't';
  @override
  Future<void> signOut({bool revoke = false}) async {
    saved = false;
    revoked = revoke;
  }
}

OAuthFlow flow(MemoryStore store, http.Client client,
        {BrowserStep? browser, DateTime Function()? now}) =>
    OAuthFlow(
      clientId: 'id',
      scope: 'scope',
      loginHint: 'chu@gmail.com',
      store: store,
      client: client,
      now: now,
      browser: browser ?? (_, _) => throw UnimplementedError(),
    );

void main() {
  test('nhận đúng email chủ', () {
    expect(isOwner('An.Do@gmail.com', owner: 'ando@gmail.com'), isTrue);
    expect(isOwner('khac@gmail.com', owner: 'ando@gmail.com'), isFalse);
    expect(isOwner('a.b@congty.vn', owner: 'ab@congty.vn'), isFalse);
    expect(isOwner('', owner: ''), isFalse);
  });

  test('nhận đúng chủ khi chỉ có mã băm của email', () {
    final hash = emailHash('ando@gmail.com');
    expect(hash, hasLength(64));
    expect(isOwner('An.Do+a@gmail.com', owner: hash), isTrue);
    expect(isOwner('khac@gmail.com', owner: hash), isFalse);
    expect(isOwner('', owner: hash), isFalse);
    expect(isOwner(hash, owner: hash), isFalse);
  });

  group('phiên', () {
    test('chỉ có mã băm: nhớ email Google báo về, không nêu địa chỉ khi từ chối', () async {
      var email = 'chu@gmail.com';
      final auth = FakeAuth()..saved = true;
      final session = Session(auth: auth, fetchEmail: () async => email,
          owner: emailHash('chu@gmail.com'), wasVerified: () => true);
      var told = 0;
      session.addListener(() => told++);
      await session.start();
      expect((session.status, session.email), (SessionStatus.signedIn, 'chu@gmail.com'));
      expect(told, greaterThan(2), reason: 'màn hình phải vẽ lại để hiện email');
      email = 'la@gmail.com';
      await session.signIn();
      expect(session.status, SessionStatus.signedOut);
      expect(session.error, contains('Chỉ tài khoản chủ được dùng'));
      expect(session.error, isNot(contains(session.owner)));
    });

    test('tài khoản khác bị từ chối và bị hủy quyền', () async {
      final auth = FakeAuth();
      final session = Session(
          auth: auth, fetchEmail: () async => 'la@gmail.com', owner: 'chu@gmail.com');
      await session.start();
      await session.signIn();
      expect(session.status, SessionStatus.signedOut);
      expect(session.error, contains('không phải tài khoản chủ'));
      expect((auth.saved, auth.revoked), (false, true));
    });

    test('tài khoản chủ vào được, phiên cũ của người khác thì không', () async {
      var email = 'chu@gmail.com';
      final auth = FakeAuth()..saved = true;
      final session = Session(
          auth: auth, fetchEmail: () async => email, owner: 'chu@gmail.com');
      await session.start();
      expect(session.status, SessionStatus.signedIn);
      email = 'la@gmail.com';
      await session.start();
      expect(session.status, SessionStatus.signedOut);
    });

    test('hết hạn rồi đăng nhập nhầm tài khoản thì bị đẩy ra', () async {
      var email = 'chu@gmail.com';
      final session = Session(
          auth: FakeAuth(), fetchEmail: () async => email, owner: 'chu@gmail.com');
      await session.signIn();
      session.markExpired();
      expect(session.status, SessionStatus.expired);
      email = 'la@gmail.com';
      await session.signIn();
      expect(session.status, SessionStatus.signedOut);
    });

    test('mất mạng không xóa phiên đã lưu', () async {
      final auth = FakeAuth()..saved = true;
      final session = Session(
          auth: auth,
          fetchEmail: () => throw const SocketException('offline'),
          owner: 'chu@gmail.com');
      await session.start();
      expect(session.canRetry, isTrue);
      expect(auth.saved, isTrue);
    });
  });

  group('OAuth', () {
    test('đổi mã lấy token qua PKCE và lưu refresh token', () async {
      final store = MemoryStore();
      late Uri authUrl;
      late Map<String, String> body;
      final auth = flow(
        store,
        MockClient((r) async {
          body = r.bodyFields;
          return http.Response(
              jsonEncode({'access_token': 'A', 'refresh_token': 'R', 'expires_in': 3600}),
              200);
        }),
        browser: (build, state) async {
          authUrl = build('http://127.0.0.1:1');
          return (
            result: Uri.parse('http://127.0.0.1:1/?code=C&state=$state'),
            redirectUri: 'http://127.0.0.1:1'
          );
        },
      );
      await auth.signIn();
      expect(authUrl.queryParameters['login_hint'], 'chu@gmail.com');
      expect(authUrl.queryParameters['code_challenge_method'], 'S256');
      expect(body['code'], 'C');
      expect(body['code_verifier'], hasLength(64));
      expect(store.token, 'R');
      expect(await auth.accessToken(), 'A');
    });

    test('từ chối phản hồi sai state', () {
      final auth = flow(MemoryStore(), MockClient((_) async => http.Response('', 500)),
          browser: (_, _) async =>
              (result: Uri.parse('http://x/?code=C&state=sai'), redirectUri: 'x'));
      expect(auth.signIn(), throwsA(isA<SignInFailed>()));
    });

    test('nhiều yêu cầu cùng lúc chỉ làm mới một lần, hết hạn thì làm mới lại',
        () async {
      var calls = 0;
      var now = DateTime(2026);
      final auth = flow(
          MemoryStore('R'),
          MockClient((_) async => http.Response(
              jsonEncode({'access_token': 'A${++calls}', 'expires_in': 3600}), 200)),
          now: () => now);
      expect(await Future.wait([auth.accessToken(), auth.accessToken()]),
          ['A1', 'A1']);
      now = now.add(const Duration(hours: 1));
      expect(await auth.accessToken(), 'A2');
    });

    test('refresh token bị thu hồi thì xóa và đòi đăng nhập lại', () async {
      final store = MemoryStore('R');
      final auth = flow(store,
          MockClient((_) async => http.Response('{"error":"invalid_grant"}', 400)));
      await expectLater(auth.accessToken(), throwsA(isA<SignInRequired>()));
      expect(store.token, isNull);
    });

    test('loopback bỏ qua yêu cầu lạ và nhận đúng callback', () async {
      final result = await loopbackBrowser(
        (redirect) => Uri.parse(redirect),
        'S',
        open: (uri) async {
          () async {
            final stray = await http.get(uri.replace(path: '/favicon.ico'));
            expect(stray.statusCode, 404);
            await http.get(uri.replace(queryParameters: {'state': 'S', 'code': 'C'}));
          }();
          return true;
        },
      );
      expect(result.result.queryParameters['code'], 'C');
    });

    test('không gửi token tới máy chủ lạ', () {
      final client = AuthorizedClient(
          FakeAuth(), MockClient((_) async => http.Response('', 200)));
      expect(client.get(Uri.parse('https://evil.example/x')), throwsArgumentError);
      expect(client.get(Uri.parse('https://evilgoogle.com/x')), throwsArgumentError);
    });
  });
}
