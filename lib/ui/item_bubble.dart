import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/note_store.dart';
import '../data/uploads.dart';
import '../platform/audio_player.dart';
import '../platform/file_actions.dart';
import 'app_icons.dart';
import 'dialogs.dart';
import 'formatted_text.dart';
import 'telegram_theme.dart';
import 'tg_widgets.dart';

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

String formatDayLong(DateTime t) {
  final day = formatDay(t);
  if (day.startsWith('H')) return day;
  final year = t.year == DateTime.now().year ? '' : ', ${t.year}';
  return '${t.day} tháng ${t.month}$year';
}

/// Giờ hoặc ngày ở danh sách kênh: 10:03, Th 4, 23/12, 30/9/25.
String formatListTime(DateTime t) {
  final now = DateTime.now();
  final days = DateTime.utc(now.year, now.month, now.day)
      .difference(DateTime.utc(t.year, t.month, t.day))
      .inDays;
  if (days == 0) return formatTime(t);
  if (days > 0 && days < 7) {
    return t.weekday == DateTime.sunday ? 'CN' : 'Th ${t.weekday + 1}';
  }
  final year = t.year == now.year ? '' : '/${_two(t.year % 100)}';
  return '${t.day}/${t.month}$year';
}

/// Vị trí của bong bóng trong dãy tin liền nhau.
typedef BubbleShape = ({bool left, bool joinTop, bool joinBottom});
const _single = (left: false, joinTop: false, joinBottom: false);

/// Bề rộng tối đa của một tin.
double bubbleWidth(double available) =>
    (available * (available < 600 ? .84 : .7)).clamp(200, 440).toDouble();

class _BubbleFrame extends StatelessWidget {
  const _BubbleFrame(
      {required this.child, this.shape = _single, this.incoming = false});
  final Widget child;
  final BubbleShape shape;
  final bool incoming;

  @override
  Widget build(BuildContext context) {
    final colors = TgColors.of(context);
    final theme = Theme.of(context);
    // Bong bóng xanh đậm ở chế độ tối: link và biểu tượng phải sáng hơn nền.
    final inner = theme.brightness == Brightness.dark && !incoming
        ? Theme(
            data: theme.copyWith(
                colorScheme: theme.colorScheme
                    .copyWith(primary: const Color(0xFFC4DDFF))),
            child: child)
        : child;
    return Align(
      alignment: shape.left ? Alignment.centerLeft : Alignment.centerRight,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
            8, shape.joinTop ? 1 : 3, 8, shape.joinBottom ? 1 : 3),
        child: PhysicalShape(
          clipper: BubbleClipper(
              incoming: shape.left,
              joinTop: shape.joinTop,
              joinBottom: shape.joinBottom),
          clipBehavior: Clip.antiAlias,
          elevation: .6,
          shadowColor: Colors.black38,
          color: incoming ? colors.bubbleIn : colors.bubble,
          child: Material(
            type: MaterialType.transparency,
            child: Padding(
              padding: EdgeInsets.only(
                  left: shape.left ? BubbleClipper.tail : 0,
                  right: shape.left ? 0 : BubbleClipper.tail),
              child: inner,
            ),
          ),
        ),
      ),
    );
  }
}

/// Một dòng tóm tắt, dùng ở danh sách kênh, trả lời và thanh ghim.
String summaryOf(Item item) {
  final sender = item.sender;
  if (sender != null && item.body.isNotEmpty) {
    return '$sender: ${_summary(item, item.body)}';
  }
  return _summary(item, item.text);
}

