import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, listEquals, mapEquals;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';

import 'app_popups.dart';

import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/services.dart';
import 'package:media_kit_video/media_kit_video.dart' show VideoController;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:qr/qr.dart';

import 'models.dart';
import 'artist_merges.dart';
import 'account_sync_page.dart';
import 'rooms/listen_together.dart';
import 'rooms/listen_together_view.dart';
import 'rooms/room_bot_settings_view.dart';
import 'rooms/room_protocol.dart';
import 'sync/online_sync.dart';
import 'channel_metadata.dart';
import 'media_item_sheet.dart';
import 'offline_media_actions.dart';
import 'music_playlist_widgets.dart';
import 'playlist_photos.dart';
import 'library_search_cache.dart';
import 'music_artist_index.dart';
import 'music_library_order.dart';
import 'music_query_view.dart';
import 'telegram/library_index_cache.dart' show MusicBrowseArtist, MusicBrowsePage;
import 'library_widgets.dart';
import 'library_content.dart';
import 'lyrics.dart';
import 'lyrics_view.dart';
import 'player.dart';
import 'telegram/td_transport.dart' show TdException;
import 'telegram/telegram_service.dart';
import 'telegram/phone_login.dart';
import 'telegram/channel_library.dart';
import 'telegram_downloads.dart';
import 'device_library.dart';
import 'telegram_proxy_view.dart';
import 'telegram_song_update.dart';
import 'telegram_video_view.dart';
import 'video_settings.dart';
import 'video_watching_stats_view.dart';
import 'updater.dart';
import 'update_widgets.dart';
import 'wave_seek_bar.dart';
import 'now_playing_effects.dart';
import 'player_origin_snapshot.dart';
import 'data_files.dart';
import 'deepl_api.dart';
import 'deepl_settings_view.dart';
import 'tmdb_settings_view.dart';
import 'translation_direction_picker.dart';
import 'translation_usage.dart';
import 'stats_view.dart';
import 'listening.dart';
import 'release_notes.dart';
import 'app_navigation.dart';
import 'app_theme.dart';
import 'app_motion.dart';
import 'setup_view.dart';
import 'settings_view.dart';
import 'settings_licenses.dart';
import 'cache_management.dart';
import 'media_cache.dart';
import 'preference_widgets.dart';
import 'qr_code_painter.dart';

import 'discovery_widgets.dart';

part 'discovery_view.dart';

const accent = Color(0xFFC7B5FF), surface = Color(0xFF19171E);

class AuralisApp extends StatefulWidget {
  const AuralisApp({
    super.key,
    required this.player,
    required this.telegram,
    this.deepL,
    this.onlineSync,
    this.rooms,
    this.translationUsage,
    this.startupWarning,
    this.channelMetadata,
    this.installedVersion,
    this.updater,
    this.dataFiles = const DataFiles(),
    this.createVideoController,
    this.showSetup = false,
  });
  final PlayerController player;
  final TelegramService telegram;
  final DeepLApi? deepL;
  final OnlineSync? onlineSync;
  final ListenTogether? rooms;
  final TranslationUsage? translationUsage;
  final String? startupWarning;
  final ChannelMetadataRepository? channelMetadata;
  final String? installedVersion;
  final AppUpdater? updater;
  final DataFiles dataFiles;
  final VideoController Function()? createVideoController;
  final bool showSetup;
  @override
  State<AuralisApp> createState() => _AuralisAppState();
}

class _AuralisAppState extends State<AuralisApp> {
  static final _fallback = ColorScheme.fromSeed(
    seedColor: accent,
    brightness: Brightness.dark,
    primary: accent,
    surface: surface,
  );
  ColorScheme _scheme = _fallback;
  Object? _artworkIdentity;
  int _generation = 0;
  final _palettes = <Uint8List, Future<ColorScheme?>>{};
  late bool _settingUp;

  @override
  void initState() {
    super.initState();
    _settingUp = widget.showSetup;
    unawaited(widget.telegram.offline.load());
    widget.player.viewChanges.addListener(_artworkChanged);
    widget.telegram.structureChanges.addListener(_artworkChanged);
    widget.telegram.coverChanges.addListener(_currentCoverChanged);
    _artworkChanged();
  }

  @override
  void didUpdateWidget(AuralisApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player ||
        oldWidget.telegram != widget.telegram) {
      oldWidget.player.viewChanges.removeListener(_artworkChanged);
      oldWidget.telegram.structureChanges.removeListener(_artworkChanged);
      oldWidget.telegram.coverChanges.removeListener(_currentCoverChanged);
      widget.player.viewChanges.addListener(_artworkChanged);
      widget.telegram.structureChanges.addListener(_artworkChanged);
      widget.telegram.coverChanges.addListener(_currentCoverChanged);
      unawaited(widget.telegram.offline.load());
      _artworkIdentity = null;
      _artworkChanged();
    }
  }

  void _currentCoverChanged() {
    if (widget.telegram.coverChanges.value?.id ==
        widget.player.current?.fileId) {
      _artworkChanged();
    }
  }

  void _artworkChanged() {
    final track = widget.player.current;
    final cover = switch (track) {
      final song? when song.fileId != null && widget.telegram.ready =>
        widget.telegram.cover(song),
      _ => null,
    };
    final identity = (
      track?.id,
      track?.coverFileId,
      track?.coverPreview,
      cover,
    );
    if (identity == _artworkIdentity) return;
    _artworkIdentity = identity;
    final generation = ++_generation;
    final cached = track == null ? null : widget.telegram.cachedCover(track);
    unawaited(_loadPalette(cached ?? track?.coverPreview, cover, generation));
  }

  Future<ColorScheme?> _extract(Uint8List bytes) async {
    try {
      return await ColorScheme.fromImageProvider(
        provider: ResizeImage(MemoryImage(bytes), width: 96),
        brightness: Brightness.dark,
      );
    } catch (_) {
      return null; // Missing or damaged artwork keeps the fallback theme.
    }
  }

  Future<void> _loadPalette(
    Uint8List? preview,
    Future<Uint8List?>? cover,
    int generation,
  ) async {
    Future<bool> apply(Uint8List? bytes) async {
      if (!mounted || generation != _generation || bytes == null) return false;
      if (_palettes.length >= 8 && !_palettes.containsKey(bytes)) {
        _palettes.remove(_palettes.keys.first);
      }
      final palette = await _palettes.putIfAbsent(bytes, () => _extract(bytes));
      if (mounted && generation == _generation && palette != null) {
        if (_scheme != palette) setState(() => _scheme = palette);
        return true;
      }
      return false;
    }

    var hasPalette = await apply(preview);
    try {
      final full = await cover;
      if (!identical(preview, full)) {
        hasPalette = await apply(full) || hasPalette;
      }
    } catch (_) {
      // A failed full-size cover must not discard a usable preview palette.
    }
    if (!hasPalette &&
        mounted &&
        generation == _generation &&
        _scheme != _fallback) {
      setState(() => _scheme = _fallback);
    }
  }

  @override
  void dispose() {
    ++_generation;
    widget.player.viewChanges.removeListener(_artworkChanged);
    widget.telegram.structureChanges.removeListener(_artworkChanged);
    widget.telegram.coverChanges.removeListener(_currentCoverChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Auralis',
    themeAnimationDuration: Duration(
      milliseconds:
          widget.player.settings.reducedMotion ||
              WidgetsBinding
                  .instance
                  .platformDispatcher
                  .accessibilityFeatures
                  .disableAnimations
          ? 0
          : 350,
    ),
    theme: auralisTheme(_scheme),
    scrollBehavior: const AuralisScrollBehavior(),
    builder: (context, child) => ListenableBuilder(
      listenable: widget.player.viewChanges,
      builder: (_, _) => AuralisMotion(
        disabled: widget.player.settings.reducedMotion,
        child: child!,
      ),
    ),
    home: _settingUp
        ? SetupView(
            player: widget.player,
            telegram: widget.telegram,
            version: widget.installedVersion ?? currentReleaseVersion,
            files: widget.dataFiles,
            connectBuilder: (_) => PlayerShell(
              player: widget.player,
              telegram: widget.telegram,
              setupMode: true,
            ),
            onFinished: () => setState(() => _settingUp = false),
          )
        : PlayerShell(
            startOnHome: true,
            channelMetadata: widget.channelMetadata,
            player: widget.player,
            telegram: widget.telegram,
            deepL: widget.deepL,
            onlineSync: widget.onlineSync,
            rooms: widget.rooms,
            translationUsage: widget.translationUsage,
            startupWarning: widget.startupWarning,
            updater: widget.updater,
            installedVersion: widget.installedVersion,
            dataFiles: widget.dataFiles,
            createVideoController: widget.createVideoController,
          ),
  );
}

enum _Page { home, browse, library, telegram, nowPlaying, settings }

const _mainPages = [_Page.home, _Page.browse, _Page.library];

class PlayerShell extends StatefulWidget {
  const PlayerShell({
    super.key,
    required this.player,
    required this.telegram,
    this.deepL,
    this.onlineSync,
    this.rooms,
    this.translationUsage,
    this.startupWarning,
    this.channelMetadata,
    this.installedVersion,
    this.updater,
    this.dataFiles = const DataFiles(),
    this.createVideoController,
    this.setupMode = false,
    this.startOnHome = false,
  });
  final PlayerController player;
  final TelegramService telegram;
  final DeepLApi? deepL;
  final OnlineSync? onlineSync;
  final ListenTogether? rooms;
  final TranslationUsage? translationUsage;
  final String? startupWarning;
  final ChannelMetadataRepository? channelMetadata;
  final String? installedVersion;
  final AppUpdater? updater;
  final DataFiles dataFiles;
  final VideoController Function()? createVideoController;
  final bool setupMode, startOnHome;
  @override
  State<PlayerShell> createState() => _PlayerShellState();
}

