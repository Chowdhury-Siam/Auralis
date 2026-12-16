part of 'video_catalogue.dart';

typedef VideoCatalogueRestore = ({
  VideoCatalogueDelta delta,
  Map<String, ChannelTitle> matches,
  Map<String, AnimeEditions> relations,
});

typedef _CheckSavedCatalogue = ({
  String path,
  String rules,
  String? fingerprint,
});
typedef _SaveCatalogue = ({String path, String rules, int channel});
typedef _RestoreCatalogue = ({
  String path,
  String rules,
  int channel,
  List<Track> tracks,
  VideoPublicationTracks? publication,
  CataloguePortableEdits edits,
  bool paged,
});

/// A stable cache discriminator. Provider credentials stay in the platform
/// vault. The credential revision and provider selection invalidate old data.
String videoCatalogueRules(
  CataloguePortableEdits edits, {
  required MetadataSources sources,
  required int providerRevision,
  required bool providerConfigured,
  required bool providersAvailable,
}) => sha256
    .convert(
      utf8.encode(
        jsonEncode([
          'catalogue-projection-2',
          sources.name,
          providerRevision,
          providerConfigured,
          providersAvailable,
          for (final section in (edits.keys.toList()..sort()))
            [
              section,
              for (final key in (edits[section]!.keys.toList()..sort()))
                [key, edits[section]![key]],
            ],
        ]),
      ),
    )
    .toString();

String videoCataloguePlaybackOrder(Iterable<Track> tracks) {
  final digest = _CatalogueDigest();
  final chunks = sha256.startChunkedConversion(digest);
  for (final track in tracks) {
    chunks.add(utf8.encode(jsonEncode(track.id)));
  }
  chunks.close();
  return digest.value.toString();
}

class _CatalogueDigest implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

String _catalogueFingerprint(Iterable<Track> tracks) {
  final digest = _CatalogueDigest();
  final chunks = sha256.startChunkedConversion(digest);
  final batch = StringBuffer();
  for (final track in tracks) {
    batch.write(
      jsonEncode([
        track.id,
        track.title,
        track.source,
        track.originalFilename,
        track.videoCaption,
        track.date,
        track.duration.inMilliseconds,
      ]),
    );
    if (batch.length >= 32 * 1024) {
      chunks.add(utf8.encode(batch.toString()));
      batch.clear();
    }
  }
  if (batch.isNotEmpty) chunks.add(utf8.encode(batch.toString()));
  chunks.close();
  return digest.value.toString();
}

typedef CataloguePlayback = ({
  Map<String, double> progress,
  List<String> watched,
});

typedef VideoCataloguePoster = ({
  String id,
  String name,
  CatalogueType type,
  int? year,
  ChannelTitle? pinned,
  String? manualName,
  ChannelTitle? recognized,
  Track? thumbnail,
  int episodes,
  int total,
  int watched,
  double fraction,
});

typedef VideoCataloguePosterWindow = (int?, List<VideoCataloguePoster>);

class _CatalogueProjectionWire {
  // A title can label hundreds of members and be shared between groups,
  // recognized editions, explicit edits and relationship records.
  final _titles = <(String, String), int>{};
  final _titleInstances = Map<ChannelTitle, int>.identity();
  final titles = <Map<String, Object?>>[];

  int? _title(ChannelTitle? title) {
    if (title == null) return null;
    return _titleInstances.putIfAbsent(title, () {
      final record = title.toJson();
      return _titles.putIfAbsent((title.key, jsonEncode(record)), () {
        titles.add(record);
        return titles.length - 1;
      });
    });
  }

