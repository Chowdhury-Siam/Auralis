import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models.dart';
import '../native/core.dart';
import '../native/video_publication.dart';
import '../storage.dart';

part 'library_index_pages.dart';

typedef LibrarySnapshot = ({String title, List<Track> tracks});
typedef LibraryPage = ({
  String title,
  List<Track> tracks,
  int offset,
  int total,
});

typedef MusicBrowsePage<T> = ({
  List<int> revision,
  int count,
  int offset,
  List<T> rows,
  bool familiar,
});

typedef MusicBrowseArtist = ({String name, String key, int count});

typedef MusicPublicationPage = ({int revision, LibraryPage page});

/// Disk snapshots only contain Telegram media references from this session.
class LibraryIndexCache {
  LibraryIndexCache(
    this.directory, {
    this.application,
    this.diskBudget = const int.fromEnvironment(
      'AURALIS_LIBRARY_CACHE_BYTES',
      defaultValue: 512 * 1024 * 1024,
    ),
  }) : _generation = application?.generation;

  final Directory directory;
  final NativeApplication? application;
  final int? _generation;
  bool get _current => application?.generation == _generation;

  bool _registerSource(String name, int stamp, {bool updated = false}) {
    final owner = application;
    if (owner == null || !owner.supportsProduction || !_current) return false;
    return owner.command({
      'op': 'register_media_source', 'scope': name,
      'path': File(_database).absolute.path, 'legacy_stamp': stamp,
      'updated': updated,
    }, generation: _generation) != null;
  }
  final int diskBudget;
  final _pending = <String, Future<void>>{};
  bool _musicRepositoryUnavailable = false;
  final _completedMusicScans = <int>{};

  void noteCompletedMusicScan(int channel) {
    if (_current && !_musicRepositoryUnavailable) _completedMusicScans.add(channel);
  }

  void markMusicRepositoryUnavailable() {
    _musicRepositoryUnavailable = true;
  }
  Future<void> _writeTail = Future.value();
  static const _maxBytes = 128 * 1024 * 1024;

  String _selection(List<MusicChat> channels) => jsonEncode([
    for (final channel in channels) [channel.id, channel.title],
  ]);

  Future<List<Track>?> readMusic(List<MusicChat> channels) async {
    final snapshot = await _read('music');
    return snapshot?.title == _selection(channels) ? snapshot!.tracks : null;
  }

  Future<LibrarySnapshot?> readVideo(
    int channelId, {
    int offset = 0,
    int? limit,
  }) {
    if (offset < 0 || (limit != null && limit < 0)) {
      throw ArgumentError('Invalid Library snapshot window.');
    }
    return _read('video-$channelId', offset: offset, limit: limit);
  }

  String get _musicRepository => p.join(directory.absolute.path, 'music-history.sqlite3');
  String get _videoRepository =>
      p.join(directory.absolute.path, 'video-history.sqlite3');

  Future<String?> prepareVideoRepository() async {
    if (!_current || NativeCore.instance?.supportsVideoScan != true) return null;
    try {
      await directory.create(recursive: true);
      return _current ? _videoRepository : null;
    } on FileSystemException {
      return null;
    }
  }

  Future<String?> existingVideoRepository() async =>
      _current && NativeCore.instance?.supportsVideoScan == true &&
          await File(_videoRepository).exists() && _current
      ? _videoRepository
      : null;

  Future<VideoPublicationTracks?> videoPublication(int channel) async {
    final path = await existingVideoRepository();
    if (path == null) return null;
    final binding = await compute(_readVideoBinding, (path, channel));
    if (!_current || binding?['revision'] is! int) return null;
    return VideoPublicationTracks(path, channel, binding!);
  }

  static Map<String, dynamic>? _readVideoBinding((String, int) input) =>
      NativeCore.instance?.queryMusic(input.$1, {
        'operation': 'video_binding',
        'chat': input.$2,
      });

  Future<VideoPublicationTracks?> buildVideoCatalogue(
    int channel,
    String rules, {
    required bool forceMixed,
    Map<String, Object?>? policy,
  }) async {
    final path = await existingVideoRepository();
    if (path == null) return null;
    final binding = await compute(_buildVideoCatalogue, (
      path,
      channel,
      rules,
      forceMixed,
      policy,
    ));
    if (!_current || binding?['revision'] is! int) return null;
    return VideoPublicationTracks(path, channel, binding!);
  }

