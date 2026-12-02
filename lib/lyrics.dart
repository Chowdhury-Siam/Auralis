import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'storage.dart';
import 'lyrics_translation.dart';
import 'translation_usage.dart';
import 'deepl_api.dart';
import 'media_cache.dart';
import 'lyrics_added_translation.dart';
import 'json_processing.dart';

class LyricLine {
  const LyricLine(this.time, this.text);
  final Duration time;
  final String text;
}

class Lyrics {
  const Lyrics(
    this.plain,
    this.lines, {
    this.instrumental = false,
    this.online = false,
    this.embedded = false,
    this.imported = false,
    this.provider,
  });
  final String plain;
  final String? provider;
  final List<LyricLine> lines;
  final bool instrumental, online, embedded, imported;

  String get timestampedText => lines.isEmpty
      ? plain
      : lines
            .expand((line) {
              final ms = line.time.inMilliseconds;
              final stamp =
                  '[${(ms ~/ 60000).toString().padLeft(2, '0')}:'
                  '${(ms ~/ 1000 % 60).toString().padLeft(2, '0')}.'
                  '${(ms % 1000).toString().padLeft(3, '0')}]';
              return line.text.split('\n').map((text) => '$stamp$text');
            })
            .join('\n');

  static const maxFileBytes = 256 * 1024;

  static Lyrics fromFileBytes(Uint8List bytes) {
    if (bytes.length > maxFileBytes) {
      throw const FormatException('LRC files must be 256 KiB or smaller.');
    }
    String text;
    if (bytes.length >= 2 &&
        (bytes[0] == 255 && bytes[1] == 254 ||
            bytes[0] == 254 && bytes[1] == 255)) {
      if (bytes.length.isOdd) {
        throw const FormatException('Invalid UTF-16 lyrics.');
      }
      final data = ByteData.sublistView(bytes);
      final endian = bytes[0] == 255 ? Endian.little : Endian.big;
      text = String.fromCharCodes([
        for (var i = 2; i < bytes.length; i += 2) data.getUint16(i, endian),
      ]);
    } else {
      text = utf8.decode(bytes);
    }
    final lyrics = parse(
      text
          .replaceFirst('\uFEFF', '')
          .replaceAll('\r\n', '\n')
          .replaceAll('\r', '\n'),
      imported: true,
    );
    if (lyrics.plain.isEmpty && lyrics.lines.isEmpty) {
      throw const FormatException('The selected file has no lyrics.');
    }
    return lyrics;
  }

  static Lyrics parse(
    String text, {
    String? plain,
    bool online = false,
    bool embedded = false,
    bool imported = false,
    bool instrumental = false,
    String? provider,
  }) {
    if (text.length > 256 * 1024 || (plain?.length ?? 0) > 256 * 1024) {
      throw const FormatException('Lyrics are too long.');
    }
    final rows = text.split(RegExp(r'\r?\n'));
    if (rows.length > 2000) {
      throw const FormatException('Too many lyric lines.');
    }
    final offsetTag = RegExp(
      r'\[offset:([+-]?\d+)\]',
      caseSensitive: false,
    ).firstMatch(text);
    final offset = int.tryParse(offsetTag?[1] ?? '') ?? 0;
    final stamp = RegExp(r'\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]');
    final byTime = <Duration, List<String>>{};
    var lineCount = 0;
    final wordStamp = RegExp(r'<\d+:\d+(?:\.\d+)?>');
    for (final row in rows) {
      final times = stamp.allMatches(row).toList();
      final words = row.replaceAll(stamp, '').replaceAll(wordStamp, '').trim();
      for (final time in times) {
        final seconds = int.parse(time[2]!);
        if (seconds >= 60) continue;
        final fraction = (time[3] ?? '').padRight(3, '0');
        final ms =
            int.parse(time[1]!) * 60000 +
            seconds * 1000 +
            int.parse(fraction) +
            offset;
        final timeKey = Duration(
          milliseconds: ms.clamp(0, 24 * 60 * 60 * 1000),
        );
        byTime.putIfAbsent(timeKey, () => []).add(words);
        if (++lineCount > 2000) {
          throw const FormatException('Too many lyric lines.');
        }
      }
    }
    // Stable ordering preserves simultaneous translation/original lines.
    final times = byTime.keys.toList()..sort();
    final grouped = <LyricLine>[
      for (final time in times)
        LyricLine(time, byTime[time]!.join('\n').trim()),
    ];
    final fallback = grouped.isEmpty
        ? rows
              .where(
                (row) => !RegExp(
                  r'^\s*\[[a-z]+:.*\]\s*$',
                  caseSensitive: false,
                ).hasMatch(row),
              )
              .join('\n')
              .trim()
        : grouped.map((line) => line.text).join('\n');
    return Lyrics(
      (plain?.trim().isNotEmpty ?? false) ? plain!.trim() : fallback,
      grouped,
      provider: provider,
      online: online,
      embedded: embedded,
      imported: imported,
      instrumental: instrumental,
    );
  }

