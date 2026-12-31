import 'dart:async';

import 'package:collection/collection.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/google_auth.dart';
import '../data/feed.dart';
import '../data/models.dart';
import '../data/note_store.dart';
import '../data/telegram_import.dart';
import '../data/uploads.dart';
import '../platform/share_in.dart';
import '../prefs.dart';
import 'chat_view.dart';
import 'dialogs.dart';
import 'item_actions.dart';
import 'item_bubble.dart';
import 'lock_gate.dart';
import 'settings_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.store,
    required this.account,
    required this.onExpired,
    required this.onSignOut,
  });

  final NoteStore store;
  final String account;
  final VoidCallback onExpired;
  final Future<void> Function() onSignOut;

  @override
  State<HomePage> createState() => _HomePageState();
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

  /// Mục mới nhất của mỗi kênh, để xem trước và sắp xếp.
  final _latest = <String, Item?>{};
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
      });
  late final _actions = ItemActions(
    store: widget.store,
    channels: () => _sorted(_channels ?? const []),
    onExpired: widget.onExpired,
    onChanged: () => _loadLatest(force: true),
  );
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () {
      _load();
      _takeShared();
    });
    _load().then((_) => _takeShared());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _debounce?.cancel();
    _results?.dispose();
    _search.dispose();
    _uploaded.close();
    _uploads.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final channels = await widget.store.channels();
      if (!mounted) return;
      setState(() {
        _channels = channels;
        _error = null;
        if (!channels.any((c) => c.id == _selectedId)) _selectedId = null;
        if (!channels.any((c) => c.id == _groupId)) _groupId = null;
        if (!_folders.contains(_folder)) _folder = null;
      });
      unawaited(_loadLatest());
    } catch (e) {
      if (!mounted) return;
      if (e is SignInRequired) widget.onExpired();
      setState(() => _error = e);
    }
  }

  Set<String> get _folders =>
      {for (final c in _channels ?? <Channel>[]) ...c.folders};

  List<Channel> _topicsOf(Channel c) =>
      [for (final t in _channels ?? <Channel>[]) if (t.parentId == c.id) t];

  bool _isGroup(Channel c) => c.topics || _topicsOf(c).isNotEmpty;

  /// Mục mới nhất của kênh, tính cả các chủ đề bên trong.
  Item? _latestOf(Channel c) {
    Item? newest = _latest[c.id];
    for (final t in _topicsOf(c)) {
      final item = _latest[t.id];
      if (item == null) continue;
      if (newest == null || item.createdAt.isAfter(newest.createdAt)) {
        newest = item;
      }
    }
    return newest;
  }

  List<Channel> _sorted(Iterable<Channel> channels) {
    final times = {
      for (final c in channels)
        c.id: _latestOf(c)?.createdAt ?? DateTime(1970)
    };
    DateTime last(Channel c) => times[c.id]!;
    return channels.toList()
      ..sort((a, b) {
        if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
        final byTime = last(b).compareTo(last(a));
        return byTime != 0 ? byTime : a.name.compareTo(b.name);
      });
  }

  Future<void> _loadLatest({bool force = false}) async {
    try {
      // Một lượt gọi thường đủ cho các kênh hay dùng.
      final recent = await widget.store.items(limit: 100);
      final found = <String, Item?>{};
      for (final item in recent.items) {
        found.putIfAbsent(item.channelId, () => item);
      }
      final ids = {for (final c in _channels ?? <Channel>[]) c.id};
      final missing = ids.where((id) =>
          !found.containsKey(id) && (force || !_latestChecked.contains(id)));
      // Chia nhỏ để hàng trăm kênh không vượt giới hạn tốc độ của Drive.
      for (final group in missing.toList().slices(10)) {
        await Future.wait([
          for (final id in group)
            widget.store.items(channelId: id, limit: 1).then(
                (page) => found[id] = page.items.firstOrNull)
        ]);
      }
      if (!mounted) return;
      setState(() {
        _latest.addAll(found);
        _latestChecked = ids;
      });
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
    setState(() => _latest[item.channelId] = item);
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
        final ok = await _actions.guard(context, () async {
          final item = await widget.store.addNote(target.id, shared.text);
          _uploaded.add(item);
          _onActivity(item);
        });
        // Lưu không được thì để lại làm bản nháp, không làm mất nội dung.
        if (!ok) Prefs.instance.setDraft(target.id, shared.text);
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
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
          position & Size.zero, Offset.zero & overlay.size),
      items: [
        for (final (value, icon, label) in [
          (
            'pin',
            channel.pinned ? Icons.push_pin : Icons.push_pin_outlined,
            channel.pinned ? 'Bỏ ghim' : 'Ghim lên đầu'
          ),
          if (channel.parentId == null) ...[
            ('folders', Icons.folder_outlined, 'Thư mục…'),
            if (_topicsOf(channel).isEmpty)
              (
                'topics',
                Icons.forum_outlined,
                channel.topics ? 'Tắt chủ đề' : 'Chia thành chủ đề'
              ),
          ],
          (
            'archive',
            channel.archived
                ? Icons.unarchive_outlined
                : Icons.archive_outlined,
            channel.archived ? 'Bỏ lưu trữ' : 'Lưu trữ'
          ),
          ('edit', Icons.edit_outlined, 'Sửa tên, biểu tượng'),
          ('delete', Icons.delete_outline, channel.parentId == null ? 'Xóa kênh' : 'Xóa chủ đề'),
        ])
          PopupMenuItem(
            value: value,
            child: Row(children: [
              Icon(icon, size: 20),
              const SizedBox(width: 12),
              Flexible(child: Text(label)),
            ]),
          ),
      ],
    );
    if (choice == null || !mounted) return;
    switch (choice) {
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
        message: _uploads.isActive
            ? 'Còn file đang tải lên, đăng xuất sẽ làm hỏng lượt tải này.'
            : 'Dữ liệu trên Drive không bị ảnh hưởng.',
        action: 'Đăng xuất');
    if (!ok) return;
    if (mounted) Navigator.popUntil(context, (route) => route.isFirst);
    await widget.onSignOut();
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final selected =
        _channels?.where((c) => c.id == _selectedId).firstOrNull;
    final chat = selected == null
        ? null
        : ChatView(
            // Đổi key để mở lại đúng chỗ khi bấm một kết quả tìm kiếm khác.
            key: ValueKey('${selected.id}/${_jumpTo?.id}'),
            channel: selected,
            store: widget.store,
            uploads: _uploads,
            uploaded: _uploaded.stream,
            actions: _actions,
            jumpTo: _jumpTo,
            onActivity: _onActivity,
            onBack: wide ? null : () => _open(null),
            onChannelMenu: (position) => _channelMenu(selected, position),
          );
    if (!wide) {
      return PopScope(
        canPop: chat == null && !_showArchived && _groupId == null,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          chat != null ? _open(null) : _back();
        },
        child: chat ?? _sidebar(context),
      );
    }
    return Scaffold(
      body: Row(children: [
        SizedBox(width: 320, child: _sidebar(context)),
        const VerticalDivider(width: 1),
        Expanded(
            child: chat ??
                const Center(child: Text('Chọn một kênh để bắt đầu'))),
      ]),
    );
  }

  void _back() => setState(() {
        if (_showArchived) {
          _showArchived = false;
        } else {
          _groupId = null;
        }
      });

  Channel? get _group =>
      _channels?.where((c) => c.id == _groupId).firstOrNull;

  Widget _sidebar(BuildContext context) => Scaffold(
        appBar: AppBar(
          leading: _showArchived || _groupId != null
              ? BackButton(onPressed: _back)
              : null,
          title: Text(_showArchived
              ? 'Đã lưu trữ'
              : _group == null
                  ? 'Super Note'
                  : '${_group!.emoji}  ${_group!.name}'),
          actions: [
            if (Prefs.instance.hasPin)
              IconButton(
                  tooltip: 'Khóa app',
                  onPressed: LockGate.lock,
                  icon: const Icon(Icons.lock_open_outlined)),
            IconButton(
              tooltip: 'Cài đặt',
              onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                      builder: (_) => SettingsPage(
                          store: widget.store,
                          account: widget.account,
                          onExpired: widget.onExpired,
                          onSignOut: _signOut))).then((_) {
                if (!mounted) return;
                setState(() {});
                // Có thể vừa nhập thêm kênh.
                if (TelegramImport.current != null) _load();
              }),
              icon: const Icon(Icons.settings_outlined),
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(60),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: TextField(
                controller: _search,
                onChanged: _onSearch,
                decoration: InputDecoration(
                  hintText: 'Tìm trong mọi kênh',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _results == null
                      ? null
                      : IconButton(
                          tooltip: 'Xóa tìm kiếm',
                          onPressed: _clearSearch,
                          icon: const Icon(Icons.close)),
                  filled: true,
                  isDense: true,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide.none),
                ),
              ),
            ),
          ),
        ),
        floatingActionButton: _results != null || _channels == null
            ? null
            : FloatingActionButton(
                tooltip: _groupId == null ? 'Kênh mới' : 'Chủ đề mới',
                onPressed: _create,
                child: const Icon(Icons.edit_outlined)),
        body: _results != null ? _resultList(_results!) : _channelList(),
      );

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
          child: Text('Chưa có kênh nào.\nBấm nút bút chì để tạo kênh đầu tiên.',
              textAlign: TextAlign.center),
        ),
      );
    }
    final group = _group;
    final channels = all.where((c) => c.parentId == _groupId).toList();
    final archived = channels.where((c) => c.archived).toList();
    final visible = _sorted(channels.where((c) =>
        c.archived == _showArchived &&
        (_showArchived ||
            group != null ||
            _folder == null || c.folders.contains(_folder))));
    return Column(children: [
      if (_folders.isNotEmpty && !_showArchived && group == null)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: Row(spacing: 6, children: [
            for (final folder in [null, ..._folders.toList()..sort()])
              ChoiceChip(
                label: Text(folder ?? 'Tất cả'),
                showCheckmark: false,
                selected: folder == _folder,
                onSelected: (_) => setState(() => _folder = folder),
              ),
          ]),
        ),
      Expanded(
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 88),
            children: [
              if (archived.isNotEmpty && !_showArchived &&
                  (_folder == null || group != null))
                ListTile(
                  leading:
                      const CircleAvatar(child: Icon(Icons.archive_outlined)),
                  title: const Text('Đã lưu trữ'),
                  subtitle: Text(archived.map((c) => c.name).join(', '),
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => setState(() => _showArchived = true),
                ),
              for (final c in visible) _channelTile(c),
              // Mục gửi thẳng vào kênh, không thuộc chủ đề nào.
              if (group != null && !_showArchived)
                _channelTile(group, general: true),
            ],
          ),
        ),
      ),
    ]);
  }

  Widget _channelTile(Channel c, {bool general = false}) {
    final scheme = Theme.of(context).colorScheme;
    final isGroup = !general && _isGroup(c);
    final latest = isGroup ? _latestOf(c) : _latest[c.id];
    final draft =
        c.id == _selectedId ? '' : Prefs.instance.draft(c.id).trim();
    void menu(Offset at) => general ? null : _channelMenu(c, at);
    return GestureDetector(
      onSecondaryTapUp: (d) => menu(d.globalPosition),
      onLongPressStart: (d) => menu(d.globalPosition),
      child: ListTile(
        selected: c.id == _selectedId,
        selectedTileColor: scheme.secondaryContainer,
        leading: CircleAvatar(
            child: Text(general ? '#' : c.emoji,
                style: const TextStyle(fontSize: 20))),
        title: Text(general ? 'Chung' : c.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: draft.isNotEmpty
            ? Text.rich(
                TextSpan(children: [
                  TextSpan(
                      text: 'Nháp: ', style: TextStyle(color: scheme.error)),
                  TextSpan(text: draft.replaceAll('\n', ' ')),
                ]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis)
            : Text(latest == null ? 'Chưa có gì' : summaryOf(latest),
                maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (isGroup) const Icon(Icons.forum_outlined, size: 14),
          if (c.pinned && !general) const Icon(Icons.push_pin, size: 14),
          if (latest != null) ...[
            const SizedBox(width: 4),
            Text(formatDay(latest.createdAt) == 'Hôm nay'
                ? formatTime(latest.createdAt)
                : formatDay(latest.createdAt)),
          ],
        ]),
        onTap: isGroup
            ? () => setState(() => _groupId = c.id)
            : () => _open(c.id),
      ),
    );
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
              ListTile(
                leading: Icon(kindIcon(item.kind)),
                title: Text(
                    item.kind.isText ? summaryOf(item) : item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
                subtitle: Text(
                    '${[
                      ?names[names[item.channelId]?.parentId]?.name,
                      names[item.channelId]?.name ?? '',
                    ].join(' › ')} · ${formatDay(item.createdAt)}'),
                onTap: names.containsKey(item.channelId)
                    ? () => _open(item.channelId, item)
                    : null,
                trailing: IconButton(
                  tooltip: 'Mở',
                  icon: const Icon(Icons.open_in_new),
                  onPressed: () => _actions.open(context, item),
                ),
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