  Map<String, Object?> group(
    _GroupProjection projection, {
    required List<String>? rawSearch,
    required bool posters,
  }) {
    final group = projection.group;
    final uncategorized = group.id == uncategorizedVideos;
    if (uncategorized) rawSearch?.add('');
    final query = uncategorized
        ? null
        : _catalogueQueryRow(projection, rawSearch: rawSearch);
    return {
      'id': group.id,
      'name': group.name,
      'kind': group.type.index,
      if (query != null &&
          (rawSearch != null
              ? rawSearch.last.isNotEmpty
              : !(query['search'] as List<String>).any(
                  (text) => text.contains('\u0000'),
                )))
        'query': query,
      if (posters)
        'poster': [
          group.name,
          group.type.index,
          group.year,
          _title(group.pinned),
          group.manualName,
          _title(projection.recognized),
          group.thumbnailTrack?.id,
          group.entries.where((entry) => entry.episode != null).length,
        ],
      'data': [
        group.id,
        group.name,
        group.type.index,
        group.year,
        _title(group.pinned),
        group.manualName,
        group.pinnedSourceId,
        group.sourceName,
        group.sourceType.index,
        group.sourceYear,
        _title(projection.recognized),
        [
          for (final member in group.entries)
            [
              member.track.id,
              member.name,
              member.autoKey,
              member.type.index,
              member.strong,
              member.year,
              member.season,
              member.episode,
              member.part,
              member.edition,
              _title(projection.editions[member.track.id]),
            ],
        ],
        projection.episodeOrder,
        [
          for (final member in group.entries)
            if (member.edition != null || member.section == 'Films')
              [
                member.track.id,
                member.section,
                projection.editions[member.track.id]?.key,
                member.numberedFilm?.key,
              ],
        ],
      ],
    };
  }

  Object evidence(
    VideoCatalogueIndex index,
    Map<String, ChannelTitle> observed,
  ) => {
    'mixed': index.mixed,
    ...{
      for (final MapEntry(:key, :value) in index.edits.nativePolicy(index.edits.workerEdits()).entries)
        if (key == 'edits' || key == 'pins') key: value,
    },
    'matches': {
      for (final MapEntry(:key, :value) in observed.entries) key: _title(value),
      for (final MapEntry(:key, :value) in index.animeMatches.entries)
        key: _title(value),
    },
    'relations': {
      for (final MapEntry(:key, :value) in index.animeRelations.entries)
        key: [
          value.hasPrequel,
          value.stale,
          value.prequels,
          value.sequels,
          value.relationTypes,
          value.related.map(_title).toList(),
        ],
    },
    'titles': titles,
  };
}

bool _saveVideoProjection(
  _SaveCatalogue command,
  VideoCatalogueIndex index,
  Iterable<_GroupProjection> groups,
  Map<String, ChannelTitle> observed,
) {
  final core = NativeCore.instance;
  if (core == null) return false;
  final codec = _CatalogueProjectionWire();
  final rawSearch = core.supportsCatalogueSaveV2 ? <String>[] : null;
  final posters = core.supportsCatalogueBrowse;
  final rows = [
    for (final group in groups)
      codec.group(group, rawSearch: rawSearch, posters: posters),
  ];
  final payload = {
    'rules': command.rules,
    'fingerprint': _catalogueFingerprint(
      index._entries.values.map((item) => item.track),
    ),
    'groups': rows,
    'evidence': codec.evidence(index, observed),
  };
  final search = rawSearch == null
      ? null
      : utf8.encode(rawSearch.join('\u0000\u0000'));
  if (core.saveCatalogue(
    command.path,
    command.channel,
    payload,
    search: search,
  )) {
    return true;
  }
  if (posters) {
    for (final row in rows) {
      row.remove('poster');
    }
    if (core.saveCatalogue(
      command.path,
      command.channel,
      payload,
      search: search,
    )) {
      return true;
    }
  }
  // The search projection may outgrow the cache budget for a large channel.
  // Keep the Phase 4 projection available when its smaller payload fits.
  for (final row in rows) {
    row.remove('query');
  }
  return core.saveCatalogue(command.path, command.channel, payload);
}

class _SavedVideoCatalogue {
  _SavedVideoCatalogue(this.source, this.core, Map<String, dynamic> header)
    : revision = header['revision'] as String,
      total = header['groups'] as int,
      _raw = header['evidence'] as Map<String, dynamic>,
      tracks = source.publication ?? {for (final track in source.tracks) track.id: track};

  final _RestoreCatalogue source;
  final NativeCore core;
  final String revision;
  final int total;
  Map<String, Track> tracks;
  final Map<String, dynamic> _raw;