String _summary(Item item, String full) {
  final text = plainText(full).trim().split('\n').first;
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
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: .12),
            borderRadius: BorderRadius.circular(5)),
        child: DecoratedBox(
          decoration: BoxDecoration(
              border:
                  Border(left: BorderSide(color: scheme.primary, width: 3))),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(9, 3, 8, 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item?.sender ?? 'Trả lời',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13,
                        color: scheme.primary,
                        fontWeight: FontWeight.w600)),
                Text(
                    item == null
                        ? 'Mục đã xóa'
                        : _summary(item, item.body),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13.5)),
              ],
            ),
          ),
        ),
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
    required this.maxWidth,
    this.shape = _single,
    this.highlighted = false,
  });

  final List<Item> group;
  final NoteStore store;
  final BubbleCallbacks on;
  final Set<String> selected;
  final bool selecting, highlighted;
  final double maxWidth;
  final BubbleShape shape;

  /// Như Telegram: điện thoại chạm mở menu, giữ để chọn; máy tính bấm chuột
  /// phải mở menu, bấm đúp để trả lời.
  Widget _interactive(Item item, Widget child, {VoidCallback? onTap, bool childHandles = false}) =>
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: selecting ? () => on.toggleSelect(item) : onTap,
        onTapUp: !selecting && onTap == null && isMobile
            ? (d) => on.menu(item, d.globalPosition)
            : null,
        onDoubleTap: !selecting && onTap == null && !isMobile
            ? () => on.reply(item)
            : null,
        onSecondaryTapUp:
            selecting ? null : (d) => on.menu(item, d.globalPosition),
        onLongPress: selecting ? null : () => on.toggleSelect(item),
        child: IgnorePointer(ignoring: selecting && !childHandles, child: child),
      );

  Widget _tile(Item item) => _interactive(
        item,
        onTap: () => on.open(item),
        Stack(fit: StackFit.expand, children: [
          MediaThumb(item: item, store: store),
          if (selecting)
            Align(
                alignment: Alignment.topRight,
                child: _Check(selected.contains(item.id), onMedia: true)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final head = group.first;
    final captioned =
        group.where((i) => i.text.isNotEmpty).firstOrNull ?? head;
    final replyTo = group.map((i) => i.replyTo).nonNulls.firstOrNull;
    final sender = captioned.sender;
    final colors = TgColors.of(context);
    final album = group.length > 1;
    final visual = album || head.kind.isVisual;
    final tags = {for (final i in group) ...i.tags};
    final caption = captioned.body;
    final showSender = sender != null && !shape.joinTop;

    Widget meta(Color color) => Row(mainAxisSize: MainAxisSize.min, children: [
          if (group.any((i) => i.pinned))
            Padding(
                padding: const EdgeInsets.only(right: 3),
                child: Icon(AppIcons.pushPinFill, size: 12, color: color)),
          Text(formatTime(head.createdAt),
              style: TextStyle(fontSize: 12, color: color, height: 1.2)),
          if (sender == null)
            Padding(
                padding: const EdgeInsets.only(left: 3),
                child: Icon(AppIcons.checks, size: 15, color: color)),
        ]);
    final metaColor = sender == null
        ? colors.meta
        : Theme.of(context).colorScheme.onSurfaceVariant;
    // Có cảm xúc: giờ nằm cùng hàng với chúng, không nằm trong chữ.
    final inlineMeta = tags.isEmpty ? meta(metaColor) : null;
    final overlay = visual && caption.isEmpty && tags.isEmpty;

    double? width;
    Widget? media;
    if (album) {
      width = maxWidth;
      final columns = group.length == 2 || group.length == 4 ? 2 : 3;
      const gap = 2.0;
      final side = (width - gap * (columns - 1)) / columns - .01;
      media = Wrap(spacing: gap, runSpacing: gap, children: [
        for (final item in group)
          SizedBox.square(dimension: side, child: _tile(item)),
      ]);
    } else if (visual) {
      final ratio = (head.aspectRatio ?? 4 / 3).clamp(.6, 2.2);
      width = (420 * ratio).clamp(180, maxWidth).toDouble();
      media = AspectRatio(
          aspectRatio: ratio.toDouble(),
          child: MediaThumb(item: head, store: store));
    }

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showSender)
          Padding(
            padding: const EdgeInsets.fromLTRB(11, 6, 11, 0),
            child: Text(sender,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontWeight: FontWeight.w600, color: nameColor(sender))),
          ),
        if (replyTo != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 7, 8, 0),
            child: FutureBuilder(
              future: on.resolve(replyTo),
              builder: (context, snapshot) =>
                  snapshot.connectionState != ConnectionState.done
                      ? const SizedBox(height: 42)
                      : QuoteStrip(
                          item: snapshot.data,
                          onTap: () => on.jumpTo(replyTo)),
            ),
          ),
        if (media != null) ...[
          if (showSender || replyTo != null) const SizedBox(height: 6),
          Stack(children: [
            media,
            if (overlay)
              Positioned(
                right: 7,
                bottom: 7,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                      color: Colors.black45,
                      borderRadius: BorderRadius.circular(12)),
                  child: meta(Colors.white),
                ),
              ),
          ]),
        ] else if (head.kind.isSound)
          _SoundRow(item: head, onOpen: () => on.open(head))
        else if (!head.kind.isText)
          _FileRow(item: head),
        if (caption.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(
                11, showSender && media == null ? 1 : 6, 9, 5),
            child: SizedBox(
              // Ghi chú ôm sát chữ; chú thích trải hết khung.
              width: head.kind.isText ? null : double.infinity,
              child: DefaultTextStyle.merge(
                style: TextStyle(fontSize: isMobile ? 16 : 14.5, height: 1.3),
                child: FormattedText(
                  captioned.truncated
                      ? '$caption…\n\n(Bấm để xem toàn bộ)'
                      : caption,
                  trailing: inlineMeta,
                  onToggleTask: captioned.truncated
                      ? null
                      : (line) => on.toggleTask(captioned,
                          line + (sender == null ? 0 : 1)),
                ),
              ),
            ),
          )
        else if (!overlay && inlineMeta != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(11, 0, 9, 5),
            child: Align(
                alignment: Alignment.centerRight,
                widthFactor: head.kind.isText ? 1 : null,
                child: inlineMeta),
          ),
        if (tags.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(9, caption.isEmpty ? 6 : 0, 9, 6),
            child: Wrap(
              spacing: 5,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final tag in tags)
                  InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => on.toggleTag(
                        group.firstWhere((i) => i.tags.contains(tag)), tag),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 2),
                      decoration: BoxDecoration(
                          color: metaColor.withValues(alpha: .22),
                          borderRadius: BorderRadius.circular(14)),
                      child: Text(tag, style: const TextStyle(fontSize: 16)),
                    ),
                  ),
                meta(metaColor),
              ],
            ),
          ),
      ],
    );

    final framed = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: SizedBox(
          width: width ?? (head.kind.isText ? null : maxWidth.clamp(0, 330)),
          child: body),
    );
    final bubble = _BubbleFrame(
      shape: shape,
      incoming: sender != null,
      child: album
          ? _interactive(captioned, framed, childHandles: true)
          : _interactive(head, framed,
              onTap: head.kind.isText && !head.truncated
                  ? null
                  : () => on.open(head)),
    );
    final marked = highlighted || group.any((i) => selected.contains(i.id));
    final row = AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      color: marked
          ? Theme.of(context).colorScheme.primary.withValues(alpha: .22)
          : Colors.transparent,
      child: selecting
          ? InkWell(
              onTap: album ? null : () => on.toggleSelect(head),
              child: Row(children: [
                if (!album) _Check(selected.contains(head.id)),
                Expanded(child: bubble),
              ]),
            )
          : bubble,
    );
    if (selecting || !isMobile) return row;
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
          padding: EdgeInsets.only(right: 20),
          child: CircleAvatar(
              radius: 16,
              backgroundColor: Colors.black38,
              foregroundColor: Colors.white,
              child: Icon(AppIcons.arrowBendUpLeft, size: 20)),
        ),
      ),
      child: row,
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({required this.item});
  final Item item;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(10, 9, 12, 2),
        child: Row(children: [
          CircleAvatar(
              radius: 22,
              backgroundColor: Theme.of(context).colorScheme.primary,
              foregroundColor: item.sender == null &&
                      Theme.of(context).brightness == Brightness.dark
                  ? TgColors.of(context).bubble
                  : Colors.white,
              child: Icon(kindIcon(item.kind))),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(formatSize(item.size),
                      style: TextStyle(
                          fontSize: 13, color: TgColors.of(context).meta)),
                ]),
          ),
        ]),
      );
}