  static Map<String, dynamic>? _buildVideoCatalogue(
    (String, int, String, bool, Map<String, Object?>?) input,
  ) => NativeCore.instance?.queryMusic(input.$1, {
    'operation': 'video_build_catalogue',
    'chat': input.$2,
    'rules': input.$3,
    'force_mixed': input.$4,
    if (input.$5 != null) 'policy': input.$5,
  });

  Future<int?> videoPublicationRevision(int channelId) async {
    final repository = await existingVideoRepository();
    if (repository == null) return null;
    final revision = await compute(_readVideoPublicationRevision, (
      repository,
      channelId,
    ));
    return _current ? revision : null;
  }

  static int? _readVideoPublicationRevision((String, int) input) =>
      NativeCore.instance?.musicRepositoryPage(
            input.$1,
            input.$2,
            0,
            0,
            0,
          )?['revision']
          as int?;

  Future<String?> _videoPublicationTitle(int channelId) async {
    if (!_current ||
        NativeCore.instance?.supportsVideoScan != true ||
        !await File(_videoRepository).exists()) {
      return null;
    }
    final title = await compute(_readVideoPublicationTitle, (
      _videoRepository,
      channelId,
    ));
    return _current ? title : null;
  }

  static String? _readVideoPublicationTitle((String, int) input) =>
      NativeCore.instance?.musicRepositoryPage(
            input.$1,
            input.$2,
            0,
            0,
            0,
          )?['title']
          as String?;

  File get _musicCompatibilityMarker =>
      File(p.join(directory.path, 'music-history-source.json'));

  Future<String?> prepareMusicRepository() async {
    if (!_current || _musicRepositoryUnavailable || NativeCore.instance?.supportsMusicRepository != true) return null;
    try {
      await directory.create(recursive: true);
      return _current ? _musicRepository : null;
    } on FileSystemException {
      return null;
    }
  }

  Future<String> _musicCompatibilityStamp() async => jsonEncode([
    for (final path in [_database, '$_database-wal', _file('music').path])
      _legacyStamp(await File(path).stat()),
  ]);

  Future<bool> _canReadMusicRepository() async {
    if (!_current ||
        _musicRepositoryUnavailable ||
        NativeCore.instance?.supportsMusicRepository != true ||
        !await File(_musicRepository).exists()) {
      return false;
    }
    try {
      final marker = await _musicCompatibilityMarker.exists()
          ? await _musicCompatibilityMarker.readAsString()
          : null;
      if (marker case final String encoded
          when encoded.startsWith('{')) {
        if (jsonDecode(encoded) case {
          'musicJsonStamp': final int stamp,
          'music': final String fingerprint,
        }) {
          if (_legacyStamp(await _file('music').stat()) != stamp) return false;
          return fingerprint == await compute(_legacyMusicFingerprint, _database);
        }
        return false;
      }
      final stamp = await _musicCompatibilityStamp();
      return marker == null ? stamp == '[0,0,0]' : stamp == marker;
    } on FormatException {
      return false;
    } on FileSystemException {
      return false;
    }
  }

  static String? _legacyMusicFingerprint(String database) {
    if (!File(database).existsSync()) return '';
    return NativeCore.instance?.legacyMusicFingerprint(database);
  }

  Stream<LibraryPage> musicPages(List<MusicChat> channels) async* {
    if (channels.isNotEmpty && await _canReadMusicRepository()) {
      var started = false;
      await for (final page in _musicRepositoryPages(
        channels,
        pinPublication: channels.length == 1 &&
            NativeCore.instance?.supportsMusicPublication == true,
      )) {
        started = true;
        yield page.page;
      }
      if (started) return;
    }
    yield* _pages('music', title: _selection(channels));
  }

  Future<List<({int chat, int revision, int count})>?> musicHeaders(
    List<MusicChat> channels, {
    bool checkProvenance = false,
    bool allowPartial = false,
  }) async {
    if (!_current ||
        NativeCore.instance?.supportsMusicQueries != true ||
        !await File(_musicRepository).exists() ||
        (checkProvenance && !await _canReadMusicRepository())) {
      return null;
    }
    final headers = await compute(_readMusicHeaders, (
      _musicRepository,
      [for (final channel in channels) (channel.id, channel.title)],
      allowPartial,
    ));
    return _current ? headers : null;
  }

