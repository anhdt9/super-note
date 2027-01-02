import 'dart:async';
import 'dart:math';
import 'dart:ui' show PointMode;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/note_store.dart';
import '../data/uploads.dart';
import '../data/waveform.dart';
import '../platform/audio_player.dart';
import '../platform/file_actions.dart';
import 'album_layout.dart';
import 'app_icons.dart';
import 'dialogs.dart';
import 'formatted_text.dart';
import 'telegram_theme.dart';
import 'tg_effects.dart';
import 'tg_metrics.dart';
import 'tg_motion.dart';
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
    (available * (available < 600 ? .84 : .7))
        .clamp(200, tg.bubbleMax)
        .toDouble();

class _BubbleFrame extends StatelessWidget {
  const _BubbleFrame(
      {required this.child,
      this.shape = _single,
      this.incoming = false,
      this.clips = false,
      this.solid = 1});
  final Widget child;
  final BubbleShape shape;
  final bool incoming;

  /// Nội dung chạm tới mép (ảnh, video) thì phải cắt theo góc.
  final bool clips;

  /// Nền đậm dần khi chữ vừa rời ô nhập.
  final double solid;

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
    final outline = BubbleClipper(
        incoming: shape.left,
        joinTop: shape.joinTop,
        joinBottom: shape.joinBottom);
    final content = Material(
      type: MaterialType.transparency,
      child: Padding(
        padding: EdgeInsets.only(
            left: shape.left ? BubbleClipper.tail : 0,
            right: shape.left ? 0 : BubbleClipper.tail),
        child: inner,
      ),
    );
    return Align(
      alignment: shape.left ? Alignment.centerLeft : Alignment.centerRight,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
            8, shape.joinTop ? 1 : 3, 8, shape.joinBottom ? 1 : 3),
        child: CustomPaint(
          painter: BubblePainter(
              shape: outline,
              // Nền tối không thấy bóng đổ.
              shadow: theme.brightness == Brightness.dark
                  ? Colors.transparent
                  : Colors.black.withValues(alpha: .16),
              color: (incoming ? colors.bubbleIn : colors.bubble)
                  .withValues(alpha: solid)),
          child: clips
              ? ClipRRect(clipper: BubbleBody(outline), child: content)
              : content,
        ),
      ),
    );
  }
}

/// Một dòng tóm tắt, dùng ở danh sách kênh, trả lời và thanh ghim.
String summaryOf(Item item) => _summaries[item] ??= _summaryOf(item);

/// Bỏ ký hiệu định dạng khá tốn, mà danh sách kênh dựng lại thường xuyên.
final _summaries = Expando<String>();

/// Dòng đầu của chú thích, không kèm ký hiệu định dạng.
String captionOf(Item item) => _captions[item] ??=
    plainText(item.body).trim().split('\n').first;
final _captions = Expando<String>();

