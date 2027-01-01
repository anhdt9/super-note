import 'dart:async';

import 'package:cross_file/cross_file.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/models.dart';
import '../data/note_store.dart';
import 'sources.dart';

/// [blocked]: bị từ chối hẳn, chỉ mở lại được trong Cài đặt của máy.
enum GalleryAccess { full, partial, none, blocked }

/// Một ảnh hoặc video trong máy.
class DeviceMedia {
  DeviceMedia._(Map data)
    : uri = data['uri'] as String,
      isVideo = data['video'] as bool,
      name = data['name'] as String,
      size = data['size'] as int,
      path = data['path'] as String?,
      addedAt = DateTime.fromMillisecondsSinceEpoch(data['at'] as int),
      duration = Duration(milliseconds: data['ms'] as int? ?? 0);

  final String uri, name;
  final String? path;
  final bool isVideo;
  final int size;
  final DateTime addedAt;
  final Duration duration;

  @override
  bool operator ==(Object other) => other is DeviceMedia && other.uri == uri;
  @override
  int get hashCode => uri.hashCode;
}

typedef DeviceAlbum = ({String id, String name, int count});

/// Thư viện ảnh của máy, hiện chỉ có trên Android.
abstract final class DeviceGallery {
  static const _channel = MethodChannel('super_note/gallery');

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<GalleryAccess> _access(String method) async => GalleryAccess
      .values
      .byName((await _channel.invokeMethod<String>(method))!);
  static Future<GalleryAccess> access() => _access('access');
  static Future<GalleryAccess> request() => _access('request');
  static Future<void> openSettings() => _channel.invokeMethod('settings');

  static Future<List<DeviceMedia>> list({
    String? album,
    int offset = 0,
    int limit = 120,
  }) async {
    final found = await _channel.invokeListMethod<Map>('list', {
      'album': album,
      'offset': offset,
      'limit': limit,
    });
    return [for (final m in found ?? const <Map>[]) DeviceMedia._(m)];
  }

  static Future<List<DeviceAlbum>> albums() async => [
    for (final a
        in await _channel.invokeListMethod<Map>('albums') ?? const <Map>[])
      (
        id: a['id'] as String,
        name: a['name'] as String,
        count: a['count'] as int,
      ),
  ];

  /// Ảnh thu nhỏ gần đây, ảnh lâu không xem nằm đầu.
  static final _thumbs = <String, Future<Uint8List?>>{};
  static Future<Uint8List?> thumbnail(DeviceMedia media) {
    final known = _thumbs.remove(media.uri);
    final bytes =
        known ??
        _channel
            .invokeMethod<Uint8List>('thumb', {'uri': media.uri, 'size': 360})
            // File hỏng: hiện biểu tượng thay cho ảnh.
            .then((b) => b, onError: (Object _) => null);
    _thumbs[media.uri] = bytes;
    if (_thumbs.length > 300) _thumbs.remove(_thumbs.keys.first);
    return bytes;
  }

  static Future<Uint8List?> image(DeviceMedia media, int size) =>
      _channel.invokeMethod('image', {'uri': media.uri, 'size': size});

  /// [asFile]: gửi như tệp thường, không hiện thành ảnh trong kênh.
  static Future<List<UploadSource>> open(
    List<DeviceMedia> media, {
    bool asFile = false,
  }) async {
    final files = await _channel.invokeListMethod<Map>('open', [
      for (final m in media) m.uri,
    ]);
    return [
      for (final (i, f) in files!.indexed)
        ...await toSources(
          [XFile(f['path'] as String, mimeType: f['mime'] as String?)],
          name: f['name'] as String,
          temporary: f['temp'] as bool,
          kind: asFile ? ItemKind.file : null,
          duration: media[i].isVideo ? media[i].duration : null,
        ),
    ];
  }
}