  VideoPublicationTracks? get _publication =>
      tracks is VideoPublicationTracks ? tracks as VideoPublicationTracks : null;

  bool rebind(VideoPublicationTracks next) {
    final current = _publication;
    if (current == null ||
        current.repository != next.repository ||
        current.channel != next.channel ||
        current.fingerprint != next.fingerprint ||
        current.length != next.length ||
        next.revision < current.revision) {
      return false;
    }
    tracks = next;
    return true;
  }

  late final _titles = [
    for (final row in _raw['titles'] as List)
      ChannelTitle.fromJson(row as Map<String, dynamic>),
  ];
  ChannelTitle? _title(Object? index) =>
      index == null ? null : _titles[index as int];

  late final matches = (_raw['matches'] as Map<String, dynamic>).map(
    (id, entry) => MapEntry(id, _title(entry)!),
  );
  late final relations = (_raw['relations'] as Map<String, dynamic>).map((
    id,
    item,
  ) {
    final value = item as List;
    return MapEntry(
      id,
      AnimeEditions(
        hasPrequel: value[0] as bool,
        stale: value[1] as bool,
        prequels: (value[2] as List).cast<String>(),
        sequels: (value[3] as List).cast<String>(),
        relationTypes: (value[4] as Map?)?.cast<String, String>(),
        related: (value[5] as List).map((id) => _title(id)!).toList(),
      ),
    );
  });
  bool get mixed => _raw['mixed'] as bool;
  bool get nativeExplicit => _raw['nativeExplicit'] == true;
  bool get plainTitles => _raw['plainTitles'] == true;
  bool get plainSingleSeason => _raw['plainSingleSeason'] == true;

  static _SavedVideoCatalogue? open(_RestoreCatalogue source) {
    final core = NativeCore.instance;
    final header = core?.catalogueHeader(
      source.path,
      source.channel,
      source.rules,
    );
    if (core == null ||
        header is! Map<String, dynamic> ||
        header['fingerprint'] !=
            (source.publication?.fingerprint ?? _catalogueFingerprint(source.tracks))) {
      return null;
    }
    return _SavedVideoCatalogue(source, core, header);
  }

  bool get hasQueries =>
      core.selectCatalogue(
        source.path,
        source.channel,
        revision,
        sort: 'title',
        text: '',
        limit: 0,
      ) !=
      null;

  List<String>? select(CatalogueDisplayOrder order) => core.selectCatalogue(
    source.path,
    source.channel,
    revision,
    sort: order.sort,
    text: order.query,
    kind: order.filter?.index,
  );

  (int?, List<String>)? window(
    CatalogueDisplayOrder order,
    int offset, {
    int limit = VideoCatalogueEngine.pageSize,
  }) => core.catalogueWindow(
    source.path,
    source.channel,
    revision,
    sort: order.sort,
    text: order.query,
    kind: order.filter?.index,
    offset: offset,
    limit: limit,
  );

  NativeCatalogueReader? _reader;
  bool _readerTried = false;
  final _progress = <String, double>{};
  final _watched = <String>{};

  void close() => _reader?.close();

  late final hasPosters =
      core.supportsCatalogueBrowse &&
      posterWindow(
            (
              sort: 'title',
              filter: null,
              query: '',
              titles: const {},
              progress: const {},
            ),
            null,
            1,
            limit: 0,
          ) !=
          null;

