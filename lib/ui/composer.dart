import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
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
import 'tg_effects.dart';
import 'tg_metrics.dart';
import 'tg_motion.dart';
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
    this.fieldKey,
    required this.replyTo,
    required this.onCancelReply,
    required this.onSend,
    required this.onAttach,
    required this.onVoice,
    required this.onError,
  });

  final String channelId;

  /// Để biết chữ vừa gửi bay lên từ chỗ nào.
  final Key? fieldKey;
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

class _ComposerState extends State<Composer>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final _input =
      TextEditingController(text: Prefs.instance.draft(widget.channelId));
  late final FocusNode _focus = FocusNode(onKeyEvent: _onKey);
  bool _showEmoji = false;

  /// Bảng biểu tượng cao bằng bàn phím lần gần nhất, để đổi qua lại mà ô nhập
  /// đứng yên.
  static double _tall = 300;
  late final _panel = AnimationController(vsync: this, duration: Motion.move);
  Timer? _panelTimer;
  Timer? _draftTimer;
  late final AppLifecycleListener _lifecycle;
  VoiceRecorder? _recorder;
  Timer? _ticker;

  /// Điện thoại giữ nút để ghi. [_holding]: ngón tay còn trên nút. [_locked]:
  /// đã kéo lên để khóa, nhấc tay vẫn ghi tiếp.
  bool _holding = false, _locked = false;
  double _slide = 0;
  static const _cancelAt = 100.0, _lockAt = 60.0;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onInactive: _saveDraft);
    WidgetsBinding.instance.addObserver(this);
    // Không ghi xuống máy sau từng phím; rời kênh hoặc ẩn app thì ghi ngay.
    _input.addListener(() => _draftTimer ??=
        Timer(const Duration(milliseconds: 400), _saveDraft));
  }

  double get _keyboard {
    final view = View.of(context);
    return view.viewInsets.bottom / view.devicePixelRatio;
  }

  @override
  void didChangeMetrics() {
    if (!isMobile || !mounted) return;
    final now = _keyboard;
    if (now > _tall || now > 150 && !_showEmoji && _panel.isDismissed) {
      _tall = now;
    }
    // Bàn phím đã lên đủ cao: bỏ bảng biểu tượng nằm sau nó.
    if (!_showEmoji && !_panel.isDismissed && now >= _tall - 1) _dropPanel();
    if (!_panel.isDismissed) setState(() {});
  }

  void _dropPanel() {
    _panelTimer?.cancel();
    _panel.value = 0;
  }

  void _openEmoji() {
    _panelTimer?.cancel();
    setState(() => _showEmoji = true);
    // Đang có bàn phím: bảng nằm sẵn phía sau, bàn phím hạ xuống là lộ ra.
    _keyboard > 0 ? _panel.value = 1 : _panel.forward();
    _focus.unfocus();
  }

  void _closeEmoji({required bool typing}) {
    if (!_showEmoji) return;
    setState(() => _showEmoji = false);
    if (!typing) {
      _panel.reverse();
      return;
    }
    _focus.requestFocus();
    _panelTimer?.cancel();
    // Không có bàn phím ảo (đang cắm bàn phím thật) thì tự thu bảng lại.
    _panelTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted && !_panel.isDismissed) {
        _keyboard > 0 ? _dropPanel() : _panel.reverse();
      }
    });
  }

  /// Phần bảng biểu tượng nhô lên trên bàn phím và lề an toàn.
  Widget _emojiPanel(ColorScheme scheme) => AnimatedBuilder(
        animation: _panel,
        builder: (context, _) {
          if (_panel.isDismissed) return const SizedBox.shrink();
          final view = View.of(context);
          final taken =
              max(_keyboard, view.viewPadding.bottom / view.devicePixelRatio);
          final open = Motion.list.transform(_panel.value);
          return ClipRect(
            child: SizedBox(
              height: max(0, _tall * open - taken),
              width: double.infinity,
              child: OverflowBox(
                alignment: Alignment.topCenter,
                minHeight: 0,
                maxHeight: _tall,
                child: Material(
                  color: scheme.surface,
                  child: SizedBox(
                    height: _tall,
                    child: Stack(children: [
                      _grid,
                      Positioned(
                        right: 10,
                        bottom: taken + 10,
                        child: Pill(
                          radius: 22,
                          height: 44,
                          onTap: _backspace,
                          child: const SizedBox(
                              width: 52,
                              child: Icon(AppIcons.backspace, size: 24)),
                        ),
                      ),
                    ]),
                  ),
                ),
              ),
            ),
          );
        },
      );

  void _backspace() {
    final value = _input.value;
    final range = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    if (!range.isCollapsed) return _insert('');
    final before = value.text.substring(0, range.start).characters;
    if (before.isEmpty) return;
    HapticFeedback.selectionClick();
    final kept = before.skipLast(1).string;
    _input.value = TextEditingValue(
        text: '$kept${value.text.substring(range.start)}',
        selection: TextSelection.collapsed(offset: kept.length));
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
    _hint?.cancel();
    _panelTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _panel.dispose();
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
    if (_recorder != null) return;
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
    // Đã nhấc tay trong lúc micro đang mở hoặc đang hỏi quyền.
    final released = isMobile && !_holding && !_locked;
    if (!mounted || released) {
      await recorder.cancel();
      recorder.dispose();
      if (mounted) _holdHint();
      return;
    }
    if (isMobile) HapticFeedback.mediumImpact();
    setState(() => _recorder = recorder);
    _ticker = Timer.periodic(
        const Duration(milliseconds: 500), (_) => setState(() {}));
  }

  /// Nhắc ngay trên nút; thanh báo ở đáy màn hình sẽ che mất nút.
  Timer? _hint;
  void _holdHint() {
    _hint?.cancel();
    setState(() => _hint = Timer(const Duration(seconds: 2), () {
          setState(() => _hint = null);
        }));
  }

  void _holdStart(LongPressStartDetails _) {
    _hint?.cancel();
    setState(() => _hint = null);
    _holding = true;
    _locked = false;
    _slide = 0;
    _startRecording();
  }

  void _holdMove(LongPressMoveUpdateDetails d) {
    if (!_holding || _recorder == null) return;
    final moved = d.offsetFromOrigin;
    if (moved.dx <= -_cancelAt) {
      _holding = false;
      HapticFeedback.lightImpact();
      _stopRecording(send: false);
    } else if (moved.dy <= -_lockAt && moved.dy.abs() > moved.dx.abs()) {
      HapticFeedback.lightImpact();
      setState(() {
        _holding = false;
        _locked = true;
      });
    } else {
      setState(() => _slide = moved.dx.clamp(-_cancelAt, 0).toDouble());
    }
  }

  /// Hệ thống giành mất cú chạm (cuộc gọi đến, vuốt về màn hình chính): không tự
  /// gửi cũng không bỏ, chuyển sang khóa để người dùng chọn.
  void _holdLost() {
    if (!_holding) return;
    setState(() {
      _holding = false;
      _locked = _recorder != null;
    });
  }

  void _holdEnd() {
    if (!_holding) return;
    _holding = false;
    final recorder = _recorder;
    if (recorder == null) return;
    // Chạm nhầm: quá ngắn để là một tin thoại.
    final short = recorder.elapsed < const Duration(milliseconds: 700);
    _stopRecording(send: !short);
    if (short) _holdHint();
  }

  Future<void> _stopRecording({required bool send}) async {
    final recorder = _recorder;
    if (recorder == null) return;
    _ticker?.cancel();
    setState(() {
      _recorder = null;
      _holding = _locked = false;
      _slide = 0;
    });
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

  /// Dựng một lần: bảng mở ra từng khung hình mà nội dung không đổi.
  late final _grid = _emojiGrid();

  Widget _emojiGrid() {
    final all = _emoji.split(' ');
    return GridView.builder(
      gridDelegate:
          const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 46),
      padding: const EdgeInsets.all(8),
      itemCount: all.length,
      itemBuilder: (_, i) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _insert(all[i]),
        child: Center(
            child: Text(all[i], style: const TextStyle(fontSize: 25))),
      ),
    );
  }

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
      sheetAnimationStyle: Motion.sheet,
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
            // Chấm đỏ nhấp nháy mỗi nửa giây.
            _slideIn(
              -24,
              AnimatedOpacity(
                opacity: recorder.elapsed.inMilliseconds ~/ 500 % 2 == 0 ? 1 : .15,
                duration: const Duration(milliseconds: 450),
                child: Icon(AppIcons.recordFill, color: scheme.error, size: 16),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
                child: _slideIn(-24, Text(formatDuration(recorder.elapsed)))),
            if (_holding)
              // Chữ đi theo ngón tay và mờ dần khi sắp hủy.
              _slideIn(60, Transform.translate(
                offset: Offset(_slide / 2, 0),
                child: Opacity(
                  opacity: (1 + _slide / _cancelAt).clamp(0, 1).toDouble(),
                  child: Padding(
                    padding: const EdgeInsets.only(right: 18),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(AppIcons.caretLeft,
                          size: 16, color: scheme.onSurfaceVariant),
                      Text('Vuốt để hủy',
                          style: TextStyle(color: scheme.onSurfaceVariant)),
                    ]),
                  ),
                ),
              ))
            else
              TextButton(
                  onPressed: () => _stopRecording(send: false),
                  child: const Text('Hủy')),
          ]);
    if (!isMobile) {
      return Material(
        color: scheme.surface,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Reveal(duration: Motion.quick, curve: Curves.easeOutCirc, child: reply),
          if (recording != null)
            SizedBox(
                height: tg.composer,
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
                  SizedBox(width: 344, height: 320, child: _grid)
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
              radius: 22,
              height: tg.composer,
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Reveal(child: reply),
                    if (recording != null)
                      SizedBox(height: tg.composer, child: recording)
                    else
                        Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              _icon(
                                  _showEmoji
                                      ? AppIcons.keyboard
                                      : AppIcons.smiley,
                                  'Biểu tượng cảm xúc',
                                  () => _showEmoji
                                      ? _closeEmoji(typing: true)
                                      : _openEmoji()),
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
      // Nút quay lại đóng bảng biểu tượng trước, rồi mới rời kênh.
      PopScope(
          canPop: !_showEmoji,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _closeEmoji(typing: false);
          },
          child: _emojiPanel(scheme)),
    ]);
  }

  /// Trượt vào từ bên cạnh khi bắt đầu ghi.
  Widget _slideIn(double from, Widget child) => TweenAnimationBuilder(
      tween: Tween(begin: from, end: .0),
      duration: Motion.fade,
      curve: const Decelerate(),
      builder: (_, dx, child) => Opacity(
          opacity: 1 - (dx / from).clamp(0, 1).toDouble(),
          child: Transform.translate(offset: Offset(dx, 0), child: child)),
      child: child);

  Widget _icon(IconData icon, String tooltip, VoidCallback onPressed) =>
      SizedBox(
        height: tg.composer,
        child: IconButton(
            tooltip: tooltip,
            padding: EdgeInsets.zero,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            onPressed: onPressed,
            icon: SwapIcon(child: Icon(icon, key: ValueKey(icon)))),
      );

  /// Nút cuối: gửi khi có chữ, ghi âm khi trống.
  Widget _action(ColorScheme scheme) => ValueListenableBuilder(
        valueListenable: _input,
        builder: (context, value, _) {
          final recording = _recorder != null;
          final typed = value.text.trim().isNotEmpty;
          final send = recording && !_holding || !recording && typed;
          final tooltip = recording
              ? 'Gửi ghi âm'
              : typed
                  ? 'Gửi'
                  : 'Ghi âm';
          final icon = SwapIcon(
              child: Icon(
                  send ? AppIcons.paperPlaneRightFill : AppIcons.microphone,
                  key: ValueKey(send)));
          final onPressed = recording
              ? () => _stopRecording(send: true)
              : typed
                  ? _send
                  : isMobile
                      ? _holdHint
                      : _startRecording;
          if (!isMobile) {
            return SizedBox(
              height: tg.composer,
              child: IconButton(
                  tooltip: tooltip,
                  color: send ? scheme.primary : scheme.onSurfaceVariant,
                  onPressed: onPressed,
                  icon: icon),
            );
          }
          final button = SizedBox.square(
            dimension: tg.composer,
            child: AnimatedScale(
              scale: recording && _holding ? 1.5 : 1,
              duration: const Duration(milliseconds: 300),
              curve: recording && _holding
                  ? const Overshoot(1)
                  : Motion.quint,
              child: IconButton.filled(
                  tooltip: tooltip,
                  padding: EdgeInsets.zero,
                  style: IconButton.styleFrom(
                      backgroundColor: scheme.primary,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                  onPressed: onPressed,
                  icon: icon),
            ),
          );
          final colors = Theme.of(context).colorScheme;
          return Stack(clipBehavior: Clip.none, children: [
            if (recording && _holding)
              Positioned.fill(
                  child: VoiceBlobs(
                      level: _recorder!.level, color: scheme.primary)),
              Positioned(
                bottom: tg.composer + 10,
                right: 0,
                child: Appear(
                  alignment: Alignment.bottomRight,
                  duration: Motion.fade,
                  child: _hint == null ? null : IgnorePointer(
                  child: Semantics(
                    liveRegion: true,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                          color: colors.inverseSurface,
                          borderRadius: BorderRadius.circular(8)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        child: Text('Giữ nút micro để ghi âm, thả ra để gửi',
                            style: TextStyle(
                                fontSize: 14, color: colors.onInverseSurface)),
                      ),
                    ),
                  ),
                )),
              ),
              Positioned(
                bottom: 74,
                left: 2,
                right: 2,
                child: Appear(
                  dy: 60,
                  scale: .6,
                  child: !(recording && _holding) ? null : Pill(
                  radius: 20,
                  height: 56,
                  child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: const [
                        Icon(AppIcons.lockSimple, size: 20),
                        RotatedBox(
                            quarterTurns: 2,
                            child: Icon(AppIcons.caretDown, size: 14)),
                      ]),
                )),
              ),
            // Trình đọc màn hình không giữ và kéo được: bấm là ghi và khóa luôn.
            Semantics(
              onTap: recording || typed
                  ? null
                  : () {
                      _locked = true;
                      _startRecording();
                    },
              child: RawGestureDetector(
                key: const ValueKey('giữ để ghi'),
                gestures: {
                  if (!typed && !_locked)
                    LongPressGestureRecognizer:
                        GestureRecognizerFactoryWithHandlers<
                                LongPressGestureRecognizer>(
                            () => LongPressGestureRecognizer(
                                duration: const Duration(milliseconds: 150)),
                            (r) => r
                              ..onLongPressStart = _holdStart
                              ..onLongPressMoveUpdate = _holdMove
                              ..onLongPressEnd = ((_) => _holdEnd())
                              ..onLongPressCancel = _holdLost),
                },
                child: button,
              ),
            ),
          ]);
        },
      );

  Widget _field() => TextField(
        key: widget.fieldKey,
        controller: _input,
        focusNode: _focus,
        minLines: 1,
        maxLines: 8,
        onTap: () {
          _closeEmoji(typing: true);
        },
        style: TextStyle(fontSize: tg.composerText),
        decoration: InputDecoration(
            hintText: isMobile ? 'Tin nhắn' : 'Viết tin nhắn…',
            hintStyle: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant),
            isDense: true,
            contentPadding: EdgeInsets.symmetric(vertical: isMobile ? 10 : 13),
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
