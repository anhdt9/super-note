import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'tg_motion.dart';

/// Ghi nhớ những tin đang hiện, để chụp lại đúng lúc chúng bị xóa.
class Snapshots {
  final _shown = <String, _SnapshotState>{};

  double? heightOf(String id) {
    final box = _shown[id]?.context.findRenderObject();
    return box is RenderBox && box.hasSize ? box.size.height : null;
  }

  /// Tin nằm ngang chỗ [at] trên màn hình.
  String? idAt(Offset at) {
    for (final MapEntry(:key, :value) in _shown.entries) {
      final box = value.context.findRenderObject();
      if (box is! RenderBox || !box.hasSize) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      if (at.dy >= top && at.dy < top + box.size.height) return key;
    }
    return null;
  }

  /// Ảnh của tin và chỗ của nó trên màn hình; null nếu không chụp được.
  ({ui.Image image, Rect rect})? take(String id) {
    final box = _shown[id]?._boundary.currentContext?.findRenderObject();
    if (box is! RenderRepaintBoundary || !box.hasSize || box.size.isEmpty) {
      return null;
    }
    try {
      final image = box.toImageSync(pixelRatio: 2);
      return (image: image, rect: box.localToGlobal(Offset.zero) & box.size);
    } catch (_) {
      // Tin chưa kịp vẽ lần nào thì khỏi tan.
      return null;
    }
  }
}

class Snapshot extends StatefulWidget {
  const Snapshot(
      {super.key, required this.id, required this.all, required this.builder});
  final String id;
  final Snapshots all;

  /// Nhận khóa để đặt quanh phần sẽ chụp.
  final Widget Function(Key boundary) builder;

  @override
  State<Snapshot> createState() => _SnapshotState();
}

class _SnapshotState extends State<Snapshot> {
  final _boundary = GlobalKey();

  @override
  void initState() {
    super.initState();
    widget.all._shown[widget.id] = this;
  }

  @override
  void didUpdateWidget(Snapshot old) {
    super.didUpdateWidget(old);
    if (old.id == widget.id) return;
    if (old.all._shown[old.id] == this) old.all._shown.remove(old.id);
    widget.all._shown[widget.id] = this;
  }

  @override
  void dispose() {
    if (widget.all._shown[widget.id] == this) {
      widget.all._shown.remove(widget.id);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_boundary);
}

/// Tin bị xóa tan thành bụi: vỡ dần từ trái sang phải, bay nhẹ lên trên.
class Dust extends StatefulWidget {
  const Dust(
      {super.key, required this.image, required this.rect, required this.onDone});
  final ui.Image image;

  /// Vị trí trong khung chứa.
  final Rect rect;
  final VoidCallback onDone;

  @override
  State<Dust> createState() => _DustState();
}

class _DustState extends State<Dust> with SingleTickerProviderStateMixin {
  static const _seconds = 1.7;
  late final _time = AnimationController(
      vsync: Steady(this),
      duration: Duration(milliseconds: (_seconds * 1000).round()),
      upperBound: _seconds)
    ..addStatusListener((status) {
      if (status.isCompleted) widget.onDone();
    })
    ..forward();
  late final _grains = _Grains(widget.image, widget.rect);

