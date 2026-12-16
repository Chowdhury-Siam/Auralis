import 'dart:collection';
import 'dart:convert';

import '../models.dart';

/// Read-only Dart projection of the account repository queue. Structural edits
/// use the Rust transaction and invalidate the retained windows.
class RepositoryQueue extends ListBase<Track> {
  RepositoryQueue(
    this.request,
    Map<String, dynamic> info, {
    this.recovering = false,
    this.decode = Track.fromTelegramMusicRecord,
  }) : id = info['queue'] as int,
       selected = info['selected'] as int,
       _count = info['count'] as int;

  final Map<String, dynamic>? Function(Map<String, Object?>) request;
  final Track Function(Map<String, dynamic>) decode;
  final int id;
  final bool recovering;
  int selected, _count;
  final _windows = <int, List<Track>>{};

  Map<String, dynamic>? command(
    String name, [
    Map<String, Object?> values = const {},
  ]) => request({
    'operation': name,
    if (name != 'queue_clear' && name != 'queue_current') 'queue': id,
    ...values,
  });

  bool change(
    String name,
    Map<String, Object?> values, {
    bool invalidate = true,
  }) {
    final info = command(name, values);
    if (info == null) return false;
    selected = info['selected'] as int;
    _count = info['count'] as int;
    if (invalidate) _windows.clear();
    return true;
  }

  @override
  int get length => _count;
  @override
  set length(int value) => throw UnsupportedError('Use repository queue edits');

  List<Track> _window(int position) {
    RangeError.checkValidIndex(position, this);
    final offset = position - position % 128;
    final retained = _windows.remove(offset);
    final rows = commandWindow(offset, retained);
    _windows[offset] = rows;
    if (_windows.length > 6) _windows.remove(_windows.keys.first);
    return rows;
  }

  List<Track> commandWindow(int offset, List<Track>? retained) {
    if (retained != null) return retained;
    final result = command('queue_window', {'offset': offset, 'limit': 128});
    if (result == null) throw StateError('Could not read the Music queue.');
    return [
      for (final row in (result['rows'] as List).cast<Map<String, dynamic>>())
        decode(recovering ? {...row, 'file': null} : row),
    ];
  }

  @override
  Track operator [](int position) => _window(position)[position % 128];

  @override
  void operator []=(int position, Track value) {
    // Resolving a TDLib file reference changes just the hot playback window.
    _window(position)[position % 128] = value;
  }

  static Map<String, Object?> record(Track track) => {
    'duration': track.duration.inMilliseconds,
    if (track.localUri case final uri? when uri.scheme == 'file')
      'path': uri.toFilePath(),
    if (track.localUri case final uri? when uri.scheme == 'content')
      'uri': uri.toString(),
    'id': track.id,
    'title': track.title,
    'artist': track.artist,
    'album': track.album,
    'source': track.source,
    'mime': track.mime,
    'file': track.fileId,
    'remote': track.remoteFileUniqueId,
    'cover': track.coverFileId,
    'preview': track.coverPreview == null
        ? null
        : base64Encode(track.coverPreview!),
    'duration_seconds': track.duration.inSeconds,
    'date': track.date,
    'size': track.size,
  };
}
