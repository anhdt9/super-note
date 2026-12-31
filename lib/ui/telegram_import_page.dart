import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/google_auth.dart';
import '../data/models.dart';
import '../data/cached_store.dart';
import '../data/note_store.dart';
import '../data/telegram_import.dart';
import 'app_icons.dart';

class TelegramImportPage extends StatefulWidget {
  const TelegramImportPage(
      {super.key, required this.store, required this.onExpired});
  final NoteStore store;
  final VoidCallback onExpired;

  @override
  State<TelegramImportPage> createState() => _TelegramImportPageState();
}

class _TelegramImportPageState extends State<TelegramImportPage> {
  List<TgChat>? _chats;
  final _selected = <TgChat>{};
  bool _reading = false;
  String? _error;
  int? _free;

  Future<void> _pick() async {
    final folder = await getDirectoryPath(
        confirmButtonText: 'Chọn thư mục có result.json');
    if (folder == null || !mounted) return;
    setState(() {
      _reading = true;
      _error = null;
    });
    try {
      final chats = await readTelegramExport(folder);
      int? free;
      try {
        final quota = await widget.store.storage();
        if (quota.total != null) free = quota.total! - quota.used;
      } catch (_) {
        // Không biết chỗ trống thì vẫn cho nhập.
      }
      if (!mounted) return;
      setState(() {
        _chats = chats;
        _free = free;
        _selected
          ..clear()
          ..addAll(chats);
        if (chats.isEmpty) _error = 'Bản export này không có tin nhắn nào.';
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error =
            e is FormatException ? e.message : 'Không đọc được bản export: $e');
      }
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  Future<void> _run(TelegramImport job) async {
    setState(() => TelegramImport.current = job);
    await job.run();
    if (job.finished && job.failed == 0) await job.verify();
    if (job.error is SignInRequired && mounted) {
      Navigator.of(context).popUntil((r) => r.isFirst);
      widget.onExpired();
    }
  }

  @override
  Widget build(BuildContext context) {
    final job = TelegramImport.current;
    return Scaffold(
      appBar: AppBar(title: const Text('Nhập từ Telegram')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: job != null
              ? ListenableBuilder(
                  listenable: job, builder: (_, _) => _progress(job))
              : _chats == null || _chats!.isEmpty
                  ? _intro()
                  : _choose(_chats!),
        ),
      ),
    );
  }

  Widget _intro() => ListView(padding: const EdgeInsets.all(24), children: [
        const Text('1. Mở Telegram Desktop > Cài đặt > Nâng cao > Xuất dữ liệu '
            'Telegram.\n'
            '2. Chọn các cuộc trò chuyện và loại media cần lấy, kéo giới hạn '
            'dung lượng file lên cao nhất.\n'
            '3. Chọn định dạng JSON rồi chờ xuất xong.\n'
            '4. Bấm nút dưới đây và chọn thư mục vừa xuất.'),
        const SizedBox(height: 24),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Text(_error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        FilledButton.icon(
          onPressed: _reading ? null : _pick,
          icon: const Icon(AppIcons.folderOpen),
          label: Text(_reading ? 'Đang đọc…' : 'Chọn thư mục export'),
        ),
      ]);

  Widget _choose(List<TgChat> chats) {
    final bytes = _selected.fold(0, (sum, c) => sum + c.bytes);
    final messages = _selected.fold(0, (sum, c) => sum + c.messages.length);
    final missing = _selected.fold(0, (sum, c) => sum + c.missing);
    final tooBig = _free != null && bytes > _free!;
    return Column(children: [
      CheckboxListTile(
        title: Text('Chọn tất cả (${chats.length})'),
        value: _selected.length == chats.length,
        onChanged: (on) => setState(() {
          _selected.clear();
          if (on ?? false) _selected.addAll(chats);
        }),
      ),
      const Divider(height: 1),
      Expanded(
        child: ListView.builder(
          itemCount: chats.length,
          itemBuilder: (_, i) {
            final chat = chats[i];
            return CheckboxListTile(
              title: Text('${chat.emoji} ${chat.name}',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                  '${chat.topics.isEmpty ? '' : '${chat.topics.length} chủ đề, '}'
                  '${chat.messages.length} tin, ${formatSize(chat.bytes)}'),
              value: _selected.contains(chat),
              onChanged: (on) => setState(() =>
                  on ?? false ? _selected.add(chat) : _selected.remove(chat)),
            );
          },
        ),
      ),
      Padding(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          Text('$messages tin, ${formatSize(bytes)}'
              '${_free == null ? '' : ' / Drive còn trống ${formatSize(_free!)}'}'),
          if (missing > 0)
            Text('$missing tệp không có trong bản export, sẽ chỉ còn ghi chú tên tệp.'),
          if (tooBig)
            Text('Drive không đủ chỗ.',
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _selected.isEmpty || tooBig
                ? null
                : () => _run(TelegramImport(
                    // Đọc thẳng Drive để đối chiếu đúng những gì đang nằm trên đó.
                    switch (widget.store) {
                      final CachedStore cached => cached.remote,
                      final store => store,
                    },
                    chats.where(_selected.contains).toList())),
            child: const Text('Bắt đầu nhập'),
          ),
        ]),
      ),
    ]);
  }

