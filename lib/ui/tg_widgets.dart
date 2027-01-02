import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icons.dart';
import 'tg_metrics.dart';
import 'tg_motion.dart';

/// Android và iPhone dùng kiểu thanh nổi; máy tính và web dùng kiểu nhiều cột.
bool get isMobile =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

/// Khối nổi bo tròn của Telegram trên điện thoại.
class Pill extends StatelessWidget {
  const Pill({super.key, required this.child, this.onTap, this.radius = 26, this.height = 48});
  final Widget child;
  final VoidCallback? onTap;
  final double radius, height;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final round = BorderRadius.circular(radius);
    // Các thanh này nằm trên mọi khung hình lúc cuộn, nên không cắt theo viền:
    // nội dung bên trong vốn không chạm mép.
    return DecoratedBox(
      decoration: BoxDecoration(
          // Nền tối không thấy bóng đổ, nên thanh nổi sáng hơn nền một chút.
          color: Color.alphaBlend(
                  dark ? Colors.white.withValues(alpha: .05) : Colors.transparent,
                  Theme.of(context).colorScheme.surface)
              .withValues(alpha: .95),
          borderRadius: round,
          boxShadow: dark
              ? null
              : const [
                  BoxShadow(
                      color: Color(0x26000000), blurRadius: 2, offset: Offset(0, 1))
                ]),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
            borderRadius: round,
            onTap: onTap,
            child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: height),
                child: child)),
      ),
    );
  }
}

class TgMenuEntry {
  const TgMenuEntry(this.value, this.icon, this.label, {this.danger = false});
  final String value, label;
  final IconData icon;
  final bool danger;
}

/// Menu tại vị trí bấm; [reactions] là hàng cảm xúc nằm riêng phía trên.
Future<String?> showTgMenu(
  BuildContext context,
  Offset position,
  List<TgMenuEntry> entries, {
  List<String> reactions = const [],
  Set<String> active = const {},
}) =>
    pushLayer<String>(
      context,
      label: 'Đóng menu',
      barrier: isMobile
          ? Colors.black.withValues(alpha: .2)
          : Colors.transparent,
      open: isMobile
          ? Duration(milliseconds: 150 + 16 * entries.length)
          : Motion.fade,
      // Đóng thì cả khối mờ đi và nhích lên 5 dp.
      transition: (_, animation, _, child) {
        final closing = animation.status == AnimationStatus.reverse;
        return Opacity(
            opacity: closing ? animation.value : 1,
            child: Transform.translate(
                offset: Offset(0, closing ? -5 * (1 - animation.value) : 0),
                child: child));
      },
      builder: (context) => SafeArea(
        child: CustomSingleChildLayout(
          delegate: _MenuLayout(position),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (reactions.isNotEmpty) ...[
                ReactionBar(
                    reactions: reactions,
                    active: active,
                    onTap: (tag) => Navigator.pop(context, 'tag:$tag')),
                const SizedBox(height: 6),
              ],
              Flexible(child: _MenuPanel(entries)),
            ],
          ),
        ),
      ),
    );