  int activeAt(Duration position) {
    var low = 0, high = lines.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (lines[mid].time <= position) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low - 1;
  }
}

enum LyricsSearchBy { title, artist }

typedef LyricsSearchMatch = ({
  String title,
  String artist,
  String album,
  Duration? duration,
  Lyrics lyrics,
});

/// Bounded memory and optional device cache, with sequential online fallbacks.
class LyricsRepository extends ChangeNotifier {
  LyricsRepository({
    HttpClient Function()? createClient,
    this.cache,
    this.localCache,
    this.preferences,
    this.deepL,
    this.usage,
  }) : _createClient = createClient ?? HttpClient.new;
  final HttpClient Function() _createClient;
  final MediaCache Function()? cache;
  final MediaCache? localCache;
  final AppSettings? preferences;
  final DeepLApi? deepL;
  final TranslationUsage? usage;
  MediaCache? _cacheFor(Track track) =>
      track.localUri == null ? cache?.call() : localCache ?? cache?.call();
  final _translations = <Object, Lyrics>{};
  final _translationJobs = <Object, Future<Lyrics>>{};
  final _translationReaders = <Object, Set<bool Function()>>{};
  final _addedTranslations = <Object, ({String text, Lyrics lyrics})>{};
  Object _addedTranslationKey(Track track, Lyrics source) =>
      (_key(track), source.timestampedText);
  Lyrics? addedTranslation(Track track, Lyrics source) =>
      _addedTranslations[_addedTranslationKey(track, source)]?.lyrics;

  Future<Lyrics> addTranslation(Track track, Lyrics source, String text) async {
    if (_closed || !identical(cached(track), source)) {
      throw StateError(
        'The original lyrics changed. Open this song and try again.',
      );
    }
    final result = addLyricsTranslation(source, text);
    _addedTranslations[_addedTranslationKey(track, source)] = (
      text: text,
      lyrics: result,
    );
    if (_addedTranslations.length > 32) {
      _addedTranslations.remove(_addedTranslations.keys.first);
    }
    final writing = persist(track, source);
    notifyListeners();
    await writing;
    return result;
  }

  String? get selectedDeepLKeyId =>
      preferences?.translationFirst == TranslationSource.deepL ||
          preferences?.translationFallback == TranslationSource.deepL
      ? deepL?.selectedId
      : null;

