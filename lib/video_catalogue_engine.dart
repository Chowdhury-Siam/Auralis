part of 'video_catalogue.dart';

typedef CataloguePortableEdits = Map<String, Map<String, dynamic>>;

extension CatalogueWorkerEdits on VideoCatalogueEdits {
  Map<String, Object?> nativePolicy(
    CataloguePortableEdits snapshot, {
    Map<String, ChannelTitle> matches = const {},
    Map<String, AnimeEditions> relations = const {},
  }) {
    final values = <String, Object?>{};
    for (final MapEntry(:key, :value)
        in (snapshot['content'] ?? const <String, dynamic>{}).entries) {
      if (!key.startsWith('video-catalogue-video:') &&
          !key.startsWith('video-catalogue-name:') &&
          !key.startsWith('video-catalogue-merge:') &&
          !key.startsWith('video-catalogue-title:')) {
        continue;
      }
      final bytes = PortableContent.decodeSmall(value, snapshot['contentPart']);
      if (bytes == null) continue;
      try {
        values[key] = jsonDecode(utf8.decode(bytes));
      } on FormatException {
        // Ignore incomplete or damaged optional edits.
      }
    }
    final providerTitles = {
      for (final relation in relations.values)
        for (final title in relation.related)
          if (title.provider == 'AniList') title.id: title,
      for (final title in matches.values)
        if (title.provider == 'AniList') title.id: title,
    };
    return {
      'single_series': mode == VideoChannelMode.singleSeries,
      'sources': metadataSources.name,
      'edits': values,
      'pins': seasonPins(snapshot),
      'matches': matches.map((id, title) => MapEntry(id, title.toJson())),
      'seasons': {
        for (final title in providerTitles.values)
          title.id: ?animeCatalogueParts(title).season,
      },
      'cours': {
        for (final title in providerTitles.values)
          title.id: ?animeCatalogueParts(title).cour,
      },
      'provider_names': {
        for (final title in providerTitles.values)
          title.id: animeCatalogueAliases(title)
              .map(cleanChannelTitle)
              .where((name) => name.isNotEmpty)
              .toSet()
              .toList(),
      },
      'season_bases': {
        for (final title in providerTitles.values)
          if (animeCatalogueParts(title) case (season: final season, cour: final cour, name: _)
              when (season ?? 1) > 1 || cour != null)
            title.id: [
              for (final alias in animeCatalogueAliases(title))
                if (animeTitleParts(alias) case (name: final name, season: final season, cour: final cour)
                    when (season ?? 1) > 1 || cour != null)
                  cleanChannelTitle(name),
            ],
      },
      'relations': {
        for (final MapEntry(:key, :value) in relations.entries)
          key: [
            value.hasPrequel,
            value.stale,
            value.prequels,
            value.sequels,
            value.relationTypes,
            value.related.map((title) => title.toJson()).toList(),
          ],
      },
      'aliases': {
        for (final MapEntry(:key, :value) in matches.entries)
          if (value.provider == 'AniList' &&
              const {'TV', 'TV_SHORT', 'ONA'}.contains(value.format))
            key: [
              cleanChannelTitle(value.title),
              ...animeCatalogueAliases(value).map(cleanChannelTitle),
              if (_aniListShortTitles[value.id] case final short?)
                cleanChannelTitle(short),
            ].where((name) => name.isNotEmpty).toSet().toList(),
      },
    };
  }

  Map<String, int> seasonPins([CataloguePortableEdits? snapshot]) {
    final media = snapshot ?? workerEdits();
    final pins = <String, int>{};
    for (final entry in (media['content'] ?? const <String, dynamic>{}).entries) {
      if (!entry.key.startsWith('videoSeasonPin:')) continue;
      final bytes = PortableContent.decodeSmall(entry.value, media['contentPart']);
      if (bytes == null) continue;
      try {
        if (jsonDecode(utf8.decode(bytes)) case [final String id, final int season]
            when id.startsWith('$channel:') && season >= 1 && season <= 999 &&
                TelegramVideoActivity.isMessage(id) &&
                PortableContent.key('videoSeasonPin', id) == entry.key) {
          pins[id] = season;
          if (pins.length >= 4096) break;
        }
      } on FormatException {
        // An incomplete optional record has no effect on the catalogue.
      }
    }
    return pins;
  }

  CataloguePortableEdits workerEdits() {
    final media = content.settings.portableMedia;
    final headers = <String, dynamic>{};
    final chunks = <String, dynamic>{};
    for (final record
        in (media['content'] ?? const <String, dynamic>{}).entries) {
      if (!record.key.startsWith('video-catalogue-') && !record.key.startsWith('videoSeasonPin:')) continue;
      final header = record.value;
      if (header is! Map ||
          header['digest'] is! String ||
          header['parts'] is! int) {
        continue;
      }
      headers[record.key] = Map<String, dynamic>.from(header);
      final key = '${header['digest']}:0';
      if (media['contentPart']?[key] case final String value) {
        chunks[key] = value;
      }
    }
    return {'content': headers, 'contentPart': chunks};
  }
}

typedef _GroupProjection = ({
  VideoCatalogueGroup group,
  List<String> episodeOrder,
  Map<String, ChannelTitle> editions,
  ChannelTitle? recognized,
});

class VideoCatalogueDelta {
  const VideoCatalogueDelta._(this._changed, this.removed, this._mixed);

  final List<_GroupProjection> _changed;
  final List<String> removed;
  final bool _mixed;
  Iterable<String> get changed => _changed.map((entry) => entry.group.id);
  Iterable<VideoCatalogueGroup> get groups =>
      _changed.map((entry) => entry.group);
  ChannelTitle? get recognizedTitle => _changed.singleOrNull?.recognized;
}

