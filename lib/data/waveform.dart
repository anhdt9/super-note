import 'dart:math';

/// Dạng sóng của tin thoại, lưu thành chuỗi ngắn: mỗi cột một chữ số hệ 32.
/// Đủ nhỏ để nằm trong một thuộc tính của file trên Drive (tối đa 124 byte).
const waveBars = 60;

/// [levels] là độ lớn đo đều theo thời gian, đơn vị dBFS (0 là lớn nhất).
/// null nếu chưa đo được gì.
String? encodeWaveform(List<double> levels) {
  if (levels.isEmpty) return null;
  final loud = [
    for (final db in levels) db.isFinite ? pow(10, min(db, 0) / 20) : 0
  ];
  final bars = min(waveBars, loud.length);
  final peaks = [
    for (var i = 0; i < bars; i++)
      loud
          .sublist(i * loud.length ~/ bars, (i + 1) * loud.length ~/ bars)
          .reduce(max)
  ];
  // Dưới -40 dB coi như im lặng, không phóng tiếng nền lên thành cột cao.
  final top = max(peaks.reduce(max), .01);
  return [
    for (final p in peaks)
      (31 * sqrt(p / top)).round().clamp(0, 31).toRadixString(32)
  ].join();
}

/// Chiều cao từng cột, từ 0 tới 1.
List<double> decodeWaveform(String? wave) => [
      for (final c in (wave ?? '').split(''))
        if (int.tryParse(c, radix: 32) case final v?) v / 31
    ];