  static List<({int chat, int revision, int count})>? _readMusicHeaders(
    (String, List<(int, String)>, bool) input,
  ) => _musicRepositoryHeaders(input.$1, input.$2, allowPartial: input.$3);

  Future<bool> importLegacyMusic(List<MusicChat> channels) async {
    if (!_current || channels.isEmpty) return false;
    final legacy = _file('music');
    final stamp = _legacyStamp(await legacy.stat());
    if (!_current || (stamp == 0 && !await File(_database).exists())) {
      return false;
    }
    final result = await compute(_computeMusicCommand, (
      _musicRepository,
      <String, Object?>{
        'operation': 'import_legacy',
        'database': File(_database).absolute.path,
        'file': legacy.absolute.path,
        'stamp': stamp,
        'channels': [
          for (final channel in channels) [channel.id, channel.title],
        ],
      },
    ));
    if (!_current || result?['imported'] != true) return false;
    await rememberMusicPublication();
    return _current;
  }

  Map<String, dynamic>? musicCommand(Map<String, Object?> request) => _current
      ? NativeCore.instance?.queryMusic(_musicRepository, request)
      : null;

  Map<String, dynamic>? videoQueueCommand(Map<String, Object?> request) =>
      _current ? NativeCore.instance?.queryMusic(_videoRepository, request) : null;

  Future<Map<String, dynamic>?> createMusicQueue(
    List<MusicChat> channels,
    Map<String, Object?> request,
    int selected,
    String id,
  ) async {
    if (!_current) return null;
    final result = await compute(_computeMusicCommand, (
      _musicRepository,
      <String, Object?>{
        'operation': 'queue_create',
        'query': {
          ...request,
          'channels': channels.map((channel) => channel.id).toList(),
        },
        'selected': selected,
        'id': id,
      },
    ));
    return _current ? result : null;
  }

  static Map<String, dynamic>? _computeMusicCommand(
    (String, Map<String, Object?>) input,
  ) => NativeCore.instance?.queryMusic(input.$1, input.$2);

  Future<bool> hasMusicQueries(
    List<MusicChat> channels, {
    bool checkProvenance = false,
  }) async {
    if (!_current || NativeCore.instance?.supportsMusicQueries != true ||
        !await File(_musicRepository).exists() ||
        (checkProvenance && !await _canReadMusicRepository())) {
      return false;
    }
    final complete = await compute(_hasMusicHeaders, (
      _musicRepository,
      [for (final channel in channels) (channel.id, channel.title)],
    ));
    return _current && complete;
  }

  static bool _hasMusicHeaders((String, List<(int, String)>) input) =>
      _musicRepositoryHeaders(input.$1, input.$2) != null;

  Future<MusicBrowsePage<T>?> queryMusic<T>(
    List<MusicChat> channels,
    Map<String, Object?> request,
  ) async {
    if (!_current) return null;
    final result = await compute(_queryMusicPage<T>, (
      _musicRepository,
      {...request, 'channels': channels.map((channel) => channel.id).toList()},
    ));
    return _current ? result : null;
  }

  static MusicBrowsePage<T>? _queryMusicPage<T>(
    (String, Map<String, Object?>) input,
  ) {
    final row = NativeCore.instance?.queryMusic(input.$1, input.$2);
    if (row == null) return null;
    final values = (row['rows'] as List).cast<Map<String, dynamic>>();
    final groupView = const {'artists', 'albums'}.contains(input.$2['view']);
    return (
      revision: (row['revision'] as List).cast<int>(),
      count: row['count'] as int,
      offset: row['offset'] as int,
      familiar: row['familiar'] == true,
      rows: [
        for (final value in values)
          (groupView
              ? (
                  name: value['name'] as String,
                  key: value['key'] as String,
                  count: value['count'] as int,
                )
              : Track.fromTelegramMusicRecord(value)) as T,
      ],
    );
  }

  /// Read a newly committed publication without consulting a legacy mirror.
  Stream<MusicPublicationPage> publishedMusic(MusicChat channel) =>
      _musicRepositoryPages([channel], pinPublication: true);

