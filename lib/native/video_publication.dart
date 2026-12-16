import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../channel_metadata.dart';
import '../models.dart';
import '../video_channel_editions.dart';
import 'core.dart';

/// Resolves saved catalogue rows without pinning a SQLite transaction on the
/// UI isolate. Each repository call checks the saved publication revision.
class VideoPublicationTracks extends MapBase<String, Track> {
  VideoPublicationTracks(
    this.repository,
    this.channel,
    Map<String, dynamic> binding,
  ) : revision = binding['revision'] as int,
      fingerprint = binding['fingerprint'] as String,
      _count = binding['count'] as int,
      latest = _track(binding['latest']),
      browseProtocol = binding['browse_protocol'] as int? ?? 1,
      seriesProtocol = binding['series_protocol'] as int? ?? 0;

  final String repository;
  final int channel;
  final int revision;
  final int browseProtocol;
  final int seriesProtocol;
  final String fingerprint;
  final int _count;
  final Track? latest;
  final _recent = <String, Track>{};

  static Track? _track(Object? row) =>
      row is Map<String, dynamic> ? Track.fromTelegramMusicRecord(row) : null;

  List<dynamic>? _read(List<String> ids) =>
      NativeCore.instance?.queryMusic(repository, {
            'operation': 'video_tracks',
            'chat': channel,
            'revision': revision,
            'ids': ids,
          })?['tracks']
          as List?;

  Future<Map<String, dynamic>?> captureOrder(
    String selected,
    Iterable<Track> tracks,
  ) => compute(_captureOrder, (
    repository,
    channel,
    revision,
    selected,
    tracks.map((track) => track.id).toList(),
  ));

  static Map<String, dynamic>? _captureOrder(
    (String, int, int, String, List<String>) input,
  ) => NativeCore.instance?.queryMusic(input.$1, {
    'operation': 'video_capture_order',
    'chat': input.$2,
    'revision': input.$3,
    'media': input.$4,
    'ids': input.$5,
  });

  @override
  Track? operator [](Object? key) {
    if (key is! String) return null;
    final track = _recent.remove(key) ?? _track(_read([key])?.firstOrNull);
    if (track != null) {
      _recent[key] = track;
      if (_recent.length > 256) _recent.remove(_recent.keys.first);
    }
    return track;
  }

  Map<String, Track> groupTracks(Iterable<String> ids) {
    final result = <String, Track>{};
    final batch = <String>[];
    void fetch() {
      final rows = _read(batch);
      if (rows == null) {
        throw StateError('The Video publication changed while reading.');
      }
      for (final row in rows) {
        final track = _track(row)!;
        result[track.id] = track;
      }
      batch.clear();
    }

    for (final id in ids) {
      batch.add(id);
      if (batch.length == 128) fetch();
    }
    if (batch.isNotEmpty) fetch();
    return result;
  }

  @override
  bool containsKey(Object? key) => this[key] != null;

  @override
  int get length => _count;

  @override
  Iterable<String> get keys => values.map((track) => track.id);

  @override
  Iterable<Track> get values sync* {
    var after = 0, read = 0;
    while (read < _count) {
      final page = NativeCore.instance?.musicRepositoryPage(
        repository,
        channel,
        revision,
        after,
        32,
      );
      final rows = page?['tracks'] as List?;
      final next = page?['after'] as int?;
      if (rows == null ||
          rows.isEmpty ||
          next == null ||
          next <= after ||
          read + rows.length > _count) {
        throw StateError('The Video publication changed while reading.');
      }
      after = next;
      read += rows.length;
      for (final row in rows) {
        yield _track(row)!;
      }
    }
  }

  @override
  void operator []=(String key, Track value) =>
      throw UnsupportedError('Video publication snapshots are read-only.');

  @override
  Track? remove(Object? key) =>
      throw UnsupportedError('Video publication snapshots are read-only.');

  @override
  void clear() =>
      throw UnsupportedError('Video publication snapshots are read-only.');
}

/// Read-only Single Series ticket for one Video publication and provider set.
class VideoSeriesView {
  VideoSeriesView._(
    this.publication,
    this.ticket,
    this._editions,
    this._counts,
    this._first,
    this._candidateIds,
  );

  final VideoPublicationTracks publication;
  final int ticket;
  final List<VideoChannelEdition> _editions;
  final List<int> _counts;
  final List<String> _first;
  final List<String> _candidateIds;
  List<Track>? _candidates;
  List<Track> get candidates {
    if (_candidateIds.isEmpty) return const [];
    return _candidates ??= publication
        .groupTracks(_candidateIds)
        .values
        .toList(growable: false);
  }

  final _recent = <String, (int, String, String?)>{};
  List<VideoChannelEdition> get editions => _editions;

  static Future<VideoSeriesView?> prepare(
    VideoPublicationTracks publication,
    List<ChannelTitle> providers,
    Map<String, Object?> policy,
  ) async {
    final result = await compute(VideoPublicationOrder._prepare, (
      publication.repository,
      {
        'operation': 'video_series_prepare',
        'chat': publication.channel,
        'revision': publication.revision,
        ...policy,
      },
    ));
    if (result == null) return null;
    final rows = (result['editions'] as List).cast<Map<String, dynamic>>();
    return VideoSeriesView._(
      publication,
      result['ticket'] as int,
      [
        for (final row in rows)
          VideoChannelEdition(
            key: row['key'] as String,
            label: row['label'] as String,
            season: row['season'] as int?,
            cour: row['cour'] as int?,
            isMovie: row['is_movie'] == true,
            isSpecial: row['is_special'] == true,
            title: row['provider'] == null
                ? null
                : providers[row['provider'] as int],
          ),
      ],
      [for (final row in rows) row['count'] as int],
      [for (final row in rows) row['first'] as String],
      (result['candidates'] as List).cast<String>(),
    );
  }

