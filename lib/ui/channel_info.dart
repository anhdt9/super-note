import 'package:material_ui/material_ui.dart';

import '../data/feed.dart';
import '../data/models.dart';
import '../data/note_store.dart';
import 'app_icons.dart';
import 'dialogs.dart';
import 'home_page.dart';
import 'item_actions.dart';
import 'item_bubble.dart';
import 'telegram_theme.dart';
import 'tg_widgets.dart';

const _kinds = [
  ('Ảnh & video', 'ảnh và video', AppIcons.image,
      {ItemKind.photo, ItemKind.video}),
  ('Tệp', 'tệp', AppIcons.file, {ItemKind.file}),
  ('Link', 'link', AppIcons.linkSimple, {ItemKind.link}),
  ('Nhạc', 'bài nhạc', AppIcons.musicNotes, {ItemKind.audio}),
  ('Ghi âm', 'ghi âm', AppIcons.microphone, {ItemKind.voice}),
  ('Ghi chú', 'ghi chú', AppIcons.note, {ItemKind.note}),
];

/// Trang thông tin kênh: cột thứ ba trên máy tính, cả màn hình trên điện
/// thoại. [channel] null là kho chung của mọi kênh.
class ChannelInfo extends StatefulWidget {
  const ChannelInfo(
      {super.key,
      this.channel,
      this.subtitle = '',
      required this.store,
      required this.actions,
      required this.onShowInChat,
      this.onSearch,
      this.onEdit,
      this.onMenu,
      this.onClose});
  final Channel? channel;
  final String subtitle;
  final NoteStore store;
  final ItemActions actions;
  final void Function(Item) onShowInChat;
  final VoidCallback? onSearch, onEdit;
  final void Function(Offset)? onMenu;

  /// Có giá trị: đang là cột bên cạnh khung chat.
  final VoidCallback? onClose;

  @override
  State<ChannelInfo> createState() => _ChannelInfoState();
}

class _ChannelInfoState extends State<ChannelInfo> {
  int? _open;
  late final _all =
      widget.store.items(channelId: widget.channel?.id, limit: 1000);

  void _leave(VoidCallback? action) {
    if (widget.onClose == null) Navigator.pop(context);
    action?.call();
  }