  /// Keep the last legacy snapshot for downgrade and remember which source
  /// was present when the selected channels were authoritatively refreshed.
  Future<void> rememberMusicPublication() async {
    if (!_current) return;
    try {
      final stamp = _legacyStamp(await _file('music').stat());
      final fingerprint = await compute(_legacyMusicFingerprint, _database);
      if (!_current ||
          fingerprint == null ||
          stamp != _legacyStamp(await _file('music').stat()) ||
          !_current) {
        return;
      }
      await atomicWrite(
        _musicCompatibilityMarker,
        utf8.encode(
          jsonEncode({'musicJsonStamp': stamp, 'music': fingerprint}),
        ),
      );
    } on FileSystemException {
      // A future restore validates provenance before using the native store.
    }
  }

  Stream<MusicPublicationPage> _musicRepositoryPages(
    List<MusicChat> channels, {
    bool pinPublication = false,
    String? repository,
  }) async* {
    final inbox = ReceivePort();
    Isolate? isolate;
    SendPort? commands;
    var offset = 0;
    try {
      isolate = await Isolate.spawn(
        _readMusicRepository,
        (
          inbox.sendPort,
          repository ?? _musicRepository,
          [for (final channel in channels) (channel.id, channel.title)],
          pinPublication,
        ),
        onExit: inbox.sendPort,
        onError: inbox.sendPort,
        debugName: 'Auralis Music repository',
      );
      await for (final result in inbox) {
        if (!_current) return;
        if (result is SendPort) {
          commands = result;
          commands.send(true);
        } else if (result is MusicPublicationPage) {
          final page = result.page;
          if (page.offset != offset) {
            throw const FormatException(
              'Invalid Music repository page sequence.',
            );
          }
          offset += page.tracks.length;
          yield result;
          if (offset == page.total) return;
          commands!.send(true);
        } else {
          if (offset != 0) throw const FormatException('Incomplete Music repository.');
          return;
        }
      }
    } finally {
      inbox.close();
      if (commands == null) {
        isolate?.kill(priority: Isolate.immediate);
      } else {
        commands.send(false);
      }
    }
  }

  Stream<LibraryPage> videoPages(int channelId) async* {
    final title = await _videoPublicationTitle(channelId);
    if (title != null) {
      var started = false;
      await for (final result in _musicRepositoryPages(
        [MusicChat(channelId, title)],
        pinPublication: true,
        repository: _videoRepository,
      )) {
        started = true;
        yield result.page;
      }
      if (started || !_current) return;
    }
    yield* _pages('video-$channelId');
  }

  Stream<LibraryPage> _pages(String name, {String? title}) async* {
    await _pending[name];
    if (!_current || NativeCore.instance == null ||
        !await File(_database).exists()) {
      return;
    }
    final stamp = _legacyStamp(await _file(name).stat());
    if (!_current) return;
    final registered = _registerSource(name, stamp);
    final inbox = ReceivePort();
    Isolate? isolate;
    SendPort? commands;
    try {
      final owner = application;
      isolate = await Isolate.spawn(
        _readLibraryPages,
        (
          inbox.sendPort, _database, _file(name).path, name, title,
          owner == null ? null : (owner.address, _generation!, registered),
        ),
        onExit: inbox.sendPort,
        onError: inbox.sendPort,
        debugName: 'Auralis Library snapshot',
      );
      var offset = 0;
      await for (final result in inbox) {
        if (!_current && result is! SendPort) return;
        if (result is SendPort) {
          commands = result;
          commands.send(true);
        } else if (result is LibraryPage) {
          if (result.offset != offset ||
              result.tracks.length + offset > result.total) {
            throw const FormatException('Invalid Library page sequence.');
          }
          offset += result.tracks.length;
          yield result;
          if (offset == result.total) return;
          commands!.send(true);
        } else {
          if (offset > 0) {
            throw const FormatException('Incomplete Library snapshot.');
          }
          return;
        }
      }
    } finally {
      inbox.close();
      if (commands == null) {
        isolate?.kill(priority: Isolate.immediate);
      } else {
        commands.send(false);
      }
    }
  }