class _PlayerShellState extends State<PlayerShell>
    with SingleTickerProviderStateMixin {
  ColorScheme get _colors => Theme.of(context).colorScheme;
  _Page get _rootPage => widget.startOnHome ? _Page.home : _Page.library;
  late _Page destination = _rootPage;
  late _Page _primaryPage = _rootPage;
  bool _mixExpanded = false;
  ({int day, int revision, List<Track> tracks})? _dailyShuffle;
  Object? _homeMusicKey;
  Future<(List<Track>, List<Track>, bool)>? _homeMusicQuery;
  int _musicPlayRequest = 0;
  late bool _videoMode;
  void _toggleMixExpanded() => setState(() => _mixExpanded = !_mixExpanded);
  void _openRecent() {
    _navigate(_Page.library);
    _selectLibraryCollection('Recently played');
  }

  void _openMusicChannels() => _navigate(_Page.browse);

  Future<void> _listenTogether() async {
    final rooms = widget.rooms;
    if (rooms == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (roomContext) => ListenTogetherPage(
          rooms: rooms,
          files: widget.dataFiles,
          onOpenLibrary: () {
            Navigator.of(roomContext).pop();
            _navigate(_Page.library);
            _selectLibraryCollection('All songs');
          },
          onConnectTelegram: () {
            Navigator.of(roomContext).pop();
            _openTelegram();
          },
        ),
      ),
    );
  }

  Future<void> _playLibrarySong(
    Track track,
    List<Track> visible, {
    Future<void> Function()? queryPlayback,
  }) async {
    final rooms = widget.rooms;
    if (rooms == null ||
        !rooms.active ||
        rooms.locallyPaused ||
        !rooms.mayChooseLibrarySong ||
        track.localUri != null ||
        track.fileId == null) {
      if (queryPlayback != null) {
        await queryPlayback();
      } else {
        await player.play(track, from: visible);
      }
      return;
    }
    if (!rooms.connected) {
      _notice('The room is reconnecting. Try this song again shortly.');
      return;
    }
    if (rooms.addingSong) return;
    await rooms.playSong(track);
    if (rooms.notice case final message?) _notice(message);
  }

  Future<void> _addRoomSong(Track song) async {
    final rooms = widget.rooms;
    if (rooms == null || !rooms.allows(RoomPermission.queue)) return;
    final approved = await confirmAuralisAction(
      context,
      title: 'Share this song?',
      message:
          'Auralis will try to play “${song.title}” from Telegram for everyone. If your bot is configured, Auralis may forward the song through it where Telegram permits sharing.',
      confirmLabel: 'Add to room',
    );
    if (approved != true || !mounted || rooms.addingSong) return;
    if (!rooms.allows(RoomPermission.queue)) return;
    await rooms.add(song);
    if (rooms.active) _notice(rooms.notice ?? 'Added to the room queue.');
  }

  void _handleRoomOrLocalTransport(String action) {
    final rooms = widget.rooms;
    if (rooms?.active == true && !rooms!.locallyPaused && rooms.current != null) {
      if (action == 'toggle') {
        final playing = rooms.snapshot?.playback.playing == true;
        if (rooms.allows(playing ? RoomPermission.pause : RoomPermission.play)) {
          unawaited(rooms.command(playing ? 'pause' : 'play'));
        } else if (playing) {
          rooms.pauseHere();
        }
      } else if (action == 'previous') {
        if (rooms.allows(RoomPermission.seek)) unawaited(rooms.command('seek', position: 0));
      } else if (rooms.allows(RoomPermission.skip)) {
        unawaited(rooms.command('skip'));
      }
      return;
    }
    if (player.restoringData) return;
    unawaited(switch (action) {
      'toggle' => player.togglePlayback(),
      'previous' => player.previous(),
      _ => player.next(),
    });
  }

  void _selectArtist(String? artist) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selectedArtist = artist;
      search.clear();
    });
  }

  _Page _playerOrigin = _Page.library;
  bool showLyrics = false;
  String collection = 'All songs';
  String? selectedPlaylist, _selectedArtist;
  PageStorageBucket _sortedMusicScroll = PageStorageBucket();
  late LibrarySort _displayedMusicSort = player.settings.librarySort;
  late final LyricsRepository lyrics;
  late final _localLyricsCache = MediaCache(
    Directory(p.join(player.settings.file.parent.path, 'local-lyrics')),
  );
  int _cacheGeneration = 0, _cachedTracks = 0, _cacheTotal = 0;
  bool _cachingLibrary = false;
  ({
    String summary,
    (String?, String) scope,
    List<({Track track, String details})> issues,
  })?
  _cacheReport;
  final search = TextEditingController();
  final _musicSearch = LibrarySearchCache<Track>(
    (track) => '${track.title} ${track.artist} ${track.source}'.toLowerCase(),
  );
  late final _nativeMusicOrder = MusicLibraryOrder(() {
    if (mounted) setState(() {});
  });
  (ChannelLibrary, int, ListeningStats, int)? _artistIndexKey;
  Map<String, String>? _artistIndexAliases;
  List<ArtistGroup>? _artistIndex;
  bool _artistIndexRunning = false;

  void _prepareArtistIndex(
    List<Track> tracks, Map<String, String> aliases,
    (ChannelLibrary, int, ListeningStats, int) indexKey,
  ) {
    if (_artistIndexRunning) return;
    _artistIndexRunning = true;
    final counts = {
      for (final entry in indexKey.$3.tracks.entries)
        if (entry.value.plays != 0) entry.key: entry.value.plays,
    };
    unawaited(() async {
      List<ArtistGroup>? computed;
      try {
        computed = await MusicArtistIndex.prepare(tracks, aliases, counts);
      } catch (_) {
        // The in-process calculation also supports older cores.
      }
      if (!mounted) return;
      setState(() {
        _artistIndexRunning = false;
        _artistIndexKey = indexKey;
        _artistIndexAliases = aliases;
        _artistIndex = computed;
      });
    }());
  }

  late final _nativeCollectionOrder = MusicLibraryOrder(() {
    if (mounted) setState(() {});
  });
  List<Track>? _indexedCollection;
  int _indexedCollectionRevision = 0;

  Timer? _librarySearchTimer;
  String _searchText = '', _libraryQuery = '';
  String get _musicQuery => _libraryQuery.trim().toLowerCase();
  final _discoveryFocus = FocusNode(), _librarySearchFocus = FocusNode();
  bool _browseSearchOpen = false, _librarySearchOpen = false;
  SettingsSection? _settingsSection;
  final _settingsSearch = TextEditingController();
  bool _telegramFromSettings = false;
  late final ChannelLibrary library;
  late final Listenable _shellUpdates;
  late final AnimationController _dismissPlayer;
  late final _playerHeaderOpacity = ReverseAnimation(_dismissPlayer)
      .drive(CurveTween(curve: const Interval(.32, .83)));
  final _dockKey = GlobalKey();
  final _surfaceKey = GlobalKey();
  AuralisNotice? _queueUndoNotice;
  static const _miniPlayerRadius = 28.0;
  Rect? _dockBounds;
  Size? _dockViewport;
  double _playerTravel = 1;
  bool _draggingPlayerSurface = false;
  bool _closingPlayer = false;
  Timer? _volumeTimer;
  bool _showVolume = false;
  List<Track> _artworkWindow = const [];
  Object? _artworkContext, _lyricRequest;
  Track? _metadataTrack;
  bool _metadataPlaybackStarted = false;
  int _artworkGeneration = 0, _lyricGeneration = 0;
  PlayerController get player => widget.player;
  TelegramService get telegram => widget.telegram;
  @override
  void initState() {
    super.initState();
    _videoMode =
        widget.startOnHome &&
        player.settings.defaultInterface == AppInterface.video;
    _dismissPlayer = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 440),
      reverseDuration: const Duration(milliseconds: 500),
    );
    lyrics = LyricsRepository(
      cache: () => telegram.mediaCache,
      localCache: _localLyricsCache,
      preferences: player.settings,
      deepL: widget.deepL,
      usage: widget.translationUsage,
    );
    library = ChannelLibrary(telegram, player.settings);
    _shellUpdates = Listenable.merge([
      player.viewChanges,
      telegram.structureChanges,
      library,
    ]);
    player.viewChanges.addListener(_prepareMedia);
    telegram.structureChanges.addListener(_prepareMedia);
    library.addListener(_prepareMedia);
    HardwareKeyboard.instance.addHandler(_volumeKey);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _prepareMedia();
    });
    search.addListener(_changed);
    if (widget.installedVersion != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(
            maybeShowWhatsNew(
              context,
              player.settings,
              widget.installedVersion!,
            ),
          );
        }
      });
    }
  }

  bool _volumeKey(KeyEvent event) {
    if (!mounted ||
        player.restoringData ||
        (event is! KeyDownEvent && event is! KeyRepeatEvent) ||
        ![
          TargetPlatform.windows,
          TargetPlatform.linux,
          TargetPlatform.macOS,
        ].contains(Theme.of(context).platform) ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    final editing = FocusManager.instance.primaryFocus?.context;
    if (editing?.widget is EditableText ||
        editing?.findAncestorWidgetOfExactType<EditableText>() != null) {
      return false;
    }
    final step = event.logicalKey == LogicalKeyboardKey.arrowUp
        ? 5
        : event.logicalKey == LogicalKeyboardKey.arrowDown
        ? -5
        : 0;
    if (step == 0) return false;
    unawaited(player.setVolume(player.settings.volume + step));
    _volumeTimer?.cancel();
    setState(() => _showVolume = true);
    _volumeTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _showVolume = false);
    });
    return true;
  }

  void _prepareMedia() {
    player.attachMusicRepository(
      library.queryBacked ? telegram.libraryIndex : null,
    );
    if (library.trackTotal == 0) {
      _musicSearch.clear();
      _nativeMusicOrder.clear();
      _nativeCollectionOrder.clear();
      _indexedCollection = null;
    } else {
      _nativeMusicOrder.invalidate(library.trackRevision);
    }
    if (!mounted) return;
    if (_queueUndoNotice case final notice? when player.queue.isNotEmpty) {
      _queueUndoNotice = null;
      notice.close();
    }
    final settings = player.settings;
    final scope = telegram.mediaCache.directory?.path;
    final track = player.current;
    if (!identical(track, _metadataTrack)) {
      _metadataTrack = track;
      _metadataPlaybackStarted = false;
    }
    _metadataPlaybackStarted =
        _metadataPlaybackStarted || player.loading || player.audio.playing;
    final source = player.queue;
    final start = math.max(0, player.index);
    final count = track == null ? 0 : math.min(source.length, 11);
    final window = <Track>[
      if (count > 0) source[start],
      if (count > 1 && (start + 1 < source.length || player.repeat))
        source[(start + 1) % source.length],
      if (count > 0 && start > 0 && (!player.repeat || source.length > count))
        source[start - 1],
      for (var offset = 2; offset < count; offset++)
        if (start + offset < source.length || player.repeat)
          source[(start + offset) % source.length],
    ];
    final view = View.maybeOf(context);
    final devicePixelRatio = view?.devicePixelRatio ?? 1;
    final artworkKey = (telegram.ready, scope, devicePixelRatio);
    if (artworkKey != _artworkContext || !listEquals(window, _artworkWindow)) {
      _artworkContext = artworkKey;
      _artworkWindow = window;
      final generation = ++_artworkGeneration;
      bool active() =>
          mounted &&
          generation == _artworkGeneration &&
          telegram.ready &&
          scope == telegram.mediaCache.directory?.path;
      if (active()) {
        unawaited(_warmArtwork(window, devicePixelRatio, active));
      }
    }
    final lyricKey = (
      telegram.ready,
      scope,
      track,
      _metadataPlaybackStarted,
      settings.automaticLyrics,
      settings.automaticTranslation,
      settings.lyricsFirst,
      settings.lyricsFallback,
      settings.translationFirst,
      settings.translationFallback,
      settings.translationDirection,
      lyrics.selectedDeepLKeyId,
    );
    if (lyricKey != _lyricRequest) {
      _lyricRequest = lyricKey;
      final generation = ++_lyricGeneration;
      bool active() =>
          mounted &&
          generation == _lyricGeneration &&
          identical(player.current, track) &&
          telegram.ready &&
          scope == telegram.mediaCache.directory?.path;
      if (track != null &&
          _metadataPlaybackStarted &&
          settings.automaticLyrics &&
          active()) {
        unawaited(
          lyrics
              .prepare(track, active: active, loadEmbedded: _embeddedLyrics)
              .catchError((Object _) => null),
        );
      }
    }
  }

  Future<Lyrics?> _embeddedLyrics(Track track) => telegram.embeddedLyrics(track);

  Future<void> _warmArtwork(
    List<Track> tracks,
    double devicePixelRatio,
    bool Function() active,
  ) async {
    for (var index = 0; index < tracks.length; index++) {
      if (!active()) return;
      final track = tracks[index];
      final bytes =
          telegram.cachedCover(track) ??
          await telegram.savedCover(track, active: active);
      if (!mounted || !active()) return;
      if (bytes == null) continue;
      final neighboring =
          index < 2 ||
          (player.index > 0 &&
              identical(track, player.queue[player.index - 1]));
      final widths = {
        96,
        640,
        if (neighboring) ...[
          _playerDecodeWidth(380, devicePixelRatio),
          _playerDecodeWidth(410, devicePixelRatio),
        ],
      };
      for (final width in widths) {
        if (!mounted || !active()) return;
        final image = ResizeImage(MemoryImage(bytes), width: width);
        if (PaintingBinding.instance.imageCache.containsKey(
          await image.obtainKey(ImageConfiguration.empty),
        )) {
          continue;
        }
        if (!mounted || !active()) return;
        await precacheImage(image, context, onError: (_, _) {});
      }
    }
  }

  bool get _keyboardOpen => MediaQuery.viewInsetsOf(context).bottom > 0;

  double get _dockPadding {
    if (_keyboardOpen) return 16;
    final size = MediaQuery.sizeOf(context);
    final navigation =
        !widget.setupMode &&
            size.width < 900 &&
            player.settings.navigationStyle != AppNavigationStyle.fullWidth
        ? 80 + MediaQuery.paddingOf(context).bottom
        : 0;
    if (player.current == null) return navigation + 16;
    final width =
        size.width -
        (size.width >= 1180
            ? 202
            : size.width >= 900
            ? 72
            : 0);
    return navigation +
        (width >= 600 ? 92 : 108) +
        math.max(0, MediaQuery.textScalerOf(context).scale(1) - 1) * 40;
  }

  void _changed() {
    final text = search.text;
    if (!mounted || text == _searchText) return;
    _searchText = text;
    _librarySearchTimer?.cancel();
    if (destination == _Page.library &&
        text.trim().isNotEmpty &&
        library.trackTotal >= 1500) {
      _librarySearchTimer = Timer(const Duration(milliseconds: 100), () {
        if (mounted) setState(() => _libraryQuery = text);
      });
    } else {
      setState(() => _libraryQuery = text);
    }
  }

  void _navigate(
    _Page page, {
    bool openLyrics = false,
    bool draggingDock = false,
  }) {
    final opening =
        page == _Page.nowPlaying && (destination != page || _closingPlayer);
    final reduced = _reducedPlayerMotion;
    if (page != _Page.nowPlaying) {
      // Cancel a pending close before another page (or a new open) takes over.
      _draggingPlayerSurface = false;
      _dismissPlayer.reset();
    } else if (opening) {
      if (destination != page) {
        _playerOrigin = destination;
        _dockViewport = MediaQuery.sizeOf(context);
        final dock = _dockKey.currentContext?.findRenderObject();
        final surface = _surfaceKey.currentContext?.findRenderObject();
        if (dock is RenderBox && surface is RenderBox && dock.hasSize) {
          _dockBounds =
              surface.globalToLocal(dock.localToGlobal(Offset.zero)) &
              dock.size;
        } else {
          _dockBounds = null;
        }
        // A second pointer event can arrive before the first expanded frame.
        _playerTravel = math.max(
          1,
          _dockBounds?.top ??
              (surface is RenderBox && surface.hasSize
                  ? surface.size.height
                  : 1),
        );
      }
      if (reduced) {
        _dismissPlayer.reset();
      } else if (draggingDock) {
        _dismissPlayer.value = 1;
      } else {
        if (destination != page) _dismissPlayer.value = 1;
        unawaited(_movePlayer(0));
      }
    }
    if (page == _Page.settings) {
      _settingsSection = null;
      _settingsSearch.clear();
    }
    final leavingPage = page != destination && page != _Page.nowPlaying;
    if (leavingPage) {
      FocusManager.instance.primaryFocus?.unfocus();
      search.clear();
    }
    setState(() {
      if (leavingPage) {
        _browseSearchOpen = false;
        _librarySearchOpen = false;
      }
      if (_mainPages.contains(page)) _primaryPage = page;
      destination = page;
      _closingPlayer = false;
      showLyrics = openLyrics;
    });
  }

  void _back() {
    if (destination == _Page.telegram && _telegramFromSettings) {
      setState(() {
        _telegramFromSettings = false;
        destination = _Page.settings;
        _settingsSection = SettingsSection.privacy;
      });
    } else if (destination == _Page.settings && _settingsSection != null) {
      setState(() => _settingsSection = null);
    } else if (destination == _Page.nowPlaying) {
      if (showLyrics) {
        setState(() => showLyrics = false);
      } else {
        unawaited(_closeNowPlaying());
      }
    } else if (destination == _Page.library && _librarySearchOpen) {
      _closeLibrarySearch();
    } else if (destination == _Page.library && _selectedArtist != null) {
      _selectArtist(null);
    } else if (destination == _Page.browse && _browseSearchOpen) {
      _closeDiscoverySearch();
    } else if (destination == _Page.settings || destination == _Page.telegram) {
      _navigate(_primaryPage);
    } else if (destination != _rootPage) {
      _navigate(_rootPage);
    }
  }

  @override
  void dispose() {
    ++_cacheGeneration;
    ++_artworkGeneration;
    ++_lyricGeneration;
    _volumeTimer?.cancel();
    _librarySearchTimer?.cancel();
    _nativeMusicOrder.close();
    _nativeCollectionOrder.close();
    HardwareKeyboard.instance.removeHandler(_volumeKey);
    player.viewChanges.removeListener(_prepareMedia);
    telegram.structureChanges.removeListener(_prepareMedia);
    library.removeListener(_prepareMedia);
    _dismissPlayer.dispose();
    lyrics.close();
    library.dispose();
    search.dispose();
    _settingsSearch.dispose();
    _discoveryFocus.dispose();
    _librarySearchFocus.dispose();
    super.dispose();
  }

  Future<void> _closeNowPlaying({double? velocity}) async {
    if (_closingPlayer || destination != _Page.nowPlaying) return;
    final reduced = _reducedPlayerMotion;
    setState(() => _closingPlayer = true);
    _draggingPlayerSurface = false;
    if (!reduced) {
      try {
        // Continue from the current position if Back interrupts opening.
        await _movePlayer(1, velocity: velocity).orCancel;
      } on TickerCanceled {
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      // A sidebar navigation during dismissal takes precedence.
      if (destination == _Page.nowPlaying) {
        destination = _playerOrigin;
        showLyrics = false;
      }
      _closingPlayer = false;
      _dismissPlayer.reset();
    });
  }

  Widget _pageContent(_Page page, {required bool narrow, bool short = false}) {
    final immersiveLyrics = page == _Page.nowPlaying && showLyrics;
    final body = AnimatedSwitcher(
      layoutBuilder: (current, _) => current ?? const SizedBox.shrink(),
      duration: Duration(
        milliseconds: page == _Page.nowPlaying || _reducedPlayerMotion
            ? 0
            : 180,
      ),
      child: KeyedSubtree(
        key: ValueKey((page, immersiveLyrics)),
        child: switch (page) {
          _Page.home => _home(),
          _Page.browse => ListenableBuilder(
            listenable: telegram.browseMediaChanges,
            builder: (_, _) => _discover(),
          ),
          _Page.library => _library(),
          _Page.telegram => _telegramSignIn(),
          _Page.settings => _settingsPage(),
          _Page.nowPlaying =>
            immersiveLyrics
                ? LyricsView(
                    backgroundColor: Colors.transparent,
                    player: player,
                    repository: lyrics,
                    files: widget.dataFiles,
                    loadEmbedded: _embeddedLyrics,
                    saveSongWithLyrics: _saveSongWithLyrics,
                    artwork: Artwork(
                      seed: player.current?.title ?? 'Auralis',
                      telegram: telegram,
                      track: player.current,
                      cornerRadius: 0,
                      showPreview: false,
                    ),
                    onBack: () => setState(() => showLyrics = false),
                  )
                : _nowPlaying(),
        },
      ),
    );
    final content = Padding(
      padding: immersiveLyrics
          ? EdgeInsets.zero
          : EdgeInsets.fromLTRB(
              narrow ? 16 : 30,
              page == _Page.browse ? 6 : (short ? 12 : 26),
              narrow ? 16 : 26,
              0,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!immersiveLyrics &&
              page != _Page.home &&
              page != _Page.browse &&
              page != _Page.library) ...[
            if (page == _Page.nowPlaying)
              FadeTransition(
                opacity: _playerHeaderOpacity,
                child: _header(narrow, short: short, page: page),
              )
            else
              _header(narrow, short: short, page: page),
            SizedBox(height: short ? 10 : 22),
          ],
          if (widget.startupWarning != null) _banner(widget.startupWarning!),
          if (player.settingsSaveFailed) _saveNotice(),
          if (player.error ?? player.audio.error case final String error)
            _banner(error),
          Expanded(
            child: page == _Page.nowPlaying
                ? _fadePlayerBody(
                    body,
                    key: const ValueKey('now-playing-content-opacity'),
                  )
                : body,
          ),
        ],
      ),
    );
    return switch (page) {
      _Page.home ||
      _Page.browse ||
      _Page.library => AppPageWidth(child: content),
      _Page.settings => AppPageWidth(maxWidth: 1056, child: content),
      _ => content,
    };
  }

  Widget _originContent() => LayoutBuilder(
    builder: (context, box) {
      final viewport = MediaQuery.sizeOf(context);
      final page = destination == _Page.nowPlaying
          ? _playerOrigin
          : destination;
      final compact = viewport.width < 900 && !_keyboardOpen;
      final floatingNavigation =
          compact &&
          player.settings.navigationStyle != AppNavigationStyle.fullWidth;
      final narrow = viewport.width < 1180;
      final short = viewport.height < 560;
      return Stack(
        key: const ValueKey('floating-player-layer'),
        fit: StackFit.expand,
        children: [
          Column(
            children: [
              Expanded(
                child: _pageContent(page, narrow: narrow, short: short),
              ),
              if (compact && !floatingNavigation) _bottomNavigation(page: page),
            ],
          ),
          if (floatingNavigation)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _bottomNavigation(page: page),
            ),
          if (!_keyboardOpen && player.current != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: compact ? 80 + MediaQuery.paddingOf(context).bottom : 8,
              child: TickerMode(
                enabled: destination != _Page.nowPlaying,
                child: Opacity(
                  opacity: destination == _Page.nowPlaying ? 0 : 1,
                  child: _transport(),
                ),
              ),
            ),
        ],
      );
    },
  );

  bool get _reducedPlayerMotion =>
      player.settings.reducedMotion || MediaQuery.disableAnimationsOf(context);

  void _dragPlayer(DragUpdateDetails details) {
    if (_reducedPlayerMotion) return;
    _dismissPlayer.value =
        (_dismissPlayer.value + details.delta.dy / _playerTravel).clamp(
          0.0,
          1.0,
        );
  }

  TickerFuture _movePlayer(double target, {double? velocity}) {
    return _dismissPlayer.animateWith(
      SpringSimulation(
        SpringDescription.withDurationAndBounce(
          duration: const Duration(milliseconds: 440),
        ),
        _dismissPlayer.value,
        target,
        (velocity ?? _dismissPlayer.velocity).clamp(-6.0, 6.0),
        // Stop once the remaining motion is below a logical pixel, rather than
        // keeping the finished-looking card locked for a long spring tail.
        tolerance: Tolerance(
          distance: 1 / _playerTravel,
          velocity: 10 / _playerTravel,
        ),
        snapToEnd: true,
      ),
    );
  }

  Widget _fadePlayerBody(Widget body, {Key? key}) => AnimatedBuilder(
    animation: _dismissPlayer,
    child: body,
    builder: (context, child) {
      final opacity = const Interval(
        .28,
        .90,
      ).transform(1 - _dismissPlayer.value);
      return IgnorePointer(
        ignoring: opacity == 0,
        child: Opacity(key: key, opacity: opacity, child: child),
      );
    },
  );

  void _settlePlayer(DragEndDetails details) {
    _draggingPlayerSurface = false;
    final speed = details.primaryVelocity ?? 0;
    final closing = speed.abs() > 500 ? speed > 0 : _dismissPlayer.value > .18;
    if (closing) {
      unawaited(_closeNowPlaying(velocity: speed / _playerTravel));
    } else if (_reducedPlayerMotion) {
      _dismissPlayer.reset();
    } else {
      unawaited(_movePlayer(0, velocity: speed / _playerTravel));
    }
  }

  void _settleDock(DragEndDetails details) {
    if (_reducedPlayerMotion) return;
    final speed = details.primaryVelocity ?? 0;
    final opening = speed.abs() > 500 ? speed < 0 : _dismissPlayer.value < .82;
    if (opening) {
      unawaited(_movePlayer(0, velocity: speed / _playerTravel));
    } else {
      unawaited(_closeNowPlaying(velocity: speed / _playerTravel));
    }
  }

  Widget _playerSurface({required Widget child}) => LayoutBuilder(
    key: _surfaceKey,
    builder: (context, box) {
      final expanded = destination == _Page.nowPlaying;
      final track = player.current;
      final full = Offset.zero & box.biggest;
      final viewport = MediaQuery.sizeOf(context);
      final previousViewport = _dockViewport ?? viewport;
      final saved = _dockBounds?.shift(
        Offset(0, viewport.height - previousViewport.height),
      );
      final mini = saved == null
          ? Rect.fromLTWH(
              12,
              math.max(0, full.height - 120),
              math.max(0, full.width - 24),
              100,
            )
          : Rect.fromLTRB(
              saved.left.clamp(0.0, full.width),
              saved.top.clamp(0.0, math.max(0, full.height - 1)),
              (saved.right + viewport.width - previousViewport.width).clamp(
                1.0,
                full.width,
              ),
              saved.bottom.clamp(1.0, full.height),
            );
      _playerTravel = math.max(1, mini.top);
      final content = expanded
          ? RepaintBoundary(
              child: GestureDetector(
                // The artwork pager keeps horizontal gestures; lyrics keeps scrolling.
                behavior: HitTestBehavior.opaque,
                dragStartBehavior: DragStartBehavior.down,
                onVerticalDragStart: showLyrics || _closingPlayer
                    ? null
                    : (_) {
                        _draggingPlayerSurface = true;
                        _dismissPlayer.stop();
                      },
                onVerticalDragUpdate: showLyrics || _closingPlayer
                    ? null
                    : _dragPlayer,
                onVerticalDragEnd: showLyrics || _closingPlayer
                    ? null
                    : _settlePlayer,
                onVerticalDragCancel: showLyrics || _closingPlayer
                    ? null
                    : () {
                        if (!_draggingPlayerSurface) return;
                        _draggingPlayerSurface = false;
                        if (_reducedPlayerMotion) {
                          _dismissPlayer.reset();
                        } else {
                          unawaited(_movePlayer(0));
                        }
                      },
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _fadePlayerBody(
                      ColoredBox(
                        color: _colors.surfaceContainerLow,
                        child: _TrackCoverUpdates(
                          telegram: telegram,
                          fileId: track?.fileId,
                          builder: (_) => NowPlayingBackdrop(
                            key: const ValueKey('now-playing-backdrop'),
                            identity: (
                              track?.id,
                              track?.fileId,
                              track?.coverFileId,
                              track?.coverPreview,
                              track?.title,
                              track?.size,
                              track == null
                                  ? null
                                  : telegram.cachedCover(track),
                            ),
                            reducedMotion: player.settings.reducedMotion,
                            lyrics: showLyrics,
                            artwork: Artwork(
                              seed: track?.title ?? 'Auralis',
                              telegram: telegram,
                              track: track,
                              small: true,
                            ),
                          ),
                        ),
                      ),
                    ),
                    SafeArea(
                      child: _pageContent(
                        _Page.nowPlaying,
                        narrow: viewport.width < 1180,
                        short: viewport.height < 560,
                      ),
                    ),
                  ],
                ),
              ),
            )
          : null;
      final dockPreview = expanded && track != null
          ? TickerMode(
              enabled: false,
              child: ExcludeSemantics(
                child: IgnorePointer(
                  child: OverflowBox(
                    alignment: Alignment.topCenter,
                    minWidth: mini.width,
                    maxWidth: mini.width,
                    fit: OverflowBoxFit.deferToChild,
                    child: RepaintBoundary(
                      child: _dockContent(transitionCopy: true),
                    ),
                  ),
                ),
              ),
            )
          : null;
      return AnimatedBuilder(
        animation: _dismissPlayer,
        child: RepaintBoundary(
          key: const ValueKey('player-origin-page'),
          child: PlayerOriginSnapshot(
            // Cache the desktop blur while the origin is behind a moving card.
            // Android retains its lighter existing transition.
            enabled:
                defaultTargetPlatform != TargetPlatform.android &&
                expanded &&
                !_reducedPlayerMotion,
            dismissal: _dismissPlayer,
            child: child,
          ),
        ),
        builder: (context, origin) {
          final progress = 1 - _dismissPlayer.value;
          // Geometry follows the controller directly, including during a drag.
          // The release simulation supplies the easing exactly once.
          final bounds = Rect.lerp(mini, full, progress)!;
          final dockOpacity = 1 - const Interval(.12, .48).transform(progress);
          final transitioning =
              expanded && (_dismissPlayer.value > 0 || _closingPlayer);
          return ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                Offstage(
                  offstage: expanded && !transitioning,
                  child: TickerMode(
                    enabled: !expanded,
                    child: ExcludeFocus(
                      excluding: expanded,
                      child: ExcludeSemantics(
                        excluding: expanded,
                        child: IgnorePointer(ignoring: expanded, child: origin),
                      ),
                    ),
                  ),
                ),
                if (expanded)
                  Positioned.fromRect(
                    rect: bounds,
                    child: ClipRRect(
                      key: const ValueKey('now-playing-container'),
                      borderRadius: BorderRadius.circular(
                        _miniPlayerRadius * (1 - progress),
                      ),
                      child: ColoredBox(
                        color: _colors.primaryContainer,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            OverflowBox(
                              alignment: Alignment.topCenter,
                              minWidth: full.width,
                              maxWidth: full.width,
                              minHeight: full.height,
                              maxHeight: full.height,
                              child: IgnorePointer(
                                ignoring:
                                    _closingPlayer ||
                                    _dismissPlayer.isAnimating,
                                child: TickerMode(
                                  enabled: !transitioning,
                                  child: content!,
                                ),
                              ),
                            ),
                            if (dockPreview != null && dockOpacity > 0)
                              Positioned(
                                top: 0,
                                left: 0,
                                right: 0,
                                child: Opacity(
                                  key: const ValueKey('player-dock-preview'),
                                  opacity: dockOpacity,
                                  child: dockPreview,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      );
    },
  );

  (String?, String) get _libraryCacheScope => (
    telegram.mediaCache.directory?.path,
    player.settings.musicChannels.map((channel) => channel.id).join(','),
  );

  Future<void> _refreshLibrary() async {
    final generation = ++_cacheGeneration;
    setState(() {
      _cachingLibrary = false;
      _cachedTracks = 0;
      _cacheReport = null;
    });
    telegram.clearMusicArtworkMemory();
    await library.refresh();
    unawaited(_cacheLibraryMedia(generation));
  }

  Stream<List<Track>> _musicCacheWindows(bool Function() active) async* {
    await for (final page in library.trackWindows()) {
      if (!active()) return;
      yield page;
    }
    if (active()) {
      yield player.systemQueue
          .where((track) => track.localUri == null)
          .toList();
    }
  }

  Future<void> _cacheLibraryMedia(int generation) async {
    if (!mounted || generation != _cacheGeneration || !telegram.ready) return;
    final total = library.trackTotal;
    final scope = _libraryCacheScope;
    bool active() =>
        mounted &&
        generation == _cacheGeneration &&
        telegram.ready &&
        _libraryCacheScope == scope &&
        !player.restoringData;
    var savedArtwork = 0, savedLyrics = 0;
    final issues = <({Track track, String details})>[];
    var pending = 0;
    await for (final page in library.trackWindows()) {
      for (final track in page) {
        if (!active()) return;
        final artwork = await telegram.hasCachedCover(track);
        if (!active()) return;
        final words = await lyrics.hasLyricsOnDisk(track);
        if (!active()) return;
        if (artwork) savedArtwork++;
        if (words) savedLyrics++;
        if (!artwork || !words) pending++;
      }
    }
    if (!active()) return;
    setState(() {
      _cachingLibrary = pending > 0;
      _cacheTotal = pending;
    });
    if (pending > 0) {
      await for (final page in library.trackWindows()) {
        for (final track in page) {
          if (!active()) break;
          final artwork = !await telegram.hasCachedCover(track);
          if (!active()) break;
          final missingLyrics = !await lyrics.hasLyricsOnDisk(track);
          if (!active()) break;
          if (!artwork && !missingLyrics) continue;
          final details = <String>[];
          if (artwork) {
            try {
              final cover = await telegram.cacheCover(track, active: active);
              if (!active()) break;
              if (await telegram.hasCachedCover(track)) {
                savedArtwork++;
              } else {
                details.add(
                  cover == null
                      ? 'Artwork unavailable'
                      : 'Couldn’t save artwork',
                );
              }
            } catch (_) {
              details.add('Artwork lookup failed');
            }
          }
          if (!active()) break;
          if (missingLyrics) {
            var failure = 'No matching lyrics';
            try {
              if (!await lyrics.hasLyricsOnDisk(track) && active()) {
                var value = await lyrics.loadCached(track);
                if (!active()) break;
                if (value == null) {
                  try {
                    value = await telegram.embeddedLyrics(track);
                  } catch (_) {
                    // An unreadable embedded tag must not block online fallbacks.
                  }
                  if (!active()) break;
                  value = lyrics.cached(track) ?? value;
                }
                if (value != null) {
                  await lyrics.save(track, value);
                } else {
                  value = await lyrics.find(track);
                }
                if (value != null) failure = 'Couldn’t save lyrics';
              }
            } on FormatException {
              failure = 'Song name or artist needed for lyrics lookup';
            } catch (_) {
              failure = 'Lyrics lookup failed';
            }
            if (!active()) break;
            if (await lyrics.hasLyricsOnDisk(track)) {
              savedLyrics++;
            } else {
              details.add(failure);
            }
          }
          if (!active()) break;
          if (details.isNotEmpty &&
              (!library.queryBacked || issues.length < 200)) {
            issues.add((track: track, details: details.join(' · ')));
          }
          setState(() => _cachedTracks++);
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
      }
    }
    if (mounted && generation == _cacheGeneration) {
      setState(() {
        _cachingLibrary = false;
        _cacheTotal = pending;
        if (active()) {
          _cacheReport = (
            summary:
                'Artwork $savedArtwork/$total · Lyrics $savedLyrics/$total',
            scope: scope,
            issues: issues,
          );
        }
      });
    }
  }

  Future<void> _stats({bool backup = false}) async {
    await player.flushListeningStats();
    if (!mounted) return;
    Widget buildStats(BuildContext context) => StatsDataDialog(
      player: player,
      telegram: telegram,
      files: widget.dataFiles,
      fullscreen: !backup,
      openBackupSection: backup,
      onRestored: () async {
        setState(() {
          selectedPlaylist = null;
          _selectedArtist = null;
          collection = 'All songs';
        });
        await library.refresh();
      },
    );
    if (backup) {
      await showAuralisDialog<void>(context: context, builder: buildStats);
    } else {
      await Navigator.of(context)
          .push<void>(MaterialPageRoute(builder: buildStats));
    }
  }

  Future<void> _openWatchingStats() => Navigator.of(context).push<void>(
    MaterialPageRoute(builder: (_) => WatchingStatsPage(player: player)),
  );

  Future<void> _openSetup() => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (context) => SetupView(
        player: player,
        telegram: telegram,
        version: widget.installedVersion ?? currentReleaseVersion,
        files: widget.dataFiles,
        connectBuilder: (_) =>
            PlayerShell(player: player, telegram: telegram, setupMode: true),
        onFinished: () => Navigator.of(context).pop(),
      ),
    ),
  );

  void _openTelegram() {
    _telegramFromSettings = destination == _Page.settings;
    _navigate(_Page.telegram);
  }

  void _focusDiscovery() {
    if (destination != _Page.browse) _navigate(_Page.browse);
    setState(() => _browseSearchOpen = true);
    _discoveryFocus.requestFocus();
  }

  void _closeDiscoverySearch() {
    _discoveryFocus.unfocus();
    search.clear();
    setState(() => _browseSearchOpen = false);
  }

  bool _savingTaggedSong = false;

  Future<void> _saveSongWithLyrics(
    Track track,
    Lyrics value, {
    required bool publish,
  }) async {
    if (_savingTaggedSong) return;
    _savingTaggedSong = true;
    Directory? temporary;
    var uploading = false;
    final scope = telegram.mediaCache.directory?.path;
    bool active() =>
        mounted &&
        telegram.ready &&
        telegram.mediaCache.directory?.path == scope;
    try {
      final cleaned = value.cleanSyncedTranslations();
      String? fileName;
      SongNameEdits? names;
      if (publish) {
        final original = await telegram.editableSong(track);
        if (!mounted || !active()) return;
        final postedAsDocument =
            original.message['content']?['@type'] == 'messageDocument';
        names = await showTelegramSongUpdate(
          context,
          track,
          postedAsDocument: postedAsDocument,
        );
        if (names == null || !active()) return;
        fileName = (postedAsDocument ? names.title : null) ?? original.fileName;
      }
      _notice('Preparing song with embedded lyrics…');
      temporary = await (await getTemporaryDirectory()).createTemp(
        'auralis-song-',
      );
      final file = await telegram.songWithLyrics(
        track,
        cleaned,
        temporary,
        name: fileName,
        title: names?.title,
        artist: names?.artist,
        withPlaybackReleased: (prepare) =>
            player.withAudioReleased(track, prepare),
      );
      if (!active()) return;
      if (publish) {
        uploading = true;
        _notice('Uploading the song to Telegram…');
        final updated = await telegram.replaceSongMedia(
          track,
          file,
          title: names?.title,
          artist: names?.artist,
        );
        if (!active()) return;
        await lyrics.save(
          updated,
          Lyrics(cleaned.plain, cleaned.lines, embedded: true, edited: true),
        );
        unawaited(library.refresh());
        _notice('Telegram song updated with embedded lyrics.');
      } else {
        final mime = switch (p.extension(file.path)) {
          '.flac' => 'audio/flac',
          '.m4a' => 'audio/mp4',
          _ => 'audio/mpeg',
        };
        final path = await widget.dataFiles.saveAudioPath(
          p.basename(file.path),
          mime,
        );
        if (path == null || !active()) return;
        await widget.dataFiles.saveAudio(file, path);
        _notice('Saved song with embedded lyrics.');
      }
    } on TdException catch (error) {
      final stage = uploading ? 'update the post' : 'prepare the song';
      final reason = RegExp(r'^[A-Z][A-Z0-9_]{2,63}$').hasMatch(error.message)
          ? '${error.code}: ${error.message}'
          : '${error.code}';
      _notice('Telegram could not $stage ($reason).');
    } on TimeoutException {
      _notice(
        uploading
            ? 'Telegram took too long to confirm the update. Refresh the Library before trying again.'
            : 'Telegram took too long to provide the song. Check your connection and try again.',
      );
    } on FileSystemException {
      _notice(
        'Could not access the song file. Check available storage and try again.',
      );
    } on FormatException catch (error) {
      _notice(error.message);
    } on StateError catch (error) {
      _notice(error.message);
    } catch (_) {
      _notice(
        uploading
            ? 'Could not finish the Telegram update. Refresh the Library before trying again.'
            : 'Could not prepare or save the song. Try again.',
      );
    } finally {
      _savingTaggedSong = false;
      if (temporary != null) {
        try {
          await temporary.delete(recursive: true);
        } on FileSystemException {
          // The OS can clear expired files from the temporary directory.
        }
      }
    }
  }

  void _notice(String value) {
    if (mounted) showAuralisNotice(context, value);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _shellUpdates,
    builder: (context, _) => LayoutBuilder(
      builder: (context, box) {
        if (widget.setupMode || (_videoMode && destination == _Page.telegram)) {
          return SettingsScaffold(
            title: 'Connect Telegram',
            parent: 'Accounts & sync',
            maxWidth: 600,
            onBack: widget.setupMode ? null : _back,
            actions: [
              TextButton(
                onPressed: widget.setupMode
                    ? () => Navigator.of(context).pop()
                    : _back,
                child: const Text('Done'),
              ),
            ],
            body: _telegramSignIn(),
          );
        }
        if (_videoMode && destination == _Page.settings) {
          return PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) _back();
            },
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.escape): _back,
              },
              child: Focus(
                autofocus: true,
                child: SettingsScaffold(
                  title: _settingsTitle,
                  parent: _settingsSection == null ? 'Video' : 'Settings',
                  maxWidth: 1032,
                  leading: _settingsBackButton(),
                  body: _settingsPage(),
                ),
              ),
            ),
          );
        }
        if (_videoMode &&
            destination != _Page.settings &&
            destination != _Page.telegram) {
          return TelegramVideoView(
            channelMetadata: widget.channelMetadata,
            telegram: telegram,
            music: player,
            createVideoController: widget.createVideoController,
            onMusic: _openVideos,
            onSettings: () => _navigate(_Page.settings),
            onConnect: () => _navigate(_Page.telegram),
          );
        }
        final immersiveLyrics = destination == _Page.nowPlaying && showLyrics;
        final compact = box.maxWidth < 900;
        final narrow = box.maxWidth < 1180;
        final short = box.maxHeight < 560;
        // Leave room for the two-line player header at larger text sizes.
        final updateTop =
            MediaQuery.paddingOf(context).top +
            (destination == _Page.nowPlaying
                ? 32 +
                      math.max(
                        48,
                        MediaQuery.textScalerOf(context).scale(16) * 3,
                      )
                : 12);
        return PopScope<Object?>(
          canPop:
              destination == _rootPage &&
              !(destination == _Page.library &&
                  (_selectedArtist != null || _librarySearchOpen)),
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _back();
          },
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): _back,
              const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                  _focusDiscovery,
              const SingleActivator(LogicalKeyboardKey.mediaPlayPause): () =>
                  _handleRoomOrLocalTransport('toggle'),
              const SingleActivator(LogicalKeyboardKey.mediaTrackNext): () =>
                  _handleRoomOrLocalTransport('next'),
              const SingleActivator(LogicalKeyboardKey.mediaTrackPrevious): () =>
                  _handleRoomOrLocalTransport('previous'),
            },
            child: Focus(
              autofocus: true,
              child: Scaffold(
                backgroundColor: immersiveLyrics ? _colors.surface : null,
                // Paint the player through the top inset; content stays safe inside.
                body: SafeArea(
                  top: false,
                  bottom: !compact,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Row(
                        children: [
                          if (!compact && !immersiveLyrics)
                            SafeArea(
                              bottom: false,
                              child: _navigation(narrow, short: short),
                            ),
                          Expanded(
                            child: _playerSurface(
                              child: SafeArea(
                                bottom: false,
                                child: _originContent(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (widget.updater case final updater?)
                        Positioned(
                          top: updateTop,
                          left: 12,
                          right: 12,
                          child: UpdateBanner(
                            key: ObjectKey(updater),
                            updater: updater,
                          ),
                        ),
                      if (_showVolume)
                        Positioned(
                          top: MediaQuery.paddingOf(context).top + 12,
                          right: 12,
                          child: IgnorePointer(
                            child: Semantics(
                              liveRegion: true,
                              label:
                                  'Volume ${player.settings.volume.round()} percent',
                              child: AuralisOverlayCard(
                                key: const ValueKey('volume-osd'),
                                animateEntrance: true,
                                padding: const EdgeInsetsDirectional.fromSTEB(8, 7, 14, 7),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  spacing: 10,
                                  children: [
                                    AuralisDialogIcon(
                                      player.settings.volume == 0
                                          ? Icons.volume_off_rounded
                                          : Icons.volume_up_rounded,
                                      size: 32,
                                    ),
                                    Text(
                                      '${player.settings.volume.round()}%',
                                      style: Theme.of(context)
                                          .textTheme.titleSmall
                                          ?.copyWith(fontWeight: FontWeight.w700),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );

  Widget _bottomNavigation({required _Page page}) {
    return AppNavigation(
      key: const ValueKey('app-navigation'),
      style: player.settings.navigationStyle,
      radius: player.settings.navigationRadius,
      reducedMotion: _reducedPlayerMotion,
      selected: _mainPages.indexOf(
        _mainPages.contains(page) ? page : _primaryPage,
      ),
      onSelected: (i) => _navigate(_mainPages[i]),
      onHomeHold: _openVideos,
    );
  }

  void _openVideos() => setState(() {
    _videoMode = !_videoMode;
    destination = _Page.home;
    _primaryPage = _Page.home;
  });

  Widget _navigation(bool narrow, {bool short = false}) => AppSidebar(
    narrow: narrow,
    short: short,
    selected: _mainPages.indexOf(destination),
    onSelected: (i) => _navigate(_mainPages[i]),
    onHomeHold: _openVideos,
    onSettings: () => _navigate(_Page.settings),
    settingsSelected: destination == _Page.settings,
  );

  String get _backToPrimary =>
      'Back to ${AppNavigation.labels[_mainPages.indexOf(_primaryPage)]}';

  bool get _mobileNavigation => MediaQuery.sizeOf(context).width < 900;

  Widget _header(
    bool narrow, {
    bool short = false,
    _Page? page,
  }) => LayoutBuilder(
    builder: (context, box) {
      final destination = page ?? this.destination;
      if (destination == _Page.settings) {
        return SettingsHeader(
          title: _settingsTitle,
          titleKey: const ValueKey('page-title'),
          parent: _settingsSection == null ? 'Music' : 'Settings',
          leading: _settingsBackButton(),
          compact: short,
        );
      }
      return destination == _Page.nowPlaying
          ? Row(
              children: [
                IconButton.filledTonal(
                  key: const ValueKey('close-now-playing'),
                  tooltip:
                      'Back to ${AppNavigation.labels[_mainPages.indexOf(_mainPages.contains(_playerOrigin) ? _playerOrigin : _primaryPage)]}',
                  onPressed: _closingPlayer ? null : _closeNowPlaying,
                  icon: const Icon(Icons.keyboard_arrow_down_rounded),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'Now playing',
                    key: ValueKey('page-title'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            )
          : Row(
              children: [
                BackButton(onPressed: _back),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (!short)
                        Text(
                          switch (destination) {
                            _Page.library => 'YOUR COLLECTION',
                            _Page.telegram => 'YOUR TELEGRAM ACCOUNT',
                            _Page.settings => 'MAKE IT YOURS',
                            _Page.nowPlaying => 'IN THE MOMENT',
                            _Page.home || _Page.browse => '',
                          },
                          style: TextStyle(
                            fontSize: 9,
                            letterSpacing: 1.7,
                            color: _colors.primary,
                          ),
                        ),
                      if (!short) const SizedBox(height: 7),
                      Text(
                        key: const ValueKey('page-title'),
                        switch (destination) {
                          _Page.library => 'Library',
                          _Page.telegram => 'Connect Telegram',
                          _Page.settings => 'Settings',
                          _Page.nowPlaying => 'Now playing',
                          _Page.home => 'Home',
                          _Page.browse => 'Browse',
                        },
                        style: TextStyle(
                          fontSize: short
                              ? 24
                              : narrow
                              ? 28
                              : 36,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
    },
  );
  Widget _saveNotice() => Semantics(
    liveRegion: true,
    child: Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
      decoration: BoxDecoration(
        color: _colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline_rounded, size: 18, color: _colors.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Changes haven’t been saved.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          TextButton(
            onPressed: player.retrySavingChanges,
            child: const Text('Retry'),
          ),
        ],
      ),
    ),
  );

  Widget _banner(String text) => Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: _colors.errorContainer,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(
      text,
      style: TextStyle(color: _colors.onErrorContainer, fontSize: 12),
    ),
  );
  Future<String?> _editPlaylist({String? previous}) =>
      showAuralisDialog<String>(
        context: context,
        builder: (dialogContext) {
          var name = previous ?? '';
          String? error;
          var busy = false;
          return StatefulBuilder(
            builder: (context, update) {
              Future<void> submit() async {
                if (busy) return;
                update(() {
                  busy = true;
                  error = null;
                });
                try {
                  final saved = previous == null
                      ? await player.createPlaylist(name)
                      : await player.renamePlaylist(previous, name);
                  if (dialogContext.mounted) {
                    Navigator.pop(dialogContext, saved);
                  }
                } catch (e) {
                  if (dialogContext.mounted) {
                    update(() {
                      busy = false;
                      error = e is ArgumentError
                          ? '${e.message}'
                          : e is StateError
                          ? e.message
                          : 'Could not save this playlist.';
                    });
                  }
                }
              }

              return AuralisDialog(
                icon: Icons.edit_note_rounded,
                title: Text(
                  previous == null ? 'Create playlist' : 'Rename playlist',
                ),
                content: SizedBox(
                  width: 360,
                  child: TextFormField(
                    contextMenuBuilder: auralisTextContextMenu,
                    initialValue: previous,
                    autofocus: true,
                    maxLength: 60,
                    enabled: !busy,
                    onChanged: (value) => name = value,
                    onFieldSubmitted: (_) => unawaited(submit()),
                    decoration: InputDecoration(
                      labelText: 'Playlist name',
                      errorText: error,
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: busy ? null : () => Navigator.pop(dialogContext),
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    onPressed: busy ? null : submit,
                    child: Text(previous == null ? 'Create' : 'Rename'),
                  ),
                ],
              );
            },
          );
        },
      );

  Future<void> _choosePlaylist(Track track) async {
    final playlists = player.settings.playlists.entries.toList();
    final selected = await showAuralisDialog<String>(
      context: context,
      builder: (context) => AuralisDialog(
        icon: Icons.playlist_add_rounded,
        title: const Text('Add to playlist'),
        content: playlists.isEmpty
            ? const Text('Create a playlist to save this track.')
            : AuralisChoiceList(
                itemCount: playlists.length,
                itemBuilder: (context, index) {
                  final entry = playlists[index];
                  return AuralisChoiceTile(
                    leading: const Icon(Icons.queue_music_rounded, size: 20),
                    title: Text(
                      entry.key,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text('${entry.value.length} tracks'),
                    onTap: () => Navigator.pop(context, entry.key),
                  );
                },
              ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, ''),
            icon: const Icon(Icons.add_rounded),
            label: const Text('Create playlist'),
          ),
        ],
      ),
    );
    if (!mounted || selected == null) return;
    final name = selected.isEmpty ? await _editPlaylist() : selected;
    if (!mounted || name == null) return;
    try {
      await player.addToPlaylist(name, track);
      _notice('Added to $name');
    } on StateError catch (e) {
      _notice(e.message);
    }
  }

  Future<void> _deletePlaylist(String name) async {
    final remove = await confirmAuralisAction(
      context,
      title: 'Delete playlist?',
      message:
          'Remove “$name” from this device? The music in Telegram is kept.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (remove != true || !mounted) return;
    await player.deletePlaylist(name);
    if (mounted) setState(() => selectedPlaylist = null);
  }

  Widget _sleepControl({Key? key}) => IconButton(
    key: key,
    tooltip: player.sleepActive ? 'Sleep timer active' : 'Sleep timer',
    onPressed: _sleepTimer,
    icon: Icon(
      Icons.bedtime_outlined,
      color: player.sleepActive ? _colors.primary : _colors.onSurfaceVariant,
    ),
  );

  Future<void> _sleepTimer() => showAuralisDialog<void>(
    context: context,
    builder: (context) => ListenableBuilder(
      listenable: player,
      builder: (context, _) => AuralisDialog(
        icon: Icons.bedtime_outlined,
        title: const Text('Sleep timer'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              player.sleepAfterTrack
                  ? 'Pauses at the end of the current track.'
                  : player.sleepUntil != null
                  ? 'Pauses at ${TimeOfDay.fromDateTime(player.sleepUntil!).format(context)}.'
                  : 'Pause playback after a duration or when the track ends.',
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final minutes in [15, 30, 45, 60, 90])
                  ActionChip(
                    shape: auralisOptionShape(_colors),
                    side: auralisOptionShape(_colors).side,
                    backgroundColor: auralisOptionColor(_colors),
                    label: Text('$minutes min'),
                    onPressed: () {
                      player.setSleepTimer(Duration(minutes: minutes));
                      Navigator.pop(context);
                    },
                  ),
              ],
            ),
            AuralisChoiceTile(
              title: const Text('End of current track'),
              leading: const Icon(Icons.music_note_rounded, size: 18),
              selected: player.sleepAfterTrack,
              enabled: player.current != null,
              onTap: player.current == null
                  ? null
                  : () {
                      player.sleepAtTrackEnd();
                      Navigator.pop(context);
                    },
            ),
          ],
        ),
        actions: [
          if (player.sleepActive)
            TextButton(
              onPressed: () {
                player.cancelSleepTimer();
                Navigator.pop(context);
              },
              child: const Text('Cancel timer'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      ),
    ),
  );

  Widget _trackActions(
    Track track, {
    VoidCallback? onPlay,
    Widget? artwork,
  }) => IconButton.filledTonal(
    tooltip: 'Track actions for ${track.title}',
    icon: const Icon(Icons.more_vert_rounded, size: 22),
    style: IconButton.styleFrom(
      backgroundColor: _colors.surfaceContainerHigh,
      foregroundColor: _colors.onSurface,
    ),
    onPressed: () async {
      final playlist = destination == _Page.library && collection == 'Playlists'
          ? selectedPlaylist
          : null;
      final favorite = player.isFavorite(track);
      final value = await showMediaItemSheet(
        context: context,
        title: track.title,
        subtitle: [
          track.artist,
          track.source,
        ].where((text) => text.isNotEmpty).join(' · '),
        artwork:
            artwork ??
            Artwork(
              seed: track.title,
              telegram: telegram,
              track: track,
              small: true,
            ),
        details: mediaItemDetails(track, video: false),
        actions: [
          const MediaItemAction(
            'play',
            'Play',
            Icons.play_arrow_rounded,
            primary: true,
          ),
          MediaItemAction(
            'favorite',
            favorite ? 'Remove from favorites' : 'Add to favorites',
            favorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            selected: favorite,
          ),
          const MediaItemAction(
            'queue',
            'Add to queue',
            Icons.queue_music_rounded,
          ),
          const MediaItemAction(
            'next',
            'Play next',
            Icons.playlist_play_rounded,
          ),
          const MediaItemAction(
            'playlist',
            'Add to playlist',
            Icons.playlist_add_rounded,
          ),
          if (widget.rooms?.allows(RoomPermission.queue) == true && track.fileId != null)
            const MediaItemAction('room', 'Add to Listen Together', Icons.groups_rounded),
          ?offlineMediaAction(telegram, track, video: false),
          if (playlist != null)
            const MediaItemAction(
              'remove',
              'Remove from playlist',
              Icons.remove_circle_outline_rounded,
              destructive: true,
            ),
        ],
      );
      if (!mounted || value == null) return;
      try {
        switch (value) {
          case 'play':
            if (onPlay != null) {
              onPlay();
            } else {
              await player.play(track);
            }
          case 'favorite':
            await player.toggleFavorite(track);
          case 'queue':
            player.enqueue(track);
            _notice('Added to queue');
          case 'next':
            player.playNext(track);
            _notice('Playing next');
          case 'playlist':
            await _choosePlaylist(track);
          case 'room':
            await _addRoomSong(track);
          case 'offline':
            await changeOfflineMedia(context, telegram, track, video: false);
          case 'remove':
            if (playlist != null) {
              await player.removeFromPlaylist(playlist, track);
            }
        }
      } on StateError catch (e) {
        _notice(e.message);
      }
    },
  );

  List<Track> _collectionTracks([String? scope]) {
    final selectedCollection = scope ?? collection;
    final tracks = library.tracks;
    final artist =
        selectedCollection == 'Artists' && selectedCollection == collection
        ? _selectedArtist?.toLowerCase()
        : null;
    if (artist != null) {
      final aliases = _artistMerges.resolve();
      return tracks.where((track) => _artistName(track, aliases).toLowerCase() == artist).toList();
    }
    if (selectedCollection == 'Favorites') {
      return tracks
          .where((t) => player.settings.favoriteIds.contains(t.id))
          .toList();
    }
    final ids = selectedCollection == 'Recently played'
        ? player.settings.recentIds
        : selectedCollection == 'Playlists'
        ? player.settings.playlists[selectedCollection == collection
                  ? selectedPlaylist
                  : null] ??
              <String>[]
        : null;
    return ids == null ? tracks : _tracksForIds(ids);
  }

  List<Track> _tracksForIds(Iterable<String> ids) {
    return [
      for (final id in ids)
        if (library.trackById(id) case final Track track) track,
    ];
  }

  Widget _playlists() {
    final filter = _libraryQuery.toLowerCase();
    final useQueries = library.usesMusicQueries;
    final entries = player.settings.playlists.entries.where(
      (entry) => entry.key.toLowerCase().contains(filter),
    );
    return MusicPlaylistsView(
      playlists: [
        for (final entry in entries)
          MusicPlaylistPreview(
            name: entry.key,
            songCount: entry.value.length,
            photo: player.settings.playlistPhotos.photo(
              'music',
              player.settings.musicPhotoScope,
              entry.key,
            ),
            tracks: useQueries ? const [] : _tracksForIds(entry.value),
            revision: useQueries
                ? (library, library.trackRevision, Object.hashAll(entry.value))
                : null,
            load: useQueries
                ? () async {
                    final result = await library.query<Track>({
                      'offset': 0,
                      'limit': 4,
                      'view': 'ordered',
                      'sort': 'title',
                      'search': '',
                      if (player.hasMusicCollectionStore)
                        'membership': entry.key
                      else
                        'ids': entry.value,
                    });
                    return result == null
                        ? null
                        : (tracks: result.rows, available: result.count);
                  }
                : null,
          ),
      ],
      searching: _libraryQuery.isNotEmpty,
      horizontal: player.settings.libraryScrollDirection == LibraryScrollDirection.horizontal,
      bottomPadding: _dockPadding,
      actionsBuilder: (playlist) => PlaylistCardMenu(
        name: playlist.name,
        hasPhoto: playlist.photo != null,
        onChangePhoto: () =>
            _changeMusicPlaylistPhoto(playlist.name, reset: false),
        onResetPhoto: () =>
            _changeMusicPlaylistPhoto(playlist.name, reset: true),
        onRename: () async {
          final name = await _editPlaylist(previous: playlist.name);
          if (mounted && name != null) {
            setState(() {
              if (selectedPlaylist == playlist.name) selectedPlaylist = name;
            });
          }
        },
        onRemove: () => _deletePlaylist(playlist.name),
      ),
      artwork: (track) => Artwork(
        seed: track.title,
        small: true,
        telegram: telegram,
        track: track,
      ),
      onCreate: () async {
        final name = await _editPlaylist();
        if (mounted && name != null) {
          setState(() {
            selectedPlaylist = name;
            search.clear();
          });
        }
      },
      onOpen: (name) => setState(() {
        selectedPlaylist = name;
        search.clear();
      }),
    );
  }

  Future<void> _changeMusicPlaylistPhoto(
    String name, {
    required bool reset,
  }) async {
    final settings = player.settings;
    final scope = settings.musicPhotoScope;
    final list = settings.playlists[name];
    if (list == null) return;
    await editPlaylistPhoto(
      context: context,
      photos: settings.playlistPhotos,
      mode: 'music',
      scope: scope,
      name: name,
      reset: reset,
      valid: () =>
          settings.musicPhotoScope == scope &&
          identical(settings.playlists[name], list),
      save: settings.save,
      refresh: () {
        if (mounted) setState(() {});
      },
    );
  }

  Widget _libraryCacheStatus() {
    final report = _cacheReport;
    final summary = telegram.ready && report?.scope == _libraryCacheScope
        ? report?.summary
        : null;
    final label = _cachingLibrary
        ? 'Caching $_cachedTracks / $_cacheTotal'
        : summary;
    if (label == null) return const SizedBox.shrink();
    final text = Text(
      label,
      key: const ValueKey('browse-cache-status'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: summary == null ? _colors.onSurfaceVariant : _colors.primary,
        fontSize: 11,
      ),
    );
    if (report == null || summary == null) return text;
    final issues = report.issues;
    return InkWell(
      onTap: () => unawaited(
        showAuralisDialog<void>(
          context: context,
          builder: (context) => AuralisDialog(
            title: const AuralisDialogTitle(
              'Library cache',
              leading: AuralisDialogIcon(Icons.storage_rounded),
            ),
            scrollable: issues.isEmpty,
            content: issues.isEmpty
                ? Text(
                    '$summary\nAll artwork and lyrics are saved on this device.',
                  )
                : SizedBox(
                    width: 380,
                    height: math.min(
                      360.0,
                      MediaQuery.sizeOf(context).height * 0.45,
                    ),
                    child: ListView.builder(
                      itemCount: issues.length + 1,
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return Text(
                            '$summary\nUncached tracks from the last refresh',
                          );
                        }
                        final issue = issues[index - 1];
                        final artist = issue.track.artist.trim();
                        return AuralisOptionCard(
                          child: ListTile(
                            dense: true,
                            title: Text(issue.track.title),
                            subtitle: Text(
                              artist.isEmpty
                                  ? issue.details
                                  : '$artist\n${issue.details}',
                            ),
                          ),
                        );
                      },
                    ),
                  ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Done'),
              ),
            ],
          ),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: text),
          const SizedBox(width: 4),
          Icon(Icons.info_outline_rounded, color: _colors.primary, size: 13),
        ],
      ),
    );
  }

  static const _libraryCollections = [
    ('All songs', Icons.library_music_rounded),
    ('Artists', Icons.person_rounded),
    ('Favorites', Icons.favorite_rounded),
    ('Playlists', Icons.playlist_play_rounded),
    ('Recently played', Icons.history_rounded),
  ];

  void _selectLibraryCollection(String value) => setState(() {
    collection = value;
    selectedPlaylist = null;
    _selectedArtist = null;
    search.clear();
  });

  void _openLibrarySearch() {
    setState(() => _librarySearchOpen = true);
    _librarySearchFocus.requestFocus();
  }

  void _closeLibrarySearch() {
    _librarySearchFocus.unfocus();
    search.clear();
    setState(() => _librarySearchOpen = false);
  }

  Widget _librarySortButton() => LibrarySortMenu(
    selected: player.settings.librarySort,
    options: LibrarySort.values,
    onSelected: (sort) async {
      setState(() => player.settings.librarySort = sort);
      try {
        await player.settings.save();
      } catch (_) {
        _notice(
          'Sort changed for this session. Could not save your preference.',
        );
      }
    },
  );

  Widget _library() => _telegramMusicLibrary();

  Widget _telegramMusicLibrary() {
    final playlistOverview =
        collection == 'Playlists' && selectedPlaylist == null;
    final artist = _selectedArtist;
    final artistOverview = collection == 'Artists' && artist == null;
    final index = _libraryCollections.indexWhere(
      (entry) => entry.$1 == collection,
    );
    void select(int index) =>
        _selectLibraryCollection(_libraryCollections[index].$1);
    final settings = player.settings;
    final horizontal = settings.libraryScrollDirection == LibraryScrollDirection.horizontal;
    if (_displayedMusicSort != settings.librarySort) {
      _displayedMusicSort = settings.librarySort;
      _sortedMusicScroll = PageStorageBucket();
    }
    return LibraryLayout(
      keyboardOpen: _keyboardOpen,
      collections: _libraryCollections,
      index: index,
      onSelected: select,
      refreshButton: horizontal ? IconButton(
        tooltip: 'Refresh Library',
        onPressed: library.loading || !telegram.ready ? null : _refreshLibrary,
        icon: const Icon(Icons.refresh_rounded),
      ) : null,
      collectionAction: switch (collection) {
        'Recently played' => null,
        'Artists' => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _librarySortButton(),
            AuralisPopupMenu<String>(
              tooltip: 'Artist options',
              icon: const Icon(Icons.more_vert_rounded),
              onSelected: (action) => unawaited(
                action == 'merge' ? _mergeArtists() : _undoArtistMerge(),
              ),
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'merge', child: Text('Merge artists')),
                if (_artistMerges.operations.isNotEmpty)
                  const PopupMenuItem(value: 'undo', child: Text('Undo artist merge')),
              ],
            ),
          ],
        ),
        _ => _librarySortButton(),
      },
      searchButton: _librarySearchOpen
          ? null
          : IconButton(
              tooltip: 'Search Library',
              icon: const Icon(Icons.search_rounded, size: 20),
              onPressed: _openLibrarySearch,
            ),
      onSettings: _mobileNavigation ? () => _navigate(_Page.settings) : null,
      titleKey: const ValueKey('page-title'),
      indicatorKey: const ValueKey('music-library-indicator'),
      reducedMotion: settings.reducedMotion,
      body: LibraryContentPanel(
        search: _librarySearchOpen
            ? InlineSearchField(
                fieldKey: const ValueKey('music-library-search'),
                controller: search,
                focusNode: _librarySearchFocus,
                hint: playlistOverview
                    ? 'Search playlists'
                    : artistOverview
                    ? 'Search your Artists'
                    : 'Search your music',
                clearTooltip: 'Clear search',
                onClose: _closeLibrarySearch,
                onSubmitted: (_) => _librarySearchFocus.unfocus(),
              )
            : null,
        details: [
          if (widget.rooms case final rooms? when !_librarySearchOpen)
            ListenableBuilder(
              listenable: rooms,
              builder: (context, _) {
                if (!rooms.active) return const SizedBox.shrink();
                final sharing =
                    rooms.mayChooseLibrarySong && !rooms.locallyPaused;
                final status = rooms.addingSong
                    ? 'Preparing the Telegram source…'
                    : sharing
                    ? 'Tap a Telegram song to play it for everyone.'
                    : 'Songs you play here are personal.';
                return Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: PreferenceCard(
                    padding: EdgeInsets.zero,
                    child: ListTile(
                      dense: true,
                      leading: const Icon(Icons.spatial_audio_off_rounded),
                      title: const Text('Listen Together'),
                      subtitle: Text(status),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _listenTogether,
                    ),
                  ),
                );
              },
            ),
          if (artist != null)
            Row(
              children: [
                IconButton(
                  tooltip: 'Back to artists',
                  onPressed: () => _selectArtist(null),
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
                Expanded(
                  child: Text(
                    artist,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ],
            ),
          if (collection == 'Playlists' && selectedPlaylist != null)
            Row(
              children: [
                IconButton(
                  tooltip: 'Back to playlists',
                  onPressed: () => setState(() {
                    selectedPlaylist = null;
                    search.clear();
                  }),
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
                Expanded(
                  child: Text(
                    selectedPlaylist!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: 'Rename playlist',
                  onPressed: () async {
                    final name = await _editPlaylist(
                      previous: selectedPlaylist,
                    );
                    if (mounted && name != null) {
                      setState(() => selectedPlaylist = name);
                    }
                  },
                  icon: const Icon(Icons.edit_outlined),
                ),
                IconButton(
                  tooltip: 'Delete playlist',
                  onPressed: () => _deletePlaylist(selectedPlaylist!),
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
              ],
            ),
          if (library.error != null) _banner(library.error!),
          if (library.loading) ...[
            const LinearProgressIndicator(minHeight: 2),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Loading music from your channels…',
                style: TextStyle(color: _colors.onSurfaceVariant, fontSize: 11),
              ),
            ),
          ],
        ],
        body: LibraryCollectionPager(
          key: const ValueKey('music-library-pager'),
          index: index,
          count: _libraryCollections.length,
          reducedMotion: settings.reducedMotion,
          swipeEnabled: !horizontal,
          onChanged: select,
          itemBuilder: (_, index) {
            final scope = _libraryCollections[index].$1;
            final body = LibraryRefresh(
              key: ValueKey((
                horizontal,
                _musicQuery,
                scope == 'Artists' ? artist : null,
                scope == 'Playlists' ? selectedPlaylist : null,
              )),
              onRefresh: library.refresh,
              horizontal: horizontal,
              jumpButton: true,
              bottomInset: _dockPadding + 8,
              child: _libraryCollectionBody(scope),
            );
            if (!_usesMusicSort(scope)) return body;
            // A new order starts at the first result. Playback and channel
            // updates can still rebuild the list without moving the scroll.
            return PageStorage(
              key: ObjectKey(_sortedMusicScroll),
              bucket: _sortedMusicScroll,
              child: body,
            );
          },
        ),
      ),
    );
  }

  bool _usesMusicSort(String scope) =>
      scope != 'Recently played' && scope != 'Playlists';

  Widget _libraryCollectionBody(String scope) {
    final active = scope == collection;
    if (scope == 'Playlists' && (!active || selectedPlaylist == null)) {
      return _playlists();
    }
    if (telegram.reconnecting) {
      return _empty(
        Icons.sync_rounded,
        'Reconnecting Telegram…',
        bottomPadding: _dockPadding,
        'Your music will return when your session is ready.',
      );
    }
    if (!telegram.ready) {
      return _empty(
        Icons.send_rounded,
        'Connect Telegram for your music',
        bottomPadding: _dockPadding,
        'Sign in and choose channels to fill your Library.',
        action: FilledButton.tonalIcon(
          onPressed: _openTelegram,
          icon: const Icon(Icons.send_rounded),
          label: const Text('Connect Telegram'),
        ),
      );
    }
    if (player.settings.musicChannels.isEmpty) {
      return _empty(
        Icons.campaign_rounded,
        'Choose your music channels',
        bottomPadding: _dockPadding,
        'Select channels in Browse. Their music appears here together.',
        action: FilledButton.tonalIcon(
          onPressed: _openMusicChannels,
          icon: const Icon(Icons.playlist_add_rounded),
          label: const Text('Choose channels'),
        ),
      );
    }
    if (library.trackTotal == 0) {
      return _empty(
        Icons.library_music_rounded,
        library.loading ? 'Finding your music' : 'No music loaded',
        library.loading
            ? 'Tracks appear here as your channels load.'
            : 'Pull down to refresh or choose different channels.',
      );
    }
    if (library.usesMusicQueries) return _queriedMusicCollection(scope);
    return library.queryBacked
        ? _musicQueryUnavailable()
        : _legacyMusicCollection(scope);
  }

  Widget _musicQueryUnavailable() => _empty(
    Icons.library_music_rounded,
    'Could not load this collection',
    'Pull down to refresh the Music Library.',
  );

  Widget _legacyMusicCollection(String scope) {
    final active = scope == collection;
    final tracks = _collectionTracks(scope);
    if (scope == 'Artists' && (!active || _selectedArtist == null)) {
      return _musicArtists(tracks);
    }
    if (tracks.isEmpty && scope != 'All songs' && scope != 'Artists') {
      return _empty(
        Icons.music_note_rounded,
        'No loaded tracks in this collection',
        'Add music using track actions. Saved entries appear when their Telegram channels are selected and loaded.',
      );
    }
    final sort = _usesMusicSort(scope) ? player.settings.librarySort : null;
    final visible = _visibleTracks(tracks, scope: scope, sort: sort);
    if (visible == null) return const Center(child: CircularProgressIndicator());
    return _trackList(
      visible,
      key: PageStorageKey(('music-collection', scope)),
      showPlayCount: sort == LibrarySort.mostPlayed,
    );
  }

  Widget _queriedMusicCollection(String scope) {
    final artist = scope == 'Artists' && scope == collection ? _selectedArtist : null;
    final overview = scope == 'Artists' && artist == null;
    final ordered = !_usesMusicSort(scope);
    final sort = player.settings.librarySort;
    final settings = player.settings;
    final stats = settings.listening;
    final view = overview ? 'artists' : ordered ? 'ordered' :
        scope == 'Favorites' ? 'favorites' : 'songs';
    final ids = switch (scope) {
      'Favorites' => settings.favoriteIds,
      'Recently played' => settings.recentIds,
      'Playlists' => settings.playlists[selectedPlaylist] ?? const <String>[],
      _ => const <String>[],
    };
    final aliases = scope == 'Artists' ? _artistMerges.resolve() : const <String,String>{};
    final query = _musicQuery;
    final key = (
      library, library.trackRevision, scope, selectedPlaylist, artist, query,
    );
    final queryKey = (
      key,
      sort,
      sort == LibrarySort.mostPlayed ? (stats, player.playCountRevision) : null,
      Object.hashAll(ids),
      Object.hashAll(aliases.entries.map((entry) => Object.hash(entry.key, entry.value))),
    );
    Map<String, Object?> request(int offset, int limit, List<int>? revision) =>
        {
          'revision': revision,
          'offset': offset,
          'limit': limit,
          'view': view,
          'sort': sort == LibrarySort.mostPlayed ? 'most_played' : sort.name,
          'search': query,
          'artist': artist?.toLowerCase(),
          if (aliases.isNotEmpty) 'aliases': aliases,
          if (player.hasMusicCollectionStore && scope == 'Favorites')
            'membership': ''
          else if (player.hasMusicCollectionStore && scope == 'Playlists')
            'membership': selectedPlaylist
          else if (ids.isNotEmpty)
            'ids': ids.toList(growable: false),
          if (sort == LibrarySort.mostPlayed && !ordered)
            'plays': {
              for (final entry in stats.tracks.entries)
                entry.key: entry.value.plays,
            },
        };
    Future<MusicBrowsePage<T>?> read<T>(
      int offset,
      int limit,
      List<int>? revision,
    ) => library.query<T>(request(offset, limit, revision));
    if (overview) {
      return MusicQueryView<MusicBrowseArtist>(
        queryKey: queryKey,
        read: read<MusicBrowseArtist>,
        empty: (_) => _empty(Icons.person_search_rounded, 'No matching artists',
            'Try another artist name.'),
        fallback: (_) => _musicQueryUnavailable(),
        builder: (count, rowAt, _) => _musicArtistGrid(count, (context, index) {
          if (rowAt(index) case final row?) {
            return DiscoveryTile(
              key: ValueKey(row.key), title: row.name,
              subtitle: '${row.count} ${row.count == 1 ? 'song' : 'songs'}',
              icon: Icons.person_rounded,
              index: index, onTap: () => _selectArtist(row.name),
            );
          }
          return const SizedBox(height: 116);
        }),
      );
    }
    return MusicQueryView<Track>(
      queryKey: queryKey,
      read: read<Track>,
      empty: (_) => query.isEmpty && scope != 'All songs' && scope != 'Artists'
          ? _empty(
              Icons.music_note_rounded,
              'No loaded tracks in this collection',
              'Add music using track actions. Saved entries appear when their Telegram channels are selected and loaded.',
            )
          : _empty(Icons.search_off_rounded, 'No tracks found',
              'Try another search or choose a different source.'),
      fallback: (_) => _musicQueryUnavailable(),
      builder: (count, rowAt, revision) => _musicTrackRows(
        count, key: PageStorageKey(('music-collection', scope)),
        tile: (index) {
          final track = rowAt(index);
          if (track == null) return const SizedBox(height: 62);
          return _trackTile(
            track,
            separateCard: true,
            playCount: !ordered && sort == LibrarySort.mostPlayed
                ? stats.playCount(track.id)
                : null,
            onPlay: () => unawaited(
              _playLibrarySong(
                track,
                const [],
                queryPlayback: () async {
                  final cache = telegram.libraryIndex;
                  if (cache == null) return;
                  final pending = ++_musicPlayRequest;
                  final result = await library.createQueue(
                    request(0, 1, revision),
                    index,
                    track.id,
                  );
                  if (!mounted ||
                      pending != _musicPlayRequest ||
                      !identical(cache, telegram.libraryIndex)) {
                    return;
                  }
                  if (result == null) {
                    _notice('The Music Library changed. Try this song again.');
                    return;
                  }
                  await player.playMusicQuery(cache, result);
                },
              ),
            ),
          );
        },
      ),
    );
  }

  List<Track>? _visibleTracks(
    List<Track> tracks, {
    required String scope,
    LibrarySort? sort,
  }) {
    final stats = player.settings.listening;
    final playCount = stats.playCount;
    if (scope == 'All songs' && sort != null) {
      final version = sort == LibrarySort.mostPlayed
          ? (sort, stats, player.playCountRevision)
          : sort;
      final result = _nativeMusicOrder.request(
        tracks,
        library.trackRevision,
        library.trackEpoch,
        (sort: sort, version: version, query: _musicQuery),
        () => {
          for (final entry in stats.tracks.entries) entry.key: entry.value.plays,
        },
      );
      if (result != null) return result;
      if (_nativeMusicOrder.preparing) return null;
      return _musicSearch.select(
        tracks,
        revision: library.trackRevision,
        order: version,
        compare: (a, b) => sort.compare(a, b, playCount: playCount),
        query: _musicQuery,
      );
    }
    if (scope == collection && tracks.length >= 2048) {
      if (!listEquals(_indexedCollection, tracks)) {
        _indexedCollection = tracks;
        _indexedCollectionRevision++;
        _nativeCollectionOrder.invalidate(_indexedCollectionRevision);
      }
      final version = sort == LibrarySort.mostPlayed
          ? (sort, stats, player.playCountRevision)
          : sort ?? scope;
      final result = _nativeCollectionOrder.request(
        tracks, _indexedCollectionRevision, _indexedCollectionRevision,
        (sort: sort, version: version, query: _musicQuery),
        () => {
          for (final entry in stats.tracks.entries) entry.key: entry.value.plays,
        },
      );
      if (result != null) return result;
      if (_nativeCollectionOrder.preparing) return null;
    }
    final visible = _musicSearch.filter(tracks, _musicQuery).toList();
    if (sort != null) {
      visible.sort((a, b) => sort.compare(a, b, playCount: playCount));
    }
    return visible;
  }

  Widget _trackList(
    List<Track> visible, {
    Key? key,
    required bool showPlayCount,
  }) {
    if (visible.isEmpty) {
      return _empty(
        Icons.search_off_rounded,
        'No tracks found',
        'Try another search or choose a different source.',
      );
    }
    Widget tile(int i) => _trackTile(
      visible[i],
      onPlay: () => _playLibrarySong(visible[i], visible),
      separateCard: true,
      playCount: showPlayCount ? player.settings.listening.playCount(visible[i].id) : null,
    );
    return _musicTrackRows(visible.length, key: key, tile: tile);
  }

  Widget _musicTrackRows(int count, {Key? key, required Widget Function(int) tile}) {
    final horizontal = player.settings.libraryScrollDirection == LibraryScrollDirection.horizontal;
    return LayoutBuilder(
      builder: (context, box) {
        if (horizontal) {
          return Padding(
            padding: EdgeInsets.only(bottom: _dockPadding),
            child: CustomScrollView(
              key: PageStorageKey(('horizontal-tracks', key)),
              scrollDirection: Axis.horizontal,
              slivers: [libraryHorizontalRows(
                itemCount: count,
                width: box.maxWidth - 22,
                itemBuilder: (_, index) => tile(index),
              )],
            ),
          );
        }
        final columns = libraryRowColumns(
          context,
          box.maxWidth,
          count,
        );
        return ListView.builder(
          key: key,
          padding: EdgeInsets.only(bottom: _dockPadding),
          itemCount: (count + columns - 1) ~/ columns,
          itemBuilder: (context, row) => libraryRowGroup(
            row: row,
            columns: columns,
            itemCount: count,
            itemBuilder: tile,
          ),
        );
      },
    );
  }

  late final _nativeContent = PortableContent(player.settings);

  ({String title, String artist}) _trackPresentation(Track track) {
    final metadata = _nativeContent.localMetadata(
      track.localUri == null ? null : player.settings.localMediaLinks[track.id], video: false,
    );
    return (title: metadata.title ?? track.title, artist: metadata.artist ?? track.artist);
  }

  Widget _trackTile(
    Track track, {
    required VoidCallback onPlay,
    bool separateCard = false,
    int? playCount,
  }) {
    final active = player.current?.id == track.id;
    final display = _trackPresentation(track);
    return Padding(
      padding: EdgeInsets.only(bottom: separateCard ? 6 : 4),
      child: MusicLibraryRow(
        active: active,
        separateCard: separateCard,
        onTap: onPlay,
        artwork: Artwork(
          seed: track.title,
          small: true,
          telegram: telegram,
          track: track,
        ),
        titleKey: ValueKey('track-title-${track.id}'),
        title: display.title.isEmpty ? 'Untitled audio' : display.title,
        subtitle: [
          if (playCount != null) listeningPlayCount(playCount),
          if (display.artist.trim().isNotEmpty) display.artist,
          if (track.source.trim().isNotEmpty) track.source,
        ].join(' · '),
        trailing: _trackActions(track, onPlay: onPlay),
      ),
    );
  }

  Widget _telegramSignIn() => !telegram.ready
      ? _signIn()
      : _empty(
          Icons.check_circle_outline_rounded,
          'Telegram connected',
          'Your account is ready to use.',
          action: widget.setupMode || _videoMode
              ? null
              : TextButton(
                  onPressed: _openMusicChannels,
                  child: const Text('Choose channels'),
                ),
        );

  Widget _signIn() => SingleChildScrollView(
    padding: EdgeInsets.only(bottom: _dockPadding),
    child: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 500),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PreferenceSection(
              title: 'Telegram sign-in',
              description: _videoMode
                  ? 'Connect Telegram to browse videos from your channels.'
                  : 'Connect Telegram to browse music from your channels.',
            ),
            PreferenceCard(child: AuthForm(telegram: telegram)),
            const SettingsActionTile(
              icon: Icons.shield_outlined,
              title: 'Protected on this device',
              subtitle: 'Credentials are encrypted. Login codes and passwords are never saved.',
            ),
          ],
        ),
      ),
    ),
  );

  Widget _artworkSwitcher({required Widget child, bool paged = false}) =>
      ArtworkTrackSwitcher(
        key: const ValueKey('artwork-track-switcher'),
        paged: paged,
        identity: (player.current?.id, player.index),
        reducedMotion: player.settings.reducedMotion,
        onNext:
            !player.restoringData &&
                player.current != null &&
                player.queue.length > 1 &&
                (player.index + 1 < player.queue.length || player.repeat)
            ? () => unawaited(player.next())
            : null,
        onPrevious: !player.restoringData && player.index > 0
            ? () => unawaited(player.playAt(player.index - 1))
            : null,
        child: child,
      );

  static int _playerDecodeWidth(double logicalWidth, double pixelRatio) {
    final pixels = logicalWidth * pixelRatio * 1.025;
    return pixels <= 640
        ? 640
        : pixels <= 1024
        ? 1024
        : 1280;
  }

  Widget _playerCover(
    Track? track, {
    Key? key,
    Key? artworkKey,
    required double radius,
    int? decodeWidth,
    double inset = 5,
    Widget? artwork,
  }) => RepaintBoundary(
    key: key,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: _colors.surfaceContainer,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: _colors.primary.withValues(alpha: .14)),
      ),
      child: Padding(
        padding: EdgeInsets.all(inset),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(math.max(0, radius - inset)),
          child:
              artwork ??
              Artwork(
                key: artworkKey,
                seed: track?.title ?? 'Auralis',
                telegram: telegram,
                track: track,
                decodeWidth: decodeWidth,
                showPreview: false,
              ),
        ),
      ),
    ),
  );

  Widget _nowPlaying() {
    final track = player.current;
    final display = track == null ? null : _trackPresentation(track);
    final audio = player.audio;
    final nextIndex = player.index + 1;
    final hasNext = player.index >= 0 && nextIndex < player.queue.length;
    final favorite = player.isFavorite(track);

    return Material(
      color: Colors.transparent,
      child: LayoutBuilder(
        key: const ValueKey('now-playing-layout'),
        builder: (context, box) {
          final scale = MediaQuery.textScalerOf(context)
              .scale(1)
              .clamp(1.0, 2.0);
          final horizontal = box.maxWidth >= 700;
          final preview =
              hasNext && box.maxWidth >= 680 && box.maxHeight >= 440 * scale;
          final previewHeight = 40.0 + 52 * scale;
          final heroHeight =
              box.maxHeight - 12 - (preview ? previewHeight + 12 : 0);
          final tight = heroHeight < (horizontal ? 550 : 520) * scale;
          final veryShort = horizontal && heroHeight < 360;
          final comfortable = horizontal && heroHeight >= 420 * scale;
          final spacious = heroHeight >= 580 * scale;
          final gap = veryShort
              ? 3.0
              : spacious
              ? 10.0
              : 6.0;
          final transportHeight = veryShort
              ? 48.0
              : horizontal
              ? (spacious
                    ? 72.0
                    : comfortable
                    ? 56.0
                    : 52.0)
              : tight
              ? 52.0
              : 72.0;

          Widget pill({
            required String tooltip,
            required IconData icon,
            required VoidCallback? onPressed,
            bool selected = false,
            Key? key,
          }) => IconButton(
            key: key,
            tooltip: tooltip,
            isSelected: selected,
            onPressed: onPressed,
            style: IconButton.styleFrom(
              minimumSize: const Size(48, 48),
              backgroundColor: selected
                  ? _colors.primary.withValues(alpha: .12)
                  : Colors.transparent,
              foregroundColor: selected
                  ? _colors.primary
                  : _colors.onSurfaceVariant,
              disabledBackgroundColor: Colors.transparent,
              shape: const CircleBorder(),
            ),
            icon: Icon(icon, size: 24),
          );

          Widget artwork() => LayoutBuilder(
            builder: (context, artBox) {
              final size = math.max(
                0.0,
                math.min(
                  horizontal ? 410.0 : 380.0,
                  math.min(artBox.maxHeight, artBox.maxWidth),
                ),
              );
              final radius = tight ? 26.0 : 34.0;
              final decodeWidth = _playerDecodeWidth(
                size,
                MediaQuery.devicePixelRatioOf(context),
              );
              Widget cover(Track? item, {Key? key}) => _playerCover(
                item,
                key: key,
                radius: radius,
                decodeWidth: decodeWidth,
              );
              return Center(
                child: SizedBox.square(
                  key: const ValueKey('now-playing-artwork-frame'),
                  dimension: size,
                  child: ArtworkMotion(
                    key: const ValueKey('now-playing-artwork'),
                    reducedMotion: player.settings.reducedMotion,
                    child: track == null
                        ? cover(null)
                        : _artworkSwitcher(
                            paged: true,
                            child: ArtworkPager(
                              index: player.index,
                              itemCount:
                                  player.queue.length +
                                  (player.repeat && player.queue.length > 1
                                      ? 1
                                      : 0),
                              onSelected: player.restoringData
                                  ? null
                                  : (index) => unawaited(
                                      player.playAt(
                                        index % player.queue.length,
                                      ),
                                    ),
                              itemBuilder: (context, index) => cover(
                                player.queue[index % player.queue.length],
                                key: ValueKey((
                                  'artwork-page',
                                  player.queue[index % player.queue.length].id,
                                  index,
                                )),
                              ),
                            ),
                          ),
                  ),
                ),
              );
            },
          );

          Widget details() => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (horizontal && comfortable && track != null) ...[
                Text(
                  'PLAYING FROM  ·  ${track.source.isEmpty ? 'YOUR LIBRARY' : track.source}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _colors.primary,
                    fontSize: 10,
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Text(
                display?.title ?? 'Find your next favorite',
                key: const ValueKey('now-playing-title'),
                maxLines: horizontal
                    ? (comfortable ? 2 : 1)
                    : tight
                    ? 1
                    : 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: horizontal
                      ? (veryShort
                            ? 20
                            : spacious
                            ? 34
                            : comfortable
                            ? 28
                            : 24)
                      : tight
                      ? 22
                      : 28,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -.7,
                  height: 1.18,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                display?.artist ?? 'Choose a song from your Library',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _colors.onSurfaceVariant,
                  fontSize: veryShort
                      ? 12
                      : tight
                      ? 14
                      : 16,
                ),
              ),
            ],
          );

          final seek = ListenableBuilder(
            listenable: player,
            builder: (context, _) {
              final duration = audio.duration.inMilliseconds;
              final progress = duration <= 0
                  ? 0.0
                  : (audio.position.inMilliseconds / duration).clamp(0.0, 1.0);
              return RepaintBoundary(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    WaveSeekBar(
                      value: progress,
                      playing:
                          audio.playing && !audio.buffering && track != null,
                      reducedMotion: player.settings.reducedMotion,
                      format: (v) => clockText(
                        Duration(milliseconds: (v * duration).round()),
                      ),
                      onChanged: duration <= 0
                          ? null
                          : (v) => player.seek(
                              Duration(milliseconds: (v * duration).round()),
                            ),
                    ),
                    Row(
                      children: [
                        Text(
                          clockText(audio.position),
                          style: TextStyle(
                            fontSize: 11,
                            color: _colors.onSurfaceVariant,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          clockText(audio.duration),
                          style: TextStyle(
                            fontSize: 11,
                            color: _colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          );

          final transport = SizedBox(
            key: const ValueKey('now-playing-transport'),
            height: transportHeight,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  tooltip: 'Previous track',
                  onPressed: track == null
                      ? null
                      : () => unawaited(player.previous()),
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(48),
                    foregroundColor: _colors.primary,
                    shape: const CircleBorder(),
                  ),
                  icon: const Icon(Icons.skip_previous_rounded, size: 30),
                ),
                SizedBox(width: tight ? 18 : 26),
                SizedBox.square(
                  dimension: math.min(transportHeight, 64.0),
                  child: IconButton.filled(
                    key: const ValueKey('now-playing-play-pause'),
                    tooltip: audio.playing ? 'Pause' : 'Play',
                    onPressed: track == null || player.loading
                        ? null
                        : player.togglePlayback,
                    style: IconButton.styleFrom(
                      padding: EdgeInsets.zero,
                      backgroundColor: _colors.primary,
                      foregroundColor: _colors.onPrimary,
                      shape: const CircleBorder(),
                    ),
                    icon: player.loading || audio.buffering
                        ? SizedBox.square(
                            dimension: 24,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: _colors.onPrimary,
                            ),
                          )
                        : Icon(
                            audio.playing
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            size: tight ? 32 : 38,
                          ),
                  ),
                ),
                SizedBox(width: tight ? 18 : 26),
                IconButton(
                  tooltip: 'Next track',
                  onPressed: track == null
                      ? null
                      : () => unawaited(player.next()),
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(48),
                    foregroundColor: _colors.primary,
                    shape: const CircleBorder(),
                  ),
                  icon: const Icon(Icons.skip_next_rounded, size: 30),
                ),
              ],
            ),
          );

          final modes = SizedBox(
            key: const ValueKey('now-playing-modes'),
            height: 48,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                pill(
                  key: const ValueKey('now-playing-shuffle'),
                  tooltip: player.shuffleEnabled
                      ? 'Shuffle: on'
                      : 'Shuffle: off',
                  icon: Icons.shuffle_rounded,
                  selected: player.shuffleEnabled,
                  onPressed: player.queue.length > 1 || player.shuffleEnabled
                      ? player.shuffle
                      : null,
                ),
                const SizedBox(width: 20),
                pill(
                  key: const ValueKey('now-playing-repeat'),
                  selected: player.repeat,
                  tooltip: switch (player.repeatMode) {
                    PlaybackRepeat.off => 'Repeat: off',
                    PlaybackRepeat.all => 'Repeat: queue',
                    PlaybackRepeat.one => 'Repeat: one track',
                  },
                  icon: player.repeatMode == PlaybackRepeat.one
                      ? Icons.repeat_one_rounded
                      : Icons.repeat_rounded,
                  onPressed: player.toggleRepeat,
                ),
                const SizedBox(width: 20),
                pill(
                  key: const ValueKey('now-playing-favorite'),
                  selected: favorite,
                  tooltip: favorite
                      ? 'Remove from favorites'
                      : 'Add to favorites',
                  icon: favorite
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  onPressed: track == null
                      ? null
                      : () async {
                          try {
                            await player.toggleFavorite(track);
                          } on StateError catch (e) {
                            _notice(e.message);
                          }
                        },
                ),
              ],
            ),
          );

          final actions = LayoutBuilder(
            builder: (context, actionBox) {
              final labels = actionBox.maxWidth >= 400 * scale;
              return Row(
                key: const ValueKey('now-playing-actions'),
                children: [
                  Tooltip(
                    message: 'Lyrics',
                    child: TextButton.icon(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(48, 48),
                        padding: EdgeInsets.symmetric(
                          horizontal: labels ? 12 : 8,
                        ),
                        backgroundColor: labels
                            ? _colors.primary.withValues(alpha: .09)
                            : Colors.transparent,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: track == null
                          ? null
                          : () => setState(() {
                              showLyrics = true;
                              search.clear();
                            }),
                      icon: const Icon(Icons.lyrics_rounded, size: 21),
                      label: labels
                          ? const Text('Lyrics')
                          : const SizedBox.shrink(),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Add to playlist',
                    onPressed: track == null
                        ? null
                        : () => _choosePlaylist(track),
                    icon: const Icon(Icons.playlist_add_rounded),
                  ),
                  _sleepControl(key: const ValueKey('sleep-timer-control')),
                ],
              );
            },
          );

          final controls = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (horizontal) ...[details(), SizedBox(height: gap)],
              seek,
              SizedBox(height: gap),
              transport,
              SizedBox(height: gap),
              modes,
              SizedBox(height: gap),
              actions,
            ],
          );

          final hero = horizontal
              ? Row(
                  children: [
                    Expanded(flex: 5, child: artwork()),
                    const SizedBox(width: 28),
                    Expanded(flex: 6, child: controls),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: tight
                          ? Row(
                              children: [
                                SizedBox(
                                  width: math.min(116, box.maxWidth * .32),
                                  child: artwork(),
                                ),
                                const SizedBox(width: 16),
                                Expanded(child: details()),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(child: artwork()),
                                SizedBox(height: gap),
                                details(),
                              ],
                            ),
                    ),
                    SizedBox(height: gap),
                    controls,
                  ],
                );

          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1140),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: hero),
                    if (preview) ...[
                      const SizedBox(height: 12),
                      SizedBox(
                        height: previewHeight,
                        child: Material(
                          color: _colors.surfaceContainerLow.withValues(
                            alpha: .72,
                          ),
                          borderRadius: BorderRadius.circular(22),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            key: const ValueKey('now-playing-next-0'),
                            onTap: () => player.playAt(nextIndex),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 10,
                              ),
                              child: Row(
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(12),
                                    child: SizedBox.square(
                                      dimension: 48,
                                      child: Artwork(
                                        seed: player.queue[nextIndex].title,
                                        telegram: telegram,
                                        track: player.queue[nextIndex],
                                        small: true,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'UP NEXT · ${player.queue.length - nextIndex} tracks',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: _colors.primary,
                                            fontSize: 10,
                                            letterSpacing: 1,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          player.queue[nextIndex].title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        Text(
                                          player.queue[nextIndex].artist,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: _colors.onSurfaceVariant,
                                            fontSize: 11,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 16),
                                  _trackActions(player.queue[nextIndex]),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _empty(
    IconData icon,
    String title,
    String description, {
    Widget? action,
    double bottomPadding = 0,
  }) => ListView(
    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
    padding: EdgeInsets.only(top: 4, bottom: bottomPadding),
    children: [
      MediaStatusCard(
        icon: icon,
        title: title,
        description: description,
        actions: [?action],
      ),
    ],
  );

  Widget _transport() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    child: Align(
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: _floatingDock(),
      ),
    ),
  );

  Future<void> _dismissMusicQueue((Track, int) selection) async {
    final controller = player;
    if ((controller.current, controller.index) != selection) return;
    try {
      final undo = await controller.dismissQueue();
      if (undo == null ||
          !mounted ||
          !identical(player, controller) ||
          controller.queue.isNotEmpty) {
        return;
      }
      final notice = showAuralisNotice(
        context,
        'Queue dismissed',
        replace: true,
        duration: const Duration(seconds: 6),
        actionLabel: 'Undo',
        onAction: () {
          _queueUndoNotice = null;
          unawaited(undo());
        },
      );
      if (notice == null) return;
      _queueUndoNotice = notice;
      unawaited(
        notice.closed.then((_) {
          if (identical(_queueUndoNotice, notice)) _queueUndoNotice = null;
        }),
      );
    } catch (_) {
      if (mounted) _notice('Could not dismiss the queue.');
    }
  }

  Widget _floatingDock() {
    final selection = (player.current!, player.index);
    return PlayerDockMotion(
      key: _dockKey,
      identity: selection,
      reducedMotion: _reducedPlayerMotion,
      enabled: !player.restoringData,
      onDismiss: () => _dismissMusicQueue(selection),
      onExpandStart: (_) => _navigate(_Page.nowPlaying, draggingDock: true),
      onExpandUpdate: _dragPlayer,
      onExpandEnd: _settleDock,
      onExpandCancel: () {
        if (!_reducedPlayerMotion && destination == _Page.nowPlaying) {
          unawaited(_closeNowPlaying());
        }
      },
      child: Material(
        key: const ValueKey('player-bar'),
        color: _colors.primaryContainer,
        elevation: 8,
        shadowColor: _colors.shadow.withValues(alpha: .46),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(_miniPlayerRadius),
          side: BorderSide(
            color: _colors.outlineVariant.withValues(alpha: .45),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: _dockContent(),
      ),
    );
  }

  Widget _dockContent({bool transitionCopy = false}) {
    final audio = player.audio;
    final track = player.current!;
    final liveTimeline = !transitionCopy && destination != _Page.nowPlaying;
    final colors = _colors;
    final titleColor = colors.onPrimaryContainer;
    final detailColor = titleColor.withValues(alpha: .80);
    final buttonSurface = Color.alphaBlend(
      colors.shadow.withValues(alpha: .25),
      colors.primaryContainer,
    );
    final waiting = player.loading || audio.buffering;

    Widget skip({
      required String label,
      required IconData icon,
      required VoidCallback? onPressed,
    }) => IconButton.filledTonal(
      onPressed: onPressed,
      tooltip: label,
      style: IconButton.styleFrom(
        backgroundColor: buttonSurface,
        foregroundColor: titleColor,
      ),
      icon: Icon(icon),
    );

    final controls = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        skip(
          label: 'Previous track',
          icon: Icons.skip_previous_rounded,
          onPressed: player.previous,
        ),
        const SizedBox(width: 3),
        IconButton.filled(
          onPressed: player.loading ? null : player.togglePlayback,
          tooltip: audio.playing ? 'Pause' : 'Play',
          style: IconButton.styleFrom(
            backgroundColor: colors.primary,
            foregroundColor: colors.onPrimary,
          ),
          icon: Stack(
            alignment: Alignment.center,
            clipBehavior: Clip.none,
            children: [
              Icon(
                audio.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              ),
              if (waiting)
                Positioned(
                  top: -5,
                  bottom: -5,
                  left: -5,
                  right: -5,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.5,
                    color: player.loading ? titleColor : colors.onPrimary,
                    semanticsLabel: player.loading
                        ? 'Loading track'
                        : 'Buffering',
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: 3),
        skip(
          label: 'Next track',
          icon: Icons.skip_next_rounded,
          onPressed: player.next,
        ),
      ],
    );

    Widget timeline({required bool showTimes}) {
      Widget buildTimeline(BuildContext context) {
        final duration = audio.duration.inMilliseconds;
        final progress = duration <= 0
            ? 0.0
            : (audio.position.inMilliseconds / duration).clamp(0.0, 1.0);
        return RepaintBoundary(
          child: Row(
            children: [
              if (showTimes)
                Text(
                  clockText(audio.position),
                  style: TextStyle(fontSize: 11, color: detailColor),
                ),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: titleColor,
                    inactiveTrackColor: titleColor.withValues(alpha: .24),
                    thumbColor: titleColor,
                    overlayColor: titleColor.withValues(alpha: .12),
                  ),
                  child: SizedBox(
                    height: showTimes ? 44 : 22,
                    child: WaveSeekBar(
                      value: progress,
                      playing: audio.playing && !audio.buffering,
                      reducedMotion: player.settings.reducedMotion,
                      format: (value) => clockText(
                        Duration(milliseconds: (value * duration).round()),
                      ),
                      onChanged: duration <= 0
                          ? null
                          : (value) => player.seek(
                              Duration(
                                milliseconds: (value * duration).round(),
                              ),
                            ),
                    ),
                  ),
                ),
              ),
              if (showTimes)
                Text(
                  clockText(audio.duration),
                  style: TextStyle(fontSize: 11, color: detailColor),
                ),
            ],
          ),
        );
      }

      // The hidden dock and its transition copy only need one playback
      // position. The interactive dock resumes listening when it returns.
      return liveTimeline
          ? ListenableBuilder(
              listenable: player,
              builder: (context, _) => buildTimeline(context),
            )
          : Builder(builder: buildTimeline);
    }

    final display = _trackPresentation(track);
    final preview = Material(
      color: Colors.transparent,
      child: InkWell(
        key: transitionCopy ? null : const ValueKey('open-current-track'),
        borderRadius: BorderRadius.circular(22),
        onTap: () => _navigate(_Page.nowPlaying),
        child: Row(
          children: [
            ClipOval(
              child: SizedBox.square(
                dimension: 44,
                child: Artwork(
                  seed: track.title,
                  small: true,
                  telegram: telegram,
                  track: track,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    display.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: titleColor,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    display.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: detailColor),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    return LayoutBuilder(
      builder: (context, box) {
        final inline = box.maxWidth >= 576;
        return Padding(
          padding: EdgeInsets.fromLTRB(12, 7, 12, inline ? 7 : 3),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  if (inline) ...[
                    SizedBox(
                      width: math.min(252, box.maxWidth * .30),
                      child: preview,
                    ),
                    const SizedBox(width: 16),
                    Expanded(child: timeline(showTimes: true)),
                  ] else
                    Expanded(child: preview),
                  const SizedBox(width: 8),
                  controls,
                ],
              ),
              if (!inline) timeline(showTimes: false),
            ],
          ),
        );
      },
    );
  }

  Future<void> _savePreferences(VoidCallback update) async {
    setState(update);
    player.refreshSettings();
    try {
      await player.settings.save();
    } catch (_) {
      if (mounted) _notice('Preferences are active, but could not be saved.');
    }
  }

  Widget _preferenceChoice<T>(
    String title,
    T? value,
    List<T> values,
    String Function(T) label,
    ValueChanged<T?> onChanged, {
    bool allowNone = false,
  }) => PreferenceChoice<T?>(
    title: title,
    value: value,
    values: [if (allowNone) null, ...values],
    label: (value) => value == null ? 'None' : label(value),
    onSelected: onChanged,
  );

  Widget _lyricPreferences() {
    final prefs = player.settings;
    return Column(
      key: const ValueKey('lyrics-preferences'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PreferenceSection(title: 'Lyrics sources'),
        PreferenceSwitch(
          icon: Icons.lyrics_rounded,
          title: const Text('Find lyrics automatically'),
          subtitle: const Text(
            'Check your preferred sources when you open lyrics.',
          ),
          value: prefs.automaticLyrics,
          onChanged: (v) => _savePreferences(() => prefs.automaticLyrics = v),
        ),
        _preferenceChoice(
          'Preferred lyrics source',
          prefs.lyricsFirst,
          LyricsSource.values,
          (v) => v.label,
          (v) {
            if (v == null) return;
            unawaited(
              _savePreferences(() {
                final old = prefs.lyricsFirst;
                prefs.lyricsFirst = v;
                if (prefs.lyricsFallback == v) prefs.lyricsFallback = old;
              }),
            );
          },
        ),
        _preferenceChoice(
          'Fallback lyrics source',
          prefs.lyricsFallback,
          LyricsSource.values.where((v) => v != prefs.lyricsFirst).toList(),
          (v) => v.label,
          (v) => _savePreferences(() => prefs.lyricsFallback = v),
          allowNone: true,
        ),
        const PreferenceSection(title: 'Translation'),
        PreferenceSwitch(
          icon: Icons.translate_rounded,
          title: const Text('Translate automatically'),
          subtitle: const Text('Sends lyric text to the selected translator'),
          value: prefs.automaticTranslation,
          onChanged: (v) =>
              _savePreferences(() => prefs.automaticTranslation = v),
        ),
        TranslationDirectionPreference(
          value: prefs.translationDirection,
          onChanged: (value) =>
              _savePreferences(() => prefs.translationDirection = value),
        ),
        _preferenceChoice(
          'Preferred translation provider',
          prefs.translationFirst,
          TranslationSource.values,
          (v) => v.label,
          (v) {
            if (v == null) return;
            unawaited(
              _savePreferences(() {
                final old = prefs.translationFirst;
                prefs.translationFirst = v;
                if (prefs.translationFallback == v) {
                  prefs.translationFallback = old;
                }
              }),
            );
          },
        ),
        _preferenceChoice(
          'Fallback translation provider',
          prefs.translationFallback,
          TranslationSource.values
              .where((v) => v != prefs.translationFirst)
              .toList(),
          (v) => v.label,
          (v) => _savePreferences(() => prefs.translationFallback = v),
          allowNone: true,
        ),
        if (widget.translationUsage case final usage?) ...[
          const PreferenceSection(title: 'Usage on this device'),
          ListenableBuilder(
            listenable: usage,
            builder: (context, _) {
              final format = MaterialLocalizations.of(context).formatDecimal;
              return Column(
                children: [
                  for (final provider in [
                    TranslationSource.google,
                    TranslationSource.myMemory,
                  ])
                    SettingsActionTile(
                      icon: Icons.query_stats_rounded,
                      title: provider.label,
                      subtitle:
                          '${format(usage[provider].submittedCharacters)} characters submitted · '
                          '${format(usage[provider].requests)} requests · '
                          '${format(usage[provider].translatedSegments)} translated segments',
                    ),
                ],
              );
            },
          ),
        ],
        if (widget.deepL case final deepL?) ...[
          const PreferenceSection(title: 'API keys'),
          SettingsActionTile(
            icon: Icons.key_rounded,
            title: 'DeepL API keys',
            subtitle: 'Manage keys and check account usage',
            onTap: () async {
              final previous = deepL.selectedId;
              await Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => DeepLSettingsView(api: deepL),
                ),
              );
              if (mounted && previous != deepL.selectedId) {
                player.refreshSettings();
              }
            },
          ),
        ],
      ],
    );
  }

  String get _settingsTitle => _settingsSection?.title ?? 'Settings';

  Widget _settingsBackButton() => SettingsBackButton(
    tooltip: _settingsSection == null ? _backToPrimary : 'Back to Settings',
    onPressed: _back,
  );

  Future<void> _openPlaybackCache({required bool video}) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => SettingsScaffold(
            title: video ? 'Video cache' : 'Music cache',
            parent: SettingsSection.data.title,
            body: CacheManagement(
              video: video,
              load: () => _loadCache(video),
              prepareRemoval: _prepareCacheRemoval,
              bottomPadding: 16,
            ),
          ),
        ),
      );

  Future<({List<CacheEntry> entries, String? message})> _loadCache(
    bool video,
  ) async {
    final client = telegram.transport;
    final disk = telegram.mediaCache;
    bool sameAccount() =>
        identical(telegram.transport, client) &&
        telegram.mediaCache.directory?.path == disk.directory?.path;
    final entries = video
        ? [
            for (final preview in telegram.cachedVideoThumbnails)
              CacheEntry(
                id: 'video-thumbnail:${preview.id}',
                category: CacheCategory.videoThumbnails,
                title: preview.title,
                bytes: preview.bytes.length,
                detail: 'In memory',
                remove: () async {
                  if (!sameAccount()) {
                    throw StateError('Cache account changed.');
                  }
                  telegram.discardVideoThumbnail(preview.id);
                  await ResizeImage(
                    MemoryImage(preview.bytes),
                    width: 480,
                  ).evict();
                },
              ),
          ]
        : [
            ...await musicCacheEntries(
              disk,
              _musicCacheWindows(sameAccount),
              sameAccount,
            ),
            ...await musicCacheEntries(
              _localLyricsCache,
              Stream.value(
                player.systemQueue
                    .where((track) => track.localUri != null)
                    .toList(),
              ),
              () => true,
            ),
          ];
    String? message;
    try {
      final bytes = await telegram.playbackCacheBytes(video: video);
      if (!sameAccount()) throw StateError('Cache account changed.');
      if (bytes > 0) {
        final inUse = telegram.mediaCacheInUse;
        entries.add(
          CacheEntry(
            id: 'telegram-playback',
            category: CacheCategory.playback,
            title: video ? 'Cached Telegram video' : 'Cached Telegram audio',
            detail: inUse ? 'Stop playback before clearing' : 'Temporary files',
            bytes: bytes,
            inUse: inUse,
            remove: () {
              if (!sameAccount()) throw StateError('Cache account changed.');
              return telegram.clearPlaybackCache(video: video);
            },
          ),
        );
      }
    } catch (_) {
      message = telegram.ready
          ? 'Telegram storage usage is unavailable.'
          : null;
    }
    return (entries: entries, message: message);
  }

  Future<void> _prepareCacheRemoval(Set<CacheCategory> categories) async {
    final artwork = categories.contains(CacheCategory.artwork);
    final originalLyrics = categories.contains(CacheCategory.lyrics);
    final translations = categories.contains(CacheCategory.translations);
    if (!artwork && !originalLyrics && !translations) return;
    ++_cacheGeneration;
    if (mounted) {
      setState(() {
        _cachingLibrary = false;
        _cacheReport = null;
      });
    }
    if (artwork) {
      ++_artworkGeneration;
      telegram.clearMusicArtworkMemory();
    }
    if (originalLyrics || translations) {
      ++_lyricGeneration;
      lyrics.clearCacheMemory(includeLyrics: originalLyrics);
    }
    if (telegram.mediaCache.directory case final root?) {
      await MediaCache.drain(root);
    }
    if (originalLyrics || translations) {
      await MediaCache.drain(_localLyricsCache.directory!);
    }
  }

  List<Widget> _telegramSettings() => [
    const PreferenceSection(title: 'Telegram account'),
    SettingsActionTile(
      icon: Icons.send_rounded,
      title: telegram.ready ? 'Telegram connected' : 'Connect Telegram',
      subtitle: telegram.ready
          ? null
          : 'Browse and play media from your channels',
      accent: telegram.ready,
      onTap: telegram.ready ? null : _openTelegram,
    ),
    if (telegram.supportsMtprotoProxy)
      SettingsActionTile(
        icon: Icons.alt_route_rounded,
        title: 'Telegram proxy',
        subtitle: 'Choose a public MTProto proxy or paste your own link',
        onTap: () => showTelegramProxySettings(context, telegram),
      ),
    if (telegram.ready)
      SettingsActionTile(
        icon: Icons.logout_rounded,
        title: 'Sign out of Telegram',
        destructive: true,
        onTap: telegram.busy
            ? null
            : () async {
                await widget.rooms?.leave();
                await player.clear();
                await telegram.logout();
                if (telegram.ready && telegram.error != null) {
                  _notice(telegram.error!);
                }
                if (!telegram.ready) {
                  player.settings.selectedChannels = [];
                  player.settings.videoPlayback.clearTelegram();
                  try {
                    await player.settings.save();
                  } catch (_) {
                    _notice(
                      'Signed out, but the old channel selection could not be removed from settings.',
                    );
                  }
                  if (mounted) _openTelegram();
                }
              },
      ),
    const SettingsActionTile(
      icon: Icons.shield_outlined,
      title: 'Device protection',
      subtitle: 'Auralis encrypts Telegram credentials using Android Keystore or Windows DPAPI. Login codes and two-step verification passwords are never saved.',
    ),
  ];

  List<Widget> _settingsContent(SettingsSection section) => switch (section) {
    SettingsSection.general => [
      const PreferenceSection(title: 'Queue behavior'),
      PreferenceSwitch(
        icon: Icons.graphic_eq_rounded,
        title: const Text('AutoMix crossfade'),
        subtitle: const Text('Crossfade compatible downloaded tracks.'),
        value: player.settings.autoMix,
        onChanged: (enabled) =>
            _savePreferences(() => player.settings.autoMix = enabled),
      ),
      PreferenceChoice<PlaybackRepeat>(
        title: 'Music repeat',
        icon: Icons.repeat_rounded,
        value: player.repeatMode,
        values: PlaybackRepeat.values,
        label: (mode) => switch (mode) {
          PlaybackRepeat.off => 'Off',
          PlaybackRepeat.all => 'Repeat queue',
          PlaybackRepeat.one => 'Repeat one track',
        },
        onSelected: (mode) =>
            _savePreferences(() => player.settings.repeatMode = mode),
      ),
    ],
    SettingsSection.video => [VideoSettingsOptions(settings: player.settings)],
    SettingsSection.library => [
      const PreferenceSection(title: 'Scrolling'),
      PreferenceChoice<LibraryScrollDirection>(
        title: 'Library scroll direction',
        icon: Icons.swap_vert_rounded,
        value: player.settings.libraryScrollDirection,
        values: LibraryScrollDirection.values,
        label: (direction) => direction.label,
        onSelected: (direction) => _savePreferences(
          () => player.settings.libraryScrollDirection = direction,
        ),
      ),
      const PreferenceSection(title: 'Sorting'),
      for (final video in [false, true])
        PreferenceChoice<LibrarySort>(
          key: ValueKey(
            video ? 'video-sort-preference' : 'music-sort-preference',
          ),
          title: video ? 'Video library order' : 'Music library order',
          icon: video
              ? Icons.video_library_outlined
              : Icons.library_music_outlined,
          value: video
              ? player.settings.videoPlayback.librarySort
              : player.settings.librarySort,
          values: video ? LibrarySort.videoValues : LibrarySort.values,
          label: (sort) => sort.label,
          onSelected: (sort) => _savePreferences(() {
            if (video) {
              player.settings.videoPlayback.librarySort = sort;
            } else {
              player.settings.librarySort = sort;
            }
          }),
        ),
      if (widget.channelMetadata case final repository?
          when repository.canConfigureTmdb) ...[
        const PreferenceSection(title: 'Movie and TV metadata'),
        TmdbSettingsTile(repository: repository),
      ],
    ],
    SettingsSection.appearance => [
      const PreferenceSection(title: 'Startup & interface'),
      DefaultInterfacePreference(
        value: player.settings.defaultInterface,
        onSelected: (mode) =>
            _savePreferences(() => player.settings.defaultInterface = mode),
      ),
      SettingsActionTile(
        onTap: _openVideos,
        icon: _videoMode ? Icons.music_note_rounded : Icons.movie_rounded,
        title: _videoMode ? 'Switch to Music now' : 'Switch to Video now',
      ),
      const PreferenceSection(title: 'Navigation'),
      AppearancePreferences(
        settings: player.settings,
        onPreview: () => setState(() {}),
        onChanged: () => unawaited(_savePreferences(() {})),
      ),
      const PreferenceSection(title: 'Accessibility'),
      PreferenceSwitch(
        icon: Icons.animation_rounded,
        title: const Text('Reduce animations'),
        subtitle: const Text(
          'Use simpler transitions and less motion on this device.',
        ),
        value:
            player.settings.reducedMotion ||
            MediaQuery.disableAnimationsOf(context),
        onChanged: MediaQuery.disableAnimationsOf(context)
            ? null
            : (enabled) => _savePreferences(
                () => player.settings.reducedMotion = enabled,
              ),
      ),
    ],
    SettingsSection.media => [_lyricPreferences()],
    SettingsSection.data => [
      const PreferenceSection(title: 'Temporary storage'),
      for (final video in [false, true])
        SettingsActionTile(
          icon: video
              ? Icons.video_library_outlined
              : Icons.library_music_outlined,
          title: video ? 'Video cache' : 'Music cache',
          subtitle: video
              ? 'Thumbnails and playback buffers'
              : 'Artwork, lyrics and playback buffers',
          onTap: () => _openPlaybackCache(video: video),
        ),
      const PreferenceSection(title: 'Backups'),
      SettingsActionTile(
        icon: Icons.backup_outlined,
        title: 'Backup & Restore',
        subtitle: 'Export or import your library, activity and preferences',
        onTap: () => _stats(backup: true),
      ),
      const PreferenceSection(title: 'Activity'),
      SettingsActionTile(
        icon: Icons.headphones_rounded,
        title: 'Listening stats',
        subtitle: 'Listening time and play counts',
        onTap: () => _stats(),
      ),
      SettingsActionTile(
        icon: Icons.bar_chart_rounded,
        title: 'Watching stats',
        subtitle: 'Watch time and video plays',
        onTap: _openWatchingStats,
      ),
    ],
    SettingsSection.listenTogether => [
      if (widget.rooms?.botSettings case final settings?)
        ListenTogetherSettingsPanel(settings: settings, telegram: telegram),
    ],
    SettingsSection.privacy => const [],
    SettingsSection.about => [
      if (widget.updater case final updater?)
        UpdateSettings(updater: updater)
      else
        SettingsActionTile(
          icon: Icons.graphic_eq_rounded,
          title: 'Auralis ${widget.installedVersion ?? currentReleaseVersion}',
          subtitle: 'AGPL-3.0-or-later',
        ),
      const PreferenceSection(title: 'Help & information'),
      SettingsActionTile(
        icon: Icons.new_releases_outlined,
        title: 'Release notes',
        onTap: () => showInstalledChanges(
          context,
          widget.installedVersion ??
              widget.updater?.currentVersion ??
              currentReleaseVersion,
        ),
      ),
      SettingsActionTile(
        icon: Icons.auto_awesome_rounded,
        title: 'Setup wizard',
        subtitle: 'Review startup and device setup',
        onTap: _openSetup,
      ),
      SettingsActionTile(
        icon: Icons.description_outlined,
        title: 'Open-source licenses',
        onTap: () => Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => SettingsLicenses(
              version: widget.updater?.currentVersion ?? currentReleaseVersion,
            ),
          ),
        ),
      ),
      const PreferenceSection(title: 'Metadata credits'),
      const TmdbAttribution(),
    ],
  };

  Widget _settingsPage() => Align(
    alignment: Alignment.topLeft,
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: _settingsSection == null ? 1000 : 760,
      ),
      child: KeyedSubtree(
        key: const ValueKey('settings-page'),
        child: TweenAnimationBuilder<double>(
          key: ValueKey((_videoMode, _settingsSection)),
          tween: Tween(
            begin: AuralisMotion.disabledOf(context) ? 0 : 8,
            end: 0,
          ),
          duration: AuralisMotion.disabledOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 150),
          curve: Curves.easeOutCubic,
          builder: (context, offset, child) =>
              Transform.translate(offset: Offset(0, offset), child: child),
          child: _settingsSection == null
              ? SettingsDirectory(
                  sections: [
                    for (final section in SettingsSection.values)
                      if (section != SettingsSection.listenTogether ||
                          widget.rooms?.botSettings != null)
                        section,
                  ],
                  search: _settingsSearch,
                  onSelected: (section) =>
                      setState(() => _settingsSection = section),
                  bottomPadding: _dockPadding,
                )
              : _settingsSection == SettingsSection.privacy
              ? AccountSyncPage(
                  onlineSync: widget.onlineSync,
                  embedded: true,
                  leadingContent: _telegramSettings(),
                  bottomPadding: _dockPadding,
                )
              : SingleChildScrollView(
                  key: PageStorageKey(
                    'settings-${_videoMode ? 'video' : 'music'}-${_settingsSection!.name}',
                  ),
                  padding: EdgeInsets.only(bottom: _dockPadding),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: _settingsContent(_settingsSection!),
                  ),
                ),
        ),
      ),
    ),
  );
}

