import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/note_store.dart';
import '../platform/file_actions.dart';
import '../prefs.dart';
import 'lock_gate.dart';
import 'telegram_import_page.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage(
      {super.key,
      required this.store,
      required this.account,
      required this.onExpired,
      required this.onSignOut});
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
    final pin = await showDialog<String>(
        context: context, builder: (_) => const _PinDialog());
    if (pin != null) _prefs.setPin(pin);
  }

  Widget _title(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
        child: Text(text,
            style: TextStyle(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.w600)),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Cài đặt')),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListenableBuilder(
              listenable: _prefs,
              builder: (context, _) => ListView(children: [
                ListTile(
                  leading: const CircleAvatar(child: Icon(Icons.person)),
                  title: Text(widget.account),
                  subtitle: const Text('Tài khoản chủ'),
                ),
                FutureBuilder(
                  future: _storage,
                  builder: (context, snapshot) {
                    final data = snapshot.data;
                    final total = data?.total;
                    return ListTile(
                      leading: const Icon(Icons.cloud_outlined),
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
                      leading: const Icon(Icons.download_done),
                      title: const Text('File đã tải trên máy này'),
                      subtitle: Text(
                          '${snapshot.hasData ? formatSize(snapshot.data!) : '…'}'
                          ' / tối đa 2 GB. Xóa ở đây không ảnh hưởng Drive.'),
                      trailing: TextButton(
                          onPressed: _clearCache, child: const Text('Xóa')),
                    ),
                  ),
                // Bản export của Telegram chỉ tạo được trên máy tính.
                if (!kIsWeb &&
                    const {TargetPlatform.windows, TargetPlatform.macOS}
                        .contains(defaultTargetPlatform))
                  ListTile(
                    leading: const Icon(Icons.move_to_inbox_outlined),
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
                _title('Giao diện'),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: SegmentedButton<ThemeMode>(
                    segments: const [
                      ButtonSegment(
                          value: ThemeMode.system, label: Text('Theo máy')),
                      ButtonSegment(
                          value: ThemeMode.light, label: Text('Sáng')),
                      ButtonSegment(value: ThemeMode.dark, label: Text('Tối')),
                    ],
                    selected: {_prefs.themeMode},
                    onSelectionChanged: (v) => _prefs.themeMode = v.first,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                  child: Wrap(children: [
                    for (final (i, color) in Prefs.accents.indexed)
                      IconButton(
                        tooltip: 'Màu ${i + 1}',
                        onPressed: () => _prefs.accentIndex = i,
                        icon: Icon(
                            i == _prefs.accentIndex
                                ? Icons.check_circle
                                : Icons.circle,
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
                _title('Riêng tư'),
                SwitchListTile(
                  secondary: const Icon(Icons.lock_outline),
                  title: const Text('Khóa app bằng mã PIN'),
                  subtitle: const Text(
                      'Hỏi mã khi mở app và sau khi rời app 1 phút, trên thiết bị này'),
                  value: _prefs.hasPin,
                  onChanged: (on) => on ? _setPin() : _prefs.clearPin(),
                ),
                if (_prefs.hasPin)
                  ListTile(
                      leading: const Icon(Icons.lock_clock_outlined),
                      title: const Text('Khóa ngay'),
                      onTap: LockGate.lock),
                const Divider(),
                ListTile(
                    leading: const Icon(Icons.logout),
                    title: const Text('Đăng xuất'),
                    onTap: widget.onSignOut),
              ]),
            ),
          ),
        ),
      );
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
