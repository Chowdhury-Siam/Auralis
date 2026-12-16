import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'library_content.dart';

import 'package:flutter/foundation.dart';
import 'package:xml/xml.dart';

import 'models.dart';
import 'native/core.dart';
import 'storage.dart';
import 'lyrics_translation.dart';
import 'lyric_translation_plan.dart';
import 'translation_usage.dart';
import 'deepl_api.dart';
import 'media_cache.dart';
import 'lyrics_added_translation.dart';
import 'json_processing.dart';

part 'lyrics_timing.dart';

typedef LyricSegment = ({int from, int to, int start, int? end});

class LyricLine {
  const LyricLine(this.time, this.text, {this.segments = const []});
  final Duration time;
  final String text;
  final List<LyricSegment> segments;

  LyricLine withText(String value) => LyricLine(
    time,
    value,
    segments: segments.where((part) => part.to <= value.length &&
        text.substring(part.from, part.to) == value.substring(part.from, part.to)).toList(),
  );

  static List<LyricSegment> readSegments(Object? raw, String text) {
    if (raw is! List || raw.length > 512) return const [];
    final parts = <LyricSegment>[];
    for (final row in raw) {
      if (row is! List ||
          row.length != 4 ||
          row[0] is! int ||
          row[1] is! int ||
          row[2] is! int ||
          (row[3] != null && row[3] is! int)) {
        return const [];
      }
      final from = row[0] as int, to = row[1] as int, start = row[2] as int;
      final end = row[3] as int?;
      if (from < (parts.lastOrNull?.to ?? 0) ||
          to <= from ||
          to > text.length ||
          start < 0 ||
          start > 86400000 ||
          (end != null && (end <= start || end > 86400000))) {
        return const [];
      }
      parts.add((from: from, to: to, start: start, end: end));
    }
    return List.unmodifiable(parts);
  }

  static LyricLine fromRecord(List<dynamic> record) {
    final text = record[1] as String;
    return LyricLine(
      Duration(milliseconds: record[0] as int),
      text,
      segments: readSegments(record.length > 2 ? record[2] : null, text),
    );
  }
}

class Lyrics {
  const Lyrics(
    this.plain,
    this.lines, {
    this.instrumental = false,
    this.online = false,
    this.embedded = false,
    this.imported = false,
    this.edited = false,
    this.provider,
  });
  final String plain;
  final String? provider;
  final List<LyricLine> lines;
  final bool instrumental, online, embedded, imported, edited;

  static const _editMarker = '[auralis:edited]';
  String get editedTagText => '$_editMarker\n$timestampedText';
  bool get hasFineTiming => lines.any((line) =>
    line.segments.any((part) => part.start != line.time.inMilliseconds));

  String get timestampedText => lines.isEmpty
      ? plain
      : lines.expand(_encodeTimedCue).join('\n');

  static const maxFileBytes = 256 * 1024;