/// Điện thoại: khung kéo dài từ trên xuống, từng dòng hiện nối nhau. Máy tính:
/// khung nở từ góc.
class _MenuPanel extends StatelessWidget {
  const _MenuPanel(this.entries);
  final List<TgMenuEntry> entries;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final animation = ModalRoute.of(context)!.animation!;
    return AnimatedBuilder(
      animation: animation,
      builder: (context, _) {
        final t = animation.status == AnimationStatus.reverse
            ? 1.0
            : animation.value;
        double part(double length) =>
            Curves.easeOutCirc.transform(min(1, t / length));
        double row(int i) {
          if (!isMobile) return 1;
          final n = entries.length, wave = min(4, n) / n;
          return ((t - i / n * (1 - wave)) / wave).clamp(0, 1).toDouble();
        }

        // Điện thoại: làm mờ nền và từng dòng, không gộp cả khung lại rồi mới mờ.
        return Opacity(
          opacity: isMobile ? 1 : .2 + .8 * part(.3),
          child: PhysicalShape(
            color: isMobile ? scheme.surface.withValues(alpha: t) : scheme.surface,
            elevation: isMobile ? 6 * t : 6,
            shadowColor: Colors.black45,
            clipBehavior: Clip.antiAlias,
            clipper: _Grow(isMobile ? 1 : .5 + .5 * part(.6),
                isMobile ? t : .3 + .7 * part(.9), tg.menuCorner),
            child: Material(
              type: MaterialType.transparency,
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: IntrinsicWidth(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (i, e) in entries.indexed)
                        Transform.translate(
                          offset: Offset(0, -6 * (1 - row(i))),
                          child: _entry(context, e, scheme, row(i)),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// [shown]: độ hiện của dòng, đưa thẳng vào màu cho nhẹ hơn là phủ lớp mờ.
  Widget _entry(BuildContext context, TgMenuEntry e, ColorScheme scheme,
          double shown) =>
      InkWell(
        onTap: () => Navigator.pop(context, e.value),
        child: Container(
          constraints: BoxConstraints(minWidth: 190, minHeight: tg.menuRow),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            Icon(e.icon,
                size: isMobile ? 23 : 20,
                color: (e.danger ? scheme.error : scheme.onSurfaceVariant)
                    .withValues(alpha: shown)),
            const SizedBox(width: 18),
            Flexible(
              child: Text(e.label,
                  style: TextStyle(
                      fontSize: tg.menuText,
                      color: (e.danger ? scheme.error : scheme.onSurface)
                          .withValues(alpha: shown))),
            ),
          ]),
        ),
      );
}

/// Phần đã lộ ra của một khung đang nở từ góc trên bên trái.
class _Grow extends CustomClipper<Path> {
  const _Grow(this.width, this.height, this.corner);
  final double width, height, corner;

  @override
  Path getClip(Size size) => Path()
    ..addRRect(RRect.fromRectAndRadius(
        Offset.zero & Size(size.width * width, size.height * height),
        Radius.circular(corner)));

  @override
  bool shouldReclip(_Grow old) =>
      old.width != width || old.height != height || old.corner != corner;
}

class ReactionBar extends StatefulWidget {
  const ReactionBar(
      {super.key,
      required this.reactions,
      required this.active,
      required this.onTap});
  final List<String> reactions;
  final Set<String> active;
  final void Function(String) onTap;

  @override
  State<ReactionBar> createState() => _ReactionBarState();
}

class _ReactionBarState extends State<ReactionBar>
    with SingleTickerProviderStateMixin {
  // 250 ms cho khung; các hình nảy ra lần lượt, xong trễ hơn một chút.
  late final _show = AnimationController(
      vsync: Steady(this), duration: const Duration(milliseconds: 420))
    ..forward();

  @override
  void dispose() {
    _show.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: _show,
      builder: (context, _) {
        final ms = _show.value * 420;
        final open = const Overshoot(.5).transform(min(1, ms / 250));
        double pop(int i) => const Overshoot(1.5)
            .transform(((ms - 40 - i * 25) / 200).clamp(0, 1).toDouble());
        final shown = min(1.0, ms / 120);
        return PhysicalShape(
            color: scheme.surface.withValues(alpha: shown),
            elevation: 6 * shown,
            shadowColor: Colors.black45,
            clipBehavior: Clip.antiAlias,
            clipper: _Grow(min(1, .2 + .8 * open), 1, 40),
            child: Material(
              type: MaterialType.transparency,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  for (final (i, tag) in widget.reactions.indexed)
                    InkResponse(
                      radius: 20,
                      onTap: () => widget.onTap(tag),
                      child: Container(
                        padding: const EdgeInsets.all(5),
                        decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: widget.active.contains(tag)
                                ? scheme.primary.withValues(alpha: .25)
                                : null),
                        child: Transform.scale(
                            scale: pop(i),
                            child: Text(tag,
                                style: const TextStyle(fontSize: 21))),
                      ),
                    ),
                ]),
              ),
            ),
        );
      },
    );
  }
}

class _MenuLayout extends SingleChildLayoutDelegate {
  _MenuLayout(this.at);
  final Offset at;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen().deflate(const EdgeInsets.all(8));

  @override
  Offset getPositionForChild(Size size, Size child) => Offset(
        at.dx + child.width > size.width - 8
            ? (at.dx - child.width).clamp(8, size.width - child.width - 8)
            : at.dx,
        at.dy.clamp(8, size.height - child.height - 8),
      );

  @override
  bool shouldRelayout(_MenuLayout old) => old.at != at;
}