class AuthForm extends StatefulWidget {
  const AuthForm({super.key, required this.telegram});
  final TelegramService telegram;
  @override
  State<AuthForm> createState() => _AuthFormState();
}

class _AuthFormState extends State<AuthForm> {
  ColorScheme get _colors => Theme.of(context).colorScheme;
  final apiId = TextEditingController(),
      apiHash = TextEditingController(),
      value = TextEditingController(),
      phone = TextEditingController();
  String? _lastState;
  PhoneCountry? _country;
  bool _editingNumber = false;
  String? _phoneError;
  @override
  void dispose() {
    apiId.dispose();
    apiHash.dispose();
    value.dispose();
    phone.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final td = widget.telegram;
    if (_lastState != td.state) {
      value.clear();
      if (td.state == 'disconnected') {
        apiId.clear();
        apiHash.clear();
        phone.clear();
        _country = null;
      }
      if (td.state != 'authorizationStateWaitCode') _editingNumber = false;
      _phoneError = null;
      _lastState = td.state;
    }
    final initial = td.state == 'disconnected';
    final enteringPhone =
        td.state == 'authorizationStateWaitPhoneNumber' || _editingNumber;
    final label = switch (td.state) {
      'authorizationStateWaitPhoneNumber' => 'Phone number',
      'authorizationStateWaitCode' => 'Login code from Telegram',
      'authorizationStateWaitPassword' => 'Two-step verification password',
      'authorizationStateWaitEmailAddress' =>
        'Email address requested by Telegram',
      'authorizationStateWaitEmailCode' => 'Email verification code',
      _ => null,
    };
    Future<void> submit() async {
      if (enteringPhone) {
        try {
          final number = internationalLoginNumber(
            phone.text,
            country: _country,
          );
          setState(() => _phoneError = null);
          if (_editingNumber) {
            await td.changeLoginPhoneNumber(number);
            if (mounted && td.error == null) {
              setState(() {
                _editingNumber = false;
                value.clear();
              });
            }
          } else {
            await td.submit(number);
          }
        } on FormatException catch (e) {
          if (mounted) setState(() => _phoneError = e.message);
        }
      } else if (initial) {
        if (td.hasApplicationCredentials) {
          await td.start();
        } else {
          await td.start(
            apiId: int.tryParse(apiId.text.trim()) ?? 0,
            apiHash: apiHash.text.trim(),
          );
        }
        apiHash.clear();
      } else {
        final input = value.text;
        value.clear();
        await td.submit(input);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (td.supportsMtprotoProxy) ...[
          OutlinedButton.icon(
            onPressed: () => showTelegramProxySettings(context, td),
            icon: const Icon(Icons.alt_route_rounded),
            label: const Text('Telegram proxy'),
          ),
          const SizedBox(height: 12),
        ],
        if (td.suggestedProfile case final profile?
            when (initial || enteringPhone) && !_editingNumber && !td.credentialRecoveryRequired)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: OutlinedButton.icon(
              icon: const Icon(Icons.devices_rounded),
              label: Text('Use synced Telegram account (${profile.maskedPhone})'),
              onPressed: td.busy ? null : () async {
                setState(() {
                  _country = null;
                  _phoneError = null;
                  phone.text = profile.phone;
                });
                if (initial) {
                  await td.start(apiId: profile.apiId, apiHash: profile.apiHash);
                }
              },
            ),
          ),
        if (initial && td.hasApplicationCredentials)
          const Text(
            'Sign in with your Telegram account to access your music channels.',
          )
        else if (initial) ...[
          Text(
            'Create an API application at my.telegram.org, then enter its details here.',
            style: TextStyle(
              fontSize: 12,
              color: _colors.onSurfaceVariant,
              height: 1.6,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            contextMenuBuilder: auralisTextContextMenu,
            controller: apiId,
            decoration: const InputDecoration(labelText: 'Telegram API ID'),
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 12),
          TextField(
            contextMenuBuilder: auralisTextContextMenu,
            controller: apiHash,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(labelText: 'Telegram API hash'),
          ),
        ] else if (enteringPhone) ...[
          PhoneNumberInput(
            controller: phone,
            country: _country,
            enabled: !td.busy,
            loadCountries: td.loginCountries,
            onCountryChanged: (country) => setState(() {
              _country = country;
              _phoneError = null;
            }),
            onSubmitted: submit,
          ),
          if (_editingNumber)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: td.busy
                    ? null
                    : () => setState(() {
                        _editingNumber = false;
                        _phoneError = null;
                        value.clear();
                      }),
                child: const Text('Cancel number change'),
              ),
            ),
        ] else if (label != null) ...[
          if (td.state == 'authorizationStateWaitCode') ...[
            Text(
              td.authenticationPhoneNumber == null
                  ? 'Enter the code sent by Telegram.'
                  : 'Code sent to ${td.authenticationPhoneNumber}',
              key: const ValueKey('login-code-number'),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('change-login-number'),
                onPressed: td.busy
                    ? null
                    : () => setState(() {
                        final sent = td.authenticationPhoneNumber;
                        if (sent != null) {
                          final prefix = _country == null
                              ? null
                              : '+${_country!.callingCode}';
                          phone.text = prefix != null && sent.startsWith(prefix)
                              ? sent.substring(prefix.length)
                              : sent;
                        }
                        _editingNumber = true;
                        _phoneError = null;
                        value.clear();
                      }),
                icon: const Icon(Icons.edit_rounded, size: 18),
                label: const Text('Change number'),
              ),
            ),
          ],
          TextField(
            contextMenuBuilder: auralisTextContextMenu,
            key: ValueKey(td.state),
            controller: value,
            obscureText: td.state == 'authorizationStateWaitPassword',
            autocorrect: false,
            enableSuggestions: false,
            enabled: !td.busy,
            keyboardType:
                td.state == 'authorizationStateWaitCode' ||
                    td.state == 'authorizationStateWaitEmailCode'
                ? TextInputType.number
                : TextInputType.text,
            autofillHints:
                td.state == 'authorizationStateWaitCode' ||
                    td.state == 'authorizationStateWaitEmailCode'
                ? const [AutofillHints.oneTimeCode]
                : null,
            decoration: InputDecoration(labelText: label),
            onSubmitted: td.busy ? null : (_) => submit(),
          ),
        ] else if (td.waitingForQrLogin) ...[
          if (td.busy)
            const Text('Connecting to Telegram…')
          else if (td.authenticationQrLink case final link?) ...[
            Text(
              'Scan with Telegram',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            const Text(
              'On a phone already signed in to Telegram, open Settings → Devices → Link Desktop Device and scan this code.',
            ),
            const SizedBox(height: 16),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 208),
                child: AspectRatio(
                  aspectRatio: 1,
                  child: Semantics(
                    label: 'Telegram sign-in QR code',
                    image: true,
                    child: CustomPaint(
                      painter: QrCodePainter(
                        QrImage(QrCode(payload: QrPayload.fromString(link))),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ] else
            const Text('Waiting for Telegram to provide a QR code…'),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: td.busy ? null : td.cancelQrLogin,
            icon: const Icon(Icons.phone_android_rounded),
            label: const Text('Use phone number instead'),
          ),
        ] else
          Text(switch (td.state) {
            'authorizationStateWaitRegistration' => 'Create your Telegram account in the official app first, then restart Auralis.',
            'authorizationStateClosed' =>
              'Telegram was closed. Restart Auralis to reconnect.',
            'authorizationStateLoggingOut' => 'Signing out of Telegram… Keep your internet connection available. You can sign in again when sign-out finishes.',
            'authorizationStateWaitPremiumPurchase' => 'Telegram requires a Premium verification step. Complete it in the official app.',
            _ => 'Connecting securely to Telegram…',
          }, style: TextStyle(color: _colors.onSurfaceVariant, height: 1.6)),
        if (_phoneError ?? td.error case final String error)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Text(
              error,
              style: TextStyle(color: _colors.error, fontSize: 12),
            ),
          ),
        if (td.credentialRecoveryRequired)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: OutlinedButton.icon(
              icon: const Icon(Icons.login_rounded),
              label: const Text('Sign in again'),
              onPressed: td.busy
                  ? null
                  : () async {
                      final accepted = await confirmAuralisAction(
                        context,
                        title: 'Start a new Telegram sign-in?',
                        message:
                            'Your music and app settings stay. The unreadable local Telegram files will be set aside. ${td.hasApplicationCredentials ? 'You will need Telegram verification to sign in again.' : 'You will need your API details and Telegram verification to sign in again.'} To keep the old sign-in, restore a password-protected account backup instead.',
                        confirmLabel: 'Sign in again',
                      );
                      if (accepted == true) {
                        await td.recoverLocalSession();
                        if (mounted && td.error == null) {
                          apiId.clear();
                          apiHash.clear();
                        }
                      }
                    },
            ),
          ),
        const SizedBox(height: 18),
        if (initial || label != null)
          FilledButton(
            onPressed: td.busy ? null : submit,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: td.busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      initial
                          ? 'Connect Telegram'
                          : _editingNumber
                          ? 'Send new code'
                          : 'Continue',
                    ),
            ),
          ),
        if (td.canRequestQrLogin && !_editingNumber) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: td.busy ? null : td.requestQrLogin,
            icon: const Icon(Icons.qr_code_2_rounded),
            label: const Text('Sign in with QR code'),
          ),
        ],
      ],
    );
  }
}

