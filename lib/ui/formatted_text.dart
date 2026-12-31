import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icons.dart';
import 'item_actions.dart';

/// Cú pháp như Telegram: **đậm** __nghiêng__ ~~gạch~~ ||ẩn|| `mã`,
/// ```khối mã```, "> trích dẫn", "- [ ] việc cần làm".
final _inline = RegExp(
    r'(https?://[^\s<>"]+)|`([^`\n]+)`|\*\*(.+?)\*\*|__(.+?)__|~~(.+?)~~|\|\|(.+?)\|\|',
    dotAll: true);
final _task = RegExp(r'^- \[( |x)\] (.*)$');
final _fence = RegExp(r'```\n?([\s\S]*?)\n?```');

/// Bỏ ký hiệu định dạng, dùng cho dòng xem trước. Nội dung ẩn vẫn được che.
String plainText(String text) => text
    .replaceAllMapped(_fence, (m) => m[1]!)
    .replaceAllMapped(_inline, (m) {
      if (m[6] != null) return '▒' * m[6]!.length.clamp(1, 12);
      final inner = m[3] ?? m[4] ?? m[5];
      return inner != null ? plainText(inner) : m[2] ?? m[1]!;
    })
    .split('\n')
    .map((l) => l
        .replaceFirstMapped(_task, (m) => '${m[1] == 'x' ? '☑' : '☐'} ${m[2]}')
        .replaceFirst(RegExp(r'^> ?'), ''))
    .join('\n');

/// Đảo trạng thái đánh dấu của dòng thứ [line].
String toggleTask(String text, int line) {
  final lines = text.split('\n');
  lines[line] = lines[line].replaceFirstMapped(
      _task, (m) => '- [${m[1] == 'x' ? ' ' : 'x'}] ${m[2]}');
  return lines.join('\n');
}

/// Đặt dòng việc [line] thành [target] trên bản [text] có thể đã đổi: tìm đúng
/// việc đó dù nó đã dời chỗ. null nếu việc không còn, hoặc có nhiều dòng giống nhau.
String? applyTask(String text, int line, String target) {
  String bare(String l) => l.replaceFirstMapped(_task, (m) => '- [ ] ${m[2]}');
  final lines = text.split('\n');
  final wanted = bare(target);
  var at = line;
  if (line >= lines.length || bare(lines[line]) != wanted) {
    final same = [
      for (final (i, l) in lines.indexed)
        if (_task.hasMatch(l) && bare(l) == wanted) i
    ];
    if (same.length != 1) return null;
    at = same.single;
  }
  lines[at] = target;
  return lines.join('\n');
}

class FormattedText extends StatefulWidget {
  const FormattedText(this.text,
      {super.key, this.onToggleTask, this.trailing});
  final String text;

  /// Đặt ở góc dưới phải, chữ dòng cuối tự chừa chỗ (giờ gửi).
  final Widget? trailing;

  /// null: ô đánh dấu chỉ để xem.
  final void Function(int line)? onToggleTask;

  @override
  State<FormattedText> createState() => _FormattedTextState();
}

class _FormattedTextState extends State<FormattedText> {
  final _recognizers = <TapGestureRecognizer>[];
  final _revealed = <String>{};

  void _clear() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  TapGestureRecognizer _tap(VoidCallback action) {
    final tap = TapGestureRecognizer()..onTap = action;
    _recognizers.add(tap);
    return tap;
  }

  List<InlineSpan> _spans(String text, TextStyle style, Color link) {
    final result = <InlineSpan>[];
    var end = 0;
    void plain(int to) {
      if (to > end) {
        result.add(TextSpan(text: text.substring(end, to), style: style));
      }
    }

    for (final m in _inline.allMatches(text)) {
      plain(m.start);
      end = m.end;
      if (m[1] != null) {
        // Dấu câu cuối thường không thuộc về link.
        final url = m[1]!.replaceFirst(RegExp(r'[.,;:!?)\]*_~|]+$'), '');
        result.add(TextSpan(
          text: url,
          recognizer: _tap(() => openLink(context, url)),
          style: style.copyWith(
              color: link, decoration: TextDecoration.underline),
        ));
        end = m.start + url.length;
      } else if (m[2] != null) {
        result.add(TextSpan(
            text: m[2],
            style: style.copyWith(
                fontFamily: 'monospace',
                fontFamilyFallback: const ['Consolas', 'Menlo'],
                color: link)));
      } else if (m[3] != null) {
        result.addAll(_spans(
            m[3]!, style.copyWith(fontWeight: FontWeight.bold), link));
      } else if (m[4] != null) {
        result.addAll(_spans(
            m[4]!, style.copyWith(fontStyle: FontStyle.italic), link));
      } else if (m[5] != null) {
        result.addAll(_spans(m[5]!,
            style.copyWith(decoration: TextDecoration.lineThrough), link));
      } else {
        final secret = m[6]!;
        if (_revealed.contains(secret)) {
          result.addAll(_spans(secret, style, link));
        } else {
          result.add(TextSpan(
            text: secret,
            semanticsLabel: 'Nội dung ẩn, bấm để xem',
            recognizer: _tap(() => setState(() => _revealed.add(secret))),
            style: style.copyWith(
                color: Colors.transparent,
                backgroundColor: link.withValues(alpha: .35)),
          ));
        }
      }
    }
    plain(text.length);
    return result;
  }

