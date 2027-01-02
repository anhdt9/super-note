import 'dart:async';
import 'dart:math';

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
import 'tg_effects.dart';
import 'tg_motion.dart';
import 'tg_widgets.dart';

/// Xem ảnh và video toàn màn hình, lướt qua các mục khác.
class MediaViewer extends StatefulWidget {
  const MediaViewer(
      {super.key,
      required this.store,
      required this.items,
      required this.initial,
      required this.onSave,
      this.scope = 'chat'});
  final NoteStore store;

  /// Nơi ảnh phóng ra, xem [MediaHero].
  final String scope;

  /// Cũ trước, mới sau.
  final List<Item> items;
  final int initial;
  final void Function(BuildContext, Item) onSave;

  @override
  State<MediaViewer> createState() => _MediaViewerState();
}

class _MediaViewerState extends State<MediaViewer>
    with SingleTickerProviderStateMixin {
  late final _pages = PageController(initialPage: widget.initial);
  late int _index = widget.initial;

  /// Ảnh đang phóng to: kéo ngang là để xem ảnh, không phải lật trang.
  bool _zoomed = false;

  /// Chạm một lần để ẩn hoặc hiện các thanh, như trên điện thoại.
  bool _bars = true;

  /// Kéo lên hoặc xuống để đóng; thả sớm thì ảnh về giữa.
  double _pulled = 0, _from = 0;
  late final AnimationController _back = AnimationController(vsync: Steady(this), duration: Motion.move)
    ..addListener(() => setState(() =>
        _pulled = _from * (1 - const Decelerate().transform(_back.value))));

  /// Máy phát của trang video đang mở, để vẽ thanh tua ở thanh dưới.
  final _player = ValueNotifier<Player?>(null);

  /// Các trang ảnh, giữ nguyên trong lúc kéo để không dựng lại theo ngón tay.
  ((int, bool), Widget)? _built;

  @override
  void dispose() {
    _pages.dispose();
    _back.dispose();
    _player.dispose();
    super.dispose();
  }

  void _go(int step) {
    final target = _index + step;
    if (target < 0 || target >= widget.items.length) return;
    _pages.animateToPage(target, duration: Motion.move, curve: Motion.quint);
  }

  void _release(double height) {
    if (_pulled.abs() > height / 6) {
      Navigator.pop(context);
      return;
    }
    _from = _pulled;
    _back.forward(from: 0);
  }

  void _tap() => isMobile
      ? setState(() => _bars = !_bars)
      : Navigator.pop(context);

  String _when(Item item) =>
      '${formatDayLong(item.createdAt)} lúc ${formatTime(item.createdAt)}';

  Widget _save(Item item) => IconButton(
      tooltip: saveLabel,
      color: Colors.white,
      onPressed: () => widget.onSave(context, item),
      icon: const Icon(AppIcons.downloadSimple));

  /// Thanh trên hoặc dưới: ẩn thì mờ đi và trượt ra khỏi màn hình.
  Widget _slider({required bool top, required Widget child}) => Positioned(
        left: 0,
        right: 0,
        top: top ? 0 : null,
        bottom: top ? null : 0,
        child: IgnorePointer(
          ignoring: !_bars,
          child: AnimatedOpacity(
            duration: Motion.fade,
            opacity: _bars && _pulled == 0 ? 1 : 0,
            child: AnimatedSlide(
              duration: Motion.fade,
              offset: Offset(0, _bars ? 0 : (top ? -.5 : .5)),
              child: DecoratedBox(
                decoration: BoxDecoration(
                    gradient: LinearGradient(
                        begin: top
                            ? Alignment.topCenter
                            : Alignment.bottomCenter,
                        end: top
                            ? Alignment.bottomCenter
                            : Alignment.topCenter,
                        colors: const [Colors.black54, Colors.transparent])),
                child: SafeArea(top: top, bottom: !top, child: child),
              ),
            ),
          ),
        ),
      );

  /// Các ảnh cùng album xếp thành hàng nhỏ ở đáy.
  Widget? _strip(Item item) {
    final album = item.albumId == null
        ? const <(int, Item)>[]
        : [
            for (final (i, other) in widget.items.indexed)
              if (other.albumId == item.albumId) (i, other)
          ];
    if (album.length < 2) return null;
    return SizedBox(
      height: 54,
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(children: [
            for (final (i, other) in album)
              GestureDetector(
                onTap: () => _pages.animateToPage(i,
                    duration: Motion.move, curve: Motion.quint),
                child: AnimatedContainer(
                  duration: Motion.fade,
                  curve: Motion.ease,
                  width: i == _index ? 52 : 30,
                  height: 42,
                  margin: EdgeInsets.symmetric(
                      horizontal: i == _index ? 6 : 1.5),
                  clipBehavior: Clip.antiAlias,
                  decoration:
                      BoxDecoration(borderRadius: BorderRadius.circular(4)),
                  child: MediaThumb(
                      item: other, store: widget.store, plain: true),
                ),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _page(int i) {
    final item = widget.items[i];
    Widget hero(Widget child) => AspectRatio(
        aspectRatio: item.aspectRatio ?? 1,
        child: MediaHero(
            scope: widget.scope,
            item: item,
            store: widget.store,
            child: child));
    return HeroMode(
      enabled: i == _index,
      child: item.kind == ItemKind.video
          ? VideoPage(
              key: ValueKey(item.id),
              source: () => playable(widget.store, item),
              active: i == _index,
              onPlayer: (player) {
                if (i == _index) _player.value = player;
              },
              onTap: () => setState(() => _bars = !_bars),
              poster: hero(MediaThumb(
                  item: item,
                  store: widget.store,
                  contained: true,
                  plain: true)))
          : _PhotoPage(
              key: ValueKey(item.id),
              store: widget.store,
              item: item,
              active: i == _index,
              frame: item.aspectRatio == null ? null : hero,
              onTap: _tap,
              onZoom: (zoomed) {
                if (zoomed != _zoomed) setState(() => _zoomed = zoomed);
              }),
    );
  }

  Widget _pageView() => PageView.builder(
      controller: _pages,
      // Dựng sẵn hai ảnh kế bên để lướt tới là thấy ngay.
      allowImplicitScrolling: true,
      physics: _zoomed ? const NeverScrollableScrollPhysics() : null,
      itemCount: widget.items.length,
      onPageChanged: (i) => setState(() {
        _index = i;
        _zoomed = false;
        _player.value = null;
      }),
      itemBuilder: (_, i) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          child: _page(i)),
    );

  @override
  Widget build(BuildContext context) {
    final item = widget.items[_index];
    final size = MediaQuery.sizeOf(context);
    final strip = _strip(item);
    // Kéo càng xa nền càng trong, tới mức còn một nửa.
    final dim = max(.5, 1 - _pulled.abs() / (size.width / 4));
    final look = (_index, _zoomed);
    if (_built?.$1 != look) _built = (look, _pageView());
    final pages = _built!.$2;
    final caption = item.body.isEmpty
        ? null
        : Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            child: Text(item.body,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 16, color: Colors.white)),
          );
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
          backgroundColor:
              Colors.black.withValues(alpha: isMobile ? dim : .9),
          body: Stack(children: [
            // Hai ảnh kề nhau cách nhau 30 dp.
            Positioned(
              left: -15,
              right: -15,
              top: 0,
              bottom: 0,
              child: GestureDetector(
                onVerticalDragStart:
                    !isMobile || _zoomed ? null : (_) => _back.stop(),
                onVerticalDragUpdate: !isMobile || _zoomed
                    ? null
                    : (d) => setState(() => _pulled += d.delta.dy),
                onVerticalDragEnd: !isMobile || _zoomed
                    ? null
                    : (_) => _release(size.height),
                child: Transform.translate(
                    offset: Offset(0, _pulled), child: pages),
              ),
            ),
            if (!isMobile && _index > 0)
              Align(
                  alignment: Alignment.centerLeft,
                  child: IconButton(
                      tooltip: 'Trước',
                      color: Colors.white,
                      onPressed: () => _go(-1),
                      icon: const Icon(AppIcons.caretLeft, size: 36))),
            if (!isMobile && _index < widget.items.length - 1)
              Align(
                  alignment: Alignment.centerRight,
                  child: IconButton(
                      tooltip: 'Sau',
                      color: Colors.white,
                      onPressed: () => _go(1),
                      icon: const Icon(AppIcons.caretRight, size: 36))),
            if (isMobile)
              _slider(
                top: true,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 56),
                  child: Row(children: [
                    const BackButton(color: Colors.white),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${_index + 1} trên ${widget.items.length}',
                                style: const TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white)),
                            Text(_when(item),
                                style: const TextStyle(
                                    fontSize: 13, color: Colors.white70)),
                          ]),
                    ),
                    _save(item),
                  ]),
                ),
              )
            else
              Align(
                  alignment: Alignment.topRight,
                  child: IconButton(
                      tooltip: 'Đóng',
                      color: Colors.white,
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(AppIcons.x))),
            _slider(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ?caption,
                  ValueListenableBuilder(
                      valueListenable: _player,
                      builder: (_, player, _) =>
                          player == null || item.kind != ItemKind.video
                              ? const SizedBox.shrink()
                              : VideoControls(
                                  key: ObjectKey(player), player: player)),
                  ?strip,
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
                ],
              ),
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
      required this.frame,
      required this.onTap,
      required this.onZoom});
  final NoteStore store;
  final Item item;
  final bool active;
  final void Function(bool zoomed) onZoom;

  /// Khung đúng tỉ lệ ảnh, để ảnh bay về chỗ cũ; null nếu chưa biết tỉ lệ.
  final Widget Function(Widget)? frame;
  final VoidCallback onTap;

  @override
  State<_PhotoPage> createState() => _PhotoPageState();
}