class _Check extends StatelessWidget {
  const _Check(this.value, {this.onMedia = false});
  final bool value, onMedia;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(onMedia ? 6 : 12, 6, 6, 6),
        child: Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: value ? const Color(0xFF5DC44F) : Colors.black26,
              border: Border.all(color: Colors.white, width: 1.6)),
          child: value
              ? const Icon(AppIcons.check, size: 16, color: Colors.white)
              : null,
        ),
      );
}

class _SoundRow extends StatelessWidget {
  const _SoundRow({required this.item, required this.onOpen});
  final Item item;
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
          contentPadding: const EdgeInsets.symmetric(horizontal: 10),
          leading: IconButton.filled(
            tooltip: current && audio.playing ? 'Tạm dừng' : 'Phát',
            onPressed: onOpen,
            style: IconButton.styleFrom(
                foregroundColor: item.sender == null &&
                        Theme.of(context).brightness == Brightness.dark
                    ? TgColors.of(context).bubble
                    : Colors.white),
            icon: current && audio.loading
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(
                    current && audio.playing ? AppIcons.pauseFill : AppIcons.playFill),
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
                icon: Icon(audio.playing ? AppIcons.pauseFill : AppIcons.playFill)),
            Expanded(
                child: Text(item.name,
                    maxLines: 1, overflow: TextOverflow.ellipsis)),
            TextButton(
                onPressed: audio.cycleSpeed, child: Text('${audio.speed}x')),
            IconButton(
                tooltip: 'Dừng',
                onPressed: audio.stop,
                icon: const Icon(AppIcons.x)),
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
      required this.onRetry,
      this.shape = _single});
  final UploadTask task;
  final BubbleShape shape;
  final VoidCallback onCancel, onRetry;

  @override
  Widget build(BuildContext context) {
    final failed = task.error != null;
    return _BubbleFrame(
      shape: shape,
      child: SizedBox(width: 330, child: ListTile(
        leading: failed
            ? Icon(AppIcons.warningCircle,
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
                icon: const Icon(AppIcons.arrowsClockwise)),
          IconButton(
              tooltip: 'Hủy', onPressed: onCancel, icon: const Icon(AppIcons.x)),
        ]),
      )),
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
                  child: CircleAvatar(
                      radius: 24,
                      backgroundColor: Colors.black45,
                      foregroundColor: Colors.white,
                      child: Icon(AppIcons.playFill, size: 32))),
          ]);
        },
      ),
    );
  }
}