  @override
  void dispose() {
    _time.dispose();
    widget.image.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
      child: CustomPaint(
          size: Size.infinite, painter: _DustPainter(_grains, _time)));
}

/// Các hạt cắt từ ảnh của tin, mỗi hạt có hướng bay và tuổi thọ riêng.
class _Grains {
  _Grains(this.image, Rect rect) {
    // Giữ số hạt vừa phải để máy yếu vẫn mượt.
    final cell = max(2.0, sqrt(rect.width * rect.height / 9000));
    final columns = (rect.width / cell).ceil(), rows = (rect.height / cell).ceil();
    final scale = image.width / rect.width;
    count = columns * rows;
    at = Float32List(count * 2);
    speed = Float32List(count * 2);
    life = Float32List(count);
    delay = Float32List(count);
    source = Float32List(count * 4);
    final random = Random(7);
    for (var i = 0; i < count; i++) {
      final x = i % columns, y = i ~/ columns;
      at[i * 2] = rect.left + x * cell;
      at[i * 2 + 1] = rect.top + y * cell;
      final angle = random.nextDouble() * 2 * pi;
      final v = (.1 + random.nextDouble() * .1) * 260;
      speed[i * 2] = cos(angle) * v;
      speed[i * 2 + 1] = sin(angle) * v;
      life[i] = (.7 + random.nextDouble() * .8) / 1.15;
      delay[i] = x / columns * .6;
      source[i * 4] = x * cell * scale;
      source[i * 4 + 1] = y * cell * scale;
      source[i * 4 + 2] = min((x + 1) * cell * scale, image.width.toDouble());
      source[i * 4 + 3] = min((y + 1) * cell * scale, image.height.toDouble());
    }
    shrink = 1 / scale;
  }
  final ui.Image image;
  late final int count;
  late final double shrink;
  late final Float32List at, speed, life, delay, source;
}

class _DustPainter extends CustomPainter {
  _DustPainter(this.grains, this.time) : super(repaint: time);
  final _Grains grains;
  final Animation<double> time;

  @override
  void paint(Canvas canvas, Size size) {
    final g = grains;
    final places = Float32List(g.count * 4);
    final colors = Int32List(g.count);
    for (var i = 0; i < g.count; i++) {
      // Mỗi cột khởi hành trễ hơn cột bên trái, và tăng tốc trong 0,2 giây.
      final t = time.value - g.delay[i] + .1;
      final moved = t <= 0
          ? .0
          : t < .2
              ? t * t / .4
              : t - .1;
      final left = g.life[i] - 1.2 * moved;
      final vx = g.speed[i * 2], vy = g.speed[i * 2 + 1];
      places[i * 4] = g.shrink;
      places[i * 4 + 2] =
          g.at[i * 2] + vx * moved + (vx > 0 ? 3 : -3) * min(moved, 1);
      places[i * 4 + 3] =
          g.at[i * 2 + 1] + vy * moved - 65 / 2 * moved * moved;
      colors[i] =
          ((left / .55).clamp(0, 1) * 255).round() << 24 | 0xFFFFFF;
    }
    canvas.drawRawAtlas(g.image, places, g.source, colors, BlendMode.modulate,
        null, Paint()..filterQuality = FilterQuality.low);
  }

  @override
  bool shouldRepaint(_DustPainter old) => old.grains != grains;
}

/// Cảm xúc vừa thả: hình lớn nở ra tại chỗ chạm, các hình nhỏ bắn quanh.
void burstEmoji(BuildContext context, Offset at, String emoji) {
  final overlay = Overlay.maybeOf(context);
  final box = overlay?.context.findRenderObject();
  if (overlay == null || box is! RenderBox) return;
  final place = box.globalToLocal(at);
  late final OverlayEntry entry;
  entry = OverlayEntry(
      builder: (_) => Positioned.fill(
          child: IgnorePointer(
              child: _Burst(at: place, emoji: emoji, onDone: entry.remove))));
  overlay.insert(entry);
}

class _Burst extends StatefulWidget {
  const _Burst({required this.at, required this.emoji, required this.onDone});
  final Offset at;
  final String emoji;
  final VoidCallback onDone;

  @override
  State<_Burst> createState() => _BurstState();
}

class _BurstState extends State<_Burst> with SingleTickerProviderStateMixin {
  late final _time = AnimationController(
      vsync: Steady(this), duration: const Duration(milliseconds: 900))
    ..addStatusListener((status) {
      if (status.isCompleted) widget.onDone();
    })
    ..forward();
  final _sparks = [
    for (var i = 0; i < 7; i++)
      (
        angle: -pi / 2 + (i - 3) * .55,
        far: 60.0 + i * 37 % 30,
        size: 16.0 + i * 13 % 9,
      )
  ];