  Future<LibrarySnapshot?> readVideoHeader(int channelId) async {
    final name = 'video-$channelId';
    try {
      await _pending[name];
      if (!_current) return null;
      final title = await _videoPublicationTitle(channelId);
      if (!_current) return null;
      if (title != null) return (title: title, tracks: const <Track>[]);
      final shared = await _readSharedWindow(name, 0, 0);
      if (shared != null || !_current) return _current ? shared : null;
      final result = await compute(_readHeader, (
        _database,
        _file(name).path,
        name,
      ));
      return _current ? result : null;
    } catch (_) {
      return null;
    }
  }

  static LibrarySnapshot? _readHeader((String, String, String) input) {
    final (database, path, name) = input;
    final core = NativeCore.instance;
    if (core == null || !File(database).existsSync()) return null;
    final stamp = _legacyStamp(File(path).statSync());
    return _readPackedWindow(core, database, name, stamp, 0, 0) ??
        core.readMedia(database, name, stamp, 0, 0, _decode);
  }

  Future<void> writeMusic(List<MusicChat> channels, List<Track> tracks) async {
    final scanned = channels.every((channel) => _completedMusicScans.contains(channel.id));
    _completedMusicScans.clear();
    await _write('music', _selection(channels), tracks);
    if (!_current || NativeCore.instance?.supportsMusicRepository != true) return;
    try {
      final matches = scanned && !_musicRepositoryUnavailable && await compute(_matchesMusicRepository, (
        _musicRepository,
        [for (final channel in channels) (channel.id, channel.title)],
        tracks.length,
      ));
      if (matches && _current) {
        await _musicCompatibilityMarker.writeAsString(await _musicCompatibilityStamp(), flush: true);
      } else if (await _musicCompatibilityMarker.exists() && _current) {
        await _musicCompatibilityMarker.delete();
      }
    } on FileSystemException {
      // Without an exact marker the legacy snapshot remains the fallback.
    }
  }

  Future<void> writeVideo(MusicChat channel, List<Track> tracks) =>
      _write('video-${channel.id}', channel.title, tracks);

  File _file(String name) => File(p.join(directory.path, '$name.json'));

  String get _database => p.join(directory.path, 'snapshots.sqlite3');

  String get catalogueDatabase => p.join(directory.path, 'catalogue.sqlite3');

  Future<bool> hasCatalogueDatabase() => File(catalogueDatabase).exists();

  Future<LibrarySnapshot?> _read(
    String name, {
    int offset = 0,
    int? limit,
  }) async {
    try {
      await _pending[name];
      if (!_current) return null;
      if (limit != null && limit <= 512) {
        final shared = await _readSharedWindow(name, offset, limit);
        if (shared != null || !_current) return _current ? shared : null;
      }
      final database = _database;
      final path = _file(name).path;
      final result = await compute(_readSnapshot, (
        database,
        path,
        name,
        offset,
        limit,
      ));
      if (!_current) return null;
      return result;
    } catch (_) {
      // Missing or unreadable snapshots can be rebuilt from Telegram.
      return null;
    }
  }

  Future<LibrarySnapshot?> _readSharedWindow(
    String name,
    int offset,
    int limit,
  ) async {
    final owner = application;
    if (owner == null ||
        !owner.supportsProduction ||
        !await File(_database).exists()) {
      return null;
    }
    final stamp = _legacyStamp(await _file(name).stat());
    if (!_registerSource(name, stamp)) return null;
    return compute(_sharedWindow, (
      owner.address,
      _generation!,
      name,
      offset,
      limit,
    ));
  }

  static LibrarySnapshot? _sharedWindow((int, int, String, int, int) input) {
    final (app, generation, scope, offset, limit) = input;
    final reader = ApplicationMediaReader.open(
      app,
      generation,
      null,
      scope,
      null,
    );
    if (reader == null) return null;
    try {
      final page = reader.readAt(offset, limit, _decodeLibraryPage);
      if (page == null ||
          page.offset + page.tracks.length < page.total && page.tracks.length < limit) {
        return null;
      }
      return (title: page.title, tracks: page.tracks);
    } finally {
      reader.close();
    }
  }

