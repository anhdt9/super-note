import 'dart:async';
import 'dart:ui' show GestureSettings;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show ClientException;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:super_note/data/demo_store.dart';
import 'package:super_note/data/models.dart';
import 'package:super_note/data/note_store.dart';
import 'package:super_note/data/uploads.dart';
import 'package:super_note/data/waveform.dart';
import 'package:super_note/main.dart';
import 'package:super_note/platform/outbox.dart';
import 'package:super_note/prefs.dart';
import 'package:super_note/ui/album_layout.dart';
import 'package:super_note/ui/telegram_theme.dart';
import 'package:super_note/ui/home_page.dart';
import 'package:super_note/ui/item_bubble.dart';

UploadSource file(String name) => UploadSource(
    name: name,
    size: 3,
    mimeType: 'application/pdf',
    open: () => Stream.value(Uint8List(3)));

Map<String, Object?> saved(String id, String channel,
        {String text = '', String? name}) =>
    {
      'id': id,
      'channel': channel,
      'text': text,
      'at': DateTime(2026).millisecondsSinceEpoch,
      if (name != null)
        'file': {'name': name, 'size': 3, 'mime': 'application/pdf', 'path': '/x/$name'},
    };

/// Hộp lưu trong bộ nhớ; mở lại file chậm như đĩa thật.
class Box implements Outbox {
  Box(this.tasks);
  List<Map<String, Object?>> tasks;
  final there = <String>{};
  Completer<void>? gate;
  @override
  List<Map<String, Object?>> load() => [...tasks];
  @override
  void save(List<Map<String, Object?>> t) => tasks = [...t];
  @override
  Future<UploadSource?> reopen(Map<String, Object?> f) async {
    await gate?.future;
    final name = f['name']! as String;
    return there.contains(name) ? file(name) : null;
  }
}

class Live extends DemoStore implements LiveStore {
  Live() : super(seed: false);
  final _changed = StreamController<Set<String>>.broadcast();
  int syncs = 0;
  bool offline = false;
  @override
  Stream<Set<String>> get changed => _changed.stream;
  @override
  Future<void> sync() async {
    syncs++;
    if (offline) throw ClientException('mất mạng');
  }
}

class Flaky extends DemoStore {
  Flaky() : super(seed: false);
  final broken = <String>{};
  @override
  Future<Item> addNote(String channelId, String text,
      {String? replyTo, DateTime? createdAt, String? importId, bool pinned = false}) {
    if (broken.contains(text)) throw ClientException('mất mạng');
    return super.addNote(channelId, text,
        replyTo: replyTo, createdAt: createdAt, importId: importId, pinned: pinned);
  }

