import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../prefs.dart';
import 'app_icons.dart';
import 'tg_metrics.dart';
import 'tg_motion.dart';
import 'tg_widgets.dart';

/// Màu theo Telegram mà ColorScheme không có chỗ chứa.
class TgColors extends ThemeExtension<TgColors> {
  const TgColors({
    required this.bubble,
    required this.meta,
    required this.bubbleIn,
    required this.selected,
    required this.wallpaper,
    required this.pattern,
    required this.pill,
    required this.strip,
    required this.stripText,
    required this.stripActive,
  });

  /// Bong bóng của mình và màu giờ, dấu tích trong đó.
  final Color bubble, meta;
  final Color bubbleIn;

  /// Kênh đang mở ở danh sách; chữ trên nền này luôn trắng.
  final Color selected;
  final List<Color> wallpaper;
  final Color pattern;

  /// Nền của nhãn ngày nổi trên hình nền.
  final Color pill;

  /// Dải thư mục bên trái trên máy tính, tối ở cả hai chế độ.
  final Color strip, stripText, stripActive;

  static TgColors of(BuildContext context) =>
      Theme.of(context).extension<TgColors>()!;

  @override
  TgColors copyWith() => this;

  @override
  TgColors lerp(TgColors? other, double t) => t < .5 ? this : other ?? this;
}

double contrast(Color a, Color b) {
  final x = a.computeLuminance() + .05, y = b.computeLuminance() + .05;
  return x > y ? x / y : y / x;
}

/// Làm đậm hoặc nhạt [color] dần tới khi đọc rõ trên mọi nền (WCAG AA: 4,5).
Color readable(Color color, List<Color> on) {
  final away = on.first.computeLuminance() > .18 ? Colors.black : Colors.white;
  var result = color;
  for (var t = .0; t <= 1; t += .02) {
    result = Color.lerp(color, away, t)!;
    if (on.every((b) => contrast(result, b) >= 4.5)) break;
  }
  return result;
}

