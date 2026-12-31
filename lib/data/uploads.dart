import 'dart:collection';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'note_store.dart';

String newAlbumId() =>
    '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
    '${Random().nextInt(1 << 30).toRadixString(36)}';

class UploadTask {
  UploadTask(this.channelId, this.source, this.caption,
      {this.replyTo, this.albumId});
  final String channelId, caption;
  final String? replyTo, albumId;
  final UploadSource source;
  int sent = 0;
  bool cancelled = false;
  Object? error;

  double? get progress =>
      source.size == 0 ? null : (sent / source.size).clamp(0, 1).toDouble();
}

/// Hàng đợi chung cho cả app, nên chuyển kênh không làm đứt việc tải lên.
class Uploads extends ChangeNotifier {
  Uploads(this._store, {required this.onDone, required this.onError});

  final NoteStore _store;
  final void Function(Item) onDone;
  final void Function(Object) onError;

  final _tasks = <UploadTask>[];
  final _waiting = Queue<UploadTask>();
  bool _running = false;

  List<UploadTask> forChannel(String id) =>
      _tasks.where((t) => t.channelId == id).toList();

  bool get isActive => _running;

  void add(String channelId, List<UploadSource> sources, String caption,
      {String? replyTo}) {
    // Giống Telegram: từ 2 ảnh/video gửi cùng lúc thì gom thành album.
    final visual = sources.where((s) => s.effectiveKind.isVisual).length;
    final album = visual > 1 ? newAlbumId() : null;
    for (final (index, source) in sources.indexed) {
      final task = UploadTask(channelId, source, index == 0 ? caption : '',
          replyTo: index == 0 ? replyTo : null,
          albumId: source.effectiveKind.isVisual ? album : null);
      _tasks.add(task);
      _waiting.add(task);
    }
    notifyListeners();
    _run();
  }

  void retry(UploadTask task) {
    task
      ..error = null
      ..sent = 0;
    _waiting.add(task);
    notifyListeners();
    _run();
  }

  void cancel(UploadTask task) {
    task.cancelled = true;
    _waiting.remove(task);
    _tasks.remove(task);
    notifyListeners();
  }

  Future<void> _run() async {
    if (_running) return;
    _running = true;
    while (_waiting.isNotEmpty) {
      final task = _waiting.removeFirst();
      try {
        final item = await _store.upload(
          task.channelId,
          task.source,
          caption: task.caption,
          replyTo: task.replyTo,
          albumId: task.albumId,
          onProgress: (sent) {
            task.sent = sent;
            notifyListeners();
          },
          isCancelled: () => task.cancelled,
        );
        _tasks.remove(task);
        onDone(item);
      } catch (e) {
        if (!task.cancelled) {
          task.error = e;
          onError(e);
        }
      }
      notifyListeners();
    }
    _running = false;
  }
}
