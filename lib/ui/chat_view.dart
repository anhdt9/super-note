import 'dart:async';
import 'dart:math';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../auth/google_auth.dart';
import '../data/feed.dart';
import '../data/models.dart';
import '../data/note_store.dart';
import '../data/uploads.dart';
import '../platform/file_actions.dart';
import '../platform/sources.dart';
import '../prefs.dart';
import 'app_icons.dart';
import 'composer.dart';
import 'dialogs.dart';
import 'home_page.dart';
import 'item_actions.dart';
import 'item_bubble.dart';
import 'channel_info.dart';
import 'telegram_theme.dart';
import 'tg_effects.dart';
import 'tg_metrics.dart';
import 'tg_motion.dart';
import 'tg_widgets.dart';

/// Gom các mục liền nhau cùng album; trong nhóm cũ trước, giữa các nhóm mới trước.
List<List<Item>> groupAlbums(List<Item> newestFirst) {
  final groups = <List<Item>>[];
  for (final item in newestFirst) {
    final last = groups.lastOrNull;
    if (last != null &&
        item.albumId != null &&
        last.first.albumId == item.albumId &&
        last.length < 10) {
      last.insert(0, item);
    } else {
      groups.add([item]);
    }
  }
  return groups;
}

class ChatView extends StatefulWidget {
  const ChatView({
    super.key,
    required this.channel,
    required this.store,
    required this.uploads,
    required this.uploaded,
    required this.actions,
    required this.onChannelMenu,
    required this.onActivity,
    required this.onOpenItem,
    this.jumpTo,
    this.onBack,
    this.parent,
    this.onEdit,
  });

  /// Kênh cha, nếu đây là một chủ đề.
  final Channel? parent;
  final VoidCallback? onEdit;

  final Channel channel;
  final NoteStore store;
  final Uploads uploads;
  final Stream<Item> uploaded;
  final ItemActions actions;
  final void Function(Offset) onChannelMenu;

  /// Có mục mới trong kênh, để cập nhật dòng xem trước ở danh sách.
  final void Function(Item) onActivity;

  /// Mở mục nằm ở kênh khác (tin gốc của trích dẫn đã được chuyển đi).
  final void Function(Item) onOpenItem;

  /// Mục cần cuộn tới ngay khi mở (từ kết quả tìm kiếm).
  final Item? jumpTo;
  final VoidCallback? onBack;

  @override
  State<ChatView> createState() => ChatViewState();
}

class ChatViewState extends State<ChatView> {
  late Feed _feed;
  String? _tag;
  final _knownTags = <String>{};
  final _scroll = ItemScrollController();
  final _positions = ItemPositionsListener.create();
  final _showDown = ValueNotifier(false);

  /// Ngày của tin trên cùng, chỉ hiện trong lúc cuộn.
  final _floatingDay = ValueNotifier<String?>(null);
  Timer? _dayTimer;

  /// Danh sách đã gom album và chỉ mục của nó, chỉ tính lại khi danh sách đổi.
  List<Item>? _indexed;
  List<List<Item>> _groupsMemo = const [];
  final _byId = <String, Item>{}, _placeOf = <String, int>{};

  /// Dòng đã dựng, kèm mọi thứ quyết định nó trông ra sao. Không có gì đổi thì
  /// trả lại đúng widget cũ, Flutter sẽ bỏ qua cả dòng.
  final _rows = <String, (Object, List<Item>, Widget)>{};

  /// Những gì đang vẽ, để đổi vị trí cuộn ra đúng tin.
  List<List<Item>> _shown = const [];
  int _shownTasks = 0;
  double _covered = 0, _viewHeight = 0;
  late final StreamSubscription<Item> _uploadedSub;
  Timer? _poll;
  StreamSubscription<Set<String>>? _live;
  late final AppLifecycleListener _lifecycle;

  /// Tin vừa tới, theo mã của dòng chứa nó.
  final _arrivals = <String, Arrival>{};
  Arrival? _sending;

  /// Tin do máy này gửi: dòng đang chờ đã nằm sẵn ở đó, khỏi chạy lần nữa.
  final _mine = <String>{};
  final _snapshots = Snapshots();

  /// Khoảng trống sau tin đã xóa, nằm dưới tin cũ hơn kề nó.
  final _gaps = <String, ({double height, Key key})>{};
  final _dust = ValueNotifier<List<Widget>>(const []);
  final _stage = GlobalKey(), _field = GlobalKey();

  /// Số lần đã gửi; hình nền đổi chỗ các mảng màu theo số này.
  int _turn = 0;

  /// Các tin vừa bấm trích dẫn để đi; nút xuống đưa về lại đó trước.
  final _back = <String>[];

  /// Đang rê tay chọn cả loạt: tin bắt đầu và những tin đã chọn từ trước.
  ({String from, Set<String> base})? _sweep;

  /// Đang tìm lại chỗ đọc dở; giấu danh sách cho khỏi nháy.
  bool _restoring = false;

  Item? _replyTo;
  final _selected = <String>{};
  List<Item> _pinned = const [];
  int _pinnedIndex = 0;
  String? _highlight;
  Timer? _highlightTimer;
  bool _jumping = false, _dragging = false;
  bool _cancelJump = false;

  /// Tin gốc của các trích dẫn nằm ngoài phần đã tải; giữ lại qua các lần làm
  /// mới để trích dẫn không nhấp nháy.
  final _quotes = <String, Item?>{};
  final _asking = <String, Future<Item?>>{};

  bool _searching = false;
  final _search = TextEditingController();
  Timer? _debounce;
  Feed? _results;

  @override
  void initState() {
    super.initState();
    _openFeed();
    _positions.itemPositions.addListener(_onScroll);
    _uploadedSub = widget.uploaded.listen((item) {
      _mine.add(item.id);
      // Gửi xong khi chữ còn đang bay: bay tiếp, không nhảy.
      if (_sending case final sending? when sending.running) {
        _arrivals[item.id] = sending;
      }
      _feed.insert(item);
    });
    _lifecycle =
        AppLifecycleListener(onResume: _refresh, onInactive: _savePlace);
    // Thấy thay đổi từ thiết bị khác mà không cần kéo để làm mới.
    if (widget.store case final LiveStore live) {
      _live = live.changed.listen((ids) {
        if (ids.any(_quotes.containsKey)) {
          setState(() => _quotes.removeWhere((id, _) => ids.contains(id)));
        }
        _refresh();
      });
    } else {
      _poll = Timer.periodic(const Duration(seconds: 30), (_) {
        final state = WidgetsBinding.instance.lifecycleState;
        if (state == null || state == AppLifecycleState.resumed) _refresh();
      });
    }
    _loadPinned();
    final target = widget.jumpTo;
    if (target != null) {
      jumpTo(target.id);
    } else {
      _restorePlace();
    }
  }

