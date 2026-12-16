part of 'telegram_video_view.dart';

enum _CatalogueSort {
  title('Title (A–Z)'),
  reverseTitle('Title (Z–A)'),
  newest('Recently added'),
  oldest('Oldest added'),
  year('Release year (newest)'),
  earliestYear('Release year (oldest)'),
  rating('Highest rated'),
  largest('Most videos'),
  progress('Most watched'),
  unwatched('Unwatched first');

  const _CatalogueSort(this.label);
  final String label;
}

enum _CollectionAction { metadata, rename, merge, split, resetMetadata, video }

typedef _CatalogueEdition = ({
  VideoChannelEdition edition,
  List<VideoCatalogueEntry> entries,
});

final _catalogueAliasSeparator = RegExp(
  r'\s+(?:[/|]|aka)\s+',
  caseSensitive: false,
);
final _posterIndices = Expando<Map<String, int>>();

bool _editStoredVideoCollection(
  (String, int, Map<String, Object?>) input,
) {
  final (path, channel, request) = input;
  final core = NativeCore.instance;
  final header = core?.catalogueHeader(path, channel, request['old_rules'] as String);
  final revision = header is Map ? header['revision'] : null;
  return revision is String &&
      core?.editCatalogueCollectionMetadata(path, channel, revision, request) == true;
}

extension _MixedVideoLibrary on _TelegramVideoViewState {
  VideoChannelMode _catalogueModeFor(String channel) {
    final results = _library;
    if (results?.channel.id.toString() == channel) {
      return results!.catalogue.mode;
    }
    final id = int.tryParse(channel);
    return id == null
        ? VideoChannelMode.automatic
        : VideoCatalogueEdits(PortableContent(widget.music.settings), id).mode;
  }

  void _catalogueSettingsChanged() {
    final results = _library;
    if (results != null && results.engine != null) {
      _scheduleWorkerEdits(results);
      return;
    }
    if (mounted && results != null && results.catalogue.refreshEdits()) {
      if (results.metadataSources != results.catalogue.edits.metadataSources) {
        unawaited(_browseChannel(results.channel));
        return;
      }
      results.catalogueDetails.clear();
      results.catalogueEditions.clear();
      _resetCatalogueArtwork(results);
      _reloadActiveCatalogue(results);
      _episodeChanges.value++;
    }
  }

  void _scheduleWorkerEdits(_VideoResults results) {
    if (!_isCurrentCatalogue(results) ||
        results.engine == null ||
        results.workerEditsRevision ==
            widget.music.settings.catalogueEditsRevision) {
      return;
    }
    unawaited(results.writeCatalogue(() => _updateWorkerEdits(results)));
  }

  Future<void> _updateWorkerEdits(
    _VideoResults results, {
    bool manual = false,
  }) async {
    if (!_isCurrentCatalogue(results)) return;
    final revision = widget.music.settings.catalogueEditsRevision;
    if (results.workerEditsRevision == revision) return;
    if (results.pagedCatalogue?.nativeExplicit == true &&
        results.videos is VideoPublicationTracks) {
      final page = results.cataloguePage;
      final anchor = page == null || page == uncategorizedVideos
          ? null
          : results.catalogueEditionAnchors[page] ??
                results.catalogue.group(page)?.entries.firstOrNull?.track.id;
      await _browseChannel(results.channel, catalogueAnchor: anchor);
      return;
    }
    if (!await _materializePagedCatalogue(results) ||
        !_isCurrentCatalogue(results)) {
      return;
    }
    final engine = results.engine;
    if (engine == null || results.workerEditsRevision == revision) return;
    final edits = results.catalogue.edits;
    edits.takeChangedKinds();
    if (results.metadataSources != edits.metadataSources) {
      unawaited(_browseChannel(results.channel));
      return;
    }
    final delta = await engine.update(edits: edits.workerEdits());
    if (!_isCurrentCatalogue(results)) return;
    if (delta == null) {
      if (!await _recoverCatalogue(results) && manual) {
        throw StateError('Could not update catalogue.');
      }
      return;
    }
    _updateBrowse(() {
      results.workerEditsRevision = revision;
      _applyCatalogueDelta(results, delta);
      _resetCatalogueArtwork(results);
    });
    _episodeChanges.value++;
    _reloadActiveCatalogue(results);
  }

  void _reloadActiveCatalogue(_VideoResults results) {
    _scheduleCatalogueSave(results);
    _cacheLibraryHomeArtwork(results);
    final page = results.cataloguePage;
    if (page != null &&
        results.pagedCatalogue != null &&
        results.catalogue.group(page) == null) {
      unawaited(_loadPagedCollection(results, page));
    }
    if (_tab != 2 ||
        _libraryCollection != 0 ||
        _showingPlayer ||
        !results.mixed ||
        page == null ||
        page == uncategorizedVideos) {
      return;
    }
    if (results.catalogue.group(page) case final group?) {
      unawaited(_loadCatalogueDetails(results, group));
    }
  }

  Future<void> _saveCatalogue(
    _VideoResults results,
    VoidCallback edit, {
    (String, String)? metadataEdit,
    String? resetPin,
  }) async {
    if (!mounted || !identical(results, _library)) return;
    try {
      final nativeEdits =
          results.pagedCatalogue?.nativeExplicit == true &&
          results.videos is VideoPublicationTracks;
      final savedEdit = metadataEdit != null &&
          results.pagedCatalogue?.hasPosters == true &&
          results.videos is VideoPublicationTracks &&
          results.engine != null;
      if (!nativeEdits && !savedEdit &&
          (!await _materializePagedCatalogue(results) ||
              !_isCurrentCatalogue(results))) {
        return;
      }
      if (results.engine != null) {
        await results.writeCatalogue(() async {
          if (!_isCurrentCatalogue(results)) return;
          final before = savedEdit ? results.catalogue.edits.workerEdits() : null;
          edit();
          if (before == null ||
              !await _editPagedCatalogueMetadata(
                results, metadataEdit!, before, resetPin: resetPin,
              )) {
            await _updateWorkerEdits(results, manual: true);
          }
        });
      } else {
        _updateBrowse(() {
          edit();
          results.catalogue.refreshEdits();
          results.catalogueEditions.clear();
          results.catalogueDetails.clear();
          _resetCatalogueArtwork(results);
        });
      }
      _episodeChanges.value++;
      if (_isCurrentCatalogue(results)) _reloadActiveCatalogue(results);
      await widget.music.settings.save();
    } catch (_) {
      if (mounted) _notice('Could not save the collection changes.');
    }
  }

  Future<bool> _editPagedCatalogueMetadata(
    _VideoResults results,
    (String, String) metadataEdit,
    CataloguePortableEdits before, {
    String? resetPin,
  }) async {
    final disk = _telegram.libraryIndex;
    final paged = results.pagedCatalogue;
    final publication = results.videos;
    if (disk == null || paged?.hasPosters != true ||
        publication is! VideoPublicationTracks) {
      return false;
    }
    final edit = results.catalogue.edits;
    final (group, kind) = metadataEdit;
    final name = kind == 'name' ? edit.label(group) : null;
    final title = kind == 'title' ? edit.title(resetPin ?? group) : null;
    final reset = kind == 'title' && title == null;
    if (!reset && name == null &&
        (title == null || !results.metadataSources.allows(title))) {
      return false;
    }
    final after = edit.workerEdits();
    final oldContent = before['content'] ?? const {};
    final newContent = after['content'] ?? const {};
    final key = PortableContent.key(
      'video-catalogue-$kind',
      '${results.channel.id}:${resetPin ?? group}',
    );
    // A remaining pin could belong to an alias of this collection. Let the
    // full catalogue reconcile those competing pins.
    if (reset && newContent.keys.any((key) => key.startsWith('video-catalogue-title:'))) {
      return false;
    }
    for (final other in {...oldContent.keys, ...newContent.keys}) {
      if (other != key &&
          jsonEncode(oldContent[other]) != jsonEncode(newContent[other])) {
        return false;
      }
    }
    final oldRules = _catalogueRules(results, before);
    final rules = _catalogueRules(results, after);
    final revision = widget.music.settings.catalogueEditsRevision;
    final renamed = await compute(_editStoredVideoCollection, (
      disk.catalogueDatabase, results.channel.id,
      {
        'group': group,
        'old_rules': oldRules,
        'rules': rules,
        'fingerprint': publication.fingerprint,
        'name': ?name,
        'title': ?title?.toJson(),
        if (reset) 'reset': true,
        if (reset && resetPin != null) 'reset_pin': resetPin,
      },
    ));
    if (!_isCurrentCatalogue(results)) return true;
    if (!renamed ||
        !identical(publication, results.videos) ||
        !identical(paged, results.pagedCatalogue) ||
        revision != widget.music.settings.catalogueEditsRevision) {
      return false;
    }
    await _browseChannel(
      results.channel,
      catalogueAnchor: results.catalogue.group(group)?.entries.firstOrNull?.track.id,
    );
    return true;
  }

  Widget _channelOrganization(_VideoResults results) => IconButton(
    key: const ValueKey('video-channel-organization'),
    tooltip: 'Channel organization',
    icon: const Icon(Icons.view_cozy_outlined),
    onPressed: () =>
        unawaited(_chooseChannel(results.channel, configureOnly: true)),
  );

  void _openCataloguePage(_VideoResults results, String? id) {
    if (!identical(results, _library)) return;
    _finishCatalogueScroll(results);
    FocusManager.instance.primaryFocus?.unfocus();
    _catalogueSearchController.clear();
    _updateBrowse(() {
      results.cataloguePage = id;
      results.catalogueSearchOpen = false;
      results.catalogueSelection = null;
    });
    if (id != null && results.pagedCatalogue != null) {
      unawaited(_loadPagedCollection(results, id));
      return;
    }
    final group = id == null ? null : results.catalogue.group(id);
    if (group != null && id != uncategorizedVideos) {
      unawaited(_loadCatalogueDetails(results, group));
    }
  }

  Future<void> _loadPagedCollection(_VideoResults results, String id) async {
    final saved = results.pagedCatalogue;
    if (saved == null || saved.opening == id) return;
    saved.opening = id;
    final delta = await results.engine?.collection(id);
    if (!_isCurrentCatalogue(results) ||
        !identical(saved, results.pagedCatalogue) ||
        saved.opening != id) {
      return;
    }
    if (results.cataloguePage != id) {
      saved.opening = null;
      return;
    }
    if (delta == null && id != uncategorizedVideos) {
      final hydrated = await _materializePagedCatalogue(results);
      if (!_isCurrentCatalogue(results)) return;
      saved.opening = null;
      if (hydrated) _reloadActiveCatalogue(results);
      _updateBrowse(() {});
      return;
    }
    saved.opening = null;
    if (delta == null) {
      _updateBrowse(() {});
      return;
    }
    _updateBrowse(() {
      results.catalogue = VideoCatalogueIndex(results.catalogue.edits)
        ..applyWorkerDelta(
          delta,
          relations: saved.relations,
          tracks: results.videos,
        );
      results.catalogueOptions.clear();
      results.catalogueDetails.clear();
      results.catalogueEditions.clear();
    });
    if (results.catalogue.group(id) case final group?
        when id != uncategorizedVideos) {
      unawaited(_loadCatalogueDetails(results, group));
    }
  }

  ChannelTitle? _catalogueTitle(
    _VideoResults results,
    VideoCatalogueGroup group,
  ) =>
      group.pinned ??
      results.catalogue.recognizedTitle(group.id) ??
      results.pagedCatalogue?.poster(group.id)?.recognized ??
      results.pagedCatalogue?.posters[group.id]?.$2 ??
      results.catalogueTitles[group.id];

  void _updateCatalogueGroups(_VideoResults results, VoidCallback update) {
    final page = results.cataloguePage;
    final anchor = page == null || page == uncategorizedVideos
        ? null
        : results.catalogueEditionAnchors[page] ??
              results.catalogue.group(page)?.entries.first.track.id;
    update();
    final destination = anchor == null
        ? null
        : results.catalogue.groupId(anchor);
    if (anchor != null &&
        (destination != null && destination != page ||
            results.catalogue.group(page!) == null)) {
      results.cataloguePage = destination;
      final edition = results.catalogueEditionAnchors.remove(page);
      if (destination != null) {
        results.catalogueEditionAnchors[destination] = edition ?? anchor;
      }
    }
  }

