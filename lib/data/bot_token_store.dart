import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'telegram_sync.dart';

/// Cất mã bot trong kho bảo mật của hệ điều hành, cùng chỗ với phiên Google.
class BotTokenStore implements SecretStore {
  const BotTokenStore();
  static const _key = 'telegram_bot_token';
  static const _storage = FlutterSecureStorage(
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  @override
  Future<String?> read() => _storage.read(key: _key);
  @override
  Future<void> write(String value) => _storage.write(key: _key, value: value);
  @override
  Future<void> clear() => _storage.delete(key: _key);
}
