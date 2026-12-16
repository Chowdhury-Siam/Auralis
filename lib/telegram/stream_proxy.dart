import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../models.dart';
import '../native/core.dart';
import 'td_transport.dart';
import 'video_stream_cache.dart';

class ByteRange {
  const ByteRange(this.start, this.end);
  final int start, end;
  int get length => end - start + 1;

  static final _rangePattern = RegExp(r'^bytes=(\d*)-(\d*)$');

  static ByteRange parse(String? header, int size) {
    if (size <= 0) throw const FormatException('Unknown file size');
    if (header == null) return ByteRange(0, size - 1);
    if (NativeCore.instance?.parseRange(header, size) case (
      final start,
      final end,
    )) {
      return ByteRange(start, end);
    }
    final match = _rangePattern.firstMatch(header);
    if (match == null || (match[1]!.isEmpty && match[2]!.isEmpty)) {
      throw const FormatException('Only one byte range is supported');
    }
    if (match[1]!.isEmpty) {
      final suffix = int.parse(match[2]!);
      if (suffix <= 0) throw const FormatException('Invalid suffix');
      return ByteRange(max(0, size - suffix), size - 1);
    }
    final start = int.parse(match[1]!);
    final end = match[2]!.isEmpty
        ? size - 1
        : min(size - 1, int.parse(match[2]!));
    if (start >= size || end < start) {
      throw const FormatException('Range out of bounds');
    }
    return ByteRange(start, end);
  }
}

/// A capability URL on IPv4 loopback. No account data or remote file IDs are public.
/// Relays original file bytes without transcoding or adaptive bitrate reduction.
class TelegramStreamProxy {
  TelegramStreamProxy(
    this.request, {
    TdRequest? readPart,
    this.stallTimeout = const Duration(seconds: 45),
    this.releaseAudio,
    this.videoCache,
    this.cancelPreload,
    this.jobs,
  }) : _readPart = readPart ?? request {
    _accountGeneration = jobs?.generation;
    _applicationEvents = jobs?.events.listen((_) => _refreshAccount());
  }
  final TdRequest request;
  final TdRequest _readPart;
  final ApplicationJobs? jobs;
  int? _accountGeneration;
  StreamSubscription<NativeApplicationEvent>? _applicationEvents;

  void _refreshAccount() {
    final current = jobs?.generation;
    if (current == _accountGeneration) return;
    _accountGeneration = current;
    ++_sourceGeneration;
    ++_preloadGeneration;
    _tracks.clear();
    _preloadId = null;
    _preloadCacheKey = null;
    _preloadWork = null;
    _fileCleanups.clear();
    _acceptReads = false;
    _cancelRanges();
  }
  final Duration stallTimeout;
  final VideoStreamCache? videoCache;
  final Future<void> Function(int fileId)? cancelPreload;
  static const _videoWindow = 8 * 1024 * 1024;
  final Future<void> Function(int fileId)? releaseAudio;
  final _fileCleanups = <int, Future<void>>{};
  HttpServer? _server;
  Future<void>? _starting;
  Future<void>? _interruption;
  Future<void>? _closeTask;
  final _token = base64UrlEncode(
    List.generate(32, (_) => Random.secure().nextInt(256)),
  );
  final Map<String, Track> _tracks = {};
  final Map<int, Completer<void>> _ranges = {};
  int? _preloadId;
  VideoCacheKey? _preloadCacheKey;
  int _preloadSize = 0, _preloadLimit = 0, _preloadGeneration = 0;
  bool _preloadPaused = false;
  Future<void>? _preloadWork;
  String? _warmingVideoKey;
  Future<ByteRange?>? _startupDownload;
  final _errors = StreamController<String>.broadcast();
  Stream<String> get errors => _errors.stream;
  final _expired = StreamController<Track>.broadcast();
  Stream<Track> get expiredReferences => _expired.stream;
  int _sequence = 0;
  int _sourceGeneration = 0;
  bool _closing = false, _acceptReads = true;
  bool get hasActiveSource => _tracks.isNotEmpty;
  bool get hasPreload => _preloadId != null && !_preloadPaused;
  bool isPreloading(int fileId) => _preloadId == fileId;
  bool isStreaming(int fileId) =>
      _tracks.values.any((track) => track.fileId == fileId);

