import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/note_store.dart';
import '../data/uploads.dart';
import '../platform/audio_player.dart';
import '../platform/file_actions.dart';
import 'dialogs.dart';
import 'formatted_text.dart';

String _two(int n) => n.toString().padLeft(2, '0');
String formatTime(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';
String formatDay(DateTime t, {DateTime? now}) {
  final today = now ?? DateTime.now();
  final days = DateTime.utc(today.year, today.month, today.day)
      .difference(DateTime.utc(t.year, t.month, t.day))
      .inDays;
  if (days == 0) return 'Hôm nay';
  if (days == 1) return 'Hôm qua';
  return '${_two(t.day)}/${_two(t.month)}/${t.year}';
}

String formatDuration(Duration d) =>
    '${d.inHours > 0 ? '${d.inHours}:' : ''}${_two(d.inMinutes % 60)}:${_two(d.inSeconds % 60)}';

class _BubbleFrame extends StatelessWidget {
  const _BubbleFrame({required this.child, this.highlighted = false});
  final Widget child;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: BoxConstraints(
            maxWidth: (MediaQuery.sizeOf(context).width * .85)
                .clamp(0, 460)
                .toDouble()),
        child: Card(
          elevation: 0,
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
          color: highlighted
              ? scheme.tertiaryContainer
              : scheme.primaryContainer,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(16),
              topRight: Radius.circular(16),
              bottomLeft: Radius.circular(16),
              bottomRight: Radius.circular(4),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
      ),
    );
  }
}

/// Một dòng tóm tắt, dùng ở danh sách kênh, trả lời và thanh ghim.
String summaryOf(Item item) {
  final text = plainText(item.text).trim().split('\n').first;
  if (item.kind.isText) return text;
  final label = switch (item.kind) {
    ItemKind.file || ItemKind.audio => item.name,
    _ => item.kind.label,
  };
  return text.isEmpty ? label : '$label · $text';
}

/// Dải trích dẫn của mục được trả lời hoặc đang được trả lời.
class QuoteStrip extends StatelessWidget {
  const QuoteStrip({super.key, required this.item, this.onTap});

  /// null: mục gốc đã bị xóa.
  final Item? item;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final item = this.item;
    return InkWell(
      onTap: item == null ? null : onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
        decoration: BoxDecoration(
          color: scheme.primary.withValues(alpha: .1),
          border: Border(left: BorderSide(color: scheme.primary, width: 3)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (item != null && !item.kind.isText) ...[
            Icon(kindIcon(item.kind), size: 16, color: scheme.primary),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(item == null ? 'Mục đã xóa' : summaryOf(item),
                maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ]),
      ),
    );
  }
}

/// Các thao tác trên một mục, do màn hình kênh cung cấp.
class BubbleCallbacks {
  const BubbleCallbacks({
    required this.open,
    required this.menu,
    required this.toggleSelect,
    required this.toggleTag,
    required this.toggleTask,
    required this.reply,
    required this.jumpTo,
    required this.resolve,
  });
  final void Function(Item) open, toggleSelect, reply;
  final void Function(Item, Offset) menu;
  final void Function(Item, String) toggleTag;
  final void Function(Item, int) toggleTask;
  final void Function(String id) jumpTo;
  final Future<Item?> Function(String id) resolve;
}

/// Một mục, hoặc một album (các ảnh/video gửi cùng lúc, cũ trước).
class ItemBubble extends StatelessWidget {
  const ItemBubble({
    super.key,
    required this.group,
    required this.store,
    required this.on,
    required this.selected,
    required this.selecting,
    this.highlighted = false,
  });

  final List<Item> group;
  final NoteStore store;
  final BubbleCallbacks on;
  final Set<String> selected;
  final bool selecting, highlighted;

