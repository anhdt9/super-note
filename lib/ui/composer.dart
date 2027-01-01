import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/note_store.dart';
import '../platform/device_gallery.dart';
import '../platform/sources.dart';
import '../platform/voice_recorder.dart';
import '../prefs.dart';
import 'app_icons.dart';
import 'attach_sheet.dart';
import 'item_bubble.dart';
import 'tg_widgets.dart';

const _emoji =
    '😀 😃 😄 😁 😆 😅 😂 🤣 😊 😇 🙂 😉 😍 🥰 😘 😋 😜 🤪 🤔 🤨 😐 😏 😒 🙄 😬 😌 😔 😴 '
    '😷 🤒 🥵 🥶 🤯 😎 🤓 😕 😟 😮 😳 🥺 😢 😭 😱 😤 😡 🤬 💀 💩 🤡 👻 🤖 😺 👍 👎 👌 ✌️ 🤞 🤟 '
    '🤙 👈 👉 👆 👇 ✋ 👋 👏 🙌 🙏 💪 🧠 👀 ❤️ 🧡 💛 💚 💙 💜 🖤 💔 💯 💥 🔥 ✨ ⭐ 🎉 🎁 🏆 🎯 '
    '✅ ❌ ❗ ❓ ⚠️ 🚫 📌 📎 📝 📚 💡 🔑 🔒 📞 💻 📱 📷 🎬 🎵 📈 📉 📊 💰 💸 💳 🧾 🛒 🏠 '
    '🏢 🏥 🏫 🚗 🚌 ✈️ 🚀 🌍 ☀️ 🌧️ ⚡ ❄️ 🌸 🌳 🐶 🐱 🐻 🐼 🐷 🐔 🍎 🍌 🍉 🍔 🍕 🍜 🍚 ☕ 🍺 🎂 ⚽ 🎮';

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

  /// Đưa vào hàng đợi gửi, vốn nằm trên đĩa nên không mất chữ khi lỗi mạng.
  final void Function(String text) onSend;
  final Future<void> Function(Future<List<UploadSource>> Function() pick,
      {String? caption}) onAttach;
  final void Function(UploadSource) onVoice;
  final void Function(String) onError;

  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  late final _input =
      TextEditingController(text: Prefs.instance.draft(widget.channelId));
  late final FocusNode _focus = FocusNode(onKeyEvent: _onKey);
  bool _showEmoji = false;
  Timer? _draftTimer;
  late final AppLifecycleListener _lifecycle;
  VoiceRecorder? _recorder;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onInactive: _saveDraft);
    // Không ghi xuống máy sau từng phím; rời kênh hoặc ẩn app thì ghi ngay.
    _input.addListener(() => _draftTimer ??=
        Timer(const Duration(milliseconds: 400), _saveDraft));
  }

  void _saveDraft() {
    _draftTimer?.cancel();
    _draftTimer = null;
    if (Prefs.instance.draft(widget.channelId) != _input.text) {
      Prefs.instance.setDraft(widget.channelId, _input.text);
    }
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
    _saveDraft();
    _lifecycle.dispose();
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

  void _send() {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    widget.onSend(text);
    _input.clear();
    _saveDraft();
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

  void _insert(String text) {
    final value = _input.value;
    final range = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    _input.value = TextEditingValue(
        text: value.text.replaceRange(range.start, range.end, text),
        selection: TextSelection.collapsed(offset: range.start + text.length));
  }

  Widget _emojiGrid() => GridView.extent(
        maxCrossAxisExtent: 46,
        padding: const EdgeInsets.all(8),
        children: [
          for (final e in _emoji.split(' '))
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _insert(e),
              child: Center(
                  child: Text(e, style: const TextStyle(fontSize: 25))),
            ),
        ],
      );

  Future<void> _attachSheet() async {
    if (DeviceGallery.supported) {
      _focus.unfocus();
      final chosen = await showAttachSheet(context);
      if (chosen != null && mounted) {
        await widget.onAttach(chosen.pick, caption: chosen.caption);
      }
      return;
    }
    final pick = await showModalBottomSheet<
        Future<List<UploadSource>> Function()>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
          child: Row(children: [
            for (final (icon, color, label, action) in [
              (AppIcons.imageFill, const Color(0xFF3D9BE9), 'Thư viện', pickMedia),
              (AppIcons.cameraFill, const Color(0xFFE2574C), 'Chụp ảnh',
                  takePhoto),
              (AppIcons.videoCameraFill, const Color(0xFF9B59D0), 'Quay video',
                  takeVideo),
              (AppIcons.fileFill, const Color(0xFF46B963), 'Tệp',
                  pickFiles),
            ])
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => Navigator.pop(context, action),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      CircleAvatar(
                          radius: 28,
                          backgroundColor: color,
                          foregroundColor: Colors.white,
                          child: Icon(icon, size: 27)),
                      const SizedBox(height: 8),
                      Text(label, style: const TextStyle(fontSize: 13)),
                    ]),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
    if (pick != null && mounted) await widget.onAttach(pick);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final recorder = _recorder;
    final reply = widget.replyTo == null
        ? null
        : Padding(
            padding: const EdgeInsets.fromLTRB(14, 7, 4, 0),
            child: Row(children: [
              Icon(AppIcons.arrowBendUpLeft, color: scheme.primary),
              const SizedBox(width: 12),
              Expanded(child: QuoteStrip(item: widget.replyTo)),
              IconButton(
                  tooltip: 'Bỏ trả lời',
                  onPressed: widget.onCancelReply,
                  icon: const Icon(AppIcons.x)),
            ]),
          );
    final recording = recorder == null
        ? null
        : Row(children: [
            const SizedBox(width: 16),
            Icon(AppIcons.recordFill, color: scheme.error, size: 16),
            const SizedBox(width: 8),
            Expanded(child: Text(formatDuration(recorder.elapsed))),
            TextButton(
                onPressed: () => _stopRecording(send: false),
                child: const Text('Hủy')),
          ]);
    if (!isMobile) {
      return Material(
        color: scheme.surface,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ?reply,
          if (recording != null)
            SizedBox(
                height: 50,
                child: Row(
                    children: [Expanded(child: recording), _action(scheme)]))
          else
            Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              _icon(AppIcons.paperclip, 'Đính kèm tệp',
                  () => widget.onAttach(pickFiles)),
              Expanded(child: _field()),
              MenuAnchor(
                alignmentOffset: const Offset(-300, 6),
                style: MenuStyle(
                    backgroundColor: WidgetStatePropertyAll(scheme.surface),
                    padding: const WidgetStatePropertyAll(EdgeInsets.zero)),
                menuChildren: [
                  SizedBox(width: 344, height: 320, child: _emojiGrid())
                ],
                builder: (context, menu, _) => _icon(
                    AppIcons.smiley,
                    'Biểu tượng cảm xúc',
                    () => menu.isOpen ? menu.close() : menu.open()),
              ),
              _action(scheme),
            ]),
        ]),
      );
    }
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(6, 2, 6, 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child: Pill(
              radius: 25,
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    ?reply,
                    recording ??
                        Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              _icon(
                                  _showEmoji
                                      ? AppIcons.keyboard
                                      : AppIcons.smiley,
                                  'Biểu tượng cảm xúc', () {
                                setState(() => _showEmoji = !_showEmoji);
                                _showEmoji
                                    ? _focus.unfocus()
                                    : _focus.requestFocus();
                              }),
                              Expanded(child: _field()),
                              _icon(AppIcons.paperclip, 'Đính kèm',
                                  _attachSheet),
                            ]),
                  ]),
            ),
          ),
          const SizedBox(width: 6),
          _action(scheme),
        ]),
      ),
      if (_showEmoji)
        Material(
            color: scheme.surface,
            child: SizedBox(height: 260, child: _emojiGrid())),
    ]);
  }

  Widget _icon(IconData icon, String tooltip, VoidCallback onPressed) =>
      SizedBox(
        height: 48,
        child: IconButton(
            tooltip: tooltip,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            onPressed: onPressed,
            icon: Icon(icon)),
      );

  /// Nút cuối: gửi khi có chữ, ghi âm khi trống.
  Widget _action(ColorScheme scheme) => ValueListenableBuilder(
        valueListenable: _input,
        builder: (context, value, _) {
          final recording = _recorder != null;
          final send = recording || value.text.trim().isNotEmpty;
          final tooltip = recording
              ? 'Gửi ghi âm'
              : send
                  ? 'Gửi'
                  : 'Ghi âm';
          final icon = AnimatedSwitcher(
              duration: const Duration(milliseconds: 150),
              transitionBuilder: (child, animation) =>
                  ScaleTransition(scale: animation, child: child),
              child: Icon(
                  send ? AppIcons.paperPlaneRightFill : AppIcons.microphone,
                  key: ValueKey(send)));
          final onPressed = recording
              ? () => _stopRecording(send: true)
              : send
                  ? _send
                  : _startRecording;
          return SizedBox(
            height: isMobile ? 50 : 48,
            width: isMobile ? 50 : null,
            child: isMobile
                ? IconButton.filled(
                    tooltip: tooltip,
                    style: IconButton.styleFrom(
                        backgroundColor: scheme.primary,
                        disabledBackgroundColor: scheme.surface),
                    onPressed: onPressed,
                    icon: icon)
                : IconButton(
                    tooltip: tooltip,
                    color: send ? scheme.primary : scheme.onSurfaceVariant,
                    onPressed: onPressed,
                    icon: icon),
          );
        },
      );

  Widget _field() => TextField(
        controller: _input,
        focusNode: _focus,
        minLines: 1,
        maxLines: 8,
        onTap: () {
          if (_showEmoji) setState(() => _showEmoji = false);
        },
        style: TextStyle(fontSize: isMobile ? 17 : 14.5),
        decoration: InputDecoration(
            hintText: isMobile ? 'Tin nhắn' : 'Viết tin nhắn…',
            hintStyle: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant),
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(vertical: 14),
            border: InputBorder.none),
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
      );
}