  Future<Uri> uri(Track track, {bool warmStart = false}) async {
    _refreshAccount();
    final account = _accountGeneration;
    if (track.fileId == null || track.size <= 0) {
      throw StateError(
        'Telegram file size is unavailable. Refresh the Library.',
      );
    }
    final generation = ++_sourceGeneration;
    if (_interruption case final pending?) await pending;
    if (_closing || generation != _sourceGeneration || account != jobs?.generation) {
      throw StateError('Playback request superseded');
    }
    if (_server == null) {
      await (_starting ??= _start().whenComplete(() => _starting = null));
    }
    if (_closing || generation != _sourceGeneration || account != jobs?.generation) {
      throw StateError('Playback request superseded');
    }
    if (isPreloading(track.fileId!)) {
      _preloadId = null;
      _preloadCacheKey = null;
      _preloadGeneration++;
    } else {
      unawaited(preload(null));
    }
    final cleanup = _stopDownloads();
    // Video has a separate disk cache, and cleanup for an unrelated TDLib
    // file does not need to hold up the first read of the new episode.
    if (videoCache == null) {
      await cleanup;
    } else {
      await _fileCleanups[track.fileId];
    }
    if (_closing || generation != _sourceGeneration || account != jobs?.generation) {
      throw StateError('Playback request superseded');
    }
    final key = '${++_sequence}';
    // Old URLs expire when another item is opened; this bounds metadata retention.
    _tracks.clear();
    _tracks[key] = track;
    _acceptReads = true;
    if (videoCache case final cache? when warmStart) {
      _warmingVideoKey = key;
      unawaited(_warmVideoStart(track, key, cache));
    }
    return Uri.parse('http://127.0.0.1:${_server!.port}/$_token/$key');
  }

  Future<void> _warmVideoStart(
    Track track,
    String sourceKey,
    VideoStreamCache cache,
  ) async {
    try {
      final id = track.fileId!;
      final limit = min(_videoWindow, track.size);
      final key = cache.keyFor(track);
      if (await cache.preloadedPrefix(key, limit) > 0) return;
      final offset = await cache.contiguousPrefix(key, limit);
      if (_warmingVideoKey != sourceKey || _accountGeneration != jobs?.generation || offset >= limit) return;
      final downloaded = await _downloaded(id, offset);
      // Preserve bytes already held by TDLib and let the first GET take over
      // if it arrived while we were checking the cache.
      if (_warmingVideoKey != sourceKey || downloaded > 0) return;
      _startupDownload = _download(
        id, offset, limit - offset,
        active: () => _warmingVideoKey == sourceKey && _accountGeneration == jobs?.generation,
      ).then<ByteRange?>(
        (_) => ByteRange(offset, limit - 1),
        onError: (Object _) => null,
      );
    } catch (_) {
      // The foreground reader can still open the file.
    }
  }

  /// TDLib takes a byte budget. Use the average bitrate for ten seconds,
  /// with a small fallback for unknown runtimes and a fixed disk budget.
  Future<void> preload(Track? track, {Duration? duration}) {
    _refreshAccount();
    final runtime = duration ?? track?.duration ?? Duration.zero;
    final size = track?.size ?? 0;
    final estimate = runtime > Duration.zero
        ? size * 10000000 ~/ runtime.inMicroseconds
        : 1024 * 1024;
    final limit = min(
      min(VideoStreamCache.maxPreloadBytes, size),
      max(1, estimate),
    );
    final id = _closing || limit <= 0 ? null : track?.fileId;
    final cacheKey = id == null || track == null
        ? null
        : videoCache?.keyFor(track);
    if (id == _preloadId &&
        (id == null ||
            limit == _preloadLimit &&
                size == _preloadSize &&
                cacheKey == _preloadCacheKey)) {
      return _preloadWork ?? Future<void>.value();
    }
    final previous = _preloadId;
    _preloadId = id;
    _preloadCacheKey = cacheKey;
    _preloadSize = size;
    _preloadLimit = limit;
    return _updatePreload(previous == id ? null : previous);
  }