/// Telegram images, tiny previews and embedded covers with a visible fallback.
class Artwork extends StatelessWidget {
  const Artwork({
    super.key,
    required this.seed,
    this.small = false,
    this.showPreview = true,
    this.decodeWidth,
    this.cornerRadius,
    this.telegram,
    this.fileId,
    this.track,
    this.preview,
  });
  final String seed;
  final bool small;
  final bool showPreview;
  final int? decodeWidth;
  final double? cornerRadius;
  final TelegramService? telegram;
  final int? fileId;
  final Track? track;
  final Uint8List? preview;

  @override
  Widget build(BuildContext context) {
    final placeholder = Tooltip(
      message: 'Artwork not loaded yet',
      child: CustomPaint(
        painter: _RecordPainter(seed, Theme.of(context).colorScheme),
        child: const SizedBox.expand(),
      ),
    );
    Widget image(ImageProvider provider, Widget fallback) => Image(
      image: ResizeImage(provider, width: decodeWidth ?? (small ? 96 : 640)),
      gaplessPlayback: true,
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      errorBuilder: (context, error, stack) => fallback,
      frameBuilder: (context, child, frame, synchronous) =>
          frame == null ? fallback : child,
    );
    final mini = showPreview ? track?.coverPreview ?? preview : null;
    final fallback = mini == null
        ? placeholder
        : image(MemoryImage(mini), placeholder);
    Widget child = fallback;
    if (telegram != null && track != null) {
      child = _TrackCoverUpdates(
        telegram: telegram!,
        fileId: track!.fileId,
        builder: (_) => FutureBuilder<Uint8List?>(
          key: ValueKey((track!.id, track!.fileId, track!.coverFileId)),
          future: telegram!.cover(track!),
          initialData: telegram!.cachedCover(track!),
          builder: (context, snapshot) {
            final bytes = snapshot.data ?? telegram!.cachedCover(track!);
            return bytes == null
                ? fallback
                : image(MemoryImage(bytes), fallback);
          },
        ),
      );
    } else if (telegram != null && fileId != null) {
      child = FutureBuilder<Uint8List?>(
        key: ValueKey(fileId),
        future: telegram!.image(fileId!),
        builder: (context, snapshot) =>
            snapshot.connectionState == ConnectionState.done &&
                snapshot.data != null
            ? image(MemoryImage(snapshot.data!), fallback)
            : fallback,
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(cornerRadius ?? (small ? 12 : 30)),
      child: child,
    );
  }
}

class _TrackCoverUpdates extends StatefulWidget {
  const _TrackCoverUpdates({
    required this.telegram,
    required this.fileId,
    required this.builder,
  });