  List<List<Item>> get _groups {
    final items = _feed.items;
    if (identical(items, _indexed)) return _groupsMemo;
    _indexed = items;
    _byId.clear();
    _placeOf.clear();
    for (final item in items) {
      _byId[item.id] = item;
    }
    _groupsMemo = groupAlbums(items);
    for (final (n, group) in _groupsMemo.indexed) {
      _placeOf[group.first.id] = n;
    }
    _rows.removeWhere((id, _) => !_placeOf.containsKey(id));
    return _groupsMemo;
  }

  void _savePlace() {
    // Chưa tìm xong chỗ cũ thì đừng ghi đè lên nó.
    if (_restoring || _tag != null) return;
    final first = _positions.itemPositions.value
        .where((p) => p.itemTrailingEdge > 0)
        .fold<ItemPosition?>(
            null, (a, b) => a == null || b.index < a.index ? b : a);
    final i = first == null ? -1 : first.index - _shownTasks;
    final item = _showDown.value && i >= 0 && i < _shown.length
        ? _shown[i].first
        : null;
    Prefs.instance.setPlace(
        widget.channel.id,
        item == null
            ? ''
            : '${item.id}|${first!.itemLeadingEdge.toStringAsFixed(4)}'
                '|${item.createdAt.microsecondsSinceEpoch}');
  }