class _PhotoPageState extends State<_PhotoPage>
    with SingleTickerProviderStateMixin {
  late final Future<Uint8List> _bytes = loadBytes(widget.store, widget.item);
  final _view = TransformationController();

  /// Chạm đúp: phóng to gấp ba quanh chỗ chạm, hoặc trả về cỡ thường.
  late final AnimationController _zoom = AnimationController(vsync: Steady(this), duration: Motion.move)
    ..addListener(() => _view.value = Matrix4Tween(
            begin: _start, end: _end)
        .transform(const Decelerate().transform(_zoom.value)))
    ..addStatusListener((status) {
      if (status.isCompleted) _onZoom();
    });
  Matrix4 _start = Matrix4.identity(), _end = Matrix4.identity();

  void _doubleTap(Offset at) {
    const scale = 3.0;
    _start = _view.value;
    _end = _start.getMaxScaleOnAxis() > 1.01
        ? Matrix4.identity()
        : (Matrix4.identity()
          ..translateByDouble(at.dx * (1 - scale), at.dy * (1 - scale), 0, 1)
          ..scaleByDouble(scale, scale, 1, 1));
    _zoom.forward(from: 0);
  }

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
    _zoom.dispose();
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
          final frame = widget.frame ?? (child) => child;
          final data = snapshot.data;
          final pixels = MediaQuery.sizeOf(context) *
              MediaQuery.devicePixelRatioOf(context) *
              _detail.toDouble();
          // Ảnh nhỏ nằm dưới cho tới khi ảnh gốc giải mã xong.
          return Stack(fit: StackFit.expand, children: [
            _Taps(
              onTap: widget.onTap,
              onDoubleTap: _doubleTap,
              child: InteractiveViewer(
                maxScale: 8,
                panEnabled: _view.value.getMaxScaleOnAxis() > 1.01,
                transformationController: _view,
                onInteractionStart: (_) => _zoom.stop(),
                onInteractionUpdate: (_) => _onZoom(),
                onInteractionEnd: (_) => _onZoom(),
                child: Center(
                  child: frame(Stack(
                      fit: widget.frame == null
                          ? StackFit.expand
                          : StackFit.passthrough,
                      children: [
                        MediaThumb(
                            item: widget.item,
                            store: widget.store,
                            contained: true),
                        if (data != null)
                          // Chỉ giải mã vừa màn hình: ảnh 48 MP nguyên cỡ tốn
                          // gần 200 MB.
                          Image(
                              image: ResizeImage(MemoryImage(data),
                                  width: pixels.width.ceil(),
                                  height: pixels.height.ceil(),
                                  policy: ResizeImagePolicy.fit),
                              fit: BoxFit.contain,
                              gaplessPlayback: true,
                              errorBuilder: (_, _, _) => _message(
                                  'Không xem trước được định dạng này, hãy lưu về máy.')),
                      ])),
                ),
              ),
            ),
            if (data == null)
              const IgnorePointer(
                  child: Center(
                      child: CircleAvatar(
                          radius: 26,
                          backgroundColor: Colors.black45,
                          child: TgRadial(color: Colors.white)))),
          ]);
        },
      );
}

