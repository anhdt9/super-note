import 'package:flutter/foundation.dart';

import '../config.dart';
import 'google_auth.dart';

enum SessionStatus { starting, signedOut, signedIn, expired }

/// Cửa kiểm soát duy nhất: chỉ tài khoản chủ mới sang được [signedIn].
class Session extends ChangeNotifier {
  Session({
    required this.auth,
    required this.fetchEmail,
    this.owner = AppConfig.owner,
    this.wasVerified,
    this.onVerified,
  });

  final GoogleAuth auth;

  /// Hỏi Google email của token hiện tại (không tin dữ liệu lưu trên máy).
  final Future<String> Function() fetchEmail;
  final String owner;

  /// Cách gọi chủ tài khoản trên màn hình; chỉ có mã băm thì không nêu địa chỉ.
  String get ownerLabel => owner.contains('@') ? owner : 'chủ';

  /// Email Google vừa xác nhận là chủ.
  String? email;

  /// Phiên đã lưu từng được Google xác nhận trên máy này: vào app ngay (cả khi
  /// mất mạng) rồi hỏi lại Google sau.
  final bool Function()? wasVerified;
  final void Function(bool verified)? onVerified;

  SessionStatus status = SessionStatus.starting;
  String? error;
  bool busy = false;

  /// Phiên đã lưu vẫn còn nhưng chưa kiểm tra được (ví dụ mất mạng).
  bool canRetry = false;

  Future<void> start() async {
    canRetry = false;
    _set(SessionStatus.starting);
    try {
      if (!await auth.restore()) return _set(SessionStatus.signedOut);
      if (wasVerified?.call() ?? false) {
        _set(SessionStatus.signedIn);
        return await _verifyLater();
      }
      await _verify();
    } on SignInRequired catch (e) {
      _set(SessionStatus.signedOut, e.message);
    } on SignInFailed catch (e) {
      _set(SessionStatus.signedOut, e.message);
    } catch (e) {
      canRetry = true;
      _set(SessionStatus.signedOut, 'Không kết nối được Google: $e');
    }
  }

  Future<void> _verifyLater() async {
    try {
      await _verify();
    } on SignInRequired {
      markExpired();
    } on SignInFailed {
      rethrow;
    } catch (_) {
      // Mất mạng: dữ liệu trên máy vẫn xem được, lần mở sau hỏi lại.
    }
  }

  Future<void> signIn() async {
    if (busy) return;
    final previous = status;
    busy = true;
    canRetry = false;
    error = null;
    notifyListeners();
    try {
      // Có thể sắp chọn tài khoản khác: phải xác nhận lại từ đầu.
      onVerified?.call(false);
      await auth.signIn();
      await _verify();
    } catch (e) {
      _set(status == SessionStatus.signedOut ? status : previous, '$e');
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> _verify() async {
    final email = await fetchEmail();
    if (!isOwner(email, owner: owner)) {
      await auth.signOut(revoke: true);
      status = SessionStatus.signedOut;
      throw SignInFailed(
          '$email không phải tài khoản chủ. Chỉ tài khoản $ownerLabel được dùng app này.');
    }
    final known = this.email == email;
    this.email = email;
    onVerified?.call(true);
    if (status != SessionStatus.signedIn) {
      _set(SessionStatus.signedIn);
    } else if (!known) {
      notifyListeners();
    }
  }

  /// Gọi khi một thao tác gặp [SignInRequired] giữa chừng.
  void markExpired() {
    if (status == SessionStatus.signedIn) {
      _set(SessionStatus.expired, 'Phiên đã hết hạn, hãy đăng nhập lại.');
    }
  }

  Future<void> signOut() async {
    await auth.signOut();
    _set(SessionStatus.signedOut);
  }

  void _set(SessionStatus value, [String? message]) {
    status = value;
    error = message;
    notifyListeners();
  }
}
