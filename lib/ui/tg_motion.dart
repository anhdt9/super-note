import 'dart:math';

import 'package:flutter/scheduler.dart';
import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoRouteTransitionMixin;
import 'package:material_ui/material_ui.dart';

import 'tg_widgets.dart';

/// Chậm dần về cuối; [factor] càng lớn càng gắt.
class Decelerate extends Curve {
  const Decelerate([this.factor = 1]);
  final double factor;
  @override
  double transformInternal(double t) => 1 - pow(1 - t, 2 * factor).toDouble();
}

/// Vọt quá đích một chút rồi lùi lại.
class Overshoot extends Curve {
  const Overshoot([this.tension = 2]);
  final double tension;
  @override
  double transformInternal(double t) {
    final x = t - 1;
    return x * x * ((tension + 1) * x + tension) + 1;
  }
}

/// Đường cong và thời lượng đo theo Telegram.
abstract final class Motion {
  static const ease = Cubic(.25, .1, .25, 1);
  static const easeOut = Cubic(0, 0, .58, 1);
  static const quint = Cubic(.23, 1, .32, 1);

  /// Danh sách tin và bàn phím: nhích chậm, lao nhanh, rồi hãm.
  static const list = Cubic(.1992, .0106, .2792, .9103);

  static const quick = Duration(milliseconds: 150);
  static const fade = Duration(milliseconds: 200);
  static const move = Duration(milliseconds: 250);
  static const sheetIn = Duration(milliseconds: 400);

  /// Máy tính hiện tin mới nhanh hơn và hãm theo cung tròn.
  static Duration get arrive => isMobile ? move : quick;
  static Curve get arriveCurve => isMobile ? list : Curves.easeOutCirc;

  static const sheet = AnimationStyle(
      duration: sheetIn,
      curve: quint,
      reverseDuration: move,
      reverseCurve: Curves.easeIn);

  static const bulletin = AnimationStyle(
      duration: Duration(milliseconds: 255),
      reverseDuration: Duration(milliseconds: 175));
}

/// Nhịp cho các chuyển động: khung nào dựng lâu thì chuyển động chờ nó chứ không
/// nhảy cóc qua. Telegram cũng giới hạn mỗi bước như vậy.
class Steady implements TickerProvider {
  const Steady(this._from);
  final TickerProvider _from;

  static const _most = Duration(milliseconds: 20);

  /// Bài kiểm thử tua thời gian từng đoạn dài nên phải tắt.
  @visibleForTesting
  static bool enabled = true;

  @override
  Ticker createTicker(TickerCallback onTick) {
    var last = Duration.zero, shown = Duration.zero;
    return _from.createTicker((elapsed) {
      if (!enabled) return onTick(elapsed);
      if (elapsed < last || elapsed == Duration.zero) {
        last = shown = Duration.zero;
      }
      final step = elapsed - last;
      shown += step > _most ? _most : step;
      last = elapsed;
      onTick(shown);
    });
  }
}

AnimationController _steady(TransitionRoute<Object?> route) =>
    AnimationController(
        vsync: Steady(route.navigator!),
        duration: route.transitionDuration,
        reverseDuration: route.reverseTransitionDuration,
        debugLabel: route.debugLabel);

/// Trang mở bằng lệnh.
class TgPageRoute<T> extends MaterialPageRoute<T> {
  TgPageRoute({required super.builder});
  @override
  AnimationController createAnimationController() => _steady(this);
}

/// Trang nằm trong danh sách trang của màn hình chính.
class TgPage<T> extends MaterialPage<T> {
  const TgPage({required super.child, super.key});
  @override
  Route<T> createRoute(BuildContext context) => _TgPageRoute<T>(this);
}

class _TgPageRoute<T> extends PageRoute<T>
    with MaterialRouteTransitionMixin<T> {
  _TgPageRoute(TgPage<T> page) : super(settings: page);
  @override
  Widget buildContent(BuildContext context) =>
      (settings as TgPage<T>).child;
  @override
  bool get maintainState => true;
  @override
  AnimationController createAnimationController() => _steady(this);
}

/// Android mở trang bằng cách hiện dần và dịch 48 dp; đang vuốt mép để quay lại
/// thì trang đi theo ngón tay. iPhone luôn trượt cả trang.
class TgPageTransitions extends PageTransitionsBuilder {
  const TgPageTransitions({this.slides = false});
  final bool slides;

  @override
  Duration get transitionDuration => slides
      ? const Duration(milliseconds: 400)
      : isMobile
          ? Motion.quick
          : const Duration(milliseconds: 240);

  @override
  Duration get reverseTransitionDuration => transitionDuration;

