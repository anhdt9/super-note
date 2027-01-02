import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:flutter/rendering.dart' show FlexParentData;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/google_auth.dart';
import '../data/feed.dart';
import '../data/models.dart';
import '../data/note_store.dart';
import '../data/telegram_import.dart';
import '../data/telegram_sync.dart';
import '../data/uploads.dart';
import '../platform/file_actions.dart';
import '../platform/outbox.dart';
import '../platform/share_in.dart';
import '../prefs.dart';
import 'app_icons.dart';
import 'channel_info.dart';
import 'chat_view.dart';
import 'dialogs.dart';
import 'item_actions.dart';
import 'item_bubble.dart';
import 'lock_gate.dart';
import 'settings_page.dart';
import 'telegram_theme.dart';
import 'tg_metrics.dart';
import 'tg_widgets.dart';
import 'tg_effects.dart';
import 'tg_motion.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.store,
    required this.account,
    required this.onExpired,
    required this.onSignOut,
    this.sync,
  });

  final TelegramSync? sync;

  final NoteStore store;
  final String account;
  final VoidCallback onExpired;
  final Future<void> Function() onSignOut;

  @override
  State<HomePage> createState() => _HomePageState();
}

/// Những gì danh sách kênh cần, tính một lần mỗi khi dữ liệu đổi thay vì mỗi
/// dòng lại quét mọi kênh.
class _Index {
  _Index(this.channels, Map<String, Item?> latest) {
    for (final c in channels) {
      folders.addAll(c.folders);
      if (c.parentId case final parent?) (_topics[parent] ??= []).add(c);
    }
    for (final c in channels) {
      var newest = latest[c.id];
      for (final t in topicsOf(c)) {
        final item = latest[t.id];
        if (item != null &&
            (newest == null || item.createdAt.isAfter(newest.createdAt))) {
          newest = item;
        }
      }
      _newest[c.id] = newest;
    }
  }

  final List<Channel> channels;
  final folders = <String>{};
  final _topics = <String, List<Channel>>{};
  final _newest = <String, Item?>{};

  List<Channel> topicsOf(Channel c) => _topics[c.id] ?? const [];
  Item? newest(Channel c) => _newest[c.id];

  static final _never = DateTime(1970);
  List<Channel> sorted(Iterable<Channel> channels) {
    DateTime last(Channel c) => _newest[c.id]?.createdAt ?? _never;
    return channels.toList()
      ..sort((a, b) {
        if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
        final byTime = last(b).compareTo(last(a));
        return byTime != 0 ? byTime : a.name.compareTo(b.name);
      });
  }
}

class _HomePageState extends State<HomePage> {
  List<Channel>? _channels;
  Object? _error;
  String? _selectedId;
  Item? _jumpTo;
  String? _folder;
  bool _showArchived = false;

  /// Kênh đang xem danh sách chủ đề; null là danh sách kênh.
  String? _groupId;

  /// Thẻ dưới cùng trên điện thoại: 0 kênh, 1 kho, 2 cài đặt.
  int _tab = 0;

  /// Kênh đang chọn bằng cách nhấn giữ trên điện thoại.
  final _picked = <String>{};
  double _sideWidth = 320;
  final _root = GlobalKey<ScaffoldState>();

  /// Màn hình hẹp: danh sách và khung chat là hai trang, để trượt qua lại.
  final _pages = GlobalKey<NavigatorState>();
  static const _chatPage = ValueKey('chat');
  bool _inner = false;
  final _searchFocus = FocusNode();

  /// Mục mới nhất của mỗi kênh, để xem trước và sắp xếp.
  final _latest = <String, Item?>{};
  _Index? _indexCache;

  _Index get _index {
    final channels = _channels ?? const <Channel>[];
    final cached = _indexCache;
    return cached != null && identical(cached.channels, channels)
        ? cached
        : _indexCache = _Index(channels, _latest);
  }

  /// Chỉ dựng lại danh sách kênh, không đụng tới khung chat.
  final _sideChanged = ValueNotifier(0);
  void _setLatest(Map<String, Item?> found) {
    if (!mounted) return;
    var changed = false;
    for (final MapEntry(key: id, value: item) in found.entries) {
      final old = _latest[id];
      final same = _latest.containsKey(id) &&
          (old == null ? item == null : item != null && old.sameAs(item));
      if (same) continue;
      _latest[id] = item;
      changed = true;
    }
    if (!changed) return;
    _indexCache = null;
    _sideChanged.value++;
  }

  LiveStore? get _live => switch (widget.store) {
        final LiveStore live => live,
        _ => null,
      };
  Timer? _syncTimer;
  Set<String> _latestChecked = const {};
  final _search = TextEditingController();
  Timer? _debounce;
  Feed? _results;

  /// Báo cho kênh đang mở biết có mục mới tải lên xong.
  final _uploaded = StreamController<Item>.broadcast();
  late final _uploads = Uploads(widget.store,
      onDone: (item) {
        _uploaded.add(item);
        _onActivity(item);
      },
      onError: (e) {
        if (e is SignInRequired) widget.onExpired();
      },
      // Bản dùng thử không giữ gì qua lần mở sau.
      outbox: _live == null ? null : const DeviceOutbox(),
      onDiscard: discardSource);
  late final _actions = ItemActions(
    store: widget.store,
    channels: () => _sorted(_channels ?? const []),
    onExpired: widget.onExpired,
    onChanged: _loadLatestOf,
  );
  late final AppLifecycleListener _lifecycle;

