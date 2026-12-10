import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../json_processing.dart';
import '../models.dart';
import '../storage.dart';

typedef LibrarySnapshot = ({String title, List<Track> tracks});

/// Disk snapshots only contain Telegram media references from this session.
class LibraryIndexCache {
  LibraryIndexCache(this.directory);

  final Directory directory;
  final _pending = <String, Future<void>>{};
  static const _maxBytes = 128 * 1024 * 1024;

  String _selection(List<MusicChat> channels) => jsonEncode([
    for (final channel in channels) [channel.id, channel.title],
  ]);

  Future<List<Track>?> readMusic(List<MusicChat> channels) async {
    final snapshot = await _read('music');
    return snapshot?.title == _selection(channels) ? snapshot!.tracks : null;
  }

  Future<LibrarySnapshot?> readVideo(int channelId) =>
      _read('video-$channelId');

  Future<void> writeMusic(List<MusicChat> channels, List<Track> tracks) =>
      _write('music', _selection(channels), tracks);

  Future<void> writeVideo(MusicChat channel, List<Track> tracks) =>
      _write('video-${channel.id}', channel.title, tracks);

  File _file(String name) => File(p.join(directory.path, '$name.json'));

  Future<LibrarySnapshot?> _read(String name) async {
    try {
      await _pending[name];
      final file = _file(name);
      if (await file.length() > _maxBytes) return null;
      final data = await decodeJsonBytes(await file.readAsBytes());
      if (data case {
        'version': 1,
        'title': final String title,
        'tracks': final List tracks,
      }) {
        return (
          title: title,
          tracks: tracks.cast<Map<String, dynamic>>().map(_track).toList(),
        );
      }
    } catch (_) {
      // Missing or unreadable snapshots can be rebuilt from Telegram.
    }
    return null;
  }

  Future<void> _write(String name, String title, List<Track> tracks) {
    final file = _file(name);
    final task = (_pending[name] ?? Future.value()).then((_) async {
      try {
        final bytes = tracks.length < 128
            ? _encode((title, tracks))
            : await compute(_encode, (title, tracks));
        if (bytes.length <= _maxBytes) await atomicWrite(file, bytes);
      } catch (_) {
        // A cache write failure should not remove the loaded library.
      }
    });
    _pending[name] = task;
    return task.whenComplete(() {
      if (identical(_pending[name], task)) _pending.remove(name);
    });
  }

  static List<int> _encode((String, List<Track>) snapshot) => utf8.encode(
    jsonEncode({
      'version': 1,
      'title': snapshot.$1,
      'tracks': [
        for (final track in snapshot.$2)
          {
            'id': track.id,
            'title': track.title,
            'artist': track.artist,
            'source': track.source,
            'mime': track.mime,
            'date': track.date,
            'size': track.size,
            'duration': track.duration.inMilliseconds,
            'file': track.fileId,
            'remote': track.remoteFileUniqueId,
            'cover': track.coverFileId,
            if (track.coverPreview case final bytes?)
              'preview': base64Encode(bytes),
            'width': ?track.videoWidth,
            'height': ?track.videoHeight,
            'filename': ?track.originalFilename,
            'caption': ?track.videoCaption,
          },
      ],
    }),
  );

  static Track _track(Map<String, dynamic> row) => Track(
    id: row['id'] as String,
    title: row['title'] as String,
    artist: row['artist'] as String,
    source: row['source'] as String,
    mime: row['mime'] as String,
    date: row['date'] as int,
    size: row['size'] as int,
    duration: Duration(milliseconds: row['duration'] as int),
    fileId: row['file'] as int?,
    remoteFileUniqueId: row['remote'] as String?,
    coverFileId: row['cover'] as int?,
    coverPreview: decodePreview(row['preview']),
    videoWidth: row['width'] as int?,
    videoHeight: row['height'] as int?,
    originalFilename: row['filename'] as String?,
    videoCaption: row['caption'] as String?,
  );
}