/// Chạm một lần chờ xem có chạm lần hai không, như Telegram.
class _Taps extends StatefulWidget {
  const _Taps(
      {required this.child, required this.onTap, required this.onDoubleTap});
  final Widget child;
  final VoidCallback onTap;
  final void Function(Offset) onDoubleTap;

  @override
  State<_Taps> createState() => _TapsState();
}

class _TapsState extends State<_Taps> {
  Offset _at = Offset.zero;

  @override
  Widget build(BuildContext context) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onDoubleTapDown: (d) => _at = d.localPosition,
      onDoubleTap: () => widget.onDoubleTap(_at),
      child: widget.child);
}

class VideoPage extends StatefulWidget {
  const VideoPage(
      {super.key,
      required this.source,
      required this.active,
      this.onPlayer,
      this.onTap,
      this.poster});

  /// Có thì nơi gọi tự vẽ thanh tua, trang này chỉ còn hình và nút giữa.
  final void Function(Player)? onPlayer;
  final VoidCallback? onTap;

  /// Ảnh bìa, hiện cho tới khi video có hình.
  final Widget? poster;
  final Future<({String url, Map<String, String>? headers})> Function() source;
  final bool active;

  @override
  State<VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<VideoPage> {
  Player? _player;
  VideoController? _controller;
  StreamSubscription<String>? _errors;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Trang dựng sẵn ở hai bên chưa cần tải video.
    if (widget.active) _open();
  }