  @override
  Widget buildTransitions<T>(
      PageRoute<T> route,
      BuildContext context,
      Animation<double> animation,
      Animation<double> secondaryAnimation,
      Widget child) {
    // Trang bên dưới cũng phải trượt theo khi trang trên đang bị kéo đi.
    final dragging = route.navigator?.userGestureInProgress ?? false;
    final full = slides || dragging;
    final page = CupertinoRouteTransitionMixin.buildPageTransitions<T>(
        route,
        context,
        full ? animation : kAlwaysCompleteAnimation,
        full ? secondaryAnimation : kAlwaysDismissedAnimation,
        child);
    const curve = Decelerate(1.5);
    final t = animation.value;
    final shown = full
        ? 1.0
        : animation.status == AnimationStatus.reverse
            ? 1 - curve.transform(1 - t)
            : curve.transform(t);
    return Opacity(
      opacity: shown,
      child: Transform.translate(
          offset: Offset(48 * (1 - shown), 0), child: page),
    );
  }
}

class _DialogRoute<T> extends RawDialogRoute<T> {
  _DialogRoute(
      {required super.pageBuilder,
      required super.transitionBuilder,
      super.barrierDismissible,
      super.barrierLabel,
      super.barrierColor,
      super.transitionDuration,
      required this.reverse});
  final Duration reverse;
  @override
  Duration get reverseTransitionDuration => reverse;
  @override
  AnimationController createAnimationController() => _steady(this);
}