ThemeData telegramTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final index = Prefs.instance.accentIndex;
  final accent = Prefs.accents[index];
  Color mix(Color a, Color b, double t) => Color.lerp(a, b, t)!;
  final night =
      isMobile ? const Color(0xFF1D2733) : const Color(0xFF17212B);
  final ios = defaultTargetPlatform == TargetPlatform.iOS;

  final primary = dark ? mix(accent, Colors.white, .15) : accent;
  final surface = dark ? night : Colors.white;
  final field = dark ? const Color(0xFF242F3D) : const Color(0xFFF1F3F4);
  final hint = readable(
      dark ? const Color(0xFF7F91A4) : const Color(0xFF7D868E),
      [surface, field]);
  final darkBubble =
      index == 0 ? const Color(0xFF2B5278) : mix(accent, night, .5);
  final lightBubble = index == 0
      ? ios
          ? const Color(0xFFE1FFC7)
          : const Color(0xFFEFFDDE)
      : mix(accent, Colors.white, .86);
  // Màu lấy từ Telegram đang dùng thật trên điện thoại của chủ app.
  final bright = isMobile && index == 0;
  final colors = dark
      ? TgColors(
          bubble: bright ? const Color(0xFF4A63CC) : darkBubble,
          meta: readable(
              bright ? const Color(0xFFD3DBFF) : const Color(0xFF8DB4DA),
              [bright ? const Color(0xFF4A63CC) : darkBubble]),
          bubbleIn:
              isMobile ? const Color(0xFF232E3B) : const Color(0xFF182533),
          selected: darkBubble,
          wallpaper: const [
            Color(0xFF0E1621), Color(0xFF132030), //
            Color(0xFF101B28), Color(0xFF0C141D),
          ],
          pattern: const Color(0x12FFFFFF),
          pill: const Color(0xCC1E2C3A),
          strip: const Color(0xFF0E1621),
          stripText:
              readable(const Color(0xFF8393A3), const [Color(0xFF0E1621)]),
          stripActive: readable(const Color(0xFF64BFFF), const [Color(0xFF0E1621)]),
        )
      : TgColors(
          bubble: lightBubble,
          meta: readable(
              index == 0
                  ? const Color(0xFF4F9E45)
                  : mix(accent, Colors.black, .15),
              [lightBubble]),
          bubbleIn: Colors.white,
          selected: index == 0 ? const Color(0xFF419FD9) : accent,
          wallpaper: index == 0
              ? const [
                  Color(0xFFDBDDBB), Color(0xFF88B884), //
                  Color(0xFFD5D88D), Color(0xFF6BA587),
                ]
              : [
                  mix(accent, Colors.white, .75), mix(accent, Colors.white, .5),
                  mix(accent, Colors.white, .8), mix(accent, Colors.white, .4),
                ],
          pattern: const Color(0x181D4420),
          pill: const Color(0x73405A48),
          strip: const Color(0xFF293A4C),
          stripText:
              readable(const Color(0xFF8393A3), const [Color(0xFF293A4C)]),
          stripActive: readable(const Color(0xFF64BFFF), const [Color(0xFF293A4C)]),
        );

  final scheme = ColorScheme.fromSeed(seedColor: accent, brightness: brightness)
      .copyWith(
    primary: primary,
    onPrimary: Colors.white,
    surface: surface,
    onSurface: dark ? const Color(0xFFF5F5F5) : Colors.black,
    onSurfaceVariant: hint,
    surfaceContainerLow: surface,
    surfaceContainer: surface,
    surfaceContainerHigh: surface,
    surfaceContainerHighest: field,
    outlineVariant: dark ? const Color(0xFF101921) : const Color(0xFFE3E6E8),
  );
  final base = ThemeData(
      colorScheme: scheme,
      extensions: [colors],
      // Vuốt từ mép trái để quay lại dùng được trên mọi máy.
      pageTransitionsTheme: PageTransitionsTheme(builders: {
        for (final platform in TargetPlatform.values)
          platform: TgPageTransitions(slides: platform == TargetPlatform.iOS)
      }));
  // Telegram không giãn chữ như Material.
  TextStyle? tight(TextStyle? style) => style?.copyWith(letterSpacing: 0);
  final wide = base.textTheme.apply(
      bodyColor: scheme.onSurface, displayColor: scheme.onSurface);
  final text = wide.copyWith(
    bodyLarge: tight(wide.bodyLarge),
    bodyMedium: tight(wide.bodyMedium),
    bodySmall: tight(wide.bodySmall),
    labelLarge: tight(wide.labelLarge),
    labelMedium: tight(wide.labelMedium),
    labelSmall: tight(wide.labelSmall),
    titleMedium: tight(wide.titleMedium),
    titleSmall: tight(wide.titleSmall),
  );
  return base.copyWith(
    textTheme: text,
    scaffoldBackgroundColor: surface,
    dividerTheme: DividerThemeData(
        color: scheme.outlineVariant, space: 1, thickness: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: surface,
      foregroundColor: scheme.onSurface,
      iconTheme: IconThemeData(color: hint),
      actionsIconTheme: IconThemeData(color: hint),
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: text.titleMedium!
          .copyWith(fontSize: 17, fontWeight: FontWeight.w600),
    ),
    actionIconTheme: ActionIconThemeData(
        backButtonIconBuilder: (_) => const Icon(AppIcons.arrowLeft),
        closeButtonIconBuilder: (_) => const Icon(AppIcons.x)),
    listTileTheme: ListTileThemeData(iconColor: hint),
    popupMenuTheme: PopupMenuThemeData(
      color: surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      labelTextStyle: WidgetStatePropertyAll(text.bodyMedium),
    ),
    dialogTheme: DialogThemeData(
        backgroundColor: surface,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
    drawerTheme: DrawerThemeData(
        backgroundColor: surface, shape: const RoundedRectangleBorder()),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: accent,
        foregroundColor: Colors.white,
        shape: const CircleBorder()),
    tabBarTheme: TabBarThemeData(
      labelColor: primary,
      unselectedLabelColor: hint,
      labelStyle: text.bodyMedium!.copyWith(fontWeight: FontWeight.w600),
      unselectedLabelStyle:
          text.bodyMedium!.copyWith(fontWeight: FontWeight.w600),
      dividerColor: scheme.outlineVariant,
    ),
  );
}

/// Các cặp màu ảnh đại diện, chọn cố định theo mã kênh.
const _avatars = [
  [Color(0xFFFF885E), Color(0xFFFF516A)],
  [Color(0xFFFFCD6A), Color(0xFFFFA85C)],
  [Color(0xFF82B1FF), Color(0xFF665FFF)],
  [Color(0xFFA0DE7E), Color(0xFF54CB68)],
  [Color(0xFF53EDD6), Color(0xFF28C9B7)],
  [Color(0xFF72D5FD), Color(0xFF2A9EF1)],
  [Color(0xFFE0A2F3), Color(0xFFD669ED)],
];

