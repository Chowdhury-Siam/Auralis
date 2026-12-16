import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show compute, listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:media_kit_video/media_kit_video.dart' show VideoController;

import 'models.dart';
import 'native/core.dart';
import 'native/library_queue.dart';
import 'native/video_publication.dart';
import 'channel_metadata.dart';
import 'channel_metadata_view.dart';
import 'library_widgets.dart';
import 'discovery_widgets.dart';
import 'app_navigation.dart';
import 'app_motion.dart';
import 'app_popups.dart';
import 'app_theme.dart';
import 'library_content.dart';
import 'player.dart';
import 'preference_widgets.dart';
import 'telegram/stream_proxy.dart';
import 'telegram/telegram_service.dart';
import 'telegram/library_index_cache.dart';
import 'telegram_downloads.dart';
import 'device_library.dart';
import 'video_playback.dart';
import 'video_anime.dart';
import 'video_catalogue.dart';
import 'video_channel_editions.dart';
import 'video_episode_title.dart';
import 'video_playback_data.dart';
import 'video_library.dart';

part 'video_home.dart';
part 'video_browse.dart';
part 'video_catalogue_view.dart';

class TelegramVideoView extends StatefulWidget {
  const TelegramVideoView({
    super.key,
    required this.telegram,
    required this.music,
    this.createVideoController,
    this.createStreamProxy,
    this.onMusic,
    this.channelMetadata,
    this.onSettings,
    this.onConnect,
  });

  final TelegramService telegram;
  final ChannelMetadataRepository? channelMetadata;
  final PlayerController music;
  final VideoController Function()? createVideoController;
  final TelegramStreamProxy Function()? createStreamProxy;
  final VoidCallback? onMusic, onSettings, onConnect;

  @override
  State<TelegramVideoView> createState() => _TelegramVideoViewState();
}

class _VideoRescan {
  final seen = <String>{};
  final replacements = <String, Track>{};
}

class _PagedVideoCatalogue {
  _PagedVideoCatalogue(
    this.relations, {
    required this.hasPosters,
    required this.nativeExplicit,
    required this.mixed,
    this.plainTitles = false,
    this.plainSingleSeason = false,
  });

  final Map<String, AnimeEditions> relations;
  final bool hasPosters;
  final bool nativeExplicit;
  final bool mixed;
  final bool plainTitles;
  final bool plainSingleSeason;
  final posterPages = <int, List<VideoCataloguePoster>>{};
  (VideoPlaybackData, int, int)? playbackKey;

  VideoCataloguePoster? poster(String id) {
    for (final page in posterPages.values) {
      for (final row in page) {
        if (row.id == id) return row;
      }
    }
    return null;
  }

  final pages = <int, List<String>>{};
  final posters = <String, (VideoCatalogueGroup, ChannelTitle?)>{};
  var pendingPages = <int>{};
  final pendingPosters = <String>{};
  (_CatalogueSort, CatalogueType?, String)? filter;
  int? total;
  String? opening;
  int members = 0;

  void rememberPoster(VideoCatalogueGroup group, ChannelTitle? title) {
    members += group.entries.length;
    posters[group.id] = (group, title);
    while (posters.length > 64 || (posters.length > 24 && members > 4096)) {
      members -= posters.remove(posters.keys.first)!.$1.entries.length;
    }
  }
}

class _VideoResults {
  final pendingNativeChanges = <String, Track?>{};
  bool pendingPublicationRefresh = false;
  bool pendingPublicationDeletion = false;
  Future<void>? flushingNativeChanges;

  bool get hasPendingNativeChanges =>
      pendingPublicationRefresh || pendingNativeChanges.isNotEmpty;

  _VideoResults(this.channel, this.metadata, VideoCatalogueEdits edits)
    : metadataSources = edits.metadataSources,
      workerEditsRevision = edits.content.settings.catalogueEditsRevision,
      catalogue = VideoCatalogueIndex(edits);

  final MusicChat channel;
  final MetadataSources metadataSources;
  VideoCatalogueIndex catalogue;
  VideoCatalogueEngine? engine;
  VideoCatalogueEngine? startingEngine;
  Future<void> _catalogueWrites = Future.value();
  int workerEditsRevision;
  Timer? cataloguePublishTimer;
  Timer? catalogueSaveTimer;
  (String, int, int)? catalogueSaved;
  bool catalogueOrdering = false;
  _PagedVideoCatalogue? pagedCatalogue;
  Future<bool>? materializingCatalogue;

  Future<void> writeCatalogue(Future<void> Function() write) {
    final task = _catalogueWrites.then((_) => write());
    _catalogueWrites = task.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return task;
  }

  void disposeCatalogue() {
    clearCatalogueRetries();
    cataloguePublishTimer?.cancel();
    catalogueSaveTimer?.cancel();
    catalogueScrollIdle?.cancel();
    startingEngine?.close();
    engine?.close();
  }

  final cataloguePreviews = <String, Future<ChannelTitle?>>{};
  final catalogueTitles = <String, ChannelTitle>{};
  final catalogueTitleUpdates = <String, ChannelTitle>{};
  final catalogueRelationUpdates = <String, AnimeEditions>{};
  final catalogueRelationQueue = <String, ChannelTitle>{};
  final cataloguePriorityRelations = <String>{};
  final catalogueRelationSeen = <String>{};
  bool catalogueRelationsWorking = false;
  final cataloguePending = <String>{};
  final catalogueArtworkPending = <String>{};
  final catalogueArtworkAttempted = <String>{};
  final catalogueFamilyArtwork = <String>{};
  final catalogueArtworkQueue = <String, (ChannelTitle?, Track?)>{};
  final catalogueRetryAttempts = <(bool, String), int>{};
  final catalogueRetryQueues = <int, Map<(bool, String), ChannelTitle?>>{};
  final catalogueRetryTimers = <int, Timer>{};
  final catalogueFailedRelations = <String, ChannelTitle>{};
  String? catalogueRelationInFlight;
  Timer? editionRetry;
  int editionRetryAttempts = 0;
  void clearCatalogueRetries() {
    for (final timer in catalogueRetryTimers.values) {
      timer.cancel();
    }
    catalogueRetryTimers.clear();
    catalogueRetryQueues.clear();
    catalogueRetryAttempts.clear();
    catalogueFailedRelations.clear();
    editionRetry?.cancel();
    editionRetry = null;
    editionRetryAttempts = 0;
  }

  int? catalogueArtworkCount;
  final catalogueEditions = <String, VideoEditionGroups>{};
  final catalogueDetails = <String, (String, int, int, int)>{};
  int catalogueDetailsRevision = 0;
  final catalogueEditionAnchors = <String, String>{};
  bool catalogueWorking = false;
  bool catalogueArtworkWorking = false;
  bool catalogueScrolling = false;
  Timer? catalogueScrollIdle;
  bool catalogueUpdateScheduled = false;
  bool mixedDuringRefresh = false;
  String? cataloguePage;
  Set<String>? catalogueSelection;
  bool catalogueSearchOpen = false;
  CatalogueType? catalogueFilter;
  _CatalogueSort catalogueSort = _CatalogueSort.title;
  int catalogueMetadataRevision = 0;
  ({
    (VideoCatalogueIndex, int, int, CatalogueType?, _CatalogueSort, String, int)
    key,
    List<VideoCatalogueGroup> groups,
  })?
  catalogueOrder;
  final catalogueOptions =
      <
        String,
        ({
          (VideoCatalogueGroup, ChannelTitle?, VideoEditionGroups?) key,
          List<_CatalogueEdition> options,
        })
      >{};
  bool get mixed =>
      pagedCatalogue?.mixed ??
      (catalogue.mixed ||
          (loading &&
              mixedDuringRefresh &&
              catalogue.mode == VideoChannelMode.automatic));
  Future<MetadataMatch>? metadata;
  Map<String, Track> videos = <String, Track>{};
  int catalogueMediaRevision = 0;
  _VideoRescan? rescan;
  Track? latest;
  final cursors = <bool, int>{false: 0, true: 0};
  List<Track>? sorted;
  VideoPublicationOrder? publicationOrder;
  VideoSeriesView? nativeSeries;
  VideoPublicationOrder? nativeEditionOrder;
  int seriesGeneration = 0;
  bool preparingSeries = false;
  Future<void>? seriesPreparation;
  LibrarySort? sortOrder;
  MetadataMatch? editionMatch;
  Map<String, AnimeEditions> editionRelations = const {};
  List<ChannelTitle> editionTitles = const [];
  VideoEditionGroups? editionGroups;
  VideoEditionGroups? checkedEditions;
  ({Set<int> seasons, Set<String> names})? editionRequest;
  String? editionAnchor;
  ({
    List<Track> sorted,
    VideoEditionGroups groups,
    String key,
    List<Track> videos,
  })?
  _editionSelection;

  List<Track> videosForEdition(
    List<Track> sorted,
    VideoEditionGroups groups,
    String key,
    String? ungroupedKey,
  ) {
    final cached = _editionSelection;
    if (cached != null &&
        identical(cached.sorted, sorted) &&
        cached.groups == groups &&
        cached.key == key) {
      return cached.videos;
    }
    final selected = groups.editions.length == 1 &&
            groups.editions.single.key == key &&
            groups.byVideo.length == sorted.length
        ? sorted
        : List<Track>.unmodifiable(
            sorted.where(
              (video) => (groups.byVideo[video.id]?.key ?? ungroupedKey) == key,
            ),
          );
    _editionSelection = (
      sorted: sorted,
      groups: groups,
      key: key,
      videos: selected,
    );
    return selected;
  }

  List<Track> sortedVideos(
    VideoPlaybackData data,
    String Function(VideoSource) displayTitle,
  ) {
    final order = data.librarySort;
    if (sortOrder != order) {
      sorted = null;
      sortOrder = order;
    }
    if (order != LibrarySort.duration) {
      return sorted ??= sortVideoLibrary(
        videos.values,
        order,
        displayTitle: (video) => displayTitle(VideoSource.telegram(video)),
      );
    }
    if (sorted case final cached?) return cached;
    final durations = {
      for (final track in videos.values)
        track: data.durationOf(VideoSource.telegram(track)),
    };
    return sorted = videos.values.toList()
      ..sort((a, b) {
        final left = durations[a]!, right = durations[b]!;
        final byDuration = left == Duration.zero || right == Duration.zero
            ? (left == Duration.zero ? 1 : 0).compareTo(
                right == Duration.zero ? 1 : 0,
              )
            : left.compareTo(right);
        return byDuration == 0 ? LibrarySort.title.compare(a, b) : byDuration;
      });
  }

  bool recentPending = true;
  bool get hasMore => recentPending || cursors.isNotEmpty;
  bool loading = false;
  bool failed = false;
}