  String _catalogueName(
    _VideoResults results,
    VideoCatalogueGroup group,
    ChannelTitle? title,
  ) => stripVideoListNumber(group.manualName ?? title?.title ?? group.name);

  Future<ChannelTitle?> _cataloguePreview(
    _VideoResults results,
    CatalogueMatchEvidence group, {
    VideoCatalogueGroup? loaded,
  }) {
    final key = (false, group.id);
    final saved =
        results.catalogue.recognizedTitle(group.id) ??
        results.pagedCatalogue?.poster(group.id)?.recognized ??
        results.pagedCatalogue?.posters[group.id]?.$2 ??
        results.catalogueTitles[group.id];
    if (results.catalogueRetryQueues.values.any(
          (queue) => queue.containsKey(key),
        ) ||
        (results.catalogueRetryAttempts[key] ?? 0) >= 5) {
      return Future.value(saved);
    }
    if (saved != null && !results.catalogueRetryAttempts.containsKey(key)) {
      return Future.value(saved);
    }
    final repository = widget.channelMetadata;
    if (repository == null ||
        group.sourceName == 'Collection' ||
        group.id.startsWith('custom-')) {
      return Future.value(null);
    }
    final revision = repository.tmdbChanges.value;
    return results.cataloguePreviews.putIfAbsent(group.id, () async {
      bool active() =>
          mounted &&
          identical(results, _library) &&
          widget.channelMetadata == repository &&
          repository.tmdbChanges.value == revision;
      final (selected, failed) = await _matchCatalogueTitle(
        repository,
        group,
        sources: results.metadataSources,
        active: active,
        loaded: loaded,
      );
      final cover = selected?.cover?.trim();
      if (active() && cover != null && cover.isNotEmpty) {
        unawaited(
          repository.rememberCatalogueCover(
            _catalogueMatchKey(group, results.metadataSources),
            cover,
          ),
        );
      }
      if (active() &&
          selected != null &&
          (saved?.key != selected.key ||
              saved?.cover != selected.cover ||
              saved?.banner != selected.banner)) {
        results.catalogueTitleUpdates[group.id] = selected;
        _publishCatalogueTitles(results);
      }
      if (active()) {
        if (failed) {
          results.cataloguePreviews.remove(group.id);
          _retryCatalogueMetadata(results, repository, group.id);
        } else {
          results.catalogueRetryAttempts.remove(key);
        }
      }
      return selected ?? saved;
    });
  }

  void _finishCatalogueScroll(_VideoResults results) {
    results.catalogueScrollIdle?.cancel();
    results.catalogueScrollIdle = null;
    results.catalogueScrolling = false;
    _publishCatalogueTitles(results);
  }

  void _catalogueScrollChanged(
    _VideoResults results,
    ScrollNotification notification,
  ) {
    if (notification is ScrollStartNotification) {
      results.catalogueScrollIdle?.cancel();
      results.catalogueScrollIdle = null;
      results.catalogueScrolling = true;
    } else if (notification is ScrollEndNotification) {
      // A Windows wheel tick starts and ends a scroll synchronously. Keep
      // the grid stable across successive ticks as well as during drags.
      results.catalogueScrollIdle?.cancel();
      results.catalogueScrollIdle = Timer(
        const Duration(milliseconds: 140),
        () => _finishCatalogueScroll(results),
      );
    }
  }

  Future<bool> _publishNativeProviderTitles(_VideoResults results) async {
    final disk = _telegram.libraryIndex;
    final previous = results.pagedCatalogue;
    if (disk == null ||
        previous?.nativeExplicit != true ||
        results.videos is! VideoPublicationTracks) {
      return false;
    }
    final edits = results.catalogue.edits;
    final records = edits.workerEdits();
    final revision = widget.music.settings.catalogueEditsRevision;
    final rules = _catalogueRules(results, records);
    final updates = Map<String, ChannelTitle>.of(results.catalogueTitleUpdates);
    final targets = {...results.catalogueTitles, ...updates};
    final relationUpdates = Map<String, AnimeEditions>.of(
      results.catalogueRelationUpdates,
    );
    final relations = {...?previous?.relations, ...relationUpdates};
    final mode = edits.mode;
    final publication = await disk.buildVideoCatalogue(
      results.channel.id,
      rules,
      forceMixed: mode == VideoChannelMode.mixedMedia,
      policy: edits.nativePolicy(
        records,
        matches: targets,
        relations: relations,
      ),
    );
    bool active() =>
        _isCurrentCatalogue(results) &&
        identical(disk, _telegram.libraryIndex) &&
        identical(previous, results.pagedCatalogue) &&
        revision == widget.music.settings.catalogueEditsRevision &&
        rules == _catalogueRules(results, records);
    if (!active()) return true;
    if (publication == null) return false;
    final replacement = VideoCatalogueEngine(results.channel.id);
    final header = await replacement.openPublicationCatalogue(
      disk.catalogueDatabase,
      rules,
      publication,
      records,
    );
    if (!active() || header == null) {
      replacement.close();
      return !active();
    }
    final priorEngine = results.engine;
    _updateBrowse(() {
      for (final MapEntry(:key, :value) in updates.entries) {
        if (identical(results.catalogueTitleUpdates[key], value)) {
          results.catalogueTitleUpdates.remove(key);
        }
      }
      for (final MapEntry(:key, :value) in relationUpdates.entries) {
        if (identical(results.catalogueRelationUpdates[key], value)) {
          results.catalogueRelationUpdates.remove(key);
        }
      }
      results.engine = replacement;
      results.videos = publication;
      results.latest = publication.latest;
      results.nativeSeries = null;
      results.nativeEditionOrder = null;
      results.pagedCatalogue = _PagedVideoCatalogue(
        header.relations,
        hasPosters: header.hasPosters,
        nativeExplicit: header.nativeExplicit,
        mixed: header.mixed,
        plainTitles: header.plainTitles,
        plainSingleSeason: header.plainSingleSeason,
      );
      results.catalogue = VideoCatalogueIndex(edits);
      results.catalogueTitles
        ..clear()
        ..addAll(header.matches);
      results.catalogueMetadataRevision++;
      results.catalogueMediaRevision++;
      results.catalogueDetailsRevision++;
      results.catalogueDetails.clear();
      results.catalogueEditions.clear();
      results.catalogueOptions.clear();
      results.catalogueArtworkCount = null;
      _videoCounts[results.channel.id] = publication.length;
    });
    priorEngine?.close();
    _prepareSingleSeries(results);
    _episodeChanges.value++;
    _reloadActiveCatalogue(results);
    return true;
  }