String _summaryOf(Item item) {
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

/// Trích dẫn của mục có mã [id]. Khi hỏi lại thì vẫn hiện nội dung cũ.
class _Quote extends StatefulWidget {
  const _Quote({required this.id, required this.resolve, required this.onTap});
  final String id;
  final FutureOr<Item?> Function(String id) resolve;
  final VoidCallback onTap;

  @override
  State<_Quote> createState() => _QuoteState();
}

class _QuoteState extends State<_Quote> {
  Item? _item;
  bool _known = false;
  Future<Item?>? _asking;

  @override
  void initState() {
    super.initState();
    _ask();
  }

  @override
  void didUpdateWidget(_Quote old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id) _known = false;
    _ask();
  }

  void _ask() {
    final found = widget.resolve(widget.id);
    if (found is! Future<Item?>) {
      _item = found;
      _known = true;
      _asking = null;
      return;
    }
    if (identical(found, _asking)) return;
    _asking = found;
    found.then((item) {
      if (!mounted || !identical(found, _asking)) return;
      setState(() {
        _item = item;
        _known = true;
      });
    }, onError: (Object _) {
      if (identical(found, _asking)) _asking = null;
    });
  }

  @override
  Widget build(BuildContext context) => _known
      ? QuoteStrip(item: _item, onTap: widget.onTap)
      : const SizedBox(height: 42);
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
    required this.hold,
    required this.hashtag,
  });

  /// Giữ lâu trên Android: chọn tin, rồi rê tay để chọn cả loạt.
  final void Function(Item) hold;
  final void Function(String) hashtag;
  final void Function(Item) open, toggleSelect, reply;
  final void Function(Item, Offset) menu;
  final void Function(Item, String) toggleTag;
  final void Function(Item, int) toggleTask;
  final void Function(String id, {String? from}) jumpTo;
  final FutureOr<Item?> Function(String id) resolve;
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
    this.stretch = 0,
    this.solid = 1,
    this.frameKey,
  });

  final List<Item> group;
  final NoteStore store;
  final BubbleCallbacks on;
  final Set<String> selected;
  final bool selecting, highlighted;
  final double maxWidth;
  final BubbleShape shape;

  /// Xem [Arrive.builder].
  final double stretch, solid;

  /// Quanh bong bóng, để chụp nó lúc tan thành bụi.
  final Key? frameKey;

  /// Cảm xúc thả bằng cách chạm đúp.
  static const quickReaction = '❤️';

  /// Như Telegram: Android chạm mở menu, giữ để chọn; iPhone giữ mở menu; cả
  /// hai chạm đúp để thả tim. Máy tính bấm chuột phải mở menu, bấm đúp để trả
  /// lời.
  Widget _interactive(BuildContext context, Item item, Widget child,
      {VoidCallback? onTap, bool childHandles = false}) {
    final plain = !selecting && onTap == null;
    void hold(Offset at) {
      HapticFeedback.mediumImpact();
      tg.holdForMenu ? on.menu(item, at) : on.hold(item);
    }

    final content =
        IgnorePointer(ignoring: selecting && !childHandles, child: child);
    void Function(TapUpDetails)? secondary() =>
        selecting ? null : (d) => on.menu(item, d.globalPosition);
    void Function(LongPressStartDetails)? press() =>
        selecting ? null : (d) => hold(d.globalPosition);
    if (!plain) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: selecting ? () => on.toggleSelect(item) : onTap,
        onSecondaryTapUp: secondary(),
        onLongPressStart: press(),
        child: content,
      );
    }
    return _Taps(
      onTap: isMobile && !tg.holdForMenu ? (at) => on.menu(item, at) : null,
      onDouble: isMobile
          ? (at) {
              HapticFeedback.lightImpact();
              if (!item.tags.contains(quickReaction)) {
                burstEmoji(context, at, quickReaction);
              }
              on.toggleTag(item, quickReaction);
            }
          : (_) => on.reply(item),
      onSecondary: secondary(),
      onLongPress: press(),
      child: content,
    );
  }

  Widget _tile(BuildContext context, Item item) => _interactive(
        context,
        item,
        onTap: () => on.open(item),
        Stack(fit: StackFit.expand, children: [
          MediaHero(
              scope: 'chat',
              item: item,
              store: store,
              child: MediaThumb(item: item, store: store)),
          Align(
              alignment: Alignment.topRight,
              child: Appear(
                  scale: .3,
                  duration: Motion.fade,
                  child: selecting
                      ? _Check(selected.contains(item.id), onMedia: true)
                      : null)),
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

    final solo = head.kind.isText && replyTo == null && !showSender
        ? soloEmoji(head.body)
        : 0;

    Widget meta(Color color) => Row(mainAxisSize: MainAxisSize.min, children: [
          if (group.any((i) => i.pinned))
            Padding(
                padding: const EdgeInsets.only(right: 3),
                child: Icon(AppIcons.pushPinFill, size: 12, color: color)),
          if (group.any((i) => i.edited))
            Text('đã sửa ',
                style: TextStyle(fontSize: 12, color: color, height: 1.2)),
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
    // Tệp và tin thoại không có chú thích: giờ nằm cùng hàng với dung lượng.
    final beside = !visual && !head.kind.isText && caption.isEmpty;
    final wide = head.kind.isText &&
        (replyTo != null || showSender || tags.isNotEmpty);

    double? width;
    Widget? media;
    if (album) {
      width = maxWidth;
      final places = albumLayout(
          [for (final i in group) i.aspectRatio ?? 1], maxWidth);
      media = SizedBox(
        height: places.map((r) => r.bottom).reduce(max),
        child: Stack(children: [
          for (final (i, item) in group.indexed)
            Positioned.fromRect(
                rect: places[i], child: _tile(context, item)),
        ]),
      );
    } else if (visual) {
      final ratio = (head.aspectRatio ?? 4 / 3).clamp(.6, 2.2);
      width = (420 * ratio).clamp(180, maxWidth).toDouble();
      media = AspectRatio(
          aspectRatio: ratio.toDouble(),
          child: MediaHero(
              scope: 'chat',
              item: head,
              store: store,
              child: MediaThumb(item: head, store: store)));
    }

    final body = Column(
      crossAxisAlignment:
          solo > 0 ? CrossAxisAlignment.end : CrossAxisAlignment.start,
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
            child: SizedBox(
              width: double.infinity,
              child: _Quote(
                  id: replyTo,
                  resolve: on.resolve,
                  onTap: () => on.jumpTo(replyTo, from: head.id)),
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
                child: _TimePill(child: meta(Colors.white)),
              ),
          ]),
        ] else if (head.kind.isSound)
          _SoundRow(
              item: head,
              color: metaColor,
              meta: beside ? inlineMeta : null,
              onOpen: () => on.open(head))
        else if (!head.kind.isText)
          _FileRow(
              item: head, color: metaColor, meta: beside ? inlineMeta : null),
        if (solo > 0) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(caption.trim(),
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                    fontSize: const [76.0, 58.0, 44.0][solo - 1], height: 1.2)),
          ),
          if (tags.isEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 4, bottom: 2),
              child: _TimePill(child: meta(Colors.white)),
            ),
        ] else if (caption.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(
                11, showSender && media == null ? 1 : 6, 9, 5),
            child: SizedBox(
              // Ghi chú ôm sát chữ; chú thích trải hết khung. Có trích dẫn thì
              // cũng trải hết, để giờ luôn nằm ở góc phải dưới.
              width: head.kind.isText && !wide ? null : double.infinity,
              child: DefaultTextStyle.merge(
                style: TextStyle(fontSize: tg.message, height: 1.3),
                child: FormattedText(
                  captioned.truncated
                      ? '$caption…\n\n(Bấm để xem toàn bộ)'
                      : caption,
                  trailing: inlineMeta,
                  onHashtag: on.hashtag,
                  onToggleTask: captioned.truncated
                      ? null
                      : (line) => on.toggleTask(captioned,
                          line + (sender == null ? 0 : 1)),
                ),
              ),
            ),
          )
        else if (!overlay && !beside && inlineMeta != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(11, 0, 9, 5),
            child: Align(
                alignment: Alignment.centerRight,
                widthFactor: head.kind.isText ? 1 : null,
                child: inlineMeta),
          ),
        Reveal(
          child: tags.isEmpty
              ? null
              : Padding(
                  padding:
                      EdgeInsets.fromLTRB(9, caption.isEmpty ? 6 : 0, 9, 6),
                  child:
                      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Expanded(
                      child: _TagChips(
                          tags: tags,
                          color: metaColor.withValues(alpha: .22),
                          onTap: (tag) => on.toggleTag(
                              group.firstWhere((i) => i.tags.contains(tag)),
                              tag)),
                    ),
                    const SizedBox(width: 8),
                    meta(metaColor),
                  ]),
                ),
        ),
      ],
    );

    final framed = ConstrainedBox(
      constraints: BoxConstraints(
          minWidth: solo > 0 ? 0 : stretch.clamp(0, maxWidth).toDouble(),
          maxWidth: maxWidth),
      child: SizedBox(
          width: width ??
              (head.kind.isText
                  ? null
                  : maxWidth.clamp(0, head.kind == ItemKind.voice ? 280 : 330)),
          child: wide ? IntrinsicWidth(child: body) : body),
    );
    final bubble = _BubbleFrame(
      shape: shape,
      incoming: sender != null,
      solid: solo > 0 ? 0 : solid,
      clips: visual,
      child: album
          ? _interactive(context, captioned, framed, childHandles: true)
          : _interactive(context, head, framed,
              onTap: head.kind.isText && !head.truncated
                  ? null
                  : () => on.open(head)),
    );
    final marked = highlighted || group.any((i) => selected.contains(i.id));
    final tint = Theme.of(context).colorScheme.primary;
    final row = AnimatedContainer(
      // Sáng lên ngay, rồi tắt dần.
      duration: highlighted
          ? Duration.zero
          : Duration(milliseconds: selecting ? 200 : 300),
      color: tint.withValues(alpha: marked ? .22 : 0),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: selecting && !album ? () => on.toggleSelect(head) : null,
        child: Row(children: [
          // Vòng chọn đẩy vào từ mép trái.
          ClipRect(
            child: AnimatedAlign(
              duration: Motion.fade,
              curve: Motion.ease,
              alignment: Alignment.centerRight,
              widthFactor: selecting && !album ? 1 : 0,
              child: _Check(selected.contains(head.id)),
            ),
          ),
          Expanded(child: RepaintBoundary(key: frameKey, child: bubble)),
        ]),
      ),
    );
    if (!isMobile) return row;
    return SwipeToReply(
        key: ValueKey('swipe-${head.id}'),
        enabled: !selecting,
        onReply: () => on.reply(head),
        child: row);
  }
}

