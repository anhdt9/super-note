import 'package:material_ui/material_ui.dart';

import '../data/feed.dart';
import '../data/models.dart';
import '../data/note_store.dart';
import 'dialogs.dart';
import 'home_page.dart';
import 'item_actions.dart';
import 'item_bubble.dart';

/// Kho của kênh theo từng loại, như trang thông tin kênh của Telegram.
class SharedMediaPage extends StatelessWidget {
  const SharedMediaPage(
      {super.key,
      required this.channel,
      required this.store,
      required this.actions,
      required this.onShowInChat});
  final Channel channel;
  final NoteStore store;
  final ItemActions actions;
  final void Function(Item) onShowInChat;

  static const _tabs = {
    'Ảnh & video': {ItemKind.photo, ItemKind.video},
    'Tệp': {ItemKind.file},
    'Link': {ItemKind.link},
    'Nhạc': {ItemKind.audio},
    'Ghi âm': {ItemKind.voice},
    'Ghi chú': {ItemKind.note},
  };

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: _tabs.length,
        child: Scaffold(
          appBar: AppBar(
            title: Text('${channel.emoji}  ${channel.name}'),
            bottom: TabBar(
                isScrollable: true,
                tabs: [for (final name in _tabs.keys) Tab(text: name)]),
          ),
          body: TabBarView(children: [
            for (final kinds in _tabs.values)
              _MediaTab(page: this, kinds: kinds),
          ]),
        ),
      );
}

class _MediaTab extends StatefulWidget {
  const _MediaTab({required this.page, required this.kinds});
  final SharedMediaPage page;
  final Set<ItemKind> kinds;

  @override
  State<_MediaTab> createState() => _MediaTabState();
}

class _MediaTabState extends State<_MediaTab>
    with AutomaticKeepAliveClientMixin {
  late final _feed = Feed(widget.page.store,
      channelId: widget.page.channel.id, kinds: widget.kinds)
    ..loadMore();

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _feed.dispose();
    super.dispose();
  }

  void _show(Item item) {
    Navigator.pop(context);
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
            actions.open(context, item, siblings: items);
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
                      maxCrossAxisExtent: 160,
                      mainAxisSpacing: 2,
                      crossAxisSpacing: 2),
                  itemCount: items.length,
                  itemBuilder: (_, i) => InkWell(
                    onTap: () => open(items[i]),
                    onLongPress: () => _show(items[i]),
                    onSecondaryTap: () => _show(items[i]),
                    child:
                        MediaThumb(item: items[i], store: widget.page.store),
                  ),
                )
              : ListView.builder(
                  itemCount: items.length,
                  itemBuilder: (_, i) {
                    final item = items[i];
                    return ListTile(
                      leading: Icon(kindIcon(item.kind)),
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
                          icon: const Icon(Icons.chat_bubble_outline)),
                    );
                  },
                ),
        );
      },
    );
  }
}