  void _publishCatalogueTitles(_VideoResults results) {
    bool updatesReady() =>
        results.catalogueTitleUpdates.isNotEmpty ||
        (!results.loading && results.catalogueRelationUpdates.isNotEmpty);
    if (results.catalogueScrolling ||
        results.catalogueUpdateScheduled ||
        !updatesReady()) {
      return;
    }
    results.catalogueUpdateScheduled = true;
    if (results.engine != null) {
      results.cataloguePublishTimer = Timer(
        const Duration(milliseconds: 140),
        () {
          results.cataloguePublishTimer = null;
          unawaited(
            results.writeCatalogue(() async {
              try {
                if (!_isCurrentCatalogue(results) ||
                    results.catalogueScrolling ||
                    !updatesReady()) {
                  return;
                }
                if (await _publishNativeProviderTitles(results)) return;
                if (!await _materializePagedCatalogue(results) ||
                    !_isCurrentCatalogue(results)) {
                  return;
                }
                final titles = Map<String, ChannelTitle>.of(
                  results.catalogueTitleUpdates,
                );
                results.catalogueTitleUpdates.clear();
                final loading = results.loading;
                final relations = loading
                    ? const <String, AnimeEditions>{}
                    : Map<String, AnimeEditions>.of(
                        results.catalogueRelationUpdates,
                      );
                if (!loading) results.catalogueRelationUpdates.clear();
                final delta = loading
                    ? null
                    : await results.engine?.update(
                        matches: titles,
                        relations: relations,
                      );
                if (!_isCurrentCatalogue(results)) return;
                if (!loading && delta == null) {
                  final pendingTitles = results.catalogueTitleUpdates;
                  for (final entry in titles.entries) {
                    pendingTitles.putIfAbsent(entry.key, () => entry.value);
                  }
                  final pendingRelations = results.catalogueRelationUpdates;
                  for (final entry in relations.entries) {
                    pendingRelations.putIfAbsent(entry.key, () => entry.value);
                  }
                  if (!await _recoverCatalogue(results)) {
                    results.catalogueTitleUpdates.clear();
                    results.catalogueRelationUpdates.clear();
                    if (_isCurrentCatalogue(results)) {
                      _updateBrowse(() => results.failed = true);
                    }
                  }
                  return;
                }
                _updateBrowse(() {
                  results.catalogueMetadataRevision++;
                  results.catalogueTitles.addAll(titles);
                  if (delta != null) {
                    _applyCatalogueDelta(results, delta, relations: relations);
                    _queueFamilyArtwork(results, relations);
                  }
                });
                _episodeChanges.value++;
                _reloadActiveCatalogue(results);
              } finally {
                results.catalogueUpdateScheduled = false;
                if (_isCurrentCatalogue(results)) {
                  _publishCatalogueTitles(results);
                }
              }
            }),
          );
        },
      );
      return;
    }
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      results.catalogueUpdateScheduled = false;
      if (results.engine != null && _isCurrentCatalogue(results)) {
        _publishCatalogueTitles(results);
        return;
      }
      if (!mounted ||
          !identical(results, _library) ||
          results.catalogueScrolling ||
          !updatesReady()) {
        return;
      }
      _updateBrowse(() {
        results.catalogueMetadataRevision++;
        for (final update in results.catalogueTitleUpdates.entries) {
          results.catalogueTitles[update.key] = update.value;
        }
        if (!results.loading) {
          _updateCatalogueGroups(results, () {
            results.catalogue.acceptAnimeMatches(
              results.catalogueTitleUpdates,
              relations: results.catalogueRelationUpdates,
            );
          });
          _queueFamilyArtwork(results, results.catalogueRelationUpdates);
          results.catalogueRelationUpdates.clear();
        }
        results.catalogueTitleUpdates.clear();
      });
      _episodeChanges.value++;
      _reloadActiveCatalogue(results);
    });
    binding.ensureVisualUpdate();
  }

  void _queueFamilyArtwork(
    _VideoResults results,
    Map<String, AnimeEditions> relations,
  ) {
    for (final title in results.catalogue.familyEditions) {
      if (results.catalogueFamilyArtwork.add(title.id)) {
        results.catalogueArtworkQueue['anime-edition:${title.id}'] = (
          title,
          null,
        );
      }
      if (!results.catalogueRelationSeen.contains(title.id) &&
          !relations.containsKey(title.id)) {
        _enqueueCatalogueRelation(results, title);
      }
    }
  }

  MetadataKind _catalogueKind(CatalogueMatchEvidence group) =>
      switch (group.sourceType) {
        CatalogueType.anime => MetadataKind.anime,
        CatalogueType.film => MetadataKind.movie,
        CatalogueType.documentary => MetadataKind.tvAndFilm,
        CatalogueType.other
            when (group.singleDuration ?? Duration.zero) >=
                const Duration(minutes: 50) =>
          MetadataKind.movie,
        _ => MetadataKind.any,
      };

  String _catalogueMatchKey(
    CatalogueMatchEvidence group,
    MetadataSources sources,
  ) =>
      '${sources == MetadataSources.all ? '' : '${sources.name}:'}${_catalogueKind(group).name}:${group.query}';

  Future<String?>? _historyCatalogueCover(
    VideoSource source, {
    required bool cachedOnly,
  }) {
    final repository = widget.channelMetadata;
    final track = source.telegram;
    final channel = int.tryParse(source.channelId ?? '');
    if (repository == null || track == null || channel == null) return null;

    final library = _library;
    final index =
        library?.channel.id == channel &&
            library?.catalogue.entry(track.id) != null
        ? library!.catalogue
        : (VideoCatalogueIndex(
            VideoCatalogueEdits(
              PortableContent(widget.music.settings),
              channel,
            ),
          )..add(track));
    if (index.mode == VideoChannelMode.singleSeries) return null;
    final id = index.groupId(track.id);
    if (id == null || id == uncategorizedVideos) return null;
    final group = index.group(id);
    if (group == null || group.name == 'Collection') return null;
    if (group.pinned case final pinned?) return Future.value(pinned.cover);
    if (!index.mixed && !group.entries.any((entry) => entry.strong)) {
      return null;
    }

    final sources = index.edits.metadataSources;
    final evidence = CatalogueMatchEvidence.fromGroup(group);
    final key = _catalogueMatchKey(evidence, sources);
    if (cachedOnly) return repository.cachedVideoCover(key, catalogue: true);
    if (_historyCovers[key] case final pending?) return pending;
    if (_historyCovers.length >= 128) {
      _historyCovers.remove(_historyCovers.keys.first);
    }
    final revision = repository.tmdbChanges.value;
    return _historyCovers[key] = () async {
      final saved = await repository.cachedCatalogueCover(key);
      if (saved != null) return saved;
      bool active() =>
          mounted &&
          widget.channelMetadata == repository &&
          repository.tmdbChanges.value == revision;
      if (!active()) return null;
      final (title, _) = await _matchCatalogueTitle(
        repository,
        evidence,
        sources: sources,
        active: active,
        loaded: group,
      );
      final cover = title?.cover?.trim();
      if (!active() || cover == null || cover.isEmpty) return null;
      await repository.rememberCatalogueCover(key, cover);
      return cover;
    }();
  }

  Future<(ChannelTitle?, bool)> _matchCatalogueTitle(
    ChannelMetadataRepository repository,
    CatalogueMatchEvidence group, {
    required MetadataSources sources,
    required bool Function() active,
    VideoCatalogueGroup? loaded,
  }) async {
    final kind = _catalogueKind(group);
    var failed = false;
    Future<ChannelTitle?> match(
      String query,
      MetadataKind source, {
      bool moviesOnly = false,
      String? alternateName,
    }) async {
      try {
        final rows = await repository.catalogueSearch(query, kind: source);
        if (!active()) return null;
        final library = _library;
        final engine = library?.engine;
        if (engine != null &&
            library != null &&
            loaded != null &&
            identical(library.catalogue.group(group.id), loaded)) {
          return await engine.matchTitle(
            group.id,
            rows.where(sources.allows).toList(),
            moviesOnly: moviesOnly,
            alternateName: alternateName,
          );
        }
        return matchVideoCatalogueEvidence(
          group,
          rows.where(sources.allows),
          moviesOnly: moviesOnly,
          alternateName: alternateName,
        );
      } on TmdbTokenRequired {
        return null;
      } on TmdbTokenRejected {
        return null;
      } catch (_) {
        failed = true;
        return null;
      }
    }

    Future<ChannelTitle?> matchAnime({bool moviesOnly = false}) async {
      final releaseAlias = catalogueReleaseAlias(group.sourceName);
      final title = await match(
        releaseAlias ?? group.sourceName,
        MetadataKind.anime,
        moviesOnly: moviesOnly,
        alternateName: releaseAlias,
      );
      if (title != null || !active()) return title;
      final alternates = group.sourceName
          .split(_catalogueAliasSeparator)
          .map((name) => name.trim())
          .where((name) => name.isNotEmpty && name != group.sourceName)
          .toSet()
          .take(3);
      for (final alternate in alternates) {
        if (!active()) break;
        final result = await match(
          alternate,
          MetadataKind.anime,
          moviesOnly: moviesOnly,
          alternateName: alternate,
        );
        if (result != null) return result;
      }
      return null;
    }

    final animeFirst =
        sources == MetadataSources.aniList ||
        sources == MetadataSources.all && kind != MetadataKind.tvAndFilm;
    var title = animeFirst
        ? await matchAnime(moviesOnly: kind == MetadataKind.movie)
        : await match(group.query, sources.restrict(kind));
    if (sources == MetadataSources.all &&
        animeFirst &&
        active() &&
        title?.cover?.trim().isNotEmpty != true) {
      final alternative = await match(
        group.query,
        kind == MetadataKind.movie || title?.isMovie == true
            ? MetadataKind.movie
            : MetadataKind.tvAndFilm,
      );
      if (title == null) {
        title = alternative;
      } else if (alternative?.cover?.trim().isNotEmpty == true) {
        title = ChannelTitle.fromJson({
          ...title.toJson(),
          'cover': alternative!.cover,
          'banner': title.banner ?? alternative.banner,
        });
      }
    }

    return (title, failed);
  }

  void _resetCatalogueArtwork(_VideoResults results) {
    results.cataloguePending.clear();
    results.catalogueArtworkPending.clear();
    results.catalogueArtworkAttempted.clear();
    results.catalogueFamilyArtwork.clear();
    results.catalogueArtworkQueue.clear();
    results.catalogueTitleUpdates.clear();
    results.catalogueRelationUpdates.clear();
    results.catalogueRelationQueue.clear();
    results.cataloguePriorityRelations.clear();
    final known = results.catalogue.animeRelations;
    results.catalogueRelationSeen.addAll(
      known.entries
          .where((entry) => !entry.value.stale)
          .map((entry) => entry.key),
    );
    results.clearCatalogueRetries();
    for (final related in known.values) {
      for (final title in related.related) {
        if (AnimeEditions.follows(related.relationTypes?[title.id]) ||
            related.prequels.contains(title.id) ||
            related.sequels.contains(title.id)) {
          _enqueueCatalogueRelation(results, title);
        }
      }
    }
    results.catalogueArtworkCount = null;
    results.catalogueMetadataRevision++;
    results.catalogueDetailsRevision++;
  }

  void _queueCataloguePreview(_VideoResults results, String id) {
    if (!mounted ||
        !identical(results, _library) ||
        results.catalogueArtworkAttempted.contains(id)) {
      return;
    }
    results.cataloguePending.add(id);
    _startCatalogueArtwork(results);
  }

  void _queueCatalogueArtwork(_VideoResults results) {
    if (!results.loading &&
        results.catalogueArtworkCount != results.videos.length) {
      results.catalogueArtworkCount = results.videos.length;
      results.catalogueArtworkPending.addAll(
        results.catalogue.groups
            .map((group) => group.id)
            .where((id) => !results.catalogueArtworkAttempted.contains(id)),
      );
    }
    _startCatalogueArtwork(results);
    _startCatalogueArtworkCache(results);
    _startCatalogueRelations(results);
  }

  bool _catalogueWorkActive(_VideoResults results) =>
      mounted &&
      identical(results, _library) &&
      _tab == 2 &&
      _libraryCollection == 0 &&
      !_showingPlayer &&
      results.mixed;

  void _retryCatalogueMetadata(
    _VideoResults results,
    ChannelMetadataRepository repository,
    String id, {
    ChannelTitle? relation,
  }) {
    final key = (relation != null, id);
    final attempt = (results.catalogueRetryAttempts[key] ?? 0) + 1;
    results.catalogueRetryAttempts[key] = attempt;
    if (attempt > 4) {
      if (relation != null) results.catalogueFailedRelations[id] = relation;
      return;
    }
    results.catalogueRetryQueues.putIfAbsent(attempt, () => {})[key] = relation;
    final backoff = Duration(seconds: 2 << (attempt - 1));
    final cooldown = relation == null
        ? repository.catalogueRetryDelay
        : repository.animeRelationshipRetryDelay(id);
    results.catalogueRetryTimers.putIfAbsent(
      attempt,
      () => Timer(cooldown > backoff ? cooldown : backoff, () {
        results.catalogueRetryTimers.remove(attempt);
        final pending = results.catalogueRetryQueues.remove(attempt);
        if (!mounted || !identical(results, _library)) return;
        for (final item
            in pending?.entries ??
                const <MapEntry<(bool, String), ChannelTitle?>>[]) {
          final id = item.key.$2;
          if (item.value case final title?) {
            _enqueueCatalogueRelation(results, title);
          } else {
            results.catalogueArtworkAttempted.remove(id);
            results.cataloguePending.add(id);
          }
        }
        _startCatalogueArtwork(results);
        _startCatalogueRelations(results);
      }),
    );
  }

  void _resumeCatalogueRetries(_VideoResults results) {
    for (final item in results.catalogueRetryAttempts.entries.toList()) {
      if (item.value <= 4) continue;
      final (relation, id) = item.key;
      results.catalogueRetryAttempts.remove(item.key);
      if (relation) {
        if (results.catalogueFailedRelations.remove(id) case final title?) {
          _enqueueCatalogueRelation(results, title);
        }
      } else {
        results.catalogueArtworkAttempted.remove(id);
        results.cataloguePending.add(id);
      }
    }
  }

  void _enqueueCatalogueRelation(
    _VideoResults results,
    ChannelTitle title, {
    bool priority = false,
  }) {
    if (title.provider != 'AniList' ||
        results.catalogueRelationSeen.contains(title.id) ||
        results.catalogueRelationInFlight == title.id ||
        results.catalogueRetryQueues.values.any(
          (queue) => queue.containsKey((true, title.id)),
        ) ||
        (results.catalogueRetryAttempts[(true, title.id)] ?? 0) >= 5) {
      return;
    }
    results.catalogueRelationQueue.putIfAbsent(title.id, () => title);
    if (priority) results.cataloguePriorityRelations.add(title.id);
  }

  void _startCatalogueArtwork(_VideoResults results) {
    final repository = widget.channelMetadata;
    if (repository == null || results.catalogueWorking) return;
    final revision = repository.tmdbChanges.value;
    bool active() =>
        _catalogueWorkActive(results) &&
        widget.channelMetadata == repository &&
        repository.tmdbChanges.value == revision;
    if (!active()) return;
    results.catalogueWorking = true;
    unawaited(() async {
      try {
        while (active()) {
          final id =
              results.cataloguePending.firstOrNull ??
              results.catalogueArtworkPending.firstOrNull;
          if (id == null) break;
          final priority = results.cataloguePending.contains(id);
          results.cataloguePending.remove(id);
          results.catalogueArtworkPending.remove(id);
          final saved = results.pagedCatalogue;
          final poster = saved?.poster(id);
          var group = results.catalogue.group(id) ?? saved?.posters[id]?.$1;
          if (!results.catalogueArtworkAttempted.add(id)) continue;
          if (poster == null && group == null && saved?.hasPosters == true) {
            // A retry can outlive the cached poster window. Recover its
            // original thumbnail selection before scheduling artwork.
            group = (await results.engine?.collection(id))?.groups.singleOrNull;
            if (!active()) break;
          }
          final key = (false, id);
          var title = poster?.recognized ?? results.catalogueTitles[id];
          if (poster == null ||
              title == null ||
              results.catalogueRetryAttempts.containsKey(key)) {
            final evidence = group != null
                ? CatalogueMatchEvidence.fromGroup(group)
                : saved?.hasPosters == true
                ? await results.engine?.matchEvidence(id)
                : null;
            if (!active()) break;
            if (evidence == null) {
              results.catalogueArtworkAttempted.remove(id);
              continue;
            }
            title = await _cataloguePreview(results, evidence, loaded: group);
          }
          if (mounted &&
              identical(results, _library) &&
              widget.channelMetadata == repository &&
              repository.tmdbChanges.value == revision) {
            final track = poster?.thumbnail ?? group?.thumbnailTrack;
            if (title != null || track != null) {
              results.catalogueArtworkQueue[id] = (title, track);
              _startCatalogueArtworkCache(results);
            }
          }
          if (active() &&
              title?.provider == 'AniList' &&
              !results.catalogueRelationSeen.contains(title!.id)) {
            _enqueueCatalogueRelation(results, title, priority: priority);
            _startCatalogueRelations(results);
          }
          if (!active()) break;
        }
      } finally {
        results.catalogueWorking = false;
        if (mounted &&
            identical(results, _library) &&
            (widget.channelMetadata != repository ||
                repository.tmdbChanges.value != revision)) {
          _queueCatalogueArtwork(results);
        }
      }
    }());
  }

  void _startCatalogueRelations(_VideoResults results) {
    final repository = widget.channelMetadata;
    if (repository == null ||
        results.loading ||
        results.catalogueRelationsWorking ||
        results.catalogueRelationQueue.isEmpty ||
        !_catalogueWorkActive(results)) {
      return;
    }
    final revision = repository.tmdbChanges.value;
    bool current() =>
        mounted &&
        identical(results, _library) &&
        widget.channelMetadata == repository &&
        repository.tmdbChanges.value == revision;
    results.catalogueRelationsWorking = true;
    unawaited(() async {
      try {
        while (current() && _catalogueWorkActive(results)) {
          final priority = results.cataloguePriorityRelations.firstOrNull;
          if (priority != null) {
            results.cataloguePriorityRelations.remove(priority);
          }
          final id =
              priority ?? results.catalogueRelationQueue.keys.firstOrNull;
          if (id == null) break;
          final title = results.catalogueRelationQueue.remove(id);
          if (title == null) continue;
          if (results.catalogueRelationSeen.contains(id)) continue;
          results.catalogueRelationInFlight = id;
          try {
            final related = await repository.animeEditions(title);
            if (!current()) continue;
            if (related != null) {
              if (!related.stale) {
                results.catalogueRelationSeen.add(id);
                results.catalogueRetryAttempts.remove((true, id));
              }
              final saved = results.pagedCatalogue;
              if (saved == null ||
                  !sameCatalogueRelation(related, saved.relations[id])) {
                results.catalogueRelationUpdates[title.id] = related;
              }
              for (final edition in related.related) {
                if (AnimeEditions.follows(related.relationTypes?[edition.id]) ||
                    related.prequels.contains(edition.id) ||
                    related.sequels.contains(edition.id)) {
                  _enqueueCatalogueRelation(results, edition);
                }
              }
              _publishCatalogueTitles(results);
            }
            if (related == null || related.stale) {
              _retryCatalogueMetadata(results, repository, id, relation: title);
            }
          } catch (_) {
            if (current()) {
              _retryCatalogueMetadata(results, repository, id, relation: title);
            }
          } finally {
            results.catalogueRelationInFlight = null;
          }
        }
      } finally {
        results.catalogueRelationsWorking = false;
        if (mounted && identical(results, _library)) {
          _startCatalogueRelations(results);
        }
      }
    }());
  }

  void _startCatalogueArtworkCache(_VideoResults results) {
    final repository = widget.channelMetadata;
    if (repository == null ||
        results.catalogueArtworkWorking ||
        results.catalogueArtworkQueue.isEmpty) {
      return;
    }
    bool active() =>
        _catalogueWorkActive(results) && widget.channelMetadata == repository;
    if (!active()) return;
    results.catalogueArtworkWorking = true;
    unawaited(() async {
      try {
        while (active() && results.catalogueArtworkQueue.isNotEmpty) {
          final id = results.catalogueArtworkQueue.keys.first;
          final (title, track) = results.catalogueArtworkQueue.remove(id)!;
          try {
            if (title != null) await repository.cacheTitleArtwork(title);
            if (track != null &&
                title?.cover?.trim().isNotEmpty != true &&
                active()) {
              await _loadTelegramVideoThumbnail(
                _telegram,
                repository,
                track,
                persistOnly: true,
              );
            }
          } catch (_) {
            // Artwork caching can fail independently of title matching.
          }
        }
      } finally {
        results.catalogueArtworkWorking = false;
        if (mounted && widget.channelMetadata != repository) {
          _startCatalogueArtworkCache(results);
        }
      }
    }());
  }

  Future<void> _loadCatalogueDetails(
    _VideoResults results,
    VideoCatalogueGroup group,
  ) async {
    final repository = widget.channelMetadata;
    if (repository == null) return;
    final revision = repository.tmdbChanges.value;
    final detailsRevision = results.catalogueDetailsRevision;
    bool active() =>
        mounted &&
        identical(results, _library) &&
        results.cataloguePage == group.id &&
        identical(results.catalogue.group(group.id), group) &&
        results.catalogueDetailsRevision == detailsRevision &&
        widget.channelMetadata == repository &&
        repository.tmdbChanges.value == revision;
    final preview =
        group.pinned ??
        await _cataloguePreview(
          results,
          CatalogueMatchEvidence.fromGroup(group),
          loaded: group,
        );
    if (!active() || preview == null) return;
    final signature = (
      preview.key,
      group.entries.length,
      revision,
      detailsRevision,
    );
    if (results.catalogueDetails[group.id] == signature) return;
    results.catalogueDetails[group.id] = signature;
    try {
      if (preview.provider != 'AniList') {
        if (group.pinned != null) return;
        final title = await repository.titleDetails(preview);
        if (active()) {
          _updateBrowse(() {
            results.catalogueTitles[group.id] = title;
            results.catalogueMetadataRevision++;
          });
          unawaited(repository.cacheTitleArtwork(title));
        }
        return;
      }
      final channel = MusicChat(results.channel.id, group.sourceName);
      final match = MetadataMatch(
        selected: preview,
        manual: group.pinned != null,
      );
      final seasons = group.entries
          .map((entry) => entry.season)
          .whereType<int>()
          .toSet();
      final tracks = group.entries.map((entry) => entry.track).toList();
      final named = tracks
          .where((track) => needsNamedVideoEdition(track, channel, preview))
          .toList();
      final relations = await loadVideoChannelEditions(
        repository,
        preview,
        seasons,
        channel: channel,
        namedEditions: named,
        active: active,
      );
      if (!active()) return;
      results.catalogueRelationUpdates.addAll(relations);
      _publishCatalogueTitles(results);
      final grouped = await prepareVideoChannelEditions(
        channel,
        tracks,
        match,
        relations,
      );
      if (!active()) return;
      _updateBrowse(() => results.catalogueEditions[group.id] = grouped);
      _episodeChanges.value++;
      final additional = await searchNamedVideoEditions(
        repository,
        named.where((track) => grouped.byVideo[track.id]?.title == null),
        active: active,
      );
      if (active() && additional.isNotEmpty) {
        final enriched = await prepareVideoChannelEditions(
          channel,
          tracks,
          match,
          relations,
          additionalTitles: additional,
        );
        if (!active()) return;
        _updateBrowse(() => results.catalogueEditions[group.id] = enriched);
        _episodeChanges.value++;
      }
    } catch (_) {
      // A failed edition lookup leaves the collection and its local rows usable.
      if (results.catalogueDetails[group.id] == signature) {
        results.catalogueDetails.remove(group.id);
      }
    } finally {
      if (!active() && results.catalogueDetails[group.id] == signature) {
        results.catalogueDetails.remove(group.id);
      }
    }
  }

  ({String title, String? cover}) _cataloguePresentation(
    _VideoResults results,
    VideoCatalogueEntry entry, {
    bool lookup = true,
    VideoChannelEdition? collectionEdition,
  }) {
    final id = results.catalogue.groupId(entry.track.id);
    final group = id == null || id == uncategorizedVideos
        ? null
        : results.catalogue.group(id);
    final metadata = group == null ? null : _catalogueTitle(results, group);
    final edition =
        collectionEdition ??
        _familyExtraEdition(results, entry) ??
        results.catalogueEditions[id]?.byVideo[entry.track.id];
    final familyTitle = _catalogueFamilyTitle(results, entry);
    final season = edition?.season ?? entry.season;
    if (metadata?.provider == 'AniList' && entry.episode != null) {
      final name = animeCatalogueParts(
        edition?.title ?? familyTitle ?? metadata!,
      ).name;
      final query = (
        name: name,
        season: season,
        cour: edition?.cour ?? entry.part,
        special: entry.section == 'Specials',
        selected: metadata,
        manualEdition: false,
      );
      final repository = widget.channelMetadata;
      final identified = identifiedChannelEdition(query);
      final needsArtwork =
          edition?.title == null &&
          (identified?.cover == null || identified?.season == null);
      if (needsArtwork &&
          lookup &&
          repository != null &&
          !_animeEpisodeEditions.containsKey(query) &&
          _pendingAnimeEditions.add(query)) {
        unawaited(_loadEpisodeEdition(repository, query));
      }
      final resolved = _animeEpisodeEditions[query];
      final number = season ?? resolved?.season ?? identified?.season;
      return (
        title: number == null
            ? entry.displayTitle
            : animeEpisodeLabel(name, number, entry.episode!),
        cover:
            edition?.title?.cover ??
            familyTitle?.cover ??
            resolved?.cover ??
            identified?.cover,
      );
    }
    return (
      title: entry.displayTitle,
      cover:
          edition?.title?.cover ??
          familyTitle?.cover ??
          (metadata?.provider == 'AniList' && entry.edition != null
              ? null
              : metadata?.cover),
    );
  }

  VideoChannelEdition? _familyExtraEdition(
    _VideoResults results,
    VideoCatalogueEntry entry,
  ) {
    final title = _catalogueFamilyTitle(results, entry);
    if (title == null ||
        !const {
          'MOVIE',
          'OVA',
          'OAD',
          'SPECIAL',
          'TV_SPECIAL',
          'ONA',
        }.contains(title.format) ||
        !const {'Films', 'Specials', 'ONAs'}.contains(entry.edition)) {
      return null;
    }
    return VideoChannelEdition(
      key: 'family:${title.id}',
      label: entry.edition == 'ONAs' ? 'ONA · ${title.title}' : title.title,
      isMovie: entry.edition == 'Films',
      isSpecial: entry.edition == 'Specials',
      title: title,
    );
  }

  ChannelTitle? _catalogueFamilyTitle(
    _VideoResults results,
    VideoCatalogueEntry entry,
  ) {
    final title = results.catalogue.familyEdition(entry.track.id);
    final previous = results.catalogueTitles[entry.autoKey];
    if (title == null ||
        previous == null ||
        (title.cover != null || previous.cover == null) &&
            (title.banner != null || previous.banner == null)) {
      return title;
    }
    return ChannelTitle.fromJson({
      ...title.toJson(),
      'cover': title.cover ?? previous.cover,
      'banner': title.banner ?? previous.banner,
    });
  }

  List<Track> _catalogueQueue(VideoCatalogueIndex index, Track chosen) {
    final id = index.groupId(chosen.id);
    final group = id == null || id == uncategorizedVideos
        ? null
        : index.group(id);
    final current = index.entry(chosen.id);
    if (group == null || current == null) return [chosen];
    final currentExtra = current.edition == null
        ? null
        : index.familyEdition(chosen.id);
    final numberedFilm = current.numberedFilm;
    final eligible =
        group.entries
            .where(
              (entry) => current.edition != null
                  ? entry.section == current.section &&
                        (currentExtra != null
                            ? index.familyEdition(entry.track.id)?.key ==
                                  currentExtra.key
                            : numberedFilm == null ||
                                  entry.numberedFilm?.key == numberedFilm.key)
                  : entry.edition == null,
            )
            .toList()
          ..sort(compareCatalogueEpisodes);
    return [for (final entry in eligible) entry.track];
  }

  VideoChannelEdition _catalogueEntryEdition(
    VideoCatalogueEntry entry,
    VideoChannelEdition? matched, {
    required bool movieCollection,
  }) {
    final part = entry.part ?? matched?.cour;
    if (entry.season == null &&
        part != null &&
        (movieCollection || entry.edition == 'Films')) {
      return VideoChannelEdition(
        key: 'movie-part:$part',
        label: 'Part $part',
        cour: part,
        title: matched?.title,
      );
    }
    if (entry.edition == 'Specials' || entry.season == 0) {
      return matched?.isSpecial == true && matched?.title != null
          ? matched!
          : const VideoChannelEdition(
              key: 'specials',
              label: 'Specials',
              isSpecial: true,
            );
    }
    if (entry.numberedFilm case final film? when matched?.title == null) {
      return VideoChannelEdition(
        key: film.key,
        label: film.label,
        isMovie: true,
      );
    }
    if (matched?.isMovie == true || matched?.isSpecial == true) {
      return matched!;
    }
    final season = entry.season ?? matched?.season;
    if (entry.edition == null && (season != null || part != null)) {
      return VideoChannelEdition(
        key: 'season:$season:$part',
        label: [
          if (season != null) 'Season $season',
          if (part != null) 'Part $part',
        ].join(' · '),
        season: season,
        cour: part,
        title: matched?.title,
      );
    }
    return matched ??
        VideoChannelEdition(
          key: 'section:${entry.section}',
          label: entry.section,
          isMovie: entry.section == 'Films',
        );
  }

  List<_CatalogueEdition> _catalogueEditionOptions(
    _VideoResults results,
    VideoCatalogueGroup group,
    ChannelTitle? title,
  ) {
    final matched = results.catalogueEditions[group.id]?.byVideo;
    final key = (group, title, results.catalogueEditions[group.id]);
    final cached = results.catalogueOptions.remove(group.id);
    if (cached != null && cached.key == key) {
      results.catalogueOptions[group.id] = cached;
      return cached.options;
    }
    final movie = title?.isMovie ?? group.type == CatalogueType.film;
    final ordered = results.catalogue.orderedEpisodes(group);
    final options = <String, _CatalogueEdition>{};
    for (final entry in ordered) {
      final family = _catalogueFamilyTitle(results, entry);
      final local = matched?[entry.track.id];
      final edition =
          _familyExtraEdition(results, entry) ??
          _catalogueEntryEdition(
            entry,
            family != null &&
                    entry.edition == null &&
                    !(local?.title != null &&
                        local?.season != null &&
                        local?.season == entry.season &&
                        local?.season != animeCatalogueParts(family).season)
                ? VideoChannelEdition(
                    key: 'family:${family.id}',
                    label: family.title,
                    title: family,
                    season: entry.season,
                    cour: entry.part,
                  )
                : local,
            movieCollection: movie,
          );
      final previous = options[edition.key];
      if (previous == null) {
        options[edition.key] = (edition: edition, entries: [entry]);
      } else {
        previous.entries.add(entry);
        if (previous.edition.title == null && edition.title != null) {
          options[edition.key] = (edition: edition, entries: previous.entries);
        }
      }
    }
    bool regular(_CatalogueEdition option) =>
        !option.edition.isMovie &&
        !option.edition.isSpecial &&
        option.entries.first.edition == null;
    final editions = [
      ...options.values.where(regular),
      ...options.values.where((option) => option.edition.isMovie),
      ...options.values.where((option) => option.edition.isSpecial),
      ...options.values.where(
        (option) =>
            !regular(option) &&
            !option.edition.isMovie &&
            !option.edition.isSpecial,
      ),
    ];
    if (results.catalogueOptions.length >= 48) {
      results.catalogueOptions.remove(results.catalogueOptions.keys.first);
    }
    results.catalogueOptions[group.id] = (key: key, options: editions);
    return editions;
  }

  void _openCatalogueSearch(_VideoResults results) {
    if (!identical(results, _library)) return;
    _updateBrowse(() => results.catalogueSearchOpen = true);
    _catalogueSearchFocus.requestFocus();
  }

  void _closeCatalogueSearch(_VideoResults results) {
    if (!identical(results, _library)) return;
    _finishCatalogueScroll(results);
    _catalogueSearchFocus.unfocus();
    _catalogueSearchController.clear();
    _updateBrowse(() => results.catalogueSearchOpen = false);
  }

  String _catalogueSearchTerm(String text) =>
      stripVideoListNumber(text).toLowerCase();

  void _catalogueSearchChanged(_VideoResults results) {
    _finishCatalogueScroll(results);
    _updateBrowse(() {});
  }

  Widget _catalogueSearch(_VideoResults results) => InlineSearchField(
    fieldKey: ValueKey((
      'video-catalogue-search',
      results.channel.id,
      results.cataloguePage,
    )),
    controller: _catalogueSearchController,
    focusNode: _catalogueSearchFocus,
    onClose: () => _closeCatalogueSearch(results),
    hint: results.cataloguePage == null
        ? 'Search titles or videos'
        : 'Search videos',
    clearTooltip: 'Clear Library search',
    onChanged: (_) => _catalogueSearchChanged(results),
    onCleared: () => _catalogueSearchChanged(results),
    onSubmitted: (text) async {
      final query = _catalogueSearchTerm(text);
      if (results.cataloguePage == null &&
          query.isNotEmpty &&
          !results.loading) {
        final engine = results.engine;
        final paged = results.pagedCatalogue;
        final request = _catalogueOrderRequest(
          results,
          query,
          progress: paged?.hasPosters == true ? const {} : null,
        );
        final window = paged == null || paged.hasPosters
            ? null
            : await engine?.catalogueWindow(request, 0);
        final posters = paged?.hasPosters == true
            ? await _catalogueActivityWindow(results, request, 0)
            : null;
        final id = posters != null
            ? (posters.$1 == 1 ? posters.$2.singleOrNull?.id : null)
            : window != null
            ? (window.$1 == 1 ? window.$2.singleOrNull : null)
            : engine == null
            ? _filteredCatalogue(results, query).singleOrNull?.id
            : paged != null
            ? null
            : (await engine.order(request))?.singleOrNull;
        if (id != null &&
            _isCurrentCatalogue(results) &&
            results.cataloguePage == null &&
            query == _catalogueSearchTerm(_catalogueSearchController.text) &&
            (results.pagedCatalogue != null ||
                results.catalogue.group(id) != null)) {
          _openCataloguePage(results, id);
        }
      }
    },
  );

  Widget _mixedLibrary(
    BuildContext context,
    _VideoResults results,
    double availableWidth,
  ) {
    final index = results.catalogue;
    final page = results.cataloguePage;
    final group = page == null ? null : index.group(page);
    final catalogue = page == null;
    if (widget.channelMetadata != null &&
        ((!results.catalogueWorking &&
                (results.catalogueArtworkCount != results.videos.length ||
                    results.catalogueArtworkPending.isNotEmpty ||
                    results.cataloguePending.isNotEmpty)) ||
            (!results.catalogueArtworkWorking &&
                results.catalogueArtworkQueue.isNotEmpty) ||
            (!results.loading &&
                !results.catalogueRelationsWorking &&
                results.catalogueRelationQueue.isNotEmpty))) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(results, _library)) {
          _queueCatalogueArtwork(results);
        }
      });
    }
    final collection = group != null && page != uncategorizedVideos;
    final uncategorized = page == uncategorizedVideos;
    final selection = uncategorized ? results.catalogueSelection : null;
    final metadata = group == null ? null : _catalogueTitle(results, group);
    final options = collection
        ? _catalogueEditionOptions(results, group, metadata)
        : const <_CatalogueEdition>[];
    final anchor = results.catalogueEditionAnchors[page];
    final selected =
        options
            .where(
              (option) =>
                  option.entries.any((entry) => entry.track.id == anchor),
            )
            .firstOrNull ??
        options.firstOrNull;
    final editionVideos = selected?.entries
        .map((entry) => entry.track)
        .toList();
    final tracks =
        selected?.entries ?? group?.entries ?? const <VideoCatalogueEntry>[];
    final searchOpen = results.catalogueSearchOpen;
    final canSelect = uncategorized && group != null && selection == null;
    void selectEpisodes() =>
        _updateBrowse(() => results.catalogueSelection = <String>{});
    final query = searchOpen
        ? _catalogueSearchTerm(_catalogueSearchController.text)
        : '';
    final rows = tracks
        .where((entry) => query.isEmpty || entry.searchable.contains(query))
        .toList();
    final paged = results.pagedCatalogue;
    if (catalogue && paged != null) {
      _prepareCatalogueWindow(results, paged, query);
    }
    final groups = catalogue && paged == null
        ? _filteredCatalogue(results, query)
        : const <VideoCatalogueGroup>[];
    final groupCount = paged?.total ?? groups.length;
    final waiting =
        paged != null &&
        (catalogue ? paged.total == null : paged.opening == page);
    VideoCataloguePoster? posterAt(int index) {
      if (paged?.hasPosters == true) {
        final offset =
            (index ~/ VideoCatalogueEngine.pageSize) *
            VideoCatalogueEngine.pageSize;
        final page = paged!.posterPages[offset];
        if (page == null) {
          _requestCatalogueWindow(results, paged, offset);
          return null;
        }
        final row = index - offset;
        return row < page.length ? page[row] : null;
      }
      final group = paged == null
          ? groups[index]
          : _pagedPoster(results, paged, index);
      if (group == null) return null;
      final activity = _catalogueProgress(group);
      return (
        id: group.id,
        name: group.name,
        manualName: group.manualName,
        type: group.type,
        year: group.year,
        pinned: group.pinned,
        recognized: _catalogueTitle(results, group),
        thumbnail: group.thumbnailTrack,
        episodes: group.entries.where((entry) => entry.episode != null).length,
        total: group.entries.length,
        watched: activity.watched,
        fraction: activity.fraction,
      );
    }

    final singleFilm =
        collection &&
        group.entries.length == 1 &&
        (metadata?.format == null
            ? group.type == CatalogueType.film
            : metadata!.isMovie);
    final scrollKey = (
      'mixed-video-scroll',
      results.channel.id,
      page,
      selected?.edition.key,
    );
    final horizontal =
        widget.music.settings.libraryScrollDirection ==
        LibraryScrollDirection.horizontal;
    Widget section(Widget child) =>
        librarySection(child, horizontal: horizontal, width: availableWidth);
    return LibraryContentPanel(
      panelKey: const ValueKey(('video-library-panel', 0)),
      loading: results.loading,
      details: [
        if (!catalogue && !collection && !searchOpen)
          Row(
            children: [
              IconButton(
                tooltip: 'Back to catalogue',
                onPressed: () => _openCataloguePage(results, null),
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              Expanded(
                child: Text(
                  uncategorized ? 'Uncategorized' : 'Collection',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              if (canSelect)
                IconButton(
                  tooltip: 'Select episodes',
                  icon: const Icon(Icons.checklist_rounded),
                  onPressed: selectEpisodes,
                ),
              DiscoverySearchButton(
                tooltip: 'Search videos',
                onPressed: () => _openCatalogueSearch(results),
              ),
            ],
          ),
        if (canSelect && searchOpen)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton.icon(
              onPressed: selectEpisodes,
              icon: const Icon(Icons.checklist_rounded),
              label: const Text('Select episodes'),
            ),
          ),
        if (selection != null) _catalogueSelectionBar(results, selection),
      ],
      body: LibraryRefresh(
        key: ValueKey((scrollKey, horizontal, query)),
        onRefresh: _refresh,
        horizontal: horizontal,
        jumpButton: true,
        bottomInset: _bottomPadding(context),
        child: NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            if (catalogue &&
                notification.depth == 0 &&
                _catalogueWorkActive(results) &&
                results.cataloguePage == null) {
              _catalogueScrollChanged(results, notification);
            }
            return false;
          },
          child: Padding(
            padding: EdgeInsets.only(
              bottom: horizontal ? _bottomPadding(context) : 0,
            ),
            child: CustomScrollView(
              key: query.isEmpty
                  ? PageStorageKey((scrollKey, horizontal))
                  : ValueKey((scrollKey, query, horizontal)),
              scrollDirection: horizontal ? Axis.horizontal : Axis.vertical,
              physics: const AlwaysScrollableScrollPhysics(),
              scrollCacheExtent: catalogue
                  ? const ScrollCacheExtent.pixels(160)
                  : null,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                if (catalogue) ...[
                  if (groupCount > 0)
                    if (horizontal)
                      SliverLayoutBuilder(
                        builder: (context, constraints) => _catalogueGrid(
                          context,
                          results,
                          groups,
                          groupCount,
                          posterAt,
                          constraints.crossAxisExtent,
                          horizontal: true,
                        ),
                      )
                    else
                      _catalogueGrid(
                        context,
                        results,
                        groups,
                        groupCount,
                        posterAt,
                        availableWidth,
                        horizontal: false,
                      ),
                ] else ...[
                  if (collection && selected != null)
                    section(
                      _catalogueHeader(
                        results,
                        group,
                        metadata,
                        options,
                        selected,
                        editionVideos!,
                        featuredFilm: singleFilm,
                      ),
                    ),
                  if (!singleFilm && rows.isNotEmpty)
                    _catalogueRows(
                      results,
                      rows,
                      availableWidth: availableWidth,
                      horizontal: horizontal,
                      edition: selected?.edition,
                      editionVideos: editionVideos,
                    ),
                ],
                if (waiting && !results.loading)
                  section(const Center(child: CircularProgressIndicator())),
                if (!waiting &&
                    !singleFilm &&
                    (catalogue ? groupCount == 0 : rows.isEmpty) &&
                    !results.loading)
                  section(
                    _emptyState(
                      icon: query.isNotEmpty
                          ? Icons.search_off_rounded
                          : Icons.video_library_outlined,
                      title: query.isNotEmpty
                          ? 'No matching titles or videos'
                          : results.failed
                          ? 'Could not load videos'
                          : catalogue
                          ? 'No matching collections'
                          : 'No videos in this collection',
                      description: results.failed
                          ? 'Pull down to refresh this channel.'
                          : null,
                    ),
                  ),
                if (!horizontal)
                  SliverToBoxAdapter(
                    child: SizedBox(height: _bottomPadding(context)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  VideoPlaybackData get _cataloguePlaybackData =>
      widget.music.settings.videoPlayback;

  Future<VideoCataloguePosterWindow?>? _catalogueActivityWindow(
    _VideoResults results,
    CatalogueDisplayOrder order,
    int offset,
  ) => results.engine?.activityWindow(
    order,
    _cataloguePlaybackData,
    results.videos,
    results.catalogueMediaRevision,
    offset,
  );

  void _prepareCatalogueWindow(
    _VideoResults results,
    _PagedVideoCatalogue paged,
    String query,
  ) {
    final filter = (results.catalogueSort, results.catalogueFilter, query);
    final data = _cataloguePlaybackData;
    final playbackKey = (
      data,
      data.catalogueRevision,
      results.catalogueMediaRevision,
    );
    final activityChanged =
        paged.hasPosters && paged.playbackKey != playbackKey;
    final filterChanged = paged.filter != filter;
    if (!filterChanged && !activityChanged) return;
    paged.filter = filter;
    paged.playbackKey = playbackKey;
    paged.pages.clear();
    paged.posterPages.clear();
    paged.pendingPages = <int>{};
    if (filterChanged) paged.total = null;
    if (!paged.hasPosters &&
        (filter.$1 == _CatalogueSort.progress ||
            filter.$1 == _CatalogueSort.unwatched)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_isCurrentCatalogue(results) && paged.filter == filter) {
          unawaited(_materializePagedCatalogue(results));
        }
      });
      return;
    }
    _requestCatalogueWindow(results, paged, 0);
  }

  void _requestCatalogueWindow(
    _VideoResults results,
    _PagedVideoCatalogue paged,
    int offset,
  ) {
    final filter = paged.filter;
    if (filter == null || !paged.pendingPages.add(offset)) return;
    final epoch = paged.pendingPages;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      bool current() =>
          _isCurrentCatalogue(results) &&
          identical(paged, results.pagedCatalogue) &&
          identical(epoch, paged.pendingPages);
      if (!current()) return;
      try {
        final order = (
          sort: filter.$1.name,
          filter: filter.$2,
          query: filter.$3,
          titles: const <String, ChannelTitle>{},
          progress: const <String, double>{},
        );
        if (paged.hasPosters) {
          final window = await _catalogueActivityWindow(results, order, offset);
          if (!current()) return;
          if (window != null) {
            _updateBrowse(() {
              paged.total ??= window.$1;
              paged.posterPages[offset] = window.$2;
              if (paged.posterPages.length > 8) {
                paged.posterPages.remove(paged.posterPages.keys.first);
              }
            });
            return;
          }
        }
        final result = paged.hasPosters
            ? null
            : await results.engine?.catalogueWindow(order, offset);
        if (!current()) return;
        if (result == null) {
          if (!await _materializePagedCatalogue(results) && current()) {
            _updateBrowse(() => paged.total ??= 0);
          }
          return;
        }
        _updateBrowse(() {
          paged.total ??= result.$1;
          paged.pages[offset] = result.$2;
          if (paged.pages.length > 8) {
            paged.pages.remove(paged.pages.keys.first);
          }
        });
      } finally {
        epoch.remove(offset);
      }
    });
  }

  VideoCatalogueGroup? _pagedPoster(
    _VideoResults results,
    _PagedVideoCatalogue paged,
    int index,
  ) {
    const length = VideoCatalogueEngine.pageSize;
    final offset = (index ~/ length) * length;
    final ids = paged.pages[offset];
    if (ids == null) {
      _requestCatalogueWindow(results, paged, offset);
      return null;
    }
    if (index - offset >= ids.length) return null;
    final id = ids[index - offset];
    if (paged.posters[id] case final poster?) return poster.$1;
    if (paged.pendingPosters.length < 64 && paged.pendingPosters.add(id)) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        bool current() =>
            _isCurrentCatalogue(results) &&
            identical(paged, results.pagedCatalogue);
        try {
          if (!current()) return;
          final delta = await results.engine?.collection(id);
          if (!current()) return;
          if (delta?.groups.singleOrNull case final group?) {
            _updateBrowse(
              () => paged.rememberPoster(group, delta!.recognizedTitle),
            );
          } else {
            await _materializePagedCatalogue(results);
          }
        } finally {
          paged.pendingPosters.remove(id);
        }
      });
    }
    return null;
  }

  List<VideoCatalogueGroup> _filteredCatalogue(
    _VideoResults results,
    String query,
  ) {
    final filter = results.catalogueFilter;
    final sort = results.catalogueSort;
    final cacheable =
        sort != _CatalogueSort.progress && sort != _CatalogueSort.unwatched;
    final engine = results.engine;
    final progress = cacheable || engine == null
        ? const <String, double>{}
        : widget.music.settings.videoPlayback.catalogueProgress(results.videos);
    final key = (
      results.catalogue,
      results.catalogue.revision,
      results.catalogueMetadataRevision,
      filter,
      sort,
      query,
      Object.hashAllUnordered(
        progress.entries.map((entry) => Object.hash(entry.key, entry.value)),
      ),
    );
    final cached = results.catalogueOrder;
    if ((cacheable || engine != null) && cached?.key == key) {
      return cached!.groups;
    }
    if (engine != null) {
      if (!results.catalogueOrdering) {
        results.catalogueOrdering = true;
        unawaited(() async {
          try {
            final ids = await engine.order(
              _catalogueOrderRequest(results, query, progress: progress),
            );
            if (!_isCurrentCatalogue(results) ||
                results.engine != engine ||
                ids == null) {
              return;
            }
            _updateBrowse(() {
              results.catalogueOrder = (
                key: key,
                groups: [for (final id in ids) ?results.catalogue.group(id)],
              );
            });
          } finally {
            results.catalogueOrdering = false;
          }
        }());
      }
      return cached?.groups ?? const [];
    }
    final groups = results.catalogue.groups.where((group) {
      if (filter == null && query.isEmpty) return true;
      final title = _catalogueTitle(results, group);
      if (filter != null) {
        final type = title == null
            ? group.type
            : CatalogueType.fromTitle(title, group.type);
        if (filter != type) return false;
      }
      return query.isEmpty ||
          '${group.name} ${group.query} ${title?.title ?? ''} ${title?.year ?? ''}'
              .toLowerCase()
              .contains(query) ||
          group.entries.any((entry) => entry.searchable.contains(query));
    }).toList();
    final captions = <String, String>{};
    final scores = <String, num?>{};
    for (final group in groups) {
      final title = _catalogueTitle(results, group);
      captions[group.id] = _catalogueName(results, group, title).toLowerCase();
      scores[group.id] = switch (sort) {
        _CatalogueSort.title || _CatalogueSort.reverseTitle => null,
        _CatalogueSort.newest => group.entries.fold<int>(
          0,
          (value, entry) => math.max(value, entry.track.date),
        ),
        _CatalogueSort.oldest => group.entries.fold<int?>(
          null,
          (value, entry) =>
              math.min(value ?? entry.track.date, entry.track.date),
        ),
        _CatalogueSort.year ||
        _CatalogueSort.earliestYear => title?.year ?? group.year,
        _CatalogueSort.rating => title?.rating,
        _CatalogueSort.largest => group.entries.length,
        _CatalogueSort.progress ||
        _CatalogueSort.unwatched => _catalogueProgress(group).fraction,
      };
    }
    final ascending = const {
      _CatalogueSort.oldest,
      _CatalogueSort.earliestYear,
      _CatalogueSort.unwatched,
    }.contains(sort);
    groups.sort((a, b) {
      final left = scores[a.id], right = scores[b.id];
      final byScore = left == null || right == null
          ? (left == null ? 1 : 0).compareTo(right == null ? 1 : 0)
          : ascending
          ? left.compareTo(right)
          : right.compareTo(left);
      if (byScore != 0) return byScore;
      final byName = captions[a.id]!.compareTo(captions[b.id]!);
      if (byName == 0) return a.id.compareTo(b.id);
      return sort == _CatalogueSort.reverseTitle ? -byName : byName;
    });
    if (cacheable) results.catalogueOrder = (key: key, groups: groups);
    return groups;
  }

  CatalogueDisplayOrder _catalogueOrderRequest(
    _VideoResults results,
    String query, {
    Map<String, double>? progress,
  }) {
    final sort = results.catalogueSort;
    return (
      sort: sort.name,
      filter: results.catalogueFilter,
      query: query,
      titles: Map.of(results.catalogueTitles),
      progress:
          progress ??
          switch (sort) {
            _CatalogueSort.progress || _CatalogueSort.unwatched =>
              widget.music.settings.videoPlayback.catalogueProgress(
                results.videos,
              ),
            _ => const {},
          },
    );
  }

  Widget _catalogueFilters(_VideoResults results) => Wrap(
    spacing: 8,
    runSpacing: 6,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      ChoiceMenu<int>(
        title: 'Media type',
        value: results.catalogueFilter?.index ?? -1,
        values: [-1, ...CatalogueType.values.map((type) => type.index)],
        label: (value) =>
            value < 0 ? 'All types' : CatalogueType.values[value].label,
        onSelected: (value) => _updateBrowse(() {
          results.catalogueFilter = value < 0
              ? null
              : CatalogueType.values[value];
        }),
      ),
      ChoiceMenu<_CatalogueSort>(
        title: 'Sort collections',
        value: results.catalogueSort,
        values: _CatalogueSort.values,
        label: (value) => value.label,
        onSelected: (value) =>
            _updateBrowse(() => results.catalogueSort = value),
      ),
    ],
  );

  Widget _catalogueGrid(
    BuildContext context,
    _VideoResults results,
    List<VideoCatalogueGroup> groups,
    int groupCount,
    VideoCataloguePoster? Function(int) posterAt,
    double crossAxisExtent, {
    required bool horizontal,
  }) {
    const gap = _videoPosterGridGap;
    final minimumColumns = crossAxisExtent >= _threeVideoPosterMinWidth ? 3 : 2;
    final crossAxisCount = horizontal
        ? (crossAxisExtent / 280).floor().clamp(1, 4)
        : (crossAxisExtent / 184).round().clamp(minimumColumns, 7);
    final tileExtent =
        (crossAxisExtent - (crossAxisCount - 1) * gap) / crossAxisCount;
    final width = horizontal
        ? (tileExtent / 1.65).clamp(142.0, 248.0)
        : tileExtent;
    final posterPixels = width * 1.4 * MediaQuery.devicePixelRatioOf(context);
    final decodeSize = const [
      256,
      384,
      512,
      640,
      768,
      960,
      1200,
      1536,
    ].firstWhere((size) => size >= posterPixels, orElse: () => 1536);
    final textHeight = MediaQuery.textScalerOf(context).scale(14) * 4.9;
    final indices = results.pagedCatalogue == null
        ? (_posterIndices[groups] ??= {
            for (final (index, group) in groups.indexed) group.id: index,
          })
        : null;
    return SliverGrid.builder(
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: crossAxisCount,
        mainAxisExtent: horizontal ? width : width * 1.4 + textHeight + 18,
        mainAxisSpacing: gap,
        crossAxisSpacing: gap,
      ),
      itemCount: groupCount,
      findChildIndexCallback: indices == null
          ? null
          : (key) => key is ValueKey<String> ? indices[key.value] : null,
      itemBuilder: (context, index) {
        final poster = posterAt(index);
        if (poster == null) return const SizedBox.shrink();
        final title =
            poster.pinned ??
            poster.recognized ??
            results.catalogueTitles[poster.id];
        final name = stripVideoListNumber(
          poster.manualName ?? title?.title ?? poster.name,
        );
        final year = title?.year ?? poster.year;
        final type = title == null
            ? poster.type
            : CatalogueType.fromTitle(title, poster.type);
        return _CataloguePoster(
          key: ValueKey(poster.id),
          onVisible: () => _queueCataloguePreview(results, poster.id),
          onOpen: () => _openCataloguePage(results, poster.id),
          artwork: _episodeCover(
            title?.cover,
            track: poster.thumbnail,
            decodeSize: decodeSize,
          ),
          title: name,
          facts: [if (year != null) '$year', type.label].join(' · '),
          watched: poster.watched,
          progress: poster.fraction,
          total: poster.total,
          episodes: poster.episodes,
        );
      },
    );
  }

  ({int watched, double fraction}) _catalogueProgress(
    VideoCatalogueGroup group,
  ) {
    final data = widget.music.settings.videoPlayback;
    var watched = 0;
    var completion = 0.0;
    for (final entry in group.entries) {
      final source = VideoSource.telegram(entry.track);
      if (data.isWatched(source)) {
        watched++;
        completion++;
      } else if (data.positions[source.id] case final position?) {
        final duration = data.durationOf(source).inMilliseconds;
        if (duration > 0) {
          completion += (position.inMilliseconds / duration).clamp(0.0, 1.0);
        }
      }
    }
    return (watched: watched, fraction: completion / group.entries.length);
  }

  Widget _catalogueHeader(
    _VideoResults results,
    VideoCatalogueGroup group,
    ChannelTitle? metadata,
    List<_CatalogueEdition> options,
    _CatalogueEdition selected,
    List<Track> videos, {
    required bool featuredFilm,
  }) {
    final next =
        videos.where((video) => !_isWatched(video)).firstOrNull ?? videos.first;
    final title = selected.edition.title ?? metadata;
    final playback = widget.music.settings.videoPlayback;
    final resume =
        playback.positions.containsKey(VideoSource.telegram(next).id) &&
        !_isWatched(next);
    final colors = Theme.of(context).colorScheme;
    return ChannelTitleHero(
      key: ValueKey(('catalogue-hero', group.id)),
      repository: widget.channelMetadata,
      title: title,
      name: _catalogueName(results, group, title),
      backdrop: title?.banner ?? title?.cover,
      featuredFilm: featuredFilm,
      posterFallback: _videoThumbnailFallback(next),
      videoDetails: featuredFilm ? _singleFilmDetails(next) : null,
      facts: channelTitleFacts(
        title,
        fallbackYear: group.year,
        fallbackFormat: group.type.label,
      ),
      onPlay: () => unawaited(_play(next, editionVideos: videos)),
      playLabel: resume ? 'Resume' : 'Start',
      onChoose: widget.channelMetadata == null
          ? null
          : () => unawaited(
              _editCollection(results, group, _CollectionAction.metadata),
            ),
      chooseLabel: metadata == null ? 'Identify title' : 'Change title',
      leadingAction: options.length < 2
          ? null
          : ChannelEditionMenu(
              editions: [for (final option in options) option.edition],
              edition: selected.edition,
              groupByType: true,
              onSelected: (edition) {
                if (_library != results || results.cataloguePage != group.id) {
                  return;
                }
                final option = options.firstWhere(
                  (option) => option.edition.key == edition.key,
                );
                FocusManager.instance.primaryFocus?.unfocus();
                _updateBrowse(() {
                  results.catalogueEditionAnchors[group.id] =
                      option.entries.first.track.id;
                });
              },
            ),
      navigation: Material(
        color: colors.surfaceContainerLowest.withValues(alpha: .9),
        borderRadius: BorderRadius.circular(24),
        clipBehavior: Clip.antiAlias,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'Back to catalogue',
              onPressed: () => _openCataloguePage(results, null),
              icon: const Icon(Icons.arrow_back_rounded),
            ),
            if (!featuredFilm && !results.catalogueSearchOpen)
              IconButton(
                tooltip: 'Search videos',
                onPressed: () => _openCatalogueSearch(results),
                icon: const Icon(Icons.search_rounded),
              ),
            _collectionMenu(
              results,
              group,
              film: featuredFilm ? selected.entries.single : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _catalogueRows(
    _VideoResults results,
    List<VideoCatalogueEntry> entries, {
    required double availableWidth,
    required bool horizontal,
    required VideoChannelEdition? edition,
    required List<Track>? editionVideos,
  }) {
    final selection = results.cataloguePage == uncategorizedVideos
        ? results.catalogueSelection
        : null;
    final canIdentify =
        results.cataloguePage == uncategorizedVideos &&
        widget.channelMetadata != null;
    if (edition == null) {
      entries.sort((a, b) => LibrarySort.newest.compare(a.track, b.track));
    }
    final count = entries.length;
    final columns = edition == null
        ? 1
        : libraryRowColumns(context, availableWidth, count);
    return libraryDirectionalRows(
      horizontal: horizontal,
      width: availableWidth,
      columns: columns,
      itemCount: count,
      itemBuilder: (context, index) {
        final entry = entries[index];
        final video = entry.track;
        final source = VideoSource.telegram(video);
        final (:title, :cover) = _cataloguePresentation(
          results,
          entry,
          collectionEdition: edition,
        );
        final watched = _isWatched(video);
        final artwork = _episodeCover(
          cover,
          track: video,
          decodeSize: videoRowDecodeSize(context),
          videoCoverKey: _videoCoverKey(source),
        );
        return VideoLibraryRow(
          key: ValueKey(video.id),
          title: title,
          watched: watched,
          artwork: watched
              ? ColorFiltered(
                  colorFilter: const ColorFilter.mode(
                    Colors.grey,
                    BlendMode.saturation,
                  ),
                  child: artwork,
                )
              : artwork,
          offline: (media: _telegram.offline, id: video.id),
          subtitle: VideoRuntimeLabel(
            duration: widget.music.settings.videoPlayback.durationOf(source),
            lookup: _lookupVideoDuration(source),
            status: _episodeStatus(video, watched),
          ),
          trailing: selection != null
              ? Checkbox(
                  semanticLabel: 'Select $title',
                  value: selection.contains(video.id),
                  onChanged: (_) =>
                      _toggleCatalogueEpisode(selection, video.id),
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _watchButton(video, watched),
                    _videoActions(
                      video,
                      title,
                      editionVideos: editionVideos,
                      onMove: () => _moveCatalogueVideo(results, entry),
                    ),
                  ],
                ),
          onTap: selection != null
              ? () => _toggleCatalogueEpisode(selection, video.id)
              : () => unawaited(_play(video, editionVideos: editionVideos)),
          onLongPress: canIdentify && selection == null
              ? () => unawaited(_identifyCatalogueVideo(results, entry))
              : null,
        );
      },
    );
  }

  void _toggleCatalogueEpisode(Set<String> selection, String id) {
    _updateBrowse(() {
      if (!selection.add(id)) selection.remove(id);
    });
  }

  Widget _catalogueSelectionBar(_VideoResults results, Set<String> selection) {
    final selected = selection
        .where((id) => results.catalogue.groupId(id) == uncategorizedVideos)
        .length;
    return Row(
      children: [
        IconButton(
          tooltip: 'Cancel selection',
          onPressed: () =>
              _updateBrowse(() => results.catalogueSelection = null),
          icon: const Icon(Icons.close_rounded),
        ),
        Expanded(child: Text('$selected selected')),
        FilledButton.tonalIcon(
          onPressed: selected == 0
              ? null
              : () => unawaited(_mergeCatalogueEpisodes(results, selection)),
          icon: const Icon(Icons.merge_type_rounded),
          label: const Text('Merge selected'),
        ),
      ],
    );
  }

  Future<void> _mergeCatalogueEpisodes(
    _VideoResults results,
    Set<String> selection,
  ) async {
    final catalogue = results.catalogue;
    final anchors = {
      for (final group in catalogue.groups)
        group.id: group.entries.first.track.id,
    };
    final destination = await _collectionDestination(
      results,
      exclude: uncategorizedVideos,
      moving: true,
      bulk: true,
    );
    if (destination == null || !mounted || !identical(_library, results)) {
      return;
    }
    final name = destination == 'new'
        ? await _collectionNameDialog('New collection')
        : null;
    if (!mounted ||
        !identical(_library, results) ||
        !identical(results.catalogueSelection, selection) ||
        (destination == 'new' && name == null)) {
      return;
    }

    final saved = results.pagedCatalogue;
    final engine = results.engine;
    final ids = selection.toList();
    final routed = saved == null || engine == null
        ? null
        : await _catalogueGroupsForMedia(results, saved, engine, ids);
    if (!_isCurrentCatalogue(results) ||
        !identical(results.catalogueSelection, selection) ||
        !identical(saved, results.pagedCatalogue)) {
      return;
    }
    final episodes = ids.where((id) =>
        (routed == null ? results.catalogue.groupId(id) : routed[id]) ==
            uncategorizedVideos).toList();
    if (episodes.isEmpty) return;
    String? group;
    if (name != null) {
      group = VideoCatalogueEdits.newCollectionId();
    } else if (saved != null && engine != null) {
      final members = await engine.memberIds(destination, limit: 1);
      if (!_isCurrentCatalogue(results) ||
          !identical(results.catalogueSelection, selection) ||
          !identical(saved, results.pagedCatalogue)) {
        return;
      }
      if (members?.isNotEmpty == true) group = destination;
    } else {
      group = results.catalogue.group(destination)?.id ??
          results.catalogue.groupId(anchors[destination] ?? '');
    }
    if (group == null || group == uncategorizedVideos) {
      _notice('That collection is no longer available.');
      return;
    }
    await _saveCatalogue(results, () {
      final edits = results.catalogue.edits;
      if (name != null) edits.rename(group!, name);
      for (final id in episodes) {
        edits.assign(id, group);
      }
      results.catalogueSelection = null;
    });
  }

  Future<Map<String, String>?> _catalogueGroupsForMedia(
    _VideoResults results,
    _PagedVideoCatalogue saved,
    VideoCatalogueEngine engine,
    List<String> ids,
  ) async {
    final groups = <String, String>{};
    for (var offset = 0; offset < ids.length; offset += 128) {
      final next = math.min(ids.length, offset + 128);
      final batch = await engine.collectionIdsForMedia(ids.sublist(offset, next));
      if (batch == null ||
          !_isCurrentCatalogue(results) ||
          !identical(saved, results.pagedCatalogue)) {
        return null;
      }
      groups.addAll(batch);
    }
    return groups;
  }

  Widget _collectionMenu(
    _VideoResults results,
    VideoCatalogueGroup group, {
    VideoCatalogueEntry? film,
  }) => AuralisPopupMenu<_CollectionAction>(
    tooltip: 'Collection actions',
    itemBuilder: (_) => [
      if (film != null)
        const PopupMenuItem(
          value: _CollectionAction.video,
          child: AuralisMenuRow(title: 'Video actions'),
        ),
      if (widget.channelMetadata != null)
        const PopupMenuItem(
          value: _CollectionAction.metadata,
          child: AuralisMenuRow(title: 'Change metadata'),
        ),
      const PopupMenuItem(
        value: _CollectionAction.rename,
        child: AuralisMenuRow(title: 'Rename collection'),
      ),
      const PopupMenuItem(
        value: _CollectionAction.merge,
        child: AuralisMenuRow(title: 'Merge into another collection'),
      ),
      if (group.entries.length > 1)
        const PopupMenuItem(
          value: _CollectionAction.split,
          child: AuralisMenuRow(title: 'Split collection'),
        ),
      if (group.pinned != null)
        const PopupMenuItem(
          value: _CollectionAction.resetMetadata,
          child: AuralisMenuRow(title: 'Use automatic metadata'),
        ),
    ],
    onSelected: (action) {
      if (action == _CollectionAction.video && film != null) {
        unawaited(
          _showVideoActions(
            film.track,
            onMove: () => _moveCatalogueVideo(results, film),
          ),
        );
      } else {
        unawaited(_editCollection(results, group, action));
      }
    },
    child: const Padding(
      padding: EdgeInsets.all(12),
      child: Icon(Icons.more_vert_rounded),
    ),
  );

  Future<void> _editCollection(
    _VideoResults results,
    VideoCatalogueGroup group,
    _CollectionAction action,
  ) async {
    final edits = results.catalogue.edits;
    switch (action) {
      case _CollectionAction.video:
        return;
      case _CollectionAction.metadata:
        final repository = widget.channelMetadata;
        if (repository == null) return;
        final choice = await showChannelTitlePicker(
          context,
          repository: repository,
          query: group.name,
          selected: _catalogueTitle(results, group),
          metadataSources: results.metadataSources,
          initialKind: group.type == CatalogueType.film
              ? MetadataKind.movie
              : MetadataKind.any,
        );
        if (choice == null || !mounted || !identical(results, _library)) return;
        final title = await repository.titleDetails(choice);
        unawaited(repository.cacheTitleArtwork(title));
        await _saveCatalogue(
          results, () => edits.setTitle(group.id, title),
          metadataEdit: (group.id, 'title'),
        );
        if (results.catalogue.group(group.id) case final updated?) {
          unawaited(_loadCatalogueDetails(results, updated));
        }
      case _CollectionAction.rename:
        final name = await _collectionNameDialog(
          'Rename collection',
          initial: group.name,
        );
        if (name != null) {
          await _saveCatalogue(
            results,
            () => edits.rename(group.id, name),
            metadataEdit: (group.id, 'name'),
          );
        }
      case _CollectionAction.merge:
        final target = await _collectionDestination(
          results,
          exclude: group.id,
          moving: false,
        );
        if (target != null) {
          await _saveCatalogue(results, () {
            edits.merge(group.id, target);
            results.cataloguePage = target;
          });
        }
      case _CollectionAction.split:
        final selection = await showAuralisDialog<(String, Set<String>)>(
          context: context,
          builder: (_) => _SplitVideoCollection(group),
        );
        if (selection != null) {
          await _saveCatalogue(results, () {
            final id = VideoCatalogueEdits.newCollectionId();
            edits.rename(id, selection.$1);
            for (final video in selection.$2) {
              edits.assign(video, id);
            }
            results.cataloguePage = id;
          });
        }
      case _CollectionAction.resetMetadata:
        await _saveCatalogue(
          results,
          () => edits.setTitle(group.pinnedSourceId ?? group.id, null),
          metadataEdit: (group.id, 'title'),
          resetPin: group.pinnedSourceId,
        );
        if (results.catalogue.group(group.id) case final updated?) {
          unawaited(_loadCatalogueDetails(results, updated));
        }
    }
  }

  Future<void> _identifyCatalogueVideo(
    _VideoResults results,
    VideoCatalogueEntry entry,
  ) async {
    final repository = widget.channelMetadata;
    if (repository == null) return;
    final choice = await showChannelTitlePicker(
      context,
      repository: repository,
      query: entry.displayTitle,
      metadataSources: results.metadataSources,
      initialKind: entry.type == CatalogueType.film
          ? MetadataKind.movie
          : MetadataKind.any,
    );
    if (choice == null || !mounted || !identical(results, _library)) return;
    final title = await repository.titleDetails(choice);
    if (!mounted ||
        !identical(results, _library) ||
        widget.channelMetadata != repository ||
        results.catalogue.groupId(entry.track.id) != uncategorizedVideos) {
      return;
    }

    final paged = results.pagedCatalogue;
    final engine = results.engine;
    final indexed = paged == null || engine == null
        ? null
        : await _indexedProviderCollection(results, paged, engine, title.key);
    if (!_isCurrentCatalogue(results) ||
        widget.channelMetadata != repository ||
        !identical(paged, results.pagedCatalogue)) {
      return;
    }
    (String, bool)? existing;
    if (indexed != null) {
      existing = indexed.$1;
      if (await engine?.collectionIdForMedia(entry.track.id) != uncategorizedVideos ||
          !_isCurrentCatalogue(results) ||
          !identical(paged, results.pagedCatalogue)) {
        return;
      }
    } else {
      if (!await _materializePagedCatalogue(results) ||
          !_isCurrentCatalogue(results) ||
          results.catalogue.groupId(entry.track.id) != uncategorizedVideos) {
        return;
      }
      final matches = results.catalogue.groups
          .where((group) => _catalogueTitle(results, group)?.key == title.key)
          .take(2)
          .toList();
      if (matches.length == 1) {
        existing = (matches.single.id, matches.single.pinned != null);
      }
    }
    final id = existing?.$1 ?? VideoCatalogueEdits.newCollectionId();
    await _saveCatalogue(results, () {
      final edits = results.catalogue.edits;
      if (existing?.$2 != true) edits.setTitle(id, title);
      edits.assign(entry.track.id, id);
    });
    unawaited(repository.cacheTitleArtwork(title));
  }

  Future<((String, bool)?,)?> _indexedProviderCollection(
    _VideoResults results,
    _PagedVideoCatalogue saved,
    VideoCatalogueEngine engine,
    String key,
  ) async {
    (String, bool)? match;
    var offset = 0;
    while (_isCurrentCatalogue(results) && identical(saved, results.pagedCatalogue)) {
      final window = await engine.catalogueLabels(offset);
      if (window == null ||
          !_isCurrentCatalogue(results) ||
          !identical(saved, results.pagedCatalogue)) {
        return null;
      }
      final (total, posters) = window;
      for (final poster in posters) {
        final title = poster.pinned ?? poster.recognized ?? results.catalogueTitles[poster.id];
        if (title?.key != key) continue;
        if (match != null) return (null,);
        match = (poster.id, poster.pinned != null);
      }
      offset += posters.length;
      if (posters.isEmpty || (total != null && offset >= total)) return (match,);
    }
    return null;
  }

  Future<void> _moveCatalogueVideo(
    _VideoResults results,
    VideoCatalogueEntry entry,
  ) async {
    final destination = await _collectionDestination(
      results,
      exclude: results.catalogue.groupId(entry.track.id),
      moving: true,
    );
    if (destination == null || !mounted || !identical(results, _library)) {
      return;
    }
    final name = destination == 'new'
        ? await _collectionNameDialog('New collection')
        : null;
    if (destination == 'new' && name == null) return;
    await _saveCatalogue(results, () {
      final edits = results.catalogue.edits;
      if (name != null) {
        final id = VideoCatalogueEdits.newCollectionId();
        edits.rename(id, name);
        edits.assign(entry.track.id, id);
      } else {
        edits.assign(
          entry.track.id,
          destination == 'automatic' ? null : destination,
        );
      }
    });
  }

  Future<String?> _collectionDestination(
    _VideoResults results, {
    required String? exclude,
    required bool moving,
    bool bulk = false,
  }) async {
    final nativeGroups = await _nativeCollectionDestinations(results, exclude);
    if (!_isCurrentCatalogue(results)) return null;
    List<(String, String)> groups;
    if (nativeGroups != null) {
      groups = nativeGroups;
    } else {
      if (!await _materializePagedCatalogue(results) ||
          !_isCurrentCatalogue(results)) {
        return null;
      }
      groups = [
        for (final group in results.catalogue.groups)
          if (group.id != exclude)
            (
              group.id,
              _catalogueName(results, group, _catalogueTitle(results, group)),
            ),
      ];
    }
    groups.sort((a, b) => a.$2.toLowerCase().compareTo(b.$2.toLowerCase()));
    if (!mounted) return null;
    return showAuralisDialog<String>(
      context: context,
      builder: (dialog) => _CatalogueDestination(
        moving: moving,
        bulk: bulk,
        groups: groups,
        exclude: exclude,
      ),
    );
  }

  Future<List<(String, String)>?> _nativeCollectionDestinations(
    _VideoResults results,
    String? exclude,
  ) async {
    final paged = results.pagedCatalogue;
    final engine = results.engine;
    if (paged?.hasPosters != true || engine == null) return null;
    final groups = <(String, String)>[];
    var offset = 0;
    while (_isCurrentCatalogue(results) && identical(paged, results.pagedCatalogue)) {
      final window = await engine.catalogueLabels(offset);
      if (!_isCurrentCatalogue(results) || !identical(paged, results.pagedCatalogue)) return null;
      if (window == null) return null;
      final (total, posters) = window;
      for (final poster in posters) {
        if (poster.id == exclude) continue;
        groups.add((
          poster.id,
          stripVideoListNumber(
            poster.manualName ??
                poster.pinned?.title ??
                poster.recognized?.title ??
                results.catalogueTitles[poster.id]?.title ??
                poster.name,
          ),
        ));
      }
      offset += posters.length;
      if (posters.isEmpty || (total != null && offset >= total)) return groups;
    }
    return null;
  }

  Future<String?> _collectionNameDialog(String title, {String initial = ''}) =>
      showAuralisDialog<String>(
        context: context,
        builder: (_) => _CatalogueNameDialog(title, initial),
      );
}

class _CataloguePoster extends StatefulWidget {
  const _CataloguePoster({
    super.key,
    required this.onVisible,
    required this.onOpen,
    required this.artwork,
    required this.title,
    required this.facts,
    required this.watched,
    required this.total,
    required this.episodes,
    required this.progress,
  });

  final VoidCallback onVisible, onOpen;
  final Widget artwork;
  final String title, facts;
  final int watched, total, episodes;
  final double progress;

  @override
  State<_CataloguePoster> createState() => _CataloguePosterState();
}

class _CataloguePosterState extends State<_CataloguePoster> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onVisible();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final total = widget.total;
    final watched = widget.watched;
    final count = widget.episodes == 0 ? total : widget.episodes;
    final unit = widget.episodes == 0 ? 'video' : 'episode';
    return Material(
      color: colors.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onOpen,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  widget.artwork,
                  if (widget.progress > 0)
                    Positioned(
                      bottom: 0,
                      left: 0,
                      right: 0,
                      child: LinearProgressIndicator(
                        value: widget.progress,
                        minHeight: 4,
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    widget.facts,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(
                    watched > 0
                        ? '$watched/$total watched'
                        : '${widget.progress > 0 ? 'In progress · ' : ''}$count $unit${count == 1 ? '' : 's'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CatalogueNameDialog extends StatefulWidget {
  const _CatalogueNameDialog(this.title, this.initial);
  final String title, initial;

  @override
  State<_CatalogueNameDialog> createState() => _CatalogueNameDialogState();
}

class _CatalogueNameDialogState extends State<_CatalogueNameDialog> {
  late String _name = widget.initial.trim();

  @override
  Widget build(BuildContext context) => AuralisDialog(
    title: Text(widget.title),
    icon: Icons.edit_outlined,
    content: TextFormField(
      initialValue: widget.initial,
      autofocus: true,
      maxLength: 80,
      onChanged: (value) => setState(() => _name = value.trim()),
      decoration: const InputDecoration(labelText: 'Collection title'),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _name.isEmpty ? null : () => Navigator.pop(context, _name),
        child: const Text('Save'),
      ),
    ],
  );
}

class _CatalogueDestination extends StatefulWidget {
  const _CatalogueDestination({
    required this.moving,
    required this.bulk,
    required this.groups,
    required this.exclude,
  });
  final bool moving, bulk;
  final List<(String, String)> groups;
  final String? exclude;

  @override
  State<_CatalogueDestination> createState() => _CatalogueDestinationState();
}

class _CatalogueDestinationState extends State<_CatalogueDestination> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final groups = widget.groups
        .where((group) => group.$2.toLowerCase().contains(_query))
        .toList();
    final choices = [
      if (widget.moving && _query.isEmpty) ...[
        ('new', 'New collection'),
        if (!widget.bulk) ...[
          ('automatic', 'Automatic classification'),
          (uncategorizedVideos, 'Uncategorized'),
        ],
      ],
      ...groups,
    ];
    return AuralisDialog(
      title: Text(
        widget.moving && !widget.bulk ? 'Move video' : 'Merge into collection',
      ),
      icon: widget.moving
          ? Icons.drive_file_move_outline
          : Icons.merge_type_rounded,
      scrollable: false,
      content: LayoutBuilder(
        builder: (context, box) => SizedBox(
          height: math.min(360, box.maxHeight),
          child: Column(
            children: [
              TextField(
                onChanged: (query) =>
                    setState(() => _query = query.toLowerCase().trim()),
                decoration: const InputDecoration(
                  labelText: 'Find a collection',
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: choices.length,
                  itemBuilder: (context, index) {
                    final (id, label) = choices[index];
                    return ListTile(
                      title: Text(label),
                      enabled: id != widget.exclude,
                      onTap: () => Navigator.pop(context, id),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

class _SplitVideoCollection extends StatefulWidget {
  const _SplitVideoCollection(this.group);
  final VideoCatalogueGroup group;

  @override
  State<_SplitVideoCollection> createState() => _SplitVideoCollectionState();
}

class _SplitVideoCollectionState extends State<_SplitVideoCollection> {
  final _selected = <String>{};
  String _name = '';
  late final _rows = widget.group.entries.toList()
    ..sort(compareCatalogueEpisodes);

  @override
  Widget build(BuildContext context) => AuralisDialog(
    title: const Text('Split collection'),
    icon: Icons.call_split_rounded,
    scrollable: false,
    content: LayoutBuilder(
      builder: (context, box) => SizedBox(
        height: math.min(360, box.maxHeight),
        child: Column(
          children: [
            TextField(
              maxLength: 80,
              onChanged: (value) => setState(() => _name = value.trim()),
              decoration: const InputDecoration(
                labelText: 'New collection title',
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: _rows.length,
                itemBuilder: (context, index) {
                  final entry = _rows[index];
                  final id = entry.track.id;
                  return CheckboxListTile(
                    title: Text(
                      entry.displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    value: _selected.contains(id),
                    onChanged: (selected) => setState(() {
                      if (selected == true) {
                        _selected.add(id);
                      } else {
                        _selected.remove(id);
                      }
                    }),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed:
            _name.isEmpty ||
                _selected.isEmpty ||
                _selected.length == _rows.length
            ? null
            : () => Navigator.pop(context, (_name, _selected)),
        child: const Text('Split'),
      ),
    ],
  );
}
