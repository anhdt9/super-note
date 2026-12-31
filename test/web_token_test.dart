import 'package:flutter_test/flutter_test.dart';
import 'package:super_note/auth/web_token.dart';

void main() {
  final now = DateTime(2027, 1, 1, 9);

  test('tải lại trang khi còn hạn thì giữ phiên', () {
    final saved = WebToken('t', now.add(const Duration(minutes: 1))).encode();
    expect(WebToken.decode(saved, now)?.value, 't');
  });

  test('gia hạn khi còn dưới 10 phút', () {
    WebToken left(int minutes) =>
        WebToken('t', now.add(Duration(minutes: minutes)));
    expect(left(11).needsRenewal(now), isFalse);
    expect(left(9).needsRenewal(now), isTrue);
    expect(left(-1).needsRenewal(now), isTrue);
  });

  test('hết hạn, hỏng hoặc chưa lưu thì phải đăng nhập', () {
    expect(WebToken.decode(WebToken('t', now).encode(), now), isNull);
    for (final bad in [null, '', '{', '[]', '{"token":1,"expiry":2}']) {
      expect(WebToken.decode(bad, now), isNull);
    }
  });

  test('nhận phiên Google trả về, chỉ khi do chính trang này yêu cầu', () {
    const response = 'state=abc&access_token=t%2F1&expires_in=3600';
    final token = WebToken.fromRedirect(response, 'abc', now)!;
    expect(token.value, 't/1');
    expect(token.expiry, now.add(const Duration(seconds: 3540)));
    expect(WebToken.fromRedirect(response, 'khac', now), isNull);
    expect(WebToken.fromRedirect(response, null, now), isNull);
    expect(WebToken.fromRedirect('state=&access_token=t', '', now), isNull);
    expect(WebToken.fromRedirect('error=login_required&state=abc', 'abc', now),
        isNull);
  });

  test('xin phiên mới không hiện câu hỏi', () {
    final uri = WebToken.silentUri(
        clientId: 'id', scope: 's', email: 'chu@gmail.com',
        redirect: 'https://a.io/app/', state: 'x');
    expect(uri.host, 'accounts.google.com');
    expect(uri.queryParameters, containsPair('prompt', 'none'));
    expect(uri.queryParameters, containsPair('redirect_uri', 'https://a.io/app/'));
  });
}
