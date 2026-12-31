import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Android và iPhone dùng kiểu thanh nổi; máy tính và web dùng kiểu nhiều cột.
bool get isMobile =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

/// Khối nổi bo tròn của Telegram trên điện thoại.
class Pill extends StatelessWidget {
  const Pill({super.key, required this.child, this.onTap, this.radius = 26});
  final Widget child;
  final VoidCallback? onTap;
  final double radius;

  @override
  Widget build(BuildContext context) => Material(
        color: Theme.of(context).colorScheme.surface.withValues(alpha: .95),
        elevation: 1,
        shadowColor: Colors.black38,
        borderRadius: BorderRadius.circular(radius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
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
                    borderRadius: BorderRadius.circular(isMobile ? 18 : 10),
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
                                      minWidth: 190,
                                      minHeight: isMobile ? 46 : 36),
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
                                              fontSize: isMobile ? 16 : 14,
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