  final TelegramService telegram;
  final int? fileId;
  final WidgetBuilder builder;

  @override
  State<_TrackCoverUpdates> createState() => _TrackCoverUpdatesState();
}

class _TrackCoverUpdatesState extends State<_TrackCoverUpdates> {
  @override
  void initState() {
    super.initState();
    widget.telegram.coverChanges.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant _TrackCoverUpdates oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.telegram != widget.telegram) {
      oldWidget.telegram.coverChanges.removeListener(_changed);
      widget.telegram.coverChanges.addListener(_changed);
    }
  }

  void _changed() {
    if (widget.telegram.coverChanges.value?.id == widget.fileId) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    widget.telegram.coverChanges.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

class _RecordPainter extends CustomPainter {
  _RecordPainter(this.seed, this.colors);
  final String seed;
  final ColorScheme colors;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final dark = colors.surfaceContainerHighest;
    final light = seed.hashCode.isEven
        ? colors.primaryContainer
        : colors.tertiaryContainer;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [light, dark],
        ).createShader(rect),
    );
    final center = Offset(size.width * .62, size.height * .57);
    final groove = Paint()
      ..color = colors.shadow.withValues(alpha: .13)
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * .012;
    for (var i = 1; i < 11; i++) {
      canvas.drawCircle(center, size.width * (.08 + i * .034), groove);
    }
    canvas.drawCircle(
      center,
      size.width * .085,
      Paint()..color = colors.onPrimaryContainer,
    );
    canvas.drawCircle(center, size.width * .018, Paint()..color = dark);
    final path = Path()
      ..moveTo(0, size.height * .7)
      ..cubicTo(
        size.width * .2,
        size.height * .3,
        size.width * .3,
        size.height * .9,
        size.width,
        size.height * .2,
      );
    canvas.drawPath(
      path,
      Paint()
        ..color = colors.onSurface.withValues(alpha: .12)
        ..style = PaintingStyle.stroke
        ..strokeWidth = size.width * .11,
    );
  }

  @override
  bool shouldRepaint(_RecordPainter oldDelegate) =>
      seed != oldDelegate.seed || colors != oldDelegate.colors;
}