  /// Chờ app mở xong xuôi rồi mới vẽ sẵn hình nền.
  Timer? _warm;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () {
      _live == null ? _load() : _sync();
      _takeShared();
    });
    _load().then((_) => _takeShared());
    _warm = Timer(const Duration(milliseconds: 700), () {
      if (mounted) Wallpaper.warm(context);
    });
    if (_live != null) {
      _uploads; // Gửi tiếp ngay những gì còn chờ từ lần trước.
      unawaited(cleanTemporary(const DeviceOutbox().paths));
      _sync();
      _syncTimer = Timer.periodic(const Duration(seconds: 30), (_) {
        final state = WidgetsBinding.instance.lifecycleState;
        if (state == null || state == AppLifecycleState.resumed) _sync();
      });
    }
    _syncSubs = [
      ?widget.sync?.items.listen((item) {
        if (!_uploaded.isClosed) _uploaded.add(item);
        _onActivity(item);
      }),
      ?widget.sync?.channelsChanged.listen((_) => _load()),
      ?_live?.changed.listen((_) => _load(force: true)),
    ];
  }

  late final List<StreamSubscription<void>> _syncSubs;

  /// Hỏi Drive xem thiết bị khác có đổi gì không.
  Future<void> _sync({bool asked = false}) async {
    try {
      await _live?.sync();
      if (!mounted) return;
      _uploads.wake();
      if (_channels == null) await _load();
    } on SignInRequired {
      if (mounted) widget.onExpired();
    } catch (e) {
      // Mất mạng: vẫn xem được dữ liệu trên máy, lần sau hỏi tiếp.
      if (asked && mounted) showMessage(context, 'Chưa cập nhật được: $e');
    }
  }

  @override
  void dispose() {
    _warm?.cancel();
    _lifecycle.dispose();
    for (final sub in _syncSubs) {
      sub.cancel();
    }
    _debounce?.cancel();
    _syncTimer?.cancel();
    _sideChanged.dispose();
    _folderAt.dispose();
    _heroes.dispose();
    _results?.dispose();
    _search.dispose();
    _searchFocus.dispose();
    _uploaded.close();
    _uploads.dispose();
    super.dispose();
  }

  Future<void> _load({bool force = false}) async {
    try {
      final channels = await widget.store.channels();
      if (!mounted) return;
      final old = _channels;
      // Không có gì đổi thì khỏi dựng lại màn hình.
      final same = old != null &&
          _error == null &&
          old.length == channels.length &&
          old.indexed.every((c) => c.$2.sameAs(channels[c.$1]));
      if (!same) {
        final known = {for (final c in old ?? const <Channel>[]) c.id: c};
        setState(() {
          // Kênh không đổi thì giữ nguyên đối tượng, để khung chat đứng yên.
          _channels = [
            for (final c in channels)
              if (known[c.id] case final k? when k.sameAs(c)) k else c
          ];
          _error = null;
          if (!channels.any((c) => c.id == _selectedId)) _selectedId = null;
          if (!channels.any((c) => c.id == _groupId)) _groupId = null;
          if (!_folders.contains(_folder)) _folder = null;
        });
      }
      unawaited(_loadLatest(force: force));
    } catch (e) {
      if (!mounted) return;
      if (e is SignInRequired) widget.onExpired();
      setState(() => _error = e);
    }
  }

  Set<String> get _folders => _index.folders;
  List<Channel> _topicsOf(Channel c) => _index.topicsOf(c);
  bool _isGroup(Channel c) => c.topics || _topicsOf(c).isNotEmpty;

  /// Mục mới nhất của kênh, tính cả các chủ đề bên trong.
  Item? _latestOf(Channel c) => _index.newest(c);
  List<Channel> _sorted(Iterable<Channel> channels) => _index.sorted(channels);

  /// Hỏi lại mục mới nhất của đúng những kênh vừa đổi.
  Future<void> _loadLatestOf(Set<String> ids) async {
    try {
      final found = <String, Item?>{};
      await Future.wait([
        for (final id in ids)
          widget.store
              .items(channelId: id, limit: 1)
              .then((page) => found[id] = page.items.firstOrNull)
      ]);
      _setLatest(found);
    } on SignInRequired {
      widget.onExpired();
    } catch (_) {
      // Chỉ thiếu dòng xem trước; lần tải sau sẽ thử lại.
    }
  }

  Future<void> _loadLatest({bool force = false}) async {
    try {
      final ids = {for (final c in _channels ?? <Channel>[]) c.id};
      final found = <String, Item?>{};
      Set<String> missing() => {
            for (final id in ids)
              if (!found.containsKey(id) &&
                  (force || !_latestChecked.contains(id)))
                id
          };
      void show() => _setLatest(found);

      // Lần đầu còn nhiều kênh chưa biết: đọc trang lớn nhất, từ mới đến cũ,
      // nhanh hơn nhiều so với hỏi từng kênh. Sau đó một trang nhỏ là đủ.
      final many = missing().length > 20;
      String? token;
      var pages = 0;
      do {
        final page = await widget.store
            .items(limit: many ? 1000 : 100, pageToken: token);
        for (final item in page.items) {
          found.putIfAbsent(item.channelId, () => item);
        }
        token = page.nextToken;
        show();
      } while (many && ++pages < 5 && token != null && missing().length > 20);
      // Đã đọc hết mọi mục thì kênh còn lại chắc chắn trống.
      if (token == null) {
        for (final id in missing()) {
          found[id] = null;
        }
      }
      // Chia nhỏ để hàng trăm kênh không vượt giới hạn tốc độ của Drive.
      for (final group in missing().toList().slices(10)) {
        await Future.wait([
          for (final id in group)
            widget.store.items(channelId: id, limit: 1).then(
                (page) => found[id] = page.items.firstOrNull)
        ]);
        show();
      }
      _latestChecked = ids;
      show();
    } on SignInRequired {
      widget.onExpired();
    } catch (_) {
      // Chỉ thiếu dòng xem trước; lần tải sau sẽ thử lại.
    }
  }

  void _onActivity(Item item) {
    final known = _latest[item.channelId];
    if (!mounted || (known?.id == item.id && known?.text == item.text)) return;
    if (known != null && known.createdAt.isAfter(item.createdAt)) {
      // Mục mới nhất vừa bị xóa hoặc chuyển đi.
      if (item.channelId != _selectedId) return;
    }
    _setLatest({item.channelId: item});
  }

  bool _sharing = false;

  /// Nội dung app khác chia sẻ vào: hỏi kênh rồi lưu.
  Future<void> _takeShared() async {
    if (_sharing || _channels == null) return;
    _sharing = true;
    try {
      final shared = await takeSharedContent();
      if (shared == null || !mounted) return;
      if (_channels!.isEmpty) await _create();
      if (!mounted || _channels!.isEmpty) return;
      final target = await showChannelPicker(
          context, _sorted(_channels!), 'Lưu vào kênh');
      if (target == null || !mounted) return;
      if (shared.files.isNotEmpty) {
        _uploads.add(target.id, shared.files, shared.text);
      } else {
        _uploads.addNote(target.id, shared.text);
      }
      _open(target.id);
    } catch (e) {
      if (mounted) showMessage(context, 'Không nhận được nội dung: $e');
    } finally {
      _sharing = false;
    }
  }

  void _open(String? id, [Item? jumpTo]) {
    if (!mounted) return;
    setState(() {
      _selectedId = id;
      _jumpTo = jumpTo;
      final parent = _channels
          ?.where((c) => c.id == id)
          .firstOrNull
          ?.parentId;
      if (parent != null) _groupId = parent;
    });
  }

  void _onSearch(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      final query = value.trim();
      setState(() {
        _results?.dispose();
        _results = query.isEmpty
            ? null
            : (Feed(widget.store, query: query)..loadMore());
      });
    });
  }

  void _clearSearch() {
    _search.clear();
    _onSearch('');
  }

  Future<void> _create() async {
    final group = _groupId;
    final value = await showChannelDialog(context,
        noun: group == null ? 'kênh' : 'chủ đề');
    if (value == null || !mounted) return;
    await _actions.guard(context, () async {
      final channel =
          await widget.store
              .createChannel(value.name, value.emoji, parentId: group);
      if (!mounted) return;
      setState(() {
        _channels = [...?_channels, channel];
        _selectedId = channel.id;
        _jumpTo = null;
      });
    });
  }

  Future<void> _edit(Channel channel) async {
    final value = await showChannelDialog(context,
        channel: channel, noun: channel.parentId == null ? 'kênh' : 'chủ đề');
    if (value == null || !mounted) return;
    await _update(channel.copyWith(name: value.name, emoji: value.emoji));
  }

  Future<void> _update(Channel channel) => _actions.guard(context, () async {
        final updated = await widget.store.updateChannel(channel);
        if (!mounted) return;
        setState(() {
          _channels = [
            for (final c in _channels!) c.id == channel.id ? updated : c
          ];
          if (!_folders.contains(_folder)) _folder = null;
        });
      });

  Future<void> _channelMenu(Channel channel, Offset position) async {
    final isTopic = channel.parentId != null;
    final choice = await showTgMenu(context, position, [
      if (channel.id == _groupId)
        const TgMenuEntry('new', AppIcons.chatCircleDots, 'Chủ đề mới'),
      TgMenuEntry(
          'pin',
          channel.pinned ? AppIcons.pushPinFill : AppIcons.pushPin,
          channel.pinned ? 'Bỏ ghim' : 'Ghim lên đầu'),
      TgMenuEntry(
          'archive',
          channel.archived
              ? AppIcons.boxArrowUp
              : AppIcons.archive,
          channel.archived ? 'Bỏ lưu trữ' : 'Lưu trữ'),
      if (!isTopic) ...[
        const TgMenuEntry('folders', AppIcons.folder, 'Thư mục…'),
        if (_topicsOf(channel).isEmpty)
          TgMenuEntry('topics', AppIcons.chatsCircle,
              channel.topics ? 'Tắt chủ đề' : 'Chia thành chủ đề'),
      ],
      const TgMenuEntry('edit', AppIcons.pencilSimple, 'Sửa tên, biểu tượng'),
      TgMenuEntry(
          'delete', AppIcons.trash, isTopic ? 'Xóa chủ đề' : 'Xóa kênh',
          danger: true),
    ]);
    if (choice == null || !mounted) return;
    switch (choice) {
      case 'new':
        await _create();
      case 'pin':
        await _update(channel.copyWith(pinned: !channel.pinned));
      case 'archive':
        await _update(channel.copyWith(archived: !channel.archived));
      case 'topics':
        await _update(channel.copyWith(topics: !channel.topics));
        if (mounted && channel.topics && _groupId == channel.id) {
          setState(() => _groupId = null);
        }
      case 'folders':
        final folders = await showFolderDialog(context, channel, _folders);
        if (folders != null && mounted) {
          await _update(channel.copyWith(folders: folders));
        }
      case 'edit':
        await _edit(channel);
      case 'delete':
        await _delete(channel);
    }
  }

  Future<void> _delete(Channel channel) async {
    final noun = channel.parentId == null ? 'kênh' : 'chủ đề';
    final ok = await confirm(context,
        title: 'Xóa $noun "${channel.name}"?',
        message: '${noun == 'kênh' ? 'Kênh' : 'Chủ đề'} và mọi thứ bên trong sẽ vào thùng rác của Google Drive. '
            'Drive tự xóa hẳn sau 30 ngày.',
        action: 'Xóa');
    if (!ok || !mounted) return;
    await _actions.guard(context, () async {
      await widget.store.deleteChannel(channel.id);
      await _load();
      if (!mounted) return;
      showUndo(context, 'Đã xóa $noun', () async {
        await widget.store.restore(channel.id);
        await _load();
      });
    });
  }

  Future<void> _signOut() async {
    final ok = await confirm(context,
        title: 'Đăng xuất?',
        message: _uploads.hasPending
            ? 'Còn mục chưa gửi xong, đăng xuất sẽ bỏ những mục này.'
            : 'Dữ liệu trên Drive không bị ảnh hưởng.',
        action: 'Đăng xuất');
    if (!ok) return;
    if (mounted) Navigator.popUntil(context, (route) => route.isFirst);
    await widget.onSignOut();
  }

  Channel? _byId(String? id) =>
      _channels?.where((c) => c.id == id).firstOrNull;
  Channel? get _group => _byId(_groupId);

  /// Để ảnh phóng ra từ tin và thu về đúng chỗ.
  final _heroes = HeroController();

  Widget? _chat;
  Object? _chatKey;

  /// Trả lại đúng widget cũ khi không có gì đổi, để Flutter khỏi dựng lại cả
  /// khung chat mỗi lần danh sách kênh cập nhật.
  Widget? _chatFor(Channel? selected, bool wide) {
    if (selected == null) return _chat = _chatKey = null;
    final parent = _byId(selected.parentId);
    final key = (selected, parent, _jumpTo, wide);
    if (_chatKey == key) return _chat;
    _chatKey = key;
    return _chat = ChatView(
      // Đổi key để mở lại đúng chỗ khi bấm một kết quả tìm kiếm khác.
      key: ValueKey('${selected.id}/${_jumpTo?.id}'),
      channel: selected,
      parent: parent,
      store: widget.store,
      uploads: _uploads,
      uploaded: _uploaded.stream,
      actions: _actions,
      jumpTo: _jumpTo,
      onActivity: _onActivity,
      onOpenItem: (item) => _byId(item.channelId) == null
          ? showMessage(context, 'Mục này nằm ở kênh đã xóa')
          : _open(item.channelId, item),
      onBack: wide ? null : () => _open(null),
      onEdit: () => _edit(selected),
      onChannelMenu: (position) => _channelMenu(selected, position),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final selected = _byId(_selectedId);
    final chat = _chatFor(selected, wide);
    final home = switch (_tab) {
      1 when isMobile => _vault(),
      2 when isMobile => _settings(),
      _ => ListenableBuilder(
          listenable: _sideChanged, builder: (_, _) => _sidebar()),
    };
    final list = !isMobile
        ? home
        : Stack(children: [
            AnimatedSwitcher(
                duration: Motion.fade,
                switchInCurve: Motion.ease,
                // Trang cũ nằm yên phía sau, chỉ trang mới hiện dần lên trên.
                switchOutCurve: const Threshold(0),
                child: KeyedSubtree(key: ValueKey(_tab), child: home)),
            Align(
                alignment: Alignment.bottomCenter,
                child: Appear(
                    scale: 1,
                    dy: 90,
                    duration: Motion.move,
                    child: _picked.isEmpty ? _navigation() : null)),
          ]);
    final body = wide
        ? Row(children: [
            SizedBox(width: _sideWidth, child: list),
            // Kéo vạch này để đổi bề rộng danh sách.
            MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragUpdate: (d) => setState(() => _sideWidth =
                    (_sideWidth + d.delta.dx).clamp(260, 480).toDouble()),
                child: const SizedBox(
                    width: 3, height: double.infinity, child: VerticalDivider()),
              ),
            ),
            Expanded(
                child: chat ??
                    const Wallpaper(
                        child: Center(
                            child: ServicePill('Chọn một kênh để bắt đầu')))),
          ])
        : NotificationListener<NavigationNotification>(
            onNotification: (n) {
              if (n.canHandlePop != _inner) {
                setState(() => _inner = n.canHandlePop);
              }
              return false;
            },
            child: Navigator(
              key: _pages,
              observers: [_heroes],
              pages: [
                TgPage<void>(key: const ValueKey('list'), child: list),
                if (chat != null)
                  TgPage<void>(key: _chatPage, child: chat),
              ],
              onDidRemovePage: (page) {
                // Vuốt hoặc bấm quay lại, chứ không phải đóng từ trong app.
                if (page.key == _chatPage && _selectedId != null) _open(null);
              },
            ),
          );
    return PopScope(
      canPop: (wide || !_inner && chat == null) &&
          !_showArchived &&
          _groupId == null &&
          _tab == 0 &&
          _picked.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // Hỏi trang bên trong trước: nó có thể đang chọn tin hoặc đang tìm.
        !wide && (_inner || chat != null)
            ? _pages.currentState?.maybePop()
            : _back();
      },
      child: Scaffold(
        key: _root,
        drawer: isMobile ? null : _drawer(),
        drawerEnableOpenDragGesture: false,
        body: body,
      ),
    );
  }

  void _back() => setState(() {
        if (_picked.isNotEmpty) {
          _picked.clear();
        } else if (_tab != 0) {
          _tab = 0;
        } else if (_showArchived) {
          _showArchived = false;
        } else {
          _groupId = null;
        }
      });

  Widget _settings() => SettingsPage(
      store: widget.store,
      account: widget.account,
      sync: widget.sync,
      onExpired: widget.onExpired,
      onSignOut: _signOut);

  Future<void> _openSettings() async {
    await showTgDialog<void>(
      context: context,
      builder: (_) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: SizedBox(width: 420, height: 660, child: _settings()),
      ),
    );
    if (!mounted) return;
    setState(() {});
    // Có thể vừa nhập thêm kênh.
    if (TelegramImport.current != null) _live == null ? _load() : _sync();
  }

  Widget _vault({VoidCallback? onLeave}) => ChannelInfo(
      store: widget.store,
      actions: _actions,
      onShowInChat: (item) {
        onLeave?.call();
        _tab = 0;
        _open(item.channelId, item);
      });

  Widget _navigation() {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Pill(
          radius: 32,
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Stack(children: [
              // Nền của thẻ đang mở trượt sang thẻ vừa bấm.
              AnimatedPositioned(
                duration: const Duration(milliseconds: 320),
                curve: Motion.quint,
                left: 92.0 * _tab,
                top: 0,
                bottom: 0,
                width: 92,
                child: DecoratedBox(
                    decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(28),
                        color: scheme.primary.withValues(alpha: .15))),
              ),
              Row(mainAxisSize: MainAxisSize.min, children: [
              for (final (i, (icon, active, label)) in const [
                (AppIcons.chatsCircle, AppIcons.chatsCircleFill, 'Kênh'),
                (AppIcons.images, AppIcons.imagesFill, 'Kho'),
                (AppIcons.gearSix, AppIcons.gearSixFill, 'Cài đặt'),
              ].indexed)
                InkWell(
                  borderRadius: BorderRadius.circular(28),
                  onTap: () {
                    // Có thể vừa nhập hoặc đổi thiết lập ở thẻ khác.
                    if (_tab == 0 && i == 0) _groupId = null;
                    setState(() => _tab = i);
                  },
                  child: SizedBox(
                    width: 92,
                    height: 48,
                    child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                      AnimatedSwitcher(
                        duration: Motion.fade,
                        child: Icon(i == _tab ? active : icon,
                            key: ValueKey(i == _tab),
                            color: i == _tab ? scheme.primary : null),
                      ),
                      Text(label,
                          textScaler: TextScaler.noScaling,
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: i == _tab ? scheme.primary : null)),
                    ]),
                  ),
                ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _drawer() {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    Widget item(IconData icon, String label, VoidCallback onTap) => ListTile(
          leading: Icon(icon),
          title: Text(label,
              style: const TextStyle(
                  fontSize: 14, fontWeight: FontWeight.w600)),
          onTap: () {
            _root.currentState?.closeDrawer();
            onTap();
          },
        );
    return Drawer(
      width: 280,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 22, 20, 12),
          child: GradientCircle(
              colors: [Color(0xFF72D5FD), Color(0xFF2A9EF1)],
              size: 48,
              child: Icon(AppIcons.userFill)),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Text(widget.account,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600)),
        ),
        const SizedBox(height: 14),
        const Divider(),
        item(AppIcons.megaphoneSimple, 'Kênh mới', () {
          setState(() => _groupId = null);
          _create();
        }),
        item(AppIcons.images, 'Kho chung', () {
          Navigator.push(
              context,
              TgPageRoute<void>(
                  builder: (context) =>
                      _vault(onLeave: () => Navigator.pop(context))));
        }),
        item(
            AppIcons.archive,
            'Đã lưu trữ',
            () => setState(() {
                  _groupId = null;
                  _showArchived = true;
                })),
        item(AppIcons.gearSix, 'Cài đặt', _openSettings),
        if (Prefs.instance.hasPin)
          item(AppIcons.lockSimple, 'Khóa app', LockGate.lock),
        SwitchListTile(
          secondary: const Icon(AppIcons.moon),
          title: const Text('Chế độ tối',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          value: dark,
          onChanged: (on) => ThemeReveal.run(() => Prefs.instance.themeMode =
              on ? ThemeMode.dark : ThemeMode.light),
        ),
        const Spacer(),
        Padding(
          padding: const EdgeInsets.all(20),
          child: Text('Super Note\nDữ liệu lưu trên Google Drive của bạn',
              style:
                  TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
        ),
      ]),
    );
  }

  Widget _menuButton() => IconButton(
      tooltip: 'Menu',
      onPressed: () => _root.currentState?.openDrawer(),
      icon: const Icon(AppIcons.list));

  Widget _searchField() {
    final scheme = Theme.of(context).colorScheme;
    return TextField(
      controller: _search,
      focusNode: _searchFocus,
      onChanged: _onSearch,
      style: TextStyle(fontSize: isMobile ? 16 : 14),
      textAlignVertical: TextAlignVertical.center,
      decoration: InputDecoration(
        constraints: BoxConstraints(minHeight: tg.search),
        hintText: 'Tìm kiếm',
        hintStyle: TextStyle(color: scheme.onSurfaceVariant),
        prefixIcon: isMobile
            ? Icon(AppIcons.magnifyingGlass, color: scheme.onSurfaceVariant)
            : null,
        suffixIcon: _results == null
            ? null
            : IconButton(
                tooltip: 'Xóa tìm kiếm',
                onPressed: _clearSearch,
                icon: const Icon(AppIcons.x, size: 18)),
        filled: true,
        fillColor: scheme.surfaceContainerHighest,
        isDense: true,
        contentPadding: EdgeInsets.symmetric(
            horizontal: 16, vertical: isMobile ? 12 : 8),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(24),
            borderSide: BorderSide.none),
      ),
    );
  }

  Widget _title(String text, [String? subtitle]) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: isMobile ? 18 : 14.5,
                    fontWeight: FontWeight.w600)),
            if (subtitle != null)
              Text(subtitle,
                  style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ]);

  Widget _header() {
    final group = _group;
    Widget bar(List<Widget> children) => SizedBox(
        height: isMobile ? 60 : 54,
        child: Row(children: children));
    if (_picked.isNotEmpty) {
      final chosen = [
        for (final c in _channels!) if (_picked.contains(c.id)) c
      ];
      Future<void> all(Future<void> Function(Channel) run) async {
        setState(_picked.clear);
        for (final c in chosen) {
          if (mounted) await run(c);
        }
      }

      final pin = chosen.any((c) => !c.pinned);
      final archive = chosen.any((c) => !c.archived);
      return bar([
        IconButton(
            tooltip: 'Bỏ chọn',
            onPressed: () => setState(_picked.clear),
            icon: const Icon(AppIcons.x)),
        Expanded(child: _title('${_picked.length}')),
        IconButton(
            tooltip: pin ? 'Ghim' : 'Bỏ ghim',
            onPressed: () => all((c) => _update(c.copyWith(pinned: pin))),
            icon: Icon(pin ? AppIcons.pushPin : AppIcons.pushPinFill)),
        IconButton(
            tooltip: archive ? 'Lưu trữ' : 'Bỏ lưu trữ',
            onPressed: () => all((c) => _update(c.copyWith(archived: archive))),
            icon: Icon(archive
                ? AppIcons.archive
                : AppIcons.boxArrowUp)),
        IconButton(
            tooltip: 'Xóa',
            onPressed: () => all(_delete),
            icon: const Icon(AppIcons.trash)),
        if (chosen.length == 1)
          Builder(
            builder: (context) => IconButton(
                tooltip: 'Thêm',
                onPressed: () {
                  final box = context.findRenderObject()! as RenderBox;
                  final at =
                      box.localToGlobal(box.size.bottomRight(Offset.zero));
                  setState(_picked.clear);
                  _channelMenu(chosen.single, at);
                },
                icon: const Icon(AppIcons.dotsThreeVertical)),
          ),
      ]);
    }
    if (_showArchived) {
      return bar([BackButton(onPressed: _back), _title('Đã lưu trữ')]);
    }
    if (group != null) {
      return bar([
        BackButton(onPressed: _back),
        if (isMobile) ...[
          ChannelAvatar(group, size: 40, square: true),
          const SizedBox(width: 12),
        ],
        Expanded(
            child: _title(group.name, '${_topicsOf(group).length} chủ đề')),
        if (isMobile)
          IconButton(
              tooltip: 'Tìm kiếm',
              onPressed: () {
                setState(() => _groupId = null);
                _searchFocus.requestFocus();
              },
              icon: const Icon(AppIcons.magnifyingGlass)),
        Builder(
          builder: (context) => IconButton(
              tooltip: 'Tùy chọn nhóm',
              onPressed: () {
                final box = context.findRenderObject()! as RenderBox;
                _channelMenu(
                    group, box.localToGlobal(box.size.bottomRight(Offset.zero)));
              },
              icon: const Icon(AppIcons.dotsThreeVertical)),
        ),
      ]);
    }
    if (!isMobile) {
      return bar([
        if (_folders.isEmpty) _menuButton() else const SizedBox(width: 10),
        Expanded(child: _searchField()),
        IconButton(
            tooltip: 'Kênh mới',
            onPressed: _create,
            icon: const Icon(AppIcons.notePencil, size: 20)),
      ]);
    }
    return Column(children: [
      SizedBox(
        height: 52,
        child: Row(children: [
          const SizedBox(width: 18),
          const Expanded(
              child: Text('Super Note',
                  style:
                      TextStyle(fontSize: 22, fontWeight: FontWeight.w700))),
          if (Prefs.instance.hasPin)
            IconButton(
                tooltip: 'Khóa app',
                onPressed: LockGate.lock,
                icon: const Icon(AppIcons.lockSimpleOpen)),
        ]),
      ),
      Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: _searchField()),
    ]);
  }

  Widget _sidebar() {
    final scheme = Theme.of(context).colorScheme;
    final results = _results;
    final place = (_groupId, _showArchived, results != null);
    // Vào nhóm thì danh sách mới trượt từ phải sang, trở ra thì ngược lại.
    final content = AnimatedSwitcher(
      duration: Motion.move,
      switchInCurve: Motion.quint,
      switchOutCurve: Motion.quint.flipped,
      transitionBuilder: (child, animation) {
        final deep = child.key != const ValueKey((null, false, false));
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(
              position: Tween(
                      begin: Offset(results != null ? 0 : deep ? .25 : -.1, 0),
                      end: Offset.zero)
                  .animate(animation),
              child: child),
        );
      },
      child: KeyedSubtree(
          key: ValueKey(place),
          child: results != null ? _resultList(results) : _channelList()),
    );
    final strip = _channels == null
        ? null
        : _group != null
            ? _avatarStrip()
            : !isMobile && _folders.isNotEmpty
                ? _folderStrip()
                : null;
    return Scaffold(
      floatingActionButton: !isMobile ||
              _results != null ||
              _channels == null ||
              _picked.isNotEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.only(bottom: 70),
              child: FloatingActionButton(
                  heroTag: null,
                  tooltip: _groupId == null ? 'Kênh mới' : 'Chủ đề mới',
                  onPressed: _create,
                  child: Icon(_groupId == null
                      ? AppIcons.pencilSimpleFill
                      : AppIcons.notePencilFill)),
            ),
      body: IconTheme.merge(
        data: IconThemeData(color: scheme.onSurfaceVariant),
        child: SafeArea(
          bottom: false,
          child: isMobile
              ? Column(children: [
                  SwapBar(
                      child: KeyedSubtree(
                          key: ValueKey(
                              (_picked.isNotEmpty, _groupId, _showArchived)),
                          child: _header())),
                  NowPlayingBar(
                      onOpen: (item) => _open(item.channelId, item)),
                  Expanded(
                      child: Row(children: [
                    AnimatedSize(
                        duration: Motion.move,
                        curve: Motion.quint,
                        alignment: Alignment.centerLeft,
                        child: strip ??
                            const SizedBox(width: 0, height: double.infinity)),
                    Expanded(child: content),
                  ])),
                ])
              : Row(children: [
                  ?strip,
                  Expanded(
                      child: Column(children: [
                    _header(),
                    Expanded(child: content),
                  ])),
                ]),
        ),
      ),
    );
  }

  /// Khi mở một nhóm chủ đề, các kênh khác thu lại thành dải ảnh đại diện.
  Widget _avatarStrip() {
    final scheme = Theme.of(context).colorScheme;
    final roots = _sorted(_channels!
        .where((c) => c.parentId == null && (!c.archived || c.id == _groupId)));
    final size = isMobile ? 54.0 : 42.0;
    final current = _byId(_selectedId);
    return Container(
      width: size + 20,
      color: scheme.surfaceContainerHighest,
      child: ListView(children: [
        if (!isMobile) SizedBox(height: 54, child: _menuButton()),
        for (final c in roots)
          Tooltip(
            message: c.name,
            child: InkWell(
              onTap: () => _isGroup(c)
                  ? setState(() => _groupId = c.id)
                  : _open(c.id),
              onSecondaryTapUp: (d) => _channelMenu(c, d.globalPosition),
              child: ColoredBox(
                color: !isMobile && current?.id == c.id && c.id != _groupId
                    ? TgColors.of(context).selected
                    : Colors.transparent,
                child: SizedBox(
                  height: size + 14,
                  child: Row(children: [
                    // Vạch đánh dấu nhóm đang mở.
                    Container(
                        width: 4,
                        height: size - 8,
                        decoration: BoxDecoration(
                            color: c.id == _groupId ? scheme.primary : null,
                            borderRadius: const BorderRadius.horizontal(
                                right: Radius.circular(4)))),
                    const SizedBox(width: 6),
                    ChannelAvatar(c, size: size, square: _isGroup(c)),
                  ]),
                ),
              ),
            ),
          ),
      ]),
    );
  }

  List<String?> get _folderOrder => [null, ..._folders.toList()..sort()];

  Widget _folderStrip() {
    final colors = TgColors.of(context);
    return Container(
      width: 72,
      color: colors.strip,
      child: ListView(children: [
        SizedBox(
            height: 54,
            child: IconTheme.merge(
                data: IconThemeData(color: colors.stripText),
                child: _menuButton())),
        for (final folder in _folderOrder)
          InkWell(
            onTap: () => setState(() => _folder = folder),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
              color: folder == _folder ? Colors.white10 : null,
              child: Column(children: [
                Icon(
                    folder == null
                        ? AppIcons.chatsCircleFill
                        : AppIcons.folderFill,
                    size: 28,
                    color: folder == _folder
                        ? colors.stripActive
                        : colors.stripText),
                const SizedBox(height: 2),
                Text(folder ?? 'Tất cả',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: folder == _folder
                            ? colors.stripActive
                            : colors.stripText)),
              ]),
            ),
          ),
      ]),
    );
  }

  /// Trang thư mục đang hiện, có phần lẻ khi đang vuốt giữa hai trang.
  late final _folderAt =
      ValueNotifier(max(0, _folderOrder.indexOf(_folder)).toDouble());

  Widget _channelList() {
    final all = _channels;
    if (all == null) {
      return _error == null
          ? const Center(child: CircularProgressIndicator())
          : ErrorRetry(error: _error!, onRetry: _load);
    }
    if (all.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
              'Chưa có kênh nào.\nBấm nút bút chì để tạo kênh đầu tiên.',
              textAlign: TextAlign.center),
        ),
      );
    }
    // Vuốt ngang giữa các thư mục, như Telegram trên điện thoại.
    final tabs = isMobile &&
        _folders.isNotEmpty &&
        !_showArchived &&
        _groupId == null;
    if (!tabs) return _channelsIn(all, _folder);
    final order = _folderOrder;
    return Column(children: [
      _FolderTabs(
          key: ValueKey('thẻ ${order.join('/')}'),
          folders: order,
          at: _folderAt,
          onTap: (folder) => setState(() => _folder = folder)),
      Expanded(
        child: _FolderPages(
            key: ValueKey(order.join('/')),
            at: _folderAt,
            folders: order,
            current: _folder,
            onChanged: (folder) => setState(() => _folder = folder),
            builder: (folder) => _channelsIn(all, folder)),
      ),
    ]);
  }

  Widget _channelsIn(List<Channel> all, String? folder) {
    final group = _group;
    final channels = all.where((c) => c.parentId == _groupId).toList();
    final archived = channels.where((c) => c.archived).toList();
    final visible = _sorted(channels.where((c) =>
        c.archived == _showArchived &&
        (_showArchived ||
            group != null ||
            folder == null ||
            c.folders.contains(folder))));
    final archiveRow = archived.isNotEmpty &&
        !_showArchived &&
        (folder == null || group != null);
    final general = group != null && !_showArchived;
    final places = {for (final (i, c) in visible.indexed) c.id: i};
    return RefreshIndicator(
          onRefresh: () => _live == null ? _load() : _sync(asked: true),
          child: ListView.builder(
            // Quay lại từ một kênh thì vẫn ở đúng chỗ đang cuộn.
            key: PageStorageKey('$_groupId/$folder/$_showArchived'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.only(bottom: isMobile ? 150 : 8),
            // Kênh đổi thứ tự thì dời dòng cũ, khỏi dàn lại chữ mọi dòng.
            findChildIndexCallback: (key) {
              final at = places[(key as ValueKey<String>).value];
              return at == null ? null : at + (archiveRow ? 1 : 0);
            },
            itemCount: visible.length + (archiveRow ? 1 : 0) + (general ? 1 : 0),
            itemBuilder: (_, index) {
              final i = archiveRow ? index - 1 : index;
              if (i >= 0 && i < visible.length) {
                return KeyedSubtree(
                    key: ValueKey(visible[i].id),
                    child: MovingRow(
                        index: index,
                        child:
                            _swipeable(visible[i], _channelTile(visible[i]))));
              }
              // Mục gửi thẳng vào kênh, không thuộc chủ đề nào.
              if (i >= 0) return _channelTile(group!, general: true);
              return _row(
                avatar: GradientCircle(
                    colors: const [Color(0xFFB8C2CC), Color(0xFF9AA6B2)],
                    size: tg.avatar,
                    child: const Icon(AppIcons.archiveFill)),
                title: 'Đã lưu trữ',
                lines: [
                  Text(archived.take(20).map((c) => c.name).join(', '),
                      maxLines: 1, overflow: TextOverflow.ellipsis)
                ],
                onTap: () => setState(() => _showArchived = true),
              );
            },
          ),
        );
  }

  /// Vuốt dòng sang trái để lưu trữ. Khi đã có thư mục thì vuốt ngang là chuyển
  /// thư mục, giống cách Telegram chọn.
  Widget _swipeable(Channel c, Widget tile) {
    if (!isMobile ||
        _picked.isNotEmpty ||
        _folders.isNotEmpty && !_showArchived && _groupId == null) {
      return tile;
    }
    return Dismissible(
      key: ValueKey('vuốt ${c.id}'),
      direction: DismissDirection.endToStart,
      dismissThresholds: const {DismissDirection.endToStart: .35},
      background: ColoredBox(
        color: const Color(0xFF66A9E0),
        child: Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 26),
            child: Icon(c.archived ? AppIcons.boxArrowUp : AppIcons.archiveFill,
                color: Colors.white),
          ),
        ),
      ),
      // Dòng trượt về chỗ cũ rồi mới rời danh sách khi Drive đã nhận.
      confirmDismiss: (_) async {
        HapticFeedback.lightImpact();
        unawaited(_archive(c));
        return false;
      },
      child: tile,
    );
  }

  Future<void> _archive(Channel c) async {
    final archived = !c.archived;
    await _update(c.copyWith(archived: archived));
    if (!mounted || _byId(c.id)?.archived != archived) return;
    showUndo(context, archived ? 'Đã lưu trữ kênh' : 'Đã bỏ lưu trữ', () async {
      final now = _byId(c.id);
      if (now != null) await _update(now.copyWith(archived: !archived));
    });
  }

  /// Một dòng của danh sách kênh; [selected] thì chữ trắng trên nền xanh.
  Widget _row({
    Widget? avatar,
    Widget? icon,
    required String title,
    required List<Widget> lines,
    Widget? time,
    bool pinned = false,
    bool selected = false,
    bool compact = false,
    required VoidCallback onTap,
    void Function(Offset)? onMenu,
    VoidCallback? onLongPress,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final hint = selected ? Colors.white : scheme.onSurfaceVariant;
    final body = IconTheme.merge(
      data: IconThemeData(color: hint),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (avatar != null) ...[avatar, SizedBox(width: tg.rowGap)],
        Expanded(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 2),
                Row(children: [
                  if (icon != null) ...[icon, const SizedBox(width: 6)],
                  Expanded(
                    child: Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: tg.name,
                            fontWeight: FontWeight.w600,
                            color: selected ? Colors.white : null)),
                  ),
                  if (time != null) ...[const SizedBox(width: 6), time],
                ]),
                const SizedBox(height: 3),
                DefaultTextStyle.merge(
                  style: TextStyle(fontSize: tg.preview, color: hint),
                  child: Row(children: [
                    Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: lines)),
                    if (pinned)
                      Icon(AppIcons.pushPinFill, size: 15, color: hint),
                  ]),
                ),
              ]),
        ),
      ]),
    );
    return Material(
      color: selected ? TgColors.of(context).selected : Colors.transparent,
      shape: !isMobile
          ? null
          : _RowDivider(scheme.outlineVariant, compact ? 0 : tg.textStart),
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTapUp:
            onMenu == null ? null : (d) => onMenu(d.globalPosition),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: compact ? 0 : tg.row),
          child: Padding(
              padding: EdgeInsets.fromLTRB(
                  compact && isMobile ? 14 : tg.rowInset,
                  7,
                  isMobile ? 14 : 10,
                  7),
              child: Align(
                  alignment: Alignment.centerLeft,
                  heightFactor: 1,
                  child: body)),
        ),
      ),
    );
  }

  /// Dòng xem trước: ảnh nhỏ rồi chữ; không có chữ thì ghi loại bằng màu nhấn.
  Widget _preview(Item? item, {required bool selected}) {
    if (item == null) return const Text('Chưa có gì', maxLines: 1);
    final scheme = Theme.of(context).colorScheme;
    final plain = item.kind.isText || item.body.isNotEmpty;
    return Row(children: [
      if (item.kind.isVisual) ...[
        ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: SizedBox.square(
                dimension: 18,
                child: MediaThumb(item: item, store: widget.store))),
        const SizedBox(width: 5),
      ],
      Expanded(
        child: Text(
            item.kind.isVisual && plain
                ? captionOf(item)
                : summaryOf(item),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                color: plain || selected ? null : scheme.primary)),
      ),
    ]);
  }

  /// Dòng đã dựng của từng kênh, kèm mọi thứ quyết định nó trông ra sao.
  final _tiles = <String, (Object, Widget)>{};

  Widget _channelTile(Channel c, {bool general = false}) {
    final scheme = Theme.of(context).colorScheme;
    final isGroup = !general && _isGroup(c);
    final compact = _groupId != null;
    final latest = isGroup ? _latestOf(c) : _latest[c.id];
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final selected = wide &&
        c.id == _selectedId &&
        (!isGroup || _latest[c.id] != null || _topicsOf(c).isEmpty);
    final draft =
        c.id == _selectedId ? '' : Prefs.instance.draft(c.id).trim();
    final hint = selected ? Colors.white : scheme.onSurfaceVariant;
    final topics = isGroup ? _sorted(_topicsOf(c)) : const <Channel>[];
    void pick() => setState(() => _picked.contains(c.id)
        ? _picked.remove(c.id)
        : _picked.add(c.id));
    final topicLine =
        topics.take(4).map((t) => '${t.emoji} ${t.name}').join('  ');
    final time = latest == null ? '' : formatListTime(latest.createdAt);
    // Không có gì đổi thì trả lại đúng widget cũ, Flutter sẽ bỏ qua dòng này.
    final look = (
      (c, latest, _latest.containsKey(c.id), topicLine, time, draft),
      (general, isGroup, compact, selected),
      (_picked.contains(c.id), _picked.isEmpty),
      (Theme.of(context), scheme),
    );
    final slot = general ? '#${c.id}' : c.id;
    if (_tiles[slot] case (final Object old, final Widget tile)
        when old == look) {
      return tile;
    }
    final tile = _row(
      compact: compact,
      selected: selected,
      pinned: c.pinned && !general,
      avatar: compact
          ? null
          : Stack(clipBehavior: Clip.none, children: [
              ChannelAvatar(c, size: tg.avatar, square: isGroup),
              Positioned(
                  right: -3,
                  bottom: -3,
                  child: Appear(
                      scale: 0,
                      duration: Motion.fade,
                      curve: const Overshoot(1),
                      child:
                          _picked.contains(c.id) ? const _Picked() : null)),
            ]),
      icon: _picked.contains(c.id) && compact
          ? const _Picked()
          : compact
              ? general
                  ? const Icon(AppIcons.hash, size: 19)
                  : Text(c.emoji, style: const TextStyle(fontSize: 16))
              : null,
      title: general ? 'Chung' : c.name,
      time: latest == null
          ? null
          : Row(mainAxisSize: MainAxisSize.min, children: [
              if (latest.sender == null)
                Icon(AppIcons.checks,
                    size: 16,
                    color: selected ? Colors.white : TgColors.of(context).meta),
              const SizedBox(width: 3),
              Text(time, style: TextStyle(fontSize: tg.time, color: hint)),
            ]),
      lines: [
        if (topics.isNotEmpty)
          Text(topicLine,
              maxLines: 1, overflow: TextOverflow.ellipsis),
        if (draft.isNotEmpty)
          Text.rich(
              TextSpan(children: [
                TextSpan(
                    text: 'Nháp: ', style: TextStyle(color: scheme.error)),
                TextSpan(text: draft.replaceAll('\n', ' ')),
              ]),
              maxLines: 1,
              overflow: TextOverflow.ellipsis)
        else
          // Chưa tải xong thì để trống, không báo nhầm là chưa có gì.
          latest == null && !_latest.containsKey(c.id)
              ? const Text('')
              : _preview(latest, selected: selected),
      ],
      onTap: _picked.isNotEmpty
          ? general
              ? () {}
              : pick
          : isGroup
              ? () => setState(() => _groupId = c.id)
              : () => _open(c.id),
      onLongPress: isMobile && !general ? pick : null,
      onMenu: general ? null : (at) => _channelMenu(c, at),
    );
    _tiles[slot] = (look, tile);
    return tile;
  }

  Widget _resultList(Feed feed) => ListenableBuilder(
        listenable: feed,
        builder: (context, _) {
          if (feed.error != null && feed.items.isEmpty) {
            return ErrorRetry(error: feed.error!, onRetry: feed.loadMore);
          }
          if (feed.isEmpty) {
            return const Center(child: Text('Không tìm thấy gì.'));
          }
          final names = {for (final c in _channels ?? <Channel>[]) c.id: c};
          return ListView(children: [
            for (final item in feed.items)
              _row(
                avatar: names[item.channelId] == null
                    ? null
                    : ChannelAvatar(names[item.channelId]!,
                        size: tg.avatar),
                title: [
                  ?names[names[item.channelId]?.parentId]?.name,
                  names[item.channelId]?.name ?? '',
                ].join(' › '),
                time: Text(formatListTime(item.createdAt),
                    style: TextStyle(fontSize: tg.time)),
                lines: [
                  Text(item.kind.isText ? summaryOf(item) : item.name,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ],
                onTap: () => names.containsKey(item.channelId)
                    ? _open(item.channelId, item)
                    : _actions.open(context, item),
              ),
            if (feed.loading)
              const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(child: CircularProgressIndicator()))
            else if (feed.hasMore)
              TextButton(
                  onPressed: feed.loadMore, child: const Text('Xem thêm')),
          ]);
        },
      );
}

