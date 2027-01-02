import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/note_store.dart';
import '../platform/device_gallery.dart';
import '../platform/sources.dart';
import 'app_icons.dart';
import 'media_viewer.dart';
import 'tg_motion.dart';
import 'tg_widgets.dart';

/// Thứ người dùng đã chọn. [caption] null: còn phải hỏi chú thích.
typedef Attachment = ({
  Future<List<UploadSource>> Function() pick,
  String? caption,
});

/// Bảng đính kèm kiểu Telegram: lưới ảnh của máy, kéo lên để xem đầy màn hình.
Future<Attachment?> showAttachSheet(BuildContext context) =>
    showModalBottomSheet<Attachment>(
      context: context,
      isScrollControlled: true,
      sheetAnimationStyle: Motion.sheet,
      // Kéo thả do chính lưới ảnh lo, để kéo lên thì mở rộng bảng.
      enableDrag: false,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (_) => const AttachSheet(),
    );

/// Thời lượng kiểu Telegram: 0:05, 7:46, 1:02:03.
String _clock(Duration d) {
  final seconds = '${d.inSeconds % 60}'.padLeft(2, '0');
  return d.inHours == 0
      ? '${d.inMinutes}:$seconds'
      : '${d.inHours}:${'${d.inMinutes % 60}'.padLeft(2, '0')}:$seconds';
}

/// Các mục đã chọn theo thứ tự bấm, dùng chung giữa lưới và màn xem trước.
class _Picked extends ChangeNotifier {
  final items = <DeviceMedia>[];
  int numberOf(DeviceMedia m) => items.indexOf(m) + 1;
  void toggle(DeviceMedia m) {
    if (!items.remove(m)) items.add(m);
    notifyListeners();
  }

  void clear() {
    items.clear();
    notifyListeners();
  }
}

class AttachSheet extends StatefulWidget {
  const AttachSheet({super.key});

  @override
  State<AttachSheet> createState() => _AttachSheetState();
}

class _AttachSheetState extends State<AttachSheet> {
  static const _start = .58, _page = 120;

  final _sheet = DraggableScrollableController();
  final _caption = TextEditingController();
  final _picked = _Picked();
  late final AppLifecycleListener _lifecycle;

