import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../data/models.dart';
import '../data/note_store.dart';
import 'file_actions.dart';

/// Một trình phát chung cho cả app: đổi kênh vẫn nghe tiếp.
class AudioController extends ChangeNotifier {
  AudioController._();
  static final instance = AudioController._();

  Player? _player;
  Item? item;
  bool playing = false, loading = false;
  List<Item> _queue = const [];
  NoteStore? _store;
  Duration position = Duration.zero, duration = Duration.zero;
  double speed = 1;

  Player _ensure() {
    final existing = _player;
    if (existing != null) return existing;
    MediaKit.ensureInitialized();
    final player = _player = Player();
    player.stream.playing.listen((v) => _update(() => playing = v));
    player.stream.position.listen((v) => _update(() => position = v));
    player.stream.duration.listen((v) {
      if (v > Duration.zero) _update(() => duration = v);
    });
    player.stream.completed.listen((done) {
      if (done) _advance();
    });
    return player;
  }

  void _update(VoidCallback change) {
    if (item == null) return;
    change();
    notifyListeners();
  }

  /// Nghe xong một tin thì phát tiếp tin cùng loại gửi ngay sau nó.
  Future<void> _advance() async {
    final done = item, store = _store;
    final next = done == null ? null : nextSound(_queue, done);
    if (next == null || store == null) return stop();
    try {
      await _play(store, next);
    } catch (_) {
      stop();
    }
  }

  @visibleForTesting
  static Item? nextSound(List<Item> items, Item done) {
    final later = items
        .where((i) =>
            i.kind == done.kind &&
            i.channelId == done.channelId &&
            i.createdAt.isAfter(done.createdAt))
        .toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return later.firstOrNull;
  }

  /// [siblings]: các mục cùng danh sách, để phát nối tiếp.
  Future<void> toggle(NoteStore store, Item target,
      {List<Item> siblings = const []}) async {
    if (loading) return;
    if (item?.id == target.id) return _ensure().playOrPause();
    _queue = siblings;
    _store = store;
    await _play(store, target);
  }

  Future<void> _play(NoteStore store, Item target) async {
    final player = _ensure();
    item = target;
    loading = true;
    position = Duration.zero;
    duration = target.duration ?? Duration.zero;
    notifyListeners();
    try {
      final source = await playable(store, target);
      // Người dùng có thể đã bấm dừng trong lúc tải.
      if (item?.id != target.id) return;
      await player.open(Media(source.url, httpHeaders: source.headers));
      await player.setRate(speed);
    } catch (_) {
      item = null;
      rethrow;
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  void playOrPause() => _player?.playOrPause();
  void seek(Duration to) => _player?.seek(to);

  void cycleSpeed() {
    speed = switch (speed) { 1 => 1.5, 1.5 => 2, _ => 1 };
    _player?.setRate(speed);
    notifyListeners();
  }

  void stop() {
    if (item == null) return;
    item = null;
    playing = false;
    _player?.stop();
    notifyListeners();
  }
}
