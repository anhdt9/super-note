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
      if (done) stop();
    });
    return player;
  }

  void _update(VoidCallback change) {
    if (item == null) return;
    change();
    notifyListeners();
  }

  Future<void> toggle(NoteStore store, Item target) async {
    if (loading) return;
    final player = _ensure();
    if (item?.id == target.id) return player.playOrPause();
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
