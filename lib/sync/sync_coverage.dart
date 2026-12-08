import 'dart:convert';

import '../artist_merges.dart';
import '../library_content.dart';
import '../storage.dart';
import '../video_playback_data.dart';
import 'merge_replica.dart';

/// Each preference, queue occurrence and artist merge has its own manifest.
/// Older clients already retain these manifests and chunks in their journals.
class SyncCoverage {
  SyncCoverage(this.settings) : content = PortableContent(settings);
  final AppSettings settings;
  final PortableContent content;
  static const _prefix = 'appPreference:';
  static const _artistPrefix = '${ArtistMerges.domain}:';
  static const _artistInitialized = '_artistMergesInitialized';
  static const _viewBucket = 'syncCoverageView';
  static const _initialized = '_initialized';
  static const maxQueue = 500;
  static final _telegramTrack = RegExp(r'^-?\d{1,19}:\d{1,19}$');
  static final _hiddenKey = RegExp(r'^hidden:(music|video):(-?\d{1,19})$');
  static final _legacyOfflineKey = RegExp(
    r'^offline:(music|video):(-?\d{1,19}:\d{1,19})$',
  );
  static final _queueKey = RegExp(r'^queue:(-?\d{1,19}:\d{1,19}):\d{1,3}$');

  static bool isExtension(MergeField field) =>
      field.domain == 'portable' &&
      field.path[1] == 'content' &&
      (field.path[2].startsWith(_prefix) ||
          field.path[2].startsWith(_artistPrefix) ||
          field.path[2].startsWith('telegramProfile:') ||
          field.path[2].startsWith('tmdbCredential:') ||
          field.path[2].startsWith('playlistArtwork:'));

  Json get _view => settings.portableMedia.putIfAbsent(_viewBucket, () => {});
  static String _id(String name) => name.startsWith(_artistPrefix)
      ? PortableContent.key(
          ArtistMerges.domain,
          name.substring(_artistPrefix.length),
        )
      : PortableContent.key('appPreference', name);
  static bool _isManifest(String id) =>
      id.startsWith(_prefix) || id.startsWith(_artistPrefix);

  /// Discard legacy download choices without submitting queued edits or
  /// deletions to the cloud. Saved media lives in the device's offline store.
  void retireOfflineDownloads(MergeReplica? replica) {
    settings.portableMedia.remove('offlinePlan');
    final view = settings.portableMedia[_viewBucket];
    view?.remove('_downloadSeed');
    final headers = settings.portableMedia['content'];
    final chunks = settings.portableMedia['contentPart'];
    final manifests = <String, Object?>{...?headers};
    for (final edit in replica?.pending.values ?? const <MergeEdit>[]) {
      if (edit.field.path case ['portable', 'content', final String id]) {
        manifests.putIfAbsent(id, () => edit.field.value);
      }
    }

    void discard(String kind, String key) {
      final id = MergeField(['portable', kind, key], null).id;
      replica?.pending.remove(id);
      replica?.observed.remove(id);
      replica?.records.remove(id);
    }

    final retired = <String, String>{};
    for (final entry in view?.entries ?? const <MapEntry<String, dynamic>>[]) {
      if (entry.value case [final String name, final String digest, _]
          when _legacyOfflineKey.hasMatch(name) && _id(name) == entry.key) {
        retired[entry.key] = digest;
      }
    }
    for (final entry in manifests.entries) {
      if (!entry.key.startsWith(_prefix)) continue;
      final bytes = PortableContent.decodeSmall(entry.value, chunks);
      if (bytes == null) continue;
      try {
        final data = jsonDecode(utf8.decode(bytes));
        if (data case [final String name, true]
            when _legacyOfflineKey.hasMatch(name) && _id(name) == entry.key) {
          retired[entry.key] = (entry.value as Map)['digest'] as String;
        }
      } on FormatException {
        // Leave malformed metadata for the normal sync validation path.
      }
    }
    for (final id in retired.keys) {
      headers?.remove(id);
      view?.remove(id);
      discard('content', id);
    }
    final retiredDigests = retired.values.toSet();
    for (final entry in manifests.entries) {
      if (retired.containsKey(entry.key)) continue;
      if (entry.value case {'digest': final String digest}) {
        retiredDigests.remove(digest);
      }
    }
    for (final digest in retiredDigests) {
      final part = '$digest:0';
      chunks?.remove(part);
      discard('contentPart', part);
    }
  }