  @override
  void didUpdateWidget(VideoPage old) {
    super.didUpdateWidget(old);
    if (old.active && !widget.active) _player?.pause();
    if (widget.active && _player == null) _open();
    if (!old.active && widget.active && _player != null) _announce();
  }

  @override
  void dispose() {
    _errors?.cancel();
    _player?.dispose();
    super.dispose();
  }

  /// Báo máy phát ra ngoài sau khi dựng xong khung hình này.
  void _announce() => WidgetsBinding.instance.addPostFrameCallback((_) {
        final player = _player;
        if (mounted && player != null) widget.onPlayer?.call(player);
      });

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
      final source = await widget.source();
      if (!mounted) return;
      setState(() {});
      _announce();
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
    final poster = widget.poster;
    if (player == null || controller == null) {
      return Stack(alignment: Alignment.center, children: [
        ?poster,
        const TgRadial(color: Colors.white),
      ]);
    }
    final picture = Stack(alignment: Alignment.center, children: [
      if (poster != null) Center(child: poster),
      // Trong suốt cho tới khi có hình, để thấy ảnh bìa bên dưới.
      Positioned.fill(
        child: StreamBuilder(
          stream: player.stream.width,
          initialData: player.state.width,
          builder: (_, width) => AnimatedOpacity(
            opacity: poster == null || (width.data ?? 0) > 0 ? 1 : 0,
            duration: Motion.quick,
            child: Video(
                controller: controller,
                fill: Colors.transparent,
                controls: NoVideoControls),
          ),
        ),
      ),
      StreamBuilder(
        stream: player.stream.playing,
        initialData: player.state.playing,
        builder: (_, playing) => Appear(
          duration: Motion.fade,
          child: playing.data ?? false
              ? null
              : IconButton(
                  tooltip: 'Phát',
                  onPressed: player.playOrPause,
                  style: IconButton.styleFrom(
                      fixedSize: const Size.square(64),
                      backgroundColor: Colors.black45,
                      foregroundColor: Colors.white),
                  icon: const PlayPause(playing: false, size: 32)),
        ),
      ),
    ]);
    return Column(children: [
      Expanded(
        child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: isMobile && widget.onTap != null
                ? widget.onTap
                : player.playOrPause,
            child: picture),
      ),
      if (widget.onPlayer == null) VideoControls(player: player),
    ]);
  }
}

/// Nút phát, thanh tua và tốc độ.
class VideoControls extends StatefulWidget {
  const VideoControls({super.key, required this.player});
  final Player player;

  @override
  State<VideoControls> createState() => _VideoControlsState();
}

class _VideoControlsState extends State<VideoControls> {
  /// Đang kéo thanh tua: hiện đúng chỗ ngón tay, chưa theo máy phát.
  double? _seeking;

  @override
  Widget build(BuildContext context) => StreamBuilder(
        stream: widget.player.stream.position,
        builder: (context, _) {
          final player = widget.player, state = player.state;
          final end = state.duration.inMilliseconds.toDouble();
          final now = (_seeking ?? state.position.inMilliseconds.toDouble())
              .clamp(0, end <= 0 ? 1 : end)
              .toDouble();
          return Row(children: [
            StreamBuilder(
              stream: player.stream.playing,
              initialData: state.playing,
              builder: (_, playing) => IconButton(
                tooltip: playing.data ?? false ? 'Tạm dừng' : 'Phát',
                color: Colors.white,
                onPressed: player.playOrPause,
                icon: PlayPause(playing: playing.data ?? false),
              ),
            ),
            Text(formatDuration(Duration(milliseconds: now.round())),
                style: const TextStyle(color: Colors.white)),
            Expanded(
              child: Slider(
                max: end <= 0 ? 1 : end,
                value: now,
                onChanged:
                    end <= 0 ? null : (v) => setState(() => _seeking = v),
                onChangeEnd: (v) {
                  player.seek(Duration(milliseconds: v.round()));
                  setState(() => _seeking = null);
                },
              ),
            ),
            Text(formatDuration(state.duration),
                style: const TextStyle(color: Colors.white)),
            TextButton(
              onPressed: () => setState(() => player.setRate(
                  switch (state.rate) { 1 => 1.5, 1.5 => 2, _ => 1 })),
              child: Text('${state.rate}x'),
            ),
          ]);
        },
      );
}