  Future<void> pausePreload(bool paused) {
    if (_preloadPaused == paused) return Future<void>.value();
    _preloadPaused = paused;
    return _preloadId == null ? Future<void>.value() : _updatePreload(null);
  }

  Future<void> _updatePreload(int? release) {
    final id = _preloadId, limit = _preloadLimit;
    final cacheKey = _preloadCacheKey;
    final generation = ++_preloadGeneration;
    final account = _accountGeneration;
    final pending = _preloadWork;
    final cleanup = release == null
        ? null
        : _releaseBuffer(release, after: pending);
    bool current(int fileId) =>
        generation == _preloadGeneration && account == jobs?.generation &&
        !_closing && !isStreaming(fileId);
    late final Future<void> work;
    work =
        () async {
          await pending;
          await cleanup;
          if (id == null || !current(id)) return;
          await _fileCleanups[id];
          if (!current(id)) return;
          try {
            if (_preloadPaused) {
              if (cancelPreload case final cancel?) {
                await cancel(id);
              } else {
                await _cancelDownload(id);
              }
              return;
            }
            final cache = videoCache;
            if (cache != null && cacheKey != null) {
              await _persistPreload(
                cache,
                cacheKey,
                id,
                limit,
                () => current(id),
              );
              return;
            }
            final start = max(0, await _downloaded(id, 0));
            if (current(id) && start < limit) {
              await _download(id, start, limit - start, priority: 2, active: () => current(id));
            }
          } catch (_) {
            // Foreground playback can still open the next video.
          }
        }().whenComplete(() {
          if (identical(_preloadWork, work)) _preloadWork = null;
        });
    return _preloadWork = work;
  }

  Future<void> _persistPreload(
    VideoStreamCache cache,
    VideoCacheKey key,
    int id,
    int limit,
    bool Function() current,
  ) async {
    var offset = await cache.preloadedPrefix(key, limit);
    var availableEnd = offset;
    var requested = false;
    final stall = Stopwatch()..start();
    while (current() && offset < limit && stall.elapsed < stallTimeout) {
      final count = min(
        limit - offset,
        VideoStreamCache.pageSize - offset % VideoStreamCache.pageSize,
      );
      // A previous play may already have part of this video on disk.
      var bytes = await cache.read(key, offset, count);
      if (!current()) return;
      if (bytes == null) {
        if (offset >= availableEnd) {
          availableEnd = offset + max(0, await _downloaded(id, offset));
          if (!current()) return;
        }
        if (availableEnd <= offset) {
          if (!requested) {
            await _download(id, offset, limit - offset, priority: 2, active: current);
            requested = true;
          } else {
            await Future<void>.delayed(const Duration(milliseconds: 150));
          }
          continue;
        }
        final length = min(count, availableEnd - offset);
        final part = await _readMedia(
          id, offset, length, preload: true, active: current,
        );
        if (!current()) return;
        bytes = _partBytes(part);
        if (bytes.length != length) return;
      }
      if (!await cache.storePreloaded(key, offset, bytes, active: current)) {
        return;
      }
      offset += bytes.length;
      stall.reset();
    }
  }

  Future<Json> _cancelDownload(int id) => request({
    '@type': 'cancelDownloadFile',
    'file_id': id,
    'only_if_pending': false,
  });

  Future<int> _downloaded(int id, int offset) async {
    final result = await request({
      '@type': 'getFileDownloadedPrefixSize',
      'file_id': id,
      'offset': offset,
    });
    return (result['size'] as num? ?? 0).toInt();
  }

  Future<Json> _readMedia(
    int id, int offset, int count, {
    bool preload = false,
    required bool Function() active,
  }) {
    Future<Json> read() => _readPart({
      '@type': 'readFilePart',
      'file_id': id,
      'offset': offset,
      'count': count,
    });
    return jobs?.run(
      preload ? ApplicationJobKind.preload : ApplicationJobKind.stream,
      read,
      active: active,
    ) ?? read();
  }