  VideoCataloguePosterWindow? posterWindow(
    CatalogueDisplayOrder order,
    CataloguePlayback? updated,
    int offset, {
    int limit = VideoCatalogueEngine.pageSize,
    Map<String, (double, bool)?>? activity,
  }) {
    final request = <String, Object?>{
      'sort': order.sort,
      'kind': order.filter?.index,
      'text': order.query,
      'offset': offset,
      'limit': limit,
    };
    List<dynamic>? rows;
    if (!_readerTried) {
      _readerTried = true;
      _reader = core.openCatalogueReader(source.path, source.channel, revision);
    }
    final delta = <String, Object?>{};
    if (updated != null) {
      final watched = updated.watched.toSet();
      if (_reader != null) {
        for (final MapEntry(key: id, :value) in updated.progress.entries) {
          final seen = watched.contains(id);
          if (value != _progress[id] || seen != _watched.contains(id)) {
            delta[id] = [value, seen ? 1 : 0];
          }
        }
        for (final id in watched) {
          if (!updated.progress.containsKey(id) &&
              (_progress.containsKey(id) || !_watched.contains(id))) {
            delta[id] = [0, 1];
          }
        }
        for (final id in _progress.keys.followedBy(_watched)) {
          if (!updated.progress.containsKey(id) && !watched.contains(id)) {
            delta[id] = null;
          }
        }
      }
      _progress
        ..clear()
        ..addAll(updated.progress);
      _watched
        ..clear()
        ..addAll(watched);
    }
    if (activity != null) {
      for (final MapEntry(:key, :value) in activity.entries) {
        if (value == null) {
          _progress.remove(key);
          _watched.remove(key);
          if (_reader != null) delta[key] = null;
        } else {
          _progress[key] = value.$1;
          if (value.$2) {
            _watched.add(key);
          } else {
            _watched.remove(key);
          }
          if (_reader != null) delta[key] = [value.$1, value.$2 ? 1 : 0];
        }
      }
    }
    if (_reader case final reader?) {
      if (delta.isNotEmpty) request['activity'] = delta;
      rows = reader.page(request);
      if (rows == null) {
        reader.close();
        _reader = null;
      }
    }
    if (rows == null) {
      request.remove('activity');
      rows = core.catalogueBrowse(source.path, source.channel, revision, {
        ...request,
        if (_progress.isNotEmpty) 'progress': _progress,
        if (_watched.isNotEmpty) 'watched': _watched.toList(),
      }) as List?;
    }
    if (rows == null) return null;
    final posters = (rows[1] as List).cast<List<dynamic>>();
    final media = _publication?.groupTracks(
      posters.map((row) => (row[4] as List)[6]).whereType<String>().toSet(),
    ) ?? tracks;
    return (
      rows[0] as int?,
      [for (final row in posters) _decodePoster(row, media)],
    );
  }

  VideoCataloguePoster _decodePoster(
    List<dynamic> row,
    Map<String, Track> media,
  ) {
    final data = row[4] as List;
    return (
      id: row[0] as String,
      name: data[0] as String,
      type: CatalogueType.values[data[1] as int],
      year: data[2] as int?,
      pinned: _title(data[3]),
      manualName: data[4] as String?,
      recognized: _title(data[5]),
      thumbnail: media[data[6]],
      episodes: data[7] as int,
      total: row[1] as int,
      watched: row[2] as int,
      fraction: (row[3] as num).toDouble(),
    );
  }

  CatalogueMatchEvidence? matchEvidence(String group) {
    final row = core.catalogueMatchEvidence(
      source.path,
      source.channel,
      revision,
      group,
    );
    if (row == null || row[0] != group) return null;
    final type = CatalogueType.values[row[2] as int];
    final single = row[4] == 1 ? tracks[row[5]] : null;
    if (row[4] == 1 && single == null) return null;
    return CatalogueMatchEvidence(
      id: group,
      sourceName: row[1] as String,
      sourceType: type,
      sourceYear: row[3] as int?,
      singleDuration: single?.duration,
      hasEpisodes: type == CatalogueType.series || row[6] == 1,
      explicitlyFilm: row[7] == 1,
      hasRegularMembers: row[8] == 1,
      maxEpisode: row[9] as int?,
    );
  }

  VideoCatalogueQueue? playbackQueue(String media) {
    final result = core.cataloguePlaybackQueue(
      source.path,
      source.channel,
      revision,
      media,
    );
    if (result == null) return null;
    final index = result[0] as int;
    final ids = (result[1] as List).cast<String>();
    if (index < 0 || index >= ids.length || ids[index] != media) return null;
    return (selected: media, ids: List.unmodifiable(ids), index: index);
  }

