import 'dart:io';

import 'package:flutter_secure_storage_windows/flutter_secure_storage_windows.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:super_note/data/demo_store.dart';
import 'package:super_note/data/feed.dart';
import 'package:super_note/data/models.dart';
import 'package:super_note/data/note_store.dart';
import 'package:super_note/data/uploads.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:super_note/main.dart';
import 'package:super_note/platform/safe_name.dart';
import 'package:super_note/prefs.dart';
import 'package:super_note/ui/chat_view.dart';
import 'package:super_note/ui/formatted_text.dart';
import 'package:super_note/ui/home_page.dart';

UploadSource source(String name, {bool Function()? fail}) => UploadSource(
      name: name,
      size: 3,
      mimeType: 'image/png',
      open: () => fail?.call() ?? false
          ? Stream.error('mất mạng')
          : Stream.value([1, 2, 3]),
    );

Future<void> pumpHome(WidgetTester tester, NoteStore store, Size size) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(SuperNoteApp(
    home: HomePage(
        store: store,
        account: 'chu@gmail.com',
        onExpired: () {},
        onSignOut: () async {}),
  ));
  await tester.pumpAndSettle();
}

Item photo(String id, String? album) => Item(
    id: id, channelId: 'c', kind: ItemKind.photo, name: id, text: '',
    createdAt: DateTime(2026), albumId: album);

Future<void> menu(WidgetTester tester, Finder target, String choice) async {
  await tester.tap(target, buttons: kSecondaryButton);
  await tester.pumpAndSettle();
  await tester.tap(find.text(choice));
  await tester.pumpAndSettle();
}