/// Giờ gửi trên nền tối, dùng khi nó nằm đè lên ảnh hoặc hình nền.
class _TimePill extends StatelessWidget {
  const _TimePill({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
          color: Colors.black45, borderRadius: BorderRadius.circular(12)),
      child: child);
}

/// Ảnh trong tin phóng ra thành ảnh toàn màn hình, và thu về đúng chỗ cũ.
class MediaHero extends StatelessWidget {
  const MediaHero(
      {super.key,
      required this.scope,
      required this.item,
      required this.store,
      required this.child});

  /// Cùng một ảnh có thể hiện ở chat và ở trang thông tin cùng lúc.
  final String scope;
  final Item item;
  final NoteStore store;
  final Widget child;

  @override
  Widget build(BuildContext context) => Hero(
        tag: (scope, item.id),
        curve: const Decelerate(),
        reverseCurve: const Decelerate().flipped,
        flightShuttleBuilder: (_, animation, _, _, _) => AnimatedBuilder(
          animation: animation,
          builder: (_, child) => ClipRRect(
              borderRadius: BorderRadius.circular(
                  tg.corner * (1 - animation.value)),
              child: child),
          child: MediaThumb(item: item, store: store, plain: true),
        ),
        child: child,
      );
}

/// Hàng cảm xúc dưới tin; cái vừa thả thì nảy ra.
class _TagChips extends StatefulWidget {
  const _TagChips(
      {required this.tags, required this.color, required this.onTap});
  final Set<String> tags;
  final Color color;
  final void Function(String) onTap;