  @override
  Future<Item> upload(String channelId, UploadSource source,
      {String caption = '', String? replyTo, String? albumId, DateTime? createdAt,
      String? importId, bool pinned = false, void Function(int)? onProgress,
      bool Function()? isCancelled}) {
    if (broken.contains(source.name)) throw ClientException('mất mạng');
    return super.upload(channelId, source, caption: caption, replyTo: replyTo,
        albumId: albumId, createdAt: createdAt, importId: importId,
        pinned: pinned, onProgress: onProgress, isCancelled: isCancelled);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Flaky store;
  late Channel a;
  Future<void> settle([int ms = 60]) =>
      Future<void>.delayed(Duration(milliseconds: ms));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.load();
    store = Flaky();
    a = await store.createChannel('Kênh A', '📁');
    Uploads.firstPause = const Duration(milliseconds: 10);
  });

  Uploads uploads(Outbox? box, {void Function(UploadSource)? onDiscard}) {
    final u = Uploads(store, onDone: (_) {}, onError: (_) {}, outbox: box,
        onDiscard: onDiscard == null ? null : (s) async => onDiscard(s));
    addTearDown(u.dispose);
    return u;
  }

  Future<List<String>> texts() async =>
      [for (final i in (await store.items(channelId: a.id)).items) i.text];

  group('hàng chờ gửi', () {
    test('E2: gửi trong lúc đang khôi phục không làm mất tin cũ', () async {
      final box = Box([saved('1', a.id, text: 'cũ', name: 'x.pdf')])
        ..there.add('x.pdf')
        ..gate = Completer();
      final u = uploads(box);
      u.addNote(a.id, 'mới');
      expect(box.tasks.map((t) => t['text']), ['cũ', 'mới']);
      await settle();
      expect(box.tasks.map((t) => t['text']), ['cũ']);
      box.gate!.complete();
      await settle();
      expect((await texts()).toSet(), {'cũ', 'mới'});
      expect(box.tasks, isEmpty);
    });

    test('E3: một mục hỏng không chặn các mục khác', () async {
      final box = Box([
        saved('1', a.id, text: 'một'),
        {'id': 7, 'channel': null},
        saved('3', a.id, text: 'ba')..['at'] = 'sai kiểu',
        saved('4', a.id, text: 'bốn'),
      ]);
      uploads(box);
      await settle();
      expect((await texts()).toSet(), {'một', 'bốn'});
      expect(box.tasks, isEmpty);
    });

    test('E3: kho lưu hỏng thì coi như trống, mục lành vẫn đọc được', () {
      const box = DeviceOutbox();
      for (final bad in ['{"a":1}', 'không phải json', '5']) {
        Prefs.instance.outbox = bad;
        expect(box.load(), isEmpty);
      }
      Prefs.instance.outbox = '[1,{"id":"x"}]';
      expect(box.load(), [{'id': 'x'}]);
    });

    test('E4: mất tệp thì báo lỗi, giữ chú thích, tệp về lại thì gửi được', () async {
      final box = Box([saved('1', a.id, text: 'chú thích dài', name: 'x.pdf')]);
      final u = uploads(box);
      await settle();
      final task = u.forChannel(a.id).single;
      expect('${task.error}', contains('không còn'));
      expect(task.text, 'chú thích dài');
      expect(task.source!.name, 'x.pdf');
      expect((box.tasks.single['file']! as Map)['path'], '/x/x.pdf');
      box.there.add('x.pdf');
      u.retry(task);
      await settle();
      expect(await texts(), ['chú thích dài']);
      expect(u.hasPending, isFalse);
    });

    test('E5: hủy khi đang chờ mạng thì tin sau đi ngay, tệp tạm được dọn', () async {
      Uploads.firstPause = const Duration(seconds: 20);
      final gone = <String>[];
      final u = uploads(null, onDiscard: (s) => gone.add(s.name));
      store.broken.addAll(['kẹt', 'x.pdf']);
      u
        ..addNote(a.id, 'kẹt')
        ..addNote(a.id, 'sau')
        ..add(a.id, [file('x.pdf')], '')
        ..add(a.id, [file('y.pdf')], '');
      await settle();
      expect(await texts(), isEmpty);
      for (final t in u.forChannel(a.id).where((t) => t.waiting).toList()) {
        u.cancel(t);
      }
      await settle();
      expect(u.hasPending, isFalse);
      expect((await store.items(channelId: a.id)).items, hasLength(2));
      expect(gone.toSet(), {'x.pdf', 'y.pdf'});
    });
  });

  test('E6: có thêm ảnh thu nhỏ là khác, đổi địa chỉ thì không', () {
    Item item(String? thumb) => Item(id: '1', channelId: 'c', kind: ItemKind.photo,
        name: 'a', text: '', createdAt: DateTime(2026), mimeType: 'image/png',
        size: 1, thumbnailUrl: thumb);
    expect(item(null).sameAs(item('u')), isFalse);
    expect(item('u').sameAs(item('v')), isTrue);
  });

  group('dạng sóng', () {
    test('ghi rồi đọc lại; vừa giới hạn của Drive', () async {
      final wave = encodeWaveform([for (var i = 0; i < 900; i++) i.isEven ? -60.0 : -60 + i / 15])!;
      expect(wave.length, waveBars);
      final bars = decodeWaveform(wave);
      expect(bars.last, 1);
      expect(bars.first, lessThan(.1));
      expect(encodeWaveform([]), isNull);
      expect(encodeWaveform([double.negativeInfinity, -160, double.nan]), isNotNull);
      expect(decodeWaveform(encodeWaveform(List.filled(50, -90))), everyElement(lessThan(.1)));
      expect(decodeWaveform(null), isEmpty);
      final item = await store.upload(a.id, UploadSource(name: 'v', size: 1,
          mimeType: 'audio/mp4', kind: ItemKind.voice, waveform: wave,
          open: () => Stream.value(Uint8List(1))));
      expect(Item.fromJson(item.toJson()).waveform, wave);
      expect((await store.setPinned(item, true)).waveform, wave);
    });
  });

  test('album: kín bề rộng, không đè nhau, đúng số ô', () {
    const shapes = [.4, .7, 1.0, 1.5, 2.6];
    for (var n = 1; n <= 10; n++) {
      for (var seed = 0; seed < 40; seed++) {
        final ratios = [for (var i = 0; i < n; i++) shapes[(seed * 7 + i * (seed % 4 + 1)) % 5]];
        final boxes = albumLayout(ratios, 320);
        final why = '$ratios → $boxes';
        expect(boxes, hasLength(n), reason: why);
        expect(boxes.map((b) => b.right).reduce((x, y) => x > y ? x : y),
            closeTo(320, .5), reason: why);
        for (final (i, b) in boxes.indexed) {
          expect(b.width > 20 && b.height > 20, isTrue, reason: why);
          expect(b.left >= 0 && b.top >= 0 && b.right <= 320.5, isTrue, reason: why);
          for (final other in boxes.skip(i + 1)) {
            expect(b.deflate(.1).overlaps(other), isFalse, reason: why);
          }
        }
      }
    }
  });

  Future<void> open(WidgetTester tester, NoteStore store,
      {bool enter = true, Size size = const Size(390, 900)}) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1
      // Ngưỡng nhận kéo của Android thật, nhỏ hơn mặc định của Flutter.
      ..gestureSettings = const GestureSettings(physicalTouchSlop: 8);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(SuperNoteApp(home: HomePage(store: store,
        account: 'chu@gmail.com', onExpired: () {}, onSignOut: () async {})));
    await tester.pumpAndSettle();
    if (!enter) return;
    await tester.tap(find.text('Kênh A'));
    await tester.pumpAndSettle();
  }

  Finder rich(String t) => find.textContaining(t, findRichText: true);

  testWidgets('E1: kéo xuống để làm mới thì hỏi Drive; mất mạng thì báo', (tester) async {
    final live = Live();
    await live.createChannel('Kênh A', '📁');
    await open(tester, live, enter: false);
    final before = live.syncs;
    await tester.fling(find.text('Kênh A'), const Offset(0, 400), 1200);
    await tester.pumpAndSettle();
    expect(live.syncs, before + 1);
    live.offline = true;
    await tester.fling(find.text('Kênh A'), const Offset(0, 400), 1200);
    await tester.pumpAndSettle();
    expect(find.textContaining('Chưa cập nhật được'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('T1: mở chat thì trượt vào; nút quay lại bỏ chọn trước, rồi mới ra', (tester) async {
    await store.addNote(a.id, 'xin chào');
    await open(tester, store, enter: false);
    await tester.tap(find.text('Kênh A'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final bar = find.byTooltip('Ghi âm');
    final moving = tester.getTopLeft(bar).dx;
    await tester.pumpAndSettle();
    expect(moving, greaterThan(tester.getTopLeft(bar).dx + 20));

    await tester.longPress(rich('xin chào'));
    await tester.pumpAndSettle();
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      await tester.tap(find.text('Chọn'));
      await tester.pumpAndSettle();
    }
    expect(find.text('Đã chọn 1'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Đã chọn 1'), findsNothing);
    expect(bar, findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    expect(find.text('Kênh A'), findsOneWidget);

    // Vuốt từ mép trái cũng ra, và mở lại được.
    await tester.tap(find.text('Kênh A'));
    await tester.pumpAndSettle();
    await tester.timedDragFrom(Offset(2, tester.getCenter(rich('xin chào')).dy),
        const Offset(300, 0), const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    await tester.tap(find.text('Kênh A'));
    await tester.pumpAndSettle();
    expect(bar, findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('T4: tin có trích dẫn, giờ nằm ở góc phải dưới', (tester) async {
    final root = await store.addNote(a.id, 'một tin gốc khá là dài để trích dẫn rộng ra');
    await store.addNote(a.id, 'ừ', replyTo: root.id, createdAt: DateTime(2026, 5, 5, 9, 41));
    await open(tester, store);
    void check() {
      final time = tester.getRect(find.text('09:41').last);
      final quote = tester.getRect(find.byType(QuoteStrip));
      expect(time.right, greaterThanOrEqualTo(quote.right - 22));
      expect(time.top, greaterThan(quote.bottom));
    }

    check();
    await tester.longPress(rich('ừ').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('⭐').last);
    await tester.pumpAndSettle();
    check();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('T6: cuộn thì hiện ngày, ngừng cuộn thì ẩn', (tester) async {
    for (var i = 0; i < 40; i++) {
      await store.addNote(a.id, 'dòng $i', createdAt: DateTime(2026, 3, 1 + i ~/ 20, 8, i));
    }
    await open(tester, store);
    final day = find.byKey(const ValueKey('ngày nổi'));
    expect(day, findsNothing);
    await tester.drag(rich('dòng 35'), const Offset(0, 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(day, findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(day, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('T8: chạm đúp thả tim; kéo trái 50 thì trả lời, kéo ít thì không', (tester) async {
    final note = await store.addNote(a.id, 'ghi chú này');
    final felt = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') felt.add(call.arguments);
      return null;
    });
    await open(tester, store);
    await tester.tap(rich('ghi chú này'));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(rich('ghi chú này'));
    await tester.pumpAndSettle();
    expect((await store.item(note.id))!.tags, {ItemBubble.quickReaction});
    expect(felt, isNotEmpty);

    await tester.timedDrag(rich('ghi chú này'), const Offset(-40, 0), const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Bỏ trả lời'), findsNothing);
    await tester.timedDrag(rich('ghi chú này'), const Offset(-90, 0), const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Bỏ trả lời'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('iPhone: giữ thì mở menu, chạm thì không', (tester) async {
    await store.addNote(a.id, 'ghi chú này');
    await open(tester, store);
    await tester.tap(rich('ghi chú này'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('Trả lời'), findsNothing);
    await tester.longPress(rich('ghi chú này'));
    await tester.pumpAndSettle();
    expect(find.text('Trả lời'), findsOneWidget);
    expect(find.text('Chọn'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  group('T7: giữ để ghi âm', () {
    late List<String> calls;
    const channel = MethodChannel('com.llfbandit.record/messages');
    void mock(WidgetTester tester) {
      calls = [];
      tester.binding.defaultBinaryMessenger
        ..setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'create') {
            final id = (call.arguments as Map)['recorderId'];
            tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
                MethodChannel('com.llfbandit.record/events/$id'), (_) async => null);
          }
          return switch (call.method) {
            'hasPermission' || 'isEncoderSupported' => true,
            'isRecording' => true,
            'getAmplitude' => {'current': -20.0, 'max': -10.0},
            _ => null,
          };
        })
        ..setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => '.');
    }

    Future<TestGesture> hold(WidgetTester tester) async {
      final finger = await tester.startGesture(tester.getCenter(find.byTooltip('Ghi âm')));
      await tester.pump(const Duration(milliseconds: 200));
      for (var i = 0; i < 6; i++) {
        // Tìm thư mục tạm là việc thật của máy, không theo đồng hồ giả.
        await tester.runAsync(() => settle(15));
        await tester.pump(const Duration(milliseconds: 20));
      }
      return finger;
    }

    testWidgets('chạm nhanh chỉ nhắc; kéo trái hủy; kéo lên khóa', (tester) async {
      mock(tester);
      await open(tester, store);
      await tester.tap(find.byTooltip('Ghi âm'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('Giữ nút micro'), findsOneWidget);
      expect(calls, isNot(contains('start')));

      var finger = await hold(tester);
      expect(calls, contains('start'));
      expect(find.text('Vuốt để hủy'), findsOneWidget);
      await finger.moveBy(const Offset(-120, 0));
      await tester.pump(const Duration(milliseconds: 300));
      expect(calls, contains('cancel'));
      expect(find.text('Vuốt để hủy'), findsNothing);
      await finger.up();
      await tester.pump(const Duration(milliseconds: 300));

      calls.clear();
      finger = await hold(tester);
      await finger.moveBy(const Offset(0, -80));
      await tester.pump(const Duration(milliseconds: 300));
      await finger.up();
      await tester.pump(const Duration(milliseconds: 300));
      expect(calls, isNot(contains('cancel')));
      expect(calls, contains('start'));
      expect(find.text('Hủy'), findsOneWidget);
      expect(find.byTooltip('Gửi ghi âm'), findsOneWidget);
      await tester.tap(find.text('Hủy'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(calls, contains('cancel'));

      // Hệ thống giành mất cú chạm: vẫn ghi, chờ người dùng chọn.
      calls.clear();
      finger = await hold(tester);
      await finger.cancel();
      await tester.pump(const Duration(milliseconds: 300));
      expect(calls.toSet().intersection({'stop', 'cancel'}), isEmpty);
      await tester.tap(find.text('Hủy'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(calls, contains('cancel'));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });
  });

  testWidgets('vuốt dòng kênh để lưu trữ, hoàn tác được; có thư mục thì vuốt đổi thư mục', (tester) async {
    await store.createChannel('Kênh B', '📁');
    await open(tester, store, enter: false);
    await tester.timedDrag(find.text('Kênh A'), const Offset(-250, 0), const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('Đã lưu trữ kênh'), findsOneWidget);
    expect((await store.channels()).firstWhere((c) => c.id == a.id).archived, isTrue);
    await tester.tap(find.text('Hoàn tác'));
    await tester.pumpAndSettle();
    expect((await store.channels()).firstWhere((c) => c.id == a.id).archived, isFalse);
    await tester.pumpWidget(const SizedBox());

    await store.updateChannel(a.copyWith(folders: {'Riêng'}));
    await open(tester, store, enter: false);
    expect(find.text('Kênh B'), findsOneWidget);
    await tester.timedDrag(find.text('Kênh B'), const Offset(-300, 0), const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.text('Kênh B'), findsNothing);
    expect(find.text('Kênh A'), findsOneWidget);
    await tester.tap(find.text('Tất cả'));
    await tester.pumpAndSettle();
    expect(find.text('Kênh B'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('kích thước dòng, ô tìm theo từng bản Telegram', (tester) async {
    await open(tester, store, enter: false);
    final (row, avatar, text, search) = switch (defaultTargetPlatform) {
      TargetPlatform.android => (70.0, 52.0, 76.0, 48.0),
      TargetPlatform.iOS => (76.0, 60.0, 84.0, 48.0),
      _ => (62.0, 46.0, 68.0, 35.0),
    };
    final name = find.text('Kênh A');
    final tile = find.ancestor(of: name, matching: find.byType(InkWell)).first;
    expect(tester.getSize(tile).height, row);
    expect(tester.getTopLeft(name).dx, text);
    expect(tester.getSize(find.byType(ChannelAvatar)).width, avatar);
    expect(tester.getSize(find.byType(TextField)).height, search);
    await tester.pumpWidget(const SizedBox());
  }, variant: const TargetPlatformVariant(
      {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.windows}));
}