  /// 0: lưới ảnh, 1: tệp.
  int _tab = 0;
  GalleryAccess? _access;
  List<DeviceMedia> _media = [];
  List<DeviceAlbum> _albums = const [];
  DeviceAlbum? _album;
  bool _more = true, _loading = false;
  Object? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    // Quay lại từ Cài đặt, hoặc vừa chụp màn hình: đọc lại.
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (_access != null) _check(ask: false);
      },
    );
    _check(ask: true);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _sheet.dispose();
    _caption.dispose();
    _picked.dispose();
    super.dispose();
  }

  Future<void> _check({required bool ask}) async {
    try {
      var access = await DeviceGallery.access();
      if (access == GalleryAccess.none && ask) {
        access = await DeviceGallery.request();
      }
      if (!mounted) return;
      // Android chỉ nói "bị chặn hẳn" ngay sau khi hỏi, nên phải nhớ lại.
      if (access == GalleryAccess.none && _access == GalleryAccess.blocked) {
        access = GalleryAccess.blocked;
      }
      setState(() => _access = access);
      if (_allowed) await _reload();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  bool get _allowed =>
      _access == GalleryAccess.full || _access == GalleryAccess.partial;

  Future<void> _ask() async {
    if (_access == GalleryAccess.blocked) return DeviceGallery.openSettings();
    final access = await DeviceGallery.request();
    if (!mounted) return;
    setState(() => _access = access);
    if (_allowed) await _reload();
  }

  Future<void> _reload() async {
    _generation++;
    _loading = false;
    await _load(limit: max(_page, _media.length), replace: true);
    final albums = await DeviceGallery.albums();
    if (mounted) setState(() => _albums = albums);
  }

  Future<void> _load({int limit = _page, bool replace = false}) async {
    if (_loading || !replace && !_more) return;
    _loading = true;
    final generation = _generation;
    try {
      final found = await DeviceGallery.list(
        album: _album?.id,
        offset: replace ? 0 : _media.length,
        limit: limit,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        final known = replace ? const <DeviceMedia>{} : _media.toSet();
        _media = [
          if (!replace) ..._media,
          ...found.where((m) => !known.contains(m)),
        ];
        _more = found.length == limit;
        _error = null;
      });
    } catch (e) {
      if (mounted && generation == _generation) setState(() => _error = e);
    } finally {
      if (generation == _generation) _loading = false;
    }
  }

  // ---- Trả kết quả ----

  void _done(Future<List<UploadSource>> Function() pick, {String? caption}) =>
      Navigator.pop<Attachment>(context, (pick: pick, caption: caption));

  void _send({bool asFile = false}) {
    final items = [..._picked.items];
    if (items.isEmpty) return;
    _done(
      () => DeviceGallery.open(items, asFile: asFile || _tab == 1),
      caption: _caption.text.trim(),
    );
  }

  Future<void> _camera(Offset at) async {
    final choice = await showTgMenu(context, at, const [
      TgMenuEntry('photo', AppIcons.camera, 'Chụp ảnh'),
      TgMenuEntry('video', AppIcons.videoCamera, 'Quay video'),
    ]);
    if (choice == null || !mounted) return;
    _done(choice == 'photo' ? takePhoto : takeVideo);
  }

  Future<void> _sendMenu(Offset at) async {
    final choice = await showTgMenu(context, at, [
      TgMenuEntry(
        'file',
        AppIcons.file,
        _picked.items.length == 1 ? 'Gửi dạng tệp' : 'Gửi tất cả dạng tệp',
      ),
      const TgMenuEntry('clear', AppIcons.x, 'Bỏ chọn'),
    ]);
    if (!mounted) return;
    if (choice == 'file') _send(asFile: true);
    if (choice == 'clear') _picked.clear();
  }

  Future<void> _pickAlbum(Offset at) async {
    final choice = await showTgMenu(context, at, [
      const TgMenuEntry('', AppIcons.images, 'Tất cả ảnh và video'),
      for (final a in _albums)
        TgMenuEntry(a.id, AppIcons.folder, '${a.name}  ${a.count}'),
    ]);
    if (choice == null || !mounted) return;
    setState(() {
      _album = _albums.where((a) => a.id == choice).firstOrNull;
      _media = [];
      _more = true;
    });
    _generation++;
    _loading = false;
    await _load();
  }

  Future<void> _preview(DeviceMedia media) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final send = await Navigator.push<bool>(
      context,
      PageRouteBuilder(
        opaque: false,
        transitionsBuilder: (_, a, _, child) =>
            FadeTransition(opacity: a, child: child),
        pageBuilder: (_, _, _) => _Preview(
          items: _media,
          initial: _media.indexOf(media),
          picked: _picked,
          caption: _caption,
        ),
      ),
    );
    if (send == true && mounted) _send();
  }

  // ---- Giao diện ----

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: _picked,
      builder: (context, _) => Stack(
        children: [
          Positioned.fill(
            child: Semantics(
              label: 'Đóng bảng đính kèm',
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => Navigator.pop(context),
              ),
            ),
          ),
          DraggableScrollableSheet(
            controller: _sheet,
            initialChildSize: _start,
            minChildSize: .3,
            snap: true,
            snapSizes: const [_start],
            builder: (context, scroll) => ListenableBuilder(
              listenable: _sheet,
              builder: (context, child) => Material(
                color: scheme.surface,
                clipBehavior: Clip.antiAlias,
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(22 * (1 - _full)),
                ),
                child: child,
              ),
              child: NotificationListener<ScrollNotification>(
                onNotification: (n) {
                  if (n.metrics.extentAfter < 900) _load();
                  return false;
                },
                child: CustomScrollView(
                  controller: scroll,
                  slivers: [
                    PinnedHeaderSliver(
                      child: ListenableBuilder(
                        listenable: _sheet,
                        builder: (_, _) => _header(scheme),
                      ),
                    ),
                    ...(_tab == 0 ? _gallery(scheme) : _files(scheme)),
                    // Chừa chỗ cho thanh nổi ở dưới.
                    SliverToBoxAdapter(
                      child: SizedBox(
                        height: 96 + MediaQuery.paddingOf(context).bottom,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: max(
              MediaQuery.viewInsetsOf(context).bottom,
              MediaQuery.paddingOf(context).bottom,
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
              child: _picked.items.isEmpty
                  ? _tabs(scheme)
                  : _CaptionBar(
                      caption: _caption,
                      count: _picked.items.length,
                      onSend: _send,
                      onMenu: _sendMenu,
                    ),
            ),
          ),
        ],
      ),
    );
  }

  /// 0 khi bảng còn thấp, 1 khi đã kéo lên đầy màn hình.
  double get _full => !_sheet.isAttached
      ? 0
      : ((_sheet.size - .86) / .14).clamp(0, 1).toDouble();

  Widget _header(ColorScheme scheme) {
    final full = _full;
    // Bảng trượt bị Flutter bỏ lề trên, nên lấy thẳng từ cửa sổ.
    final top = MediaQueryData.fromView(View.of(context)).padding.top;
    final title = _picked.items.isNotEmpty
        ? 'Đã chọn ${_picked.items.length}'
        : _tab == 1
        ? 'Chọn tệp'
        : _album?.name ?? 'Thư viện';
    return Material(
      color: scheme.surface,
      child: SizedBox(
        height: 22 + (top + 56 - 22) * full,
        child: Stack(
          children: [
            Positioned(
              top: 9,
              left: 0,
              right: 0,
              child: Opacity(
                opacity: 1 - full,
                child: Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: scheme.onSurfaceVariant.withValues(alpha: .5),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
            ),
            if (full > .5)
              Positioned(
                left: 4,
                right: 4,
                bottom: 0,
                height: 56,
                child: Opacity(
                  opacity: (full - .5) * 2,
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: 'Đóng',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(AppIcons.arrowLeft),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTapUp: _tab == 0 && _albums.isNotEmpty
                              ? (d) => _pickAlbum(d.globalPosition)
                              : null,
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 19,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                if (_tab == 0 && _albums.isNotEmpty) ...[
                                  const SizedBox(width: 6),
                                  const Icon(AppIcons.caretDown, size: 16),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Thanh nổi chuyển giữa các loại đính kèm.
  Widget _tabs(ColorScheme scheme) => Center(
    child: Material(
      color: scheme.surfaceContainerHighest.withValues(alpha: .96),
      elevation: 3,
      shadowColor: Colors.black54,
      borderRadius: BorderRadius.circular(34),
      child: Padding(
        padding: const EdgeInsets.all(5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (i, icon, on, label) in const [
              (0, AppIcons.image, AppIcons.imageFill, 'Thư viện'),
              (1, AppIcons.file, AppIcons.fileFill, 'Tệp'),
            ])
              Semantics(
                selected: _tab == i,
                child: InkWell(
                  borderRadius: BorderRadius.circular(30),
                  onTap: () => setState(() => _tab = i),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    width: 104,
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    decoration: BoxDecoration(
                      color: _tab == i
                          ? scheme.primary.withValues(alpha: .14)
                          : null,
                      borderRadius: BorderRadius.circular(30),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _tab == i ? on : icon,
                          size: 27,
                          color: _tab == i ? scheme.primary : null,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          label,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: _tab == i ? scheme.primary : null,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );

  List<Widget> _gallery(ColorScheme scheme) {
    final cameraTile = _CameraTile(onTap: _camera);
    Widget tile(int i) => _MediaTile(
      key: ValueKey(_media[i].uri),
      media: _media[i],
      number: _picked.numberOf(_media[i]),
      onTap: () => _preview(_media[i]),
      onPick: () => _picked.toggle(_media[i]),
    );
    // Máy ảnh cao hai hàng ở góc trái, bốn ảnh mới nhất nằm cạnh.
    final beside = min(4, _media.length);
    return [
      if (_access == GalleryAccess.partial)
        SliverToBoxAdapter(
          child: ListTile(
            dense: true,
            title: const Text('Bạn chỉ cho app xem một số ảnh.'),
            trailing: TextButton(
              onPressed: _ask,
              child: const Text('Chọn thêm'),
            ),
          ),
        ),
      SliverToBoxAdapter(
        child: LayoutBuilder(
          builder: (context, box) {
            final side = (box.maxWidth - 2 * _gap) / 3;
            double at(int n) => n * (side + _gap);
            return SizedBox(
              height: 2 * side + _gap,
              child: Stack(
                children: [
                  Positioned(
                    left: 0,
                    top: 0,
                    width: side,
                    height: 2 * side + _gap,
                    child: cameraTile,
                  ),
                  for (var i = 0; i < beside; i++)
                    Positioned(
                      left: at(1 + i % 2),
                      top: at(i ~/ 2),
                      width: side,
                      height: side,
                      child: tile(i),
                    ),
                  if (_access != null && !_allowed || _error != null)
                    Positioned(
                      left: at(1),
                      top: 0,
                      right: 0,
                      bottom: 0,
                      child: _problem(),
                    )
                  else if (_media.isEmpty && !_more)
                    Positioned(
                      left: at(1),
                      top: 0,
                      right: 0,
                      bottom: 0,
                      child: const Center(child: Text('Chưa có ảnh hay video')),
                    ),
                ],
              ),
            );
          },
        ),
      ),
      const SliverToBoxAdapter(child: SizedBox(height: _gap)),
      SliverGrid.builder(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: _gap,
          crossAxisSpacing: _gap,
        ),
        itemCount: _media.length - beside,
        itemBuilder: (_, i) => tile(i + beside),
      ),
    ];
  }

  static const _gap = 2.0;

  Widget _problem() => Padding(
    padding: const EdgeInsets.all(14),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          _error != null
              ? 'Không đọc được thư viện: $_error'
              : 'Cho Super Note xem ảnh và video để chọn ngay tại đây.',
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: _error != null ? () => _check(ask: true) : _ask,
          child: Text(
            _error != null
                ? 'Thử lại'
                : _access == GalleryAccess.blocked
                ? 'Mở Cài đặt'
                : 'Cho phép',
          ),
        ),
        TextButton(
          onPressed: () => _done(pickMedia),
          child: const Text('Dùng bộ chọn của máy'),
        ),
      ],
    ),
  );

  List<Widget> _files(ColorScheme scheme) {
    Widget source(
      IconData icon,
      Color color,
      String title,
      String detail,
      VoidCallback onTap,
    ) => ListTile(
      leading: CircleAvatar(
        radius: 23,
        backgroundColor: color,
        foregroundColor: Colors.white,
        child: Icon(icon, size: 24),
      ),
      title: Text(title),
      subtitle: Text(detail),
      onTap: onTap,
    );
    return [
      SliverList.list(
        children: [
          source(
            AppIcons.folderFill,
            const Color(0xFF3D9BE9),
            'Bộ nhớ trong',
            'Tìm trong mọi thư mục của máy',
            () => _done(pickFiles),
          ),
          source(
            AppIcons.imageFill,
            const Color(0xFFF0A030),
            'Ảnh và video',
            'Gửi dạng tệp, chọn bằng bộ chọn của máy',
            () {
              _done(
                () async => [
                  for (final s in await pickMedia())
                    UploadSource(
                      name: s.name,
                      size: s.size,
                      mimeType: s.mimeType,
                      open: s.open,
                      kind: ItemKind.file,
                      path: s.path,
                      temporary: s.temporary,
                    ),
                ],
              );
            },
          ),
          if (_media.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: Text(
                'Tệp gần đây',
                style: TextStyle(
                  color: scheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
      SliverList.builder(
        itemCount: _media.length,
        itemBuilder: (_, i) {
          final media = _media[i];
          final number = _picked.numberOf(media);
          return ListTile(
            key: ValueKey(media.uri),
            leading: Stack(
              clipBehavior: Clip.none,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(7),
                  child: SizedBox.square(
                    dimension: 46,
                    child: _Thumb(media: media),
                  ),
                ),
                if (number > 0)
                  Positioned(
                    right: -5,
                    bottom: -5,
                    child: _Check(number: number, size: 21),
                  ),
              ],
            ),
            title: Text(
              media.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              '${formatSize(media.size)}, '
              '${DateFormat('dd/MM/yyyy HH:mm').format(media.addedAt)}',
            ),
            onTap: () => _picked.toggle(media),
          );
        },
      ),
    ];
  }
}

class _CameraTile extends StatelessWidget {
  const _CameraTile({required this.onTap});
  final void Function(Offset) onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: 'Máy ảnh',
    child: Material(
      color: Colors.black,
      child: InkWell(
        onTapUp: (d) => onTap(d.globalPosition),
        child: const Align(
          alignment: Alignment.topRight,
          child: Padding(
            padding: EdgeInsets.all(8),
            child: Icon(AppIcons.cameraFill, color: Colors.white, size: 28),
          ),
        ),
      ),
    ),
  );
}

/// Vòng tròn chọn: trống, hoặc nền xanh mang số thứ tự.
class _Check extends StatelessWidget {
  const _Check({required this.number, this.size = 25});
  final int number;
  final double size;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: const Duration(milliseconds: 120),
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: number > 0
          ? Theme.of(context).colorScheme.primary
          : Colors.black26,
      border: Border.all(color: Colors.white, width: 1.6),
    ),
    child: number == 0
        ? null
        : Text(
            '$number',
            textScaler: TextScaler.noScaling,
            style: TextStyle(
              color: Colors.white,
              fontSize: size * (number > 99 ? .36 : .52),
              height: 1,
              fontWeight: FontWeight.w700,
            ),
          ),
  );
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.media});
  final DeviceMedia media;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    child: FutureBuilder(
      future: DeviceGallery.thumbnail(media),
      builder: (_, snapshot) => switch (snapshot.data) {
        final Uint8List bytes => Image.memory(
          bytes,
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          gaplessPlayback: true,
        ),
        null when snapshot.connectionState == ConnectionState.done => Center(
          child: Icon(media.isVideo ? AppIcons.filmStrip : AppIcons.image),
        ),
        null => const SizedBox.expand(),
      },
    ),
  );
}

class _MediaTile extends StatelessWidget {
  const _MediaTile({
    super.key,
    required this.media,
    required this.number,
    required this.onTap,
    required this.onPick,
  });
  final DeviceMedia media;
  final int number;
  final VoidCallback onTap, onPick;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    child: Stack(
      fit: StackFit.expand,
      children: [
        Semantics(
          button: true,
          label: media.name,
          child: GestureDetector(
            onTap: onTap,
            onLongPress: onPick,
            // Ảnh đã chọn thu nhỏ lại như Telegram.
            child: AnimatedScale(
              duration: const Duration(milliseconds: 120),
              scale: number > 0 ? .8 : 1,
              child: _Thumb(media: media),
            ),
          ),
        ),
        if (media.isVideo)
          Positioned(
            left: 5,
            bottom: 5,
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.fromLTRB(5, 2, 7, 2),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      AppIcons.playFill,
                      size: 11,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _clock(media.duration),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        // Vùng bấm rộng hơn vòng tròn, để chọn không bị lệch sang mở ảnh.
        Positioned(
          right: 0,
          top: 0,
          child: Semantics(
            button: true,
            checked: number > 0,
            label: 'Chọn ${media.name}',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onPick,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 7, 7, 16),
                child: _Check(number: number),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// Ô chú thích và nút gửi, hiện khi đã chọn ít nhất một mục.
class _CaptionBar extends StatelessWidget {
  const _CaptionBar({
    required this.caption,
    required this.count,
    required this.onSend,
    this.onMenu,
  });
  final TextEditingController caption;
  final int count;
  final VoidCallback onSend;
  final void Function(Offset)? onMenu;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Material(
            color: scheme.surfaceContainerHighest,
            elevation: 3,
            shadowColor: Colors.black54,
            borderRadius: BorderRadius.circular(25),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: TextField(
                controller: caption,
                minLines: 1,
                maxLines: 5,
                textCapitalization: TextCapitalization.sentences,
                style: const TextStyle(fontSize: 17),
                decoration: InputDecoration(
                  hintText: 'Thêm chú thích…',
                  hintStyle: TextStyle(color: scheme.onSurfaceVariant),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 14),
                  border: InputBorder.none,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Stack(
          clipBehavior: Clip.none,
          children: [
            GestureDetector(
              onLongPressStart: onMenu == null
                  ? null
                  : (d) => onMenu!(d.globalPosition),
              child: SizedBox.square(
                dimension: 50,
                child: IconButton.filled(
                  // Không dùng tooltip: nó chiếm mất thao tác nhấn giữ.
                  style: IconButton.styleFrom(
                    backgroundColor: scheme.primary,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: onSend,
                  icon: const Icon(
                    AppIcons.paperPlaneRightFill,
                    semanticLabel: 'Gửi',
                  ),
                ),
              ),
            ),
            Positioned(
              right: -3,
              bottom: -3,
              child: IgnorePointer(
                child: Container(
                  constraints: const BoxConstraints(minWidth: 22),
                  height: 22,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(color: scheme.surface, width: 2),
                  ),
                  child: Text(
                    '$count',
                    textScaler: TextScaler.noScaling,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11.5,
                      height: 1,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Xem ảnh, video đầy màn hình trước khi gửi.
class _Preview extends StatefulWidget {
  const _Preview({
    required this.items,
    required this.initial,
    required this.picked,
    required this.caption,
  });
  final List<DeviceMedia> items;
  final int initial;
  final _Picked picked;
  final TextEditingController caption;

  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  late final _pages = PageController(initialPage: widget.initial);
  late int _index = widget.initial;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _send() {
    // Chưa chọn gì thì gửi đúng ảnh đang xem.
    if (widget.picked.items.isEmpty) {
      widget.picked.toggle(widget.items[_index]);
    }
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: Theme.of(context)
        .copyWith(iconTheme: const IconThemeData(color: Colors.white)),
    child: Scaffold(
      backgroundColor: Colors.black,
      // Nền đen nên giờ và pin trên thanh trạng thái phải là chữ trắng.
      body: AnnotatedRegion(
        value: SystemUiOverlayStyle.light,
        child: SafeArea(
          child: ListenableBuilder(
            listenable: widget.picked,
            builder: (context, _) {
              final media = widget.items[_index];
              return Column(
                children: [
                  SizedBox(
                    height: 56,
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: 'Quay lại',
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(
                            AppIcons.arrowLeft,
                            color: Colors.white,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            media.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                            ),
                          ),
                        ),
                        Semantics(
                          button: true,
                          label: 'Chọn mục này',
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => widget.picked.toggle(media),
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: _Check(
                                number: widget.picked.numberOf(media),
                                size: 30,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: PageView.builder(
                      controller: _pages,
                      itemCount: widget.items.length,
                      onPageChanged: (i) => setState(() => _index = i),
                      itemBuilder: (_, i) {
                        final m = widget.items[i];
                        return m.isVideo
                            ? VideoPage(
                                key: ValueKey(m.uri),
                                source: () async =>
                                    (url: m.path ?? m.uri, headers: null),
                                active: i == _index,
                              )
                            : _PreviewPhoto(key: ValueKey(m.uri), media: m);
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                    child: _CaptionBar(
                      caption: widget.caption,
                      count: max(1, widget.picked.items.length),
                      onSend: _send,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}

class _PreviewPhoto extends StatefulWidget {
  const _PreviewPhoto({super.key, required this.media});
  final DeviceMedia media;

  @override
  State<_PreviewPhoto> createState() => _PreviewPhotoState();
}

class _PreviewPhotoState extends State<_PreviewPhoto> {
  late final _bytes = DeviceGallery.image(widget.media, 2400);

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bytes,
    builder: (_, snapshot) => switch (snapshot.data) {
      final Uint8List bytes => InteractiveViewer(
        maxScale: 6,
        child: Center(
          child: Image.memory(
            bytes,
            fit: BoxFit.contain,
            gaplessPlayback: true,
          ),
        ),
      ),
      null when snapshot.hasError => const Center(
        child: Text(
          'Không xem trước được ảnh này',
          style: TextStyle(color: Colors.white),
        ),
      ),
      null => const Center(child: CircularProgressIndicator()),
    },
  );
}
