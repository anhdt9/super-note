import 'dart:math';
import 'dart:ui';

/// Xếp các ảnh của một album vừa khít bề rộng [width] theo tỉ lệ (rộng / cao)
/// của từng ảnh, cùng cách chia hàng với Telegram.
List<Rect> albumLayout(List<double> ratios, double width, {double gap = 2}) {
  final n = ratios.length;
  if (n == 0) return const [];
  final least = min(100.0, width / 4);
  if (n == 1) {
    return [Rect.fromLTWH(0, 0, width, min(width, width / ratios.single))];
  }
  if (n > 4 || ratios.any((r) => r > 2)) return _rows(ratios, width, least, gap);
  final shape = [for (final r in ratios) r > 1.2 ? 'w' : r < .8 ? 'n' : 'q'].join();
  final average = ratios.reduce((a, b) => a + b) / n;
  final tall = width; // Khung tối đa là hình vuông.
  final r = ratios;
  final inner = width - gap;

  if (n == 2) {
    if (shape == 'ww' && average > 1.4 && (r[1] - r[0]).abs() < .2) {
      final h = min(width / r[0], min(width / r[1], (tall - gap) / 2));
      return [
        Rect.fromLTWH(0, 0, width, h),
        Rect.fromLTWH(0, h + gap, width, h)
      ];
    }
    double left;
    if (shape == 'ww' || shape == 'qq') {
      left = inner / 2;
    } else {
      final right = min(
          max(.4 * inner, inner / r[0] / (1 / r[0] + 1 / r[1])),
          inner - least * 1.5);
      left = inner - right;
    }
    final h = min(tall, min(left / r[0], (inner - left) / r[1]));
    return [
      Rect.fromLTWH(0, 0, left, h),
      Rect.fromLTWH(left + gap, 0, inner - left, h)
    ];
  }

  if (n == 3) {
    if (shape[0] == 'n') {
      final h2 = min((tall - gap) / 2, r[1] * inner / (r[2] + r[1]));
      final h1 = tall - h2 - gap;
      final right = max(least, min(inner / 2, min(h2 * r[2], h1 * r[1])));
      final left = min(tall * r[0], inner - right);
      // Ảnh cao quá hẹp thì cột phải giãn ra cho kín bề rộng.
      return [
        Rect.fromLTWH(0, 0, left, tall),
        Rect.fromLTWH(left + gap, 0, inner - left, h1),
        Rect.fromLTWH(left + gap, h1 + gap, inner - left, h2)
      ];
    }
    final h0 = min(width / r[0], (tall - gap) * .66);
    final w = inner / 2;
    final h1 = min(tall - h0 - gap, min(w / r[1], w / r[2]));
    return [
      Rect.fromLTWH(0, 0, width, h0),
      Rect.fromLTWH(0, h0 + gap, w, h1),
      Rect.fromLTWH(w + gap, h0 + gap, w, h1)
    ];
  }

  final two = width - 2 * gap;
  if (shape[0] == 'w') {
    final h0 = min(width / r[0], (tall - gap) * .66);
    final h = two / (r[1] + r[2] + r[3]);
    final w0 = max(least, min(.4 * two, h * r[1]));
    final w2 = min(max(max(least, .33 * two), h * r[3]), two - w0 - least);
    final w1 = two - w0 - w2;
    final h1 = min(tall - h0 - gap, h);
    final top = h0 + gap;
    return [
      Rect.fromLTWH(0, 0, width, h0),
      Rect.fromLTWH(0, top, w0, h1),
      Rect.fromLTWH(w0 + gap, top, w1, h1),
      Rect.fromLTWH(w0 + w1 + 2 * gap, top, w2, h1)
    ];
  }
  final left = min(tall * r[0], .6 * inner);
  final w = (tall - 2 * gap) / (1 / r[1] + 1 / r[2] + 1 / r[3]);
  final h0 = w / r[1], h1 = w / r[2];
  final right = inner - left;
  return [
    Rect.fromLTWH(0, 0, left, tall),
    Rect.fromLTWH(left + gap, 0, right, h0),
    Rect.fromLTWH(left + gap, h0 + gap, right, h1),
    Rect.fromLTWH(
        left + gap, h0 + h1 + 2 * gap, right, tall - h0 - h1 - 2 * gap)
  ];
}

/// Từ 5 ảnh trở lên: thử mọi cách chia 1–4 hàng, lấy cách gần khung 3:4 nhất.
List<Rect> _rows(List<double> ratios, double width, double least, double gap) {
  final n = ratios.length;
  final average = ratios.reduce((a, b) => a + b) / n;
  final r = [
    for (final x in ratios)
      average > 1.1 ? x.clamp(1.0, 2.75) : x.clamp(.6667, 1.0)
  ];
  final target = width * 4 / 3;
  double height(int from, int count) =>
      (width - (count - 1) * gap) /
      r.skip(from).take(count).reduce((a, b) => a + b);

  List<int>? best;
  var bestScore = double.infinity;
  void attempt(List<int> counts) {
    var from = 0, total = gap * (counts.length - 1), lowest = double.infinity;
    var narrowing = false;
    for (final (i, count) in counts.indexed) {
      final h = height(from, count);
      total += h;
      lowest = min(lowest, h);
      from += count;
      if (i > 0 && counts[i - 1] > count) narrowing = true;
    }
    final score = (total - target).abs() *
        (lowest < least ? 1.5 : 1) *
        (narrowing ? 1.5 : 1);
    if (score < bestScore) {
      bestScore = score;
      best = counts;
    }
  }

  void split(List<int> counts, int left) {
    if (left == 0) return attempt(counts);
    if (counts.length == 4) return;
    for (var c = 1; c <= min(left, average < .85 ? 4 : 3); c++) {
      split([...counts, c], left - c);
    }
  }

  split(const [], n);
  final result = <Rect>[];
  var from = 0, y = .0;
  for (final count in best!) {
    final h = height(from, count);
    var x = .0;
    for (var i = 0; i < count; i++) {
      // Ảnh cuối hàng nhận phần lẻ để mép phải luôn thẳng.
      final w = i == count - 1 ? width - x : r[from + i] * h;
      result.add(Rect.fromLTWH(x, y, w, h));
      x += w + gap;
    }
    y += h + gap;
    from += count;
  }
  return result;
}
