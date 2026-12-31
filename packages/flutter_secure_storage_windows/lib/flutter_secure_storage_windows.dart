import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Lưu bí mật vào một file được mã hóa bằng DPAPI: chỉ đúng tài khoản Windows
/// này trên đúng máy này mới giải mã được.
class FlutterSecureStorageWindows extends FlutterSecureStoragePlatform {
  FlutterSecureStorageWindows({Future<Directory> Function()? directory})
      : _directory = directory ?? getApplicationSupportDirectory;

  static void registerWith() {
    FlutterSecureStoragePlatform.instance = FlutterSecureStorageWindows();
  }

  final Future<Directory> Function() _directory;

  Future<File> _file() async =>
      File(p.join((await _directory()).path, 'secure_storage.dat'));

  Future<Map<String, String>> _load() async {
    final file = await _file();
    if (!await file.exists()) return {};
    try {
      final plain = dpapi(await file.readAsBytes(), protect: false);
      return (jsonDecode(utf8.decode(plain)) as Map).cast<String, String>();
    } catch (e) {
      // File hỏng hoặc chép từ máy khác: coi như chưa đăng nhập.
      debugPrint('secure_storage.dat không đọc được: $e');
      return {};
    }
  }

  Future<void> _save(Map<String, String> data) async {
    final file = await _file();
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(
      dpapi(utf8.encode(jsonEncode(data)), protect: true),
      flush: true,
    );
    await tmp.rename(file.path);
  }

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) async =>
      _save(await _load()..[key] = value);

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) async =>
      (await _load())[key];

  @override
  Future<bool> containsKey({
    required String key,
    required Map<String, String> options,
  }) async =>
      (await _load()).containsKey(key);

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) async =>
      _save(await _load()..remove(key));

  @override
  Future<Map<String, String>> readAll({
    required Map<String, String> options,
  }) =>
      _load();

  @override
  Future<void> deleteAll({required Map<String, String> options}) => _save({});
}

final class _Blob extends Struct {
  @Uint32()
  external int size;
  external Pointer<Uint8> data;
}

typedef _CryptNative = Int32 Function(Pointer<_Blob>, Pointer<Void>,
    Pointer<Void>, Pointer<Void>, Pointer<Void>, Uint32, Pointer<_Blob>);
typedef _CryptDart = int Function(Pointer<_Blob>, Pointer<Void>, Pointer<Void>,
    Pointer<Void>, Pointer<Void>, int, Pointer<_Blob>);

@visibleForTesting
Uint8List dpapi(List<int> input, {required bool protect}) {
  final crypt = DynamicLibrary.open('crypt32.dll')
      .lookupFunction<_CryptNative, _CryptDart>(
          protect ? 'CryptProtectData' : 'CryptUnprotectData');
  final localFree = DynamicLibrary.open('kernel32.dll').lookupFunction<
      Pointer<Void> Function(Pointer<Void>),
      Pointer<Void> Function(Pointer<Void>)>('LocalFree');
  const uiForbidden = 1;
  return using((arena) {
    final data = arena<Uint8>(input.isEmpty ? 1 : input.length);
    data.asTypedList(input.length).setAll(0, input);
    final inBlob = arena<_Blob>();
    inBlob.ref
      ..size = input.length
      ..data = data;
    final outBlob = arena<_Blob>();
    final ok = crypt(
        inBlob, nullptr, nullptr, nullptr, nullptr, uiForbidden, outBlob);
    if (ok == 0) throw StateError('DPAPI thất bại');
    final result = Uint8List.fromList(
        outBlob.ref.data.asTypedList(outBlob.ref.size));
    localFree(outBlob.ref.data.cast());
    return result;
  });
}