class _TelegramVideoViewState extends State<TelegramVideoView>
    with WidgetsBindingObserver {
  TelegramService get _telegram => widget.telegram;
  final _search = TextEditingController();
  final _browseSearchFocus = FocusNode();
  final _catalogueSearchController = TextEditingController();
  final _catalogueSearchFocus = FocusNode();
  bool _browseSearchOpen = false;
  final _videoCounts = <int, int>{};
  final _videoMetadata =
      <int, ({Future<MetadataMatch> future, MetadataMatch? match})>{};
  final _animeEpisodeEditions = <AnimeEpisodeQuery, AnimeEpisodeEdition?>{};
  var _pendingAnimeEditions = <AnimeEpisodeQuery>{};
  final _episodeChanges = ValueNotifier(0);
  final _historyCovers = <String, Future<String?>>{};
  final _durationLookups = <(String, int?, int), Future<Duration?>>{};
  final _durationWorkers = List.generate(2, (_) => Future<void>.value());
  int _nextDurationWorker = 0, _durationSession = 0;
  Timer? _saveDurations;
  late final TelegramStreamProxy _proxy;
  late final bool Function(int) _previousStreaming, _isStreaming;
  late final bool Function(int) _previousPreloading, _isPreloading;
  late final bool Function() _previousActive, _hasActiveStream;
  late bool _ready, _connected;
  late final StreamSubscription<MusicChange> _committedVideoSubscription;
  late final StreamSubscription<int?> _videoSyncProblemsSubscription;
  late final StreamSubscription<TelegramVideoPost> _postSubscription;
  _VideoResults? _library;
  int? _checkedSavedChannel;
  bool _showSearchChannel = false;
  bool _channelSetupOpen = false;
  bool _deletingBrowseChannel = false;
  int? _browseFolderId;
  Future<bool>? _browseFolderLoad;
  int _tab = 0;
  int _libraryCollection = 0;
  static const _collections = [
    ('Library', Icons.video_library_rounded),
    ('History', Icons.history_rounded),
  ];
  bool _openingPlayer = false, _videoMinimized = false;
  List<VideoSource>? _playbackSources;
  int _playbackIndex = 0, _playbackSelection = 0;
  List<Track>? _playbackLibraryOrder;
  Future<void> _playbackRelease = Future<void>.value();
  Future<void>? _closingPlayer;

  bool get _showingPlayer => _playbackSources != null && !_videoMinimized;

  List<MusicChat> get _channels =>
      {
            for (final channel in widget.music.settings.selectedChannels)
              channel.id: channel,
            for (final channel in _telegram.channels) channel.id: channel,
          }.values
          .where(
            (channel) => !widget.music.settings.hiddenVideoChannelIds.contains(
              channel.id,
            ),
          )
          .toList();

  @override
  void initState() {
    super.initState();
    _proxy =
        widget.createStreamProxy?.call() ??
        TelegramStreamProxy(
          _telegram.request,
          readPart: _telegram.readPlaybackPart,
          jobs: _telegram.application?.jobs,
          releaseAudio: _telegram.releaseAudio,
          videoCache: _telegram.videoStreamCache,
          cancelPreload: _telegram.cancelVideoPreload,
        );
    _previousStreaming = _telegram.isStreaming;
    _previousPreloading = _telegram.isPreloading;
    _isPreloading = (id) => _proxy.isPreloading(id) || _previousPreloading(id);
    _telegram.isPreloading = _isPreloading;
    _previousActive = _telegram.hasActiveStream;
    _isStreaming = (id) => _proxy.isStreaming(id) || _previousStreaming(id);
    _hasActiveStream = () =>
        _proxy.hasActiveSource || _proxy.hasPreload || _previousActive();
    _telegram.isStreaming = _isStreaming;
    _telegram.hasActiveStream = _hasActiveStream;
    _ready = _telegram.ready;
    _connected = _telegram.connection == 'Connected';
    WidgetsBinding.instance.addObserver(this);
    _telegram.addListener(_authorizationChanged);
    widget.channelMetadata?.tmdbChanges.addListener(_tmdbChanged);
    widget.music.viewChanges.addListener(_catalogueSettingsChanged);
    _committedVideoSubscription = _telegram.committedVideoChanges.listen(
      _onCommittedVideoChanges,
    );
    _videoSyncProblemsSubscription = _telegram.videoSyncProblems.listen((chat) {
      if (mounted &&
          _library != null &&
          (chat == null || _library!.channel.id == chat)) {
        setState(() => _library!.failed = true);
      }
    });
    _postSubscription = _telegram.videoPosts.listen(_onVideoPost);
    _restoreLibraryChannel();
    if (_ready) unawaited(_refreshChannels());
  }

  @override
  void didUpdateWidget(covariant TelegramVideoView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.channelMetadata != widget.channelMetadata) {
      oldWidget.channelMetadata?.tmdbChanges.removeListener(_tmdbChanged);
      widget.channelMetadata?.tmdbChanges.addListener(_tmdbChanged);
      _invalidateMetadata();
    }
  }

  void _tmdbChanged() {
    if (!mounted) return;
    setState(_invalidateMetadata);
    if (_library case final results?) _reloadActiveCatalogue(results);
  }

  void _invalidateMetadata() {
    _videoMetadata.clear();
    _historyCovers.clear();
    _resetEpisodeEditions();
    if (_library case final results?) {
      results.catalogueTitles.clear();
      results.cataloguePreviews.clear();
      _resetCatalogueArtwork(results);
      results.catalogueDetails.clear();
      results.catalogueEditions.clear();
      results.sorted = null;
      _setEditionMatch(results, null);
      results.nativeSeries = null;
      results.nativeEditionOrder = null;
      _prepareSingleSeries(results);
      results.metadata = _readVideoMetadata(
        results.channel.id,
        widget.channelMetadata?.identifyFromSources(
          results.channel.id,
          results.channel.title,
          results.metadataSources,
        ),
      );
    }
  }

  void _restoreLibraryChannel() {
    if (!_ready || _library != null) return;
    final savedId = widget.music.settings.videoChannelId;
    if (savedId == null) return;
    final channel = _channels
        .where((channel) => channel.id == savedId)
        .firstOrNull;
    if (channel != null) {
      unawaited(_browseChannel(channel));
    } else if (_telegram.libraryIndex case final disk?
        when _checkedSavedChannel != savedId &&
            !widget.music.settings.hiddenVideoChannelIds.contains(savedId)) {
      _checkedSavedChannel = savedId;
      unawaited(() async {
        final header = await disk.readVideoHeader(savedId);
        final snapshot = header == null ? await disk.readVideo(savedId) : null;
        final title = header?.title ?? snapshot?.title;
        if (!mounted ||
            !_ready ||
            _library != null ||
            title == null ||
            !identical(disk, _telegram.libraryIndex) ||
            widget.music.settings.videoChannelId != savedId) {
          return;
        }
        await _browseChannel(MusicChat(savedId, title), snapshot: snapshot);
      }());
    }
  }

  void _authorizationChanged() {
    final connected = _telegram.connection == 'Connected';
    final returnedOnline = connected && !_connected;
    _connected = connected;
    if (_telegram.ready != _ready) {
      widget.channelMetadata?.trimVideoArtworkMemory();
      setState(() {
        _ready = _telegram.ready;
        _library?.disposeCatalogue();
        _library = null;
        _checkedSavedChannel = null;
        _showSearchChannel = false;
        _browseSearchOpen = false;
        _browseFolderId = null;
        _browseFolderLoad = null;
        _search.clear();
        _catalogueSearchController.clear();
        _videoCounts.clear();
        _videoMetadata.clear();
        _historyCovers.clear();
        _resetEpisodeEditions();
        ++_durationSession;
        _durationLookups.clear();
      });
      if (_ready) unawaited(_refreshChannels());
    }
    if (_browseFolderId != null &&
        !_telegram.chatFolders.any((folder) => folder.id == _browseFolderId)) {
      _selectBrowseFolder(null);
    }
    _restoreLibraryChannel();
    final results = _library;
    if (returnedOnline &&
        !_telegram.transport.schedulesReconnectRepairs &&
        _ready &&
        results != null &&
        !results.loading &&
        results.videos is VideoPublicationTracks &&
        _telegram.usesNativeVideoRepair) {
      unawaited(_rescanVideoLibrary(results));
    }
  }

  void _onCommittedVideoChanges(MusicChange change) {
    if (!mounted || !_ready) return;
    final results = _library;
    if (results == null || results.channel.id != change.chat) {
      if (_videoCounts.containsKey(change.chat)) {
        setState(() => _videoCounts.remove(change.chat));
      }
      return;
    }
    if (results.videos case final VideoPublicationTracks publication) {
      if (change.revision case final revision? when revision <= publication.revision) {
        return;
      }
      results.pendingPublicationRefresh = true;
      results.pendingPublicationDeletion |= change.removed.isNotEmpty;
    } else {
      for (final id in change.removed) {
        results.pendingNativeChanges[id] = null;
      }
      for (final track in change.tracks) {
        results.pendingNativeChanges[track.id] = track;
      }
    }
    if (!results.loading) unawaited(_flushCommittedVideos(results));
  }

  Future<void> _flushCommittedVideos(_VideoResults results) =>
      results.flushingNativeChanges ??= _drainCommittedVideos(results)
          .whenComplete(() => results.flushingNativeChanges = null);

  Future<void> _drainCommittedVideos(_VideoResults results) async {
    bool pending() => _isCurrentCatalogue(results) &&
        !results.loading &&
        results.hasPendingNativeChanges;
    try {
      while (pending()) {
        await results.writeCatalogue(() async {
          if (pending()) await _applyCommittedVideos(results);
        });
      }
    } catch (_) {
      if (_isCurrentCatalogue(results)) setState(() => results.failed = true);
    }
  }

  Future<void> _applyCommittedVideos(_VideoResults results) async {
    final publicationChanged = results.pendingPublicationRefresh;
    final publicationDeleted = results.pendingPublicationDeletion;
    final pending = Map.of(results.pendingNativeChanges);
    results.pendingPublicationRefresh = false;
    results.pendingPublicationDeletion = false;
    results.pendingNativeChanges.clear();
    if (results.videos case final VideoPublicationTracks publication) {
      final rebound = !publicationDeleted && !pending.values.contains(null) &&
          await _rebindSavedVideoCatalogue(results, publication);
      if (!_isCurrentCatalogue(results)) return;
      if (!rebound && results.pagedCatalogue?.nativeExplicit == true) {
        await _browseChannel(results.channel);
        return;
      }
      if (!rebound && !await _materializePagedCatalogue(results)) {
        throw StateError('Could not reconcile the changed Video publication.');
      }
      if (_isCurrentCatalogue(results)) _reloadActiveCatalogue(results);
      // Both paths read the effective publication, including later revisions.
      return;
    }
    if (publicationChanged) {
      // Materialization may have started before the latest repository commit.
      // Reopen the current publication instead of keeping stale track bodies.
      await _browseChannel(results.channel);
      return;
    }
    final upserts = <Track>[];
    final removed = <String>{};
    for (final entry in pending.entries) {
      final previous = results.videos[entry.key];
      if (entry.value case final track?) {
        if (previous == null || !_sameVideo(previous, track)) upserts.add(track);
      } else if (previous != null) {
        removed.add(entry.key);
      }
    }
    await _reconcileVideos(results, upserts, removed);
    if (_isCurrentCatalogue(results)) {
      setState(() => _videoCounts[results.channel.id] = results.videos.length);
      _reloadActiveCatalogue(results);
    }
  }

  void _onVideoPost(TelegramVideoPost post) {
    if (!mounted || !_ready) return;
    final library = _library;
    if (library != null &&
        library.channel.id == post.chatId &&
        library.videos is VideoPublicationTracks &&
        !library.failed &&
        _telegram.usesNativeVideoRepair &&
        post.fromMessageUpdate) {
      // The native writer emits this post after committing it.
      return;
    }
    final showPost =
        library != null &&
        library.channel.id == post.chatId &&
        !library.videos.containsKey(post.video.id);
    final invalidateCount =
        library?.channel.id != post.chatId &&
        _videoCounts.containsKey(post.chatId);
    if (!showPost && !invalidateCount) return;
    if (invalidateCount) setState(() => _videoCounts.remove(post.chatId));
    if (showPost) {
      library.rescan?.seen.add(post.video.id);
      unawaited(
        _addVideoPage(library, [post.video]).catchError((Object _) {
          if (_isCurrentCatalogue(library)) {
            setState(() => library.failed = true);
          }
        }),
      );
    }
  }

  Future<void> _browseChannel(
    MusicChat channel, {
    LibrarySnapshot? snapshot,
    String? catalogueAnchor,
  }) async {
    final settings = widget.music.settings;
    if (settings.hiddenVideoChannelIds.contains(channel.id)) {
      return;
    }
    if (_library != null && _library!.channel.id != channel.id) {
      unawaited(_proxy.preload(null));
    }
    final edits = VideoCatalogueEdits(PortableContent(settings), channel.id);
    final sources = edits.metadataSources;
    final previous = _library;
    if (previous?.channel.id == channel.id &&
        previous?.metadataSources != sources) {
      _videoMetadata.remove(channel.id);
      _resetEpisodeEditions();
    }
    final repository = widget.channelMetadata;
    final disk = _telegram.libraryIndex;
    Future<MetadataMatch>? metadata({required bool cachedOnly}) =>
        _readVideoMetadata(
          channel.id,
          cachedOnly
              ? repository?.identifySavedFromSources(channel.id, sources)
              : repository?.identifyFromSources(
                  channel.id,
                  channel.title,
                  sources,
                ),
        );
    final results = _VideoResults(
      channel,
      disk == null ? metadata(cachedOnly: false) : null,
      edits,
    )..loading = disk != null;
    if (_library?.channel.id == channel.id) {
      results.editionAnchor = _library?.editionAnchor;
      results.mixedDuringRefresh = _library!.mixed;
      results.catalogueFilter = _library?.catalogueFilter;
      results.catalogueSort = _library?.catalogueSort ?? _CatalogueSort.title;
      if (_library!.metadataSources == sources) {
        results.cataloguePage = _library?.cataloguePage;
        results.catalogueSearchOpen = _library!.catalogueSearchOpen;
        results.catalogueTitles.addAll(_library!.catalogueTitles);
        results.catalogueRelationUpdates.addAll(
          _library!.pagedCatalogue?.relations ??
              _library!.catalogue.animeRelations,
        );
        results.catalogueRelationSeen.addAll(
          results.catalogueRelationUpdates.entries
              .where((entry) => !entry.value.stale)
              .map((entry) => entry.key),
        );
        results.catalogueEditionAnchors.addAll(
          _library!.catalogueEditionAnchors,
        );
      } else {
        _catalogueSearchFocus.unfocus();
        _catalogueSearchController.clear();
      }
    } else {
      _catalogueSearchFocus.unfocus();
      _catalogueSearchController.clear();
    }
    setState(() {
      _library?.disposeCatalogue();
      _library = results;
    });
    if (disk != null) {
      final client = _telegram.transport;
      if (client.schedulesReconnectRepairs) {
        unawaited(client.watchMedia([(channel.id, channel.title)], video: true)
            .catchError((Object _) {}));
      }
      if (snapshot == null) {
        if (await _restoreSavedCatalogue(results, disk)) {
          if (!_isCurrentCatalogue(results)) return;
          if (results.cataloguePage case final page?
              when catalogueAnchor != null) {
            final destination = await results.engine?.collectionIdForMedia(
              catalogueAnchor,
            );
            if (!_isCurrentCatalogue(results)) return;
            if (destination != null &&
                destination != page &&
                page == results.cataloguePage) {
              setState(() {
                results.cataloguePage = destination;
                final edition = results.catalogueEditionAnchors.remove(page);
                results.catalogueEditionAnchors[destination] = edition ?? catalogueAnchor;
              });
            }
          }
          if (client.schedulesReconnectRepairs) {
            unawaited(client.watchMedia(
              [(channel.id, channel.title)],
              video: true,
              catchUp: true,
            ).catchError((Object _) {}));
          }
          results.metadata = metadata(cachedOnly: true);
          await _flushCommittedVideos(results);
          if (!_isCurrentCatalogue(results)) return;
          _reloadActiveCatalogue(results);
          _startCatalogueRelations(results);
          return;
        }
        if (!_isCurrentCatalogue(results)) return;
        var received = false;
        final batch = <Track>[];
        try {
          await for (final page in disk.videoPages(channel.id)) {
            if (!_isCurrentCatalogue(results) ||
                !identical(disk, _telegram.libraryIndex)) {
              return;
            }
            if (!received) {
              received = true;
              results.metadata = metadata(cachedOnly: true);
              results.cursors.clear();
              results.recentPending = false;
            }
            batch.addAll(page.tracks);
            final done = page.offset + page.tracks.length == page.total;
            if (done || page.offset == 0 || batch.length >= 4096) {
              await _addVideoPage(results, batch);
              batch.clear();
              if (!_isCurrentCatalogue(results)) return;
            }
            if (done) {
              setState(() {
                results.loading = false;
                _videoCounts[channel.id] = results.videos.length;
              });
              await _flushCommittedVideos(results);
              if (!_isCurrentCatalogue(results)) return;
              _reloadActiveCatalogue(results);
              return;
            }
          }
        } catch (_) {
          if (!_isCurrentCatalogue(results)) return;
          if (received) {
            final recovered = await disk.readVideo(channel.id);
            if (!_isCurrentCatalogue(results)) return;
            return recovered == null
                ? _rescanVideoLibrary(results..loading = false)
                : _browseChannel(channel, snapshot: recovered);
          }
        }
      }
      final cached = snapshot ?? await disk.readVideo(channel.id);
      if (!_isCurrentCatalogue(results)) return;
      results.metadata = metadata(cachedOnly: cached != null);
      if (cached != null) {
        results.cursors.clear();
        results.recentPending = false;
        try {
          await _addVideoPage(results, cached.tracks);
          if (!_isCurrentCatalogue(results)) return;
          setState(() {
            results.loading = false;
            _videoCounts[channel.id] = results.videos.length;
          });
          await _flushCommittedVideos(results);
          if (!_isCurrentCatalogue(results)) return;
          _reloadActiveCatalogue(results);
          return;
        } catch (_) {
          if (!_isCurrentCatalogue(results)) return;
          return _rescanVideoLibrary(results..loading = false);
        }
      }
      results.loading = false;
    }
    await _load(results);
  }

  String _catalogueRules(_VideoResults results, CataloguePortableEdits edits) {
    final repository = widget.channelMetadata;
    return videoCatalogueRules(
      edits,
      sources: results.metadataSources,
      providerRevision: repository?.tmdbCredential.updatedAt ?? 0,
      providerConfigured: repository?.tmdbConfigured ?? false,
      providersAvailable: repository != null,
    );
  }

  Future<bool> _restoreSavedCatalogue(
    _VideoResults results,
    LibraryIndexCache disk,
  ) async {
    if (!_isCurrentCatalogue(results)) {
      return false;
    }
    final engine = VideoCatalogueEngine(results.channel.id);
    results.startingEngine = engine;
    final editState = results.catalogue.edits;
    final revision = widget.music.settings.catalogueEditsRevision;
    final edits = editState.workerEdits();
    final rules = _catalogueRules(results, edits);
    final mode = editState.mode;
    final policy = editState.nativePolicy(
      edits,
      matches: results.catalogueTitles,
      relations: results.catalogueRelationUpdates,
    );
    bool active() =>
        _isCurrentCatalogue(results) &&
        identical(disk, _telegram.libraryIndex) &&
        revision == widget.music.settings.catalogueEditsRevision;
    try {
      final saved =
          await disk.hasCatalogueDatabase() &&
          await engine.hasSavedCatalogue(disk.catalogueDatabase, rules) == true;
      if (!active()) {
        return false;
      }
      var publication = saved
          ? await disk.videoPublication(results.channel.id)
          : await disk.buildVideoCatalogue(
              results.channel.id,
              rules,
              forceMixed: mode == VideoChannelMode.mixedMedia,
              policy: policy,
            );
      if (!active() || (!saved && publication == null)) return false;
      if (publication != null && publication.isNotEmpty) {
        var header = await engine.openPublicationCatalogue(
          disk.catalogueDatabase,
          rules,
          publication,
          edits,
        );
        if (!active()) return false;
        if (header == null && saved) {
          final updated = await disk.buildVideoCatalogue(
            results.channel.id,
            rules,
            forceMixed: mode == VideoChannelMode.mixedMedia,
            policy: policy,
          );
          if (!active()) return false;
          if (updated != null) {
            publication = updated;
            header = await engine.openPublicationCatalogue(
              disk.catalogueDatabase,
              rules,
              updated,
              edits,
            );
          }
        }
        if (!active()) return false;
        if (header != null && _catalogueRules(results, edits) == rules) {
          final projection = header;
          final currentPublication = publication;
          final order = await _prepareVideoPublicationOrder(
            results,
            currentPublication,
            projection.mixed,
            plainTitles: projection.plainTitles,
            plainSingleSeason: projection.plainSingleSeason,
          );
          if (!active() || _catalogueRules(results, edits) != rules) {
            return false;
          }
          setState(() {
            results.publicationOrder = order;
            results.engine = engine;
            results.workerEditsRevision = revision;
            results.catalogueTitles.addAll(projection.matches);
            results.cursors.clear();
            results.recentPending = false;
            results.loading = false;
            results.pagedCatalogue = _PagedVideoCatalogue(
              projection.relations,
              hasPosters: projection.hasPosters,
              nativeExplicit: projection.nativeExplicit,
              mixed: projection.mixed,
              plainTitles: projection.plainTitles,
              plainSingleSeason: projection.plainSingleSeason,
            );
            results.videos = currentPublication;
            results.latest = currentPublication.latest;
            results.catalogueSaved = (
              rules,
              results.catalogue.revision,
              results.catalogueMetadataRevision,
            );
            _videoCounts[results.channel.id] = currentPublication.length;
          });
          _prepareSingleSeries(results);
          return true;
        }
        // The native fingerprint already compared every grouping field. A
        // stale projection cannot be restored by reading the same rows in Dart.
        if (await engine.hasSavedCatalogue(
                  disk.catalogueDatabase,
                  rules,
                  fingerprint: publication.fingerprint,
                ) !=
                true ||
            !active()) {
          return false;
        }
      }
      final tracks = <Track>[];
      await for (final page in disk.videoPages(results.channel.id)) {
        if (!active()) return false;
        tracks.addAll(page.tracks);
      }
      if (tracks.isEmpty || !active()) return false;
      final header = await engine.openCatalogue(
        disk.catalogueDatabase,
        rules,
        tracks,
        edits,
      );
      final restored = header == null
          ? await engine.restoreCatalogue(
              disk.catalogueDatabase,
              rules,
              tracks,
              edits,
            )
          : null;
      if ((header == null && restored == null) ||
          !active() ||
          _catalogueRules(results, edits) != rules) {
        return false;
      }
      setState(() {
        results.engine = engine;
        results.workerEditsRevision = revision;
        results.catalogueTitles.addAll(header?.matches ?? restored!.matches);
        results.cursors.clear();
        results.recentPending = false;
        results.loading = false;
        if (header != null) {
          results.pagedCatalogue = _PagedVideoCatalogue(
            header.relations,
            hasPosters: header.hasPosters,
            nativeExplicit: header.nativeExplicit,
            mixed: header.mixed,
            plainTitles: header.plainTitles,
            plainSingleSeason: header.plainSingleSeason,
          );
          for (final track in tracks) {
            results.videos[track.id] = track;
            if (results.latest == null || track.date > results.latest!.date) {
              results.latest = track;
            }
          }
        } else {
          _addVideos(
            results,
            tracks,
            delta: restored!.delta,
            seed: true,
            relations: restored.relations,
          );
        }
        results.catalogueSaved = (
          rules,
          results.catalogue.revision,
          results.catalogueMetadataRevision,
        );
        _videoCounts[results.channel.id] = results.videos.length;
      });
      return true;
    } catch (_) {
      return false;
    } finally {
      if (identical(results.startingEngine, engine)) {
        results.startingEngine = null;
      }
      if (!identical(results.engine, engine)) engine.close();
    }
  }

  Future<bool> _materializePagedCatalogue(_VideoResults results) {
    if (results.pagedCatalogue == null) return Future.value(true);
    if (results.materializingCatalogue case final pending?) return pending;
    return results.materializingCatalogue = _materializeCatalogue(results)
        .whenComplete(() => results.materializingCatalogue = null);
  }

  Future<bool> _materializeCatalogue(_VideoResults results) async {
    if (results.videos is VideoPublicationTracks) {
      final disk = _telegram.libraryIndex;
      if (disk == null) return false;
      final tracks = <String, Track>{};
      Track? latest;
      var loaded = false;
      await for (final page in disk.videoPages(results.channel.id)) {
        if (!_isCurrentCatalogue(results) || !identical(disk, _telegram.libraryIndex)) {
          return false;
        }
        loaded = true;
        for (final track in page.tracks) {
          tracks[track.id] = track;
          if (latest == null || track.date > latest.date) latest = track;
        }
      }
      if (!loaded || !_isCurrentCatalogue(results)) return false;
      results.videos = tracks;
      results.nativeSeries = null;
      results.nativeEditionOrder = null;
      results.preparingSeries = false;
      results.latest = latest;
      _videoCounts[results.channel.id] = tracks.length;
    }
    final restored = await results.engine?.materializeCatalogue();
    if (!_isCurrentCatalogue(results)) return false;
    if (restored == null) {
      final recovered = await _recoverCatalogue(results);
      if (recovered && _isCurrentCatalogue(results)) {
        _updateBrowse(() => results.pagedCatalogue = null);
      }
      return recovered;
    }
    _updateBrowse(() {
      results.pagedCatalogue = null;
      _applyCatalogueDelta(
        results,
        restored.delta,
        seed: true,
        relations: restored.relations,
      );
    });
    return true;
  }

  void _scheduleCatalogueSave(_VideoResults results) {
    final disk = _telegram.libraryIndex;
    final engine = results.engine;
    if (disk == null ||
        engine == null ||
        results.pagedCatalogue != null ||
        results.loading ||
        results.hasMore ||
        results.failed ||
        !_isCurrentCatalogue(results)) {
      return;
    }
    final edits = results.catalogue.edits.workerEdits();
    final rules = _catalogueRules(results, edits);
    final version = (
      rules,
      results.catalogue.revision,
      results.catalogueMetadataRevision,
    );
    if (results.catalogueSaved == version) return;
    results.catalogueSaveTimer?.cancel();
    results.catalogueSaveTimer = Timer(const Duration(seconds: 1), () {
      results.catalogueSaveTimer = null;
      unawaited(
        results.writeCatalogue(() async {
          if (_isCurrentCatalogue(results) &&
              identical(results.engine, engine) &&
              identical(_telegram.libraryIndex, disk) &&
              !results.loading &&
              results.catalogue.revision == version.$2 &&
              results.catalogueMetadataRevision == version.$3 &&
              results.workerEditsRevision ==
                  widget.music.settings.catalogueEditsRevision &&
              _catalogueRules(results, edits) == rules &&
              await engine.saveCatalogue(disk.catalogueDatabase, rules) ==
                  true) {
            results.catalogueSaved = version;
          }
        }),
      );
    });
  }

  MetadataSources _metadataSourcesFor(int channel) {
    final library = _library;
    if (library?.channel.id == channel) return library!.metadataSources;
    return VideoCatalogueEdits(
      PortableContent(widget.music.settings),
      channel,
    ).metadataSources;
  }

  Future<MetadataMatch>? _readVideoMetadata(
    int channel,
    Future<MetadataMatch>? future,
  ) {
    if (future == null) return null;
    if (identical(_videoMetadata[channel]?.future, future)) return future;
    _videoMetadata[channel] = (
      future: future,
      match: _videoMetadata[channel]?.match,
    );
    unawaited(() async {
      MetadataMatch match;
      try {
        match = await future;
      } catch (_) {
        match = const MetadataMatch();
      }
      if (!mounted || !identical(_videoMetadata[channel]?.future, future)) {
        return;
      }
      _videoMetadata[channel] = (future: future, match: match);
      if (_library case final results? when results.channel.id == channel) {
        _setEditionMatch(results, match);
        _prepareSingleSeries(results);
      }
      _episodePresentationChanged();
    }());
    return future;
  }

  void _resetEpisodeEditions() {
    _animeEpisodeEditions.clear();
    _pendingAnimeEditions.clear();
    _pendingAnimeEditions = {};
  }

  void _episodePresentationChanged() {
    setState(() {
      final results = _library;
      if (results?.sortOrder == LibrarySort.title) {
        final previous = results!.sorted;
        results.sorted = null;
        final sources = _playbackSources;
        if (sources != null && sources is! VideoTrackQueue) {
          final sorted = _sortedVideos(results);
          if (!listEquals(previous, sorted)) _playbackLibraryOrder = sorted;
        }
      }
    });
    _episodeChanges.value++;
    if (_library case final results?) _cacheLibraryHomeArtwork(results);
  }

  void _savedVideoMetadata(int channel, String? channelName) {
    final repository = widget.channelMetadata;
    if (repository == null || _videoMetadata.containsKey(channel)) return;
    final sources = _metadataSourcesFor(channel);
    final saved = repository
        .identifySavedFromSources(channel, sources)
        .then<MetadataMatch>((match) {
          if (match.selected != null ||
              !mounted ||
              repository != widget.channelMetadata ||
              animeChannelName(channelName) == null ||
              _metadataSourcesFor(channel) != sources) {
            return match;
          }
          return repository.identifyFromSources(channel, channelName!, sources);
        });
    _readVideoMetadata(channel, saved);
  }

  bool _needsChannelEditions(
    _VideoResults results, {
    required bool plainSingleSeason,
  }) =>
      widget.channelMetadata != null &&
      !(plainSingleSeason &&
          results.metadataSources == MetadataSources.tmdb &&
          results.editionMatch?.selected == null);

  VideoPublicationOrder? _videoPublicationOrder(
    _VideoResults results,
    VideoPublicationTracks publication,
    bool mixed, {
    required bool plainTitles,
    required bool plainSingleSeason,
  }) {
    final data = widget.music.settings.videoPlayback;
    final sort = data.librarySort;
    if ((sort == LibrarySort.title || sort == LibrarySort.duration) &&
        publication.browseProtocol < 2) {
      return null;
    }
    if (mixed ||
        (sort == LibrarySort.title &&
            _needsChannelEditions(results, plainSingleSeason: plainSingleSeason)) ||
        !VideoPublicationOrder.supports(sort, plainTitles: plainTitles)) {
      return null;
    }
    final cached = results.publicationOrder;
    if (cached?.sortOrder == sort &&
        identical(cached?.publication, publication)) {
      return cached;
    }
    return VideoPublicationOrder(
      publication,
      sort,
      durations: sort == LibrarySort.duration
          ? data.libraryDurationOverrides(results.channel.id)
          : const {},
    );
  }

  Future<VideoPublicationOrder?> _prepareVideoPublicationOrder(
    _VideoResults results,
    VideoPublicationTracks publication,
    bool mixed, {
    required bool plainTitles,
    required bool plainSingleSeason,
  }) async {
    final order = _videoPublicationOrder(
      results,
      publication,
      mixed,
      plainTitles: plainTitles,
      plainSingleSeason: plainSingleSeason,
    );
    return order != null &&
            await order.prepare() &&
            _isCurrentCatalogue(results)
        ? order
        : null;
  }

  void _prepareSingleSeries(_VideoResults results) {
    final generation = ++results.seriesGeneration;
    final publication = results.videos;
    final paged = results.pagedCatalogue;
    if (publication is! VideoPublicationTracks ||
        publication.seriesProtocol < 1 ||
        paged == null ||
        paged.mixed ||
        results.metadataSources == MetadataSources.tmdb ||
        (results.editionMatch?.selected?.provider ?? 'AniList') != 'AniList' ||
        !(paged.plainTitles || paged.nativeExplicit) ||
        !_needsChannelEditions(results, plainSingleSeason: paged.plainSingleSeason)) {
      results
        ..nativeSeries = null
        ..nativeEditionOrder = null
        ..preparingSeries = false;
      return;
    }
    results.preparingSeries = true;
    final (:providers, :policy) = publishedVideoSeriesPolicy(
      results.channel,
      results.editionMatch,
      results.editionRelations,
      results.editionTitles,
    );
    final previous = results.seriesPreparation;
    final nextBuild = () async {
      await previous;
      if (!_isCurrentCatalogue(results) ||
          generation != results.seriesGeneration ||
          !identical(results.videos, publication)) {
        return;
      }
      VideoSeriesView? next;
      try {
        next = await VideoSeriesView.prepare(publication, providers, {
          ...policy, 'pins': results.catalogue.edits.seasonPins(),
        });
      } catch (_) {
        // The compatibility view can still read a publication without a ticket.
      }
      if (!_isCurrentCatalogue(results) ||
          !identical(results.videos, publication) ||
          generation != results.seriesGeneration) {
        return;
      }
      results
        ..preparingSeries = false
        ..nativeSeries = next
        ..nativeEditionOrder = null
        ..publicationOrder = null
        ..sorted = null;
      _episodePresentationChanged();
    }();
    results.seriesPreparation = nextBuild;
    unawaited(nextBuild.whenComplete(() {
      if (identical(results.seriesPreparation, nextBuild)) {
        results.seriesPreparation = null;
      }
    }));
  }

  VideoPublicationOrder _seriesOrder(
    _VideoResults results, VideoSeriesView view, [String? key]
  ) {
    final data = widget.music.settings.videoPlayback;
    final sort = data.librarySort;
    final slot = key == null ? null : view.slot(key);
    final cached = slot == null ? results.publicationOrder : results.nativeEditionOrder;
    if (cached?.sortOrder == sort && identical(cached?.series, view) &&
        cached?.edition == slot) {
      return cached!;
    }
    final order = VideoPublicationOrder(
      view.publication,
      sort,
      series: view,
      edition: slot,
      durations: sort == LibrarySort.duration
          ? data.libraryDurationOverrides(results.channel.id) : const {},
    );
    if (slot == null) {
      results.publicationOrder = order;
    } else {
      results.nativeEditionOrder = order;
    }
    results.sortOrder = sort;
    return order;
  }

  List<Track> _sortedVideos(_VideoResults results) {
    if (results.nativeSeries case final view?) {
      return _seriesOrder(results, view);
    }
    if (results.preparingSeries && results.videos is VideoPublicationTracks) {
      final publication = results.videos as VideoPublicationTracks;
      final data = widget.music.settings.videoPlayback;
      final sort = data.librarySort == LibrarySort.title &&
              results.pagedCatalogue?.plainTitles != true
          ? LibrarySort.newest
          : data.librarySort;
      final cached = results.publicationOrder;
      if (cached?.sortOrder == sort && identical(cached?.publication, publication)) {
        return cached!;
      }
      return results.publicationOrder = VideoPublicationOrder(
        publication, sort,
        durations: sort == LibrarySort.duration
            ? data.libraryDurationOverrides(results.channel.id) : const {},
      );
    }
    if (results.pagedCatalogue case final paged?) {
      if (results.videos case final VideoPublicationTracks publication) {
        final order = _videoPublicationOrder(
          results,
          publication,
          paged.mixed,
          plainTitles: paged.plainTitles,
          plainSingleSeason: paged.plainSingleSeason,
        );
        if (order != null) {
          results.sortOrder = order.sortOrder;
          return results.publicationOrder = order;
        }
      }
    }
    return results.sortedVideos(
      widget.music.settings.videoPlayback,
      (source) => _episodePresentation(source, lookup: false).title,
    );
  }

  void _setEditionMatch(_VideoResults results, MetadataMatch? match) {
    results.editionRetry?.cancel();
    results.editionRetry = null;
    results.editionRetryAttempts = 0;
    results.editionMatch = match;
    results.editionRelations = const {};
    results.editionTitles = const [];
    results.editionGroups = null;
    results.editionRequest = null;
  }

  VideoEditionGroups _editions(_VideoResults results) =>
      results.editionGroups ??= groupVideoChannelEditions(
        results.channel,
        results.videos.values,
        results.editionMatch,
        results.editionRelations,
        additionalTitles: results.editionTitles,
        pins: results.catalogue.edits.seasonPins(),
      );

  void _ensureEditionMetadata(
    _VideoResults results,
    VideoEditionGroups? groups,
  ) {
    final repository = widget.channelMetadata;
    final match = results.editionMatch;
    if (repository == null ||
        match == null ||
        results.loading ||
        results.metadataSources == MetadataSources.tmdb) {
      return;
    }
    final series = results.nativeSeries;
    if (series == null && (groups == null || groups == results.checkedEditions)) {
      return;
    }
    results.checkedEditions = groups;
    final base = match.selected;
    final seasons = base?.provider == 'AniList' && results.videos.length > 1
        ? (series?.editions ?? groups!.editions)
              .map((edition) => edition.season)
              .whereType<int>()
              .toSet()
        : <int>{};
    final named = series?.candidates ?? [
      for (final video in results.videos.values)
        if (groups!.byVideo[video.id]?.title == null &&
            needsNamedVideoEdition(video, results.channel, base))
          video,
    ];
    final names = named.map((video) => formatVideoTitle(video.title)).toSet();
    final loadRelations =
        base?.provider == 'AniList' &&
        (results.videos.length > 1 || names.isNotEmpty);
    if (!loadRelations && names.isEmpty) return;
    final previous = results.editionRequest;
    if (previous != null &&
        previous.seasons.containsAll(seasons) &&
        previous.names.containsAll(names)) {
      return;
    }
    final request = (seasons: seasons, names: names);
    results.editionRequest = request;
    bool active() =>
        mounted &&
        identical(_library, results) &&
        identical(results.editionRequest, request);
    unawaited(() async {
      var relations = results.editionRelations;
      var unavailable = false;
      try {
        if (loadRelations) {
          relations = {
            ...relations,
            ...await loadVideoChannelEditions(
              repository,
              base!,
              seasons,
              channel: results.channel,
              namedEditions: named,
              active: active,
              onUnavailable: () => unavailable = true,
            ),
          };
        }
      } catch (_) {
        unavailable = true;
      }
      if (!active()) return;
      if (relations.isNotEmpty) {
        results.editionRelations = relations;
        results.editionGroups = null;
        _prepareSingleSeries(results);
        _episodePresentationChanged();
      }
      final found = named.isEmpty
          ? null
          : groupVideoChannelEditions(
              results.channel, named, match, relations,
              additionalTitles: results.editionTitles,
            ).byVideo;
      final standalone = found == null
          ? const <ChannelTitle>[]
          : await searchNamedVideoEditions(
              repository,
              named.where((video) => found[video.id]?.title == null),
              active: active,
              onUnavailable: () => unavailable = true,
            );
      if (!active()) return;
      if (standalone.isNotEmpty) {
        results.editionTitles = {
          for (final title in [...results.editionTitles, ...standalone])
            title.key: title,
        }.values.toList();
        results.editionGroups = null;
        _prepareSingleSeries(results);
        _episodePresentationChanged();
      }
      if (!unavailable) {
        results.editionRetryAttempts = 0;
      } else if (results.editionRetryAttempts < 4) {
        final backoff = Duration(seconds: 2 << results.editionRetryAttempts++);
        final cooldown = repository.catalogueRetryDelay;
        results.editionRetry?.cancel();
        results.editionRetry = Timer(
          cooldown > backoff ? cooldown : backoff,
          () {
            if (!active()) return;
            results.editionRetry = null;
            results.editionRequest = null;
            results.checkedEditions = null;
            if (_tab == 2 && _libraryCollection == 0 && !results.mixed) {
              _ensureEditionMetadata(
                results, results.nativeSeries == null ? _editions(results) : null,
              );
            }
          },
        );
      }
    }());
  }

  ({String title, String? cover}) _episodePresentation(
    VideoSource source, {
    bool lookup = true,
  }) {
    final library = _library;
    if (library != null && library.mixed) {
      if (library.catalogue.entry(source.telegram?.id ?? '')
          case final entry?) {
        return _cataloguePresentation(library, entry, lookup: lookup);
      }
    }
    if (source.channelId case final channel?
        when _catalogueModeFor(channel) == VideoChannelMode.mixedMedia) {
      return (title: formatVideoTitle(source.title), cover: null);
    }
    if (library != null && source.channelId == library.channel.id.toString()) {
      if (library.nativeSeries?.entry(source.telegram?.id)
          case (_, final title, final cover)) {
        return (title: title, cover: cover);
      }
    }
    final parsed = parseAnimeEpisode(source.title);
    final grouped =
        library != null &&
            library.nativeSeries == null &&
            !library.preparingSeries &&
            _needsChannelEditions(
              library,
              plainSingleSeason:
                  library.pagedCatalogue?.plainSingleSeason == true,
            )
        ? _editions(library).byVideo[source.telegram?.id]
        : null;
    if (grouped?.title case final title?
        when title.id != library?.editionMatch?.selected?.id) {
      final season = grouped!.season ?? parsed?.title.season;
      final name = parsed == null
          ? title.title
          : animeCatalogueParts(title).name;
      return (
        title: parsed == null || title.format == 'MOVIE'
            ? name
            : season == null
            ? animeUnnumberedSeasonLabel(name, parsed.number)
            : animeEpisodeLabel(name, season, parsed.number),
        cover: title.cover,
      );
    }
    final channel = int.tryParse(source.channelId ?? '');
    if (channel != null &&
        _metadataSourcesFor(channel) == MetadataSources.tmdb) {
      return (title: source.displayTitle(), cover: grouped?.title?.cover);
    }
    final episode =
        parsed ??
        (channel == null
            ? null
            : parseAnimeEpisode(source.title, unrecognizedUploader: true));
    if (episode == null) {
      return (title: source.displayTitle(), cover: grouped?.title?.cover);
    }
    if (channel != null && lookup) {
      _savedVideoMetadata(channel, source.telegram?.source);
    }
    final context = _videoMetadata[channel];
    final query = animeEpisodeQuery(
      episode,
      source.telegram?.source,
      context?.match,
    );
    if (parsed == null && !confirmsTaggedAnimeEpisode(episode, query)) {
      return (title: source.displayTitle(), cover: null);
    }
    final repository = widget.channelMetadata;
    if (lookup &&
        repository != null &&
        query != null &&
        (channel == null || context?.match != null) &&
        !_animeEpisodeEditions.containsKey(query) &&
        _pendingAnimeEditions.add(query)) {
      unawaited(_loadEpisodeEdition(repository, query));
    }
    final edition =
        _animeEpisodeEditions[query] ??
        (query == null ? null : identifiedChannelEdition(query));
    final season = episode.title.season ?? edition?.season;
    final channelName = animeChannelName(source.telegram?.source);
    final name =
        edition?.name ??
        (episode.title.name.isNotEmpty
            ? episode.title.name
            : channelName == null
            ? ''
            : animeTitleParts(channelName).name);
    final label = season != null
        ? name.isEmpty
              ? animeEpisodeCode(season, episode.number)
              : animeEpisodeLabel(name, season, episode.number)
        : edition != null
        ? animeUnnumberedSeasonLabel(edition.name, episode.number)
        : source.displayTitle();
    return (title: label, cover: edition?.cover);
  }

  Future<void> _loadEpisodeEdition(
    ChannelMetadataRepository repository,
    AnimeEpisodeQuery query,
  ) async {
    final pending = _pendingAnimeEditions;
    AnimeEpisodeEdition? edition;
    try {
      edition = await resolveAnimeEpisodeEdition(repository, query);
    } catch (_) {
      // A failed catalogue request leaves the safe filename label and placeholder.
    }
    if (!mounted ||
        repository != widget.channelMetadata ||
        !pending.remove(query)) {
      return;
    }
    if (_animeEpisodeEditions.length >= 256) {
      _animeEpisodeEditions.remove(_animeEpisodeEditions.keys.first);
    }
    _animeEpisodeEditions[query] = edition;
    if (edition != null) _episodePresentationChanged();
  }

  String _displayTitle(VideoSource source) =>
      _episodePresentation(source).title;

  String? _videoCoverKey(VideoSource source) {
    final channel = int.tryParse(source.channelId ?? '');
    if (channel == null) return null;
    final library = _library;
    final edits = library?.channel.id == channel
        ? library!.catalogue.edits
        : VideoCatalogueEdits(PortableContent(widget.music.settings), channel);
    return '${source.id}:${edits.mode.name}:${edits.metadataSources.name}:'
        '${edits.assignment(source.telegram!.id) ?? ''}';
  }

  Widget _episodeArtwork(VideoSource source, {int? decodeSize}) =>
      _episodeCover(
        _episodePresentation(source).cover,
        track: source.telegram,
        decodeSize: decodeSize,
        videoCoverKey: _videoCoverKey(source),
      );

  Widget? _videoThumbnailFallback(
    Track? track, {
    bool checkCache = false,
    bool restore = false,
    int? decodeSize,
  }) {
    if (track == null ||
        (!checkCache &&
            track.coverFileId == null &&
            track.coverPreview == null)) {
      return null;
    }
    return _TelegramVideoThumbnail(
      key: ValueKey((track.id, track.coverFileId)),
      telegram: _telegram,
      repository: widget.channelMetadata,
      track: track,
      restore: restore && _ready,
      decodeSize: decodeSize,
    );
  }

  Widget _episodeCover(
    String? cover, {
    Track? track,
    int? decodeSize,
    Widget? fallback,
    String? videoCoverKey,
  }) {
    final repository = widget.channelMetadata;
    final artworkFallback =
        fallback ??
        _videoThumbnailFallback(track, decodeSize: decodeSize) ??
        const VideoEpisodePlaceholder();
    if (cover == null || repository == null) return artworkFallback;
    return MetadataArtwork(
      key: ValueKey(cover),
      repository: repository,
      url: cover,
      decodeSize: decodeSize,
      fallback: artworkFallback,
      loadingFallback: const VideoEpisodePlaceholder(),
      videoCoverKey: videoCoverKey,
    );
  }

  Widget _historyArtwork(
    VideoSource source,
    int decodeSize, {
    bool home = false,
  }) {
    final track = source.telegram;
    final library = _library;
    final artworkTrack = library?.videos[track?.id] ?? track;
    final channel = source.channelId;
    final restore =
        !home &&
        artworkTrack != null &&
        channel != null &&
        switch (_catalogueModeFor(channel)) {
          VideoChannelMode.mixedMedia => true,
          VideoChannelMode.singleSeries => false,
          VideoChannelMode.automatic =>
            (library?.channel.id.toString() == channel && library!.mixed) ||
                catalogueVideo(artworkTrack).strong,
        };
    final fallback =
        _videoThumbnailFallback(
          artworkTrack,
          checkCache: widget.channelMetadata != null || restore,
          restore: restore,
          decodeSize: decodeSize,
        ) ??
        const VideoEpisodePlaceholder();
    final cover = _episodePresentation(source).cover;
    final videoKey = _videoCoverKey(source);
    if (cover != null) {
      return _episodeCover(
        cover,
        decodeSize: decodeSize,
        fallback: fallback,
        videoCoverKey: videoKey,
      );
    }
    final repository = widget.channelMetadata;
    if (repository == null || videoKey == null) return fallback;
    final key = '${home ? 'home' : 'history'}:$videoKey';
    if (!_historyCovers.containsKey(key) && _historyCovers.length >= 128) {
      _historyCovers.remove(_historyCovers.keys.first);
    }
    final lookup = _historyCovers.putIfAbsent(key, () async {
      final saved = await repository.cachedVideoCover(videoKey);
      if (saved != null) return saved;
      if (!mounted || repository != widget.channelMetadata) return null;
      return await _historyCatalogueCover(source, cachedOnly: home);
    });
    return FutureBuilder<String?>(
      future: lookup,
      builder: (_, snapshot) => _episodeCover(
        snapshot.connectionState == ConnectionState.done ? snapshot.data : null,
        decodeSize: decodeSize,
        fallback: fallback,
      ),
    );
  }

  Future<void> _load(_VideoResults results) async {
    if (!_ready || results.loading) return;
    final disk = _telegram.libraryIndex;
    bool current() => mounted && _ready && identical(results, _library);
    setState(() {
      results.loading = true;
      results.failed = false;
    });
    final streamed = results.cursors.isEmpty
        ? null
        : await _telegram.scanVideoHistory(
            results.channel, restart: results.rescan != null,
          );
    if (!current()) return;
    var published = false;
    await Future.wait([
      if (results.recentPending) _loadRecent(results),
      if (streamed != null)
        () async {
          try {
            await for (final page in streamed) {
              if (!current()) return;
              await _addVideoPage(results, page);
            }
            if (!current()) return;
            results.cursors.clear();
            published = true;
          } catch (_) {
            if (current()) results.failed = true;
          }
        }()
      else
      for (final documents in results.cursors.keys.toList())
        () async {
          try {
            while (current() && results.cursors.containsKey(documents)) {
              final before = results.cursors[documents]!;
              final page = await _telegram.videos(
                results.channel,
                before: before,
                documents: documents,
              );
              if (!current()) return;
              await _addVideoPage(results, page.tracks);
              if (!current()) return;
              final next = page.nextMessageId;
              if (next == 0 || (before != 0 && next >= before)) {
                if (next != 0) results.failed = true;
                results.cursors.remove(documents);
              } else {
                results.cursors[documents] = next;
              }
              // Yield between pages so scrolling and a new channel selection
              // can run even when TDLib serves pages from its local cache.
              if (results.cursors.containsKey(documents)) {
                await Future<void>.delayed(Duration.zero);
              }
            }
          } catch (_) {
            if (current()) results.failed = true;
          }
        }(),
    ]);
    if (current()) {
      if (!results.hasMore && !results.failed && results.rescan != null) {
        try {
          await _finishVideoRescan(results);
        } catch (_) {
          results.failed = true;
        }
        if (!current()) return;
      }
      if (!published && !results.failed && !results.hasMore) {
        await disk?.writeVideo(results.channel, results.videos.values.toList());
        if (!current()) return;
      }
      setState(() {
        results.rescan = null;
        results.loading = false;
        if (!results.hasMore && !results.failed) {
          _videoCounts[results.channel.id] = results.videos.length;
        }
      });
      await _flushCommittedVideos(results);
      if (!current()) return;
      // All raw keys are now present. Reconcile cached matches and relations
      // together instead of rebuilding the catalogue against every page.
      if (results.pagedCatalogue == null) {
        for (final title in results.catalogueTitles.entries) {
          results.catalogueTitleUpdates.putIfAbsent(
            title.key,
            () => title.value,
          );
        }
      }
      _publishCatalogueTitles(results);
      _startCatalogueRelations(results);
      _scheduleCatalogueSave(results);
      _reloadActiveCatalogue(results);
    }
  }

  bool _isCurrentCatalogue(_VideoResults results) =>
      mounted && _ready && identical(results, _library);

  Future<void> _addVideoPage(
    _VideoResults results,
    List<Track> tracks,
  ) => results.writeCatalogue(() async {
    if (!_isCurrentCatalogue(results)) return;
    if (results.videos is VideoPublicationTracks &&
        !await _materializePagedCatalogue(results)) {
      throw StateError('Could not load the Video publication for editing.');
    }
    if (!_isCurrentCatalogue(results)) return;
    final fresh = [
      for (final track in tracks)
        if (!results.videos.containsKey(track.id)) track,
    ];
    if (fresh.isEmpty) {
      _addVideos(results, tracks);
      return;
    }
    if (results.pagedCatalogue != null &&
        !await _materializePagedCatalogue(results)) {
      throw StateError('Could not restore catalogue before adding videos.');
    }
    if (!_isCurrentCatalogue(results)) return;
    final existing = results.engine;
    if (existing != null || results.videos.length + fresh.length >= 192) {
      final seed = existing == null;
      final engine = existing ?? VideoCatalogueEngine(results.channel.id);
      if (seed) results.startingEngine = engine;
      final edits = results.catalogue.edits;
      final revision = edits.content.settings.catalogueEditsRevision;
      final delta = await engine.update(
        upserts: seed ? [...results.videos.values, ...fresh] : fresh,
        edits: seed ? edits.workerEdits() : null,
        matches: seed
            ? {...results.catalogue.animeMatches, ...results.catalogueTitles}
            : const {},
        relations: seed ? results.catalogue.animeRelations : const {},
      );
      if (seed) results.startingEngine = null;
      if (!_isCurrentCatalogue(results)) {
        engine.close();
        return;
      }
      if (delta != null) {
        if (seed) {
          results.engine = engine;
          results.workerEditsRevision = revision;
        }
        if (_addVideos(results, tracks, delta: delta, seed: seed)) {
          setState(() {});
        }
        _scheduleWorkerEdits(results);
        return;
      }
      engine.close();
      if (!seed) {
        await _recoverCatalogue(results);
        throw StateError('Catalogue engine restarted. Refresh can be retried.');
      }
    }
    final parsed = fresh.length < 16
        ? null
        : await PreparedVideoCatalogueBatch.parse(fresh);
    if (!_isCurrentCatalogue(results)) return;
    if (_addVideos(results, tracks, prepared: parsed)) setState(() {});
  });

  // Recover from an isolate failure using the last accepted snapshot. Keep the
  // published mirror visible until the replacement isolate is ready.
  Future<bool> _recoverCatalogue(_VideoResults results) async {
    results.engine?.close();
    final engine = VideoCatalogueEngine(results.channel.id);
    results.engine = engine;
    final edits = results.catalogue.edits;
    final revision = edits.content.settings.catalogueEditsRevision;
    final relations = Map<String, AnimeEditions>.of(
      results.pagedCatalogue?.relations ?? results.catalogue.animeRelations,
    );
    final delta = await engine.update(
      upserts: results.videos.values.toList(),
      edits: edits.workerEdits(),
      matches: Map.of(results.catalogueTitles),
      relations: relations,
    );
    if (!_isCurrentCatalogue(results)) {
      engine.close();
      return false;
    }
    if (delta == null) {
      engine.close();
      return false;
    }
    setState(() {
      _applyCatalogueDelta(results, delta, seed: true, relations: relations);
      results.workerEditsRevision = revision;
    });
    return true;
  }

  Future<void> _finishVideoRescan(_VideoResults results) =>
      results.writeCatalogue(() => _reconcileVideoRescan(results));

  Future<void> _reconcileVideoRescan(_VideoResults results) async {
    if (!_isCurrentCatalogue(results)) return;
    final scanned = results.rescan!;
    final replacements = scanned.replacements.values.toList();
    final removed = results.videos.keys
        .where((id) => !scanned.seen.contains(id))
        .toSet();
    await _reconcileVideos(results, replacements, removed);
  }

  Future<void> _reconcileVideos(
    _VideoResults results, List<Track> replacements, Set<String> removed,
  ) async {
    if (replacements.isEmpty && removed.isEmpty) return;
    if (results.pagedCatalogue != null &&
        !await _materializePagedCatalogue(results)) {
      throw StateError(
        'Could not restore catalogue before reconciling videos.',
      );
    }
    if (!_isCurrentCatalogue(results)) return;
    final engine = results.engine;
    final delta = engine == null
        ? null
        : await engine.update(upserts: replacements, removed: removed);
    if (!_isCurrentCatalogue(results)) return;
    if (engine != null && delta == null) {
      await _recoverCatalogue(results);
      throw StateError('Could not reconcile catalogue refresh.');
    }
    final prepared = delta == null
        ? await PreparedVideoCatalogueBatch.parse(replacements)
        : null;
    if (!_isCurrentCatalogue(results)) return;
    void replace() {
      final latest = results.latest;
      final checkLatest =
          latest == null ||
          removed.contains(latest.id) ||
          replacements.any((video) => video.id == latest.id);
      results.catalogueMediaRevision++;
      for (final id in removed) {
        results.videos.remove(id);
      }
      for (final replacement in replacements) {
        results.videos[replacement.id] = replacement;
      }
      if (delta != null) {
        _applyCatalogueDelta(results, delta);
      } else {
        results.catalogue = results.catalogue.reconcile(
          results.videos.values,
          prepared!,
        );
        results.catalogueEditions.clear();
        results.catalogueDetails.clear();
        results.catalogueDetailsRevision++;
      }
      results.sorted = null;
      results.editionGroups = null;
      results.nativeSeries = null;
      results.nativeEditionOrder = null;
      results.catalogueArtworkCount = null;
      if (checkLatest) results.latest = null;
      for (final video in checkLatest ? results.videos.values : replacements) {
        if (results.latest == null || video.date > results.latest!.date) {
          results.latest = video;
        }
      }
    }

    if (delta == null) {
      _updateCatalogueGroups(results, replace);
    } else {
      replace();
    }
  }

  void _applyCatalogueDelta(
    _VideoResults results,
    VideoCatalogueDelta delta, {
    bool seed = false,
    Map<String, AnimeEditions>? relations,
  }) {
    final previous = results.catalogue;
    _updateCatalogueGroups(results, () {
      if (seed) results.catalogue = VideoCatalogueIndex(previous.edits);
      results.catalogue.applyWorkerDelta(
        delta,
        relations: relations ?? (seed ? previous.animeRelations : const {}),
        tracks: results.videos,
      );
    });
    if (seed) {
      results.catalogueEditions.clear();
      results.catalogueDetails.clear();
    }
    for (final id in [...delta.changed, ...delta.removed]) {
      results.catalogueEditions.remove(id);
      results.catalogueDetails.remove(id);
      results.cataloguePreviews.remove(id);
      results.catalogueOptions.remove(id);
    }
  }

  bool _sameVideo(Track a, Track b) =>
      a.title == b.title &&
      a.originalFilename == b.originalFilename &&
      a.videoCaption == b.videoCaption &&
      a.fileId == b.fileId &&
      a.remoteFileUniqueId == b.remoteFileUniqueId &&
      a.coverFileId == b.coverFileId &&
      listEquals(a.coverPreview, b.coverPreview) &&
      a.mime == b.mime &&
      a.date == b.date &&
      a.size == b.size &&
      a.duration == b.duration &&
      a.videoWidth == b.videoWidth &&
      a.videoHeight == b.videoHeight;

  bool _addVideos(
    _VideoResults results,
    Iterable<Track> videos, {
    PreparedVideoCatalogueBatch? prepared,
    VideoCatalogueDelta? delta,
    bool seed = false,
    Map<String, AnimeEditions>? relations,
  }) {
    final incoming = <Track>[];
    for (final video in videos) {
      final previous = results.videos[video.id];
      if (results.rescan case final scan?) {
        scan.seen.add(video.id);
        if (previous != null && !_sameVideo(previous, video)) {
          scan.replacements[video.id] = video;
        } else {
          scan.replacements.remove(video.id);
        }
      }
      if (previous != null) continue;
      results.videos[video.id] = video;
      incoming.add(video);
      if (results.latest == null || video.date > results.latest!.date) {
        results.latest = video;
      }
      results.sorted = null;
    }
    if (incoming.isEmpty) return false;
    results.catalogueMediaRevision++;
    if (results.editionGroups case final editions?) {
      results.editionGroups = groupVideoChannelEditions(
        results.channel,
        incoming,
        results.editionMatch,
        results.editionRelations,
        additionalTitles: results.editionTitles,
        previous: editions, pins: results.catalogue.edits.seasonPins(),
      );
    }
    if (delta != null) {
      _applyCatalogueDelta(results, delta, seed: seed, relations: relations);
    } else {
      _updateCatalogueGroups(results, () {
        if (prepared == null) {
          results.catalogue.addAll(incoming);
        } else {
          results.catalogue.addPrepared(prepared);
        }
        if (!results.loading) {
          results.catalogue.acceptAnimeMatches(results.catalogueTitles);
        }
      });
    }
    if (_videoCounts.containsKey(results.channel.id) && !results.hasMore) {
      _videoCounts[results.channel.id] = results.videos.length;
    }
    return true;
  }

  Future<void> _loadRecent(_VideoResults results) async {
    try {
      final videos = await _telegram.recentVideos(results.channel);
      if (!mounted || !_ready || !identical(results, _library)) return;
      results.recentPending = false;
      await _addVideoPage(results, videos);
    } catch (_) {
      if (mounted && identical(results, _library)) {
        results.failed = true;
      }
    }
  }

  Future<Duration?>? _lookupVideoDuration(VideoSource source) {
    final settings = widget.music.settings;
    final data = settings.videoPlayback;
    if (data.durationOf(source) > Duration.zero || !source.canPlay) return null;
    final reference = source.telegram;
    if (reference == null || !_ready) return null;
    final key = (source.id, reference.fileId, reference.size);
    if (_durationLookups[key] case final pending?) return pending;
    final generation = _durationSession;
    final slot = _nextDurationWorker++ % _durationWorkers.length;
    bool current() =>
        mounted &&
        identical(settings.videoPlayback, data) &&
        _ready &&
        generation == _durationSession;
    final work = _durationWorkers[slot].then<Duration?>((_) async {
      if (!current()) return null;
      try {
        final video = reference.fileId != null
            ? reference
            : await _telegram.videoArtworkTrack(reference);
        if (video == null || !current()) return null;
        final resolved = VideoSource.telegram(video);
        final runtime = await _telegram.readVideoRuntime(video);
        if (runtime == null || !current()) return null;
        if (data.rememberDuration(resolved, runtime)) {
          if (_library?.sortOrder == LibrarySort.duration &&
              _library?.videos.containsKey(resolved.telegram?.id) == true) {
            setState(() {
              _library?.sorted = null;
              _library?.publicationOrder = null;
              _library?.nativeEditionOrder = null;
            });
          }
          _saveDurations?.cancel();
          _saveDurations = Timer(
            const Duration(milliseconds: 450),
            _flushDurations,
          );
        }
        return runtime;
      } catch (_) {
        return null;
      }
    });
    _durationWorkers[slot] = work.then<void>((_) {});
    if (_durationLookups.length >= 256) {
      _durationLookups.remove(_durationLookups.keys.first);
    }
    return _durationLookups[key] = work;
  }

  void _flushDurations() {
    if (_saveDurations == null) return;
    _saveDurations!.cancel();
    _saveDurations = null;
    unawaited(widget.music.settings.save().catchError((Object _) {}));
  }

  void _recordVideo(VideoSource source) {
    final settings = widget.music.settings;
    settings.videoPlayback.recordVideo(source);
    if (_library?.sortOrder == LibrarySort.duration) _library?.sorted = null;
    unawaited(settings.save().catchError((Object _) {}));
    if (mounted) setState(() {});
  }

  void _toggleWatched(Track episode) {
    final settings = widget.music.settings;
    final source = VideoSource.telegram(episode);
    final data = settings.videoPlayback;
    setState(() => data.setWatched(source, !data.isWatched(source)));
    unawaited(
      settings.save().catchError((Object _) {
        if (mounted) _notice('Could not save the watched status.');
      }),
    );
  }

  bool _isWatched(Track episode) => widget.music.settings.videoPlayback
      .isWatched(VideoSource.telegram(episode));

  String _episodeStatus(Track episode, bool watched) {
    if (watched) return 'Watched';
    final data = widget.music.settings.videoPlayback;
    final source = VideoSource.telegram(episode);
    final position = data.positions[source.id];
    return position == null ? '' : 'Resume at ${clockText(position)}';
  }

  Widget _watchButton(Track episode, bool watched) => VideoWatchButton(
    watched: watched,
    onPressed: () => _toggleWatched(episode),
  );

  Widget _singleFilmDetails(Track video) {
    final source = VideoSource.telegram(video);
    return VideoRuntimeLabel(
      duration: widget.music.settings.videoPlayback.durationOf(source),
      lookup: _lookupVideoDuration(source),
      status: _episodeStatus(video, _isWatched(video)),
      style: Theme.of(context).textTheme.bodyMedium,
    );
  }

  Widget _videoActions(
    Track video,
    String title, {
    List<Track>? editionVideos,
    VoidCallback? onMove,
  }) => IconButton.filledTonal(
    tooltip: 'Video actions for $title',
    icon: const Icon(Icons.more_vert_rounded, size: 20),
    onPressed: () => unawaited(
      _showVideoActions(video, editionVideos: editionVideos, onMove: onMove),
    ),
  );

  Future<void> _showVideoActions(
    Track video, {
    List<Track>? editionVideos,
    VoidCallback? onMove,
  }) async {
    final source = VideoSource.telegram(video);
    final data = widget.music.settings.videoPlayback;
    final action = await showVideoItemSheet(
      context: context,
      source: source,
      displayTitle: _displayTitle(source),
      data: data,
      artwork: _episodeArtwork(source, decodeSize: 480),
      telegram: _telegram,
      lookupDuration: _lookupVideoDuration,
      moveToCollection: onMove != null,
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'play':
        await _play(video, editionVideos: editionVideos);
      case 'watched':
        _toggleWatched(video);
      case 'move':
        onMove?.call();
    }
  }

  bool _available(VideoSource source) =>
      source.canPlay &&
      (source.device != null || _ready ||
          _telegram.offline.contains(source.telegram!.id, video: true));

  Future<void> _play(Track video, {List<Track>? editionVideos}) async {
    if (!_available(VideoSource.telegram(video))) return;
    final library = _library;
    if (library != null &&
        library.pagedCatalogue != null &&
        library.videos.containsKey(video.id)) {
      final saved = library.pagedCatalogue!;
      bool current() => mounted && identical(library, _library);
      if (!saved.mixed && library.videos is VideoPublicationTracks) {
        final disk = _telegram.libraryIndex;
        final publication = library.videos as VideoPublicationTracks;
        final order = editionVideos ?? _sortedVideos(library);
        final info = disk == null
            ? null
            : order is VideoPublicationOrder
            ? await order.capture(video)
            : await publication.captureOrder(video.id, order);
        if (!current() || !identical(disk, _telegram.libraryIndex)) return;
        if (info != null && identical(saved, library.pagedCatalogue)) {
          final queue = RepositoryQueue(disk!.videoQueueCommand, info);
          if (queue.change('queue_activate', {})) {
            await _launchPlayer(
              VideoTrackQueue(queue, followsLibraryOrder: true),
              queue.selected,
            );
            return;
          }
        }
        editionVideos ??= _sortedVideos(library);
      }
      if (saved.mixed && saved.hasPosters) {
        final disk = _telegram.libraryIndex;
        final repository = await disk?.existingVideoRepository();
        if (!current()) return;
        if (disk != null &&
            repository != null &&
            identical(disk, _telegram.libraryIndex)) {
          final info = await library.engine?.capturePlaybackQueue(
            video.id,
            repository,
            expectedOrder: editionVideos == null
                ? null
                : videoCataloguePlaybackOrder(editionVideos),
          );
          if (!current() || !identical(disk, _telegram.libraryIndex)) return;
          if (info != null && identical(saved, library.pagedCatalogue)) {
            final queue = RepositoryQueue(disk.videoQueueCommand, info);
            if (queue.change('queue_activate', {})) {
              await _launchPlayer(VideoTrackQueue(queue), queue.selected);
              return;
            }
          }
        }
      }
      if (editionVideos == null && library.catalogue.entry(video.id) == null) {
        if (saved.hasPosters) {
          final ticket = await library.engine?.playbackQueue(video.id);
          if (!current()) return;
          if (ticket != null && identical(saved, library.pagedCatalogue)) {
            final sources = VideoTrackQueue(
              ticket.ids.map((id) => library.videos[id]).nonNulls,
            );
            if (sources.length == ticket.ids.length &&
                sources[ticket.index].telegram!.id == ticket.selected) {
              await _launchPlayer(sources, ticket.index);
              return;
            }
          }
        }
        final delta = saved.hasPosters && identical(saved, library.pagedCatalogue)
            ? await library.engine?.collectionForMedia(video.id)
            : null;
        if (!current()) return;
        if (delta != null && identical(saved, library.pagedCatalogue)) {
          final resolved = VideoCatalogueIndex(library.catalogue.edits)
            ..applyWorkerDelta(delta, tracks: library.videos);
          editionVideos = _catalogueQueue(resolved, video);
        } else {
          await _materializePagedCatalogue(library);
          if (!mounted || !identical(library, _library)) return;
        }
      }
    }
    final videos =
        editionVideos ??
        (library != null &&
                library.mixed &&
                library.catalogue.entry(video.id) != null
            ? _catalogueQueue(library.catalogue, video)
            : library != null && library.videos.containsKey(video.id)
            ? _sortedVideos(library)
            : [video]);
    await _launchPlayer(
      VideoTrackQueue(videos),
      videos.indexWhere((item) => item.id == video.id),
    );
  }

  Future<void> _launchPlayer(List<VideoSource> videos, int index) async {
    if (!mounted || _openingPlayer || index < 0 || index >= videos.length) {
      return;
    }
    // The active player owns this order and selection, even if Library
    // replaces track maps or moves the selected media during a refresh.
    if (videos is! VideoTrackQueue) videos = List.unmodifiable(videos);
    _openingPlayer = true;
    try {
      if (_closingPlayer case final closing?) await closing;
      if (!mounted || !_available(videos[index])) return;
      if (_playbackSources != null) {
        FocusManager.instance.primaryFocus?.unfocus();
        setState(() {
          _playbackSources = videos;
          _playbackIndex = index;
          _playbackSelection++;
          _videoMinimized = false;
        });
        return;
      }
      if (!mounted) return;
      await WidgetsBinding.instance.endOfFrame;
      await _playbackRelease;
      if (!mounted) return;
      await widget.music.releaseVideo?.call();
      if (!mounted || !_available(videos[index])) return;
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() {
        _playbackSources = videos;
        _playbackIndex = index;
        _videoMinimized = false;
      });
    } finally {
      _openingPlayer = false;
    }
  }

  Future<void> _closePlayer() => _closingPlayer ??= _finishClosingPlayer()
      .whenComplete(() => _closingPlayer = null);

  Future<void> _finishClosingPlayer() async {
    if (!mounted || _playbackSources == null) return;
    try {
      await widget.music.releaseVideo?.call();
    } finally {
      if (mounted) {
        setState(() {
          _playbackSources = null;
          _videoMinimized = false;
        });
      }
    }
  }

  void _minimizePlayer() => setState(() => _videoMinimized = true);

  Future<void> _playLibrarySelection(VideoSelection selected) async {
    final current = selected.$1[selected.$2];
    final library = _library;
    if (!_available(current)) {
      _notice('Reconnect Telegram to play this video.');
      return;
    }
    if (library != null &&
        library.mixed &&
        (library.catalogue.entry(current.telegram?.id ?? '') != null ||
            (library.pagedCatalogue?.hasPosters == true &&
                library.videos.containsKey(current.telegram?.id)))) {
      await _play(current.telegram!);
      return;
    }
    if (current.channelId case final channel?) {
      final id = int.tryParse(channel);
      final mode = _catalogueModeFor(channel);
      if (id != null && mode != VideoChannelMode.singleSeries) {
        final index = VideoCatalogueIndex(
          VideoCatalogueEdits(PortableContent(widget.music.settings), id),
        );
        for (final source in selected.$1) {
          if (source.channelId == channel) index.add(source.telegram!);
        }
        if (index.mixed || (library?.channel.id == id && library!.mixed)) {
          final videos = _catalogueQueue(index, current.telegram!);
          await _launchPlayer(
            VideoTrackQueue(videos),
            videos.indexWhere((track) => track.id == current.telegram!.id),
          );
          return;
        }
      }
    }
    await _launchPlayer(selected.$1, selected.$2);
  }

  Future<void> _refresh({bool browseFolders = false}) async {
    if (!_ready) return;
    _telegram.clearChannelMediaCounts(video: true);
    setState(_videoCounts.clear);
    final results = _library;
    if (browseFolders && _browseFolderId != null) {
      _selectBrowseFolder(_browseFolderId);
    }
    await Future.wait([
      if (results != null && !results.loading) _rescanVideoLibrary(results),
      _refreshChannels(reportError: true),
      if (browseFolders) ?_browseFolderLoad,
    ]);
  }

  Future<void> _rescanVideoLibrary(_VideoResults results) async {
    if (!_isCurrentCatalogue(results)) return;
    if (results.videos case final VideoPublicationTracks publication
        when _telegram.usesNativeVideoRepair) {
      return _repairPublishedVideo(results, publication);
    }
    if (results.videos is VideoPublicationTracks) {
      if (!await _materializePagedCatalogue(results)) return;
      if (!_isCurrentCatalogue(results)) return;
    }
    results.rescan = _VideoRescan();
    results.recentPending = true;
    results.cursors
      ..clear()
      ..addAll({false: 0, true: 0});
    _resumeCatalogueRetries(results);
    if (results.editionRetryAttempts >= 4 && results.editionRetry == null) {
      results.editionRetryAttempts = 0;
      results.editionRequest = null;
      results.checkedEditions = null;
    }
    return _load(results);
  }

  Future<bool> _rebindSavedVideoCatalogue(
    _VideoResults results,
    VideoPublicationTracks publication,
  ) async {
    final disk = _telegram.libraryIndex;
    final paged = results.pagedCatalogue;
    final engine = results.engine;
    if (disk == null || paged == null || engine == null) return false;
    bool current() =>
        _isCurrentCatalogue(results) &&
        identical(disk, _telegram.libraryIndex) &&
        identical(paged, results.pagedCatalogue) &&
        identical(publication, results.videos);
    final next = await disk.videoPublication(results.channel.id);
    if (next == null || !current()) return false;
    if (next.revision == publication.revision) return true;
    if (!await engine.rebindPublication(next) || !current()) return false;
    final order = await _prepareVideoPublicationOrder(
      results,
      next,
      paged.mixed,
      plainTitles: paged.plainTitles,
      plainSingleSeason: paged.plainSingleSeason,
    );
    if (!current()) return false;

    _updateBrowse(() {
      results.publicationOrder = order;
      results.videos = next;
      results.latest = next.latest;
      results.sorted = null;
      results.editionGroups = null;
      results.nativeSeries = null;
      results.nativeEditionOrder = null;
      results.catalogue = VideoCatalogueIndex(results.catalogue.edits);
      results.pagedCatalogue = _PagedVideoCatalogue(
        paged.relations,
        hasPosters: paged.hasPosters,
        nativeExplicit: paged.nativeExplicit,
        mixed: paged.mixed,
        plainTitles: paged.plainTitles,
        plainSingleSeason: paged.plainSingleSeason,
      );
      results.cataloguePreviews.clear();
      results.catalogueDetails.clear();
      results.catalogueEditions.clear();
      results.catalogueOptions.clear();
      results.catalogueArtworkCount = null;
      results.catalogueMediaRevision++;
      results.catalogueDetailsRevision++;
      _historyCovers.clear();
      _videoCounts[results.channel.id] = next.length;
    });
    _prepareSingleSeries(results);
    return true;
  }

  Future<void> _repairPublishedVideo(
    _VideoResults results,
    VideoPublicationTracks publication,
  ) async {
    if (results.loading) return;
    final disk = _telegram.libraryIndex!;
    final channel = results.channel;
    bool current() =>
        _isCurrentCatalogue(results) && identical(disk, _telegram.libraryIndex);
    setState(() {
      results.loading = true;
      results.failed = false;
    });
    var failed = false;
    int? revision;
    try {
      await _telegram.repairVideoHistory(channel);
    } catch (_) {
      failed = true;
    }
    if (!current()) return;
    try {
      revision = await disk.videoPublicationRevision(channel.id);
    } catch (_) {
      failed = true;
    }
    if (!current()) return;
    failed = failed || results.failed;
    if (revision != null && revision != publication.revision) {
      var rebound = false;
      try {
        await results.writeCatalogue(() async {
          if (!current()) return;
          if (results.videos case final VideoPublicationTracks currentBinding) {
            rebound = currentBinding.revision == revision ||
                await _rebindSavedVideoCatalogue(results, currentBinding);
          }
        });
      } catch (_) {
        failed = true;
      }
      if (!current()) return;
      if (!rebound) {
        await _browseChannel(channel);
      } else {
        _reloadActiveCatalogue(results);
      }
      if (failed &&
          mounted &&
          identical(disk, _telegram.libraryIndex) &&
          _library?.channel.id == channel.id) {
        setState(() => _library!.failed = true);
      }
      if (!rebound) return;
    }
    setState(() {
      results.loading = false;
      results.failed = failed || revision == null;
      _videoCounts[channel.id] = results.videos.length;
    });
    await _flushCommittedVideos(results);
  }

  Future<void> _refreshChannels({bool reportError = false}) async {
    try {
      await _telegram.refreshChats();
    } catch (_) {
      if (mounted && _ready && reportError) {
        _notice('Could not refresh your Telegram channels.');
      }
    }
  }

  void _notice(String message) => showAuralisNotice(context, message);

  @override
  void didHaveMemoryPressure() {
    widget.channelMetadata?.trimVideoArtworkMemory();
    _telegram.trimVideoThumbnailMemory();
    PaintingBinding.instance.imageCache.clear();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _library?.disposeCatalogue();
    _flushDurations();
    unawaited(_postSubscription.cancel());
    unawaited(_committedVideoSubscription.cancel());
    unawaited(_videoSyncProblemsSubscription.cancel());
    _telegram.removeListener(_authorizationChanged);
    widget.channelMetadata?.tmdbChanges.removeListener(_tmdbChanged);
    widget.music.viewChanges.removeListener(_catalogueSettingsChanged);
    if (identical(_telegram.isStreaming, _isStreaming)) {
      _telegram.isStreaming = _previousStreaming;
    }
    if (identical(_telegram.isPreloading, _isPreloading)) {
      _telegram.isPreloading = _previousPreloading;
    }
    if (identical(_telegram.hasActiveStream, _hasActiveStream)) {
      _telegram.hasActiveStream = _previousActive;
    }
    unawaited(_playbackRelease.whenComplete(_proxy.close));
    _search.dispose();
    _browseSearchFocus.dispose();
    _catalogueSearchController.dispose();
    _catalogueSearchFocus.dispose();
    _episodeChanges.dispose();
    super.dispose();
  }

  void _selectTab(int tab) {
    if (_library case final results? when tab != 2) {
      _finishCatalogueScroll(results);
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      if (tab == 0 && _tab != 0) {
        _historyCovers.removeWhere((key, _) => key.startsWith('home:'));
      }
      _tab = tab;
    });
    if (tab == 2 && _library != null) _reloadActiveCatalogue(_library!);
  }

  void _showChannelSearch({bool resetFilters = false}) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      if (resetFilters) {
        _search.clear();
        _browseSearchOpen = false;
        _browseFolderId = null;
        _browseFolderLoad = null;
      }
      _showSearchChannel = false;
      _tab = 1;
    });
  }

  void _updateBrowse(VoidCallback update) => setState(update);

  void _openBrowseSearch() {
    setState(() => _browseSearchOpen = true);
    _browseSearchFocus.requestFocus();
  }

  void _closeBrowseSearch() {
    _browseSearchFocus.unfocus();
    setState(() {
      _search.clear();
      _browseSearchOpen = false;
    });
  }

  void _selectBrowseFolder(int? id) => setState(() {
    _browseFolderId = id;
    _browseFolderLoad = id == null
        ? null
        : _telegram.loadChatFolder(id).then((_) => true, onError: (_) => false);
  });

  Future<void> _setVideoSort(LibrarySort sort) async {
    final settings = widget.music.settings;
    if (!mounted || sort == settings.videoPlayback.librarySort) return;
    setState(() {
      settings.videoPlayback.librarySort = sort;
      _playbackLibraryOrder = _library == null
          ? null
          : _sortedVideos(_library!);
    });
    widget.music.refreshSettings();
    try {
      await settings.save();
    } catch (_) {
      if (mounted) _notice('Could not save the Library sort order.');
    }
  }

  VoidCallback get _switchMusic =>
      widget.onMusic ?? () => Navigator.pop(context);

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 900;
    final topPadding = size.height < 560 ? 12.0 : 26.0;
    final settings = widget.music.settings;
    final content = SafeArea(
      bottom: false,
      child: AppPageWidth(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            size.width < 1180 ? 16 : 30,
            switch (_tab) {
              1 when !_showSearchChannel || _library == null => 6,
              2 => 0,
              _ => topPadding,
            },
            size.width < 1180 ? 16 : 26,
            0,
          ),
          child: LayoutBuilder(
            builder: (context, box) => ListenableBuilder(
              listenable: Listenable.merge([
                _telegram.structureChanges,
                widget.music.viewChanges,
              ]),
              builder: (context, _) => switch (_tab) {
                0 => ListenableBuilder(
                  listenable: _telegram.browseMediaChanges,
                  builder: (context, _) => _home(context),
                ),
                1 when !_showSearchChannel || _library == null =>
                  ListenableBuilder(
                    listenable: _telegram.browseMediaChanges,
                    builder: (context, _) => _channelSearch(context),
                  ),
                1 => _browser(context, box.maxWidth),
                _ => _videoLibrary(context, box.maxWidth, topPadding),
              },
            ),
          ),
        ),
      ),
    );
    final browser = PopScope(
      canPop: _tab == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _showingPlayer) return;
        if (_library case final results?
            when _tab == 2 && _libraryCollection == 0 && results.mixed) {
          if (results.catalogueSearchOpen) {
            _closeCatalogueSearch(results);
            return;
          }
          if (results.cataloguePage != null) {
            _openCataloguePage(results, null);
            return;
          }
        }
        if (_tab == 2 && _libraryCollection != 0) {
          _selectVideoCollection(0);
          return;
        }
        if (_tab == 1 && _showSearchChannel) {
          _showChannelSearch();
        } else if (_tab == 1 && _browseSearchOpen) {
          _closeBrowseSearch();
        } else {
          _selectTab(0);
        }
      },
      child: Scaffold(
        extendBody:
            !wide && settings.navigationStyle != AppNavigationStyle.fullWidth,
        bottomNavigationBar: wide
            ? null
            : AppNavigation(
                key: const ValueKey('video-navigation'),
                style: settings.navigationStyle,
                radius: settings.navigationRadius,
                reducedMotion: settings.reducedMotion,
                selected: _tab,
                onSelected: _selectTab,
                onHomeHold: _switchMusic,
                homeHoldHint: 'Switch to Music',
                libraryIcon: Icons.video_library_rounded,
              ),
        body: wide
            ? Row(
                children: [
                  SafeArea(
                    bottom: false,
                    right: false,
                    child: AppSidebar(
                      narrow: size.width < 1180,
                      short: size.height < 560,
                      icon: Icons.movie_rounded,
                      tagline: 'A LITTLE CLOSER TO CINEMA',
                      caption: 'YOUR VIDEOS. YOUR SPACE.\n\nIndependent. Open source.',
                      selected: _tab,
                      onSelected: _selectTab,
                      onHomeHold: _switchMusic,
                      homeHoldHint: 'Switch to Music',
                      libraryIcon: Icons.video_library_rounded,
                      onSettings: widget.onSettings,
                    ),
                  ),
                  Expanded(child: content),
                ],
              )
            : content,
      ),
    );
    final sources = _playbackSources;
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: _showingPlayer,
          child: TickerMode(enabled: !_showingPlayer, child: browser),
        ),
        if (sources != null)
          VideoPlayback(
            sources: sources,
            initialIndex: _playbackIndex,
            telegram: _telegram,
            music: widget.music,
            proxy: _proxy,
            createController: widget.createVideoController,
            displayTitle: _displayTitle,
            episodeArtwork: _episodeArtwork,
            episodeChanges: _episodeChanges,
            onOpened: _recordVideo,
            onWatched: () {
              if (mounted) setState(() {});
            },
            minimized: _videoMinimized,
            miniBottomInset: wide ? 0 : 80,
            browsingChannelId: _library?.channel.id,
            selectionRevision: _playbackSelection,
            libraryOrder: _playbackLibraryOrder,
            onBack: () {
              if (settings.videoPlayback.background) {
                _minimizePlayer();
              } else {
                unawaited(_closePlayer());
              }
            },
            onMinimize: _minimizePlayer,
            onExpand: () {
              FocusManager.instance.primaryFocus?.unfocus();
              setState(() => _videoMinimized = false);
            },
            onClose: () => unawaited(_closePlayer()),
            onRelease: (release) => _playbackRelease = release,
          ),
      ],
    );
  }

  // Scaffold reports the floating bar's height in the body padding.
  double _bottomPadding(BuildContext context) =>
      MediaQuery.paddingOf(context).bottom + (_videoMinimized ? 92 : 20);

  void _selectVideoCollection(int index) {
    if (_library case final results? when index != 0) {
      _finishCatalogueScroll(results);
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      if (_libraryCollection != index && index == 1) _historyCovers.clear();
      _libraryCollection = index;
    });
    if (index == 0 && _library != null) _reloadActiveCatalogue(_library!);
  }

  Widget _sortButton() => LibrarySortButton(
    selected: widget.music.settings.videoPlayback.librarySort,
    options: LibrarySort.videoValues,
    onSelected: _setVideoSort,
  );

  Widget _videoLibrary(BuildContext context, double width, double topPadding) {
    final settings = widget.music.settings;
    final horizontal =
        settings.libraryScrollDirection == LibraryScrollDirection.horizontal;
    final results = _library;
    // Scaffold consumes body insets; read them above the Scaffold.
    final keyboardOpen = MediaQuery.viewInsetsOf(this.context).bottom > 0;
    final mixed = _libraryCollection == 0 && results != null && results.mixed;
    final catalogue = mixed && results.cataloguePage == null;
    final searchOpen = mixed && results.catalogueSearchOpen;
    return LibraryLayout(
      keyboardOpen: keyboardOpen,
      topPadding: topPadding,
      collections: _collections,
      index: _libraryCollection,
      onSelected: _selectVideoCollection,
      refreshButton: horizontal && _libraryCollection == 0
          ? IconButton(
              tooltip: 'Refresh Library',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: !_ready || results?.loading == true ? null : _refresh,
            )
          : null,
      collectionAction: _libraryCollection == 0 && results != null
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _channelOrganization(results),
                if (catalogue)
                  IconButton(
                    tooltip: 'Uncategorized',
                    icon: const Icon(Icons.folder_outlined),
                    onPressed: () =>
                        _openCataloguePage(results, uncategorizedVideos),
                  ),
              ],
            )
          : null,
      searchButton: catalogue && !searchOpen
          ? DiscoverySearchButton(
              tooltip: 'Search Library',
              onPressed: () => _openCatalogueSearch(results),
            )
          : null,
      inlineSearch: searchOpen ? _catalogueSearch(results) : null,
      headerContent: catalogue && !keyboardOpen
          ? _catalogueFilters(results)
          : null,
      scrollCollapseKey:
          catalogue && !searchOpen && !keyboardOpen && !horizontal
          ? results.channel.id
          : null,
      onSettings: MediaQuery.sizeOf(context).width < 900
          ? widget.onSettings
          : null,
      titleKey: const ValueKey('page-title'),
      indicatorKey: const ValueKey('video-library-indicator'),
      reducedMotion: settings.reducedMotion,
      body: LibraryCollectionPager(
        key: const ValueKey('video-library-pager'),
        index: _libraryCollection,
        count: _collections.length,
        swipeEnabled: !horizontal,
        onChanged: _selectVideoCollection,
        reducedMotion: settings.reducedMotion,
        itemBuilder: (context, index) =>
            index == 0 ? _browser(context, width) : _videoHistory(context),
      ),
    );
  }

  Widget _videoHistory(BuildContext context) {
    final settings = widget.music.settings;
    return _libraryBrowser(
      context,
      list: VideoLibraryPage(
        data: settings.videoPlayback,
        save: settings.save,
        telegram: _telegram,
        historyArtwork: (source) =>
            _historyArtwork(source, videoRowDecodeSize(context)),
        displayTitle: _displayTitle,
        lookupDuration: _lookupVideoDuration,
        embedded: true,
        horizontal:
            settings.libraryScrollDirection ==
            LibraryScrollDirection.horizontal,
        changes: widget.music.viewChanges,
        bottomPadding: _bottomPadding(context),
        onPlay: (selected) => unawaited(_playLibrarySelection(selected)),
      ),
      panelKey: const ValueKey(('video-library-panel', 1)),
    );
  }

  Widget _libraryBrowser(
    BuildContext context, {
    bool loading = false,
    required Widget list,
    Key panelKey = const ValueKey(('video-library-panel', 0)),
  }) => LibraryContentPanel(panelKey: panelKey, loading: loading, body: list);

  void _openHomeChannel(MusicChat channel) {
    unawaited(_chooseChannel(channel, openLibrary: true));
  }

  Widget _emptyState({
    IconData icon = Icons.video_library_outlined,
    required String title,
    String? description,
    Widget? action,
  }) => MediaStatusCard(
    icon: icon,
    title: title,
    description: description,
    actions: [?action],
  );

  Widget _connectState() => _emptyState(
    title: 'Connect Telegram',
    icon: Icons.send_rounded,
    description: 'Connect your account to access your videos.',
    action: FilledButton.tonalIcon(
      onPressed: widget.onConnect,
      icon: const Icon(Icons.send_rounded),
      label: const Text('Connect Telegram'),
    ),
  );

  Widget _browser(BuildContext context, double width) {
    final decodeSize = videoRowDecodeSize(context);
    final searching = _tab == 1;
    final horizontal =
        !searching &&
        widget.music.settings.libraryScrollDirection ==
            LibraryScrollDirection.horizontal;
    final results = _library;
    if (!searching && results != null && results.mixed) {
      return _mixedLibrary(
        context,
        results,
        width - LibraryPanel.contentPadding.horizontal,
      );
    }
    final allVideos = results == null
        ? const <Track>[]
        : _sortedVideos(results);
    final series = searching ? null : results?.nativeSeries;
    final groups =
        !searching &&
            results != null &&
            series == null &&
            !results.preparingSeries &&
            _needsChannelEditions(
              results,
              plainSingleSeason:
                  results.pagedCatalogue?.plainSingleSeason == true,
            )
        ? _editions(results)
        : null;
    if (_tab == 2 && _libraryCollection == 0 &&
        (groups != null || series != null)) {
      _ensureEditionMetadata(results!, groups);
    }
    final repository = widget.channelMetadata;
    final otherEdition =
        groups != null &&
            groups.editions.isNotEmpty &&
            groups.byVideo.length < allVideos.length
        ? const VideoChannelEdition(key: 'other', label: 'Other videos')
        : null;
    final options = [...?(series?.editions ?? groups?.editions), ?otherEdition];
    VideoChannelEdition? videoEdition(String? id) =>
        series?.editionFor(id) ?? groups?.byVideo[id] ??
        (results?.videos.containsKey(id) == true ? otherEdition : null);

    final showOptions = repository != null && options.length > 1;
    final selectedEdition = showOptions
        ? videoEdition(results?.editionAnchor) ?? options.first
        : options.length == 1 &&
              options.single.title != null &&
              options.single.title?.key != results?.editionMatch?.selected?.key
        ? options.single
        : null;
    final videos = selectedEdition == null
        ? allVideos
        : series != null
        ? _seriesOrder(results!, series, selectedEdition.key)
        : results!.videosForEdition(
            allVideos,
            groups!,
            selectedEdition.key,
            otherEdition?.key,
          );
    final loading = results?.loading ?? false;
    final filmTitle = selectedEdition == null
        ? results?.editionMatch?.selected
        : selectedEdition.title;
    final film =
        !searching &&
            !loading &&
            repository != null &&
            allVideos.length == 1 &&
            (selectedEdition?.isMovie == true || filmTitle?.isMovie == true)
        ? videos.singleOrNull
        : null;
    final failed = results?.failed ?? false;
    final list = LibraryRefresh(
      key: ValueKey((horizontal, results)),
      onRefresh: _refresh,
      horizontal: horizontal,
      jumpButton: !searching,
      bottomInset: _bottomPadding(context),
      child: LayoutBuilder(
        builder: (context, box) {
          final columns = libraryRowColumns(
            context,
            box.maxWidth,
            videos.length,
          );
          Widget section(Widget child) => librarySection(
            child,
            horizontal: horizontal,
            width: box.maxWidth,
          );
          final scroll = CustomScrollView(
            key: ValueKey((searching, results, horizontal)),
            scrollDirection: horizontal ? Axis.horizontal : Axis.vertical,
            slivers: [
              if (!searching && results != null && repository != null)
                section(
                  ChannelMetadataHeader(
                    key: ValueKey(('channel-metadata', results.channel.id)),
                    channelId: results.channel.id,
                    channelName: results.channel.title,
                    repository: repository,
                    match: results.metadata,
                    metadataSources: results.metadataSources,
                    editions: showOptions ? options : const [],
                    edition: selectedEdition,
                    videoDetails: film == null
                        ? null
                        : _singleFilmDetails(film),
                    filmActions: film == null
                        ? null
                        : _videoActions(
                            film,
                            film.title,
                            editionVideos: videos,
                          ),
                    posterFallback: film == null
                        ? null
                        : _videoThumbnailFallback(film),
                    onEditionSelected: (edition) => setState(() {
                      results.editionAnchor = series?.first(edition.key) ?? allVideos
                          .firstWhere(
                            (video) =>
                                videoEdition(video.id)?.key == edition.key,
                          )
                          .id;
                    }),
                    onSelectionChanged: () => setState(() {
                      results.editionAnchor = null;
                      results.metadata = _readVideoMetadata(
                        results.channel.id,
                        repository.identifySavedFromSources(
                          results.channel.id,
                          results.metadataSources,
                        ),
                      );
                    }),
                    onPlay: videos.isEmpty
                        ? null
                        : () => unawaited(
                            _play(videos.first, editionVideos: videos),
                          ),
                  ),
                ),
              if (videos.isEmpty && !loading)
                section(
                  !_ready
                      ? _connectState()
                      : results == null
                      ? _emptyState(
                          icon: Icons.search_rounded,
                          title: 'Browse channel videos',
                          action: TextButton(
                            onPressed: _showChannelSearch,
                            child: const Text('Find a channel'),
                          ),
                        )
                      : _emptyState(
                          icon: failed
                              ? Icons.wifi_off_rounded
                              : Icons.video_library_outlined,
                          title: failed
                              ? 'Could not load videos'
                              : 'No playable videos found',
                          description: failed
                              ? 'Check your Telegram connection and pull down to refresh.'
                              : null,
                        ),
                ),
              if (film == null)
                libraryDirectionalRows(
                  horizontal: horizontal,
                  width: box.maxWidth,
                  columns: columns,
                  itemCount: videos.length,
                  itemBuilder: (context, index) {
                    final video = videos[index];
                    final watched = _isWatched(video);
                    final status = _episodeStatus(video, watched);
                    final source = VideoSource.telegram(video);
                    final (:title, :cover) = _episodePresentation(source);
                    final artwork = _episodeCover(
                      cover,
                      track: video,
                      decodeSize: decodeSize,
                      videoCoverKey: _videoCoverKey(source),
                    );
                    return VideoLibraryRow(
                      key: ValueKey(video.id),
                      title: title,
                      watched: watched,
                      subtitle: VideoRuntimeLabel(
                        duration: widget.music.settings.videoPlayback
                            .durationOf(source),
                        lookup: _lookupVideoDuration(source),
                        status: status,
                      ),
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
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _watchButton(video, watched),
                          _videoActions(video, title, editionVideos: videos),
                        ],
                      ),
                      onTap: () =>
                          unawaited(_play(video, editionVideos: videos)),
                    );
                  },
                ),
              if (!searching && !loading && failed)
                section(
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Center(
                      child: OutlinedButton.icon(
                        onPressed: _showChannelSearch,
                        icon: const Icon(Icons.explore_outlined),
                        label: const Text('Open Browse'),
                      ),
                    ),
                  ),
                ),
              if (!horizontal)
                SliverToBoxAdapter(
                  child: SizedBox(height: _bottomPadding(context)),
                ),
            ],
          );
          return horizontal
              ? Padding(
                  padding: EdgeInsets.only(bottom: _bottomPadding(context)),
                  child: scroll,
                )
              : scroll;
        },
      ),
    );
    if (!searching) {
      return _libraryBrowser(context, loading: loading, list: list);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: 'Back to channels',
              onPressed: _showChannelSearch,
              icon: const Icon(Icons.arrow_back_rounded),
            ),
            Expanded(
              child: Text(
                results!.channel.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            _sortButton(),
          ],
        ),
        const SizedBox(height: 8),
        if (loading) const LinearProgressIndicator(minHeight: 2),
        Expanded(child: list),
      ],
    );
  }
}

