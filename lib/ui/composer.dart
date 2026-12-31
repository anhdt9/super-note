import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/note_store.dart';
import '../platform/sources.dart';
import '../platform/voice_recorder.dart';
import '../prefs.dart';
import 'item_bubble.dart';

final isMobile = defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

class Composer extends StatefulWidget {
  const Composer({
    super.key,
    required this.channelId,
    required this.replyTo,
    required this.onCancelReply,
    required this.onSend,
    required this.onAttach,
    required this.onVoice,
    required this.onError,
  });

  final String channelId;
  final Item? replyTo;
  final VoidCallback onCancelReply;

  /// true nếu đã lưu xong.
  final Future<bool> Function(String text) onSend;
  final Future<void> Function(Future<List<UploadSource>> Function() pick)
      onAttach;
  final void Function(UploadSource) onVoice;
  final void Function(String) onError;

  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  late final _input =
      TextEditingController(text: Prefs.instance.draft(widget.channelId));
  late final FocusNode _focus = FocusNode(onKeyEvent: _onKey);
  bool _sending = false;
  VoiceRecorder? _recorder;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _input.addListener(
        () => Prefs.instance.setDraft(widget.channelId, _input.text));
  }

  @override
  void didUpdateWidget(Composer old) {
    super.didUpdateWidget(old);
    if (widget.replyTo != null && widget.replyTo?.id != old.replyTo?.id) {
      _focus.requestFocus();
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    final recorder = _recorder;
    if (recorder != null) recorder.cancel().whenComplete(recorder.dispose);
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Bọc phần đang chọn bằng ký hiệu định dạng.
  void _wrap(String mark) {
    final value = _input.value;
    final range = value.selection;
    if (!range.isValid) return;
    final inner = range.textInside(value.text);
    _input.value = TextEditingValue(
      text: '${range.textBefore(value.text)}$mark$inner$mark'
          '${range.textAfter(value.text)}',
      selection: TextSelection(
          baseOffset: range.start + mark.length,
          extentOffset: range.end + mark.length),
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final command = keys.isControlPressed || keys.isMetaPressed;
    final key = event.logicalKey;
    if (command) {
      final mark = switch (key) {
        LogicalKeyboardKey.keyB => '**',
        LogicalKeyboardKey.keyI => '__',
        LogicalKeyboardKey.keyX when keys.isShiftPressed => '~~',
        LogicalKeyboardKey.keyM when keys.isShiftPressed => '`',
        LogicalKeyboardKey.keyP when keys.isShiftPressed => '||',
        _ => null,
      };
      if (mark != null) {
        _wrap(mark);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyV) {
        // Không chặn: có chữ thì ô nhập tự dán, có ảnh/file thì gửi kèm.
        _pasteFiles();
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.escape && widget.replyTo != null) {
      widget.onCancelReply();
      return KeyEventResult.handled;
    }
    // Bàn phím thật: Enter gửi, Shift+Enter xuống dòng.
    if (isMobile ||
        key != LogicalKeyboardKey.enter ||
        keys.isShiftPressed ||
        // Đang gõ dở bằng bộ gõ (Telex, VNI…): Enter là để chốt chữ.
        _input.value.composing.isValid) {
      return KeyEventResult.ignored;
    }
    _send();
    return KeyEventResult.handled;
  }

  Future<void> _pasteFiles() async {
    try {
      final sources = await clipboardSources();
      if (sources.isNotEmpty && mounted) {
        await widget.onAttach(() async => sources);
      }
    } catch (e) {
      debugPrint('Không đọc được bộ nhớ tạm: $e');
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    // Chỉ xóa ô nhập khi đã lưu xong, để lỗi mạng không làm mất chữ.
    final ok = await widget.onSend(text);
    if (!mounted) return;
    if (ok) _input.clear();
    setState(() => _sending = false);
    _focus.requestFocus();
  }

  Future<void> _startRecording() async {
    final recorder = VoiceRecorder();
    try {
      if (!await recorder.start()) {
        recorder.dispose();
        return widget.onError('App chưa được phép dùng micro.');
      }
    } catch (e) {
      recorder.dispose();
      return widget.onError('Không ghi âm được: $e');
    }
    if (!mounted) {
      await recorder.cancel();
      return recorder.dispose();
    }
    setState(() => _recorder = recorder);
    _ticker = Timer.periodic(
        const Duration(milliseconds: 500), (_) => setState(() {}));
  }

  Future<void> _stopRecording({required bool send}) async {
    final recorder = _recorder;
    if (recorder == null) return;
    _ticker?.cancel();
    setState(() => _recorder = null);
    try {
      if (send) {
        final source = await recorder.finish();
        source == null
            ? widget.onError('Không thu được âm thanh.')
            : widget.onVoice(source);
      } else {
        await recorder.cancel();
      }
    } catch (e) {
      widget.onError('Ghi âm lỗi: $e');
    } finally {
      recorder.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final recorder = _recorder;
    return Material(
      color: scheme.surface,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (widget.replyTo != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
            child: Row(children: [
              Icon(Icons.reply, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(child: QuoteStrip(item: widget.replyTo)),
              IconButton(
                  tooltip: 'Bỏ trả lời',
                  onPressed: widget.onCancelReply,
                  icon: const Icon(Icons.close)),
            ]),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: recorder != null
              ? Row(children: [
                  const SizedBox(width: 12),
                  Icon(Icons.fiber_manual_record, color: scheme.error),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text(
                          'Đang ghi âm ${formatDuration(recorder.elapsed)}')),
                  TextButton(
                      onPressed: () => _stopRecording(send: false),
                      child: const Text('Hủy')),
                  IconButton(
                      tooltip: 'Gửi ghi âm',
                      color: scheme.primary,
                      onPressed: () => _stopRecording(send: true),
                      icon: const Icon(Icons.send)),
                ])
              : _inputRow(scheme),
        ),
      ]),
    );
  }

  Widget _inputRow(ColorScheme scheme) =>
      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        if (isMobile)
          IconButton(
            tooltip: 'Ảnh và video',
            onPressed: () => widget.onAttach(pickMedia),
            icon: const Icon(Icons.photo_library_outlined),
          ),
        IconButton(
          tooltip: 'Đính kèm tệp',
          onPressed: () => widget.onAttach(pickFiles),
          icon: const Icon(Icons.attach_file),
        ),
        Expanded(
          child: TextField(
            controller: _input,
            focusNode: _focus,
            readOnly: _sending,
            minLines: 1,
            maxLines: 8,
            decoration: const InputDecoration(
                hintText: 'Viết ghi chú…', border: InputBorder.none),
            contextMenuBuilder: (context, state) {
              ContextMenuButtonItem format(String label, String mark) =>
                  ContextMenuButtonItem(
                      label: label,
                      onPressed: () {
                        ContextMenuController.removeAny();
                        _wrap(mark);
                      });
              return AdaptiveTextSelectionToolbar.buttonItems(
                anchors: state.contextMenuAnchors,
                buttonItems: [
                  ...state.contextMenuButtonItems,
                  if (!state.textEditingValue.selection.isCollapsed) ...[
                    format('Đậm', '**'),
                    format('Nghiêng', '__'),
                    format('Gạch ngang', '~~'),
                    format('Mã', '`'),
                    format('Ẩn', '||'),
                  ],
                ],
              );
            },
          ),
        ),
        ValueListenableBuilder(
          valueListenable: _input,
          builder: (context, value, _) => _sending
              ? const Padding(
                  padding: EdgeInsets.all(12),
                  child: SizedBox.square(
                      dimension: 24,
                      child: CircularProgressIndicator(strokeWidth: 2)))
              : value.text.trim().isEmpty
                  ? IconButton(
                      tooltip: 'Ghi âm',
                      onPressed: _startRecording,
                      icon: const Icon(Icons.mic_none))
                  : IconButton(
                      tooltip: 'Gửi',
                      color: scheme.primary,
                      onPressed: _send,
                      icon: const Icon(Icons.send)),
        ),
      ]);
}