  /// Mở lại kênh thì về đúng chỗ đang đọc dở, như Telegram.
  Future<void> _restorePlace() async {
    final saved = Prefs.instance.place(widget.channel.id).split('|');
    if (saved.length != 3) return;
    final id = saved[0], edge = double.tryParse(saved[1]);
    final at = int.tryParse(saved[2]);
    if (edge == null || at == null) return;
    _restoring = true;
    // Mạng chậm thì thôi, mở ở cuối kênh.
    var late = false;
    final limit = Timer(const Duration(seconds: 2), () {
      late = true;
      if (mounted) setState(() => _restoring = false);
    });
    final feed = _feed;
    bool here() => feed.items.any((i) => i.id == id);
    await feed.loadUntil(
        () =>
            here() ||
            feed.items.isNotEmpty &&
                feed.items.last.createdAt.microsecondsSinceEpoch < at,
        cancelled: () => late || !mounted);
    limit.cancel();
    if (late || !mounted) return;
    setState(() => _restoring = false);
    if (!here() || feed != _feed) return;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !_scroll.isAttached) return;
    final index = _groups.indexWhere((g) => g.any((i) => i.id == id));
    if (index >= 0) {
      _scroll.jumpTo(index: _tasks.length + index, alignment: edge);
    }
  }

  @override
  void dispose() {
    _savePlace();
    _lifecycle.dispose();
    _poll?.cancel();
    _live?.cancel();
    _cancelJump = true;
    _highlightTimer?.cancel();
    _debounce?.cancel();
    _uploadedSub.cancel();
    _positions.itemPositions.removeListener(_onScroll);
    _feed.dispose();
    _results?.dispose();
    _search.dispose();
    _showDown.dispose();
    _dayTimer?.cancel();
    _floatingDay.dispose();
    _dust.dispose();
    super.dispose();
  }

  void _openFeed() {
    final feed = Feed(widget.store, channelId: widget.channel.id, tag: _tag);
    _feed = feed;
    feed.addListener(() {
      if (feed.error is SignInRequired) {
        // Tránh gọi setState của màn hình cha giữa lúc đang build.
        scheduleMicrotask(widget.actions.onExpired);
      }
      if (feed.items.isNotEmpty && feed.tag == null) {
        final newest = feed.items.first;
        scheduleMicrotask(() {
          if (mounted) widget.onActivity(newest);
        });
      }
    });
    var items = const <Item>[];
    feed.addListener(() {
      if (identical(items, feed.items)) return;
      final before = items;
      items = feed.items;
      if (before.isNotEmpty && feed == _feed && mounted) {
        _animate(before, items);
      }
    });
    feed.loadMore();
  }

  /// So danh sách trước và sau để biết tin nào vừa tới, tin nào vừa mất.
  void _animate(List<Item> before, List<Item> after) {
    final known = {for (final i in before) i.id};
    final left = {for (final i in after) i.id};
    final oldest = before.last.createdAt;
    final fresh = [
      for (final i in after)
        if (!known.contains(i.id) &&
            !_mine.contains(i.id) &&
            !i.createdAt.isBefore(oldest))
          i.id
    ];
    // Về cả loạt sau một lúc mất mạng thì hiện luôn.
    if (fresh.length <= 10) {
      for (final id in fresh) {
        _arrivals[id] = Arrival();
      }
    }
    final gone = known.difference(left);
    if (gone.isEmpty || gone.length > 20) return;
    final groups = groupAlbums(before);
    final clouds = <Widget>[];
    for (final (n, group) in groups.indexed) {
      if (!group.every((i) => gone.contains(i.id))) continue;
      final id = group.first.id;
      final height = _snapshots.heightOf(id);
      if (height == null) continue;
      if (_cloud(id) case final cloud?) clouds.add(cloud);
      final older = groups
          .skip(n + 1)
          .where((g) => !g.every((i) => gone.contains(i.id)))
          .firstOrNull;
      if (older == null) continue;
      final at = older.firstWhere((i) => left.contains(i.id)).id;
      final key = UniqueKey();
      _gaps[at] = (height: height + (_gaps[at]?.height ?? 0), key: key);
      Timer(Motion.move, () {
        if (_gaps[at]?.key == key) _gaps.remove(at);
      });
    }
    if (clouds.isNotEmpty) _dust.value = [..._dust.value, ...clouds];
  }

  Widget? _cloud(String id) {
    final stage = _stage.currentContext?.findRenderObject();
    if (stage is! RenderBox) return null;
    final shot = _snapshots.take(id);
    if (shot == null) return null;
    final key = UniqueKey();
    return Positioned.fill(
      key: key,
      child: Dust(
          image: shot.image,
          rect: stage.globalToLocal(shot.rect.topLeft) & shot.rect.size,
          onDone: () => _dust.value = [
                for (final d in _dust.value)
                  if (d.key != key) d
              ]),
    );
  }

  /// Chạy [add] và cho các tin nó tạo ra trồi lên từ dưới.
  void _arriving(VoidCallback add, {Rect? from}) {
    final before = {for (final t in _tasks) t.id};
    final arrival = _sending = Arrival(from: from);
    setState(() => _turn++);
    add();
    for (final t in _tasks) {
      if (!before.contains(t.id)) _arrivals[t.id] = arrival;
    }
  }

  void _refresh() {
    _feed.refresh();
    _loadPinned();
  }

  Future<void> _loadPinned() async {
    try {
      final page = await widget.store
          .items(channelId: widget.channel.id, pinnedOnly: true);
      if (!mounted) return;
      if (_pinned.length == page.items.length &&
          [for (final (n, i) in page.items.indexed) i.sameAs(_pinned[n])]
              .every((same) => same)) {
        return;
      }
      setState(() {
        _pinned = page.items;
        if (_pinnedIndex >= _pinned.length) _pinnedIndex = 0;
      });
    } on SignInRequired {
      widget.actions.onExpired();
    } catch (_) {
      // Thanh ghim chỉ là phụ; lần làm mới sau sẽ thử lại.
    }
  }

  void _onScroll() {
    final positions = _positions.itemPositions.value;
    if (positions.isEmpty) return;
    final indexes = positions.map((p) => p.index);
    final last = indexes.reduce((a, b) => a > b ? a : b);
    final first = indexes.reduce((a, b) => a < b ? a : b);
    _showDown.value = first > 2;
    if (first == 0 && !_jumping) _back.clear();
    // Nhảy xa: vị trí mới chỉ có sau khi danh sách dàn xong.
    if (_dayTimer?.isActive ?? false) _updateDay();
    final total = _tasks.length + _groups.length;
    if (last >= total - 5 && _feed.hasMore && _feed.error == null) {
      _feed.loadMore();
    }
  }

  /// Cuộn tới đâu thì báo ngày ở đó, ngừng cuộn một lúc thì ẩn.
  bool _showDay(ScrollNotification scroll) {
    if (scroll is! ScrollUpdateNotification || scroll.depth != 0) return false;
    _viewHeight = scroll.metrics.viewportDimension;
    _dayTimer?.cancel();
    _dayTimer = Timer(
        const Duration(milliseconds: 1200), () => _floatingDay.value = null);
    _updateDay();
    return false;
  }

  void _updateDay() {
    final height = _viewHeight;
    if (height <= 0) return;
    // Danh sách đảo ngược: mép tính từ dưới lên. Bỏ phần nằm sau thanh trên.
    final limit = 1 - _covered / height;
    ItemPosition? top;
    for (final p in _positions.itemPositions.value) {
      if (p.itemLeadingEdge < limit && (top == null || p.index > top.index)) {
        top = p;
      }
    }
    final i = top == null ? -1 : top.index - _shownTasks;
    String? day;
    if (i >= 0 && i < _shown.length) {
      final at = _shown[i].first.createdAt;
      final first = i == _shown.length - 1 ||
          formatDay(_shown[i + 1].first.createdAt) != formatDay(at);
      // Nhãn ngày của chính nhóm này đang nằm ngay đó thì khỏi hiện hai lần.
      if (!(first && top!.itemTrailingEdge <= limit + 12 / height)) {
        day = formatDayLong(at);
      }
    }
    _floatingDay.value = day;
  }

  List<UploadTask> get _tasks =>
      widget.uploads.forChannel(widget.channel.id);

  void _filterTag(String? tag) {
    final old = _feed;
    setState(() {
      _tag = tag;
      _openFeed();
    });
    old.dispose();
  }

  Future<void> jumpTo(String id, {String? from}) async {
    if (from != null) _back.add(from);
    bool here() => _feed.items.any((i) => i.id == id);
    DateTime? at;
    if (!here()) {
      // Hỏi trước xem tin nằm ở đâu, khỏi tải hết lịch sử rồi mới biết không có.
      Item? target;
      final ok = await widget.actions
          .guard(context, () async => target = await widget.store.item(id));
      if (!ok || !mounted) return;
      final found = target;
      if (found == null) {
        return showMessage(context, 'Mục này đã bị xóa');
      }
      if (found.channelId != widget.channel.id) {
        return widget.onOpenItem(found);
      }
      at = found.createdAt;
    }
    await _jump(
        () =>
            here() ||
            at != null &&
                _feed.items.isNotEmpty &&
                _feed.items.last.createdAt.isBefore(at),
        () => id,
        'Mục này không còn trong kênh');
  }

  Future<void> _jump(bool Function() loaded, String? Function() target,
      String missing) async {
    if (_jumping) return;
    setState(() {
      _jumping = true;
      _cancelJump = false;
      _closeSearch();
    });
    if (_tag != null) _filterTag(null);
    final feed = _feed;
    await feed.loadUntil(loaded, cancelled: () => _cancelJump);
    if (!mounted) return;
    setState(() => _jumping = false);
    if (_cancelJump) return;
    // Chờ danh sách dựng xong rồi mới cuộn.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || feed != _feed) return;
    final id = target();
    final index = id == null
        ? -1
        : _groups.indexWhere((g) => g.any((i) => i.id == id));
    if (index < 0 || !_scroll.isAttached) {
      showMessage(context, missing);
      return;
    }
    final moving = _glide(_tasks.length + index, .35);
    setState(() => _highlight = id);
    _highlightTimer?.cancel();
    _highlightTimer = Timer(moving + const Duration(seconds: 1), () {
      if (mounted) setState(() => _highlight = null);
    });
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final day = await showDatePicker(
        context: context, firstDate: DateTime(2010), lastDate: now);
    if (day == null || !mounted) return;
    await _jump(
      () =>
          _feed.items.isNotEmpty && _feed.items.last.createdAt.isBefore(day),
      // Mục đầu tiên của ngày đó, hoặc của ngày gần nhất sau đó.
      () => _feed.items
          .where((i) => !i.createdAt.isBefore(day))
          .lastOrNull
          ?.id,
      'Không có gì từ ngày này trở đi',
    );
  }

  FutureOr<Item?> _resolve(String id) {
    _groups;
    final local = _byId[id];
    if (local != null) return local;
    if (_quotes.containsKey(id)) return _quotes[id];
    return _asking[id] ??= widget.store
        .item(id)
        .then((item) => _quotes[id] = item)
        .whenComplete(() {
      _asking.remove(id);
    });
  }

  void _toggleSelect(Item item) => setState(() =>
      _selected.contains(item.id)
          ? _selected.remove(item.id)
          : _selected.add(item.id));

  List<Item> get _selectedItems =>
      _feed.items.where((i) => _selected.contains(i.id)).toList();

  Future<void> _onSelected(
      Future<bool> Function(BuildContext, List<Item>, Feed) action) async {
    final items = _selectedItems;
    if (items.isEmpty) return;
    final all = await action(context, items, _feed);
    if (!mounted) return;
    // Làm được một phần thì vẫn chọn những mục còn lại để thử tiếp.
    final left = {for (final i in _feed.items) i.id};
    setState(() => all ? _selected.clear() : _selected.retainAll(left));
    _loadPinned();
  }

  void _setReply(Item? item) => setState(() => _replyTo = item);

  void send(String text) {
    final field = _field.currentContext?.findRenderObject();
    // Máy tính chỉ đẩy danh sách lên; điện thoại cho chữ bay từ ô nhập.
    final from = isMobile && field is RenderBox && !_showDown.value
        ? field.localToGlobal(Offset.zero) & field.size
        : null;
    _arriving(
        () => widget.uploads
            .addNote(widget.channel.id, text, replyTo: _replyTo?.id),
        from: from);
    _setReply(null);
    _toBottom();
  }

  Future<void> _cancelUpload(UploadTask task) async {
    widget.uploads.cancel(task);
    if (task.text.isEmpty || task.source != null && task.error == null) return;
    await Clipboard.setData(ClipboardData(text: task.text));
    if (mounted) showMessage(context, 'Đã hủy, nội dung đã được sao chép');
  }

  void _toBottom() => _glide(0, 0);

  /// Vừa theo trích dẫn đi xa thì quay về tin chứa nó, không thì xuống cuối.
  void _down() {
    while (_back.isNotEmpty) {
      final id = _back.removeLast();
      if (_feed.items.any((i) => i.id == id)) {
        jumpTo(id);
        return;
      }
    }
    _toBottom();
  }

  void _hold(Item item) {
    _sweep = (from: item.id, base: {..._selected});
    _toggleSelect(item);
  }

  /// Rê tới đâu chọn tới đó; rê ngược lại thì bỏ chọn.
  void _sweepTo(Offset at) {
    final sweep = _sweep;
    final id = sweep == null ? null : _snapshots.idAt(at);
    if (sweep == null || id == null) return;
    final from =
        _shown.indexWhere((g) => g.any((i) => i.id == sweep.from));
    final to = _shown.indexWhere((g) => g.first.id == id);
    if (from < 0 || to < 0) return;
    final next = {
      ...sweep.base,
      if (from == to)
        sweep.from
      else
        for (var i = min(from, to); i <= max(from, to); i++)
          for (final item in _shown[i]) item.id
    };
    if (next.length == _selected.length && next.containsAll(_selected)) return;
    HapticFeedback.selectionClick();
    setState(() => _selected
      ..clear()
      ..addAll(next));
  }

  void _findTag(String tag) {
    setState(() => _searching = true);
    _search.text = tag;
    _onSearch(tag);
  }

  /// Cuộn tới một dòng: gần thì 300 ms, xa thì 600 ms. Trả về thời lượng.
  Duration _glide(int index, double alignment) {
    if (!_scroll.isAttached) return Duration.zero;
    final seen = _positions.itemPositions.value;
    final there = seen.where((p) => p.index == index).firstOrNull;
    if (there != null && (there.itemLeadingEdge - alignment).abs() < .02) {
      _scroll.jumpTo(index: index, alignment: alignment);
      return Duration.zero;
    }
    final time = Duration(milliseconds: there == null ? 600 : 300);
    unawaited(_scroll.scrollTo(
        index: index,
        alignment: alignment,
        duration: time,
        curve: Motion.quint));
    return time;
  }

  /// [caption] null thì hỏi chú thích trước khi gửi.
  Future<void> attach(Future<List<UploadSource>> Function() pick,
          {String? caption}) =>
      widget.actions.guard(context, () async {
        final sources = await pick();
        if (sources.isEmpty || !mounted) return;
        final text = caption ?? await showSendDialog(context, sources);
        if (text == null) {
          for (final source in sources) {
            unawaited(discardSource(source));
          }
          return;
        }
        if (!mounted) return;
        _upload(sources, text);
      });

  void _upload(List<UploadSource> sources, String caption) {
    _arriving(() => widget.uploads
        .add(widget.channel.id, sources, caption, replyTo: _replyTo?.id));
    _setReply(null);
    _toBottom();
  }

  void _closeSearch() {
    _searching = false;
    _search.clear();
    _debounce?.cancel();
    _results?.dispose();
    _results = null;
  }

  void _onSearch(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted || !_searching) return;
      final query = value.trim();
      setState(() {
        _results?.dispose();
        _results = query.isEmpty
            ? null
            : (Feed(widget.store, channelId: widget.channel.id, query: query)
              ..loadMore());
      });
    });
  }

  /// Khung thông tin ở cột thứ ba; giữ nguyên khi đổi kênh như Telegram.
  static bool _infoOpen = false;
  bool _roomForInfo = false;

  Widget _info({VoidCallback? onClose}) => ChannelInfo(
      key: ValueKey('info-${widget.channel.id}'),
      channel: widget.channel,
      subtitle: widget.parent?.name ?? 'kênh riêng tư',
      store: widget.store,
      actions: widget.actions,
      onShowInChat: (item) => jumpTo(item.id),
      onSearch: () => setState(() => _searching = true),
      onEdit: widget.onEdit,
      onMenu: widget.onChannelMenu,
      onClose: onClose);

  void _openInfo() {
    if (_roomForInfo) {
      setState(() => _infoOpen = !_infoOpen);
      return;
    }
    Navigator.push(
        context, TgPageRoute<void>(builder: (_) => _info()));
  }

  late final _callbacks = BubbleCallbacks(
    open: (item) =>
        widget.actions.open(context, item, siblings: _feed.items),
    menu: (item, position) => widget.actions.showMenuFor(
      context,
      item,
      position,
      _feed,
      onReply: () => _setReply(item),
      onSelect: () => _toggleSelect(item),
      onPinned: _loadPinned,
    ),
    toggleSelect: _toggleSelect,
    toggleTag: (item, tag) =>
        widget.actions.toggleTag(context, item, tag, _feed),
    toggleTask: (item, line) =>
        widget.actions.toggleTaskLine(context, item, line, _feed),
    reply: _setReply,
    jumpTo: jumpTo,
    resolve: _resolve,
    hold: _hold,
    hashtag: _findTag,
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: _selected.isEmpty && !_searching,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          setState(() {
            _selected.clear();
            _closeSearch();
          });
        }
      },
      child: DropTarget(
        enable: !isMobile,
        onDragEntered: (_) => setState(() => _dragging = true),
        onDragExited: (_) => setState(() => _dragging = false),
        onDragDone: (details) {
          setState(() => _dragging = false);
          final files =
              details.files.where((f) => f is! DropItemDirectory).toList();
          if (files.length < details.files.length) {
            showMessage(context, 'Chưa hỗ trợ kéo thả cả thư mục');
          }
          attach(() => toSources(files));
        },
        // Điện thoại không có cột thứ ba; đo ở đây thì bàn phím nhích một nấc là
        // dựng lại cả màn hình.
        child: isMobile ? _chat(scheme) : LayoutBuilder(builder: (context, box) {
          _roomForInfo = box.maxWidth >= 760;
          final chat = _chat(scheme);
          if (!_roomForInfo || !_infoOpen) return chat;
          return Row(children: [
            Expanded(child: chat),
            const VerticalDivider(width: 1),
            SizedBox(
                width: 320,
                child: _info(
                    onClose: () => setState(() => _infoOpen = false))),
          ]);
        }),
      ),
    );
  }

  /// Đáy màn hình dành cho thao tác vuốt của hệ thống, kể cả khi máy ẩn thanh
  /// gợi ý. Nút micro nằm trong đó thì kéo để hủy hay khóa sẽ bị cướp mất.
  double _gestureZone(BuildContext context) {
    if (!isMobile) return 0;
    final view = View.of(context);
    // Bàn phím lên tới đâu thì bớt tới đó, không giật một nấc.
    return max(
        0,
        MediaQuery.systemGestureInsetsOf(context).bottom -
            6 -
            view.viewInsets.bottom / view.devicePixelRatio);
  }

  Widget _chat(ColorScheme scheme) {
    final selecting = _selected.isNotEmpty;
    final bar = selecting
        ? _selectionBar()
        : _searching
            ? _searchBar()
            : _normalBar();
    final top = Column(mainAxisSize: MainAxisSize.min, children: [
      SwapBar(
          child: KeyedSubtree(
              key: ValueKey((selecting, _searching)), child: bar)),
      NowPlayingBar(onOpen: (item) => jumpTo(item.id)),
      Reveal(
          duration: Motion.fade,
          child: _pinned.isNotEmpty && !_searching ? _pinnedBar(scheme) : null),
      _tagBar(),
      if (isMobile && _selected.length == 1) _reactions(),
    ]);
    final content = _results != null
        ? Material(
            color: scheme.surface, child: _searchResults(_results!))
        : _messages();
    final composer = Composer(
      channelId: widget.channel.id,
      fieldKey: _field,
      replyTo: _replyTo,
      onCancelReply: () => _setReply(null),
      onSend: send,
      onAttach: attach,
      onVoice: (source) => _upload([source], ''),
      onError: (text) => showMessage(context, text),
    );
    return Scaffold(
      body: Wallpaper(
        turn: _turn,
        child: Stack(key: _stage, children: [
          _AboveEdge(
            zone: _gestureZone,
            child: Column(children: [
              Expanded(
                child: isMobile && _results == null
                    // Tin cuộn phía sau các thanh nổi.
                    ? Stack(children: [
                        Positioned.fill(child: content),
                        Positioned(top: 0, left: 0, right: 0, child: top),
                      ])
                    : Column(children: [top, Expanded(child: content)]),
              ),
              // Vẫn giữ ô soạn khi đang chọn để không mất chữ đang gõ.
              if (!isMobile)
                composer
              else
                Stack(alignment: Alignment.bottomCenter, children: [
                  IgnorePointer(
                    ignoring: selecting,
                    child: AnimatedOpacity(
                        opacity: selecting ? 0 : 1,
                        duration: Motion.fade,
                        child: composer),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Appear(
                        scale: 1,
                        dy: 16,
                        duration: Motion.fade,
                        child: selecting ? _selectionActions() : null),
                  ),
                ]),
            ]),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: ValueListenableBuilder(
                  valueListenable: _dust,
                  builder: (_, clouds, _) => Stack(children: clouds)),
            ),
          ),
          if (_jumping)
            Align(
              alignment: Alignment.topCenter,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const LinearProgressIndicator(),
                SizedBox(height: isMobile ? 110 : 64),
                Material(
                  elevation: 3,
                  color: scheme.surface,
                  borderRadius: BorderRadius.circular(24),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 2, 6, 2),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Text('Đang tìm tin cũ…'),
                      TextButton(
                          onPressed: () => _cancelJump = true,
                          child: const Text('Hủy')),
                    ]),
                  ),
                ),
              ]),
            ),
          if (_dragging)
            Positioned.fill(
              child: ColoredBox(
                color: scheme.surface.withValues(alpha: .93),
                child: Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(AppIcons.uploadSimple,
                        size: 56, color: scheme.primary),
                    const SizedBox(height: 12),
                    Text('Thả tệp vào đây để gửi',
                        style: Theme.of(context).textTheme.titleLarge),
                  ]),
                ),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _bar(
      {Widget? leading,
      required Widget title,
      VoidCallback? onTitle,
      List<Widget> actions = const []}) {
    final padded = Padding(
        padding: EdgeInsets.only(left: isMobile ? 12 : 0, right: 8),
        child: Align(
            alignment: Alignment.centerLeft, heightFactor: 1, child: title));
    if (isMobile) {
      return SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 6, 6, 4),
          child: Row(spacing: 6, children: [
            if (leading != null) Pill(child: SizedBox(width: 48, child: leading)),
            Expanded(child: Pill(onTap: onTitle, child: padded)),
            if (actions.isNotEmpty)
              Pill(
                  child: Row(
                      mainAxisSize: MainAxisSize.min, children: actions)),
          ]),
        ),
      );
    }
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      shape: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      child: SizedBox(
        height: 54,
        child: Row(children: [
          leading ?? const SizedBox(width: 16),
          Expanded(
              child: InkWell(
                  onTap: onTitle,
                  child: SizedBox(height: 54, child: padded))),
          IconTheme.merge(
              data: IconThemeData(color: scheme.onSurfaceVariant),
              child: Row(children: actions)),
          const SizedBox(width: 6),
        ]),
      ),
    );
  }

  String get _count {
    if (_feed.items.isEmpty) {
      return widget.parent?.name ?? 'kênh riêng tư';
    }
    return '${_feed.items.length}${_feed.hasMore ? '+' : ''} tin nhắn';
  }

  Widget _normalBar() => _bar(
        leading: widget.onBack == null
            ? null
            : BackButton(onPressed: widget.onBack),
        onTitle: _openInfo,
        title: Row(children: [
          if (isMobile) ...[
            ChannelAvatar(widget.channel, size: 36),
            const SizedBox(width: 10),
          ],
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.channel.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: isMobile ? 17 : 14.5,
                        height: 1.25,
                        fontWeight: FontWeight.w600)),
                ListenableBuilder(
                    listenable: _feed,
                    builder: (context, _) => Text(_count,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 13,
                            height: 1.25,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant))),
              ],
            ),
          ),
        ]),
        actions: [
          if (!isMobile) ...[
            IconButton(
                tooltip: 'Tìm trong kênh',
                onPressed: () => setState(() => _searching = true),
                icon: const Icon(AppIcons.magnifyingGlass)),
            IconButton(
                tooltip: 'Thông tin kênh',
                color: _roomForInfo && _infoOpen
                    ? Theme.of(context).colorScheme.primary
                    : null,
                onPressed: _openInfo,
                icon: Transform.flip(
                    flipX: true, child: const Icon(AppIcons.sidebarSimple))),
          ],
          Builder(
            builder: (context) => IconButton(
              tooltip: 'Tùy chọn kênh',
              icon: const Icon(AppIcons.dotsThreeVertical),
              onPressed: () async {
                final box = context.findRenderObject()! as RenderBox;
                final at = box.localToGlobal(box.size.bottomRight(Offset.zero));
                if (!isMobile) return widget.onChannelMenu(at);
                final choice = await showTgMenu(context, at, const [
                  TgMenuEntry('search', AppIcons.magnifyingGlass, 'Tìm trong kênh'),
                  TgMenuEntry('info', AppIcons.info, 'Thông tin kênh'),
                  TgMenuEntry('more', AppIcons.slidersHorizontal, 'Quản lý…'),
                ]);
                if (!mounted) return;
                switch (choice) {
                  case 'search':
                    setState(() => _searching = true);
                  case 'info':
                    _openInfo();
                  case 'more':
                    widget.onChannelMenu(at);
                }
              },
            ),
          ),
        ],
      );

  Widget _searchBar() => _bar(
        leading: BackButton(onPressed: () => setState(_closeSearch)),
        title: TextField(
          controller: _search,
          autofocus: true,
          onChanged: _onSearch,
          decoration: const InputDecoration(
              hintText: 'Tìm trong kênh',
              isDense: true,
              border: InputBorder.none),
        ),
        actions: [
          IconButton(
              tooltip: 'Tới ngày',
              onPressed: _pickDate,
              icon: const Icon(AppIcons.calendarDots)),
        ],
      );

  Widget _selectionBar() {
    final cancel = IconButton(
        tooltip: 'Bỏ chọn',
        onPressed: () => setState(_selected.clear),
        icon: const Icon(AppIcons.x));
    Widget action(IconData icon, String tooltip, VoidCallback onPressed) =>
        IconButton(
            tooltip: tooltip,
            visualDensity:
                isMobile ? VisualDensity.compact : VisualDensity.standard,
            onPressed: onPressed,
            icon: Icon(icon));
    final forward = !isMobile
        ? [
            FilledButton(
                onPressed: () => _onSelected(widget.actions.forward),
                child: Text('CHUYỂN TIẾP ${_selected.length}')),
            const SizedBox(width: 8),
            FilledButton(
                onPressed: () => _onSelected(widget.actions.delete),
                child: Text('XÓA ${_selected.length}')),
            const SizedBox(width: 8),
          ]
        : const <Widget>[];
    return _bar(
      leading: cancel,
      title: Text(
          isMobile ? 'Đã chọn ${_selected.length}' : '',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
      actions: [
        ...forward,
        if (_selected.length == 1)
          action(AppIcons.pencilSimple, 'Sửa', () async {
            final item = _selectedItems.firstOrNull;
            setState(_selected.clear);
            if (item != null) await widget.actions.edit(context, item, _feed);
          }),
        action(AppIcons.copy, 'Sao chép chữ', () async {
          await widget.actions.copyText(context, _selectedItems);
          if (mounted) setState(_selected.clear);
        }),
        action(AppIcons.folderSimplePlus, 'Chuyển sang kênh khác',
            () => _onSelected(widget.actions.move)),
        if (isMobile)
          action(AppIcons.trash, 'Xóa',
              () => _onSelected(widget.actions.delete)),
      ],
    );
  }

  /// Hàng dưới khi đang chọn trên điện thoại.
  Widget _selectionActions() {
    Widget button(IconData icon, String label, VoidCallback onTap) => Expanded(
          child: Tooltip(
            message: label,
            child: Pill(
              onTap: onTap,
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(icon),
                const SizedBox(width: 10),
                Flexible(
                    child: Text(label,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w600))),
              ]),
            ),
          ),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 2, 6, 6),
      child: Row(spacing: 6, children: [
        if (_selected.length == 1)
          button(AppIcons.arrowBendUpLeft, 'Trả lời', () {
            final item = _selectedItems.firstOrNull;
            setState(_selected.clear);
            _setReply(item);
          }),
        button(AppIcons.arrowBendUpRight, 'Chuyển tiếp',
            () => _onSelected(widget.actions.forward)),
      ]),
    );
  }

  Widget _reactions() {
    final item = _selectedItems.firstOrNull;
    if (item == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: ReactionBar(
        reactions: quickTags,
        active: item.tags,
        onTap: (tag) {
          setState(_selected.clear);
          widget.actions.toggleTag(context, item, tag, _feed);
        },
      ),
    );
  }

  Widget _pinnedBar(ColorScheme scheme) {
    final item = _pinned[_pinnedIndex];
    final row = Row(children: [
      Container(
          width: 3,
          height: 34,
          decoration: BoxDecoration(
              color: scheme.primary, borderRadius: BorderRadius.circular(2))),
      const SizedBox(width: 9),
      if (item.kind.isVisual) ...[
        ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: SizedBox.square(
                dimension: 34,
                child: MediaThumb(item: item, store: widget.store))),
        const SizedBox(width: 9),
      ],
      Expanded(
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                  _pinned.length == 1
                      ? 'Đã ghim'
                      : 'Đã ghim ${_pinnedIndex + 1}/${_pinned.length}',
                  style: TextStyle(
                      fontSize: 13.5,
                      color: scheme.primary,
                      fontWeight: FontWeight.w600)),
              // Nội dung cũ trôi lên, nội dung mới trồi từ dưới.
              ClipRect(
                child: AnimatedSwitcher(
                  duration: Motion.fade,
                  layoutBuilder: (current, old) => Stack(
                      alignment: Alignment.centerLeft,
                      children: [...old, ?current]),
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                        position: Tween(
                                begin: Offset(
                                    0, child.key == ValueKey(item.id) ? 1 : -1),
                                end: Offset.zero)
                            .animate(animation),
                        child: child),
                  ),
                  child: Text(summaryOf(item),
                      key: ValueKey(item.id),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13.5)),
                ),
              ),
            ]),
      ),
      IconButton(
        tooltip: 'Bỏ ghim',
        color: scheme.onSurfaceVariant,
        icon: const Icon(AppIcons.x, size: 20),
        onPressed: () => widget.actions.guard(context, () async {
          _feed.replace(await widget.store.setPinned(item, false));
          await _loadPinned();
        }),
      ),
    ]);
    // Như Telegram: mỗi lần bấm nhảy tới mục ghim kế tiếp.
    void next() {
      jumpTo(item.id);
      setState(() => _pinnedIndex = (_pinnedIndex + 1) % _pinned.length);
    }

    final padded = Padding(
        padding: EdgeInsets.fromLTRB(isMobile ? 14 : 8, 4, 4, 4), child: row);
    return isMobile
        ? Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 2),
            child: Pill(onTap: next, child: padded))
        : Material(
            color: scheme.surface,
            shape: Border(bottom: BorderSide(color: scheme.outlineVariant)),
            child: InkWell(onTap: next, child: padded));
  }

  Widget _tagBar() => ListenableBuilder(
        listenable: _feed,
        builder: (context, _) {
          _knownTags.addAll(_feed.items.expand((i) => i.tags));
          if (_knownTags.isEmpty) return const SizedBox.shrink();
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(spacing: 6, children: [
              for (final tag in _knownTags)
                ChoiceChip(
                  label: Text(tag),
                  showCheckmark: false,
                  selected: tag == _tag,
                  onSelected: (on) => _filterTag(on ? tag : null),
                ),
            ]),
          );
        },
      );

  Widget _searchResults(Feed feed) => ListenableBuilder(
        listenable: feed,
        builder: (context, _) {
          if (feed.error != null && feed.items.isEmpty) {
            return ErrorRetry(error: feed.error!, onRetry: feed.loadMore);
          }
          if (feed.items.isEmpty) {
            return Center(
                child: feed.isEmpty
                    ? const Text('Không tìm thấy gì.')
                    : const CircularProgressIndicator());
          }
          return ListView(children: [
            for (final item in feed.items)
              ListTile(
                leading: Icon(kindIcon(item.kind)),
                title: Text(summaryOf(item),
                    maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                    '${formatDay(item.createdAt)} ${formatTime(item.createdAt)}'),
                onTap: () => jumpTo(item.id),
              ),
            if (feed.hasMore)
              TextButton(
                  onPressed: feed.loadMore, child: const Text('Xem thêm')),
          ]);
        },
      );

  Widget _messages() => ListenableBuilder(
        listenable: Listenable.merge([_feed, widget.uploads]),
        builder: (context, _) {
          final tasks = _tasks.reversed.toList();
          final groups = _groups;
          if (_restoring) return const SizedBox.expand();
          if (groups.isEmpty && tasks.isEmpty) {
            if (_feed.error != null) {
              return ErrorRetry(
                  error: _feed.error!, onRetry: _feed.loadMore);
            }
            return Center(
              child: _feed.isEmpty
                  ? ServicePill(_tag == null
                      ? 'Gửi ghi chú, ảnh hoặc tệp đầu tiên'
                      : 'Không có mục nào gắn $_tag')
                  : const CircularProgressIndicator(),
            );
          }
          // Danh sách đảo ngược: vị trí 0 nằm dưới cùng.
          return LayoutBuilder(builder: (context, box) {
          final maxWidth = bubbleWidth(box.maxWidth);
          // Cửa sổ rộng: mọi tin nằm bên trái, như Telegram Desktop.
          final left = !isMobile && box.maxWidth >= 880;
          final overlap = isMobile
              ? MediaQuery.paddingOf(context).top +
                  62 +
                  (_pinned.isEmpty ? 0 : 54) +
                  (_knownTags.isEmpty ? 0 : 44)
              : 0.0;
          _shown = groups;
          _shownTasks = tasks.length;
          _covered = overlap;
          return Stack(children: [
            NotificationListener<ScrollNotification>(
              onNotification: _showDay,
              child: Listener(
              onPointerMove: (e) => _sweepTo(e.position),
              onPointerUp: (_) => _sweep = null,
              onPointerCancel: (_) => _sweep = null,
              child: ScrollablePositionedList.builder(
              itemScrollController: _scroll,
              itemPositionsListener: _positions,
              reverse: true,
              padding: EdgeInsets.only(top: 8 + overlap, bottom: 8),
              itemCount: tasks.length + groups.length + 1,
              // Dựng sẵn hai màn hình mỗi phía như mặc định thì mở kênh bị khựng.
              cacheScreens: .5,
              itemKey: (index) => ValueKey(index < tasks.length
                  ? 'gửi ${tasks[index].id}'
                  : index - tasks.length < groups.length
                      ? groups[index - tasks.length].first.id
                      : ''),
              indexOfKey: (key) {
                final id = (key as ValueKey<String>).value;
                if (id.isEmpty) return tasks.length + groups.length;
                if (_placeOf[id] case final at?) return tasks.length + at;
                final at = tasks.indexWhere((t) => 'gửi ${t.id}' == id);
                return at < 0 ? null : at;
              },
              itemBuilder: (context, index) {
                if (index < tasks.length) {
                  final task = tasks[index];
                  return Arrive(
                    key: ValueKey(task.id),
                    arrival: _arrivals[task.id],
                    builder: (_, stretch, solid) => UploadBubble(
                      task: task,
                      stretch: stretch,
                      solid: solid,
                      shape: (left: left, joinTop: false, joinBottom: false),
                      onCancel: () => _cancelUpload(task),
                      onRetry: () => widget.uploads.retry(task),
                    ),
                  );
                }
                final i = index - tasks.length;
                return i >= groups.length ? _older()
                    : _row(groups, i, left: left, maxWidth: maxWidth);
              },
            ))),
            Positioned(
              top: overlap + 7,
              left: 0,
              right: left ? null : 0,
              width: left ? maxWidth + 16 : null,
              child: ValueListenableBuilder(
                valueListenable: _floatingDay,
                builder: (_, day, _) => AnimatedSwitcher(
                  duration: const Duration(milliseconds: 150),
                  child: day == null
                      ? const SizedBox.shrink()
                      : Center(
                          key: const ValueKey('ngày nổi'),
                          child: GestureDetector(
                              onTap: _pickDate, child: ServicePill(day))),
                ),
              ),
            ),
            Positioned(
              right: 16,
              bottom: 16,
              child: ValueListenableBuilder(
                valueListenable: _showDown,
                builder: (_, show, _) => Appear(
                    dy: 80,
                    child: !show
                        ? null
                        : FloatingActionButton.small(
                            heroTag: null,
                            elevation: 2,
                            backgroundColor:
                                Theme.of(context).colorScheme.surface,
                            foregroundColor:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                            tooltip: 'Xuống mới nhất',
                            onPressed: _down,
                            child: const Icon(AppIcons.caretDown, size: 28))),
              ),
            ),
          ]);
          });
        },
      );

  /// Hai tin liền nhau, cùng người gửi, gần giờ nhau thì dính nhau.
  bool _joined(List<Item> older, List<Item> newer) =>
      older.first.sender == newer.first.sender &&
      formatDay(older.first.createdAt) == formatDay(newer.first.createdAt) &&
      newer.first.createdAt.difference(older.last.createdAt).inMinutes <
          tg.joinMinutes;

  Widget _row(List<List<Item>> groups, int i,
      {required bool left, required double maxWidth}) {
    final group = groups[i];
    final day = formatDay(group.first.createdAt);
    final newDay = i == groups.length - 1 ||
        formatDay(groups[i + 1].first.createdAt) != day;
    final incoming = group.any((item) => item.sender != null);
    final id = group.first.id;
    final joinTop = i < groups.length - 1 && _joined(groups[i + 1], group);
    final joinBottom = i > 0 && _joined(group, groups[i - 1]);
    final highlighted = group.any((i) => i.id == _highlight);
    final selecting = _selected.isNotEmpty;
    final arrival = _arrivals[id];
    final gap = group.map((i) => _gaps[i.id]).nonNulls.firstOrNull;
    final quoted = group.map((i) => i.replyTo).nonNulls.firstOrNull;
    final look = (
      (left, maxWidth, joinTop, joinBottom, newDay ? day : null),
      (highlighted, selecting, arrival, gap),
      selecting
          ? [for (final i in group) _selected.contains(i.id) ? 1 : 0].join()
          : '',
      quoted == null ? null : _byId[quoted] ?? _quotes[quoted],
    );
    if (_rows[id] case (final old, final items, final row)
        when old == look && listEquals(items, group)) {
      return row;
    }
    final row = Column(
      key: ValueKey(id),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (newDay)
          Align(
            alignment: left ? Alignment.centerLeft : Alignment.center,
            child: SizedBox(
              width: left ? maxWidth + 16 : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Center(
                    child: GestureDetector(
                  onTap: selecting ? null : _pickDate,
                  child: ServicePill(formatDayLong(group.first.createdAt)),
                )),
              ),
            ),
          ),
        Snapshot(
          id: id,
          all: _snapshots,
          builder: (boundary) => Arrive(
            arrival: arrival,
            builder: (_, stretch, solid) => ItemBubble(
              group: group,
              // Bản đang bay không được dùng chung khóa với bản nằm trong danh sách.
              frameKey: stretch == 0 ? boundary : null,
              store: widget.store,
              on: _callbacks,
              selected: _selected,
              selecting: selecting,
              maxWidth: maxWidth,
              stretch: stretch,
              solid: solid,
              shape: (
                left: left || incoming,
                joinTop: joinTop,
                joinBottom: joinBottom,
              ),
              highlighted: highlighted,
            ),
          ),
        ),
        if (gap != null) Closing(key: gap.key, height: gap.height),
      ],
    );
    _rows[id] = (look, group, row);
    return row;
  }

  Widget _older() {
    if (!_feed.hasMore) return const SizedBox.shrink();
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: _feed.loading
            ? const CircularProgressIndicator()
            : TextButton(
                onPressed: _feed.loadMore,
                child: Text(_feed.error == null
                    ? 'Xem cũ hơn'
                    : 'Lỗi tải, bấm để thử lại')),
      ),
    );
  }
}

/// Chừa lề dưới cho thao tác của hệ thống. Tự đo lại khi bàn phím nhích, còn
/// [child] giữ nguyên nên cả màn hình không phải dựng theo.
class _AboveEdge extends StatelessWidget {
  const _AboveEdge({required this.zone, required this.child});
  final double Function(BuildContext) zone;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
      builder: (context, _) => SafeArea(
          top: false,
          minimum: EdgeInsets.only(bottom: zone(context)),
          child: child));
}