  Widget _header(Channel channel) {
    final hint = Theme.of(context).colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Column(children: [
        ChannelAvatar(channel, size: isMobile ? 96 : 76),
        const SizedBox(height: 10),
        Text(channel.name,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: isMobile ? 21 : 16, fontWeight: FontWeight.w600)),
        Text(widget.subtitle, style: TextStyle(color: hint, fontSize: 13)),
        const SizedBox(height: 14),
        Row(spacing: 8, children: [
          ActionCard(
              icon: AppIcons.magnifyingGlass,
              label: 'Tìm',
              onTap: (_) => _leave(widget.onSearch)),
          ActionCard(
              icon: AppIcons.slidersHorizontal,
              label: 'Sửa',
              onTap: (_) => widget.onEdit?.call()),
          ActionCard(
              icon: AppIcons.dotsThree,
              label: 'Khác',
              onTap: (at) => widget.onMenu?.call(at)),
        ]),
      ]),
    );
  }

  Widget _rows() => FutureBuilder(
        future: _all,
        builder: (context, snapshot) {
          final page = snapshot.data;
          if (page == null) {
            return Padding(
                padding: const EdgeInsets.all(24),
                child: Center(
                    child: snapshot.hasError
                        ? const Text('Không đếm được')
                        : const CircularProgressIndicator()));
          }
          final more = page.nextToken == null ? '' : '+';
          final counts = [
            for (final (_, _, _, kinds) in _kinds)
              page.items.where((i) => kinds.contains(i.kind)).length
          ];
          return Column(children: [
            for (final (i, (_, label, icon, _)) in _kinds.indexed)
              if (counts[i] > 0)
                ListTile(
                    dense: true,
                    leading: Icon(icon),
                    title: Text('${counts[i]}$more $label',
                        style: const TextStyle(fontSize: 14)),
                    onTap: () => setState(() => _open = i)),
            if (counts.every((c) => c == 0))
              const Padding(
                  padding: EdgeInsets.all(24), child: Text('Chưa có gì')),
          ]);
        },
      );

  @override
  Widget build(BuildContext context) {
    final channel = widget.channel;
    final scheme = Theme.of(context).colorScheme;
    if (widget.onClose != null) {
      final open = _open;
      return Material(
        color: scheme.surface,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ColoredBox(
            color: scheme.surfaceContainerHighest,
            child: Column(children: [
              SizedBox(
                height: 54,
                child: Row(children: [
                  if (open != null) ...[
                    BackButton(onPressed: () => setState(() => _open = null)),
                    Text(_kinds[open].$1,
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)),
                  ],
                  const Spacer(),
                  IconButton(
                      tooltip: 'Đóng khung thông tin',
                      onPressed: widget.onClose,
                      icon: const Icon(AppIcons.x)),
                ]),
              ),
              if (open == null) _header(channel!),
            ]),
          ),
          Expanded(
              child: open == null
                  ? SingleChildScrollView(child: _rows())
                  : _MediaTab(
                      key: ValueKey(open),
                      page: widget,
                      kinds: _kinds[open].$4)),
        ]),
      );
    }
    return DefaultTabController(
      length: _kinds.length,
      child: Scaffold(
        appBar: channel == null
            ? AppBar(title: const Text('Kho'))
            : AppBar(backgroundColor: scheme.surfaceContainerHighest),
        body: Column(children: [
          if (channel != null)
            ColoredBox(
                color: scheme.surfaceContainerHighest,
                child: _header(channel)),
          TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: [for (final (name, _, _, _) in _kinds) Tab(text: name)]),
          Expanded(
            child: TabBarView(children: [
              for (final (_, _, _, kinds) in _kinds)
                _MediaTab(page: widget, kinds: kinds),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _MediaTab extends StatefulWidget {
  const _MediaTab({super.key, required this.page, required this.kinds});
  final ChannelInfo page;
  final Set<ItemKind> kinds;

  @override
  State<_MediaTab> createState() => _MediaTabState();
}

class _MediaTabState extends State<_MediaTab>
    with AutomaticKeepAliveClientMixin {
  late final _feed = Feed(widget.page.store,
      channelId: widget.page.channel?.id, kinds: widget.kinds)
    ..loadMore();

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _feed.dispose();
    super.dispose();
  }

  void _show(Item item) {
    if (widget.page.onClose == null && widget.page.channel != null) {
      Navigator.pop(context);
    }
    widget.page.onShowInChat(item);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final actions = widget.page.actions;
    return ListenableBuilder(
      listenable: _feed,
      builder: (context, _) {
        final items = _feed.items;
        if (items.isEmpty) {
          if (_feed.error != null) {
            return ErrorRetry(error: _feed.error!, onRetry: _feed.loadMore);
          }
          return Center(
              child: _feed.isEmpty
                  ? const Text('Chưa có gì ở đây')
                  : const CircularProgressIndicator());
        }
        void open(Item item) =>
            actions.open(context, item,
                siblings: items, scope: 'info');
        return NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n.metrics.extentAfter < 600 && _feed.error == null) {
              _feed.loadMore();
            }
            return false;
          },
          child: widget.kinds.contains(ItemKind.photo)
              ? GridView.builder(
                  padding: const EdgeInsets.all(2),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 140,
                      mainAxisSpacing: 2,
                      crossAxisSpacing: 2),
                  itemCount: items.length,
                  itemBuilder: (_, i) => InkWell(
                    onTap: () => open(items[i]),
                    onLongPress: () => _show(items[i]),
                    onSecondaryTap: () => _show(items[i]),
                    child:
                        MediaHero(
                            scope: 'info',
                            item: items[i],
                            store: widget.page.store,
                            child: MediaThumb(
                                item: items[i], store: widget.page.store)),
                  ),
                )
              : ListView.builder(
                  itemCount: items.length,
                  itemBuilder: (_, i) {
                    final item = items[i];
                    return ListTile(
                      leading: CircleAvatar(
                          backgroundColor:
                              Theme.of(context).colorScheme.primary,
                          foregroundColor: Colors.white,
                          child: Icon(kindIcon(item.kind))),
                      title: Text(
                          item.kind.isText ? summaryOf(item) : item.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis),
                      subtitle: Text([
                        if (!item.kind.isText) formatSize(item.size),
                        formatDay(item.createdAt),
                      ].join(' · ')),
                      onTap: () => open(item),
                      trailing: IconButton(
                          tooltip: 'Xem trong kênh',
                          onPressed: () => _show(item),
                          icon: const Icon(AppIcons.chatCircle)),
                    );
                  },
                ),
        );
      },
    );
  }
}