  @override
  State<_TagChips> createState() => _TagChipsState();
}

class _TagChipsState extends State<_TagChips> {
  late final _old = {...widget.tags};

  @override
  Widget build(BuildContext context) =>
      Wrap(spacing: 5, runSpacing: 4, children: [
        for (final tag in widget.tags)
          Appear(
            key: ValueKey(tag),
            fromStart: !_old.contains(tag),
            scale: 0,
            curve: const Overshoot(),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => widget.onTap(tag),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                decoration: BoxDecoration(
                    color: widget.color,
                    borderRadius: BorderRadius.circular(14)),
                child: Text(tag, style: const TextStyle(fontSize: 16)),
              ),
            ),
          ),
      ]);
}

/// Phân biệt chạm một lần với chạm đúp. Không dùng onDoubleTap của Flutter vì
/// nó bắt cả nút và link bên trong phải chờ theo.
class _Taps extends StatefulWidget {
  const _Taps(
      {required this.child,
      required this.onTap,
      required this.onDouble,
      required this.onSecondary,
      required this.onLongPress});
  final Widget child;
  final void Function(Offset)? onTap;
  final void Function(Offset) onDouble;
  final void Function(TapUpDetails)? onSecondary;
  final void Function(LongPressStartDetails)? onLongPress;

