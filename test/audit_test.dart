import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:super_note/auth/session.dart';
import 'package:super_note/data/demo_store.dart';
import 'package:super_note/data/feed.dart';
import 'package:super_note/data/models.dart';
import 'package:super_note/data/note_store.dart';
import 'package:super_note/data/uploads.dart';
import 'package:super_note/main.dart';
import 'package:super_note/prefs.dart';
import 'package:super_note/ui/formatted_text.dart';
import 'package:super_note/ui/home_page.dart';
import 'package:super_note/ui/item_bubble.dart';
import 'package:super_note/ui/telegram_theme.dart';

import 'auth_test.dart' show FakeAuth;

/// Kho giả có độ trễ, đếm yêu cầu, và biết giả lỗi.
class SlowStore extends DemoStore {
  SlowStore() : super(seed: false);
  Duration editDelay = Duration.zero, noteDelay = Duration.zero;
  final asked = <String?>[];
  final failDelete = <String>{};
  bool failEdit = false;

  /// Lưu được trên kho nhưng phản hồi bị mất, từng này lần.
  int loseReplies = 0;
  int active = 0, peak = 0;

  @override
  Future<Item> editText(Item item, String text) async {
    if (editDelay > Duration.zero) await Future<void>.delayed(editDelay);
    if (failEdit) throw Exception('hỏng');
    return super.editText(item, text);
  }

  @override
  Future<Item> addNote(String channelId, String text, {String? replyTo,
      DateTime? createdAt, String? importId, bool pinned = false}) async {
    if (noteDelay > Duration.zero) await Future<void>.delayed(noteDelay);
    final item = await super.addNote(channelId, text, replyTo: replyTo,
        createdAt: createdAt, importId: importId, pinned: pinned);
    if (loseReplies > 0) {
      loseReplies--;
      throw http.ClientException('đứt mạng');
    }
    return item;
  }

  @override
  Future<void> delete(String id) async {
    peak = ++active > peak ? active : peak;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    active--;
    if (failDelete.contains(id)) throw Exception('không xóa được');
    return super.delete(id);
  }

  @override
  Future<ItemPage> items({String? channelId, String query = '',
      Set<ItemKind> kinds = const {}, String? tag, bool pinnedOnly = false,
      String? pageToken, DateTime? before, int limit = 50}) {
    if (!pinnedOnly) asked.add(channelId);
    return super.items(channelId: channelId, query: query, kinds: kinds,
        tag: tag, pinnedOnly: pinnedOnly, pageToken: pageToken,
        before: before, limit: limit);
  }
}

class MemoryOutbox implements Outbox {
  List<Map<String, Object?>> tasks = [];
  @override
  List<Map<String, Object?>> load() => [...tasks];
  @override
  void save(List<Map<String, Object?>> t) => tasks = [...t];
  @override
  Future<UploadSource?> reopen(Map<String, Object?> file) async => null;
}