/// Lớp nổi có thời lượng đóng khác thời lượng mở.
Future<T?> pushLayer<T>(
  BuildContext context, {
  required Widget Function(BuildContext) builder,
  required RouteTransitionsBuilder transition,
  Duration open = Motion.fade,
  Duration close = Motion.quick,
  Color barrier = Colors.transparent,
  String label = 'Đóng',
  bool dismissible = true,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  return navigator.push(_DialogRoute<T>(
      pageBuilder: (_, _, _) => themes.wrap(Builder(builder: builder)),
      transitionBuilder: transition,
      barrierDismissible: dismissible,
      barrierLabel: label,
      barrierColor: barrier,
      transitionDuration: open,
      reverse: close));
}

/// Hộp thoại nở từ 90% trên điện thoại; máy tính chỉ hiện dần.
Future<T?> showTgDialog<T>(
        {required BuildContext context,
        required Widget Function(BuildContext) builder,
        bool barrierDismissible = true}) =>
    pushLayer<T>(
      context,
      dismissible: barrierDismissible,
      builder: (context) => SafeArea(child: builder(context)),
      open: const Duration(milliseconds: 220),
      close: const Duration(milliseconds: 220),
      barrier: Colors.black54,
      transition: (_, animation, _, child) {
        final t = animation.value;
        // Độ mờ xong trong 150 ms đầu, sớm hơn phần nở.
        final shown = const Decelerate(1.5).transform(min(1, t * 220 / 150));
        final scale =
            isMobile ? .9 + .1 * const Decelerate(2.5).transform(t) : 1.0;
        return Opacity(
            opacity: shown, child: Transform.scale(scale: scale, child: child));
      },
    );

/// Mở ra và thu lại theo chiều cao. Khi [child] thành null thì vẫn giữ nội dung
/// cũ tới lúc thu xong.
class Reveal extends StatefulWidget {
  const Reveal(
      {super.key,
      required this.child,
      this.duration = Motion.move,
      this.curve = Motion.list,
      this.fromBottom = false});
  final Widget? child;
  final Duration duration;
  final Curve curve;

  /// Nội dung trồi lên từ mép dưới thay vì được kéo xuống từ mép trên.
  final bool fromBottom;

  @override
  State<Reveal> createState() => _RevealState();
}

class _RevealState extends State<Reveal> with SingleTickerProviderStateMixin {
  /// Chỉ tạo khi có gì để hiện; phần lớn các dòng không bao giờ dùng tới.
  AnimationController? _run;
  AnimationController get _open => _run ??= AnimationController(
      vsync: Steady(this),
      duration: widget.duration,
      value: _last == null ? 0 : 1);
  late Widget? _last = widget.child;

  @override
  void didUpdateWidget(Reveal old) {
    super.didUpdateWidget(old);
    final child = widget.child;
    if (child != null) {
      final open = _open;
      _last = child;
      if (!open.isCompleted) open.forward();
    } else if (old.child != null) {
      _open.reverse();
    }
  }

  @override
  void dispose() {
    _run?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _last == null
      ? const SizedBox.shrink()
      : AnimatedBuilder(
        animation: _open,
        builder: (context, _) {
          final last = _last;
          if (last == null || _open.isDismissed) return const SizedBox.shrink();
          final t = widget.curve.transform(_open.value);
          return ClipRect(
            clipBehavior: _open.isCompleted ? Clip.none : Clip.hardEdge,
            child: Align(
              alignment: widget.fromBottom
                  ? Alignment.topCenter
                  : Alignment.bottomCenter,
              heightFactor: t,
              child: Opacity(
                opacity: t.clamp(0, 1),
                child: IgnorePointer(
                    ignoring: widget.child == null, child: last),
              ),
            ),
          );
        },
      );
}

/// Hiện và ẩn bằng cách nở, mờ và dịch, không đổi bố cục xung quanh.
class Appear extends StatefulWidget {
  const Appear(
      {super.key,
      required this.child,
      this.scale = .7,
      this.dy = 0,
      this.duration = const Duration(milliseconds: 280),
      this.curve = const Decelerate(),
      this.fromStart = false,
      this.alignment = Alignment.center});

  /// null: ẩn.
  final Widget? child;
  final double scale, dy;
  final Duration duration;
  final Curve curve;
  final Alignment alignment;

  /// Chạy hiệu ứng ngay lần dựng đầu.
  final bool fromStart;

  @override
  State<Appear> createState() => _AppearState();
}

class _AppearState extends State<Appear> with SingleTickerProviderStateMixin {
  AnimationController? _run;
  AnimationController get _shown => _run ??= AnimationController(
      vsync: Steady(this),
      duration: widget.duration,
      value: _last == null || widget.fromStart ? 0 : 1);
  late Widget? _last = widget.child;

  @override
  void initState() {
    super.initState();
    if (widget.fromStart && widget.child != null) _shown.forward();
  }

  @override
  void didUpdateWidget(Appear old) {
    super.didUpdateWidget(old);
    if (widget.child != null) {
      final shown = _shown;
      _last = widget.child;
      if (!shown.isCompleted) shown.forward();
    } else if (old.child != null) {
      _shown.reverse();
    }
  }

  @override
  void dispose() {
    _run?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _last == null
      ? const SizedBox.shrink()
      : AnimatedBuilder(
        animation: _shown,
        builder: (context, _) {
          final last = _last;
          if (last == null || _shown.isDismissed && widget.child == null) {
            return const SizedBox.shrink();
          }
          final t = widget.curve.transform(_shown.value);
          return IgnorePointer(
            ignoring: widget.child == null,
            child: Opacity(
              opacity: t.clamp(0, 1),
              child: Transform.translate(
                offset: Offset(0, widget.dy * (1 - t)),
                child: Transform.scale(
                    alignment: widget.alignment,
                    scale: widget.scale + (1 - widget.scale) * t,
                    child: last),
              ),
            ),
          );
        },
      );
}

/// Đổi biểu tượng: cái cũ thu nhỏ và mờ đi, cái mới nở ra.
class SwapIcon extends StatelessWidget {
  const SwapIcon({super.key, required this.child, this.duration = Motion.quick});
  final Widget child;
  final Duration duration;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
      duration: duration,
      transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: ScaleTransition(
              scale: Tween(begin: .1, end: 1.0).animate(animation),
              child: child)),
      child: child);
}

/// Thanh trên đổi nội dung: mờ chéo, không đẩy bố cục.
class SwapBar extends StatelessWidget {
  const SwapBar({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
      duration: Motion.fade,
      switchInCurve: Motion.ease,
      switchOutCurve: Motion.ease,
      layoutBuilder: (current, previous) => Stack(
              alignment: Alignment.topCenter,
              children: [
                for (final old in previous)
                  Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      child: IgnorePointer(child: old)),
                ?current,
              ]),
      child: child);
}

/// Dòng của danh sách đổi chỗ thì trượt từ chỗ cũ tới chỗ mới.
class MovingRow extends StatefulWidget {
  const MovingRow({super.key, required this.index, required this.child});
  final int index;
  final Widget child;

  @override
  State<MovingRow> createState() => _MovingRowState();
}

class _MovingRowState extends State<MovingRow>
    with SingleTickerProviderStateMixin {
  AnimationController? _move;
  double _from = 0;

  @override
  void didUpdateWidget(MovingRow old) {
    super.didUpdateWidget(old);
    final steps = old.index - widget.index;
    final box = context.findRenderObject();
    if (steps == 0 || box is! RenderBox || !box.hasSize) return;
    final move = _move ??=
        AnimationController(vsync: Steady(this), duration: Motion.move);
    final left = _from * (1 - Motion.list.transform(move.value));
    _from = steps * box.size.height + (move.isAnimating ? left : 0);
    move.forward(from: 0);
  }

  @override
  void dispose() {
    _move?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final move = _move;
    return AnimatedBuilder(
      animation: move ?? kAlwaysCompleteAnimation,
      builder: (_, child) => Transform.translate(
          offset: Offset(
              0,
              move == null
                  ? 0
                  : _from * (1 - Motion.list.transform(move.value))),
          child: child),
      child: widget.child,
    );
  }
}

/// Khoảng trống còn lại sau khi một tin bị xóa, thu dần về 0.
class Closing extends StatefulWidget {
  const Closing({super.key, required this.height});
  final double height;

  @override
  State<Closing> createState() => _ClosingState();
}

class _ClosingState extends State<Closing>
    with SingleTickerProviderStateMixin {
  late final _closed =
      AnimationController(vsync: Steady(this), duration: Motion.move)
        ..forward();

  @override
  void dispose() {
    _closed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
      animation: _closed,
      builder: (_, _) => SizedBox(
          height: widget.height * (1 - Motion.list.transform(_closed.value))));
}

/// Một tin vừa tới, và nơi nó bay ra.
class Arrival {
  Arrival({this.from}) : start = DateTime.now();

  /// Khung ô nhập lúc bấm gửi; null thì tin chỉ đẩy danh sách lên.
  final Rect? from;
  DateTime start;
  bool _seen = false;

  /// Khung hình đầu có thể đến trễ: chuyển động tính từ lúc tin hiện ra.
  void begin() {
    if (!_seen && running) start = DateTime.now();
    _seen = true;
  }

  double get progress =>
      DateTime.now().difference(start).inMicroseconds /
      Motion.arrive.inMicroseconds;
  bool get running => progress < 1;
}

/// Bọc mỗi tin. Tin mới đẩy danh sách lên; chữ vừa gửi bay từ ô nhập lên chỗ
/// của nó.
class Arrive extends StatefulWidget {
  const Arrive({super.key, required this.arrival, required this.builder});
  final Arrival? arrival;

  /// [stretch]: bề rộng tối thiểu của bong bóng lúc đang bay, bắt đầu bằng ô
  /// nhập rồi co về cỡ thật. [solid]: độ đậm của nền bong bóng.
  final Widget Function(BuildContext, double stretch, double solid) builder;

  @override
  State<Arrive> createState() => _ArriveState();
}

class _ArriveState extends State<Arrive> with SingleTickerProviderStateMixin {
  AnimationController? _run;
  final _above = OverlayPortalController();

  @override
  void initState() {
    super.initState();
    _begin();
  }

  @override
  void didUpdateWidget(Arrive old) {
    super.didUpdateWidget(old);
    if (widget.arrival != old.arrival) _begin();
  }

  void _begin() {
    final arrival = widget.arrival?..begin();
    if (arrival == null || !arrival.running) return;
    _run?.dispose();
    final run = _run =
        AnimationController(vsync: Steady(this), duration: Motion.arrive);
    if (arrival.from != null) {
      _above.show();
      run.addStatusListener((status) {
        if (status.isCompleted && mounted) setState(_above.hide);
      });
    }
    run.forward(from: arrival.progress.clamp(0, 1).toDouble());
  }

  @override
  void dispose() {
    _run?.dispose();
    super.dispose();
  }

  Widget _flying(BuildContext context, OverlayChildLayoutInfo info) {
    final from = widget.arrival?.from;
    final run = _run;
    if (from == null || run == null) return const SizedBox.shrink();
    return AnimatedBuilder(
      animation: run,
      builder: (context, _) {
        final t = run.value;
        final rise = Motion.arriveCurve.transform(t);
        final side = Motion.easeOut.transform(Motion.quint.transform(t));
        final end = MatrixUtils.transformPoint(
            info.childPaintTransform, Offset(0, info.childSize.height));
        return Stack(children: [
          Positioned(
            left: end.dx,
            width: info.childSize.width,
            bottom: info.overlaySize.height -
                end.dy -
                (from.bottom - end.dy - 1) * (1 - rise),
            child: IgnorePointer(
              child: widget.builder(
                  context,
                  // Luôn lớn hơn 0 để phân biệt với bản nằm trong danh sách.
                  max(
                      .01,
                      (end.dx + info.childSize.width - 8 - from.left + 11) *
                          (1 - side)),
                  min(1, t / .4)),
            ),
          ),
        ]);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final run = _run;
    // Tin cũ thì chỉ là chính nó, khỏi bọc thêm.
    if (widget.arrival == null && run == null) {
      return SizedBox(
          width: double.infinity, child: widget.builder(context, 0, 1));
    }
    final flies = _above.isShowing;
    final row = SizedBox(
        width: double.infinity, child: widget.builder(context, 0, 1));
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _above,
      overlayChildBuilder: _flying,
      child: AnimatedBuilder(
        animation: run ?? kAlwaysCompleteAnimation,
        builder: (_, child) {
          final t = run == null ? 1.0 : Motion.arriveCurve.transform(run.value);
          return ClipRect(
            clipBehavior: t < 1 ? Clip.hardEdge : Clip.none,
            child: Align(
                alignment: Alignment.topCenter,
                heightFactor: max(t, .001),
                child: child),
          );
        },
        child: Opacity(opacity: flies ? 0 : 1, child: row),
      ),
    );
  }
}