  Map<String, dynamic>? capturePlaybackQueue(
    String media,
    String repository, {
    String? expectedOrder,
  }) {
    final publication = _publication;
    if (publication != null && publication.repository != repository) return null;
    return core.captureCataloguePlaybackQueue(
      source.path,
      source.channel,
      revision,
      media,
      repository,
      publicationRevision: publication?.revision,
      expectedOrder: expectedOrder,
    );
  }

  String? groupForMedia(String media) => core.catalogueBrowse(
    source.path,
    source.channel,
    revision,
    {'media': media},
    members: true,
  ) as String?;

  Map<String, String>? groupsForMedia(List<String> ids) =>
      (core.catalogueBrowse(
        source.path,
        source.channel,
        revision,
        {'media_ids': ids},
        members: true,
      ) as Map?)?.cast<String, String>();

  List<String>? memberIds(String group, int offset, int limit) =>
      (core.catalogueBrowse(source.path, source.channel, revision, {
        'group': group,
        'offset': offset,
        'limit': limit,
      }, members: true) as List?)?.cast<String>();

  VideoCatalogueGroup? group(String id) => projection(id)?.group;

  _GroupProjection? projection(String id) {
    try {
      final row = core.catalogueGroup(
        source.path,
        source.channel,
        revision,
        id,
      );
      return row == null ? null : _decodeGroup(row);
    } catch (_) {
      return null;
    }
  }

  _GroupProjection? _decodeGroup(
    List<dynamic> data, [
    Map<String, Track>? loaded,
  ]) {
    final stored = (data[11] as List).cast<List<dynamic>>();
    final lookup =
        loaded ??
        _publication?.groupTracks(stored.map((row) => row[0] as String)) ??
        tracks;
    final editions = <String, ChannelTitle>{};
    final members = <VideoCatalogueEntry>[];
    final ids = <String>{};
    for (final row in stored) {
      final id = row[0] as String;
      final track = lookup[id];
      if (track == null || !ids.add(id)) return null;
      members.add(
        VideoCatalogueEntry(
          track: track,
          name: row[1] as String?,
          autoKey: row[2] as String,
          type: CatalogueType.values[row[3] as int],
          strong: row[4] as bool,
          year: row[5] as int?,
          season: row[6] as int?,
          episode: row[7] as int?,
          part: row[8] as int?,
          edition: row[9] as String?,
        ),
      );
      if (_title(row[10]) case final edition?) editions[id] = edition;
    }
    final order = (data[12] as List).cast<String>();
    if (order.length != ids.length ||
        !ids.containsAll(order) ||
        order.toSet().length != order.length) {
      return null;
    }
    return (
      group: VideoCatalogueGroup(
        data[0] as String,
        data[1] as String,
        List.unmodifiable(members),
        CatalogueType.values[data[2] as int],
        data[3] as int?,
        _title(data[4]),
        manualName: data[5] as String?,
        pinnedSourceId: data[6] as String?,
        sourceName: data[7] as String,
        sourceType: CatalogueType.values[data[8] as int],
        sourceYear: data[9] as int?,
      ),
      episodeOrder: order,
      editions: editions,
      recognized: _title(data[10]),
    );
  }

  VideoCatalogueRestore? restore() {
    final lookup = _publication == null
        ? tracks
        : {for (final track in tracks.values) track.id: track};
    final seen = <String>{};
    final seenGroups = <String>{};
    final rows = <_GroupProjection>[];
    while (rows.length < total) {
      final page = core.cataloguePage(
        source.path,
        source.channel,
        revision,
        rows.length,
      );
      if (page == null || page.isEmpty || rows.length + page.length > total) {
        return null;
      }
      for (final data in page.cast<List<dynamic>>()) {
        final row = _decodeGroup(data, lookup);
        if (row == null ||
            !seenGroups.add(row.group.id) ||
            row.group.entries.any((member) => !seen.add(member.track.id))) {
          return null;
        }
        rows.add(row);
      }
    }
    if (seen.length != tracks.length) {
      return null;
    }
    return (
      delta: VideoCatalogueDelta._(rows, const [], mixed),
      matches: matches,
      relations: relations,
    );
  }
}