Future<Uint8List?> _loadTelegramVideoThumbnail(
  TelegramService telegram,
  ChannelMetadataRepository? repository,
  Track track, {
  bool restore = false,
  bool persistOnly = false,
}) {
  final scope = repository?.thumbnailScope?.call();
  bool currentScope() => repository?.thumbnailScope?.call() == scope;
  if (!restore &&
      track.coverFileId == null &&
      track.coverPreview == null &&
      track.remoteFileUniqueId == null) {
    return (persistOnly ? null : repository?.videoThumbnailArtwork(track.id)) ??
        Future.value();
  }

  Future<Uint8List?> download(Track reference) async {
    if (!currentScope()) return null;
    final legacy = reference.remoteFileUniqueId;
    if (repository != null && legacy != null && legacy != track.id) {
      final cached = await repository.videoThumbnailArtwork(legacy);
      if (cached != null && cached.isNotEmpty) return cached;
    }
    if (repository != null &&
        telegram.ready &&
        reference.fileId != null &&
        repository.thumbnailScope != null) {
      for (final id in {?legacy, track.id}) {
        final cached = await repository.recoverVerifiedVideoThumbnail(id);
        if (cached != null && cached.isNotEmpty) return cached;
      }
    }
    if (!currentScope()) return null;
    final id = reference.coverFileId;
    final full = id == null
        ? null
        : await telegram.videoThumbnail(id, reference.title);
    return full ?? reference.coverPreview;
  }

  Future<Uint8List?> load() async {
    final reference =
        restore &&
            track.fileId == null &&
            track.coverFileId == null &&
            track.coverPreview == null
        ? await telegram.videoArtworkTrack(track) ?? track
        : track;
    return download(reference);
  }

  if (persistOnly && repository != null) {
    return repository
        .cacheVideoThumbnailArtwork(track.id, load)
        .then((_) => null);
  }
  return repository?.videoThumbnailArtwork(track.id, load) ?? load();
}