  @override
  Widget build(BuildContext context) {
    _clear();
    final scheme = Theme.of(context).colorScheme;
    final base = DefaultTextStyle.of(context).style;
    // Flutter thu phóng WidgetSpan theo cỡ chữ thêm một lần nữa, làm chỗ chừa
    // cho giờ gửi lệch đi, nên tự nhân cỡ chữ rồi tắt thu phóng của Text.
    final scaled = base.copyWith(
        fontSize:
            MediaQuery.textScalerOf(context).scale(base.fontSize ?? 14));
    final blocks = <Widget>[];
    final buffer = <String>[];
    var quote = false;

    final trailing = widget.trailing;
    var reserved = false;
    void flush({bool last = false}) {
      if (buffer.isEmpty) return;
      reserved = last && !quote && trailing != null;
      final text = Text.rich(TextSpan(children: [
        ..._spans(buffer.join('\n'), scaled, scheme.primary),
        if (reserved)
          WidgetSpan(
              child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Visibility.maintain(
                      visible: false, child: trailing!))),
      ]), style: scaled, textScaler: TextScaler.noScaling);
      blocks.add(quote
          ? Container(
              margin: const EdgeInsets.symmetric(vertical: 2),
              padding: const EdgeInsets.fromLTRB(8, 2, 8, 2),
              decoration: BoxDecoration(
                border:
                    Border(left: BorderSide(color: scheme.primary, width: 3)),
                color: scheme.primary.withValues(alpha: .08),
              ),
              child: text,
            )
          : text);
      buffer.clear();
    }

    var lineNumber = 0;
    void addLines(String part, {bool last = false}) {
      for (final line in part.split('\n')) {
        final task = _task.firstMatch(line);
        final isQuote = line.startsWith('>');
        if (task != null) {
          flush();
          final done = task[1] == 'x', number = lineNumber;
          final toggle = widget.onToggleTask;
          blocks.add(InkWell(
            onTap: toggle == null ? null : () => toggle(number),
            child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                      done ? AppIcons.checkSquareFill : AppIcons.square,
                      size: 20,
                      color: scheme.primary),
                  const SizedBox(width: 6),
                  Flexible(
                      child: Text.rich(TextSpan(
                          children: _spans(
                              task[2]!,
                              done
                                  ? base.copyWith(
                                      decoration: TextDecoration.lineThrough)
                                  : base,
                              scheme.primary)))),
                ]),
          ));
        } else {
          if (isQuote != quote) flush();
          quote = isQuote;
          buffer.add(
              isQuote ? line.replaceFirst(RegExp(r'^> ?'), '') : line);
        }
        lineNumber++;
      }
      flush(last: last);
      lineNumber--; // Dòng cuối nối tiếp với phần sau.
    }

    var end = 0;
    for (final m in _fence.allMatches(widget.text)) {
      final before = widget.text.substring(end, m.start);
      addLines(before.endsWith('\n')
          ? before.substring(0, before.length - 1)
          : before);
      blocks.removeWhere((w) => w is Text && w.textSpan?.toPlainText() == '');
      blocks.add(Container(
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(6)),
        child: Text(m[1]!,
            style: base.copyWith(
                fontFamily: 'monospace',
                fontFamilyFallback: const ['Consolas', 'Menlo'])),
      ));
      end = m.end;
      if (end < widget.text.length && widget.text[end] == '\n') end++;
      lineNumber = '\n'.allMatches(widget.text.substring(0, end)).length;
    }
    if (end < widget.text.length) addLines(widget.text.substring(end), last: true);

    final content = blocks.length == 1
        ? blocks.single
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: blocks);
    if (trailing == null) return content;
    return Stack(children: [
      Padding(
          padding: EdgeInsets.only(bottom: reserved ? 0 : 18), child: content),
      Positioned(right: 0, bottom: 0, child: trailing),
    ]);
  }
}
