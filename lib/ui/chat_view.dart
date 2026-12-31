import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../auth/google_auth.dart';
import '../data/feed.dart';
import '../data/models.dart';
import '../data/note_store.dart';
import '../data/uploads.dart';
import '../platform/sources.dart';
import 'composer.dart';
import 'dialogs.dart';
import 'home_page.dart';
import 'item_actions.dart';
import 'item_bubble.dart';
import 'shared_media_page.dart';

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
    this.jumpTo,
    this.onBack,
  });

  final Channel channel;
  final NoteStore store;
  final Uploads uploads;
  final Stream<Item> uploaded;
  final ItemActions actions;
  final void Function(Offset) onChannelMenu;

  /// Có mục mới trong kênh, để cập nhật dòng xem trước ở danh sách.
  final void Function(Item) onActivity;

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
  late final StreamSubscription<Item> _uploadedSub;
  late final Timer _poll;
  late final AppLifecycleListener _lifecycle;

  Item? _replyTo;
  final _selected = <String>{};
  List<Item> _pinned = const [];
  int _pinnedIndex = 0;
  String? _highlight;
  Timer? _highlightTimer;
  bool _jumping = false, _dragging = false;
  final _resolved = <String, Future<Item?>>{};

  bool _searching = false;
  final _search = TextEditingController();
  Timer? _debounce;
  Feed? _results;

  @override
  void initState() {
    super.initState();
    _openFeed();
    _positions.itemPositions.addListener(_onScroll);
    _uploadedSub = widget.uploaded.listen((item) => _feed.insert(item));
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    // Thấy thay đổi từ thiết bị khác mà không cần kéo để làm mới.
    _poll = Timer.periodic(const Duration(seconds: 30), (_) {
      final state = WidgetsBinding.instance.lifecycleState;
      if (state == null || state == AppLifecycleState.resumed) _refresh();
    });
    _loadPinned();
    final target = widget.jumpTo;
    if (target != null) jumpTo(target.id);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _poll.cancel();
    _highlightTimer?.cancel();
    _debounce?.cancel();
    _uploadedSub.cancel();
    _positions.itemPositions.removeListener(_onScroll);
    _feed.dispose();
    _results?.dispose();
    _search.dispose();
    _showDown.dispose();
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
      _resolved.clear();
      if (feed.items.isNotEmpty && feed.tag == null) {
        final newest = feed.items.first;
        scheduleMicrotask(() {
          if (mounted) widget.onActivity(newest);
        });
      }
    });
    feed.loadMore();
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
    final total =
        _tasks.length + groupAlbums(_feed.items).length;
    if (last >= total - 5 && _feed.hasMore && _feed.error == null) {
      _feed.loadMore();
    }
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

  Future<void> jumpTo(String id) => _jump(
      () => _feed.items.any((i) => i.id == id),
      () => id,
      'Mục này không còn trong kênh');

  Future<void> _jump(bool Function() loaded, String? Function() target,
      String missing) async {
    if (_jumping) return;
    setState(() {
      _jumping = true;
      _closeSearch();
    });
    if (_tag != null) _filterTag(null);
    final feed = _feed;
    await feed.loadUntil(loaded);
    if (!mounted) return;
    setState(() => _jumping = false);
    // Chờ danh sách dựng xong rồi mới cuộn.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || feed != _feed) return;
    final id = target();
    final index = id == null
        ? -1
        : groupAlbums(feed.items)
            .indexWhere((g) => g.any((i) => i.id == id));
    if (index < 0 || !_scroll.isAttached) {
      showMessage(context, missing);
      return;
    }
    _scroll.jumpTo(index: _tasks.length + index, alignment: .35);
    setState(() => _highlight = id);
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(milliseconds: 1500), () {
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

  Future<Item?> _resolve(String id) => _resolved.putIfAbsent(id, () {
        final local = _feed.items.where((i) => i.id == id).firstOrNull;
        return local != null ? Future.value(local) : widget.store.item(id);
      });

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
    if (await action(context, items, _feed) && mounted) {
      setState(_selected.clear);
      _loadPinned();
    }
  }

  void _setReply(Item? item) => setState(() => _replyTo = item);

  /// true nếu lưu xong.
  Future<bool> send(String text) => widget.actions.guard(context, () async {
        final reply = _replyTo?.id;
        final item = await widget.store
            .addNote(widget.channel.id, text, replyTo: reply);
        if (!mounted) return;
        _feed.insert(item);
        _setReply(null);
        _toBottom();
      });

  void _toBottom() {
    if (_scroll.isAttached) _scroll.jumpTo(index: 0);
  }

  Future<void> attach(Future<List<UploadSource>> Function() pick) =>
      widget.actions.guard(context, () async {
        final sources = await pick();
        if (sources.isEmpty || !mounted) return;
        final caption = await showSendDialog(context, sources);
        if (caption == null || !mounted) return;
        _upload(sources, caption);
      });

  void _upload(List<UploadSource> sources, String caption) {
    widget.uploads
        .add(widget.channel.id, sources, caption, replyTo: _replyTo?.id);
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

  void _openInfo() => Navigator.push(
      context,
      MaterialPageRoute<void>(
          builder: (_) => SharedMediaPage(
              channel: widget.channel,
              store: widget.store,
              actions: widget.actions,
              onShowInChat: (item) => jumpTo(item.id))));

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
        child: Scaffold(
          backgroundColor: scheme.surfaceContainerLow,
          appBar: _selected.isNotEmpty
              ? _selectionBar()
              : _searching
                  ? _searchBar()
                  : _normalBar(),
          body: Stack(children: [
            SafeArea(
              child: Column(children: [
                const NowPlayingBar(),
                if (_pinned.isNotEmpty) _pinnedBar(scheme),
                _tagBar(),
                Expanded(
                    child: _results != null
                        ? _searchResults(_results!)
                        : _messages()),
                if (_selected.isEmpty)
                  Composer(
                    channelId: widget.channel.id,
                    replyTo: _replyTo,
                    onCancelReply: () => _setReply(null),
                    onSend: send,
                    onAttach: attach,
                    onVoice: (source) => _upload([source], ''),
                    onError: (text) => showMessage(context, text),
                  ),
              ]),
            ),
            if (_jumping)
              const Align(
                  alignment: Alignment.topCenter,
                  child: LinearProgressIndicator()),
            if (_dragging)
              Positioned.fill(
                child: ColoredBox(
                  color: scheme.primaryContainer.withValues(alpha: .9),
                  child: Center(
                      child: Text('Thả tệp vào đây để gửi',
                          style: Theme.of(context).textTheme.headlineSmall)),
                ),
              ),
          ]),
        ),
      ),
    );
  }

  AppBar _normalBar() => AppBar(
        leading: widget.onBack == null
            ? null
            : BackButton(onPressed: widget.onBack),
        titleSpacing: widget.onBack == null ? null : 0,
        title: InkWell(
          onTap: _openInfo,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text('${widget.channel.emoji}  ${widget.channel.name}',
                overflow: TextOverflow.ellipsis),
          ),
        ),
        actions: [
          IconButton(
              tooltip: 'Tìm trong kênh',
              onPressed: () => setState(() => _searching = true),
              icon: const Icon(Icons.search)),
          IconButton(
              tooltip: 'Kho của kênh',
              onPressed: _openInfo,
              icon: const Icon(Icons.perm_media_outlined)),
          Builder(
            builder: (context) => IconButton(
              tooltip: 'Tùy chọn kênh',
              icon: const Icon(Icons.more_vert),
              onPressed: () {
                final box = context.findRenderObject()! as RenderBox;
                widget.onChannelMenu(
                    box.localToGlobal(box.size.bottomLeft(Offset.zero)));
              },
            ),
          ),
        ],
      );

  AppBar _searchBar() => AppBar(
        leading: BackButton(onPressed: () => setState(_closeSearch)),
        title: TextField(
          controller: _search,
          autofocus: true,
          onChanged: _onSearch,
          decoration: const InputDecoration(
              hintText: 'Tìm trong kênh', border: InputBorder.none),
        ),
        actions: [
          IconButton(
              tooltip: 'Tới ngày',
              onPressed: _pickDate,
              icon: const Icon(Icons.calendar_month_outlined)),
        ],
      );

  AppBar _selectionBar() => AppBar(
        leading: IconButton(
            tooltip: 'Bỏ chọn',
            onPressed: () => setState(_selected.clear),
            icon: const Icon(Icons.close)),
        title: Text('${_selected.length}'),
        actions: [
          IconButton(
              tooltip: 'Sao chép chữ',
              onPressed: () async {
                await widget.actions.copyText(context, _selectedItems);
                if (mounted) setState(_selected.clear);
              },
              icon: const Icon(Icons.copy)),
          IconButton(
              tooltip: 'Chuyển tiếp',
              onPressed: () => _onSelected(widget.actions.forward),
              icon: const Icon(Icons.forward)),
          IconButton(
              tooltip: 'Chuyển sang kênh khác',
              onPressed: () => _onSelected(widget.actions.move),
              icon: const Icon(Icons.drive_file_move_outline)),
          IconButton(
              tooltip: 'Xóa',
              onPressed: () => _onSelected(widget.actions.delete),
              icon: const Icon(Icons.delete_outline)),
        ],
      );

  Widget _pinnedBar(ColorScheme scheme) {
    final item = _pinned[_pinnedIndex];
    return Material(
      color: scheme.surface,
      child: ListTile(
        dense: true,
        leading: Icon(Icons.push_pin_outlined, color: scheme.primary),
        title: Text(
            _pinned.length == 1
                ? 'Đã ghim'
                : 'Đã ghim ${_pinnedIndex + 1}/${_pinned.length}',
            style: TextStyle(color: scheme.primary)),
        subtitle: Text(summaryOf(item),
            maxLines: 1, overflow: TextOverflow.ellipsis),
        // Như Telegram: mỗi lần bấm nhảy tới mục ghim kế tiếp.
        onTap: () {
          jumpTo(item.id);
          setState(() => _pinnedIndex = (_pinnedIndex + 1) % _pinned.length);
        },
        trailing: IconButton(
          tooltip: 'Bỏ ghim',
          icon: const Icon(Icons.close),
          onPressed: () => widget.actions.guard(context, () async {
            _feed.replace(await widget.store.setPinned(item, false));
            await _loadPinned();
          }),
        ),
      ),
    );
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
          final groups = groupAlbums(_feed.items);
          if (groups.isEmpty && tasks.isEmpty) {
            if (_feed.error != null) {
              return ErrorRetry(
                  error: _feed.error!, onRetry: _feed.loadMore);
            }
            return Center(
              child: _feed.isEmpty
                  ? Text(_tag == null
                      ? 'Gửi ghi chú, ảnh hoặc tệp đầu tiên'
                      : 'Không có mục nào gắn $_tag')
                  : const CircularProgressIndicator(),
            );
          }
          // Danh sách đảo ngược: vị trí 0 nằm dưới cùng.
          return Stack(children: [
            ScrollablePositionedList.builder(
              itemScrollController: _scroll,
              itemPositionsListener: _positions,
              reverse: true,
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: tasks.length + groups.length + 1,
              itemBuilder: (context, index) {
                if (index < tasks.length) {
                  final task = tasks[index];
                  return UploadBubble(
                    task: task,
                    onCancel: () => widget.uploads.cancel(task),
                    onRetry: () => widget.uploads.retry(task),
                  );
                }
                final i = index - tasks.length;
                return i >= groups.length ? _older() : _row(groups, i);
              },
            ),
            Positioned(
              right: 16,
              bottom: 16,
              child: ValueListenableBuilder(
                valueListenable: _showDown,
                builder: (_, show, _) => show
                    ? FloatingActionButton.small(
                        heroTag: null,
                        tooltip: 'Xuống mới nhất',
                        onPressed: _toBottom,
                        child: const Icon(Icons.keyboard_arrow_down))
                    : const SizedBox.shrink(),
              ),
            ),
          ]);
        },
      );

  Widget _row(List<List<Item>> groups, int i) {
    final group = groups[i];
    final day = formatDay(group.first.createdAt);
    final newDay = i == groups.length - 1 ||
        formatDay(groups[i + 1].first.createdAt) != day;
    return Column(
      key: ValueKey(group.first.id),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (newDay)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(day,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.labelMedium),
          ),
        ItemBubble(
          group: group,
          store: widget.store,
          on: _callbacks,
          selected: _selected,
          selecting: _selected.isNotEmpty,
          highlighted: group.any((i) => i.id == _highlight),
        ),
      ],
    );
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