void main() {
  late SlowStore store;
  late Channel a;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.load();
    store = SlowStore();
    a = await store.createChannel('Kênh A', '📁');
    Uploads.firstPause = const Duration(milliseconds: 10);
  });

  Future<void> open(WidgetTester tester, {bool enter = true}) async {
    tester.view
      ..physicalSize = const Size(390, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(SuperNoteApp(home: HomePage(store: store,
        account: 'chu@gmail.com', onExpired: () {}, onSignOut: () async {})));
    await tester.pumpAndSettle();
    if (!enter) return;
    await tester.tap(find.text('Kênh A'));
    await tester.pumpAndSettle();
  }

  Finder rich(String t) => find.textContaining(t, findRichText: true);

  void tick(WidgetTester tester, int line) => tester
      .widget<FormattedText>(find.byWidgetPredicate(
          (w) => w is FormattedText && w.onToggleTask != null))
      .onToggleTask!(line);

  group('D1, D2', () {
    testWidgets('tick nhanh nhiều dòng khi mạng chậm thì lưu đủ', (tester) async {
      final note = await store.addNote(a.id, '- [ ] một\n- [ ] hai\n- [ ] ba');
      store.editDelay = const Duration(milliseconds: 400);
      await open(tester);
      for (var i = 0; i < 3; i++) {
        tick(tester, i);
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      await tester.pump(const Duration(seconds: 3));
      expect((await store.item(note.id))!.text, '- [x] một\n- [x] hai\n- [x] ba');
    });

    testWidgets('tick khi máy khác vừa sửa dòng khác: giữ cả hai', (tester) async {
      final note = await store.addNote(a.id, '- [ ] một\n- [ ] hai');
      await open(tester);
      await store.editText(note, 'thêm ở máy khác\n- [ ] một\n- [ ] hai');
      tick(tester, 1);
      await tester.pumpAndSettle();
      expect((await store.item(note.id))!.text, 'thêm ở máy khác\n- [ ] một\n- [x] hai');
    });

    testWidgets('lưu lỗi thì dấu tick trở về như cũ', (tester) async {
      await store.addNote(a.id, '- [ ] một\n- [ ] hai');
      await open(tester);
      store.failEdit = true;
      tick(tester, 0);
      await tester.pumpAndSettle();
      expect(tester.widget<FormattedText>(find.byWidgetPredicate(
          (w) => w is FormattedText && w.onToggleTask != null)).text,
          '- [ ] một\n- [ ] hai');
      expect(find.textContaining('Có lỗi'), findsOneWidget);
    });

    for (final (choice, saved) in [
      ('Ghi đè bản kia', 'của tôi'),
      ('Giữ cả hai', 'của tôi\n\n———\ncủa máy khác'),
      ('Bỏ bản của tôi', 'của máy khác'),
    ]) {
      testWidgets('hai máy cùng sửa, chọn "$choice"', (tester) async {
        final note = await store.addNote(a.id, 'gốc');
        await open(tester);
        await tester.tap(rich('gốc'), buttons: kSecondaryButton);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sửa'));
        await tester.pumpAndSettle();
        await store.editText(note, 'của máy khác');
        await tester.enterText(find.descendant(
            of: find.byType(AlertDialog), matching: find.byType(TextField)), 'của tôi');
        await tester.tap(find.text('Lưu'));
        await tester.pumpAndSettle();
        expect((await store.item(note.id))!.text, 'của máy khác');
        await tester.tap(find.text(choice));
        await tester.pumpAndSettle();
        expect((await store.item(note.id))!.text, saved);
      });
    }

    test('tìm lại đúng dòng việc đã dời chỗ, không đoán khi trùng', () {
      expect(applyTask('x\n- [ ] a', 0, '- [x] a'), 'x\n- [x] a');
      expect(applyTask('- [ ] b', 0, '- [x] a'), isNull);
      expect(applyTask('x\n- [ ] a\n- [ ] a', 0, '- [x] a'), isNull);
    });
  });

  group('D3, N3, R3', () {
    Future<void> add(int from, int to) async {
      for (var i = from; i < to; i++) {
        await store.addNote(a.id, 'n$i');
      }
    }

    for (final extra in [10, 49, 50, 51, 120, 400]) {
      test('máy khác thêm $extra tin thì không thiếu tin nào', () async {
        await add(0, 200);
        final feed = Feed(store, channelId: a.id);
        while (feed.items.length < 200) {
          await feed.loadMore();
        }
        await add(200, 200 + extra);
        await feed.refresh();
        while (feed.hasMore) {
          await feed.loadMore();
        }
        expect(feed.items.map((i) => i.text),
            [for (var i = 199 + extra; i >= 0; i--) 'n$i']);
      });
    }

    test('nhảy về tin rất cũ chỉ tốn vài yêu cầu, và hủy được', () async {
      await add(0, 1500);
      final feed = Feed(store, channelId: a.id);
      await feed.loadMore();
      store.asked.clear();
      expect(await feed.loadUntil(() => feed.items.any((i) => i.text == 'n3')), isTrue);
      expect(store.asked.length, lessThanOrEqualTo(2));
      final other = Feed(store, channelId: a.id);
      await other.loadMore();
      expect(await other.loadUntil(() => false, cancelled: () => true), isFalse);
      expect(other.items, hasLength(50));
    });

    test('làm mới không có gì khác thì không báo dựng lại', () async {
      await add(0, 5);
      final feed = Feed(store, channelId: a.id);
      await feed.loadMore();
      var notified = 0;
      feed.addListener(() => notified++);
      await feed.refresh();
      expect(notified, 0);
      await add(5, 6);
      await feed.refresh();
      expect(notified, 1);
    });

    test('thay đổi tới giữa lúc đang tải thì không bị bỏ qua', () async {
      await add(0, 3);
      final feed = Feed(store, channelId: a.id);
      await feed.loadMore();
      final first = feed.refresh();
      final later = add(3, 4).then((_) => feed.refresh());
      feed.replace(feed.items.first);
      await Future.wait([first, later]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(feed.items, hasLength(4));
    });

    testWidgets('tin gốc nằm ở kênh khác thì mở kênh đó', (tester) async {
      final b = await store.createChannel('Kênh B', '📁');
      final target = await store.addNote(b.id, 'tin gốc');
      await store.addNote(a.id, 'trả lời', replyTo: target.id);
      await open(tester);
      await tester.tap(rich('tin gốc'));
      await tester.pumpAndSettle();
      expect(find.text('Kênh B'), findsOneWidget);
      expect(rich('trả lời'), findsNothing);
      await tester.pump(const Duration(seconds: 3));
    });
  });

  testWidgets('D4, N6: gửi rồi rời kênh ngay thì không còn bản nháp', (tester) async {
    store.noteDelay = const Duration(seconds: 1);
    await open(tester);
    await tester.enterText(find.byType(TextField), 'việc gấp');
    await tester.pump();
    await tester.tap(find.byTooltip('Gửi'));
    await tester.pump();
    // Ô nhập trống ngay, tin hiện ngay dù chưa lưu xong.
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '');
    expect(rich('việc gấp'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 500));
    expect(Prefs.instance.draft(a.id), '');
    await tester.pumpAndSettle(const Duration(milliseconds: 200));
    await tester.pump(const Duration(seconds: 2));
    expect((await store.items(channelId: a.id)).items.single.text, 'việc gấp');
  });

  testWidgets('U7: bản nháp ghi thưa, rời kênh thì ghi ngay', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField), 'nháp');
    await tester.pump(const Duration(milliseconds: 100));
    expect(Prefs.instance.draft(a.id), '');
    await tester.pump(const Duration(milliseconds: 400));
    expect(Prefs.instance.draft(a.id), 'nháp');
    await tester.enterText(find.byType(TextField), 'nháp 2');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(Prefs.instance.draft(a.id), 'nháp 2');
  });

  group('N6: hàng đợi gửi', () {
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 200));

    test('mất phản hồi rồi gửi lại không thành hai bản', () async {
      store.loseReplies = 2;
      final done = <Item>[];
      final uploads = Uploads(store, onDone: done.add, onError: (e) => fail('$e'));
      uploads
        ..addNote(a.id, 'một')
        ..addNote(a.id, 'hai');
      await settle();
      expect(done.map((i) => i.text), ['một', 'hai']);
      expect((await store.items(channelId: a.id)).items, hasLength(2));
      expect(uploads.hasPending, isFalse);
    });

    test('đóng app giữa chừng thì lần sau gửi tiếp', () async {
      final box = MemoryOutbox();
      store.noteDelay = const Duration(milliseconds: 50);
      final first = Uploads(store, onDone: (_) {}, onError: (_) {}, outbox: box)
        ..addNote(a.id, 'chưa gửi');
      expect(box.tasks, hasLength(1));
      first.dispose();
      await settle(); // Drive vẫn nhận được sau khi app đóng
      final again = Uploads(store, onDone: (_) {}, onError: (_) {}, outbox: box);
      await settle();
      expect(again.hasPending, isFalse);
      expect(box.tasks, isEmpty);
      expect((await store.items(channelId: a.id)).items, hasLength(1));
    });

    test('R2: tiến độ không báo cho cả danh sách; file lớn không chặn ghi chú', () async {
      final body = StreamController<List<int>>();
      final uploads = Uploads(store, onDone: (_) {}, onError: (_) {});
      var notified = 0;
      uploads.add(a.id, [UploadSource(name: 'f.bin', size: 100,
          mimeType: 'a/b', open: () => body.stream)], '');
      await settle();
      uploads.addListener(() => notified++);
      final task = uploads.forChannel(a.id).single;
      for (var i = 0; i < 9; i++) {
        body.add(Uint8List(10));
      }
      await settle();
      expect((task.sent.value, notified), (90, 0));
      uploads.addNote(a.id, 'nhỏ');
      await settle();
      expect((await store.items(channelId: a.id)).items.single.text, 'nhỏ');
      body.add(Uint8List(10));
      await body.close();
      await settle();
      expect((await store.items(channelId: a.id)).items, hasLength(2));
    });
  });

  testWidgets('N2, N7: xóa 20 mục song song, báo mục lỗi, chỉ hỏi lại đúng kênh', (tester) async {
    for (var i = 0; i < 15; i++) {
      await store.createChannel('Khác $i', '📁');
    }
    for (var i = 0; i < 20; i++) {
      await store.addNote(a.id, 'mục ${i.toString().padLeft(2, '0')}');
    }
    final items = (await store.items(channelId: a.id)).items;
    store.failDelete.add(items[1].id);
    await open(tester);
    await tester.tap(rich('mục 19'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chọn'));
    await tester.pumpAndSettle();
    for (var i = 18; i >= 10; i--) {
      await tester.tap(rich('mục $i'));
      await tester.pump(const Duration(milliseconds: 400));
    }
    store.asked.clear();
    await tester.tap(find.byTooltip('Xóa'));
    await tester.pumpAndSettle();
    expect(store.peak, inInclusiveRange(4, 6));
    expect(find.textContaining('1/10 mục không làm được'), findsOneWidget);
    expect((await store.items(channelId: a.id, limit: 100)).items, hasLength(11));
    expect(store.asked.toSet(), {a.id});
    await tester.pump(const Duration(seconds: 10));
  });

  test('N5: tối đa 6 ảnh cùng lúc, bỏ ảnh đã cuộn qua', () async {
    final slow = _ThumbStore();
    final jobs = [
      for (var i = 0; i < 30; i++)
        ThumbQueue.get(slow, Item(id: 'p$i', channelId: 'c', kind: ItemKind.photo,
            name: '', text: '', createdAt: DateTime(2026)))
    ];
    for (final job in jobs.sublist(0, 20)) {
      job.release();
    }
    await Future.wait([for (final job in jobs.sublist(20)) job.bytes]);
    expect(slow.peak, 6);
    expect(slow.asked.length, 16); // 6 ảnh đã bắt đầu và 10 ảnh còn hiện
    expect(slow.asked[6], 'p29');
  });

  test('U6: chữ phụ đọc rõ trên mọi màu nhấn', () {
    for (final brightness in Brightness.values) {
      final theme = telegramTheme(brightness);
      final hint = theme.colorScheme.onSurfaceVariant;
      expect(contrast(hint, theme.colorScheme.surface), greaterThanOrEqualTo(4.5));
      final colors = theme.extension<TgColors>()!;
      expect(contrast(colors.meta, colors.bubble), greaterThanOrEqualTo(4.5));
    }
  });

  testWidgets('U5: thành phần có sẵn hiện tiếng Việt', (tester) async {
    late MaterialLocalizations l;
    await tester.pumpWidget(SuperNoteApp(home: Builder(builder: (context) {
      l = MaterialLocalizations.of(context);
      return const SizedBox();
    })));
    await tester.pumpAndSettle();
    expect((l.backButtonTooltip, l.copyButtonLabel), ('Quay lại', 'Sao chép'));
  });

  test('N4: vào app khi mất mạng, nhưng sai tài khoản thì vẫn bị đẩy ra', () async {
    Object? problem = http.ClientException('mất mạng');
    var verified = true;
    final auth = FakeAuth()..saved = true;
    final session = Session(auth: auth, owner: 'chu@gmail.com',
        wasVerified: () => verified, onVerified: (ok) => verified = ok,
        fetchEmail: () async => problem == null ? 'la@gmail.com' : throw problem);
    await session.start();
    expect(session.status, SessionStatus.signedIn);
    problem = null;
    await session.start();
    expect(session.status, SessionStatus.signedOut);
    expect(auth.revoked, isTrue);
  });
}

class _ThumbStore extends DemoStore {
  _ThumbStore() : super(seed: false);
  int active = 0, peak = 0;
  final asked = <String>[];
  @override
  Future<Uint8List?> thumbnail(Item item) async {
    asked.add(item.id);
    peak = ++active > peak ? active : peak;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    active--;
    return Uint8List(1);
  }
}
