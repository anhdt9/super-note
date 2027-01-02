import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/note_store.dart';
import '../data/telegram_sync.dart';
import '../platform/file_actions.dart';
import '../prefs.dart';
import 'app_icons.dart';
import 'lock_gate.dart';
import 'telegram_import_page.dart';
import 'telegram_sync_page.dart';
import 'telegram_theme.dart';
import 'tg_widgets.dart';
import 'tg_effects.dart';
import 'tg_motion.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage(
      {super.key,
      required this.store,
      required this.account,
      required this.onExpired,
      required this.onSignOut,
      this.sync});
  final TelegramSync? sync;
  final NoteStore store;
  final VoidCallback onExpired;
  final String account;
  final Future<void> Function() onSignOut;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final _storage = widget.store.storage();
  final _prefs = Prefs.instance;
  late Future<int> _cacheSize = fileCacheSize();

  Future<void> _clearCache() async {
    await clearFileCache();
    if (mounted) setState(() => _cacheSize = fileCacheSize());
  }

  Future<void> _setPin() async {
    final pin = await showTgDialog<String>(
        context: context, builder: (_) => const _PinDialog());
    if (pin != null) _prefs.setPin(pin);
  }

  /// Biểu tượng trắng trong ô màu, như Cài đặt của Telegram.
  Widget _icon(IconData icon, int color) => Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.lerp(Color(color), Colors.white, .22)!,
                  Color(color),
                ])),
        child: Icon(icon, size: 20, color: Colors.white),
      );

  Widget _card(String? title, List<Widget> children) => Padding(
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
        child: Material(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (title != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                child: Text(title,
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                        fontWeight: FontWeight.w600)),
              ),
            ...children,
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final background = scheme.surfaceContainerHighest;
    return Scaffold(
      backgroundColor: background,
      appBar: AppBar(
        backgroundColor: background,
        automaticallyImplyLeading: false,
        title: const Text('Cài đặt'),
        actions: [
          if (!isMobile) const CloseButton(),
          const SizedBox(width: 6),
        ],
      ),
      body: ListenableBuilder(
        listenable: _prefs,
        builder: (context, _) => ListView(
            padding: EdgeInsets.only(bottom: isMobile ? 100 : 8),
            children: [
              const Center(
                  child: GradientCircle(
                      colors: [Color(0xFF72D5FD), Color(0xFF2A9EF1)],
                      size: 84,
                      child: Icon(AppIcons.userFill))),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                child: Column(children: [
                  Text(widget.account,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 17, fontWeight: FontWeight.w600)),
                  Text('Tài khoản chủ',
                      style: TextStyle(
                          fontSize: 13, color: scheme.onSurfaceVariant)),
                ]),
              ),
              _card(null, [
                FutureBuilder(
                  future: _storage,
                  builder: (context, snapshot) {
                    final data = snapshot.data;
                    final total = data?.total;
                    return ListTile(
                      leading: _icon(AppIcons.cloudFill, 0xFF3D9BE9),
                      title: const Text('Dung lượng Google'),
                      subtitle: data == null
                          ? Text(snapshot.hasError
                              ? 'Không lấy được'
                              : 'Đang tính…')
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                  Text(total == null
                                      ? 'Đã dùng ${formatSize(data.used)}'
                                      : 'Đã dùng ${formatSize(data.used)} / ${formatSize(total)}'),
                                  if (total != null && total > 0) ...[
                                    const SizedBox(height: 6),
                                    LinearProgressIndicator(
                                        value: (data.used / total)
                                            .clamp(0, 1)
                                            .toDouble()),
                                  ],
                                ]),
                    );
                  },
                ),
                if (hasFileCache)
                  FutureBuilder(
                    future: _cacheSize,
                    builder: (context, snapshot) => ListTile(
                      leading: _icon(AppIcons.chartDonutFill, 0xFF46B963),
                      title: const Text('File đã tải trên máy này'),
                      subtitle: Text(
                          '${snapshot.hasData ? formatSize(snapshot.data!) : '…'}'
                          ' / tối đa ${kIsWeb ? 1 : 2} GB. Xóa ở đây không ảnh hưởng Drive.'),
                      trailing: TextButton(
                          onPressed: _clearCache, child: const Text('Xóa')),
                    ),
                  ),
                // Bản export của Telegram chỉ tạo được trên máy tính.
                if (!kIsWeb &&
                    const {TargetPlatform.windows, TargetPlatform.macOS}
                        .contains(defaultTargetPlatform))
                  ListTile(
                    leading: _icon(AppIcons.trayArrowDownFill, 0xFFE8973A),
                    title: const Text('Nhập từ Telegram'),
                    subtitle: const Text(
                        'Giữ nguyên kênh, ngày giờ, chú thích, trả lời, ghim và tệp'),
                    onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                            builder: (_) => TelegramImportPage(
                                store: widget.store,
                                onExpired: widget.onExpired))),
                  ),
              ]),
              if (widget.sync case final sync?)
                _card(null, [
                  ListenableBuilder(
                    listenable: sync,
                    builder: (context, _) => ListTile(
                      leading: _icon(AppIcons.robotFill, 0xFF35A7B8),
                      title: const Text('Tự nhận tin từ Telegram'),
                      subtitle: Text(!sync.connected
                          ? 'Bot tự lưu tin mới của nhóm vào Drive'
                          : sync.error ??
                              (sync.running ? 'Đang nhận tin mới' : 'Đã dừng')),
                      onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                              builder: (_) => TelegramSyncPage(sync: sync))),
                    ),
                  ),
                ]),
              _card('Giao diện', [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                  child: SegmentedButton<ThemeMode>(
                    segments: const [
                      ButtonSegment(
                          value: ThemeMode.system, label: Text('Theo máy')),
                      ButtonSegment(
                          value: ThemeMode.light, label: Text('Sáng')),
                      ButtonSegment(value: ThemeMode.dark, label: Text('Tối')),
                    ],
                    selected: {_prefs.themeMode},
                    onSelectionChanged: (v) =>
                        ThemeReveal.run(() => _prefs.themeMode = v.first),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                  child: Wrap(children: [
                    for (final (i, color) in Prefs.accents.indexed)
                      IconButton(
                        tooltip: 'Màu ${i + 1}',
                        onPressed: () => _prefs.accentIndex = i,
                        icon: Icon(
                            i == _prefs.accentIndex
                                ? AppIcons.checkCircleFill
                                : AppIcons.circleFill,
                            size: 32,
                            color: color),
                      ),
                  ]),
                ),
                ListTile(
                  title: const Text('Cỡ chữ'),
                  subtitle: Slider(
                    value: _prefs.textScale,
                    min: .8,
                    max: 1.6,
                    divisions: 8,
                    label: '${(_prefs.textScale * 100).round()}%',
                    onChanged: (v) => _prefs.textScale = v,
                  ),
                ),
              ]),
              _card('Riêng tư', [
                SwitchListTile(
                  secondary: _icon(AppIcons.lockSimpleFill, 0xFF9B59D0),
                  title: const Text('Khóa app bằng mã PIN'),
                  subtitle: const Text(
                      'Hỏi mã khi mở app và sau khi rời app 1 phút, trên thiết bị này'),
                  value: _prefs.hasPin,
                  onChanged: (on) => on ? _setPin() : _prefs.clearPin(),
                ),
                if (_prefs.hasPin)
                  ListTile(
                      leading: _icon(AppIcons.timerFill, 0xFF35A7B8),
                      title: const Text('Khóa ngay'),
                      onTap: LockGate.lock),
              ]),
              _card(null, [
                ListTile(
                    leading: _icon(AppIcons.signOutFill, 0xFFE2574C),
                    title: Text('Đăng xuất',
                        style: TextStyle(color: scheme.error)),
                    onTap: widget.onSignOut),
              ]),
            ]),
      ),
    );
  }
}

class _PinDialog extends StatefulWidget {
  const _PinDialog();
  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final _controller = TextEditingController();
  String? _first, _error;

  void _next() {
    final pin = _controller.text;
    if (pin.length != 4) {
      setState(() => _error = 'Cần đủ 4 chữ số');
    } else if (_first == null) {
      setState(() {
        _first = pin;
        _error = null;
        _controller.clear();
      });
    } else if (_first == pin) {
      Navigator.pop(context, pin);
    } else {
      setState(() {
        _first = null;
        _error = 'Hai lần không khớp, nhập lại từ đầu';
        _controller.clear();
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(_first == null ? 'Đặt mã PIN' : 'Nhập lại mã PIN'),
        content: TextField(
          controller: _controller,
          autofocus: true,
          obscureText: true,
          maxLength: 4,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration:
              InputDecoration(labelText: '4 chữ số', errorText: _error),
          onSubmitted: (_) => _next(),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Hủy')),
          FilledButton(onPressed: _next, child: const Text('Tiếp')),
        ],
      );
}
