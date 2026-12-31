import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../data/models.dart';
import '../data/note_store.dart';
import '../platform/audio_player.dart';
import '../platform/file_actions.dart';
import 'app_icons.dart';
import 'item_bubble.dart';
import 'tg_widgets.dart';

/// Xem ảnh và video toàn màn hình, lướt qua các mục khác.
class MediaViewer extends StatefulWidget {
  const MediaViewer(
      {super.key,
      required this.store,
      required this.items,
      required this.initial,
      required this.onSave});
  final NoteStore store;

  /// Cũ trước, mới sau.
  final List<Item> items;
  final int initial;
  final void Function(BuildContext, Item) onSave;

  @override
  State<MediaViewer> createState() => _MediaViewerState();
}

class _MediaViewerState extends State<MediaViewer> {
  late final _pages = PageController(initialPage: widget.initial);
  late int _index = widget.initial;

  /// Ảnh đang phóng to: kéo ngang là để xem ảnh, không phải lật trang.
  bool _zoomed = false;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _go(int step) {
    final target = _index + step;
    if (target < 0 || target >= widget.items.length) return;
    _pages.animateToPage(target,
        duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
  }

  String _when(Item item) =>
      '${formatDayLong(item.createdAt)} lúc ${formatTime(item.createdAt)}';

  Widget _save(Item item) => IconButton(
      tooltip: saveLabel,
      color: Colors.white,
      onPressed: () => widget.onSave(context, item),
      icon: const Icon(AppIcons.downloadSimple));

  @override
  Widget build(BuildContext context) {
    final item = widget.items[_index];
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _go(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _go(1),
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.pop(context),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: isMobile ? Colors.black : const Color(0xE6000000),
          appBar: isMobile
              ? AppBar(
                  backgroundColor: Colors.black,
                  foregroundColor: Colors.white,
                  iconTheme: const IconThemeData(color: Colors.white),
                  actionsIconTheme: const IconThemeData(color: Colors.white),
                  title: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${_index + 1} trên ${widget.items.length}',
                            style: const TextStyle(
                                fontSize: 17, color: Colors.white)),
                        Text(_when(item),
                            style: const TextStyle(
                                fontSize: 13, color: Colors.white70)),
                      ]),
                  actions: [_save(item)],
                )
              : null,
          body: Column(children: [
            Expanded(
              child: Stack(children: [
                PageView.builder(
                  controller: _pages,
                  // Dựng sẵn hai ảnh kế bên để lướt tới là thấy ngay.
                  allowImplicitScrolling: true,
                  physics: _zoomed
                      ? const NeverScrollableScrollPhysics()
                      : null,
                  itemCount: widget.items.length,
                  onPageChanged: (i) => setState(() {
                    _index = i;
                    _zoomed = false;
                  }),
                  itemBuilder: (_, i) {
                    final item = widget.items[i];
                    return item.kind == ItemKind.video
                        ? _VideoPage(
                            key: ValueKey(item.id),
                            store: widget.store,
                            item: item,
                            active: i == _index)
                        : _PhotoPage(
                            key: ValueKey(item.id),
                            store: widget.store,
                            item: item,
                            active: i == _index,
                            onZoom: (zoomed) {
                              if (zoomed != _zoomed) {
                                setState(() => _zoomed = zoomed);
                              }
                            });
                  },
                ),
                if (_index > 0)
                  Align(
                      alignment: Alignment.centerLeft,
                      child: IconButton(
                          tooltip: 'Trước',
                          color: Colors.white,
                          onPressed: () => _go(-1),
                          icon: const Icon(AppIcons.caretLeft, size: 36))),
                if (_index < widget.items.length - 1)
                  Align(
                      alignment: Alignment.centerRight,
                      child: IconButton(
                          tooltip: 'Sau',
                          color: Colors.white,
                          onPressed: () => _go(1),
                          icon: const Icon(AppIcons.caretRight, size: 36))),
                if (!isMobile)
                  Align(
                      alignment: Alignment.topRight,
                      child: IconButton(
                          tooltip: 'Đóng',
                          color: Colors.white,
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(AppIcons.x))),
              ]),
            ),
            if (item.body.isNotEmpty)
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(item.body,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white)),
                ),
              ),
            if (!isMobile)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 8, 8),
                child: Row(children: [
                  Expanded(
                    child: Text(
                        '${item.kind.label} ${_index + 1} trên ${widget.items.length}\n'
                        '${item.name} · ${_when(item)}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 13, color: Colors.white)),
                  ),
                  _save(item),
                ]),
              ),
          ]),
        ),
      ),
    );
  }
}

Widget _message(String text) => Center(
    child: Text(text,
        textAlign: TextAlign.center,
        style: const TextStyle(color: Colors.white)));

class _PhotoPage extends StatefulWidget {
  const _PhotoPage(
      {super.key,
      required this.store,
      required this.item,
      required this.active,
      required this.onZoom});
  final NoteStore store;
  final Item item;
  final bool active;
  final void Function(bool zoomed) onZoom;