  Widget _interactive(Item item, Widget child) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: selecting ? () => on.toggleSelect(item) : null,
        onSecondaryTapUp:
            selecting ? null : (d) => on.menu(item, d.globalPosition),
        onLongPressStart:
            selecting ? null : (d) => on.menu(item, d.globalPosition),
        child: IgnorePointer(ignoring: selecting, child: child),
      );

  Widget _tile(BuildContext context, Item item) => _interactive(
        item,
        Stack(fit: StackFit.expand, children: [
          InkWell(
              onTap: () => on.open(item),
              child: MediaThumb(item: item, store: store)),
          if (selecting)
            Align(
                alignment: Alignment.topRight,
                child: _Check(selected.contains(item.id))),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final head = group.first;
    final captioned =
        group.where((i) => i.text.isNotEmpty).firstOrNull ?? head;
    final replyTo =
        group.map((i) => i.replyTo).nonNulls.firstOrNull;
    final small = Theme.of(context).textTheme.bodySmall;
    final album = group.length > 1;

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (replyTo != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
            child: FutureBuilder(
              future: on.resolve(replyTo),
              builder: (context, snapshot) =>
                  snapshot.connectionState != ConnectionState.done
                      ? const SizedBox(height: 28)
                      : QuoteStrip(
                          item: snapshot.data,
                          onTap: () => on.jumpTo(replyTo)),
            ),
          ),
        if (album)
          LayoutBuilder(builder: (context, box) {
            final columns = group.length == 2 || group.length == 4 ? 2 : 3;
            const gap = 2.0;
            final side =
                ((box.maxWidth - gap * (columns - 1)) / columns).floorToDouble();
            return Wrap(spacing: gap, runSpacing: gap, children: [
              for (final item in group)
                SizedBox.square(dimension: side, child: _tile(context, item)),
            ]);
          })
        else if (head.kind.isVisual)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 420),
            child: AspectRatio(
              aspectRatio: (head.aspectRatio ?? 4 / 3).clamp(.6, 2.2),
              child: MediaThumb(item: head, store: store),
            ),
          )
        else if (head.kind.isSound)
          _SoundRow(item: head, store: store, onOpen: () => on.open(head))
        else if (!head.kind.isText)
          ListTile(
            leading: CircleAvatar(child: Icon(kindIcon(head.kind))),
            title:
                Text(head.name, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text(formatSize(head.size)),
          ),
        if (captioned.text.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              // Ghi chú: ôm sát chữ. File: canh trái theo cả khung.
              widthFactor: head.kind.isText ? 1 : null,
              child: FormattedText(
                captioned.truncated
                    ? '${captioned.text}…\n\n(Bấm để xem toàn bộ)'
                    : captioned.text,
                onToggleTask: captioned.truncated
                    ? null
                    : (line) => on.toggleTask(captioned, line),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
          child: Wrap(
            spacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final tag in {for (final i in group) ...i.tags})
                InkWell(
                  onTap: () => on.toggleTag(
                      group.firstWhere((i) => i.tags.contains(tag)), tag),
                  child: Text(tag, style: const TextStyle(fontSize: 16)),
                ),
              if (group.any((i) => i.pinned))
                Icon(Icons.push_pin, size: 12, color: small?.color),
              Text(formatTime(head.createdAt), style: small),
            ],
          ),
        ),
      ],
    );

    final bubble = _BubbleFrame(
      highlighted:
          highlighted || (!album && selected.contains(head.id)),
      child: album
          ? _interactiveCaption(captioned, body)
          : _interactive(
              head,
              InkWell(
                onTap: head.kind.isText && !head.truncated
                    ? null
                    : () => on.open(head),
                child: body,
              )),
    );
    if (selecting) {
      return Row(children: [
        if (!album) _Check(selected.contains(head.id)),
        Expanded(child: bubble),
      ]);
    }
    // Vuốt sang trái để trả lời.
    return Dismissible(
      key: ValueKey('swipe-${head.id}'),
      direction: DismissDirection.endToStart,
      dismissThresholds: const {DismissDirection.endToStart: .2},
      confirmDismiss: (_) async {
        on.reply(head);
        return false;
      },
      background: const Align(
        alignment: Alignment.centerRight,
        child: Padding(
            padding: EdgeInsets.only(right: 24), child: Icon(Icons.reply)),
      ),
      child: bubble,
    );
  }

  /// Với album, từng ô ảnh tự nhận thao tác; phần còn lại thuộc về chú thích.
  Widget _interactiveCaption(Item item, Widget child) => GestureDetector(
        onSecondaryTapUp:
            selecting ? null : (d) => on.menu(item, d.globalPosition),
        onLongPressStart:
            selecting ? null : (d) => on.menu(item, d.globalPosition),
        child: child,
      );
}

class _Check extends StatelessWidget {
  const _Check(this.value);
  final bool value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(8),
        child: Icon(value ? Icons.check_circle : Icons.circle_outlined,
            color: Theme.of(context).colorScheme.primary),
      );
}

class _SoundRow extends StatelessWidget {
  const _SoundRow(
      {required this.item, required this.store, required this.onOpen});
  final Item item;
  final NoteStore store;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final audio = AudioController.instance;
    return ListenableBuilder(
      listenable: audio,
      builder: (context, _) {
        final current = audio.item?.id == item.id;
        final total = current && audio.duration > Duration.zero
            ? audio.duration
            : item.duration;
        final max = (total?.inMilliseconds ?? 0).toDouble();
        return ListTile(
          leading: IconButton.filled(
            tooltip: current && audio.playing ? 'Tạm dừng' : 'Phát',
            onPressed: onOpen,
            icon: current && audio.loading
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(
                    current && audio.playing ? Icons.pause : Icons.play_arrow),
          ),
          title: current && max > 0
              ? Slider(
                  max: max,
                  value: audio.position.inMilliseconds
                      .toDouble()
                      .clamp(0, max),
                  onChanged: (v) =>
                      audio.seek(Duration(milliseconds: v.round())),
                )
              : Text(item.kind == ItemKind.voice ? 'Ghi âm' : item.name,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text([
            if (current) formatDuration(audio.position),
            if (total != null) formatDuration(total),
            if (!current) formatSize(item.size),
          ].join(' · ')),
        );
      },
    );
  }
}

