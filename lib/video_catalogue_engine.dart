part of 'video_catalogue.dart';

typedef CataloguePortableEdits = Map<String, Map<String, dynamic>>;

extension CatalogueWorkerEdits on VideoCatalogueEdits {
  CataloguePortableEdits workerEdits() {
    final media = content.settings.portableMedia;
    final headers = <String, dynamic>{};
    final chunks = <String, dynamic>{};
    for (final record
        in (media['content'] ?? const <String, dynamic>{}).entries) {
      if (!record.key.startsWith('video-catalogue-')) continue;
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

  final int channel;
  final _messages = ReceivePort();
  final _ready = Completer<SendPort?>();
  Isolate? _isolate;
  SendPort? _commands;
  Completer<Object?>? _response;
  Future<void> _tail = Future.value();
  bool _started = false;
  bool _closed = false;

  Future<void> _start() async {
    _messages.listen((message) {
      if (message is SendPort && !_ready.isCompleted) {
        _commands = message;
        _ready.complete(message);
      } else if (message case (final response,)) {
        _response?.complete(response);
      } else {
        close();
      }
    });
    try {
      final worker = await Isolate.spawn(
        _runVideoCatalogue,
        _messages.sendPort,
        onExit: _messages.sendPort,
        onError: _messages.sendPort,
        debugName: 'Auralis video catalogue',
      );
      if (_closed) {
        worker.kill(priority: Isolate.immediate);
      } else {
        _isolate = worker;
      }
    } catch (_) {
      close();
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

  void close() {
    if (_closed) return;
    _closed = true;
    if (!_ready.isCompleted) _ready.complete(null);
    if (_response case final reply? when !reply.isCompleted) {
      reply.complete(null);
    }
    _messages.close();
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _commands = null;
  }
}

Future<void> _runVideoCatalogue(SendPort output) async {
  final input = ReceivePort();
  output.send(input.sendPort);
  final settings = AppSettings(File('catalogue-worker'));
  VideoCatalogueIndex? state;
  var previous = <String, _GroupProjection>{};
  await for (final command in input) {
    try {
      if (command is _CatalogueMutation) {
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
        if (command.removed.isNotEmpty ||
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
                if (index.familyEdition(entry.track.id) case final title?)
                  entry.track.id: title,
            },
          );
          if (old != null && _sameProjection(old, projection)) {
            next[id] = projection;
          } else {
            next[id] = projection;
            changed.add(projection);
          }
        }
        final removed = previous.keys
            .where((id) => !next.containsKey(id))
            .toList();
        previous = next;
        output.send((VideoCatalogueDelta._(changed, removed, index.mixed),));
      } else if (command is CatalogueDisplayOrder) {
        output.send((
          Timeline.timeSync(
            'VideoCatalogue.workerOrder',
            () => _workerCatalogueOrder(state!, command),
          ),
        ));
      } else if (command is _CatalogueTitleMatch) {
        final group = state?.group(command.groupId);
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
        input.close();
        return;
      }
    }
  }
}

extension on VideoCatalogueIndex {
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

List<String> _workerCatalogueOrder(
  VideoCatalogueIndex index,
  CatalogueDisplayOrder request,
) {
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
    final query = request.query;
    if (query.isNotEmpty &&
        !'${group.name} ${group.query} ${title?.title ?? ''} ${title?.year ?? ''}'
            .toLowerCase()
            .contains(query) &&
        !group.entries.any((entry) => entry.searchable.contains(query))) {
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