  Widget _progress(TelegramImport job) =>
      ListView(padding: const EdgeInsets.all(24), children: [
        Text(
            job.checking
                ? 'Đang đối chiếu: ${job.chatName}'
                : job.finished
                ? 'Đã nhập xong'
                : job.running
                    ? 'Đang nhập: ${job.chatName}'
                    : 'Đã tạm dừng',
            style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 16),
        LinearProgressIndicator(
            value: job.total == 0
                ? 1
                : (job.checking ? job.checked : job.done + job.failed) /
                    job.total),
        const SizedBox(height: 8),
        Text('${job.done} / ${job.total} tin'
            '${job.failed == 0 ? '' : ', ${job.failed} tin lỗi'}'),
        if (job.checking)
          Text('Đã so ${job.checked} tin trên Drive với bản export.'),
        if (job.problems case final found?)
          Text(found.isEmpty
              ? 'Đã đối chiếu ${job.checked} tin với Drive: khớp hoàn toàn.'
              : 'Đối chiếu ${job.checked} tin: ${found.length} chỗ khác bản export.'),
        if (job.running)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Có thể rời trang này, nhưng đừng tắt app. Nếu bị ngắt, '
                'chọn lại đúng thư mục để làm tiếp, không bị trùng.'),
          ),
        if (job.error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text('${job.error}',
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        const SizedBox(height: 16),
        Wrap(spacing: 12, children: [
          if (job.checking)
            const SizedBox.shrink()
          else if (job.running)
            OutlinedButton(
                onPressed: job.stopping ? null : job.stop,
                child: Text(job.stopping ? 'Đang dừng…' : 'Tạm dừng'))
          else ...[
            if (!job.finished || job.failed > 0)
              FilledButton(
                  onPressed: () => _run(job),
                  child: Text(job.finished ? 'Thử lại tin lỗi' : 'Tiếp tục'))
            else
              FilledButton(
                  onPressed: job.verify, child: const Text('Đối chiếu lại')),
            OutlinedButton(
                onPressed: () => setState(() {
                      TelegramImport.current = null;
                      _chats = null;
                    }),
                child: const Text('Chọn bản export khác')),
          ],
        ]),
        if (job.problems?.isNotEmpty ?? false) ...[
          const SizedBox(height: 16),
          SelectableText(job.problems!.take(200).join('\n')),
        ],
        if (job.failures.isNotEmpty) ...[
          const SizedBox(height: 16),
          SelectableText(job.failures.join('\n')),
        ],
      ]);
}