/// Đường kẻ dưới mỗi dòng, bắt đầu từ chỗ có chữ.
class _RowDivider extends Border {
  _RowDivider(Color color, this.indent)
      : super(bottom: BorderSide(color: color, width: .6));
  final double indent;

  @override
  void paint(Canvas canvas, Rect rect,
          {TextDirection? textDirection,
          BoxShape shape = BoxShape.rectangle,
          BorderRadius? borderRadius}) =>
      canvas.drawLine(rect.bottomLeft + Offset(indent, -.3),
          rect.bottomRight - const Offset(0, .3), bottom.toPaint());
}

/// Hàng thẻ thư mục; nền của thẻ đang chọn chạy theo ngón tay.
class _FolderTabs extends StatefulWidget {
  const _FolderTabs(
      {super.key,
      required this.folders,
      required this.at,
      required this.onTap});
  final List<String?> folders;
  final ValueNotifier<double> at;
  final void Function(String?) onTap;

  @override
  State<_FolderTabs> createState() => _FolderTabsState();
}

class _FolderTabsState extends State<_FolderTabs> {
  late final _keys = [for (final _ in widget.folders) GlobalKey()];

  @override
  void initState() {
    super.initState();
    widget.at.addListener(_follow);
  }

  @override
  void dispose() {
    widget.at.removeListener(_follow);
    super.dispose();
  }