extension CatalogueWorkerProjection on VideoCatalogueIndex {
  void applyWorkerDelta(
    VideoCatalogueDelta delta, {
    Map<String, AnimeEditions> relations = const {},
    Map<String, Track> tracks = const {},
  }) {
    final editions = _workerFamilyByVideo ??= {};
    final reset = _workerMixed != delta._mixed;
    _workerMixed = delta._mixed;
    // Moves can have the same track in an old and a new collection. Remove
    // every old placement before inserting any changed groups.
    for (final id in [...delta.removed, ...delta.changed]) {
      for (final entry
          in _members.remove(id) ?? const <VideoCatalogueEntry>[]) {
        final track = entry.track.id;
        _placed.remove(track);
        _groupIds.remove(track);
        editions.remove(track);
      }
      _groupViews.remove(id);
      _workerEpisodeOrder.remove(id);
      _recognizedTitles.remove(id);
    }
    for (final projected in delta._changed) {
      final sent = projected.group;
      final group = tracks.isEmpty
          ? sent
          : sent._withEntries(
              List.unmodifiable([
                for (final entry in sent.entries)
                  if (tracks[entry.track.id] case final track?)
                    entry._withTrack(track)
                  else
                    entry,
              ]),
            );
      _members[group.id] = group.entries;
      _groupViews[group.id] = group;
      if (projected.recognized case final title?) {
        _recognizedTitles[group.id] = title;
      }
      for (final entry in group.entries) {
        _placed[entry.track.id] = entry;
        _groupIds[entry.track.id] = group.id;
      }
      _workerEpisodeOrder[group.id] = [
        for (final id in projected.episodeOrder) _placed[id]!,
      ];
      editions.addAll(projected.editions);
    }
    _animeRelations.addAll(relations);
    if (reset ||
        delta._changed.isNotEmpty ||
        delta.removed.isNotEmpty ||
        relations.isNotEmpty) {
      _revision++;
    }
  }
}

class _CatalogueMutation {
  const _CatalogueMutation({
    required this.channel,
    required this.upserts,
    required this.removed,
    required this.matches,
    required this.relations,
    this.edits,
  });

  final int channel;
  final List<Track> upserts;
  final Set<String> removed;
  final Map<String, ChannelTitle> matches;
  final Map<String, AnimeEditions> relations;
  final CataloguePortableEdits? edits;
}

typedef CatalogueDisplayOrder = ({
  String sort,
  CatalogueType? filter,
  String query,
  Map<String, ChannelTitle> titles,
  Map<String, double> progress,
});

typedef VideoCatalogueHeader = ({
  bool hasPosters,
  bool mixed,
  bool nativeExplicit,
  bool plainTitles,
  bool plainSingleSeason,
  Map<String, ChannelTitle> matches,
  Map<String, AnimeEditions> relations,
});
typedef _CatalogueRebindRequest = ({VideoPublicationTracks replacement});
typedef _CatalogueWindowRequest = ({CatalogueDisplayOrder order, int offset});
typedef _CataloguePostersRequest = ({
  CatalogueDisplayOrder order,
  CataloguePlayback? playback,
  Map<String, (double, bool)?>? activity,
  int offset,
});

/// Ordered media IDs captured from a single catalogue revision. Resolving this
/// ticket never reorders it using the live catalogue.
typedef VideoCatalogueQueue = ({String selected, List<String> ids, int index});
typedef _CataloguePlaybackRequest = ({String selected});
typedef _CatalogueCaptureRequest = ({
  String selected,
  String repository,
  String? expectedOrder,
});
typedef _CatalogueQueueRequest = ({String media});
typedef _CatalogueMemberRequest = ({String group, int offset, int limit});
typedef _CatalogueReadGroup = ({String id});
typedef _CatalogueMatchEvidenceRequest = ({String evidenceFor});

typedef _CatalogueTitleMatch = ({
  String groupId,
  List<ChannelTitle> candidates,
  bool moviesOnly,
  String? alternateName,
});

/// Owns one authoritative catalogue and serializes its mutations and queries.
/// A channel switch or view disposal terminates the isolate and its requests.
class VideoCatalogueEngine {
  VideoCatalogueEngine(this.channel);

  static const pageSize = 32;

  final int channel;
  final _messages = ReceivePort();
  final _ready = Completer<SendPort?>();
  final _stopped = Completer<void>();
  SendPort? _commands;
  Completer<Object?>? _response;
  Future<void> _tail = Future.value();
  bool _started = false;
  bool _closed = false;
  CataloguePlayback? _postedPlayback;
  (VideoPlaybackData, int, int)? _postedActivity;