  @override
  State<_Taps> createState() => _TapsState();
}

class _TapsState extends State<_Taps> {
  Timer? _waiting;
  Offset _first = Offset.zero;

  @override
  void dispose() {
    _waiting?.cancel();
    super.dispose();
  }

  void _tap(TapUpDetails d) {
    final at = d.globalPosition;
    final again =
        (_waiting?.isActive ?? false) && (at - _first).distance < 60;
    _waiting?.cancel();
    if (again) return widget.onDouble(at);
    _first = at;
    _waiting = Timer(
        const Duration(milliseconds: 250), () => widget.onTap?.call(at));
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: _tap,
        onSecondaryTapUp: widget.onSecondary,
        onLongPressStart: widget.onLongPress,
        child: widget.child,
      );
}

class _FileRow extends StatelessWidget {
  const _FileRow({required this.item, required this.color, this.meta});
  final Item item;
  final Color color;
  final Widget? meta;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(10, 8, 10, meta == null ? 2 : 8),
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
                  Row(children: [
                    Expanded(
                      child: Text(formatSize(item.size),
                          style: TextStyle(fontSize: 13, color: color)),
                    ),
                    ?meta,
                  ]),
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
              color: Colors.black26,
              border: Border.all(color: Colors.white, width: 1.6)),
          child: AnimatedScale(
            scale: value ? 1 : 0,
            duration: Motion.fade,
            curve: value ? const Overshoot(1) : Motion.easeOut,
            child: const DecoratedBox(
              decoration: BoxDecoration(
                  shape: BoxShape.circle, color: Color(0xFF5DC44F)),
              child: Center(
                  child: Icon(AppIcons.check, size: 15, color: Colors.white)),
            ),
          ),
        ),
      );
}

class _SoundRow extends StatelessWidget {
  const _SoundRow(
      {required this.item,
      required this.onOpen,
      required this.color,
      this.meta});
  final Item item;
  final VoidCallback onOpen;
  final Color color;
  final Widget? meta;

  @override
  Widget build(BuildContext context) {
    final audio = AudioController.instance;
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: audio,
      builder: (context, _) {
        final current = audio.item?.id == item.id;
        final total = current && audio.duration > Duration.zero
            ? audio.duration
            : item.duration;
        final length = (total ?? Duration.zero).inMilliseconds;
        final voice = item.kind == ItemKind.voice;
        final progress = !current || length == 0
            ? .0
            : (audio.position.inMilliseconds / length).clamp(0, 1).toDouble();
        void seek(double to) =>
            audio.seek(Duration(milliseconds: (length * to).round()));
        return Padding(
          padding: EdgeInsets.fromLTRB(10, 8, 10, meta == null ? 2 : 8),
          child: Row(children: [
            SizedBox.square(
              dimension: 46,
              child: IconButton.filled(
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
                    : PlayPause(playing: current && audio.playing),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!voice)
                    Text(item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                  if (voice || current && length > 0)
                    // Máy phát báo vị trí theo từng nấc; nối các nấc cho mượt.
                    TweenAnimationBuilder(
                      tween: Tween(end: progress),
                      duration: Duration(
                          milliseconds: current && audio.playing ? 250 : 0),
                      builder: (_, smooth, _) => Waveform(
                          wave: item.waveform,
                          progress: smooth,
                          color: voice ? scheme.primary : color,
                          label: voice ? 'Tin thoại' : item.name,
                          height: voice ? 24 : 14,
                          flat: !voice,
                          onSeek: current && length > 0 ? seek : null),
                    )
                  else
                    const SizedBox(height: 2),
                  const SizedBox(height: 2),
                  Row(children: [
                    Expanded(
                      child: Text(
                          [
                            if (current) formatDuration(audio.position),
                            if (total != null) formatDuration(total),
                            if (!current && (!voice || total == null))
                              formatSize(item.size),
                          ].join(voice ? ' / ' : ' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, color: color)),
                    ),
                    ?meta,
                  ]),
                ],
              ),
            ),
          ]),
        );
      },
    );
  }
}