  @override
  void dispose() {
    _time.dispose();
    super.dispose();
  }

  Widget _glyph(Offset center, double size, double scale, double opacity) =>
      Positioned(
        left: center.dx - size,
        top: center.dy - size,
        width: size * 2,
        height: size * 2,
        child: Opacity(
          opacity: opacity.clamp(0, 1),
          child: Transform.scale(
            scale: scale,
            child: Center(
                child: Text(widget.emoji,
                    textScaler: TextScaler.noScaling,
                    style: TextStyle(
                        fontSize: size,
                        decoration: TextDecoration.none,
                        height: 1))),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _time,
        builder: (_, _) {
          final t = _time.value;
          final pop = const Overshoot().transform(min(1, t / .35));
          final gone = ((t - .6) / .4).clamp(0, 1).toDouble();
          final out = const Decelerate(1.5).transform(t);
          return Stack(clipBehavior: Clip.none, children: [
            for (final s in _sparks)
              _glyph(
                  widget.at +
                      Offset(cos(s.angle), sin(s.angle)) * s.far * out +
                      Offset(0, 50 * t * t),
                  s.size,
                  min(1, t / .2),
                  1 - gone),
            _glyph(widget.at - Offset(0, 30 * out), 54, pop * (1 - .6 * gone),
                1 - gone),
          ]);
        },
      );
}

/// Đổi sáng/tối: giao diện mới loang ra thành hình tròn từ chỗ vừa bấm.
class ThemeReveal extends StatefulWidget {
  const ThemeReveal({super.key, required this.child});
  final Widget child;

  static _ThemeRevealState? _current;

  /// Chạy [change], rồi mở dần giao diện mới từ chỗ vừa chạm.
  static void run(VoidCallback change) {
    final state = _current;
    state == null ? change() : state._run(change);
  }

  @override
  State<ThemeReveal> createState() => _ThemeRevealState();
}

class _ThemeRevealState extends State<ThemeReveal>
    with SingleTickerProviderStateMixin {
  final _boundary = GlobalKey();
  late final _open = AnimationController(
      vsync: Steady(this), duration: Motion.sheetIn)
    ..addStatusListener((status) {
      if (status.isCompleted) _clear();
    });
  ui.Image? _old;
  Offset _from = Offset.zero, _touched = Offset.zero;

  @override
  void initState() {
    super.initState();
    ThemeReveal._current = this;
  }

  @override
  void dispose() {
    if (ThemeReveal._current == this) ThemeReveal._current = null;
    _open.dispose();
    _old?.dispose();
    super.dispose();
  }

  void _clear() {
    final old = _old;
    setState(() => _old = null);
    old?.dispose();
  }

  void _run(VoidCallback change) {
    final box = _boundary.currentContext?.findRenderObject();
    try {
      if (box is RenderRepaintBoundary) {
        final shot =
            box.toImageSync(pixelRatio: View.of(context).devicePixelRatio);
        _old?.dispose();
        setState(() {
          _old = shot;
          _from = _touched;
        });
        // Khung đầu còn bận dựng lại màu; đợi xong rồi mới mở.
        _open.value = 0;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _old != null) _open.forward(from: 0);
        });
      }
    } catch (_) {
      // Không chụp được thì đổi thẳng.
    }
    change();
  }

  @override
  Widget build(BuildContext context) => Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(children: [
          Listener(
              onPointerDown: (e) => _touched = e.position,
              child: RepaintBoundary(key: _boundary, child: widget.child)),
          if (_old case final old?)
            Positioned.fill(
              child: AbsorbPointer(
                child: AnimatedBuilder(
                  animation: _open,
                  builder: (_, _) => ClipPath(
                    clipper: _Outside(
                        _from, Curves.easeInOutQuad.transform(_open.value)),
                    child: RawImage(image: old, fit: BoxFit.fill),
                  ),
                ),
              ),
            ),
        ]),
      );
}