  Object _translationKey(Track track, Lyrics source) => (
    _key(track),
    source,
    preferences?.translationFirst ?? TranslationSource.google,
    preferences == null
        ? TranslationSource.myMemory
        : preferences!.translationFallback,
    preferences?.translationDirection ?? TranslationDirection.japaneseEnglish,
    selectedDeepLKeyId,
  );
  Lyrics? translated(Track track, Lyrics source) =>
      addedTranslation(track, source) ??
      _translations[_translationKey(track, source)];
  late final _translator = LyricsTranslator(
    createClient: _createClient,
    cache: cache,
    localCache: localCache,
    deepL: deepL,
    usage: usage,
  );
  // Legacy API name retained; the default direction now auto-detects any language.
  Future<Lyrics> translateJapanese(
    Track track,
    Lyrics source, {
    required bool Function() active,
  }) {
    final key = _translationKey(track, source);
    if (addedTranslation(track, source) case final saved?) {
      return Future.value(saved);
    }
    if (_translations[key] case final saved?) return Future.value(saved);
    final readers = _translationReaders.putIfAbsent(key, () => {});
    readers.add(active);
    bool stillNeeded() =>
        !_closed &&
        identical(_translationReaders[key], readers) &&
        readers.any((reader) => reader()) &&
        (cached(track) == null || identical(cached(track), source));
    if (_translationJobs[key] case final pending?) return pending;
    late final Future<Lyrics> job;
    job = _translator
        .translate(
          track,
          source,
          active: stillNeeded,
          first: preferences?.translationFirst ?? TranslationSource.google,
          fallback: preferences == null
              ? TranslationSource.myMemory
              : preferences!.translationFallback,
          direction:
              preferences?.translationDirection ??
              TranslationDirection.japaneseEnglish,
        )
        .then((result) {
          if (stillNeeded()) {
            _translations[key] = result;
            if (_translations.length > 32) {
              _translations.remove(_translations.keys.first);
            }
            notifyListeners();
          }
          return result;
        })
        .whenComplete(() {
          if (identical(_translationJobs[key], job)) {
            _translationJobs.remove(key);
            _translationReaders.remove(key);
          }
        });
    return _translationJobs[key] = job;
  }

  Future<Lyrics?> prepare(
    Track track, {
    required bool Function() active,
    Future<Lyrics?> Function(Track)? loadEmbedded,
  }) async {
    Lyrics? result = await loadCached(track);
    if (!active() || _closed) return null;
    if (result == null && loadEmbedded != null) {
      try {
        result = await loadEmbedded(track);
      } catch (_) {
        /* Continue online. */
      }
      if (!active() || _closed) return null;
      result = cached(track) ?? result;
      if (result != null &&
          !result.instrumental &&
          result.plain.trim().isEmpty &&
          !result.lines.any((line) => line.text.trim().isNotEmpty)) {
        result = null;
      }
      if (result != null) unawaited(save(track, result));
    }
    result ??= await find(track);
    if (!active() || _closed || result == null) return null;
    if (preferences?.automaticTranslation != false &&
        LyricsTranslator.supports(
          result,
          direction:
              preferences?.translationDirection ??
              TranslationDirection.japaneseEnglish,
        )) {
      try {
        await translateJapanese(track, result, active: active);
      } catch (_) {
        /* Originals remain available. */
      }
    }
    return result;
  }

  Future<Lyrics?> loadCached(Track track) async {
    if (cached(track) case final value?) return value;
    final generation = _cacheGeneration;
    final key = _key(track);
    final pending = _pending[key];
    final saved = await _readSavedLyrics(track);
    if (_closed || generation != _cacheGeneration || _key(track) != key) {
      return null;
    }
    if (saved != null &&
        cached(track) == null &&
        identical(_pending[key], pending)) {
      _cache.remove(key);
      _cache[key] = saved;
      if (_cache.length > 32) _cache.remove(_cache.keys.first);
    }
    return cached(track);
  }

  Future<bool> hasSavedLyrics(Track track) async =>
      await _readSavedLyrics(track) != null;