Finder rich(String text) => find.textContaining(text, findRichText: true);

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.load();
  });

  test('định dạng: dòng xem trước bỏ ký hiệu, che nội dung ẩn', () {
    expect(plainText('**a** __b__ ~~c~~ `d` ||xyz||'), 'a b c d ▒▒▒');
    expect(plainText('- [x] xong\n> trích'), '☑ xong\ntrích');
    expect(plainText('https://a.b/x__y__z'), 'https://a.b/x__y__z');
    expect(toggleTask('đầu\n- [ ] a\n- [x] b', 1), 'đầu\n- [x] a\n- [x] b');
    expect(toggleTask('đầu\n- [ ] a\n- [x] b', 2), 'đầu\n- [ ] a\n- [ ] b');
  });

  test('gom album: chỉ các ảnh liền nhau cùng album', () {
    final groups = groupAlbums([
      photo('5', 'x'), photo('4', null), photo('3', 'x'), photo('2', 'x'), photo('1', 'y'),
    ]);
    expect(groups.map((g) => g.map((i) => i.id).join()), ['5', '4', '23', '1']);
  });

  test('gửi nhiều ảnh thành album, một ảnh thì không', () async {
    final store = DemoStore(seed: false);
    final c = await store.createChannel('x', '📁');
    final done = <Item>[];
    Uploads(store, onDone: done.add, onError: (_) {})
      ..add(c.id, [source('a.png'), source('b.png')], '')
      ..add(c.id, [source('c.png')], '');
    await pumpEventQueue();
    expect(done[0].albumId, isNotNull);
    expect(done[1].albumId, done[0].albumId);
    expect(done[2].albumId, isNull);
  });

  test('mã PIN không lưu dạng thô', () async {
    Prefs.instance.setPin('4826');
    expect(Prefs.instance.checkPin('4826'), isTrue);
    expect(Prefs.instance.checkPin('4827'), isFalse);
    final data = await SharedPreferences.getInstance();
    expect(data.getString('pin'), isNot(contains('4826')));
    await Prefs.instance.clearPrivate();
    expect(Prefs.instance.hasPin, isFalse);
  });

  testWidgets('trả lời, ghim, gắn nhãn, chọn nhiều, chuyển tiếp', (tester) async {
    final store = DemoStore(seed: false);
    final a = await store.createChannel('Kênh A', '📁');
    final b = await store.createChannel('Kênh B', '📁');
    await store.addNote(a.id, 'mục gốc');
    await pumpHome(tester, store, const Size(390, 900));
    await tester.tap(find.text('Kênh A'));
    await tester.pumpAndSettle();

    await menu(tester, rich('mục gốc'), 'Trả lời');
    await tester.enterText(find.byType(TextField), 'câu trả lời');
    await tester.pump();
    await tester.tap(find.byTooltip('Gửi'));
    await tester.pumpAndSettle();
    final items = (await store.items(channelId: a.id)).items;
    expect(items.first.replyTo, items.last.id);
    expect(rich('mục gốc'), findsNWidgets(2));

    await menu(tester, rich('câu trả lời'), 'Ghim');
    expect(find.text('Đã ghim'), findsOneWidget);
    await menu(tester, rich('câu trả lời').first, '⭐');
    expect(find.widgetWithText(ChoiceChip, '⭐'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, '⭐'));
    await tester.pumpAndSettle();
    expect((await store.items(tag: '⭐')).items, hasLength(1));
    await tester.tap(find.widgetWithText(ChoiceChip, '⭐'));
    await tester.pumpAndSettle();

    await menu(tester, rich('mục gốc').last, 'Chọn');
    await tester.tap(rich('câu trả lời').first, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('Đã chọn 2'), findsOneWidget);
    await tester.tap(find.byTooltip('Chuyển tiếp'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Kênh B'));
    await tester.pumpAndSettle();
    final copies = (await store.items(channelId: b.id)).items;
    expect(copies.map((i) => i.text), ['câu trả lời', 'mục gốc']);
    expect(copies.first.pinned, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('thư mục, ghim và lưu trữ kênh; bản nháp', (tester) async {
    final store = DemoStore(seed: false);
    final a = await store.createChannel('Kênh A', '📁');
    await store.createChannel('Kênh B', '📁');
    Prefs.instance.setDraft(a.id, 'đang viết dở');
    await pumpHome(tester, store, const Size(390, 900));
    expect(find.textContaining('đang viết dở', findRichText: true), findsOneWidget);

    await menu(tester, find.text('Kênh A'), 'Thư mục…');
    await tester.enterText(find.byType(TextField).last, 'Riêng');
    await tester.tap(find.text('Lưu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Riêng'));
    await tester.pumpAndSettle();
    expect(find.text('Kênh B'), findsNothing);
    await tester.tap(find.text('Tất cả'));
    await tester.pumpAndSettle();
    await menu(tester, find.text('Kênh B'), 'Ghim lên đầu');
    expect(tester.getTopLeft(find.text('Kênh B')).dy,
        lessThan(tester.getTopLeft(find.text('Kênh A')).dy));
    await menu(tester, find.text('Kênh B'), 'Lưu trữ');
    await tester.tap(find.text('Đã lưu trữ'));
    await tester.pumpAndSettle();
    expect(find.text('Kênh B'), findsOneWidget);
    expect(find.text('Kênh A'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('chia kênh thành chủ đề', (tester) async {
    final store = DemoStore(seed: false);
    final a = await store.createChannel('Nhóm', '📁');
    await store.addNote(a.id, 'mục chung');
    await pumpHome(tester, store, const Size(390, 900));
    await menu(tester, find.text('Nhóm'), 'Chia thành chủ đề');
    await tester.tap(find.text('Nhóm'));
    await tester.pumpAndSettle();
    expect(find.text('Chung'), findsOneWidget);
    await tester.tap(find.byTooltip('Chủ đề mới'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Nhật ký');
    await tester.tap(find.text('Lưu'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'ngày đầu');
    await tester.pump();
    await tester.tap(find.byTooltip('Gửi'));
    await tester.pumpAndSettle();
    final topic = (await store.channels()).last;
    expect(topic.parentId, a.id);
    expect((await store.items(channelId: topic.id)).items.single.text, 'ngày đầu');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Nhật ký'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Nhật ký'), findsNothing);
    expect(find.textContaining('ngày đầu'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('khóa PIN che app cho tới khi nhập đúng', (tester) async {
    Prefs.instance.setPin('1234');
    await pumpHome(tester, DemoStore(), const Size(390, 900));
    expect(find.text('Nhập mã PIN'), findsOneWidget);
    Future<void> enter(String pin) async {
      for (final d in pin.split('')) {
        await tester.tap(find.text(d).last);
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }
    await enter('9999');
    expect(find.text('Mã PIN không đúng.'), findsOneWidget);
    await enter('1234');
    expect(find.text('Nhập mã PIN'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('nhảy tới mục cũ chưa tải, và kho của kênh', (tester) async {
    final store = DemoStore(seed: false);
    final c = await store.createChannel('Dài', '📁');
    await store.addNote(c.id, 'mục đầu tiên');
    for (var i = 0; i < 130; i++) {
      await store.addNote(c.id, 'dòng $i');
    }
    await pumpHome(tester, store, const Size(390, 900));
    await tester.enterText(find.byType(TextField), 'đầu tiên');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    await tester.tap(find.text('mục đầu tiên'));
    await tester.pumpAndSettle();
    expect(rich('mục đầu tiên'), findsOneWidget);
    expect(find.byTooltip('Xuống mới nhất'), findsOneWidget);
    await tester.tap(find.text('Dài'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Ghi chú'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ghi chú'));
    await tester.pumpAndSettle();
    expect(find.text('dòng 129'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('tên file an toàn', () {
    expect(safeFileName(r'..\..\a/b:c.txt'), '.._.._a_b_c.txt');
    expect(safeFileName('CON.txt'), '_CON.txt');
    expect(safeFileName('...'), 'tep');
    expect(safeFileName('${'a' * 300}.pdf'), hasLength(150));
  });

  test('feed: phân trang, và làm mới vẫn giữ mục cũ', () async {
    final store = DemoStore(seed: false);
    final c = await store.createChannel('x', '📁');
    for (var i = 0; i < 120; i++) {
      await store.addNote(c.id, 'n$i');
      await Future<void>.delayed(const Duration(microseconds: 10));
    }
    final feed = Feed(store, channelId: c.id);
    await feed.loadMore();
    await feed.loadMore();
    expect(feed.items, hasLength(100));
    await store.addNote(c.id, 'từ máy khác');
    await feed.refresh();
    expect(feed.items.first.text, 'từ máy khác');
    expect(feed.items.length, greaterThanOrEqualTo(100));
    while (feed.hasMore) {
      await feed.loadMore();
    }
    expect(feed.items.map((i) => i.id).toSet(), hasLength(121));
  });

  test('tải lên: lỗi một file không chặn file sau, thử lại được', () async {
    final store = DemoStore(seed: false);
    final c = await store.createChannel('x', '📁');
    final done = <Item>[];
    final uploads = Uploads(store, onDone: done.add, onError: (_) {});
    var broken = true;
    uploads.add(c.id, [source('a.png', fail: () => broken), source('b.png')], 'cap');
    await pumpEventQueue();
    expect(done.map((i) => i.name), ['b.png']);
    broken = false;
    uploads.retry(uploads.forChannel(c.id).single);
    await pumpEventQueue();
    expect(done.last.text, 'cap');
    expect(uploads.forChannel(c.id), isEmpty);
  });

  test('DPAPI: ghi, đọc lại, và không lưu chữ thường', () async {
    final dir = await Directory.systemTemp.createTemp('sn');
    addTearDown(() => dir.delete(recursive: true));
    final storage = FlutterSecureStorageWindows(directory: () async => dir);
    await storage.write(key: 'k', value: 'bí-mật-123', options: {});
    expect(await storage.read(key: 'k', options: {}), 'bí-mật-123');
    final raw = await File('${dir.path}/secure_storage.dat').readAsBytes();
    expect(String.fromCharCodes(raw), isNot(contains('123')));
    await storage.delete(key: 'k', options: {});
    expect(await storage.read(key: 'k', options: {}), isNull);
  }, skip: !Platform.isWindows);

  testWidgets('điện thoại: tạo kênh, gửi, sửa, xóa, hoàn tác', (tester) async {
    await pumpHome(tester, DemoStore(seed: false), const Size(390, 800));
    await tester.tap(find.byTooltip('Kênh mới'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Du lịch');
    await tester.tap(find.text('Lưu'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Du lịch'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Đặt vé máy bay');
    await tester.pump();
    await tester.tap(find.byTooltip('Gửi'));
    await tester.pumpAndSettle();
    final note = rich('Đặt vé máy bay');
    expect(note, findsOneWidget);

    // Chạm mở menu, nhấn giữ vào chế độ chọn, như Telegram Android.
    await tester.tap(note);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sửa'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Đặt khách sạn');
    await tester.tap(find.text('Lưu'));
    await tester.pumpAndSettle();
    final edited = rich('Đặt khách sạn');
    expect(edited, findsOneWidget);

    await tester.longPress(edited);
    await tester.pumpAndSettle();
    expect(find.text('Đã chọn 1'), findsOneWidget);
    await tester.tap(find.byTooltip('Xóa'));
    await tester.pumpAndSettle();
    expect(edited, findsNothing);
    await tester.tap(find.text('Hoàn tác'));
    await tester.pumpAndSettle();
    expect(edited, findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Du lịch'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('màn hình rộng: tìm mọi kênh', (tester) async {
    await pumpHome(tester, DemoStore(), const Size(1200, 800));
    await tester.tap(find.text('Công việc'));
    await tester.pumpAndSettle();
    expect(find.text('Bao-cao-thang-12.pdf'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'sữa');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.text('Mua sữa, trứng, rau cải'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