int _hash(String s) => s.codeUnits.fold(7, (h, c) => (h * 31 + c) & 0xFFFFFF);

/// Màu tên người gửi trong nhóm, cố định theo tên.
Color nameColor(String name) => _avatars[_hash(name) % _avatars.length][1];

class ChannelAvatar extends StatelessWidget {
  const ChannelAvatar(this.channel,
      {super.key, this.size = 46, this.child, this.square = false});

  /// Nhóm có chủ đề dùng khung vuông bo góc.
  final bool square;
  final Channel channel;
  final double size;
  final Widget? child;

  @override
  Widget build(BuildContext context) => GradientCircle(
      colors: _avatars[_hash(channel.id) % _avatars.length],
      size: size,
      square: square,
      child: child ??
          switch (_defaults[channel.emoji]) {
            final icon? => Icon(icon, size: size * .54),
            null => Text(channel.emoji,
                textScaler: TextScaler.noScaling,
                style: TextStyle(fontSize: size * .48, height: 1.2)),
          });

  /// Biểu tượng đặt sẵn vẽ bằng icon của app, còn lại giữ emoji.
  static const _defaults = {
    '👥': AppIcons.usersThreeFill,
    '👤': AppIcons.userFill,
    '📢': AppIcons.megaphoneSimpleFill,
    '📁': AppIcons.folderFill,
    '💬': AppIcons.chatCircleFill,
  };
}

class GradientCircle extends StatelessWidget {
  const GradientCircle(
      {super.key,
      required this.colors,
      required this.size,
      this.square = false,
      required this.child});
  final bool square;
  final List<Color> colors;
  final double size;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(square ? size * .28 : size / 2),
            gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: colors)),
        child: IconTheme(
            data: IconThemeData(color: Colors.white, size: size * .5),
            child: child),
      );
}

/// Nền khung chat: bốn mảng màu loang vào nhau và các hình vẽ nhỏ rải đều.
class Wallpaper extends StatelessWidget {
  const Wallpaper({super.key, required this.child, this.turn = 0});
  final Widget child;

  /// Tăng một nấc mỗi lần gửi tin: các mảng màu dời chỗ như Telegram.
  final int turn;

  /// Vẽ sẵn hình nền lúc app đang rảnh, để lần đầu mở kênh không bị khựng.
  static void warm(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    if (!isMobile || size.isEmpty) return;
    _Doodles(TgColors.of(context).pattern,
            MediaQuery.devicePixelRatioOf(context))
        .bake(size);
  }

  @override
  Widget build(BuildContext context) {
    final colors = TgColors.of(context);
    final back = Stack(fit: StackFit.expand, children: [
      TweenAnimationBuilder(
          tween: Tween(end: turn.toDouble()),
          duration: const Duration(milliseconds: 500),
          curve: Motion.quint,
          builder: (_, turn, _) => RepaintBoundary(
              child: CustomPaint(painter: _Colors(colors.wallpaper, turn)))),
      RepaintBoundary(
          child: CustomPaint(
              painter: _Doodles(colors.pattern,
                  // Cửa sổ máy tính đổi cỡ liên tục, ảnh sẵn không có lợi.
                  isMobile ? MediaQuery.devicePixelRatioOf(context) : null))),
    ]);
    return Stack(fit: StackFit.expand, children: [
      // Bàn phím lên xuống không được kéo theo hình nền.
      if (isMobile)
        Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: MediaQuery.sizeOf(context).height,
            child: back)
      else
        back,
      child,
    ]);
  }
}

/// Mỗi điểm pha bốn màu theo khoảng cách tới bốn tâm đang đi vòng quanh.
class _Colors extends CustomPainter {
  _Colors(this.colors, this.turn);
  final List<Color> colors;
  final double turn;

  static const _stops = [
    Offset(.80, .10), Offset(.60, .20), Offset(.35, .25), Offset(.25, .60), //
    Offset(.20, .90), Offset(.40, .80), Offset(.65, .75), Offset(.75, .40),
  ];
  static const _columns = 12, _rows = 18;

