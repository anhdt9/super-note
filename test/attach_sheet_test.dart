import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:super_note/data/demo_store.dart';
import 'package:super_note/data/models.dart';
import 'package:super_note/main.dart';
import 'package:super_note/prefs.dart';
import 'package:super_note/ui/home_page.dart';

final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const gallery = MethodChannel('super_note/gallery');
  late DemoStore store;
  late Channel channel;
  late Directory dir;
  late String access;
  late List<MethodCall> calls;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.load();
    store = DemoStore(seed: false);
    channel = await store.createChannel('Kênh A', '📁');
    dir = Directory.systemTemp.createTempSync('anh');
    File('${dir.path}/goc.jpg').writeAsBytesSync(_pixel);
    access = 'full';
    calls = [];
    messenger.setMockMethodCallHandler(gallery, (call) async {
      calls.add(call);
      final args = call.arguments;
      switch (call.method) {
        case 'access':
          return access == 'ask' ? 'none' : access;
        case 'request':
          return access = access == 'ask' ? 'full' : 'blocked';
        case 'albums':
          return [
            {'id': '7', 'name': 'Screenshots', 'count': 3},
          ];
        case 'list':
          final total = args['album'] == null ? 300 : 3;
          return [
            for (
              var i = args['offset'] as int;
              i < total && i < (args['offset'] as int) + (args['limit'] as int);
              i++
            )
              {
                'uri': 'content://media/$i',
                'video': i == 1,
                'name': 'm$i.jpg',
                'size': 1000,
                'mime': 'image/jpeg',
                'at': 0,
                'ms': i == 1 ? 466000 : null,
                'path': null,
              },
          ];
        case 'thumb' || 'image':
          return _pixel;
        case 'open':
          return [
            for (final uri in args as List)
              {
                'path': '${dir.path}/goc.jpg',
                'temp': false,
                'name': '${(uri as String).split('/').last}.jpg',
                'mime': uri.endsWith('/1') ? 'video/mp4' : 'image/jpeg',
              },
          ];
      }
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(gallery, null);
    dir.deleteSync(recursive: true);
  });

  final android = TargetPlatformVariant.only(TargetPlatform.android);

  Future<void> open(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(400, 870)
      ..padding = const FakeViewPadding(top: 30)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      SuperNoteApp(
        home: HomePage(
          store: store,
          account: 'chu@gmail.com',
          onExpired: () {},
          onSignOut: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Kênh A'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Đính kèm'));
    await tester.pumpAndSettle();
  }

  Future<List<Item>> sent(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    return (await store.items(channelId: channel.id)).items;
  }

  testWidgets('chọn hai mục kèm chú thích thì gửi đúng thứ tự, thành album', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('7:46'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Chọn m3.jpg'));
    await tester.tap(find.bySemanticsLabel('Chọn m1.jpg'));
    await tester.pumpAndSettle();
    expect(find.text('Tệp'), findsNothing);
    await tester.enterText(
      find.widgetWithText(TextField, 'Thêm chú thích…'),
      'hai cái',
    );
    await tester.tap(find.bySemanticsLabel('Gửi'));
    final items = await sent(tester);
    expect({for (final i in items) i.name}, {'3.jpg', '1.jpg'});
    final photo = items.singleWhere((i) => i.name == '3.jpg');
    final video = items.singleWhere((i) => i.name == '1.jpg');
    expect(
      (photo.text, photo.kind, video.kind),
      ('hai cái', ItemKind.photo, ItemKind.video),
    );
    expect(video.duration, const Duration(seconds: 466));
    expect((photo.albumId != null, photo.albumId), (true, video.albumId));
    // Không được xóa file gốc trong máy.
    expect(File('${dir.path}/goc.jpg').existsSync(), isTrue);
  }, variant: android);

  testWidgets('bấm vào ảnh thì xem trước, gửi luôn được', (tester) async {
    await open(tester);
    await tester.tap(find.bySemanticsLabel('m0.jpg'));
    await tester.pumpAndSettle();
    expect(find.text('m0.jpg'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Gửi').last);
    expect((await sent(tester)).single.name, '0.jpg');
  }, variant: android);

  testWidgets('tab Tệp gửi dạng tệp', (tester) async {
    await open(tester);
    await tester.tap(find.text('Tệp'));
    await tester.pumpAndSettle();
    expect(find.text('Bộ nhớ trong'), findsOneWidget);
    await tester.tap(find.text('m0.jpg'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Gửi'));
    expect((await sent(tester)).single.kind, ItemKind.file);
  }, variant: android);

  testWidgets('kéo lên đầy màn hình, tải thêm, lọc theo album', (tester) async {
    await open(tester);
    await tester.drag(find.bySemanticsLabel('m6.jpg'), const Offset(0, -500));
    await tester.pumpAndSettle();
    // Tiêu đề không lẹm vào thanh trạng thái.
    expect(
      tester.getRect(find.byTooltip('Đóng')).top,
      greaterThanOrEqualTo(30),
    );
    expect(find.text('Thư viện'), findsNWidgets(2));
    for (var i = 0; i < 12; i++) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -3000));
      await tester.pumpAndSettle();
    }
    expect(
      calls.where((c) => c.method == 'list').map((c) => c.arguments['offset']),
      [0, 120, 240],
    );
    await tester.tap(find.text('Thư viện').first);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Screenshots'));
    await tester.pumpAndSettle();
    expect(find.text('Screenshots'), findsOneWidget);
    expect(
      calls.last.method == 'thumb' ||
          calls.any((c) => c.method == 'list' && c.arguments['album'] == '7'),
      isTrue,
    );
  }, variant: android);

  testWidgets('chưa cho phép thì hỏi; bị chặn hẳn thì chỉ vào Cài đặt', (
    tester,
  ) async {
    access = 'ask';
    await open(tester);
    expect(find.bySemanticsLabel('m0.jpg'), findsOneWidget);
    await tester.tapAt(const Offset(200, 100));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('m0.jpg'), findsNothing);
    access = 'none';
    await tester.tap(find.byTooltip('Đính kèm'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mở Cài đặt'));
    expect(calls.last.method, 'settings');
  }, variant: android);
}