  Json _readLocal() {
    final video = settings.videoPlayback;
    final session = settings.portableMedia['musicSession']?['queue'];
    final occurrences = <String, int>{};
    final items = <String, Object?>{};
    if (session case {'tracks': final List tracks}) {
      for (final (rank, row) in tracks.take(maxQueue).indexed) {
        if (row is! List ||
            row.length != 3 ||
            row[0] is! String ||
            !_telegramTrack.hasMatch(row[0] as String) ||
            row[1] is! String ||
            row[2] is! String) {
          continue;
        }
        final id = row[0] as String;
        final count = occurrences.update(
          id,
          (value) => value + 1,
          ifAbsent: () => 0,
        );
        items['queue:$id:$count'] = [rank, row[0], row[1], row[2]];
      }
    }
    return {
      'video:gpuNext': video.gpuNext,
      'video:matchRefreshRate': video.matchRefreshRate,
      'video:hdrProfile': video.hdrProfile.name,
      for (final id in settings.hiddenMusicChannelIds) 'hidden:music:$id': true,
      for (final id in settings.hiddenVideoChannelIds) 'hidden:video:$id': true,
      ...items,
      'queue-current': session is Map ? session['current'] : null,
      'queue-shuffle': session is Map && session['shuffle'] == true,
      for (final entry
          in (settings.portableMedia[ArtistMerges.domain] ??
                  const <String, dynamic>{})
              .entries)
        if (ArtistMerges.operationId.hasMatch(entry.key))
          '$_artistPrefix${entry.key}': entry.value,
    };
  }

  static final _defaults = VideoPlaybackData().toJson();
  static bool _default(String name, Object? value) => switch (name) {
    'video:gpuNext' => value == _defaults['gpuNext'],
    'video:matchRefreshRate' => value == _defaults['matchRefreshRate'],
    'video:hdrProfile' => value == _defaults['hdrProfile'],
    'queue-current' => value == null,
    'queue-shuffle' => value == false,
    _ => false,
  };

  void capture(MergeReplica replica) {
    final initialized = _view[_initialized] == true;
    if (!initialized || _view[_artistInitialized] != true) {
      apply(artistOnly: initialized);
      _view[_initialized] = true;
      if (_view[_artistInitialized] != true) {
        // An older client may already have pulled a deletion while it still
        // treated this operation as local-only. Do not seed it back to cloud.
        settings.portableMedia[ArtistMerges.domain]?.removeWhere((key, _) {
          final id = MergeField([
            'portable',
            'content',
            _id('$_artistPrefix$key'),
          ], null).id;
          return replica.versions.containsKey(id) &&
              !replica.records.containsKey(id) &&
              !replica.pending.containsKey(id);
        });
        _view[_artistInitialized] = true;
      }
    }
    final current = _readLocal();
    for (final entry in current.entries) {
      final id = _id(entry.key);
      final previous = _view[id];
      if (previous == null && _default(entry.key, entry.value)) continue;
      if (!_valid(entry.key, entry.value)) continue;
      final fingerprint = mergeId([entry.value]);
      if (previous is List && previous[2] == fingerprint) continue;
      final bytes = utf8.encode(jsonEncode([entry.key, entry.value]));
      if (entry.key.startsWith(_artistPrefix)) {
        content.stageBounded(id, bytes, ArtistMerges.maxSyncBytes);
      } else {
        content.stageSmall(id, bytes);
      }
      _view[id] = [entry.key, content.revision(id), fingerprint];
    }
    for (final id in _view.keys.where(_isManifest).toList()) {
      final name = (_view[id] as List).first;
      if (current.containsKey(name)) continue;
      content.stageSmall(id, null);
      _view.remove(id);
    }
  }

  static bool _valid(String name, Object? value) {
    if (name.startsWith(_artistPrefix)) {
      return ArtistMerges.operationId.hasMatch(
            name.substring(_artistPrefix.length),
          ) &&
          value is Map &&
          value.length == 2 &&
          ArtistMerges.valid(value);
    }
    if (name == 'video:gpuNext' ||
        name == 'video:matchRefreshRate' ||
        name == 'queue-shuffle') {
      return value is bool;
    }
    if (name == 'video:hdrProfile') {
      return value is String &&
          VideoHdrProfile.values.any((profile) => profile.name == value);
    }
    if (name == 'queue-current') {
      return value == null || value is String && _telegramTrack.hasMatch(value);
    }
    if (_hiddenKey.hasMatch(name)) {
      return value == true;
    }
    final track = _queueKey.firstMatch(name);
    return track != null &&
        value is List &&
        value.length == 4 &&
        value[0] is int &&
        (value[0] as int) >= 0 &&
        (value[0] as int) < maxQueue &&
        value[1] == track[1] &&
        value[2] is String &&
        (value[2] as String).length <= 120 &&
        value[3] is String &&
        (value[3] as String).length <= 72;
  }

