import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icons.dart';
import 'tg_metrics.dart';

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
  Widget build(BuildContext context) => Material(
        // Nền tối không thấy bóng đổ, nên thanh nổi sáng hơn nền một chút.
        color: Color.alphaBlend(
                Theme.of(context).brightness == Brightness.dark
                    ? Colors.white.withValues(alpha: .05)
                    : Colors.transparent,
                Theme.of(context).colorScheme.surface)
            .withValues(alpha: .95),
        elevation: 1,
        shadowColor: Colors.black38,
        borderRadius: BorderRadius.circular(radius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: height),
                child: child)),
      );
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
    showGeneralDialog<String>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Đóng menu',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 120),
      transitionBuilder: (_, animation, _, child) => FadeTransition(
          opacity: animation,
          child: ScaleTransition(
              scale: Tween(begin: .96, end: 1.0).animate(animation),
              child: child)),
      pageBuilder: (context, _, _) {
        final scheme = Theme.of(context).colorScheme;
        return SafeArea(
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
                Flexible(
                  child: Material(
                    color: scheme.surface,
                    elevation: 6,
                    shadowColor: Colors.black45,
                    borderRadius: BorderRadius.circular(tg.menuCorner),
                    clipBehavior: Clip.antiAlias,
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: IntrinsicWidth(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final e in entries)
                              InkWell(
                                onTap: () => Navigator.pop(context, e.value),
                                child: Container(
                                  constraints: BoxConstraints(
                                      minWidth: 190, minHeight: tg.menuRow),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 16),
                                  child: Row(children: [
                                    Icon(e.icon,
                                        size: isMobile ? 23 : 20,
                                        color: e.danger
                                            ? scheme.error
                                            : scheme.onSurfaceVariant),
                                    const SizedBox(width: 18),
                                    Flexible(
                                      child: Text(e.label,
                                          style: TextStyle(
                                              fontSize: tg.menuText,
                                              color: e.danger
                                                  ? scheme.error
                                                  : null)),
                                    ),
                                  ]),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

class ReactionBar extends StatelessWidget {
  const ReactionBar(
      {super.key,
      required this.reactions,
      required this.active,
      required this.onTap});
  final List<String> reactions;
  final Set<String> active;
  final void Function(String) onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      elevation: 6,
      shadowColor: Colors.black45,
      shape: const StadiumBorder(),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          for (final tag in reactions)
            InkResponse(
              radius: 20,
              onTap: () => onTap(tag),
              child: Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: active.contains(tag)
                        ? scheme.primary.withValues(alpha: .25)
                        : null),
                child: Text(tag, style: const TextStyle(fontSize: 21)),
              ),
            ),
        ]),
      ),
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
  const SwipeToReply({super.key, required this.child, required this.onReply});
  final Widget child;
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
          () => setState(() => _moved = _from * (1 - _back.value)));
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
          _AwayFromEdge: GestureRecognizerFactoryWithHandlers<_AwayFromEdge>(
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
                  child: CircleAvatar(
                      radius: _ready ? 17 : 15,
                      backgroundColor: Colors.black38,
                      foregroundColor: Colors.white,
                      child: const Icon(AppIcons.arrowBendUpLeft, size: 20)),
                ),
              ),
            ),
        ]),
      );
}
