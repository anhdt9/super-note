import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:super_note/data/demo_store.dart';
import 'package:super_note/data/models.dart';
import 'package:super_note/data/note_store.dart';
import 'package:super_note/main.dart';
import 'package:super_note/prefs.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:super_note/platform/audio_player.dart';
import 'package:super_note/ui/app_icons.dart';
import 'package:super_note/ui/formatted_text.dart';
import 'package:super_note/ui/home_page.dart';
import 'package:super_note/ui/item_bubble.dart';
import 'package:super_note/ui/media_viewer.dart';
import 'package:super_note/ui/tg_effects.dart';
import 'package:super_note/ui/tg_motion.dart';

/// Ảnh BMP một màu.
Uint8List bmp(int w, int h) {
  final row = (w * 3 + 3) ~/ 4 * 4;
  final bytes = Uint8List(54 + row * h)..fillRange(54, 54 + row * h, 120);
  ByteData.sublistView(bytes)
    ..setUint16(0, 0x424D)
    ..setUint32(2, bytes.length, Endian.little)
    ..setUint32(10, 54, Endian.little)
    ..setUint32(14, 40, Endian.little)
    ..setInt32(18, w, Endian.little)
    ..setInt32(22, h, Endian.little)
    ..setUint16(26, 1, Endian.little)
    ..setUint16(28, 24, Endian.little);
  return bytes;
}

/// Giả như Drive đã đo kích thước ảnh.
class Sized extends DemoStore {
  Sized() : super(seed: false);
  @override
  Future<ItemPage> items({String? channelId, String query = '',
      Set<ItemKind> kinds = const {}, String? tag, bool pinnedOnly = false,
      String? pageToken, DateTime? before, int limit = 50}) async {
    final page = await super.items(channelId: channelId, query: query, kinds: kinds,
        tag: tag, pinnedOnly: pinnedOnly, pageToken: pageToken, before: before, limit: limit);
    return ItemPage([
      for (final i in page.items)
        i.kind != ItemKind.photo ? i : Item(id: i.id, channelId: i.channelId, kind: i.kind,
            name: i.name, text: i.text, createdAt: i.createdAt, mimeType: i.mimeType,
            size: i.size, albumId: i.albumId, aspectRatio: 2),
    ], page.nextToken);
  }
}

