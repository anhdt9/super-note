import 'package:material_ui/material_ui.dart';

import '../data/telegram_sync.dart';
import 'app_icons.dart';

/// Kết nối bot Telegram và xem tình trạng nhận tin.
class TelegramSyncPage extends StatefulWidget {
  const TelegramSyncPage({super.key, required this.sync});
  final TelegramSync sync;

  @override
  State<TelegramSyncPage> createState() => _TelegramSyncPageState();
}

class _TelegramSyncPageState extends State<TelegramSyncPage> {
  final _token = TextEditingController();
  bool _busy = false;
  String? _error;

  TelegramSync get _sync => widget.sync;

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _guard(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      _token.clear();
    } on FormatException catch (e) {
      _error = e.message;
    } on TelegramError catch (e) {
      _error = e.code == 401 || e.code == 404
          ? 'Telegram không nhận mã này. Hãy chép lại từ BotFather.'
          : '$e';
    } catch (_) {
      // Không hiện lỗi gốc vì có thể chứa địa chỉ kèm mã bot.
      _error = 'Không làm được, hãy kiểm tra mạng rồi thử lại.';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Tự nhận tin từ Telegram')),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListenableBuilder(
              listenable: _sync,
              builder: (context, _) => ListView(
                  padding: const EdgeInsets.all(24),
                  children: _sync.connected ? _status() : _setup()),
            ),
          ),
        ),
      );

  Widget _errorText(String text) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Text(text,
            style: TextStyle(color: Theme.of(context).colorScheme.error)),
      );

  List<Widget> _setup() => [
        const Text('1. Mở @BotFather trong Telegram, chọn bot của bạn và chép '
            'mã bot (API token).\n'
            '2. Dán mã vào ô dưới đây. Mã chỉ lưu trên máy này.\n'
            '3. Thêm bot vào nhóm hoặc kênh cần nhận tin.'),
        const SizedBox(height: 20),
        TextField(
          controller: _token,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          decoration: const InputDecoration(
              labelText: 'Mã bot', border: OutlineInputBorder()),
          onSubmitted: (_) => _guard(() => _sync.connect(_token.text)),
        ),
        if (_error != null) _errorText(_error!),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed:
              _busy ? null : () => _guard(() => _sync.connect(_token.text)),
          icon: const Icon(AppIcons.linkSimple),
          label: Text(_busy ? 'Đang kiểm tra…' : 'Kết nối'),
        ),
      ];

  List<Widget> _status() {
    final scheme = Theme.of(context).colorScheme;
    final last = _sync.lastAt;
    final ok = _sync.running && _sync.error == null;
    return [
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(ok ? AppIcons.checkCircleFill : AppIcons.warningCircle,
            size: 32, color: ok ? const Color(0xFF46B963) : scheme.error),
        title: Text(_sync.botName == null ? 'Bot' : '@${_sync.botName}'),
        subtitle: Text(_sync.error ??
            (ok ? 'Đang nhận tin mới' : 'Đã dừng')),
      ),
      Text(last == null
          ? 'Chưa có tin nào từ lúc mở app.'
          : 'Đã nhận ${_sync.received} tin từ lúc mở app, gần nhất lúc '
              '${TimeOfDay.fromDateTime(last).format(context)}.'),
      const SizedBox(height: 8),
      const Text('App phải đang mở thì mới nhận được tin. Telegram giữ tin chờ '
          'tối đa 24 giờ, nên hãy mở app ít nhất mỗi ngày một lần. Tin bị xóa '
          'trên Telegram vẫn được giữ lại ở đây.'),
      if (_error != null) _errorText(_error!),
      const SizedBox(height: 16),
      Wrap(spacing: 12, children: [
        if (!_sync.running)
          FilledButton(
              onPressed: _busy ? null : () => _guard(_sync.resume),
              child: const Text('Chạy lại')),
        OutlinedButton(
            onPressed: _busy ? null : () => _guard(_sync.disconnect),
            child: const Text('Ngắt kết nối')),
      ]),
      if (_sync.pending.isNotEmpty) ...[
        const Divider(height: 40),
        const Text('Đang có bot nhưng chưa nhận tin. Chỉ cho phép những nhóm '
            'bạn nhận ra:'),
        for (final MapEntry(key: id, value: chat) in _sync.pending.entries)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('${chat['title'] ?? chat['first_name'] ?? id}'),
            trailing: TextButton(
                onPressed: _busy ? null : () => _guard(() => _sync.allow(id)),
                child: const Text('Nhận tin')),
          ),
      ],
      if (_sync.skipped.isNotEmpty) ...[
        const Divider(height: 40),
        Row(children: [
          Expanded(child: Text('${_sync.skipped.length} tin chưa lưu được')),
          TextButton(
              onPressed: _sync.clearSkipped,
              child: const Text('Xóa danh sách')),
        ]),
        SelectableText(_sync.skipped.join('\n')),
      ],
    ];
  }
}
