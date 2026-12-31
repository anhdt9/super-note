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
}
