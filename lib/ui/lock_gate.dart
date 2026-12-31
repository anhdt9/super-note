import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../prefs.dart';
import 'app_icons.dart';

/// Che toàn bộ app bằng mã PIN khi mở app hoặc sau khi rời app 1 phút.
class LockGate extends StatefulWidget {
  const LockGate({super.key, required this.child});
  final Widget child;

  static const autoLock = Duration(minutes: 1);
  static final _lockNow = ValueNotifier(0);
  static void lock() => _lockNow.value++;

  /// Quên mã PIN: đăng xuất để vào lại bằng tài khoản Google chủ.
  static Future<void> Function()? onForgot;

  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> {
  late bool _locked = Prefs.instance.hasPin;
  DateTime? _leftAt;
  String _pin = '';
  String? _error;
  int _failures = 0;
  DateTime? _blockedUntil;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    LockGate._lockNow.addListener(_lock);
    HardwareKeyboard.instance.addHandler(_onKey);
    _lifecycle = AppLifecycleListener(
      onInactive: () => _leftAt ??= DateTime.now(),
      onResume: () {
        final left = _leftAt;
        _leftAt = null;
        if (left != null &&
            DateTime.now().difference(left) >= LockGate.autoLock) {
          _lock();
        }
      },
    );
  }

  @override
  void dispose() {
    LockGate._lockNow.removeListener(_lock);
    HardwareKeyboard.instance.removeHandler(_onKey);
    _lifecycle.dispose();
    super.dispose();
  }

  void _lock() {
    if (!Prefs.instance.hasPin || _locked) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _locked = true;
      _pin = '';
      _error = null;
      _confirming = false;
    });
  }

  bool _onKey(KeyEvent event) {
    if (!_locked) return false;
    if (event is KeyDownEvent) {
      final digit = event.character;
      if (event.logicalKey == LogicalKeyboardKey.backspace) {
        _erase();
      } else if (digit != null && RegExp(r'^\d$').hasMatch(digit)) {
        _press(digit);
      }
    }
    return true;
  }

  void _erase() {
    if (_pin.isNotEmpty) {
      setState(() => _pin = _pin.substring(0, _pin.length - 1));
    }
  }

  void _press(String digit) {
    final blocked = _blockedUntil;
    if (blocked != null && DateTime.now().isBefore(blocked)) {
      setState(() => _error = 'Sai quá nhiều lần, chờ 30 giây.');
      return;
    }
    setState(() {
      _pin += digit;
      _error = null;
    });
    if (_pin.length < 4) return;
    if (Prefs.instance.checkPin(_pin)) {
      setState(() {
        _locked = false;
        _failures = 0;
        _pin = '';
      });
      return;
    }
    _failures++;
    if (_failures % 5 == 0) {
      _blockedUntil = DateTime.now().add(const Duration(seconds: 30));
    }
    setState(() {
      _pin = '';
      _error = 'Mã PIN không đúng.';
    });
  }

  /// Đang hỏi lại trước khi đăng xuất vì quên mã PIN.
  bool _confirming = false;

  Future<void> _forgot() async {
    setState(() => _confirming = false);
    await LockGate.onForgot?.call();
    Prefs.instance.clearPin();
    if (mounted) setState(() => _locked = false);
  }

  @override
  Widget build(BuildContext context) => Stack(children: [
        ExcludeFocus(
          excluding: _locked,
          child: ExcludeSemantics(
              excluding: _locked,
              child: IgnorePointer(ignoring: _locked, child: widget.child)),
        ),
        if (_locked) Positioned.fill(child: _keypad(context)),
      ]);

  Widget _keypad(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget key(Widget child, VoidCallback? onTap, [String? label]) =>
        SizedBox.square(
          dimension: 76,
          child: Semantics(
            label: label,
            button: true,
            child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onTap,
                child: Center(child: child)),
          ),
        );
    Widget digit(String d) => key(
        Text(d, style: Theme.of(context).textTheme.headlineMedium),
        () => _press(d));
    return Material(
      color: scheme.surface,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(AppIcons.lockSimple, size: 48, color: scheme.primary),
              const SizedBox(height: 12),
              const Text('Nhập mã PIN'),
              const SizedBox(height: 16),
              Row(mainAxisSize: MainAxisSize.min, children: [
                for (var i = 0; i < 4; i++)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Icon(
                        i < _pin.length ? AppIcons.circleFill : AppIcons.circle,
                        size: 16,
                        color: scheme.primary),
                  ),
              ]),
              SizedBox(
                  height: 32,
                  child: Text(_error ?? '',
                      style: TextStyle(color: scheme.error))),
              for (final row in ['123', '456', '789'])
                Row(mainAxisSize: MainAxisSize.min, children: [
                  for (final d in row.split('')) digit(d),
                ]),
              Row(mainAxisSize: MainAxisSize.min, children: [
                const SizedBox.square(dimension: 76),
                digit('0'),
                key(const Icon(AppIcons.backspace), _erase, 'Xóa'),
              ]),
              if (!_confirming)
                TextButton(
                    onPressed: () => setState(() => _confirming = true),
                    child: const Text('Quên mã PIN? Đăng xuất'))
              else ...[
                const SizedBox(height: 8),
                const SizedBox(
                  width: 300,
                  child: Text(
                      'Đăng xuất sẽ xóa mã PIN, bản nháp và những gì chưa gửi '
                      'xong trên máy này. Dữ liệu trên Drive vẫn còn.',
                      textAlign: TextAlign.center),
                ),
                const SizedBox(height: 8),
                Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
                  TextButton(
                      onPressed: () => setState(() => _confirming = false),
                      child: const Text('Quay lại')),
                  FilledButton(
                      onPressed: _forgot, child: const Text('Đăng xuất')),
                ]),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}