/// Các cột âm thanh của tin thoại; chạm hoặc kéo để tua khi đang phát. Tin cũ
/// không có dạng sóng thì là hàng chấm đều.
class Waveform extends StatelessWidget {
  const Waveform(
      {super.key,
      required this.wave,
      required this.progress,
      required this.color,
      required this.label,
      this.height = 24,
      this.flat = false,
      this.onSeek});
  final String? wave;
  final double progress, height;
  final Color color;
  final String label;

  /// Một đường liền thay cho các cột, dùng cho nhạc.
  final bool flat;
  final void Function(double)? onSeek;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) {
          final seek = onSeek;
          void to(Offset at) =>
              seek!((at.dx / box.maxWidth).clamp(0, 1).toDouble());
          void step(double by) => seek!((progress + by).clamp(0, 1).toDouble());
          return Semantics(
            label: label,
            slider: seek != null,
            value: '${(progress * 100).round()}%',
            increasedValue: seek == null ? null : 'tới thêm 10%',
            decreasedValue: seek == null ? null : 'lùi lại 10%',
            onIncrease: seek == null ? null : () => step(.1),
            onDecrease: seek == null ? null : () => step(-.1),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: seek == null ? null : (d) => to(d.localPosition),
              onHorizontalDragUpdate:
                  seek == null ? null : (d) => to(d.localPosition),
              child: CustomPaint(
                  size: Size(box.maxWidth, height),
                  painter: _WavePainter(wave, progress, color, flat)),
            ),
          );
        },
      );
}

class _WavePainter extends CustomPainter {
  _WavePainter(this.wave, this.progress, this.color, this.flat);
  final String? wave;
  final double progress;
  final Color color;
  final bool flat;