/// Phần nằm ngoài vòng tròn đang lớn dần.
class _Outside extends CustomClipper<Path> {
  _Outside(this.center, this.t);
  final Offset center;
  final double t;

  @override
  Path getClip(Size size) {
    final far = [
      size.topLeft(Offset.zero), size.topRight(Offset.zero), //
      size.bottomLeft(Offset.zero), size.bottomRight(Offset.zero),
    ].map((c) => (c - center).distance).reduce(max);
    return Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addOval(Rect.fromCircle(center: center, radius: far * t));
  }

  @override
  bool shouldReclip(_Outside old) => old.t != t || old.center != center;
}

/// Nút phát biến hình thành nút tạm dừng.
class PlayPause extends StatelessWidget {
  const PlayPause({super.key, required this.playing, this.size = 24});
  final bool playing;
  final double size;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder(
      tween: Tween(end: playing ? 1.0 : .0),
      duration: const Duration(milliseconds: 160),
      curve: Motion.ease,
      builder: (context, t, _) => CustomPaint(
          size: Size.square(size),
          painter: _PlayPainter(
              t, IconTheme.of(context).color ?? Colors.white)));
}

class _PlayPainter extends CustomPainter {
  _PlayPainter(this.t, this.color);
  final double t;
  final Color color;

  // Hai nửa của tam giác, và hai thanh dọc; cùng số đỉnh để nội suy.
  static const _play = [
    [Offset(.27, .17), Offset(.55, .335), Offset(.55, .665), Offset(.27, .83)],
    [Offset(.55, .335), Offset(.83, .5), Offset(.83, .5), Offset(.55, .665)],
  ];
  static const _pause = [
    [Offset(.24, .2), Offset(.39, .2), Offset(.39, .8), Offset(.24, .8)],
    [Offset(.61, .2), Offset(.76, .2), Offset(.76, .8), Offset(.61, .8)],
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = size.width * .1
      ..strokeJoin = StrokeJoin.round;
    final whole = Path();
    for (var half = 0; half < 2; half++) {
      whole.addPolygon([
        for (var i = 0; i < 4; i++)
          Offset.lerp(_play[half][i], _pause[half][i], t)!
              .scale(size.width, size.height)
      ], true);
    }
    canvas
      ..drawPath(whole, paint)
      ..drawPath(whole, paint..style = PaintingStyle.stroke);
  }

  @override
  bool shouldRepaint(_PlayPainter old) => old.t != t || old.color != color;
}

/// Đồng hồ nhỏ có kim quay trong lúc tin đang gửi.
class SendingClock extends StatefulWidget {
  const SendingClock({super.key, required this.color, this.size = 12});
  final Color color;
  final double size;

  @override
  State<SendingClock> createState() => _SendingClockState();
}

class _SendingClockState extends State<SendingClock>
    with SingleTickerProviderStateMixin {
  late final _turn = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 4500))
    ..repeat();

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
      size: Size.square(widget.size),
      painter: _ClockPainter(_turn, widget.color));
}

class _ClockPainter extends CustomPainter {
  _ClockPainter(this.turn, this.color) : super(repaint: turn);
  final Animation<double> turn;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero), r = size.width / 2 - .6;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.1
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    void hand(double turns, double length) => canvas.drawLine(
        center,
        center +
            Offset(sin(turns * 2 * pi), -cos(turns * 2 * pi)) * r * length,
        paint);
    canvas.drawCircle(center, r, paint);
    hand(turn.value * 3, .7);
    hand(turn.value, .5);
  }

  @override
  bool shouldRepaint(_ClockPainter old) => old.color != color;
}

/// Vòng tiến độ: cung tròn vừa dài ra vừa quay.
class TgRadial extends StatefulWidget {
  const TgRadial({super.key, this.value, this.size = 44, required this.color});

  /// null: chưa biết bao lâu.
  final double? value;
  final double size;
  final Color color;