  Future<Json> _download(
    int id, int offset, int limit, {
    int priority = 32,
    bool Function()? active,
  }) {
    Future<Json> fetch() => request({
      '@type': 'downloadFile',
      'file_id': id,
      'priority': priority,
      'offset': offset,
      'limit': limit,
      'synchronous': false,
    });
    return jobs?.run(
      priority == 2 ? ApplicationJobKind.preload : ApplicationJobKind.stream,
      fetch,
      active: active,
    ) ?? fetch();
  }

  static bool _invalidReference(Object failure) {
    if (failure is! TdException) return false;
    final message = failure.message.toLowerCase();
    return message.contains('file_reference') ||
        message.contains('file reference') ||
        message.contains('file_id') ||
        message.contains('file id');
  }

  Future<void> _start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    if (_closing) {
      await server.close(force: true);
      return;
    }
    _server = server;
    server.listen((r) => unawaited(_handle(r)));
  }

  Future<void> _handle(HttpRequest incoming) async {
    _refreshAccount();
    final account = _accountGeneration;
    final response = incoming.response;
    final segments = incoming.uri.pathSegments;
    final track = segments.length == 2 && segments[0] == _token
        ? _tracks[segments[1]]
        : null;
    if (track == null || _closing || !_acceptReads) {
      response.statusCode = HttpStatus.forbidden;
      await response.close();
      return;
    }
    if (incoming.method != 'GET' && incoming.method != 'HEAD') {
      response.statusCode = HttpStatus.methodNotAllowed;
      await response.close();
      return;
    }
    response.headers.set('Accept-Ranges', 'bytes');
    response.headers.set('Cache-Control', 'no-store');
    try {
      response.headers.contentType = ContentType.parse(track.mime);
    } on FormatException {
      response.headers.contentType = ContentType.binary;
    }
    response.headers.set('X-Content-Type-Options', 'nosniff');
    late ByteRange range;
    try {
      range = ByteRange.parse(incoming.headers.value('range'), track.size);
    } on FormatException {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set('Content-Range', 'bytes */${track.size}');
      await response.close();
      return;
    }
    response.statusCode = incoming.headers.value('range') != null
        ? HttpStatus.partialContent
        : HttpStatus.ok;
    response.contentLength = range.length;
    if (response.statusCode == HttpStatus.partialContent) {
      response.headers.set(
        'Content-Range',
        'bytes ${range.start}-${range.end}/${track.size}',
      );
    }
    if (incoming.method == 'HEAD') {
      await response.close();
      return;
    }

    final fileId = track.fileId!;
    final startupDownload = _startupDownload;
    _startupDownload = null;
    _warmingVideoKey = null;
    // A seek owns the new download offset immediately. An abandoned socket or
    // pending cache read from an old range must never hold up the new request.
    final previous = _ranges[fileId];
    if (previous != null && !previous.isCompleted) previous.complete();
    final cancelled = Completer<void>();
    _ranges[fileId] = cancelled;
    void cancel() {
      if (!cancelled.isCompleted) cancelled.complete();
    }

    var disconnected = false;
    unawaited(
      response.done.then<void>(
        (_) {
          disconnected = true;
          cancel();
        },
        onError: (Object _) {
          disconnected = true;
          cancel();
        },
      ),
    );
    bool active() =>
        !disconnected &&
        !_closing &&
        _acceptReads &&
        account == jobs?.generation &&
        !cancelled.isCompleted &&
        _ranges[fileId] == cancelled &&
        _tracks[segments[1]] != null;
    // Forward cancellation only to the pending operation. Racing every read
    // against the range's lifetime future retains completed chunk results.
    Completer<void>? pendingCancellation;
    unawaited(
      cancelled.future.then<void>((_) {
        final pending = pendingCancellation;
        if (pending != null && !pending.isCompleted) pending.complete();
      }),
    );
    Future<T> current<T>(Future<T> operation) async {
      final signal = pendingCancellation = Completer<void>();
      if (cancelled.isCompleted) signal.complete();
      try {
        return await Future.any([
          operation,
          signal.future.then<T>(
            (_) => throw StateError('Playback range superseded'),
          ),
        ]);
      } finally {
        pendingCancellation = null;
      }
    }

    try {
      final cache = videoCache;
      final cacheKey = cache?.keyFor(track);
      if (cache == null) {
        await current(_download(fileId, range.start, range.length, active: active));
      }
      var offset = range.start;
      var pendingStartup = startupDownload;
      var downloadStart = offset, downloadEnd = offset;
      var availableEnd = range.start;
      var retried = false;
      var deadline = DateTime.now().add(stallTimeout);
      final audioCheckInterval = Duration(
        milliseconds: min(2000, max(100, stallTimeout.inMilliseconds ~/ 4)),
      );
      var nextAudioCheck = DateTime.now().add(audioCheckInterval);
      Future<void> fillWindow() async {
        final length = min(_videoWindow, range.end - offset + 1);
        await current(_download(fileId, offset, length, active: active));
        downloadStart = offset;
        downloadEnd = offset + length;
      }

      Future<void> waitForBytes() async {
        final now = DateTime.now();
        if (!now.isBefore(deadline)) {
          throw TimeoutException('Telegram buffer stalled');
        }
        if (cache == null && !now.isBefore(nextAudioCheck)) {
          nextAudioCheck = now.add(audioCheckInterval);
          final file = await current(
            request({'@type': 'getFile', 'file_id': fileId})
                .timeout(deadline.difference(now)),
          );
          if (!active()) return;
          final local = file['local'] as Json?;
          final downloadOffset = local?['download_offset'] as num? ?? 0;
          // Leave a slow download running if it can still reach this byte.
          // A stopped or displaced transfer needs the unread suffix.
          if (local?['is_downloading_active'] != true ||
              downloadOffset > offset) {
            await current(
              _download(
                fileId,
                offset,
                range.end - offset + 1,
              ).timeout(deadline.difference(DateTime.now())),
            );
          }
        }
        await current(Future<void>.delayed(const Duration(milliseconds: 100)));
      }

      while (offset <= range.end && active()) {
        var count = min(VideoStreamCache.pageSize, range.end - offset + 1);
        if (cache != null && cacheKey != null) {
          count = min(
            count,
            VideoStreamCache.pageSize - offset % VideoStreamCache.pageSize,
          );
          final hit = await current(
            cache.read(cacheKey, offset, count, promotePreload: active),
          );
          if (!active()) break;
          if (hit != null) {
            response.add(hit);
            await current(response.flush());
            offset += hit.length;
            deadline = DateTime.now().add(stallTimeout);
            continue;
          }
        }
        // TDLib reports a contiguous prefix. Reuse its end across video
        // cache pages within this request, and recheck after a seek or miss.
        if (cache == null || offset >= availableEnd) {
          final downloaded = await current(_downloaded(fileId, offset));
          if (!active()) break;
          availableEnd = offset + max(0, downloaded);
        }
        final available = availableEnd - offset;
        if (available <= 0 && pendingStartup != null) {
          final startup = await current(pendingStartup);
          pendingStartup = null;
          if (startup != null) {
            downloadStart = startup.start;
            downloadEnd = startup.end + 1;
          }
        }
        if (cache != null &&
            (available <= 0 &&
                    (offset < downloadStart || offset >= downloadEnd) ||
                offset >= downloadStart &&
                    offset < downloadEnd &&
                    downloadEnd < range.end + 1 &&
                    downloadEnd - offset <= 512 * 1024)) {
          await fillWindow();
          if (!active()) break;
        }
        if (available <= 0) {
          await waitForBytes();
          continue;
        }
        count = min(count, available);
        Uint8List bytes;
        try {
          final data = await current(
            _readMedia(fileId, offset, count, active: active),
          );
          if (!active()) break;
          bytes = _partBytes(data);
          if (bytes.isEmpty ||
              bytes.length > count ||
              cache != null && bytes.length != count) {
            throw const FormatException('Unexpected Telegram read length');
          }
        } catch (failure) {
          if (!active()) rethrow;
          if (cache == null) {
            if (failure is! FormatException &&
                failure is! TimeoutException &&
                !(failure is TdException &&
                    failure.code == 400 &&
                    !_invalidReference(failure))) {
              rethrow;
            }
            // The downloaded prefix can change before readFilePart runs.
            // Retry the same byte without closing the decoder's response.
            await waitForBytes();
            continue;
          }
          if (retried) rethrow;
          retried = true;
          availableEnd = offset;
          await fillWindow();
          continue;
        }
        retried = false;
        if (cache != null && cacheKey != null) {
          await current(
            cache.storeRange(cacheKey, offset, bytes, active: active),
          );
        }
        response.add(bytes);
        await current(response.flush());
        offset += bytes.length;
        final now = DateTime.now();
        deadline = now.add(stallTimeout);
        nextAudioCheck = now.add(audioCheckInterval);
      }
    } on SocketException {
      // The player closes its old request when seeking or changing tracks.
    } on HttpException {
      // A disconnected playback request must not stop the server.
    } catch (failure) {
      if (active() && !_errors.isClosed) {
        if (videoCache != null && _invalidReference(failure)) {
          _expired.add(track);
        } else {
          _errors.add('Telegram could not fill the playback buffer.');
        }
      }
    } finally {
      cancel();
      if (_ranges[fileId] == cancelled) _ranges.remove(fileId);
      try {
        await response.close();
      } catch (_) {
        /* client already disconnected */
      }
    }
  }

  Future<void> close() => _closeTask ??= _close();

  Uint8List _partBytes(Json reply) {
    final data = reply['data'];
    return data is Uint8List ? data : base64Decode(data as String);
  }

  Future<void> _close() async {
    _closing = true;
    await _applicationEvents?.cancel();
    _applicationEvents = null;
    _refreshAccount();
    try {
      await interrupt().whenComplete(stop);
    } finally {
      await Future.wait([_errors.close(), _expired.close()]);
    }
  }

  /// Unblocks the player without deleting the Telegram buffer. The next
  /// source starts a new listener after the player has released this one.
  Future<void> interrupt() =>
      _interruption ??= _interrupt().whenComplete(() => _interruption = null);

  Future<void> _interrupt() async {
    ++_sourceGeneration;
    _cancelRanges();
    try {
      if (_server == null) await _starting;
    } finally {
      final server = _server;
      _server = null;
      await server?.close(force: true);
    }
  }

  Future<void> stop({bool keepPreload = false}) async {
    ++_sourceGeneration;
    if (keepPreload) {
      unawaited(pausePreload(true));
      await _stopDownloads();
      return;
    }
    final preloadCleanup = preload(null);
    await _stopDownloads();
    await preloadCleanup;
  }

  Future<void> _stopDownloads() {
    _refreshAccount();
    final files = _tracks.values.map((t) => t.fileId).whereType<int>().toSet();
    _tracks.clear();
    _cancelRanges();
    for (final id in files) {
      if (!isPreloading(id)) _releaseBuffer(id);
    }
    return Future.wait<void>(_fileCleanups.values);
  }

  Future<void> _releaseBuffer(int id, {Future<void>? after}) =>
      _fileCleanups[id] ??= _releaseBufferAfter(id, after);

  Future<void> _releaseBufferAfter(int id, Future<void>? after) {
    final account = _accountGeneration;
    late final Future<void> cleanup;
    cleanup = (after ?? Future<void>.value()).then((_) async {
      if (account == jobs?.generation && !isStreaming(id) && !isPreloading(id)) {
        await _releaseFile(id, account);
      }
    }).whenComplete(() {
      if (identical(_fileCleanups[id], cleanup)) _fileCleanups.remove(id);
    });
    return cleanup;
  }

  Future<void> _releaseFile(int id, int? account) async {
    if (releaseAudio case final release?) {
      try {
        await release(id);
      } catch (_) {
        // The Telegram session may have closed.
      }
      return;
    }
    for (final operation in [
      {'@type': 'cancelDownloadFile', 'file_id': id, 'only_if_pending': false},
      {'@type': 'deleteFile', 'file_id': id},
    ]) {
      if (account != jobs?.generation) return;
      try {
        await request(operation);
      } catch (_) {
        // Startup cleanup retries files left after disconnection.
      }
    }
  }

  void endVideoReads() {
    _acceptReads = false;
    _cancelRanges();
  }

  void _cancelRanges() {
    _warmingVideoKey = null;
    _startupDownload = null;
    for (final cancelled in _ranges.values) {
      if (!cancelled.isCompleted) cancelled.complete();
    }
    _ranges.clear();
  }
}