  Future<void> _write(String name, String title, List<Track> tracks) {
    final path = _file(name).path;
    final database = _database;
    final task = _writeTail.then((_) async {
      try {
        if (!_current) return;
        final stamp = await compute(_writeSnapshot, (
          database,
          path,
          name,
          title,
          tracks,
          diskBudget,
        ));
        if (stamp != null) _registerSource(name, stamp, updated: true);
      } catch (_) {
        // A cache write failure should not remove the loaded library.
      }
    });
    _writeTail = task;
    _pending[name] = task;
    return task.whenComplete(() {
      if (identical(_pending[name], task)) _pending.remove(name);
    });
  }

  static int _legacyStamp(FileStat stat) =>
      stat.type == FileSystemEntityType.file
      ? stat.modified.microsecondsSinceEpoch
      : 0;

  static LibrarySnapshot? _readPackedWindow(
    NativeCore core,
    String database,
    String name,
    int stamp,
    int offset,
    int limit,
  ) {
    final cursor = core.openMediaCursor(
      database,
      name,
      stamp,
      randomAccess: true,
    );
    if (cursor == null) return null;
    try {
      final page = cursor.readAt(offset, limit, _decodeLibraryPage);
      if (page == null ||
          page.offset != (offset < page.total ? offset : page.total) ||
          (page.tracks.length < limit &&
              page.offset + page.tracks.length != page.total)) {
        return null;
      }
      return (title: page.title, tracks: page.tracks);
    } finally {
      cursor.close();
    }
  }

  static LibrarySnapshot? _readSnapshot(
    (String, String, String, int, int?) input,
  ) {
    final (database, path, name, offset, limit) = input;
    LibrarySnapshot? window(LibrarySnapshot? snapshot) {
      if (snapshot == null || (limit == null && offset == 0)) return snapshot;
      final selected = snapshot.tracks.skip(offset);
      return (
        title: snapshot.title,
        tracks: (limit == null ? selected : selected.take(limit)).toList(),
      );
    }

    final file = File(path);
    final stat = file.statSync();
    final stamp = _legacyStamp(stat);
    final core = NativeCore.instance;
    if (core != null && File(database).existsSync()) {
      try {
        if (limit != null || offset != 0) {
          final snapshot =
              (limit != null && limit <= 512
                  ? _readPackedWindow(
                      core,
                      database,
                      name,
                      stamp,
                      offset,
                      limit,
                    )
                  : null) ??
              core.readMedia(
                database,
                name,
                stamp,
                offset,
                limit ?? 250000,
                _decode,
              );
          if (snapshot != null) return snapshot;
        }
        // Bulk restores read the contiguous compatibility mirror in one call.
        final snapshot = core.readSnapshot(database, name, stamp, _decode);
        if (snapshot != null) return window(snapshot);
      } catch (_) {
        // A damaged cache entry can still recover through another format.
      }
      try {
        final recovered = core.readMedia(
          database,
          name,
          stamp,
          offset,
          limit ?? 250000,
          _decode,
        );
        if (recovered != null) return recovered;
      } catch (_) {
        // Legacy JSON may still be available.
      }
    }
    if (stat.type != FileSystemEntityType.file || stat.size > _maxBytes) {
      return null;
    }
    return window(_decode(file.readAsBytesSync()));
  }

  static Future<int?> _writeSnapshot(
    (String, String, String, String, List<Track>, int) input,
  ) async {
    final (database, path, name, title, tracks, budget) = input;
    final file = File(path);
    final bytes = _encode((title, tracks));
    if (bytes.length > _maxBytes) return null;
    final core = NativeCore.instance;
    if (core != null) {
      await file.parent.create(recursive: true);
      final stamp = _legacyStamp(await file.stat());
      if (core.writeBoundedMedia(database, name, stamp, bytes, budget) ||
          core.writeMedia(database, name, stamp, bytes)) {
        return stamp;
      }
      if (core.writeSnapshot(database, name, stamp, bytes)) return null;
    }
    await atomicWrite(file, bytes);
    return null;
  }

  static LibrarySnapshot? _decode(Uint8List bytes) {
    if (bytes.length > _maxBytes) return null;
    final data = jsonDecode(utf8.decode(bytes));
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
    return null;
  }

  static Uint8List _encode((String, List<Track>) snapshot) =>
      JsonUtf8Encoder(null, null, 32768).convert({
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
      }) as Uint8List;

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