  /// Giữ thẻ đang mở trong tầm nhìn khi có nhiều thư mục.
  void _follow() {
    final at = widget.at.value;
    if (at != at.roundToDouble() || at >= _keys.length) return;
    final tab = _keys[at.round()].currentContext;
    if (tab != null) {
      Scrollable.ensureVisible(tab,
          alignment: .5, duration: Motion.fade, curve: Motion.ease);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      child: CustomPaint(
        painter: _TabMark(
            widget.at, _keys, scheme.primary.withValues(alpha: .15)),
        child: ValueListenableBuilder(
          valueListenable: widget.at,
          builder: (_, at, _) => Row(children: [
            for (final (i, folder) in widget.folders.indexed)
              InkWell(
                key: _keys[i],
                borderRadius: BorderRadius.circular(18),
                onTap: () => widget.onTap(folder),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Text(folder ?? 'Tất cả',
                      style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: Color.lerp(
                              scheme.primary,
                              scheme.onSurfaceVariant,
                              (at - i).abs().clamp(0, 1).toDouble()))),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

class _TabMark extends CustomPainter {
  _TabMark(this.at, this.tabs, this.color) : super(repaint: at);
  final ValueNotifier<double> at;
  final List<GlobalKey> tabs;
  final Color color;

  Rect? _rect(int i) {
    final box = tabs[i].currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    final place = box.parentData;
    return place is! FlexParentData ? null : place.offset & box.size;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final i = at.value.floor().clamp(0, tabs.length - 1);
    final next = min(i + 1, tabs.length - 1);
    final rect = Rect.lerp(_rect(i), _rect(next), at.value - i);
    if (rect == null) return;
    canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(18)),
        Paint()..color = color);
  }

  @override
  bool shouldRepaint(_TabMark old) => old.color != color || old.tabs != tabs;
}

/// Các thư mục đặt cạnh nhau, vuốt ngang để chuyển.
class _FolderPages extends StatefulWidget {
  const _FolderPages(
      {super.key,
      required this.at,
      required this.folders,
      required this.current,
      required this.onChanged,
      required this.builder});
  final ValueNotifier<double> at;
  final List<String?> folders;
  final String? current;
  final void Function(String?) onChanged;
  final Widget Function(String?) builder;

  @override
  State<_FolderPages> createState() => _FolderPagesState();
}

class _FolderPagesState extends State<_FolderPages> {
  late final PageController _pages = PageController(initialPage: _at)
    ..addListener(() => widget.at.value = _pages.page ?? widget.at.value);

  /// Đang tự trượt tới thư mục vừa bấm: bỏ qua các trang lướt ngang.
  bool _moving = false;
  int get _at => widget.folders.indexOf(widget.current).clamp(0, 1 << 20);

  @override
  void initState() {
    super.initState();
    // Danh sách thư mục vừa đổi: thẻ sáng phải khớp với trang đang mở.
    final at = _at.toDouble();
    scheduleMicrotask(() {
      if (mounted) widget.at.value = at;
    });
  }

  @override
  void didUpdateWidget(_FolderPages old) {
    super.didUpdateWidget(old);
    if (!_pages.hasClients || _pages.page?.round() == _at) return;
    _moving = true;
    _pages
        .animateToPage(_at,
            duration: const Duration(milliseconds: 320), curve: Motion.quint)
        .whenComplete(() => _moving = false);
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PageView.builder(
        controller: _pages,
        itemCount: widget.folders.length,
        onPageChanged: (i) {
          if (!_moving) widget.onChanged(widget.folders[i]);
        },
        itemBuilder: (_, i) => widget.builder(widget.folders[i]),
      );
}

class _Picked extends StatelessWidget {
  const _Picked();

  @override
  Widget build(BuildContext context) => Container(
        width: 22,
        height: 22,
        decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0xFF5DC44F),
            border: Border.all(
                color: Theme.of(context).colorScheme.surface, width: 2)),
        child: const Icon(AppIcons.check, size: 13, color: Colors.white),
      );
}

class ErrorRetry extends StatelessWidget {
  const ErrorRetry({super.key, required this.error, required this.onRetry});
  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Không tải được: $error', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: onRetry, child: const Text('Thử lại')),
          ]),
        ),
      );
}