/// Nút thẻ ở trang thông tin: biểu tượng trên, chữ dưới.
class ActionCard extends StatelessWidget {
  const ActionCard(
      {super.key, required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final void Function(Offset) onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Expanded(
      child: Material(
        color: scheme.surface,
        elevation: .5,
        borderRadius: BorderRadius.circular(isMobile ? 16 : 8),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTapUp: (d) => onTap(d.globalPosition),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: Column(children: [
              Icon(icon, size: 22, color: scheme.onSurface),
              const SizedBox(height: 3),
              Text(label, style: const TextStyle(fontSize: 12)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Bỏ qua cú kéo bắt đầu sát mép trái: chỗ đó dành để vuốt quay lại.
class _AwayFromEdge extends HorizontalDragGestureRecognizer {
  @override
  bool isPointerAllowed(PointerEvent event) =>
      event.position.dx > 24 && super.isPointerAllowed(event);
}

/// Kéo sang trái quá [_enough] rồi thả để trả lời, như Telegram.
class SwipeToReply extends StatefulWidget {
  const SwipeToReply(
      {super.key,
      required this.child,
      required this.onReply,
      this.enabled = true});
  final Widget child;
  final bool enabled;
  final VoidCallback onReply;

  @override
  State<SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<SwipeToReply>
    with SingleTickerProviderStateMixin {
  static const _enough = 50.0, _most = 78.0;
  late final AnimationController _back;
  double _moved = 0, _from = 0;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _back = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 180))
      ..addListener(
          () => setState(() => _moved =
              _from * (1 - const Decelerate().transform(_back.value))));
  }

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  void _drag(DragUpdateDetails d) {
    final moved = (_moved - d.delta.dx).clamp(0, _most).toDouble();
    final ready = moved >= _enough;
    if (ready && !_ready) HapticFeedback.lightImpact();
    setState(() {
      _moved = moved;
      _ready = ready;
    });
  }

  void _release({required bool reply}) {
    if (reply && _ready) widget.onReply();
    _ready = false;
    _from = _moved;
    if (_from > 0) _back.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) => RawGestureDetector(
        gestures: {
          if (widget.enabled) _AwayFromEdge: GestureRecognizerFactoryWithHandlers<_AwayFromEdge>(
              _AwayFromEdge.new,
              (r) => r
                ..gestureSettings = MediaQuery.maybeGestureSettingsOf(context)
                ..onStart = ((_) => _back.stop())
                ..onUpdate = _drag
                ..onEnd = ((_) => _release(reply: true))
                ..onCancel = (() => _release(reply: false))),
        },
        child: Stack(children: [
          Transform.translate(
              offset: Offset(-_moved, 0), child: widget.child),
          if (_moved > 0)
            Positioned(
              right: 14,
              top: 0,
              bottom: 0,
              child: Center(
                child: Opacity(
                  opacity: (_moved / _enough).clamp(0, 1),
                  child: Transform.scale(
                    scale: (_moved / _enough).clamp(0, 1).toDouble(),
                    child: AnimatedScale(
                      // Đủ xa thì nảy lên, báo là thả tay sẽ trả lời.
                      scale: _ready ? 1.15 : 1,
                      duration: Motion.quick,
                      curve: const Overshoot(4),
                      child: Stack(alignment: Alignment.center, children: [
                        const CircleAvatar(
                            radius: 16,
                            backgroundColor: Colors.black38,
                            foregroundColor: Colors.white,
                            child: Icon(AppIcons.arrowBendUpLeft, size: 20)),
                        if (!_ready)
                          SizedBox.square(
                            dimension: 32,
                            child: CircularProgressIndicator(
                                value: (_moved / _enough).clamp(0, 1),
                                strokeWidth: 2,
                                color: Colors.white70),
                          ),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
        ]),
      );
}

/// Một đoạn chữ vừa bấm được vừa giữ lâu được. Là một TapGestureRecognizer để
/// trình đọc màn hình vẫn nhận ra đó là liên kết.
class LinkGesture extends TapGestureRecognizer {
  LinkGesture(
      {required VoidCallback onTap, required void Function(Offset) onHold})
      : _hold = LongPressGestureRecognizer()
          ..onLongPressStart = ((d) => onHold(d.globalPosition)) {
    this
      ..onTap = onTap
      ..onSecondaryTapUp = (d) => onHold(d.globalPosition);
  }
  final LongPressGestureRecognizer _hold;

  @override
  void addPointer(PointerDownEvent event) {
    super.addPointer(event);
    if (isMobile) _hold.addPointer(event);
  }

  @override
  void dispose() {
    _hold.dispose();
    super.dispose();
  }
}
