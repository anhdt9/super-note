import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../auth/google_auth.dart';
import 'models.dart';
import 'note_store.dart';
import 'retry.dart';

String newAlbumId() =>
    '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
    '${Random().nextInt(1 << 30).toRadixString(36)}';

/// Một ghi chú hoặc một file đang chờ lưu lên Drive.
class UploadTask {
  UploadTask._(this.id, this.channelId,
      {this.source,
      required this.text,
      this.replyTo,
      this.albumId,
      required this.createdAt,
      this.tried = false});

  /// Gắn vào mục trên Drive, để gửi lại không thành hai bản.
  final String id;
  final String channelId;

  /// null: đây là ghi chú, nội dung nằm trong [text].
  final UploadSource? source;

  /// Nội dung ghi chú, hoặc chú thích của file.
  final String text;
  final String? replyTo, albumId;
  final DateTime createdAt;

  /// Đã từng thử gửi: lần sau phải hỏi Drive xem có chưa.
  bool tried;

  bool cancelled = false;
  bool _running = false;
  int _failures = 0;

  /// Lỗi cần người dùng bấm thử lại; null khi đang gửi hoặc đang chờ mạng.
  Object? error;

  /// Mất mạng, sẽ tự gửi lại.
  bool waiting = false;

  /// Tách riêng để tiến độ không làm dựng lại cả danh sách tin.
  final sent = ValueNotifier(0);

  double? get progress => (source?.size ?? 0) == 0
      ? null
      : (sent.value / source!.size).clamp(0, 1).toDouble();

  Map<String, Object?>? toJson() {
    final file = source?.toJson();
    // Ảnh dán từ bộ nhớ tạm không có file nên không giữ qua lần mở sau được.
    if (source != null && file == null) return null;
    return {
      'id': id,
      'channel': channelId,
      'text': text,
      'reply': ?replyTo,
      'album': ?albumId,
      'at': createdAt.millisecondsSinceEpoch,
      'file': ?file,
    };
  }
}

/// Nơi giữ hàng đợi qua các lần mở app.
abstract interface class Outbox {
  List<Map<String, Object?>> load();
  void save(List<Map<String, Object?>> tasks);

  /// null nếu file không còn trên máy.
  Future<UploadSource?> reopen(Map<String, Object?> file);
}

/// File chờ gửi đã bị xóa hoặc sửa trước khi kịp gửi.
class FileGone implements Exception {
  const FileGone();
  @override
  String toString() => 'Tệp không còn trên máy hoặc đã bị đổi';
}

/// Giữ chỗ cho file không mở lại được, để còn thấy tên và chú thích của nó.
/// Lúc gửi sẽ tìm lại một lần nữa.
class _LostSource extends UploadSource {
  _LostSource(this._saved, this._outbox)
      : super(
            name: _saved['name'] as String? ?? 'Tệp',
            size: _saved['size'] as int? ?? 0,
            mimeType: _saved['mime'] as String? ?? 'application/octet-stream',
            kind: ItemKind.values.asNameMap()[_saved['kind']],
            open: () => Stream.error(const FileGone()));
  final Map<String, Object?> _saved;
  final Outbox _outbox;

  @override
  Map<String, Object?> toJson() => _saved;

  Future<UploadSource> find() async =>
      await _outbox.reopen(_saved) ?? (throw const FileGone());
}

/// Hàng đợi chung cho cả app, nên chuyển kênh không làm đứt việc gửi.
/// Ghi chú và file đi hai hàng riêng: file lớn không chặn ghi chú.
class Uploads extends ChangeNotifier {
  Uploads(this._store,
      {required this.onDone, required this.onError, this.outbox, this.onDiscard}) {
    unawaited(_restore());
  }

  final NoteStore _store;
  final void Function(Item) onDone;
  final void Function(Object) onError;
  final Outbox? outbox;

  /// File đã gửi xong hoặc bị hủy, không cần bản tạm nữa.
  final void Function(UploadSource)? onDiscard;

  static const _maxFailures = 8;
  @visibleForTesting
  static Duration firstPause = const Duration(seconds: 2);

  final _tasks = <UploadTask>[];
  final _busy = <bool>{};
  final _paused = <bool, Completer<void>>{};
  bool _disposed = false;

  /// Đã lưu từ lần trước nhưng chưa mở lại xong: lần lưu kế tiếp vẫn phải có.
  List<Map<String, Object?>> _unrestored = const [];

  List<UploadTask> forChannel(String id) =>
      _tasks.where((t) => t.channelId == id).toList();

  bool get hasPending => _tasks.isNotEmpty;

  void addNote(String channelId, String text, {String? replyTo}) =>
      _add([_task(channelId, text: text, replyTo: replyTo)]);

  void add(String channelId, List<UploadSource> sources, String caption,
      {String? replyTo}) {
    // Giống Telegram: từ 2 ảnh/video gửi cùng lúc thì gom thành album.
    final visual = sources.where((s) => s.effectiveKind.isVisual).length;
    final album = visual > 1 ? newAlbumId() : null;
    _add([
      for (final (index, source) in sources.indexed)
        _task(channelId,
            source: source,
            text: index == 0 ? caption : '',
            replyTo: index == 0 ? replyTo : null,
            albumId: source.effectiveKind.isVisual ? album : null)
    ]);
  }