  Future<void> _start() async {
    _messages.listen((message) {
      if (message is SendPort) {
        if (_closed) {
          message.send(#closeCatalogue);
        } else {
          _commands = message;
          _ready.complete(message);
        }
      } else if (message case (final response,)) {
        if (!_closed) _response?.complete(response);
      } else if (message == null) {
        _finishClose();
      } else {
        unawaited(close());
      }
    });
    try {
      await Isolate.spawn(
        _runVideoCatalogue,
        (_messages.sendPort, channel),
        onExit: _messages.sendPort,
        onError: _messages.sendPort,
        debugName: 'Auralis video catalogue',
      );
    } catch (_) {
      _finishClose();
    }
  }

  Future<T?> _submit<T>(Object command) {
    if (_closed) return Future.value(null);
    if (!_started) {
      _started = true;
      unawaited(_start());
    }
    final task = _tail.then<T?>((_) async {
      if (await _ready.future == null || _closed) return null;
      final response = _response = Completer<Object?>();
      try {
        _commands!.send(command);
        return (await response.future) as T?;
      } finally {
        _response = null;
      }
    });
    _tail = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return task;
  }

  Future<VideoCatalogueDelta?> update({
    List<Track> upserts = const [],
    Set<String> removed = const {},
    Map<String, ChannelTitle> matches = const {},
    Map<String, AnimeEditions> relations = const {},
    CataloguePortableEdits? edits,
  }) => _submit<VideoCatalogueDelta>(
    _CatalogueMutation(
      channel: channel,
      upserts: upserts,
      removed: removed,
      matches: matches,
      relations: relations,
      edits: edits,
    ),
  );

  Future<bool?> hasSavedCatalogue(
    String path,
    String rules, {
    String? fingerprint,
  }) => _submit<bool>((path: path, rules: rules, fingerprint: fingerprint));

  Future<bool?> saveCatalogue(String path, String rules) =>
      _submit<bool>((path: path, rules: rules, channel: channel));

  Future<VideoCatalogueRestore?> restoreCatalogue(
    String path,
    String rules,
    List<Track> tracks,
    CataloguePortableEdits edits,
  ) => _submit<VideoCatalogueRestore>((
    path: path,
    rules: rules,
    channel: channel,
    tracks: tracks,
    publication: null,
    edits: edits,
    paged: false,
  ));

  Future<VideoCatalogueHeader?> openCatalogue(
    String path,
    String rules,
    List<Track> tracks,
    CataloguePortableEdits edits,
  ) => _submit<VideoCatalogueHeader>((
    path: path,
    rules: rules,
    channel: channel,
    tracks: tracks,
    publication: null,
    edits: edits,
    paged: true,
  ));

  Future<VideoCatalogueHeader?> openPublicationCatalogue(
    String path,
    String rules,
    VideoPublicationTracks publication,
    CataloguePortableEdits edits,
  ) => _submit<VideoCatalogueHeader>((
    path: path,
    rules: rules,
    channel: channel,
    tracks: const <Track>[],
    publication: publication,
    edits: edits,
    paged: true,
  ));

  Future<bool> rebindPublication(VideoPublicationTracks publication) async =>
      await _submit<bool>((replacement: publication)) == true;

  Future<VideoCataloguePosterWindow?> catalogueLabels(int offset) =>
      _submit<VideoCataloguePosterWindow>((labelsAt: offset));

  Future<(int?, List<String>)?> catalogueWindow(
    CatalogueDisplayOrder order,
    int offset,
  ) => _submit<(int?, List<String>)>((order: order, offset: offset));

  /// Reuse an immutable playback snapshot until activity changes to send
  /// only window parameters for later pages.
  Future<VideoCataloguePosterWindow?> posterWindow(
    CatalogueDisplayOrder order,
    CataloguePlayback playback,
    int offset,
  ) {
    final previous = _postedPlayback;
    _postedPlayback = playback;
    _postedActivity = null;
    return _submit<VideoCataloguePosterWindow>((
      order: order,
      playback:
          identical(previous?.progress, playback.progress) &&
              identical(previous?.watched, playback.watched)
          ? null
          : playback,
      activity: null,
      offset: offset,
    ));
  }

  Future<VideoCataloguePosterWindow?> activityWindow(
    CatalogueDisplayOrder order,
    VideoPlaybackData data,
    Map<String, Track> tracks,
    int mediaRevision,
    int offset,
  ) {
    final previous = _postedActivity;
    final revision = data.catalogueRevision;
    _postedActivity = (data, revision, mediaRevision);
    _postedPlayback = null;
    final changed =
        previous != null &&
            identical(previous.$1, data) &&
            previous.$3 == mediaRevision
        ? data.catalogueChangesSince(previous.$2)
        : null;
    return _submit<VideoCataloguePosterWindow>((
      order: order,
      playback: changed == null
          ? (
              progress: data.catalogueProgress(tracks),
              watched: data.catalogueWatched(tracks),
            )
          : null,
      activity: changed == null
          ? null
          : {
              for (final id in changed)
                if (tracks[id] case final track?)
                  id: data.catalogueActivity(id, track),
            },
      offset: offset,
    ));
  }

  Future<VideoCatalogueQueue?> playbackQueue(String selected) =>
      _submit<VideoCatalogueQueue>((selected: selected));

  Future<Map<String, dynamic>?> capturePlaybackQueue(
    String selected,
    String repository, {
    String? expectedOrder,
  }) => _submit<Map<String, dynamic>>((
    selected: selected,
    repository: repository,
    expectedOrder: expectedOrder,
  ));

  Future<String?> collectionIdForMedia(String media) =>
      _submit<String>((findCollection: media));

  Future<Map<String, String>?> collectionIdsForMedia(List<String> ids) =>
      _submit<Map<String, String>>((findCollections: ids));

  Future<VideoCatalogueDelta?> collectionForMedia(String media) =>
      _submit<VideoCatalogueDelta>((media: media));

  Future<List<String>?> memberIds(
    String group, {
    int offset = 0,
    int limit = 128,
  }) => _submit<List<String>>((group: group, offset: offset, limit: limit));

  Future<CatalogueMatchEvidence?> matchEvidence(String group) =>
      _submit<CatalogueMatchEvidence>((evidenceFor: group));

  Future<VideoCatalogueDelta?> collection(String id) =>
      _submit<VideoCatalogueDelta>((id: id));

  Future<VideoCatalogueRestore?> materializeCatalogue() =>
      _submit<VideoCatalogueRestore>(#materializeCatalogue);

  Future<List<String>?> order(CatalogueDisplayOrder request) =>
      _submit<List<String>>(request);

  Future<ChannelTitle?> matchTitle(
    String groupId,
    List<ChannelTitle> candidates, {
    required bool moviesOnly,
    String? alternateName,
  }) => _submit<ChannelTitle>((
    groupId: groupId,
    candidates: candidates,
    moviesOnly: moviesOnly,
    alternateName: alternateName,
  ));

  /// Cancels requests immediately and waits for the worker to release its files.
  Future<void> close() {
    if (!_closed) {
      if (_started) {
        _cancelRequests();
        _commands?.send(#closeCatalogue);
        _commands = null;
      } else {
        _finishClose();
      }
    }
    return _stopped.future;
  }

  void _cancelRequests() {
    _closed = true;
    if (!_ready.isCompleted) _ready.complete(null);
    if (_response case final reply? when !reply.isCompleted) {
      reply.complete(null);
    }
  }

  void _finishClose() {
    _cancelRequests();
    _commands = null;
    _messages.close();
    _stopped.complete();
  }
}

Future<void> _runVideoCatalogue((SendPort, int) args) async {
  final (output, channel) = args;
  final input = ReceivePort();
  output.send(input.sendPort);
  final settings = AppSettings(File('catalogue-worker'));
  VideoCatalogueIndex? state;
  var previous = <String, _GroupProjection>{};
  final observedMatches = <String, ChannelTitle>{};
  _SavedVideoCatalogue? warm;
  VideoCatalogueIndex? warmView;
  Set<String>? deferredGroupIds;
  var liveTitleIds = <String>{};
  var warmSearches = 0;
  final search = _CatalogueSearch();
  final nativeOrder = _NativeCatalogueOrder();

  void rememberRows(VideoCatalogueDelta delta) {
    previous = {
      for (final projection in delta._changed) projection.group.id: projection,
    };
    deferredGroupIds = null;
    liveTitleIds = {
      for (final row in delta._changed)
        if (row.group.pinned == null && row.recognized == null) row.group.id,
    };
  }

  Map<String, _GroupProjection> materializeRows() {
    if (deferredGroupIds != null) {
      try {
        if (warm?.restore() case final restored?) rememberRows(restored.delta);
      } catch (_) {
        // A missing or replaced revision can recover from the source tracks.
      }
    }
    return previous;
  }

  VideoCatalogueIndex rebuild(_SavedVideoCatalogue saved) =>
      VideoCatalogueIndex(
          VideoCatalogueEdits(PortableContent(settings), channel),
        )
        ..addAll(saved.tracks.values)
        ..acceptAnimeMatches(saved.matches, relations: saved.relations);

  VideoCatalogueIndex? currentView() {
    if (state != null) return state;
    if (warmView != null) return warmView;
    if (warm case final saved?) {
      materializeRows();
      if (deferredGroupIds != null) return warmView = rebuild(saved);
      return warmView =
          VideoCatalogueIndex(
            VideoCatalogueEdits(PortableContent(settings), channel),
          )..applyWorkerDelta(
            VideoCatalogueDelta._(
              previous.values.toList(),
              const [],
              saved.mixed,
            ),
            relations: saved.relations,
          );
    }
    return null;
  }

  await for (final command in input) {
    if (command == #closeCatalogue) {
      warm?.close();
      search.clear();
      nativeOrder.close();
      input.close();
      return;
    }
    try {
      if (command is _CheckSavedCatalogue) {
        final core = NativeCore.instance;
        final fingerprint = command.fingerprint;
        if (fingerprint == null) {
          output.send((
            core?.hasCatalogue(command.path, channel, command.rules) ?? false,
          ));
        } else {
          final header = core?.catalogueHeader(
            command.path,
            channel,
            command.rules,
          );
          output.send((header is Map && header['fingerprint'] == fingerprint,));
        }
      } else if (command is _RestoreCatalogue) {
        final saved = state == null && warm == null
            ? _SavedVideoCatalogue.open(command)
            : null;
        if (command.paged) {
          const order = (
            sort: 'title',
            filter: null,
            query: '',
            titles: <String, ChannelTitle>{},
            progress: <String, double>{},
          );
          if (saved == null ||
              (!saved.mixed &&
                  !(saved.nativeExplicit && command.publication != null)) ||
              (command.publication != null && !saved.hasPosters) ||
              saved.window(order, 1, limit: 0) == null) {
            output.send((null,));
            continue;
          }
          settings.portableMedia
            ..clear()
            ..addAll(command.edits);
          warm = saved;
          observedMatches.addAll(saved.matches);
          output.send((
            (
              hasPosters: saved.hasPosters,
              mixed: saved.mixed,
              nativeExplicit: saved.nativeExplicit,
              plainTitles: saved.plainTitles,
              plainSingleSeason: saved.plainSingleSeason,
              matches: saved.matches,
              relations: saved.relations,
            ),
          ));
          continue;
        }
        final cached = saved?.restore();
        if (saved != null && cached != null) {
          settings.portableMedia
            ..clear()
            ..addAll(command.edits);
          warm = saved;
          observedMatches.addAll(cached.matches);
          liveTitleIds = {
            for (final row in cached.delta._changed)
              if (row.group.pinned == null && row.recognized == null)
                row.group.id,
          };
          if (saved.hasQueries) {
            // Flutter owns the display mirror. Keep IDs and evidence here;
            // SQL can serve orders and individual groups without a second one.
            deferredGroupIds = cached.delta.changed.toSet();
          } else {
            rememberRows(cached.delta);
          }
        }
        output.send((cached,));
      } else if (command is _CatalogueRebindRequest) {
        final rebound = warm?.rebind(command.replacement) == true;
        if (rebound) {
          previous.clear();
          deferredGroupIds = null;
          warmView = null;
          liveTitleIds.clear();
          warmSearches = 0;
          search.clear();
          nativeOrder.close();
        }
        output.send((rebound,));
      } else if (command case (labelsAt: final int offset)) {
        const order = (
          sort: 'title',
          filter: null,
          query: '',
          titles: <String, ChannelTitle>{},
          progress: <String, double>{},
        );
        output.send((warm?.posterWindow(order, null, offset),));
      } else if (command is _CatalogueWindowRequest) {
        output.send((warm?.window(command.order, command.offset),));
      } else if (command is _CataloguePostersRequest) {
        output.send((
          warm?.posterWindow(
            command.order,
            command.playback,
            command.offset,
            activity: command.activity,
          ),
        ));
      } else if (command is _CataloguePlaybackRequest) {
        output.send((warm?.playbackQueue(command.selected),));
      } else if (command is _CatalogueCaptureRequest) {
        output.send((
          warm?.capturePlaybackQueue(
            command.selected,
            command.repository,
            expectedOrder: command.expectedOrder,
          ),
        ));
      } else if (command case (findCollection: final String media)) {
        output.send((warm?.groupForMedia(media),));
      } else if (command case (findCollections: final List<String> ids)) {
        output.send((warm?.groupsForMedia(ids),));
      } else if (command is _CatalogueQueueRequest) {
        final saved = warm;
        final id = saved?.groupForMedia(command.media);
        final group = id == null ? null : saved?.projection(id);
        output.send((
          group == null
              ? null
              : VideoCatalogueDelta._([group], const [], saved!.mixed),
        ));
      } else if (command is _CatalogueMemberRequest) {
        output.send((
          warm?.memberIds(command.group, command.offset, command.limit),
        ));
      } else if (command is _CatalogueMatchEvidenceRequest) {
        final id = command.evidenceFor;
        final saved = warm;
        final evidence = saved?.matchEvidence(id);
        final group = evidence == null
            ? saved?.group(id) ?? state?.group(id)
            : null;
        output.send((
          evidence ??
              (group == null ? null : CatalogueMatchEvidence.fromGroup(group)),
        ));
      } else if (command is _CatalogueReadGroup) {
        final saved = warm;
        final group = saved?.projection(command.id);
        output.send((
          group == null
              ? null
              : VideoCatalogueDelta._([group], const [], saved!.mixed),
        ));
      } else if (command == #materializeCatalogue) {
        final saved = warm;
        final restored = saved?.restore();
        if (restored != null) rememberRows(restored.delta);
        output.send((restored,));
      } else if (command is _SaveCatalogue) {
        output.send((
          state != null &&
              _saveVideoProjection(
                command,
                state,
                previous.values,
                observedMatches,
              ),
        ));
      } else if (command is _CatalogueMutation) {
        if (warm case final saved?) {
          if (command.edits == null &&
              command.upserts.isEmpty &&
              command.removed.isEmpty &&
              _hasSameEvidence(command, saved)) {
            output.send((
              VideoCatalogueDelta._(const [], const [], saved.mixed),
            ));
            continue;
          }
          materializeRows();
          // Rebuild recognition state before changing any evidence or edits.
          state = rebuild(saved);
          saved.close();
          warm = null;
          warmView = null;
        }
        search.clear();
        if (command.edits case final edits?) {
          settings.portableMedia
            ..clear()
            ..addAll(edits);
        }
        var index = state ??= VideoCatalogueIndex(
          VideoCatalogueEdits(PortableContent(settings), command.channel),
        );
        if (command.edits != null) index.refreshEdits();
        final replacements = [
          for (final track in command.upserts)
            if (index.entry(track.id) != null) track,
        ];
        if (!index._removePlainEpisodes(command.removed) ||
            !index._replaceCataloguePayloads(replacements)) {
          final tracks = {
            for (final entry in index.entries)
              if (!command.removed.contains(entry.track.id))
                entry.track.id: entry.track,
            for (final track in command.upserts) track.id: track,
          };
          index = index.reconcile(
            tracks.values,
            PreparedVideoCatalogueBatch._parse(command.upserts),
          );
          state = index;
        } else {
          index.addAll(command.upserts);
        }
        index.acceptAnimeMatches(command.matches, relations: command.relations);
        observedMatches.addAll(command.matches);
        final next = <String, _GroupProjection>{};
        final changed = <_GroupProjection>[];
        for (final id in index._members.keys) {
          final group = index.group(id)!;
          final old = previous[id];
          final recognized = index.recognizedTitle(id);
          if (old != null &&
              identical(old.group, group) &&
              identical(old.recognized, recognized)) {
            next[id] = old;
            continue;
          }
          final projection = (
            group: group,
            episodeOrder: [
              for (final entry in index.orderedEpisodes(group)) entry.track.id,
            ],
            recognized: recognized,
            editions: {
              for (final entry in group.entries)
                entry.track.id: ?index.familyEdition(entry.track.id),
            },
          );
          if (old != null && _sameProjection(old, projection)) {
            next[id] = projection;
          } else {
            next[id] = projection;
            changed.add(projection);
          }
        }
        final removed = (deferredGroupIds ?? previous.keys)
            .where((id) => !next.containsKey(id))
            .toList();
        deferredGroupIds = null;
        liveTitleIds.clear();
        previous = next;
        observedMatches.removeWhere(
          (key, _) => !next.containsKey(key) && !index._rawKeys.contains(key),
        );
        nativeOrder.update(changed, removed);
        output.send((VideoCatalogueDelta._(changed, removed, index.mixed),));
      } else if (command is CatalogueDisplayOrder) {
        output.send((
          Timeline.timeSync('VideoCatalogue.workerOrder', () {
            if (warm case final saved?
                when !command.query.contains('\u0000') &&
                    !command.titles.keys.any(liveTitleIds.contains)) {
              // One-off queries avoid building an in-memory index. Repeated
              // filename searches can use the existing delayed native index.
              if (command.query.isNotEmpty && ++warmSearches >= 3) {
                final indexed = nativeOrder.select(
                  previous,
                  command,
                  deferredCount: deferredGroupIds?.length,
                  prepareGroups: materializeRows,
                );
                if (indexed != null) return indexed;
              }
              final selected = saved.select(command);
              if (selected != null) return selected;
            }
            final view = currentView();
            if (view == null) return null;
            return nativeOrder.select(previous, command) ??
                _workerCatalogueOrder(view, command, search);
          }),
        ));
      } else if (command is _CatalogueTitleMatch) {
        final group =
            previous[command.groupId]?.group ??
            warm?.group(command.groupId) ??
            (deferredGroupIds?.contains(command.groupId) == true
                ? currentView()?.group(command.groupId)
                : state?.group(command.groupId));
        output.send((
          group == null
              ? null
              : matchVideoCatalogueTitle(
                  group,
                  command.candidates,
                  moviesOnly: command.moviesOnly,
                  alternateName: command.alternateName,
                ),
        ));
      }
    } catch (_) {
      // Do not expose media filenames or user metadata to diagnostics.
      output.send((null,));
      if (command is _CatalogueMutation) {
        warm?.close();
        search.clear();
        nativeOrder.close();
        input.close();
        return;
      }
    }
  }
}

bool _sameCatalogueTitle(ChannelTitle title, ChannelTitle? saved) =>
    saved != null &&
    (identical(title, saved) ||
        jsonEncode(title.toJson()) == jsonEncode(saved.toJson()));

bool sameCatalogueRelation(AnimeEditions next, AnimeEditions? old) {
  if (identical(old, next)) return true;
  if (old == null ||
      old.hasPrequel != next.hasPrequel ||
      old.stale != next.stale ||
      old.related.length != next.related.length ||
      jsonEncode([old.prequels, old.sequels, old.relationTypes]) !=
          jsonEncode([next.prequels, next.sequels, next.relationTypes])) {
    return false;
  }
  for (var i = 0; i < next.related.length; i++) {
    if (!_sameCatalogueTitle(next.related[i], old.related[i])) return false;
  }
  return true;
}

bool _hasSameEvidence(
  _CatalogueMutation command,
  _SavedVideoCatalogue cached,
) =>
    command.matches.entries.every(
      (update) => _sameCatalogueTitle(update.value, cached.matches[update.key]),
    ) &&
    command.relations.entries.every(
      (update) =>
          sameCatalogueRelation(update.value, cached.relations[update.key]),
    );

extension on VideoCatalogueIndex {
  // Removing a non-anchor explicit episode cannot change the collection's
  // classification if another regular episode remains and the old placement
  // had no redirect, recognized family, or candidate evidence.
  bool _removePlainEpisodes(Set<String> removed) {
    if (removed.isEmpty) return true;
    final groups = <String>{};
    for (final id in removed) {
      final parsed = _prepared[id];
      if (parsed == null) continue;
      final entry = parsed.entry;
      final key = entry.autoKey;
      if (parsed.previousKey != null ||
          parsed.namedExtra != null ||
          parsed.candidates.isNotEmpty ||
          !_regularEpisode(entry) ||
          _names[key]?.track.id == id ||
          _groupIds[id] != key ||
          _families.containsKey(key) ||
          _animeRoutes[key] != null ||
          edits.assignment(id) != null ||
          edits.redirect(key) != null) {
        return false;
      }
      groups.add(key);
    }
    for (final key in groups) {
      if (!_members[key]!.any(
        (entry) =>
            !removed.contains(entry.track.id) &&
            entry.autoKey == key &&
            _regularEpisode(entry),
      )) {
        return false;
      }
    }
    for (final id in removed) {
      _entries.remove(id);
      _prepared.remove(id);
      _groupIds.remove(id);
      _placed.remove(id);
    }
    for (final key in groups) {
      _members[key]!.removeWhere((entry) => removed.contains(entry.track.id));
      _groupViews.remove(key);
    }
    if (groups.isNotEmpty) {
      _revision++;
      _automatic = null;
    }
    return true;
  }

  // File references, artwork, dates and runtimes can change without
  // changing the recognition evidence or automatic collection placement.
  bool _replaceCataloguePayloads(List<Track> tracks) {
    for (final track in tracks) {
      final old = _entries[track.id]?.track;
      if (old == null ||
          old.title != track.title ||
          old.originalFilename != track.originalFilename ||
          old.videoCaption != track.videoCaption ||
          old.source != track.source ||
          old.duration != track.duration) {
        return false;
      }
    }
    final touched = <String, Map<String, VideoCatalogueEntry>>{};
    for (final track in tracks) {
      final id = track.id;
      final raw = _entries[id]!;
      final parsed = _prepared[id]!;
      final replacement = raw._withTrack(track);
      _entries[id] = replacement;
      final candidates = [
        for (final candidate in parsed.candidates)
          (
            entry: candidate.entry._withTrack(track),
            explicit: candidate.explicit,
          ),
      ];
      _prepared[id] = (
        entry: replacement,
        candidates: candidates,
        previousKey: parsed.previousKey,
        namedExtra: parsed.namedExtra,
      );
      if (_numberedCandidates.containsKey(id)) {
        _numberedCandidates[id] = candidates;
      }
      if (_names[raw.autoKey]?.track.id == id) {
        _names[raw.autoKey] = _names[raw.autoKey]!._withTrack(track);
      }
      final placed = _placed[id]!._withTrack(track);
      _placed[id] = placed;
      touched.putIfAbsent(_groupIds[id]!, () => {})[id] = placed;
    }
    for (final update in touched.entries) {
      final members = _members[update.key]!;
      for (var i = 0; i < members.length; i++) {
        if (update.value[members[i].track.id] case final changed?) {
          members[i] = changed;
        }
      }
      _groupViews.remove(update.key);
    }
    if (touched.isNotEmpty) _revision++;
    return true;
  }
}

bool _sameProjection(_GroupProjection a, _GroupProjection b) {
  final left = a.group, right = b.group;
  if (!identical(a.recognized, b.recognized) ||
      a.editions.length != b.editions.length ||
      a.editions.entries.any((e) => !identical(e.value, b.editions[e.key]))) {
    return false;
  }
  if (identical(left, right)) return true;
  if (left.name != right.name ||
      left.type != right.type ||
      left.year != right.year ||
      left.sourceName != right.sourceName ||
      left.sourceType != right.sourceType ||
      left.sourceYear != right.sourceYear ||
      left.manualName != right.manualName ||
      left.pinnedSourceId != right.pinnedSourceId ||
      jsonEncode(left.pinned?.toJson()) != jsonEncode(right.pinned?.toJson()) ||
      left.entries.length != right.entries.length) {
    return false;
  }
  for (var i = 0; i < left.entries.length; i++) {
    final a = left.entries[i], b = right.entries[i];
    if (!identical(a.track, b.track) ||
        a.name != b.name ||
        a.autoKey != b.autoKey ||
        a.type != b.type ||
        a.strong != b.strong ||
        a.year != b.year ||
        a.season != b.season ||
        a.part != b.part ||
        a.episode != b.episode ||
        a.edition != b.edition) {
      return false;
    }
  }
  return true;
}

Map<String, Object?> _catalogueQueryRow(
  _GroupProjection projection, {
  ChannelTitle? displayTitle,
  List<String>? rawSearch,
}) {
  final group = projection.group;
  final title = group.pinned ?? projection.recognized ?? displayTitle;
  var newest = 0;
  int? oldest;
  for (final entry in group.entries) {
    final date = entry.track.date;
    newest = max(newest, date);
    oldest = min(oldest ?? date, date);
  }
  final caption =
      '${group.name} ${group.query} ${title?.title ?? ''} ${title?.year ?? ''}'
          .toLowerCase();
  final fragments = [
    caption,
    for (final entry in group.entries)
      rawSearch != null ? entry._searchable() : entry.searchable,
  ];
  if (rawSearch != null) {
    rawSearch.add(
      fragments.any((text) => text.contains('\u0000'))
          ? ''
          : fragments.join('\u0000'),
    );
  }
  return {
    'name': stripVideoListNumber(group.manualName ?? title?.title ?? group.name)
        .toLowerCase(),
    if (rawSearch == null) 'search': fragments,
    'kind':
        (title == null
                ? group.type
                : CatalogueType.fromTitle(title, group.type))
            .index,
    'newest': newest,
    'oldest': oldest,
    'year': title?.year ?? group.year,
    'rating': title?.rating,
    'members': group.entries.length,
  };
}

/// Applies only changed catalogue projections. The worker serializes all native
/// calls and retains the previous Dart ordering path if the native index fails.
class _NativeCatalogueOrder {
  NativeLibraryIndex? _index;
  Timer? _pending;
  bool _attempted = false;
  final _slots = <String, int>{};
  final _keys = <String?>[];
  final _free = <int>[];
  Map<String, ChannelTitle> _titles = const {};

  int _slot(String id) => _slots.putIfAbsent(id, () {
    if (_free.isNotEmpty) {
      final slot = _free.removeLast();
      _keys[slot] = id;
      return slot;
    }
    _keys.add(id);
    return _keys.length - 1;
  });

  Map<String, Object?> _row(_GroupProjection projection) {
    final group = projection.group;
    final row = _catalogueQueryRow(projection, displayTitle: _titles[group.id]);
    return {
      'slot': _slot(group.id),
      'id': group.id,
      'name': row['name'],
      'search': row['search'],
      'kind': row['kind'],
      'date': row['newest'],
      'oldest': row['oldest'],
      'year': row['year'],
      'rating': row['rating'],
      'members': [for (final entry in group.entries) entry.track.id],
    };
  }

  void update(List<_GroupProjection> changed, List<String> removed) {
    // A search scheduled before a catalogue delta must index a fresh view.
    _pending?.cancel();
    _pending = null;
    final index = _index;
    if (index == null) return;
    try {
      final retired = <int>[];
      for (final id in removed) {
        final slot = _slots.remove(id);
        if (slot == null) continue;
        retired.add(slot);
        _keys[slot] = null;
        _free.add(slot);
      }
      final rows = [
        for (final projection in changed)
          if (projection.group.id != uncategorizedVideos) _row(projection),
      ];
      if ((retired.isNotEmpty || rows.isNotEmpty) &&
          !index.apply(remove: retired, upsert: rows)) {
        close();
      }
    } catch (_) {
      close();
    }
  }

  List<String>? select(
    Map<String, _GroupProjection> groups,
    CatalogueDisplayOrder request, {
    int? deferredCount,
    Map<String, _GroupProjection> Function()? prepareGroups,
  }) {
    if (!_attempted && _pending == null) {
      final core = NativeCore.instance;
      if (core == null || (deferredCount ?? groups.length) < 32) return null;
      _pending = Timer(const Duration(milliseconds: 160), () {
        _pending = null;
        _attempted = true;
        final ready = prepareGroups?.call() ?? groups;
        if (ready.isEmpty) return;
        _index = core.openLibrary();
        _titles = request.titles;
        update(ready.values.toList(), const []);
      });
    }
    final index = _index;
    if (index == null) return null;
    try {
      if (!identical(request.titles, _titles)) {
        final old = _titles;
        _titles = request.titles;
        final updates = [
          for (final id in {...old.keys, ..._titles.keys})
            if (!identical(old[id], _titles[id]) && id != uncategorizedVideos)
              if (groups[id] case final projection?
                  when projection.group.pinned == null &&
                      projection.recognized == null)
                _row(projection),
        ];
        if (updates.isNotEmpty && !index.apply(upsert: updates)) {
          close();
          return null;
        }
      }
      final result = index.select(
        request.sort,
        request.query,
        _slots.length,
        kind: request.filter?.index,
        progress: switch (request.sort) {
          'progress' || 'unwatched' => request.progress,
          _ => const {},
        },
      );
      return result == null ? null : [for (final slot in result) _keys[slot]!];
    } catch (_) {
      close();
      return null;
    }
  }

  void close() {
    _pending?.cancel();
    _pending = null;
    _index?.close();
    _index = null;
    _slots.clear();
    _keys.clear();
    _free.clear();
    _titles = const {};
  }
}

/// Caches entry search text in the worker for repeated queries on a large
/// catalogue. Editable titles, type filters and presentation sorting stay live.
class _CatalogueSearch {
  NativeSearchIndex? _index;
  List<String> _groups = const [];
  Timer? _preparation;
  bool _prepared = false;

  Set<String>? matching(VideoCatalogueIndex state, String query) {
    final rowCount =
        state._placed.length -
        (state._members[uncategorizedVideos]?.length ?? 0);
    if (query.isEmpty || rowCount < 2048) return null;
    final core = NativeCore.instance;
    if (core == null) return null;
    if (!_prepared) {
      _preparation ??= Timer(const Duration(milliseconds: 200), () {
        _preparation = null;
        _prepared = true;
        final groups = <String>[];
        try {
          final index = core.searchIndex(rowCount, () sync* {
            for (final group in state.groups) {
              for (final entry in group.entries) {
                groups.add(group.id);
                yield entry.searchable;
              }
            }
          }());
          if (index == null) return;
          _index = index;
          _groups = groups;
        } catch (_) {
          // The collection remains searchable through the Dart worker.
        }
      });
    }
    return _index?.withMatches(
      query,
      (matches) => {for (final index in matches) _groups[index]},
    );
  }

  void clear() {
    _preparation?.cancel();
    _preparation = null;
    _index?.close();
    _index = null;
    _groups = const [];
    _prepared = false;
  }
}

List<String> _workerCatalogueOrder(
  VideoCatalogueIndex index,
  CatalogueDisplayOrder request,
  _CatalogueSearch search,
) {
  final query = request.query;
  final matches = request.filter == null ? search.matching(index, query) : null;
  final rows = <(String, String, num?)>[];
  for (final group in index.groups) {
    final title =
        group.pinned ??
        index.recognizedTitle(group.id) ??
        request.titles[group.id];
    final type = title == null
        ? group.type
        : CatalogueType.fromTitle(title, group.type);
    if (request.filter != null && request.filter != type) continue;
    if (query.isNotEmpty &&
        !'${group.name} ${group.query} ${title?.title ?? ''} ${title?.year ?? ''}'
            .toLowerCase()
            .contains(query) &&
        !(matches?.contains(group.id) ??
            group.entries.any((entry) => entry.searchable.contains(query)))) {
      continue;
    }
    final name = stripVideoListNumber(
      group.manualName ?? title?.title ?? group.name,
    ).toLowerCase();
    final score = switch (request.sort) {
      'newest' => group.entries.fold<int>(
        0,
        (value, entry) => max(value, entry.track.date),
      ),
      'oldest' => group.entries.fold<int?>(
        null,
        (value, entry) => min(value ?? entry.track.date, entry.track.date),
      ),
      'year' || 'earliestYear' => title?.year ?? group.year,
      'rating' => title?.rating,
      'largest' => group.entries.length,
      'progress' || 'unwatched' =>
        group.entries.fold<double>(
              0,
              (value, entry) => value + (request.progress[entry.track.id] ?? 0),
            ) /
            group.entries.length,
      _ => null,
    };
    rows.add((group.id, name, score));
  }
  final ascending = const {
    'oldest',
    'earliestYear',
    'unwatched',
  }.contains(request.sort);
  rows.sort((a, b) {
    final l = a.$3, r = b.$3;
    final score = l == null || r == null
        ? (l == null ? 1 : 0).compareTo(r == null ? 1 : 0)
        : ascending
        ? l.compareTo(r)
        : r.compareTo(l);
    if (score != 0) return score;
    final name = a.$2.compareTo(b.$2);
    if (name == 0) return a.$1.compareTo(b.$1);
    return request.sort == 'reverseTitle' ? -name : name;
  });
  return [for (final row in rows) row.$1];
}