  static Lyrics fromFileBytes(Uint8List bytes) {
    if (bytes.length > maxFileBytes) {
      throw const FormatException('Lyrics files must be 256 KiB or smaller.');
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
    var input = text.replaceFirst('\uFEFF', '').trimLeft();
    final edited = (embedded || imported) &&
        input.split('\n').first.trim() == _editMarker;
    if (edited) input = input.substring(input.indexOf('\n') + 1).trimLeft();
    final grouped = _looksLikeTtml(input)
        ? _readTtml(input)
        : _looksLikeQrc(input)
        ? _readQrc(input)
        : _readLrc(input);
    final fallback = grouped.isEmpty
        ? input.split(RegExp(r'\r?\n'))
            .where((row) => !_lyricMetadata.hasMatch(row))
            .join('\n').trim()
        : grouped.map((line) => line.text).join('\n');
    final result = Lyrics(
      (plain?.trim().isNotEmpty ?? false) ? plain!.trim() : fallback,
      grouped,
      provider: provider,
      online: online,
      embedded: embedded,
      imported: imported,
      edited: edited,
      instrumental: instrumental,
    );
    return embedded || imported ? result.cleanSyncedTranslations() : result;
  }

  Lyrics cleanSyncedTranslations() => cleanSyncedLyricTranslations(this);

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
  late final _portable = preferences == null
      ? null
      : PortableContent(preferences!);
  final _portableVersions = <String, (String?, String?, String?)?>{};

  String? _contentId(Track track, String kind) =>
      _portable?.trackKey(kind, track);

  Future<Uint8List?> _sharedLyrics(Track track, String kind) async {
    final id = _contentId(track, kind);
    if (id == null) return null;
    return _portable?.read(id);
  }

  String _lyricsKind(Track track, Lyrics value) =>
      value.imported || value.edited || addedTranslation(track, value) != null
      ? 'lyrics'
      : 'lyricsCache';

  String? _nativeLyricsId(Track track) {
    final digest = preferences?.localMediaLinks[track.id];
    return track.localUri == null || digest == null
        ? null : PortableContent.key('nativeLocalLyrics', digest);
  }

  (String?, String?, String?)? _sharedVersion(Track track) {
    final edited = _contentId(track, 'lyrics');
    final cached = _contentId(track, 'lyricsCache');
    final native = _nativeLyricsId(track);
    final revisions = (
      edited == null ? null : _portable?.revision(edited, complete: true),
      cached == null ? null : _portable?.revision(cached, complete: true),
      native == null ? null : _portable?.revision(native, complete: true),
    );
    return revisions == (null, null, null) ? null : revisions;
  }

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
    jobs: preferences?.application?.jobs,
    createClient: _createClient,
    cache: cache,
    localCache: localCache,
    deepL: deepL,
    usage: usage,
    portable: _portable,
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
      if (result != null) {
        unawaited(
          save(track, result).catchError((Object _) {
            debugPrint('Could not cache the embedded lyrics.');
          }),
        );
      }
    }
    result ??= await find(track);
    if (!active() || _closed || result == null) return null;
    if (preferences?.automaticTranslation != false &&
        LyricsTranslator.supportsAutomatic(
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
    final stamp = _sharedVersion(track);
    final keyNow = _key(track);
    if (_portableVersions[keyNow] != stamp) {
      _cache.remove(keyNow);
      _portableVersions[keyNow] = stamp;
    }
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
    final value = cached(track);
    if (value != null) {
      final id = _contentId(track, _lyricsKind(track, value));
      final native = _nativeLyricsId(track);
      if (id != null && _portable?.revision(id) == null &&
          (native == null || _portable?.revision(native, complete: true) == null)) {
        await persist(track, value);
      }
    }
    return value;
  }

  Future<bool> hasLyricsOnDisk(Track track) async =>
      await _readSavedLyrics(track, diskOnly: true) != null;

  Future<Lyrics?> _readSavedLyrics(Track track, {bool diskOnly = false}) async {
    final disk = _cacheFor(track);
    final key = _key(track);
    final generation = _cacheGeneration;
    Lyrics? decode(Uint8List? bytes) {
      if (bytes == null ||
          _closed ||
          generation != _cacheGeneration ||
          _key(track) != key) {
        return null;
      }
      return _decodeSavedLyrics(track, bytes);
    }
    if (!diskOnly) {
      final edited = decode(await _sharedLyrics(track, 'lyrics'));
      if (edited != null) return edited;
    }
    final saved = decode(await disk?.read(track, 'lyrics', 2 * 1024 * 1024));
    if (diskOnly || saved?.imported == true || saved?.edited == true) return saved;
    final native = _nativeLyricsId(track);
    if (native != null) {
      final bytes = await _portable?.read(native);
      if (bytes != null && bytes.length <= Lyrics.maxFileBytes * 6 + 32 &&
          !_closed && generation == _cacheGeneration && _key(track) == key) {
        try {
          if (jsonDecode(utf8.decode(bytes)) case [final String text, final bool _]
              when utf8.encode(text).length <= Lyrics.maxFileBytes) {
            return Lyrics.fromFileBytes(Uint8List.fromList(utf8.encode(text)));
          }
        } on FormatException {
          // Keep existing Flutter lyrics if the optional extension is malformed.
        }
      }
    }
    return saved ?? decode(await _sharedLyrics(track, 'lyricsCache'));
  }

  Lyrics? _decodeSavedLyrics(Track track, Uint8List bytes) {
    try {
      final data = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      // Telegram message IDs survive media replacements. User edits follow
      // the message, but a cached provider result belongs to its recording.
      final mediaId = track.remoteFileUniqueId;
      if ((data['mediaSize'] != null && data['mediaSize'] != track.size) ||
          (mediaId != null &&
              data['mediaId'] != null &&
              data['mediaId'] != mediaId)) {
        return null;
      }
      final lines = (data['lines'] as List)
          .map((v) => LyricLine.fromRecord(v as List<dynamic>))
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
        edited: data['edited'] == true,
      ).cleanSyncedTranslations();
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

  final _pendingWrites = <Future<void>>{};

  /// Waits for both the media cache and portable content writes to settle.
  Future<void> drainWrites() async {
    while (_pendingWrites.isNotEmpty) {
      await Future.wait(_pendingWrites.toList());
    }
  }

  Future<void> persist(Track track, Lyrics value) {
    late final Future<void> write;
    write = _persist(track, value).whenComplete(() {
      _pendingWrites.remove(write);
    });
    _pendingWrites.add(write);
    return write;
  }

  Future<void> _persist(Track track, Lyrics value) async {
    final key = _key(track);
    final kind = _lyricsKind(track, value);
    final bytes = utf8.encode(
      jsonEncode({
        'plain': value.plain,
        'provider': value.provider,
        if (kind == 'lyricsCache') ...{
          'mediaSize': track.size,
          'mediaId': ?track.remoteFileUniqueId,
        },
        'lines': [
          for (final line in value.lines) [
            line.time.inMilliseconds,
            line.text,
            if (line.segments.isNotEmpty)
              [for (final token in line.segments) [token.from, token.to, token.start, token.end]],
          ],
        ],
        'instrumental': value.instrumental,
        'online': value.online,
        'embedded': value.embedded,
        'imported': value.imported,
        if (value.edited) 'edited': true,
        if (_addedTranslations[_addedTranslationKey(track, value)]
            case final added?)
          'addedTranslation': added.text,
      }),
    );
    final diskWrite = _cacheFor(track)?.write(track, 'lyrics', bytes);
    final id = _contentId(track, kind);
    await Future.wait([
      ?diskWrite,
      if (id != null && _portable != null)
        _portable.write(id, bytes).then((_) {
          if (!_closed && _key(track) == key) {
            _portableVersions[key] = _sharedVersion(track);
          }
        }),
    ]);
  }

  int _cacheGeneration = 0;
  final _cache = <String, Lyrics?>{};
  final _pending = <String, Object>{};
  final _lookups = <Object, Future<Lyrics?>>{};
  final _clients = <HttpClient>{};
  bool _closed = false;
  String _key(Track track) => jsonEncode([
    preferences?.syncState['scope'],
    _cacheFor(track)?.directory?.path,
    track.id,
    track.remoteFileUniqueId,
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
        _key(track) == key;
    Lyrics? superseded() =>
        !_closed && _key(track) == key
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
      if (!refresh && (scope != null || _portable != null)) {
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
      final fallback = preferences?.lyricsFallback;
      const wireSources = {
        'lrclib': LyricsSource.lrclib,
        'lyrics_ovh': LyricsSource.lyricsOvh,
        'japanese_catalogs': LyricsSource.japaneseCatalogs,
      };
      String? sourceCode(LyricsSource? source) => switch (source) {
        LyricsSource.lrclib => 'lrclib',
        LyricsSource.lyricsOvh => 'lyrics_ovh',
        LyricsSource.japaneseCatalogs => 'japanese_catalogs',
        null => null,
      };
      final native = preferences?.application?.query({
        'op': 'lyrics_source_order',
        'first': sourceCode(preferences?.lyricsFirst),
        'fallback': sourceCode(fallback),
      })?['sources'];
      final order = native is List
          ? native.map((source) => wireSources[source]!)
          : {
              preferences?.lyricsFirst ?? LyricsSource.lrclib,
              if (preferences == null) LyricsSource.lyricsOvh,
              ?fallback,
              if (fallback != null) LyricsSource.japaneseCatalogs,
            };
      for (final lookup in [
        for (final source in order)
          ...switch (source) {
            LyricsSource.lrclib => providers.take(2),
            LyricsSource.lyricsOvh => [providers[2]],
            LyricsSource.japaneseCatalogs => [() => _findInCatalogs(track)],
          },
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
          return !_closed && _key(track) == key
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

  final _timingLookups = <String, Future<Lyrics?>>{};
  final _automaticTimingAttempts = <String, DateTime>{};

  Future<Lyrics?> findDetailedTiming(Track track, {bool automatic = false}) {
    final key = _key(track);
    if (_closed) return Future.value(null);
    if (_timingLookups[key] case final pending?) return pending;
    final checked = _automaticTimingAttempts[key];
    final now = DateTime.now();
    if (automatic && checked != null &&
        now.difference(checked) < const Duration(minutes: 10)) {
      return Future.value(null);
    }
    _automaticTimingAttempts.remove(key);
    _automaticTimingAttempts[key] = now;
    if (_automaticTimingAttempts.length > 64) {
      _automaticTimingAttempts.remove(_automaticTimingAttempts.keys.first);
    }
    return _timingLookups[key] = _findDetailedTiming(track).whenComplete(() {
      _timingLookups.remove(key);
    });
  }

  Future<Lyrics?> _findDetailedTiming(Track track) async {
    final title = track.title.trim(), artist = track.artist.trim();
    if (title.isEmpty || artist.isEmpty || title.length > 1000 || artist.length > 1000) {
      return null;
    }
    for (final source in [
      _findInBetterLyrics,
      (Track track) => _findInCatalogs(track, detailed: true),
      (Track track) => _findInBetterLyrics(track, qrc: true),
    ]) {
      if (_closed) return null;
      try {
        final lyrics = await source(track);
        if (lyrics?.hasFineTiming == true && _fitsRecording(lyrics!, track)) return lyrics;
      } catch (_) {
        // A provider may reject unauthenticated cache misses or be temporarily unavailable.
      }
    }
    return null;
  }

  Future<Lyrics?> _findInBetterLyrics(Track track, {bool qrc = false}) async {
    final seconds = track.duration.inSeconds;
    final result = await _fetch(Uri.https(
      'api.betterlyrics.org', qrc ? '/qq/getLyrics' : '/getLyrics', {
      's': track.title.trim(),
      'a': track.artist.trim(),
      if (seconds > 0 && seconds <= 3600) 'd': '$seconds',
    }));
    if (result is! Map) return null;
    final title = result['trackName'] ?? result['name'];
    final artist = result['artistName'] ?? result['artist'];
    if (title is String && title.isNotEmpty && _catalogTitle(title) != _catalogTitle(track.title) ||
        artist is String && artist.isNotEmpty &&
        !_catalogArtists(artist).any(_catalogArtists(track.artist).contains)) {
      return null;
    }
    final duration = _catalogSeconds(result['duration']);
    if (seconds > 0 && duration != null && (seconds - duration).abs() > 5) return null;
    for (final candidate in [result['ttml'], result['qrc'], result['lrc'], result['lyrics']]) {
      if (candidate is! String || candidate.trim().isEmpty) continue;
      try {
        final parsed = Lyrics.parse(candidate, online: true,
          provider: qrc ? 'QQ Music via Better Lyrics' : 'Better Lyrics');
        if (parsed.hasFineTiming && _fitsRecording(parsed, track)) return parsed;
      } on FormatException {
        // A second format may still be present in the same answer.
      }
    }
    return null;
  }

  bool _fitsRecording(Lyrics lyrics, Track track) {
    if (track.duration <= Duration.zero) return true;
    final latest = track.duration.inMilliseconds + 5000;
    return lyrics.lines.every((line) => line.time.inMilliseconds <= latest &&
        line.segments.every((part) => (part.end ?? part.start) <= latest));
  }

  Future<Lyrics?> _findInCatalogs(Track track, {bool detailed = false}) async {
    final duration = track.duration.inSeconds;
    final json = await _fetch(
      Uri.https('api.liriqo-alfarrizi.my.id', '/v1/lyrics', {
        'title': track.title.trim(),
        'artist': track.artist.trim(),
        if (duration > 0 && duration <= 3600) 'duration': '$duration',
        if (!detailed) 'fast': '1',
      }),
    );
    if (json == null) return null;
    if (json is! Map || json['error'] != null) {
      throw const FormatException('Invalid Japanese catalog response.');
    }
    final metadata = json['metadata'] is Map
        ? json['metadata'] as Map
        : const {};
    final tracks = json['tracks'];
    final candidates = [
      if (json['primary'] case final Map primary) primary,
      if (tracks is List) ...tracks.take(12).whereType<Map>(),
    ];
    final expectedTitle = _catalogTitle(track.title);
    final expectedArtists = _catalogArtists(track.artist).toSet();
    Lyrics? lineSynced, plain;
    for (final candidate in candidates) {
      final title = candidate['title'] ?? metadata['title'];
      final artist = candidate['artist'] ?? metadata['artist'];
      if (title is! String ||
          artist is! String ||
          _catalogTitle(title) != expectedTitle ||
          !_catalogArtists(artist).any(expectedArtists.contains)) {
        continue;
      }
      final seconds = _catalogSeconds(
        candidate['duration'] ?? metadata['duration'],
      );
      if (duration > 0 && seconds != null && (seconds - duration).abs() > 5) {
        continue;
      }
      try {
        final lyrics = _catalogLyrics(candidate);
        if (lyrics?.hasFineTiming == true && _fitsRecording(lyrics!, track)) return lyrics;
        if (lyrics?.lines.isNotEmpty == true) lineSynced ??= lyrics;
        plain ??= lyrics;
      } on FormatException {
        // A malformed candidate must not hide the other catalogs' results.
      }
    }
    return lineSynced ?? plain;
  }

  static String _catalogTitle(String title) => _matchText(
    title.replaceFirst(
      RegExp(r'\s*[\(（\[]?\s*\b(?:feat|ft)\.?\s+.*$', caseSensitive: false),
      '',
    ),
  );

  static Iterable<String> _catalogArtists(String artist) => artist
      .split(RegExp(r'[,、;]|\s+\b(?:feat|ft)\.?\s+', caseSensitive: false))
      .map(_matchText)
      .where((name) => name.isNotEmpty);

  static num? _catalogSeconds(Object? value) {
    if (value is num && value.isFinite && value > 0) return value;
    if (value is! String) return null;
    final match = RegExp(r'^(\d{1,3}):(\d{2})$').firstMatch(value);
    if (match == null || int.parse(match[2]!) >= 60) return null;
    return int.parse(match[1]!) * 60 + int.parse(match[2]!);
  }

  static List<String>? _alignedCatalogText(Object? value, int count) {
    final lines = value is String ? value.split('\n') : value;
    if (lines is! List || lines.length != count || !lines.every((line) => line is String)) return null;
    return lines.cast<String>().map((line) => line.trim()).toList();
  }

  static Lyrics? _catalogLyrics(Map candidate) {
    final name = candidate['upstreamProvider'] ?? candidate['lyricsSource'];
    final provider =
        name is String && name.trim().isNotEmpty && name.length <= 80
        ? '$name via LiriQo'
        : 'LiriQo';
    final plain = candidate['plain'];
    final timed = candidate['timed'];
    if (timed is List &&
        timed.length <= 2000 &&
        candidate['syncLevel'] != 'plain') {
      final groups = <int, List<LyricLine>>{};
      final translations = _alignedCatalogText(candidate['translation'], timed.length);
      final romanizations = _alignedCatalogText(candidate['romanization'], timed.length);
      for (final (index, value) in timed.indexed) {
        if (value is! Map) continue;
        final start = value['start'], text = value['text'];
        if (start is! num ||
            !start.isFinite ||
            start < 0 ||
            start > 86400000 ||
            text is! String) {
          continue;
        }
        final original = text.trim();
        final wordGroups = candidate['words'];
        final lineId = value['id'];
        final rawWords = value['syllables'] ?? value['words'] ??
            (wordGroups is Map ? wordGroups['$lineId'] ?? wordGroups['$index'] :
             wordGroups is List
                ? wordGroups.elementAtOrNull(lineId is int && lineId >= 0 ? lineId : index) ??
                  wordGroups.elementAtOrNull(index)
                : null);
        final segments = <List<int?>>[];
        var cursor = 0;
        if (rawWords is List && rawWords.length <= 512) {
          for (final word in rawWords.whereType<Map>().expand((word) =>
              word['syllables'] is List ? (word['syllables'] as List).take(512).whereType<Map>()
                : [word]).take(512)) {
            final fragment = word['text'] ?? word['word'];
            final fromMs = word['start'];
            final explicitEnd = word['end'];
            final duration = word['duration'];
            if (fragment is! String || fragment.trim().isEmpty ||
                fromMs is! num || !fromMs.isFinite || fromMs < start || fromMs >= _maxLyricTime) {
              continue;
            }
            final from = original.indexOf(fragment.trim(), cursor);
            if (from < 0) continue;
            final toMs = explicitEnd is num ? explicitEnd :
                duration is num ? fromMs + duration : null;
            cursor = from + fragment.trim().length;
            final begin = fromMs.round();
            final end = toMs?.isFinite == true ? toMs!.round() : null;
            segments.add([from, cursor, begin,
              end != null && end > begin && end <= _maxLyricTime ? end : null]);
          }
        }
        final supplements = <String>{
          if (value['romanization'] case final String text) text.trim(),
          if (romanizations?[index] case final String text) text,
          if (value['translation'] case final String text) text.trim(),
          if (translations?[index] case final String text) text,
        }..removeAll(['', original]);
        groups.putIfAbsent(start.round(), () => []).add(LyricLine(
          Duration(milliseconds: start.round()),
          [original, ...supplements].join('\n'),
          segments: LyricLine.readSegments(segments, original),
        ));
      }
      final lines = _groupCues(groups.values.expand((group) => group));
      final text = lines.map((line) => line.text).join('\n').trim();
      if (text.isNotEmpty && text.length <= Lyrics.maxFileBytes) {
        return Lyrics(text, lines, online: true, provider: provider);
      }
    }
    final lrc = candidate['ttml'] ?? candidate['qrc'] ?? candidate['lrc'];
    final result = Lyrics.parse(
      lrc is String ? lrc : '',
      plain: plain is String ? plain : null,
      online: true,
      provider: provider,
    );
    return result.plain.trim().isEmpty ? null : result;
  }

  Future<dynamic> _fetch(Uri uri) {
    Future<dynamic> fetch() => _fetchLyrics(uri);
    return preferences?.application?.jobs.run(
      ApplicationJobKind.lyrics, fetch, active: () => !_closed,
    ) ?? fetch();
  }

  Future<dynamic> _fetchLyrics(Uri uri) async {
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
    _timingLookups.clear();
    _automaticTimingAttempts.clear();
    _cache.clear();
    dispose();
  }
}
