import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Tùy chọn riêng của từng thiết bị (không đồng bộ lên Drive).
class Prefs extends ChangeNotifier {
  Prefs(this._data);
  final SharedPreferences _data;

  static late Prefs instance;
  static Future<void> load() async =>
      instance = Prefs(await SharedPreferences.getInstance());

  static const accents = [
    Color(0xFF2A9FD8), Color(0xFF3E8E41), Color(0xFF8E5BD0), //
    Color(0xFFD8562A), Color(0xFFC2417C), Color(0xFF607D8B),
  ];

  ThemeMode get themeMode =>
      ThemeMode.values.asNameMap()[_data.getString('theme')] ??
      ThemeMode.system;
  set themeMode(ThemeMode value) => _set('theme', value.name);

  int get accentIndex =>
      (_data.getInt('accent') ?? 0).clamp(0, accents.length - 1);
  set accentIndex(int value) {
    _data.setInt('accent', value);
    notifyListeners();
  }

  double get textScale => _data.getDouble('textScale') ?? 1;
  set textScale(double value) {
    _data.setDouble('textScale', value);
    notifyListeners();
  }

  String draft(String channelId) => _data.getString('draft.$channelId') ?? '';
  void setDraft(String channelId, String text) => text.trim().isEmpty
      ? _data.remove('draft.$channelId')
      : _data.setString('draft.$channelId', text);

  /// Chỗ đang đọc dở trong kênh; rỗng là ở cuối.
  String place(String channelId) => _data.getString('place.$channelId') ?? '';
  void setPlace(String channelId, String value) => value.isEmpty
      ? _data.remove('place.$channelId')
      : _data.setString('place.$channelId', value);

  /// Những gì đang chờ gửi lên Drive, dạng JSON.
  String get outbox => _data.getString('outbox') ?? '';
  set outbox(String value) => value.isEmpty
      ? _data.remove('outbox')
      : _data.setString('outbox', value);

  /// Tài khoản đã được Google xác nhận trên máy này; rỗng nếu chưa có.
  String get verified => _data.getString('verified') ?? '';
  set verified(String value) => _data.setString('verified', value);

  /// Email chủ mà Google đã xác nhận trên máy này, để hiện và gợi ý đăng nhập.
  String get account => _data.getString('account') ?? '';
  set account(String value) => _data.setString('account', value);

  /// Tin Telegram mà bot không lấy được.
  List<String> get telegramSkipped =>
      _data.getStringList('telegramSkipped') ?? const [];
  void setTelegramSkipped(List<String> lines) =>
      _data.setStringList('telegramSkipped', lines);

  // Mã PIN chỉ che màn hình trên máy này; dữ liệu vẫn do Google bảo vệ.
  bool get hasPin => _data.containsKey('pin');

  void setPin(String pin) {
    final random = Random.secure();
    final salt = base64Encode(List.generate(16, (_) => random.nextInt(256)));
    _set('pin', '$salt:${_hash(pin, salt)}');
  }

  bool checkPin(String pin) {
    final parts = (_data.getString('pin') ?? '').split(':');
    return parts.length == 2 && _hash(pin, parts[0]) == parts[1];
  }

  void clearPin() {
    _data.remove('pin');
    notifyListeners();
  }

  /// Gọi khi đăng xuất: bỏ mã PIN và các bản nháp.
  Future<void> clearPrivate() async {
    for (final key in _data.getKeys().toList()) {
      if (key == 'pin' ||
          key == 'telegramSkipped' ||
          key == 'outbox' ||
          key == 'verified' ||
          key == 'account' ||
          key.startsWith('place.') ||
          key.startsWith('draft.')) {
        await _data.remove(key);
      }
    }
    notifyListeners();
  }

  static String _hash(String pin, String salt) {
    List<int> bytes = utf8.encode('$salt$pin');
    for (var i = 0; i < 20000; i++) {
      bytes = sha256.convert(bytes).bytes;
    }
    return base64Encode(bytes);
  }

  void _set(String key, String value) {
    _data.setString(key, value);
    notifyListeners();
  }
}