  Map<String, Object?> request(String action, [int? edition]) => {
    'operation': 'video_series_$action',
    'chat': publication.channel,
    'revision': publication.revision,
    'ticket': ticket,
    'edition': ?edition,
  };

  void remember(Iterable<dynamic> values) {
    for (final row in values.cast<List>()) {
      final id = row[0] as String;
      _recent.remove(id);
      _recent[id] = (row[1] as int, row[2] as String, row[3] as String?);
    }
    while (_recent.length > 512) {
      _recent.remove(_recent.keys.first);
    }
  }

  (int, String, String?)? entry(String? media) {
    if (media == null) return null;
    if (_recent[media] case final entry?) return entry;
    final result = NativeCore.instance?.queryMusic(publication.repository, {
      ...request('lookup'),
      'media': media,
    });
    if (result?['entry'] case final List row) remember([row]);
    return _recent[media];
  }

  VideoChannelEdition? editionFor(String? media) {
    final slot = entry(media)?.$1;
    return slot == null ? null : _editions[slot];
  }

  int? slot(String key) {
    final index = _editions.indexWhere((edition) => edition.key == key);
    return index < 0 ? null : index;
  }

  String? first(String key) {
    final index = slot(key);
    return index == null ? null : _first[index];
  }
}

/// A straight channel listing using the pinned repository's indexed sort.
class VideoPublicationOrder extends ListBase<Track> {
  VideoPublicationOrder(
    this.publication,
    this.sortOrder, {
    this.durations = const {},
    this.series,
    this.edition,
  });

  final VideoPublicationTracks publication;
  final LibrarySort sortOrder;
  final Map<String, List<int>> durations;
  final VideoSeriesView? series;
  final int? edition;
  final _pages = <int, List<Track>>{};
  static const pageSize = 64;

  static bool supports(LibrarySort sort, {required bool plainTitles}) =>
      sort == LibrarySort.title
      ? plainTitles
      : LibrarySort.videoValues.contains(sort);

  Map<String, Object?> get _query {
    if (series case final view?) {
      return {
        ...view.request('page', edition),
        'sort': sortOrder.name,
        'limit': pageSize,
        if (durations.isNotEmpty) 'durations': durations,
      };
    }
    return {
      'channels': [publication.channel],
      'revision': [publication.revision],
      'view': 'songs',
      'sort': sortOrder.name,
      'search': '',
      'limit': pageSize,
      if (sortOrder == LibrarySort.title) 'video_title': true,
      if (durations.isNotEmpty) 'video_durations': durations,
    };
  }

  Future<bool> prepare() async {
    final result = await compute(_prepare, (
      publication.repository,
      {..._query, 'offset': 0},
    ));
    return _acceptPage(0, result) != null;
  }

  static Map<String, dynamic>? _prepare((String, Map<String, Object?>) input) =>
      NativeCore.instance?.queryMusic(input.$1, input.$2);

  List<Track>? _acceptPage(int offset, Map<String, dynamic>? page) {
    final rows = page?['rows'] as List?;
    if (rows == null || page?['count'] != length) return null;
    if (page?['presentation'] case final List presentation) {
      series?.remember(presentation);
    }
    final window = rows
        .cast<Map<String, dynamic>>()
        .map(Track.fromTelegramMusicRecord)
        .toList(growable: false);
    _pages[offset] = window;
    if (_pages.length > 6) _pages.remove(_pages.keys.first);
    return window;
  }

  @override
  int get length =>
      edition == null ? publication.length : series!._counts[edition!];

  @override
  Track operator [](int index) {
    RangeError.checkValidIndex(index, this);
    final offset = index - index % pageSize;
    final window =
        _pages[offset] ??
        _acceptPage(
          offset,
          _prepare((publication.repository, {..._query, 'offset': offset})),
        );
    if (window == null) {
      throw StateError('The Video publication changed while reading.');
    }
    return window[index - offset];
  }

  Future<Map<String, dynamic>?> capture(Track selected) {
    if (series case final view?) {
      return compute(_prepare, (
        publication.repository,
        {
          ...view.request('capture', edition),
          'sort': sortOrder.name,
          'media': selected.id,
          if (durations.isNotEmpty) 'durations': durations,
        },
      ));
    }
    int? position;
    for (final MapEntry(:key, :value) in _pages.entries) {
      final index = value.indexWhere((track) => track.id == selected.id);
      if (index != -1) {
        position = key + index;
        break;
      }
    }
    return compute(_prepare, (
      publication.repository,
      {
        'operation': 'video_capture_browse',
        'chat': publication.channel,
        'revision': publication.revision,
        'sort': sortOrder.name,
        'media': selected.id,
        'position': ?position,
        if (durations.isNotEmpty) 'durations': durations,
      },
    ));
  }

  @override
  void operator []=(int index, Track value) =>
      throw UnsupportedError('Video publication snapshots are read-only.');

  @override
  set length(int value) =>
      throw UnsupportedError('Video publication snapshots are read-only.');
}