  @override
  void paint(Canvas canvas, Size size) {
    final step = turn.floor(), part = turn - step;
    final centers = [
      for (var i = 0; i < colors.length; i++)
        Offset.lerp(_stops[(step + i * 2) % 8], _stops[(step + i * 2 + 1) % 8],
            part)!
    ];
    final points = <Offset>[], mixed = <Color>[], corners = <int>[];
    for (var y = 0; y <= _rows; y++) {
      for (var x = 0; x <= _columns; x++) {
        final at = Offset(x / _columns, y / _rows);
        var sum = .0, r = .0, g = .0, b = .0;
        for (final (i, color) in colors.indexed) {
          final w = pow(max(.02, .95 - (centers[i] - at).distance), 4);
          sum += w;
          r += color.r * w;
          g += color.g * w;
          b += color.b * w;
        }
        points.add(at.scale(size.width, size.height));
        mixed.add(Color.from(
            alpha: 1, red: r / sum, green: g / sum, blue: b / sum));
        if (x == _columns || y == _rows) continue;
        final a = y * (_columns + 1) + x, c = a + _columns + 1;
        corners.addAll([a, a + 1, c, a + 1, c + 1, c]);
      }
    }
    canvas.drawVertices(
        ui.Vertices(ui.VertexMode.triangles, points,
            colors: mixed, indices: corners),
        BlendMode.dst,
        Paint());
  }

  @override
  bool shouldRepaint(_Colors old) => old.turn != turn || old.colors != colors;
}

class _Doodles extends CustomPainter {
  _Doodles(this.ink, this.density);
  final Color ink;

  /// Vẽ trước thành ảnh ở mật độ này, vì hàng trăm hình nhỏ vẽ lại ở mỗi khung
  /// thì rất tốn; null thì vẽ thẳng.
  final double? density;

  /// Ảnh vẽ trước, dùng chung cho mọi kênh.
  static (Color, Size, double)? _bakedFor;
  static ui.Image? _baked;

  static const _icons = [
    AppIcons.fileText, AppIcons.camera, //
    AppIcons.heart, AppIcons.lightbulb, AppIcons.musicNotes,
    AppIcons.star, AppIcons.coffee, AppIcons.pencilSimple,
    AppIcons.bookmarkSimple, AppIcons.pawPrint, AppIcons.cloud,
    AppIcons.cake, AppIcons.airplaneTilt, AppIcons.headphones,
    AppIcons.folder, AppIcons.umbrella, AppIcons.leaf,
    AppIcons.gameController, AppIcons.key, AppIcons.anchor,
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final density = this.density;
    if (density == null || size.isEmpty) return _draw(canvas, size);
    bake(size);
    canvas
      ..save()
      ..scale(1 / density)
      ..drawImage(_baked!, Offset.zero, Paint())
      ..restore();
  }

  void bake(Size size) {
    final density = this.density!, look = (ink, size, density);
    if (_bakedFor == look) return;
    final recorder = ui.PictureRecorder();
    _draw(Canvas(recorder)..scale(density), size);
    final picture = recorder.endRecording();
    _baked?.dispose();
    _baked = picture.toImageSync(
        (size.width * density).ceil(), (size.height * density).ceil());
    picture.dispose();
    _bakedFor = look;
  }

  void _draw(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final glyphs = [
      for (final icon in _icons)
        TextPainter(
          textDirection: TextDirection.ltr,
          text: TextSpan(
              text: String.fromCharCode(icon.codePoint),
              style: TextStyle(
                  fontSize: 27,
                  color: ink,
                  fontFamily: icon.fontFamily,
                  package: icon.fontPackage)),
        )..layout()
    ];
    final random = Random(4);
    const step = 52.0;
    var n = 0;
    for (var y = 0.0, row = 0; y < size.height + step; y += step, row++) {
      // Đủ cột cho mọi bề rộng, để đổi cỡ cửa sổ không làm hình nhảy chỗ.
      for (var column = 0; column < 60; column++) {
        final dx = random.nextDouble() * 12, dy = random.nextDouble() * 12;
        final angle = random.nextDouble() * 1.2 - .6;
        final scale = .75 + random.nextDouble() * .4;
        final x = column * step + (row.isOdd ? step / 2 : 0) - 10;
        n += 7;
        if (x > size.width) continue;
        final glyph = glyphs[(n + row * 3) % glyphs.length];
        canvas
          ..save()
          ..translate(x + dx, y + dy)
          ..rotate(angle)
          ..scale(scale);
        glyph.paint(canvas, Offset(-glyph.width / 2, -glyph.height / 2));
        canvas.restore();
      }
    }
    for (final glyph in glyphs) {
      glyph.dispose();
    }
  }

  @override
  bool shouldRepaint(_Doodles old) => old.ink != ink || old.density != density;
}

/// Nhãn nhỏ nổi trên hình nền: ngày, thông báo trống.
class ServicePill extends StatelessWidget {
  const ServicePill(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
            color: TgColors.of(context).pill,
            borderRadius: BorderRadius.circular(14)),
        child: Text(text,
            textAlign: TextAlign.center,
            style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w600)),
      );
}