class _TelegramVideoThumbnail extends StatefulWidget {
  const _TelegramVideoThumbnail({
    super.key,
    required this.telegram,
    required this.repository,
    required this.track,
    required this.restore,
    this.decodeSize,
  });

  final TelegramService telegram;
  final ChannelMetadataRepository? repository;
  final Track track;
  final bool restore;
  final int? decodeSize;

  @override
  State<_TelegramVideoThumbnail> createState() =>
      _TelegramVideoThumbnailState();
}

class _TelegramVideoThumbnailState extends State<_TelegramVideoThumbnail> {
  Future<Uint8List?>? _thumbnail;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_TelegramVideoThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.track.coverFileId != widget.track.coverFileId ||
        oldWidget.track.coverPreview != widget.track.coverPreview ||
        oldWidget.track.id != widget.track.id ||
        oldWidget.restore != widget.restore ||
        oldWidget.repository != widget.repository ||
        oldWidget.telegram != widget.telegram) {
      _load();
    }
  }

  void _load() {
    _thumbnail = _loadTelegramVideoThumbnail(
      widget.telegram,
      widget.repository,
      widget.track,
      restore: widget.restore,
    );
  }

  @override
  Widget build(BuildContext context) {
    const placeholder = VideoEpisodePlaceholder();
    Widget artwork(Uint8List bytes, Widget fallback) => Image.memory(
      bytes,
      fit: BoxFit.cover,
      cacheWidth: widget.decodeSize,
      width: double.infinity,
      height: double.infinity,
      errorBuilder: (_, _, _) => fallback,
    );

    final preview = widget.track.coverPreview;
    final fallback = preview == null
        ? placeholder
        : artwork(preview, placeholder);
    final thumbnail = _thumbnail;
    if (thumbnail == null) return fallback;
    return FutureBuilder(
      future: thumbnail,
      builder: (context, snapshot) {
        final data = snapshot.data;
        return snapshot.connectionState == ConnectionState.done && data != null
            ? artwork(data, fallback)
            : fallback;
      },
    );
  }
}

class _VideoChannelArtwork extends StatelessWidget {
  const _VideoChannelArtwork({
    required this.telegram,
    required this.fileId,
    required this.preview,
  });

  final TelegramService telegram;
  final int? fileId;
  final Uint8List? preview;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
      color: colors.secondaryContainer,
      child: Center(
        child: Icon(
          Icons.video_library_outlined,
          color: colors.onSecondaryContainer,
        ),
      ),
    );
    final preview = this.preview;
    final thumbnail = fileId;
    final fallback = preview != null
        ? Image.memory(
            preview,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => placeholder,
          )
        : placeholder;
    return thumbnail == null
        ? fallback
        : FutureBuilder<Uint8List?>(
            key: ValueKey(thumbnail),
            future: telegram.image(thumbnail),
            builder: (context, snapshot) => snapshot.data == null
                ? fallback
                : Image(
                    image: ResizeImage(MemoryImage(snapshot.data!), width: 480),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => fallback,
                  ),
          );
  }
}
