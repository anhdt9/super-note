import 'package:flutter/foundation.dart';

/// Kích thước theo mã nguồn của từng bản Telegram, đơn vị dp.
class TgMetrics {
  const TgMetrics({
    required this.row,
    required this.avatar,
    required this.rowInset,
    required this.rowGap,
    required this.name,
    required this.preview,
    required this.time,
    required this.search,
    required this.message,
    required this.corner,
    required this.smallCorner,
    required this.joinMinutes,
    required this.bubbleMax,
    required this.composer,
    required this.composerText,
    required this.menuRow,
    required this.menuText,
    required this.menuCorner,
    required this.holdForMenu,
  });

  /// Danh sách kênh: chiều cao dòng, ảnh đại diện, lề trái, khoảng cách tới chữ.
  final double row, avatar, rowInset, rowGap;
  final double name, preview, time, search;

  /// Khung chat.
  final double message, corner, smallCorner, bubbleMax;
  final int joinMinutes;
  final double composer, composerText;

  final double menuRow, menuText, menuCorner;

  /// iPhone giữ để mở menu và chọn nhiều từ menu; Android chạm mở menu, giữ để
  /// chọn.
  final bool holdForMenu;

  double get textStart => rowInset + avatar + rowGap;

  static const android = TgMetrics(
      row: 70,
      avatar: 52,
      rowInset: 10,
      rowGap: 14,
      name: 16,
      preview: 15,
      time: 12,
      search: 48,
      message: 16,
      corner: 17,
      smallCorner: 6,
      joinMinutes: 5,
      bubbleMax: 430,
      composer: 44,
      composerText: 18,
      menuRow: 48,
      menuText: 16,
      menuCorner: 18,
      holdForMenu: false);

  static const ios = TgMetrics(
      row: 76,
      avatar: 60,
      rowInset: 10,
      rowGap: 14,
      name: 16,
      preview: 15,
      time: 14,
      search: 48,
      message: 17,
      corner: 16,
      smallCorner: 8,
      joinMinutes: 10,
      bubbleMax: 430,
      composer: 44,
      composerText: 17,
      menuRow: 48,
      menuText: 17,
      menuCorner: 18,
      holdForMenu: true);

  /// Telegram Desktop ghi cỡ 13 cho Open Sans. Chữ Segoe UI nhỏ hơn khoảng 7%
  /// ở cùng cỡ, nên dùng 14 để trông bằng nhau.
  static const desktop = TgMetrics(
      row: 62,
      avatar: 46,
      rowInset: 10,
      rowGap: 12,
      name: 14,
      preview: 14,
      time: 13,
      search: 35,
      message: 14,
      corner: 16,
      smallCorner: 6,
      joinMinutes: 15,
      bubbleMax: 430,
      composer: 46,
      composerText: 14,
      menuRow: 36,
      menuText: 14,
      menuCorner: 8,
      holdForMenu: false);
}

TgMetrics get tg => switch (defaultTargetPlatform) {
      TargetPlatform.android => TgMetrics.android,
      TargetPlatform.iOS => TgMetrics.ios,
      _ => TgMetrics.desktop,
    };