  void apply({bool artistOnly = false}) {
    final headers =
        settings.portableMedia['content'] ?? const <String, dynamic>{};
    final changed = <String, Object?>{};
    final removed = <String>{};
    bool include(String id) =>
        artistOnly ? id.startsWith(_artistPrefix) : _isManifest(id);
    for (final id in headers.keys.where(include)) {
      final revision = content.revision(id, complete: true);
      if (revision == null) continue;
      if (_view[id] case final List seen when seen[1] == revision) continue;
      try {
        final artist = id.startsWith(_artistPrefix);
        final bytes = artist
            ? content.readBounded(id, ArtistMerges.maxSyncBytes)
            : content.readSmall(id);
        if (bytes == null) continue;
        final data = jsonDecode(utf8.decode(bytes));
        if (data is! List || data.length != 2 || data[0] is! String) continue;
        final name = data[0] as String;
        if (artist != name.startsWith(_artistPrefix) ||
            _id(name) != id ||
            !_valid(name, data[1])) {
          continue;
        }
        changed[name] = data[1];
        _view[id] = [
          name,
          revision,
          mergeId([data[1]]),
        ];
      } on FormatException {
        // Invalid optional metadata cannot stop the merge journal advancing.
      }
    }
    for (final id in _view.keys.where(include).toList()) {
      if (headers.containsKey(id)) continue;
      removed.add((_view.remove(id) as List).first as String);
    }
    if (changed.isEmpty && removed.isEmpty) return;
    final local = _readLocal();
    for (final name in {...removed, ...changed.keys}) {
      final value = changed[name];
      if (name.startsWith(_artistPrefix)) {
        final operations = settings.portableMedia.putIfAbsent(
          ArtistMerges.domain,
          () => {},
        );
        final key = name.substring(_artistPrefix.length);
        if (removed.contains(name)) {
          operations.remove(key);
        } else {
          operations[key] = value;
        }
      }
      if (_hiddenKey.firstMatch(name) case final match?) {
        final set = match[1] == 'music'
            ? settings.hiddenMusicChannelIds
            : settings.hiddenVideoChannelIds;
        final id = int.tryParse(match[2]!);
        if (id == null) continue;
        if (value == true) {
          set.add(id);
        } else {
          set.remove(id);
        }
      }
      if (removed.contains(name)) {
        local.remove(name);
      } else {
        local[name] = value;
      }
    }
    if (changed['video:gpuNext'] case final bool use) {
      settings.videoPlayback.gpuNext = use;
    }
    if (changed['video:matchRefreshRate'] case final bool match) {
      settings.videoPlayback.matchRefreshRate = match;
    }
    if (changed['video:hdrProfile'] case final String profile) {
      settings.videoPlayback.hdrProfile = VideoHdrProfile.values.byName(
        profile,
      );
    }
    if ({...changed.keys, ...removed}.any((name) => name.startsWith('queue'))) {
      final items =
          local.entries.where((entry) => _queueKey.hasMatch(entry.key)).toList()
            ..sort((a, b) {
              final order = ((a.value as List).first as int).compareTo(
                (b.value as List).first as int,
              );
              return order == 0 ? a.key.compareTo(b.key) : order;
            });
      settings.portableMedia.putIfAbsent('musicSession', () => {})['queue'] = {
        'tracks': [for (final entry in items) (entry.value as List).sublist(1)],
        'current': local['queue-current'],
        'shuffle': local['queue-shuffle'] == true,
      };
      settings.syncedQueueRevision++;
      // Deterministic rank ties are resolved for display only. Reading the view
      // again must not broadcast automatic reordering to other devices.
      for (final entry in _readLocal().entries.where(
        (item) => _queueKey.hasMatch(item.key),
      )) {
        if (_view[_id(entry.key)] case final List seen) {
          seen[2] = mergeId([entry.value]);
        }
      }
    }
  }
}
