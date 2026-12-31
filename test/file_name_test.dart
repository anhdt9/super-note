import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_note/platform/sources.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const name = 'Hợp đồng #1 (bản cuối) – 50%.JPEG';

  test('file trên máy tính giữ nguyên tên', () async {
    final dir = Directory.systemTemp.createTempSync('ten');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}$name')..writeAsBytesSync([1, 2]);
    final source = (await toSources([XFile(file.path)])).single;
    expect((source.name, source.mimeType), (name, 'image/jpeg'));
  });

  // Mặc định của bộ test là nền tảng Android.
  test('Android: tên gốc, không phải tên bản tạm', () async {
    final dir = Directory.systemTemp.createTempSync('ten');
    addTearDown(() => dir.deleteSync(recursive: true));
    final temp = File('${dir.path}/3f2a-tam')..writeAsBytesSync([1, 2, 3]);
    final asked = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('super_note/share'),
            (call) async {
      asked.add(call.arguments);
      return [
        {'path': temp.path, 'name': name, 'mime': null}
      ];
    });
    for (final pick in [pickMedia, pickFiles]) {
      final source = (await pick()).single;
      expect((source.name, source.size, source.mimeType),
          (name, 3, 'image/jpeg'));
    }
    expect(asked, [
      ['image/*', 'video/*'],
      <String>[]
    ]);
  });
}