/// Thanh nhỏ khi đang phát, hiện ở mọi kênh.
class NowPlayingBar extends StatelessWidget {
  const NowPlayingBar({super.key});

  @override
  Widget build(BuildContext context) {
    final audio = AudioController.instance;
    return ListenableBuilder(
      listenable: audio,
      builder: (context, _) {
        final item = audio.item;
        if (item == null) return const SizedBox.shrink();
        return Material(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          child: Row(children: [
            IconButton(
                tooltip: audio.playing ? 'Tạm dừng' : 'Phát',
                onPressed: audio.playOrPause,
                icon: Icon(audio.playing ? Icons.pause : Icons.play_arrow)),
            Expanded(
                child: Text(item.name,
                    maxLines: 1, overflow: TextOverflow.ellipsis)),
            TextButton(
                onPressed: audio.cycleSpeed, child: Text('${audio.speed}x')),
            IconButton(
                tooltip: 'Dừng',
                onPressed: audio.stop,
                icon: const Icon(Icons.close)),
          ]),
        );
      },
    );
  }
}

class UploadBubble extends StatelessWidget {
  const UploadBubble(
      {super.key,
      required this.task,
      required this.onCancel,
      required this.onRetry});
  final UploadTask task;
  final VoidCallback onCancel, onRetry;

  @override
  Widget build(BuildContext context) {
    final failed = task.error != null;
    return _BubbleFrame(
      child: ListTile(
        leading: failed
            ? Icon(Icons.error_outline,
                color: Theme.of(context).colorScheme.error)
            : CircularProgressIndicator(
                value: task.sent == 0 || task.progress == 1
                    ? null
                    : task.progress),
        title: Text(task.source.name,
            maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(failed
            ? 'Lỗi: ${task.error}'
            : '${formatSize(task.sent)} / ${formatSize(task.source.size)}'),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (failed)
            IconButton(
                tooltip: 'Thử lại',
                onPressed: onRetry,
                icon: const Icon(Icons.refresh)),
          IconButton(
              tooltip: 'Hủy', onPressed: onCancel, icon: const Icon(Icons.close)),
        ]),
      ),
    );
  }
}

/// Giữ vài chục ảnh thu nhỏ gần nhất để cuộn không phải tải lại.
class _ThumbCache {
  static const _limit = 80;
  static final _entries = <String, Future<Uint8List?>>{};

  static Future<Uint8List?> get(NoteStore store, Item item) {
    final key = '${identityHashCode(store)}/${item.id}';
    final cached = _entries.remove(key);
    if (cached != null) return _entries[key] = cached;
    final future = loadThumbnail(store, item).then((bytes) {
      // Video vừa tải lên chưa có ảnh ngay: cho phép hỏi lại lần sau.
      if (bytes == null) _entries.remove(key);
      return bytes;
    }, onError: (Object _) {
      _entries.remove(key);
      return null;
    });
    _entries[key] = future;
    if (_entries.length > _limit) _entries.remove(_entries.keys.first);
    return future;
  }
}

class MediaThumb extends StatefulWidget {
  const MediaThumb({super.key, required this.item, required this.store});
  final Item item;
  final NoteStore store;

  @override
  State<MediaThumb> createState() => _PreviewState();
}

class _PreviewState extends State<MediaThumb> {
  late Future<Uint8List?> _bytes = _ThumbCache.get(widget.store, widget.item);

  @override
  void didUpdateWidget(MediaThumb old) {
    super.didUpdateWidget(old);
    final gotThumbnail =
        old.item.thumbnailUrl == null && widget.item.thumbnailUrl != null;
    if (old.item.id != widget.item.id || gotThumbnail) {
      _bytes = _ThumbCache.get(widget.store, widget.item);
    }
  }

  @override
  Widget build(BuildContext context) {
    final placeholder = Center(child: Icon(kindIcon(widget.item.kind), size: 48));
    return ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: FutureBuilder(
        future: _bytes,
        builder: (context, snapshot) {
          final bytes = snapshot.data;
          return Stack(fit: StackFit.expand, children: [
            if (bytes == null)
              placeholder
            else
              Image.memory(bytes,
                  fit: BoxFit.cover,
                  cacheWidth: 920,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => placeholder),
            if (widget.item.kind == ItemKind.video)
              const Center(
                  child: Icon(Icons.play_circle_fill,
                      size: 48, color: Colors.white)),
          ]);
        },
      ),
    );
  }
}