  @override
  void paint(Canvas canvas, Size size) {
    final done = Paint()..color = color;
    final left = Paint()..color = color.withValues(alpha: .4);
    final played = size.width * progress;
    if (flat) {
      final y = size.height / 2 - 1.5;
      RRect line(double to) => RRect.fromLTRBR(
          0, y, to, y + 3, const Radius.circular(1.5));
      canvas
        ..drawRRect(line(size.width), left)
        ..drawRRect(line(played), done)
        ..drawCircle(Offset(played, size.height / 2), 5, done);
      return;
    }
    final levels = decodeWaveform(wave);
    const thick = 2.0, pitch = 3.5;
    final count = max(1, (size.width + pitch - thick) ~/ pitch);
    // Gom các cột thành hai lệnh vẽ, thay vì mỗi cột một lệnh.
    final passed = <Offset>[], coming = <Offset>[];
    for (var i = 0; i < count; i++) {
      final level =
          levels.isEmpty ? .0 : levels[i * levels.length ~/ count];
      final tall = (size.height - thick) * level;
      final x = i * pitch + thick / 2, bottom = size.height - thick / 2;
      (x <= played && progress > 0 ? passed : coming)
        ..add(Offset(x, bottom - max(.01, tall)))
        ..add(Offset(x, bottom));
    }
    for (final (bars, paint) in [(passed, done), (coming, left)]) {
      if (bars.isEmpty) continue;
      canvas.drawPoints(
          PointMode.lines,
          bars,
          paint
            ..strokeWidth = thick
            ..strokeCap = StrokeCap.round);
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.wave != wave ||
      old.progress != progress ||
      old.color != color ||
      old.flat != flat;
}

/// Thanh nhỏ khi đang phát, hiện ở mọi kênh.
class NowPlayingBar extends StatelessWidget {
  const NowPlayingBar({super.key, required this.onOpen});

  /// Bấm vào tên thì tới tin đang phát.
  final void Function(Item) onOpen;

  @override
  Widget build(BuildContext context) {
    final audio = AudioController.instance;
    return ListenableBuilder(
      listenable: audio,
      builder: (context, _) {
        final item = audio.item;
        return Reveal(duration: Motion.fade, child: item == null ? null : Material(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          child: Row(children: [
            IconButton(
                tooltip: audio.playing ? 'Tạm dừng' : 'Phát',
                onPressed: audio.playOrPause,
                icon: PlayPause(playing: audio.playing)),
            Expanded(
                child: InkWell(
                  onTap: () => onOpen(item),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(item.name,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                )),
            TextButton(
                onPressed: audio.cycleSpeed, child: Text('${audio.speed}x')),
            IconButton(
                tooltip: 'Dừng',
                onPressed: audio.stop,
                icon: const Icon(AppIcons.x)),
          ]),
        ));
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
      this.shape = _single,
      this.stretch = 0,
      this.solid = 1});

  /// Xem [Arrive.builder].
  final double stretch, solid;
  final UploadTask task;
  final BubbleShape shape;
  final VoidCallback onCancel, onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final failed = task.error != null;
    final source = task.source;
    final state = failed
        ? 'Lỗi: ${task.error}'
        : task.waiting
            ? 'Đang chờ mạng…'
            : null;
    final buttons = [
      if (failed)
        IconButton(
            tooltip: 'Thử lại',
            onPressed: onRetry,
            icon: const Icon(AppIcons.arrowsClockwise)),
      if (source != null || state != null)
        IconButton(
            tooltip: 'Hủy', onPressed: onCancel, icon: const Icon(AppIcons.x)),
    ];
    if (source == null) {
      return _BubbleFrame(
        shape: shape,
        solid: solid,
        child: ConstrainedBox(
          constraints: BoxConstraints(
              minWidth: stretch.clamp(0, 480).toDouble(), maxWidth: 480),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(11, 6, 9, 5),
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DefaultTextStyle.merge(
                    style:
                        TextStyle(fontSize: tg.message, height: 1.3),
                    child: FormattedText(task.text,
                        trailing: failed
                            ? null
                            : SendingClock(
                                color: TgColors.of(context).meta)),
                  ),
                  if (state != null)
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Flexible(
                          child: Text(state,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 13,
                                  color: failed
                                      ? scheme.error
                                      : TgColors.of(context).meta))),
                      ...buttons,
                    ]),
                ]),
          ),
        ),
      );
    }
    return _BubbleFrame(
      shape: shape,
      child: SizedBox(
        width: 330,
        // Chỉ bong bóng này dựng lại theo tiến độ.
        child: ValueListenableBuilder(
          valueListenable: task.sent,
          builder: (context, sent, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ListTile(
                leading: failed
                    ? Icon(AppIcons.warningCircle, color: scheme.error)
                    : TgRadial(
                        color: scheme.primary,
                        size: 40,
                        value: sent == 0 || task.progress == 1
                            ? null
                            : task.progress),
                title: Text(source.name,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                    state ?? '${formatSize(sent)} / ${formatSize(source.size)}',
                    style: TextStyle(
                        color: failed
                            ? readable(
                                scheme.error, [TgColors.of(context).bubble])
                            : TgColors.of(context).meta)),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: buttons),
              ),
              // Chú thích còn đây để lấy lại được khi tệp không gửi được.
              if (task.text.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(11, 0, 9, 7),
                  child: DefaultTextStyle.merge(
                      style: TextStyle(fontSize: tg.message, height: 1.3),
                      child: FormattedText(task.text)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Một lượt tải ảnh thu nhỏ, dùng chung cho mọi nơi đang hiện ảnh đó.
class ThumbJob {
  ThumbJob._(this._key, this._load);
  final String _key;
  final Future<Uint8List?> Function() _load;
  final _done = Completer<Uint8List?>();
  int _users = 0;
  bool _started = false;

  Future<Uint8List?> get bytes => _done.future;

  /// Đã tải xong thì có ngay, khỏi nháy một khung hình trống.
  Uint8List? ready;

  /// Ảnh đã cuộn qua: chưa bắt đầu tải thì bỏ luôn.
  void release() {
    if (--_users == 0 && !_started) ThumbQueue._drop(this);
  }
}

/// Tải vài ảnh thu nhỏ cùng lúc, ảnh vừa hiện ra trước, và giữ vài chục ảnh gần
/// nhất để cuộn không phải tải lại.
abstract final class ThumbQueue {
  static const parallel = 6;
  static const _limit = 80;
  static final _jobs = <String, ThumbJob>{};
  static final _waiting = <ThumbJob>[];
  static int _running = 0;

  static ThumbJob get(NoteStore store, Item item) {
    final key = '${identityHashCode(store)}/${item.id}';
    // Lấy ra rồi đặt lại ở cuối: ảnh lâu không dùng nằm đầu.
    final known = _jobs.remove(key);
    final job = known ?? ThumbJob._(key, () => loadThumbnail(store, item));
    _jobs[key] = job;
    job._users++;
    if (known == null) {
      _waiting.add(job);
      _next();
      if (_jobs.length > _limit) {
        final old =
            _jobs.values.where((j) => j._done.isCompleted).firstOrNull;
        if (old != null) _jobs.remove(old._key);
      }
    }
    return job;
  }

  static void _drop(ThumbJob job) {
    _waiting.remove(job);
    if (identical(_jobs[job._key], job)) _jobs.remove(job._key);
    if (!job._done.isCompleted) job._done.complete(null);
  }

  static void _next() {
    while (_running < parallel && _waiting.isNotEmpty) {
      final job = _waiting.removeLast().._started = true;
      _running++;
      job._load().then((bytes) => bytes, onError: (Object _) => null).then(
          (bytes) {
        _running--;
        // Lỗi, hoặc video vừa tải lên chưa có ảnh: cho phép hỏi lại lần sau.
        if (bytes == null && identical(_jobs[job._key], job)) {
          _jobs.remove(job._key);
        }
        job.ready = bytes;
        job._done.complete(bytes);
        _next();
      });
    }
  }
}

class MediaThumb extends StatefulWidget {
  const MediaThumb(
      {super.key,
      required this.item,
      required this.store,
      this.contained = false,
      this.plain = false});
  final Item item;
  final NoteStore store;

  /// Không vẽ nút phát trên video.
  final bool plain;

  /// Hiện trọn ảnh trên nền trong suốt, dùng trong lúc chờ ảnh gốc.
  final bool contained;

  @override
  State<MediaThumb> createState() => _PreviewState();
}

class _PreviewState extends State<MediaThumb> {
  late ThumbJob _job = ThumbQueue.get(widget.store, widget.item);

  @override
  void initState() {
    super.initState();
    _job;
  }

  @override
  void didUpdateWidget(MediaThumb old) {
    super.didUpdateWidget(old);
    final gotThumbnail =
        old.item.thumbnailUrl == null && widget.item.thumbnailUrl != null;
    if (old.item.id != widget.item.id || gotThumbnail) {
      final previous = _job;
      _job = ThumbQueue.get(widget.store, widget.item);
      previous.release();
    }
  }

  @override
  void dispose() {
    _job.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final contained = widget.contained;
    final placeholder = contained
        ? const SizedBox.shrink()
        : Center(child: Icon(kindIcon(widget.item.kind), size: 48));
    return ColoredBox(
      color: contained
          ? Colors.transparent
          : Theme.of(context).colorScheme.surfaceContainerHighest,
      child: FutureBuilder(
        future: _job.bytes,
        initialData: _job.ready,
        builder: (context, snapshot) {
          final bytes = snapshot.data;
          return Stack(fit: StackFit.expand, children: [
            if (bytes == null)
              placeholder
            else
              Image.memory(bytes,
                  fit: contained ? BoxFit.contain : BoxFit.cover,
                  cacheWidth: 920,
                  gaplessPlayback: true,
                  // Ảnh tải xong thì hiện dần; có sẵn thì hiện ngay.
                  frameBuilder: (_, child, frame, atOnce) => atOnce
                      ? child
                      : AnimatedOpacity(
                          opacity: frame == null ? 0 : 1,
                          duration: Motion.quick,
                          child: child),
                  errorBuilder: (_, _, _) => placeholder),
            if (widget.item.kind == ItemKind.video && !widget.plain)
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