  static UploadTask _task(String channelId,
          {UploadSource? source,
          required String text,
          String? replyTo,
          String? albumId}) =>
      UploadTask._('gui/${newAlbumId()}', channelId,
          source: source,
          text: text,
          replyTo: replyTo,
          albumId: albumId,
          createdAt: DateTime.now());

  void _add(List<UploadTask> tasks) {
    _tasks.addAll(tasks);
    _changed();
    _run(true);
    _run(false);
  }

  Future<void> _restore() async {
    final box = outbox;
    if (box == null) return;
    _unrestored = box.load();
    if (_unrestored.isEmpty) return;
    final tasks = <UploadTask>[];
    for (final saved in _unrestored) {
      try {
        tasks.add(await _reopen(saved, box));
      } catch (e) {
        debugPrint('Bỏ qua một mục hỏng trong hàng chờ gửi: $e');
      }
    }
    if (_disposed) return;
    _unrestored = const [];
    _tasks.insertAll(0, tasks);
    _changed();
    _run(true);
    _run(false);
  }

  static Future<UploadTask> _reopen(
      Map<String, Object?> saved, Outbox box) async {
    final file = saved['file'] as Map<String, Object?>?;
    return UploadTask._(saved['id']! as String, saved['channel']! as String,
        source: file == null
            ? null
            : await box.reopen(file) ?? _LostSource(file, box),
        text: saved['text']! as String,
        replyTo: saved['reply'] as String?,
        albumId: saved['album'] as String?,
        createdAt: DateTime.fromMillisecondsSinceEpoch(saved['at']! as int),
        tried: true);
  }

  void _changed() {
    if (_disposed) return;
    outbox?.save([..._unrestored, for (final t in _tasks) ?t.toJson()]);
    notifyListeners();
  }

  void retry(UploadTask task) {
    task
      ..error = null
      .._failures = 0
      ..sent.value = 0;
    _changed();
    _wakeLane(task.source == null);
    _run(task.source == null);
  }

  /// Có mạng trở lại: gửi tiếp ngay những gì đang chờ.
  void wake() {
    for (final task in _tasks) {
      final e = task.error;
      if (e != null && (isTemporaryError(e) || e is SignInRequired)) {
        task
          ..error = null
          .._failures = 0;
      }
    }
    for (final notes in [true, false]) {
      _wakeLane(notes);
      _run(notes);
    }
  }

  void _wakeLane(bool notes) {
    final pause = _paused[notes];
    if (pause != null && !pause.isCompleted) pause.complete();
  }

  void cancel(UploadTask task) {
    task.cancelled = true;
    _tasks.remove(task);
    if (!task._running) _discard(task);
    // Đang nghỉ chờ mạng: gọi dậy để tin sau khỏi chờ theo.
    if (task.waiting) _wakeLane(task.source == null);
    _changed();
  }

  void _discard(UploadTask task) {
    final source = task.source;
    if (source != null) onDiscard?.call(source);
  }

  Future<Item> _send(UploadTask task) async {
    if (task.tried) {
      final done = await _store.findImported(task.channelId, task.id);
      if (done != null) return done;
    }
    // Gửi ngay thì để Drive tự ghi giờ; gửi trễ thì giữ giờ lúc bấm gửi.
    final late = DateTime.now().difference(task.createdAt) >
        const Duration(seconds: 20);
    task.tried = true;
    var source = task.source;
    if (source is _LostSource) source = await source.find();
    return source == null
        ? _store.addNote(task.channelId, task.text,
            replyTo: task.replyTo,
            importId: task.id,
            createdAt: late ? task.createdAt : null)
        : _store.upload(task.channelId, source,
            caption: task.text,
            replyTo: task.replyTo,
            albumId: task.albumId,
            importId: task.id,
            createdAt: late ? task.createdAt : null,
            onProgress: (sent) {
              if (!_disposed) task.sent.value = sent;
            },
            isCancelled: () => task.cancelled || _disposed);
  }

  Future<void> _run(bool notes) async {
    if (!_busy.add(notes)) return;
    try {
      while (!_disposed) {
        final task = _tasks
            .where((t) => (t.source == null) == notes && t.error == null)
            .firstOrNull;
        if (task == null) break;
        await _one(task, notes);
      }
    } finally {
      _busy.remove(notes);
    }
  }

  Future<void> _one(UploadTask task, bool notes) async {
    task._running = true;
    try {
      final item = await _send(task);
      if (_disposed) return;
      _tasks.remove(task);
      if (task.cancelled) {
        // Hủy khi Drive đã nhận xong: bỏ luôn mục vừa tạo.
        await _store.delete(item.id);
      } else {
        _changed();
        onDone(item);
      }
      _discard(task);
    } catch (e) {
      if (task.cancelled) {
        _discard(task);
      } else if (!_disposed) {
        await _failed(task, e, notes);
      }
    } finally {
      task._running = false;
    }
  }

  Future<void> _failed(UploadTask task, Object e, bool notes) async {
    if (!isTemporaryError(e) || ++task._failures >= _maxFailures) {
      task.error = e;
      _changed();
      return onError(e);
    }
    task.waiting = true;
    _changed();
    final pause = _paused[notes] = Completer<void>();
    final timer = Timer(firstPause * pow(2, min(task._failures - 1, 5)), () {
      if (!pause.isCompleted) pause.complete();
    });
    await pause.future;
    timer.cancel();
    task.waiting = false;
    if (task.cancelled) return _discard(task);
    if (!_disposed) _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    _wakeLane(true);
    _wakeLane(false);
    super.dispose();
  }
}