/// Viền bong bóng: góc nhỏ ở chỗ nối với tin liền kề, có đuôi ở tin cuối.
class BubbleClipper extends CustomClipper<Path> {
  const BubbleClipper(
      {required this.incoming, required this.joinTop, required this.joinBottom});
  final bool incoming, joinTop, joinBottom;
  static const tail = 6.0;

  @override
  Path getClip(Size size) {
    final big = Radius.circular(tg.corner);
    final small = Radius.circular(tg.smallCorner);
    final right = size.width - tail, bottom = size.height;
    var path = Path()
      ..addRRect(RRect.fromLTRBAndCorners(0, 0, right, bottom,
          topLeft: big,
          bottomLeft: big,
          topRight: joinTop ? small : big,
          bottomRight: joinBottom ? small : big));
    if (!joinBottom) {
      path = Path.combine(
          PathOperation.union,
          path,
          Path()
            ..moveTo(right, max(0, bottom - 16))
            ..quadraticBezierTo(right, bottom - 4, size.width, bottom)
            ..lineTo(right - 14, bottom)
            ..close());
    }
    return incoming
        ? path
            .transform(Matrix4.diagonal3Values(-1, 1, 1).storage)
            .shift(Offset(size.width, 0))
        : path;
  }

  /// Phần thân, không kể đuôi. Chỗ có đuôi thì góc để vuông.
  RRect body(Size size) {
    final big = Radius.circular(tg.corner);
    final joined = Radius.circular(tg.smallCorner);
    final top = joinTop ? joined : big, bottom = joinBottom ? joined : Radius.zero;
    return RRect.fromLTRBAndCorners(
        incoming ? tail : 0, 0, size.width - (incoming ? 0 : tail), size.height,
        topLeft: incoming ? top : big,
        bottomLeft: incoming ? bottom : big,
        topRight: incoming ? big : top,
        bottomRight: incoming ? big : bottom);
  }

  /// Chỉ phần đuôi; null nếu tin này không có.
  Path? tip(Size size) {
    if (joinBottom) return null;
    final bottom = size.height, width = size.width;
    double x(double right) => incoming ? width - right : right;
    return Path()
      ..moveTo(x(width - tail), max(0, bottom - 16))
      ..quadraticBezierTo(x(width - tail), bottom - 4, x(width), bottom)
      ..lineTo(x(width - tail - 1), bottom)
      ..lineTo(x(width - tail - 1), max(0, bottom - 16))
      ..close();
  }

  @override
  bool shouldReclip(BubbleClipper old) =>
      old.incoming != incoming ||
      old.joinTop != joinTop ||
      old.joinBottom != joinBottom;
}

/// Vẽ bong bóng bằng hình có sẵn. Cắt theo viền và đổ bóng mờ cho từng tin thì
/// đẹp y như vậy mà mỗi khung tốn gấp nhiều lần.
class BubblePainter extends CustomPainter {
  const BubblePainter(
      {required this.shape, required this.color, required this.shadow});
  final BubbleClipper shape;
  final Color color, shadow;

  @override
  void paint(Canvas canvas, Size size) {
    if (color.a == 0) return;
    // Đang mờ: hai phần chồng nhau sẽ đậm hơn, nên vẽ liền một hình.
    if (color.a < 1) {
      canvas.drawPath(shape.getClip(size), Paint()..color = color);
      return;
    }
    final body = shape.body(size), tip = shape.tip(size);
    const drop = Offset(0, .8);
    final dark = Paint()..color = shadow, fill = Paint()..color = color;
    if (shadow.a > 0) {
      canvas.drawRRect(body.shift(drop), dark);
      if (tip != null) canvas.drawPath(tip.shift(drop), dark);
    }
    canvas.drawRRect(body, fill);
    if (tip != null) canvas.drawPath(tip, fill);
  }

  @override
  bool shouldRepaint(BubblePainter old) =>
      old.color != color ||
      old.shadow != shadow ||
      shape.shouldReclip(old.shape);
}

/// Cắt ảnh theo góc của bong bóng.
class BubbleBody extends CustomClipper<RRect> {
  const BubbleBody(this.shape);
  final BubbleClipper shape;

  @override
  RRect getClip(Size size) => shape.body(size);

  @override
  bool shouldReclip(BubbleBody old) => shape.shouldReclip(old.shape);
}