void main() {
  late DemoStore store;
  late Channel a;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.load();
    store = Sized();
    a = await store.createChannel('Kênh A', '📁');
  });

  Future<void> open(WidgetTester tester, {bool enter = true}) async {
    tester.view
      ..physicalSize = const Size(390, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(SuperNoteApp(home: HomePage(store: store,
        account: 'chu@example.com', onExpired: () {}, onSignOut: () async {})));
    await tester.pumpAndSettle();
    if (!enter) return;
    await tester.tap(find.text('Kênh A'));
    await tester.pumpAndSettle();
  }

  Finder rich(String t) => find.textContaining(t, findRichText: true);
  final android = TargetPlatformVariant.only(TargetPlatform.android);

  testWidgets('tin mới bay từ ô nhập lên rồi nằm yên', (tester) async {
    await store.addNote(a.id, 'tin cũ');
    await open(tester);
    final old = tester.getTopLeft(rich('tin cũ')).dy;
    await tester.enterText(find.byType(TextField), 'tin mới');
    await tester.pump();
    await tester.tap(find.byTooltip('Gửi'));
    await tester.pump();
    expect(tester.getTopLeft(rich('tin cũ')).dy, closeTo(old, 2));
    await tester.pumpAndSettle();
    expect(rich('tin mới'), findsOneWidget);
    expect(tester.getTopLeft(rich('tin cũ')).dy, lessThan(old - 20));
  }, variant: android);

  testWidgets('tin về từ nơi khác cũng trồi lên, không nhảy', (tester) async {
    await store.addNote(a.id, 'tin cũ');
    await open(tester);
    await tester.pumpAndSettle();
    await store.addNote(a.id, 'từ máy khác');
    await tester.fling(rich('tin cũ'), const Offset(0, 10), 10);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }, variant: android);

  testWidgets('xóa thì tin tan thành bụi, khoảng trống khép lại', (tester) async {
    await store.addNote(a.id, 'giữ lại', createdAt: DateTime(2026, 1, 1, 8));
    await store.addNote(a.id, 'bỏ đi', createdAt: DateTime(2026, 1, 1, 9));
    await open(tester);
    await tester.longPress(rich('bỏ đi'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Xóa').first);
    for (var i = 0; i < 5 && rich('bỏ đi').evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(rich('bỏ đi'), findsNothing);
    expect(find.byType(Dust), findsOneWidget);
    final moving = tester.getTopLeft(rich('giữ lại')).dy;
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.getTopLeft(rich('giữ lại')).dy, greaterThan(moving + 10));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.byType(Dust), findsNothing);
  }, variant: android);

  testWidgets('bảng biểu tượng: chèn, xóa lùi; nút quay lại đóng bảng trước', (tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('Biểu tượng cảm xúc'));
    await tester.pumpAndSettle();
    final back = find.byIcon(AppIcons.backspace);
    expect(back, findsOneWidget);
    await tester.enterText(find.byType(TextField), 'ab👍');
    await tester.pumpAndSettle(const Duration(milliseconds: 600));
    if (back.evaluate().isEmpty) {
      await tester.tap(find.byTooltip('Biểu tượng cảm xúc'));
      await tester.pumpAndSettle();
    }
    await tester.tap(back);
    await tester.pump();
    final input = tester.widget<TextField>(find.byType(TextField)).controller!;
    expect(input.text, 'ab');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(back, findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Biểu tượng cảm xúc'), findsNothing);
  }, variant: android);

  group('không dựng thừa', () {
    Element rowOf(String text) => find
        .ancestor(of: find.textContaining(text, findRichText: true),
            matching: find.byType(ItemBubble))
        .evaluate()
        .first;

    setUp(() async {
      for (var i = 0; i < 6; i++) {
        await store.addNote(a.id, 'dòng số $i.', createdAt: DateTime(2026, 1, 1, 8, i * 20));
      }
    });

    testWidgets('gửi và xóa tin thì các dòng khác giữ nguyên', (tester) async {
      await open(tester);
      final row = rowOf('dòng số 3.'), widget = row.widget;
      await tester.enterText(find.byType(TextField), 'tin mới');
      await tester.pump();
      await tester.tap(find.byTooltip('Gửi'));
      await tester.pumpAndSettle();
      expect(rich('tin mới'), findsOneWidget);
      expect(rowOf('dòng số 3.'), same(row));
      expect(row.widget, same(widget));
      await tester.longPress(rich('dòng số 5.'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Xóa').first);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(rich('dòng số 5.'), findsNothing);
      expect(rowOf('dòng số 3.'), same(row));
    }, variant: android);

    testWidgets('bàn phím lên xuống không dựng lại tin nào', (tester) async {
      await open(tester);
      final widget = rowOf('dòng số 3.').widget;
      final low = tester.getBottomLeft(find.byType(TextField)).dy;
      addTearDown(tester.view.resetViewInsets);
      for (final tall in [40.0, 160.0, 300.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: tall);
        await tester.pump();
        expect(tester.getBottomLeft(find.byType(TextField)).dy, lessThan(low - tall + 30));
        expect(rowOf('dòng số 3.').widget, same(widget));
      }
    }, variant: android);

    testWidgets('sửa tin gốc thì trích dẫn đổi theo', (tester) async {
      final first = await store.addNote(a.id, 'gốc ban đầu', createdAt: DateTime(2026, 1, 1, 11));
      await store.addNote(a.id, 'trả lời đây', createdAt: DateTime(2026, 1, 1, 12), replyTo: first.id);
      await open(tester);
      expect(rich('gốc ban đầu'), findsNWidgets(2));
      await store.editText(first, 'gốc đã đổi');
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();
      expect(rich('gốc ban đầu'), findsNothing);
      expect(rich('gốc đã đổi'), findsNWidgets(2));
    }, variant: android);

    testWidgets('khung hình chậm thì chuyển động chờ, không nhảy cóc', (tester) async {
      Steady.enabled = true;
      addTearDown(() => Steady.enabled = false);
      await tester.pumpWidget(const MaterialApp(home: Reveal(child: null)));
      await tester.pumpWidget(const MaterialApp(
          home: Align(alignment: Alignment.topLeft,
              child: Reveal(curve: Curves.linear, child: SizedBox(height: 100)))));
      await tester.pumpWidget(const MaterialApp(home: Align(alignment: Alignment.topLeft,
          child: Reveal(curve: Curves.linear, child: null))));
      await tester.pump();
      double tall() => tester.getSize(find.byType(Reveal)).height;
      expect(tall(), 100);
      // Một khung mất 200 ms chỉ được tính là một bước ngắn.
      await tester.pump(const Duration(milliseconds: 200));
      expect(tall(), closeTo(92, 1));
      await tester.pumpAndSettle(const Duration(milliseconds: 16));
      expect(tall(), 0);
    });
  });

  group('xem ảnh', () {
    setUp(() async {
      for (var i = 0; i < 2; i++) {
        final bytes = bmp(40, 20);
        await store.upload(a.id, UploadSource(name: '$i.bmp', size: bytes.length,
            mimeType: 'image/bmp', open: () => Stream.value(bytes)),
            createdAt: DateTime(2026, 1, 1, 8 + i));
      }
    });

    Future<void> view(WidgetTester tester) async {
      await open(tester);
      await tester.tap(find.byType(MediaHero).first);
      await tester.pumpAndSettle();
      expect(find.byType(MediaViewer), findsOneWidget);
    }

    double bars(WidgetTester tester) => tester.widget<AnimatedOpacity>(find.ancestor(
        of: find.textContaining('trên 2'), matching: find.byType(AnimatedOpacity)).first).opacity;

    testWidgets('chạm ẩn và hiện thanh, chạm đúp phóng gấp ba', (tester) async {
      await view(tester);
      final middle = tester.getCenter(find.byType(MediaViewer));
      expect(bars(tester), 1);
      await tester.tapAt(middle);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(bars(tester), 0);
      double zoom() => tester.widget<InteractiveViewer>(find.byType(InteractiveViewer).hitTestable().first)
          .transformationController!.value.getMaxScaleOnAxis();
      Future<void> twice() async {
        await tester.tapAt(middle);
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tapAt(middle);
        await tester.pumpAndSettle();
      }
      await twice();
      expect(zoom(), closeTo(3, .01));
      await twice();
      expect(zoom(), closeTo(1, .01));
      expect(bars(tester), 0);
    }, variant: android);

    testWidgets('kéo xuống một đoạn ngắn thì về chỗ, kéo dài thì đóng', (tester) async {
      await view(tester);
      final middle = tester.getCenter(find.byType(MediaViewer));
      await tester.dragFrom(middle, const Offset(0, 90));
      await tester.pumpAndSettle();
      expect(find.byType(MediaViewer), findsOneWidget);
      expect(bars(tester), 1);
      await tester.dragFrom(middle, const Offset(0, 260));
      await tester.pumpAndSettle();
      expect(find.byType(MediaViewer), findsNothing);
      expect(find.byType(MediaHero), findsWidgets);
    }, variant: android);
  });

  testWidgets('thẻ thư mục chạy theo trang', (tester) async {
    final b = await store.createChannel('Kênh B', '📁');
    await store.updateChannel(b.copyWith(folders: {'Việc'}));
    await open(tester, enter: false);
    await tester.tap(find.text('Việc'));
    await tester.pumpAndSettle();
    expect(find.text('Kênh B'), findsOneWidget);
    expect(find.text('Kênh A'), findsNothing);
    await tester.drag(find.text('Kênh B'), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }, variant: android);

  testWidgets('hộp thoại bắt buộc chọn thì chạm ngoài không đóng', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => TextButton(
        onPressed: () => showTgDialog<void>(context: context, barrierDismissible: false,
            builder: (_) => const AlertDialog(title: Text('Chọn đi'))),
        child: const Text('mở')))));
    await tester.tap(find.text('mở'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('Chọn đi'), findsOneWidget);
  });

  group('hành vi như Telegram', () {
    test('tin chỉ có emoji; link, email, hashtag', () {
      expect(soloEmoji('👍'), 1);
      expect(soloEmoji('❤️ 🇻🇳 👨‍👩‍👧'), 3);
      expect(soloEmoji('👍👍👍👍'), 0);
      expect(soloEmoji('ok 👍'), 0);
      expect(soloEmoji('12'), 0);
      expect(plainText('a@b.vn và example.com #việc **đậm**'),
          'a@b.vn và example.com #việc đậm');
    });

    test('sửa chữ mới tính là đã sửa, đánh dấu việc thì không', () async {
      final note = await store.addNote(a.id, '- [ ] mua sữa');
      final ticked = await store.editText(note, '- [x] mua sữa');
      expect(ticked.edited, isFalse);
      final changed = await store.editText(ticked, '- [x] mua trứng');
      expect(changed.edited, isTrue);
      expect(Item.fromJson(changed.toJson()).edited, isTrue);
    });

    test('nghe xong thì tới tin thoại gửi kế tiếp', () {
      Item sound(String id, int hour, [ItemKind kind = ItemKind.voice]) => Item(
          id: id, channelId: 'c', kind: kind, name: id, text: '',
          createdAt: DateTime(2026, 1, 1, hour));
      final all = [sound('4', 11), sound('3', 10), sound('nhạc', 9, ItemKind.audio), sound('1', 8)];
      expect(AudioController.nextSound(all, all[3])!.id, '3');
      expect(AudioController.nextSound(all, all[0]), isNull);
    });

    Future<void> many() async {
      for (var i = 0; i < 60; i++) {
        await store.addNote(a.id, 'tin số $i.', createdAt: DateTime(2026, 1, 1, 8, i));
      }
    }

    testWidgets('mở lại kênh thì về chỗ đang đọc; xuống cuối thì quên', (tester) async {
      await many();
      await open(tester);
      await tester.drag(find.byType(ScrollablePositionedList), const Offset(0, 900));
      await tester.pumpAndSettle(const Duration(milliseconds: 500));
      final mark = [for (var i = 0; i < 60; i++) i].firstWhere(
          (i) => rich('tin số $i.').hitTestable().evaluate().isNotEmpty);
      final at = tester.getTopLeft(rich('tin số $mark.')).dy;
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kênh A'));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(rich('tin số $mark.')).dy, closeTo(at, 2));
      await tester.tap(find.byTooltip('Xuống mới nhất'));
      await tester.pumpAndSettle();
      expect(rich('tin số 59.'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(Prefs.instance.place(a.id), '');
    }, variant: android);

    testWidgets('theo trích dẫn đi xa, nút xuống đưa về tin đó trước', (tester) async {
      final first = await store.addNote(a.id, 'gốc', createdAt: DateTime(2026, 1, 1, 7));
      await many();
      await store.addNote(a.id, 'đáp', replyTo: first.id, createdAt: DateTime(2026, 1, 1, 9, 30));
      for (var i = 0; i < 30; i++) {
        await store.addNote(a.id, 'sau $i.', createdAt: DateTime(2026, 1, 1, 10, i));
      }
      await open(tester);
      await tester.drag(find.byType(ScrollablePositionedList), const Offset(0, 900));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(rich('đáp'), 200,
          scrollable: find.descendant(of: find.byType(ScrollablePositionedList),
              matching: find.byType(Scrollable)).first);
      await tester.pumpAndSettle();
      await tester.tap(rich('gốc').first);
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(rich('đáp'), findsNothing);
      await tester.tap(find.byTooltip('Xuống mới nhất'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(rich('đáp'), findsOneWidget);
      await tester.tap(find.byTooltip('Xuống mới nhất'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(rich('sau 29.'), findsOneWidget);
    }, variant: android);

    testWidgets('giữ rồi rê tay chọn cả loạt, rê ngược thì bỏ', (tester) async {
      await many();
      await open(tester);
      final press = await tester.startGesture(tester.getCenter(rich('tin số 55.')));
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.text('Đã chọn 1'), findsOneWidget);
      await press.moveTo(tester.getCenter(rich('tin số 52.')));
      await tester.pump();
      expect(find.text('Đã chọn 4'), findsOneWidget);
      await press.moveTo(tester.getCenter(rich('tin số 54.')));
      await tester.pump();
      expect(find.text('Đã chọn 2'), findsOneWidget);
      await press.up();
      await tester.pumpAndSettle();
      expect(find.text('Đã chọn 2'), findsOneWidget);
    }, variant: android);

    testWidgets('giữ link để sao chép, bấm hashtag để tìm', (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,
          (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      await store.addNote(a.id, 'example.com');
      await store.addNote(a.id, '#việc');
      await open(tester);
      Offset start(String t) => tester.getTopLeft(rich(t)) + const Offset(12, 9);
      await tester.longPressAt(start('example.com'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sao chép'));
      await tester.pumpAndSettle();
      expect(copied, ['example.com']);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      await tester.tapAt(start('#việc'));
      await tester.pumpAndSettle(const Duration(milliseconds: 500));
      expect(tester.widget<TextField>(find.byType(TextField).first).controller!.text, '#việc');
    }, variant: android);
  });
}