  @override
  State<_PhotoPage> createState() => _PhotoPageState();
}

class _PhotoPageState extends State<_PhotoPage> {
  late final Future<Uint8List> _bytes = loadBytes(widget.store, widget.item);
  final _view = TransformationController();

  /// Ảnh được giải mã lớn gấp mấy lần màn hình; tăng khi phóng to.
  int _detail = 1;

  @override
  void didUpdateWidget(_PhotoPage old) {
    super.didUpdateWidget(old);
    // Lướt sang ảnh khác thì trả ảnh này về cỡ thường.
    if (old.active && !widget.active) {
      _view.value = Matrix4.identity();
      _detail = 1;
    }
  }

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  void _onZoom() {
    final scale = _view.value.getMaxScaleOnAxis();
    widget.onZoom(scale > 1.01);
    final detail = scale > 3
        ? 8
        : scale > 1.3
            ? 3
            : _detail;
    if (detail > _detail) setState(() => _detail = detail);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
        future: _bytes,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return _message('Không tải được ảnh: ${snapshot.error}');
          }
          if (!snapshot.hasData) {
            return Stack(fit: StackFit.expand, children: [
              MediaThumb(
                  item: widget.item, store: widget.store, contained: true),
              const Center(child: CircularProgressIndicator()),
            ]);
          }
          final pixels = MediaQuery.sizeOf(context) *
              MediaQuery.devicePixelRatioOf(context) *
              _detail.toDouble();
          return InteractiveViewer(
            maxScale: 8,
            transformationController: _view,
            onInteractionUpdate: (_) => _onZoom(),
            onInteractionEnd: (_) => _onZoom(),
            child: Center(
              // Chỉ giải mã vừa màn hình: ảnh 48 MP nguyên cỡ tốn gần 200 MB.
              child: Image(
                  image: ResizeImage(MemoryImage(snapshot.data!),
                      width: pixels.width.ceil(),
                      height: pixels.height.ceil(),
                      policy: ResizeImagePolicy.fit),
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => _message(
                      'Không xem trước được định dạng này, hãy lưu về máy.')),
            ),
          );
        },
      );
}

class _VideoPage extends StatefulWidget {
  const _VideoPage(
      {super.key,
      required this.store,
      required this.item,
      required this.active});
  final NoteStore store;
  final Item item;
  final bool active;

  @override
  State<_VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<_VideoPage> {
  Player? _player;
  VideoController? _controller;
  StreamSubscription<String>? _errors;
  String? _error;
  double _speed = 1;

  @override
  void initState() {
    super.initState();
    // Trang dựng sẵn ở hai bên chưa cần tải video.
    if (widget.active) _open();
  }

  @override
  void didUpdateWidget(_VideoPage old) {
    super.didUpdateWidget(old);
    if (old.active && !widget.active) _player?.pause();
    if (widget.active && _player == null) _open();
  }

  @override
  void dispose() {
    _errors?.cancel();
    _player?.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    AudioController.instance.stop();
    try {
      MediaKit.ensureInitialized();
      final player = Player();
      _player = player;
      _controller = VideoController(player);
      _errors = player.stream.error.listen((e) {
        // Có lỗi vặt không chặn việc phát; chỉ báo khi chưa có hình.
        if (mounted && player.state.duration == Duration.zero) {
          setState(() => _error = e);
        }
      });
      final source = await playable(widget.store, widget.item);
      if (!mounted) return;
      setState(() {});
      await player.open(Media(source.url, httpHeaders: source.headers),
          play: widget.active);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) return _message('Không phát được video: $_error');
    final player = _player, controller = _controller;
    if (player == null || controller == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return Column(children: [
      Expanded(
        child: GestureDetector(
          onTap: player.playOrPause,
          child: Video(controller: controller, controls: NoVideoControls),
        ),
      ),
      StreamBuilder(
        stream: player.stream.position,
        builder: (context, _) {
          final state = player.state;
          final max = state.duration.inMilliseconds.toDouble();
          return Row(children: [
            IconButton(
              tooltip: state.playing ? 'Tạm dừng' : 'Phát',
              color: Colors.white,
              onPressed: player.playOrPause,
              icon: Icon(state.playing ? AppIcons.pauseFill : AppIcons.playFill),
            ),
            Text(formatDuration(state.position),
                style: const TextStyle(color: Colors.white)),
            Expanded(
              child: Slider(
                max: max <= 0 ? 1 : max,
                value: state.position.inMilliseconds
                    .toDouble()
                    .clamp(0, max <= 0 ? 1 : max),
                onChanged: max <= 0
                    ? null
                    : (v) => player.seek(Duration(milliseconds: v.round())),
              ),
            ),
            Text(formatDuration(state.duration),
                style: const TextStyle(color: Colors.white)),
            TextButton(
              onPressed: () => setState(() {
                _speed = switch (_speed) { 1 => 1.5, 1.5 => 2, _ => 1 };
                player.setRate(_speed);
              }),
              child: Text('${_speed}x'),
            ),
          ]);
        },
      ),
    ]);
  }
}