  @override
  State<TgRadial> createState() => _TgRadialState();
}

class _TgRadialState extends State<TgRadial>
    with SingleTickerProviderStateMixin {
  late final _turn = AnimationController(
      vsync: this, duration: const Duration(seconds: 2))
    ..repeat();

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder(
        tween: Tween(end: max(.04, widget.value ?? .25)),
        duration: const Duration(milliseconds: 300),
        curve: const Decelerate(),
        builder: (_, value, _) => RotationTransition(
          turns: _turn,
          child: CustomPaint(
              size: Size.square(widget.size),
              painter: _ArcPainter(value, widget.color)),
        ),
      );
}

class _ArcPainter extends CustomPainter {
  _ArcPainter(this.value, this.color, {this.thick = 3});
  final double value, thick;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawArc(
      (Offset.zero & size).deflate(2),
      -pi / 2,
      2 * pi * value,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = thick);

  @override
  bool shouldRepaint(_ArcPainter old) =>
      old.value != value || old.color != color;
}

/// Hai vầng sóng quanh nút ghi âm, phồng theo giọng nói và lượn liên tục.
class VoiceBlobs extends StatefulWidget {
  const VoiceBlobs({super.key, required this.level, required this.color});
  final ValueNotifier<double> level;
  final Color color;

  @override
  State<VoiceBlobs> createState() => _VoiceBlobsState();
}

class _VoiceBlobsState extends State<VoiceBlobs>
    with SingleTickerProviderStateMixin {
  late final _turn = AnimationController(
      vsync: this, duration: const Duration(seconds: 4))
    ..repeat();

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: widget.level,
        builder: (_, level, _) => TweenAnimationBuilder(
          tween: Tween(begin: .0, end: .15 + .85 * level),
          duration: Motion.quick,
          builder: (_, smooth, _) => CustomPaint(
              painter: _BlobPainter(_turn, smooth, widget.color)),
        ),
      );
}

class _BlobPainter extends CustomPainter {
  _BlobPainter(this.turn, this.level, this.color) : super(repaint: turn);
  final Animation<double> turn;
  final double level;
  final Color color;

  Path _blob(Offset center, double radius, int waves, double phase) {
    final path = Path();
    const steps = 72;
    for (var i = 0; i < steps; i++) {
      final a = i / steps * 2 * pi;
      final r = radius *
          (1 +
              (.02 + .05 * level) *
                  (sin(a * waves + phase) + .5 * sin(a * 2 - 2 * phase)));
      final at = center + Offset(cos(a), sin(a)) * r;
      i == 0 ? path.moveTo(at.dx, at.dy) : path.lineTo(at.dx, at.dy);
    }
    return path..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero), r = size.width / 2;
    final phase = turn.value * 2 * pi;
    canvas
      ..drawPath(_blob(center, r * (1.6 + 1.1 * level), 5, -phase),
          Paint()..color = color.withValues(alpha: .15))
      ..drawPath(_blob(center, r * (1.5 + .7 * level), 4, phase),
          Paint()..color = color.withValues(alpha: .3));
  }

  @override
  bool shouldRepaint(_BlobPainter old) =>
      old.level != level || old.color != color;
}

/// Vòng đếm ngược trên thanh hoàn tác.
class UndoCountdown extends StatelessWidget {
  const UndoCountdown({super.key, required this.seconds});
  final int seconds;

  @override
  Widget build(BuildContext context) {
    const color = Colors.white;
    return TweenAnimationBuilder(
      tween: Tween(begin: 1.0, end: .0),
      duration: Duration(seconds: seconds),
      builder: (_, left, _) => CustomPaint(
        painter: _ArcPainter(-left, color, thick: 2),
        child: SizedBox.square(
          dimension: 24,
          child: Center(
            child: Text('${max(1, (left * seconds).ceil())}',
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w600, color: color)),
          ),
        ),
      ),
    );
  }
}