  Future<Lyrics?> _readSavedLyrics(Track track) async {
    final disk = _cacheFor(track);
    final generation = _cacheGeneration;
    final bytes = await disk?.read(track, 'lyrics', 2 * 1024 * 1024);
    if (bytes == null ||
        _closed ||
        generation != _cacheGeneration ||
        _cacheFor(track)?.directory?.path != disk?.directory?.path) {
      return null;
    }
    try {
      final data = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final lines = (data['lines'] as List)
          .map(
            (v) =>
                LyricLine(Duration(milliseconds: v[0] as int), v[1] as String),
          )
          .toList();
      if (lines.length > 2000) return null;
      final result = Lyrics(
        data['plain'] as String,
        lines,
        provider: data['provider'] is String
            ? data['provider'] as String
            : null,
        instrumental: data['instrumental'] == true,
        online: data['online'] == true,
        embedded: data['embedded'] == true,
        imported: data['imported'] == true,
      );
      if (data['addedTranslation'] case final String text) {
        // Bad optional translation data must not invalidate original lyrics.
        try {
          final bilingual = addLyricsTranslation(result, text);
          _addedTranslations[_addedTranslationKey(track, result)] = (
            text: text,
            lyrics: bilingual,
          );
          if (_addedTranslations.length > 32) {
            _addedTranslations.remove(_addedTranslations.keys.first);
          }
        } on FormatException {
          // Keep the original.
        }
      }
      return result.instrumental ||
              result.plain.trim().isNotEmpty ||
              result.lines.any((line) => line.text.trim().isNotEmpty)
          ? result
          : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> persist(Track track, Lyrics value) async {
    await _cacheFor(track)?.write(
      track,
      'lyrics',
      utf8.encode(
        jsonEncode({
          'plain': value.plain,
          'provider': value.provider,
          'lines': [
            for (final line in value.lines)
              [line.time.inMilliseconds, line.text],
          ],
          'instrumental': value.instrumental,
          'online': value.online,
          'embedded': value.embedded,
          'imported': value.imported,
          if (_addedTranslations[_addedTranslationKey(track, value)]
              case final added?)
            'addedTranslation': added.text,
        }),
      ),
    );
  }

  int _cacheGeneration = 0;
  final _cache = <String, Lyrics?>{};
  final _pending = <String, Object>{};
  final _lookups = <Object, Future<Lyrics?>>{};
  final _clients = <HttpClient>{};
  bool _closed = false;
  String _key(Track track) => jsonEncode([
    _cacheFor(track)?.directory?.path,
    track.id,
    track.size,
    track.title,
    track.artist,
    track.duration.inSeconds,
  ]);
  bool contains(Track track) => _cache.containsKey(_key(track));
  Lyrics? cached(Track track) => _cache[_key(track)];
  Future<void> save(Track track, Lyrics? lyrics) async {
    if (_closed) return;
    _pending.remove(_key(track));
    _cache.remove(_key(track));
    _cache[_key(track)] = lyrics;
    if (_cache.length > 32) _cache.remove(_cache.keys.first);
    final writing = lyrics == null ? null : persist(track, lyrics);
    notifyListeners();
    await writing;
  }

  Future<Lyrics?> find(Track track, {bool refresh = false}) {
    final key = (
      _key(track),
      preferences?.lyricsFirst,
      preferences?.lyricsFallback,
    );
    if (!refresh && _lookups[key] != null) return _lookups[key]!;
    late final Future<Lyrics?> job;
    job = _find(track, refresh: refresh).whenComplete(() {
      if (identical(_lookups[key], job)) _lookups.remove(key);
    });
    return _lookups[key] = job;
  }

  Future<List<LyricsSearchMatch>> search(
    Track track,
    LyricsSearchBy by, {
    String? query,
  }) async {
    if (_closed) throw StateError('Lyrics lookup is closed.');
    query = (query ?? (by == LyricsSearchBy.title ? track.title : track.artist))
        .trim();
    if (query.isEmpty || query.length > 1000) {
      throw const FormatException(
        'A song name or artist is needed for search.',
      );
    }
    final filters = by == LyricsSearchBy.title
        ? {'track_name': query}
        // LRCLIB requires q or track_name, even with an artist filter.
        : {'q': query, 'artist_name': query};
    final data = await _fetch(Uri.https('lrclib.net', '/api/search', filters));
    if (data == null) return [];
    if (data is! List) {
      throw const FormatException('Invalid LRCLIB search response.');
    }
    final matches = <LyricsSearchMatch>[];
    for (final row in data.take(20)) {
      if (row is! Map ||
          row['trackName'] is! String ||
          row['artistName'] is! String) {
        continue;
      }
      final title = (row['trackName'] as String).trim();
      final artist = (row['artistName'] as String).trim();
      if (title.isEmpty || artist.isEmpty) continue;
      Lyrics? lyrics;
      try {
        lyrics = _lrclib(row);
      } on FormatException {
        continue;
      }
      if (lyrics == null) continue;
      final album = row['albumName'];
      final seconds = row['duration'];
      matches.add((
        title: title,
        artist: artist,
        album: album is String ? album.trim() : '',
        duration: seconds is num && seconds > 0 && seconds <= 86400
            ? Duration(seconds: seconds.round())
            : null,
        lyrics: lyrics,
      ));
    }
    return matches;
  }

  Future<Lyrics?> _find(Track track, {bool refresh = false}) async {
    if (_closed) throw StateError('Lyrics lookup is closed.');
    final inMemory = refresh ? null : cached(track);
    if (inMemory != null) return inMemory;
    final title = track.title.trim(), artist = track.artist.trim();
    final scope = _cacheFor(track)?.directory?.path;
    final key = _key(track), requestId = Object();
    _pending[key] = requestId;
    bool current() =>
        !_closed &&
        identical(_pending[key], requestId) &&
        _cacheFor(track)?.directory?.path == scope;
    Lyrics? superseded() =>
        !_closed && _cacheFor(track)?.directory?.path == scope
        ? cached(track)
        : null;
    final signature = {'track_name': title, 'artist_name': artist};
    final providers = <Future<Lyrics?> Function()>[
      () async => _lrclib(
        await _fetch(
          Uri.https('lrclib.net', '/api/get', {
            ...signature,
            if (track.duration.inSeconds >= 1 &&
                track.duration.inSeconds <= 3600)
              'duration': '${track.duration.inSeconds}',
          }),
        ),
      ),
      () async => _search(
        await _fetch(Uri.https('lrclib.net', '/api/search', signature)),
        track,
      ),
      () async {
        final data = await _fetch(
          Uri(
            scheme: 'https',
            host: 'api.lyrics.ovh',
            pathSegments: ['v1', artist, title],
          ),
        );
        if (data == null) return null;
        if (data is! Map || data['lyrics'] is! String) {
          throw const FormatException('Invalid lyrics.ovh response.');
        }
        // This provider supplies plain text, so do not manufacture sync timings.
        final text = (data['lyrics'] as String).trim();
        if (text.isEmpty) return null;
        final parsed = Lyrics.parse(text, online: true, provider: 'lyrics.ovh');
        return Lyrics(
          parsed.plain,
          const [],
          online: true,
          provider: 'lyrics.ovh',
        );
      },
    ];
    var failed = false;
    try {
      if (!refresh && scope != null) {
        final saved = await loadCached(track);
        if (!current()) return superseded();
        if (saved != null) return saved;
      }
      if (title.isEmpty ||
          artist.isEmpty ||
          title.length > 1000 ||
          artist.length > 1000) {
        throw const FormatException(
          'A song title and artist are needed for lookup.',
        );
      }
      final order = preferences == null
          ? [LyricsSource.lrclib, LyricsSource.lyricsOvh]
          : [
              preferences!.lyricsFirst,
              if (preferences!.lyricsFallback != null)
                preferences!.lyricsFallback!,
            ];
      for (final lookup in [
        for (final source in order)
          if (source == LyricsSource.lrclib)
            ...providers.take(2)
          else
            providers[2],
      ]) {
        if (!current()) return superseded();
        Lyrics? result;
        try {
          result = await lookup();
        } catch (_) {
          failed = true;
        }
        if (!current()) return superseded();
        if (result != null) {
          await save(track, result);
          return !_closed && _cacheFor(track)?.directory?.path == scope
              ? cached(track) ?? result
              : null;
        }
      }
      // Unavailability is retryable and must never become a cached "not found".
      if (failed) {
        throw const HttpException(
          'Lyrics sources are unavailable. Try again later.',
        );
      }
      if (cached(track) == null) unawaited(save(track, null));
      return null;
    } finally {
      if (identical(_pending[key], requestId)) _pending.remove(key);
    }
  }

  Future<dynamic> _fetch(Uri uri) async {
    final client = _createClient();
    _clients.add(client);
    client.connectionTimeout = const Duration(seconds: 5);
    try {
      return await (() async {
        final request = await client.getUrl(uri);
        request.followRedirects = false;
        request.headers.set('Accept', 'application/json');
        request.headers.set(
          'User-Agent',
          'Auralis (https://github.com/Chowdhury-Siam/Auralis)',
        );
        final response = await request.close();
        if (response.statusCode == 404) return null;
        if (response.statusCode != 200) {
          throw const HttpException('Lyrics source unavailable.');
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response) {
          if (bytes.length + chunk.length > 512 * 1024) {
            throw const FormatException('Lyrics response is too large.');
          }
          bytes.add(chunk);
        }
        return decodeJsonBytes(bytes.takeBytes());
      })().timeout(const Duration(seconds: 7));
    } finally {
      _clients.remove(client);
      client.close(force: true);
    }
  }

  static Lyrics? _lrclib(dynamic data) {
    if (data == null) return null;
    if (data is! Map ||
        (data['plainLyrics'] != null && data['plainLyrics'] is! String) ||
        (data['syncedLyrics'] != null && data['syncedLyrics'] is! String)) {
      throw const FormatException('Invalid LRCLIB response.');
    }
    final result = Lyrics.parse(
      data['syncedLyrics'] as String? ?? '',
      plain: data['plainLyrics'] as String?,
      online: true,
      instrumental: data['instrumental'] == true,
      provider: 'LRCLIB',
    );
    return result.instrumental ||
            result.plain.trim().isNotEmpty ||
            result.lines.any((line) => line.text.trim().isNotEmpty)
        ? result
        : null;
  }

  static String _matchText(String text) =>
      text.toLowerCase().replaceAll(RegExp(r'[\s\-_.:,!?/()（）「」・]+'), '');

  static Lyrics? _search(dynamic data, Track track) {
    if (data == null) return null;
    if (data is! List) {
      throw const FormatException('Invalid LRCLIB search response.');
    }
    final title = _matchText(track.title), artist = _matchText(track.artist);
    if (title.isEmpty || artist.isEmpty) return null;
    Lyrics? best;
    var bestScore = double.infinity;
    for (final row in data.take(100)) {
      if (row is! Map ||
          row['trackName'] is! String ||
          row['artistName'] is! String ||
          _matchText(row['trackName'] as String) != title ||
          _matchText(row['artistName'] as String) != artist) {
        continue;
      }
      final duration = row['duration'];
      final known = duration is num && duration.isFinite && duration > 0;
      final difference = track.duration > Duration.zero && known
          ? (duration - track.duration.inMilliseconds / 1000).abs().toDouble()
          : 0.0;
      if (difference > 5) continue;
      Lyrics? result;
      try {
        result = _lrclib(row);
      } catch (_) {
        continue;
      }
      if (result == null) continue;
      final score =
          difference * 10 +
          (track.duration > Duration.zero && !known ? 1000 : 0) +
          (result.lines.isEmpty ? 1 : 0);
      if (score < bestScore) {
        best = result;
        bestScore = score;
      }
    }
    return best;
  }

  void clearCacheMemory({required bool includeLyrics}) {
    _translator.invalidate();
    _translations.clear();
    _translationJobs.clear();
    _translationReaders.clear();
    if (includeLyrics) {
      ++_cacheGeneration;
      _addedTranslations.clear();
      _pending.clear();
      _lookups.clear();
      _cache.clear();
    }
    notifyListeners();
  }

  void close() {
    if (_closed) return;
    _translations.clear();
    _addedTranslations.clear();
    _translationJobs.clear();
    _translationReaders.clear();
    _translator.close();
    _closed = true;
    for (final client in _clients) {
      client.close(force: true);
    }
    _clients.clear();
    _pending.clear();
    _lookups.clear();
    _cache.clear();
    dispose();
  }
}
