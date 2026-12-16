import 'library_content.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'cache_disk.dart';
import 'json_processing.dart';
import 'native/core.dart';
import 'package:path/path.dart' as p;
import 'storage.dart';
import 'video_episode_title.dart'
    show cleanVideoReleaseTitle, stripVideoListNumber;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;

part 'tmdb_catalogue.dart';

typedef MetadataFetch = Future<Object?> Function(
  Uri uri,
  Map<String, Object?>? body,
);

enum MetadataKind { any, anime, tvAndFilm, movie }

enum MetadataSources {
  all('All sources'),
  aniList('AniList only'),
  tmdb('TMDB only');

  const MetadataSources(this.label);
  final String label;

  bool allows(ChannelTitle? title) =>
      title != null &&
      switch (this) {
        all => true,
        aniList => title.provider == 'AniList',
        tmdb => title.provider == _tmdbProvider,
      };

  MetadataKind restrict(MetadataKind kind) => switch (this) {
    all => kind,
    aniList => MetadataKind.anime,
    tmdb => kind == MetadataKind.movie ? kind : MetadataKind.tvAndFilm,
  };
}

final _imdbTitleIdPattern = RegExp(r'^tt\d{7,12}$');

String? _imdbTitleId(String input) {
  final value = input.trim().toLowerCase();
  if (_imdbTitleIdPattern.hasMatch(value)) return value;
  final url = Uri.tryParse(value);
  if (url == null ||
      !const {'imdb.com', 'www.imdb.com', 'm.imdb.com'}.contains(url.host)) {
    return null;
  }
  final parts = url.pathSegments;
  return parts.length >= 2 &&
          parts.first == 'title' &&
          _imdbTitleIdPattern.hasMatch(parts[1])
      ? parts[1]
      : null;
}

/// Public catalogue information, independent of Telegram sessions and playback.
class ChannelTitle {
  const ChannelTitle({
    required this.id,
    required this.provider,
    required this.title,
    this.aliases = const [],
    this.description = '',
    this.cover,
    this.banner,
    this.genres = const [],
    this.year,
    this.status,
    this.rating,
    this.episodes,
    this.minutes,
    this.studio,
    this.nativeTitle,
    this.url,
    this.format,
  });
  final String id, provider, title, description;
  final List<String> aliases, genres;
  final String? cover, banner, status, studio, nativeTitle, url, format;
  final int? year, episodes, minutes;
  final double? rating;
  bool get isMovie => format == 'Film' || format == 'MOVIE';
  String get key => provider == _tmdbProvider && format == _TmdbMedia.tv.format
      ? '$provider:tv:$id'
      : '$provider:$id';
  Map<String, Object?> toJson() => {
    'id': id,
    'provider': provider,
    'title': title,
    'aliases': aliases,
    'description': description,
    'cover': cover,
    'banner': banner,
    'genres': genres,
    'year': year,
    'status': status,
    'rating': rating,
    'episodes': episodes,
    'minutes': minutes,
    'studio': studio,
    'nativeTitle': nativeTitle,
    'url': url,
    'format': format,
  };
  factory ChannelTitle.fromJson(Map<String, dynamic> j) => ChannelTitle(
    id: j['id'] as String,
    provider: j['provider'] as String,
    title: j['title'] as String,
    aliases: _strings(j['aliases']),
    description: j['description'] as String? ?? '',
    cover: j['cover'] as String?,
    banner: j['banner'] as String?,
    genres: _strings(j['genres']),
    year: j['year'] as int?,
    status: j['status'] as String?,
    rating: (j['rating'] as num?)?.toDouble(),
    episodes: j['episodes'] as int?,
    minutes: j['minutes'] as int?,
    studio: j['studio'] as String?,
    nativeTitle: j['nativeTitle'] as String?,
    url: j['url'] as String?,
    format: j['format'] as String?,
  );
}

List<String> _strings(Object? value) =>
    value is List ? value.whereType<String>().toList() : [];

String metadataPlainText(String value) => value
    .replaceAll(RegExp(r'<br\s*/?>|</p>', caseSensitive: false), '\n')
    .replaceAll(RegExp(r'<[^>]*>'), '')
    .replaceAll('&amp;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&apos;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&nbsp;', ' ')
    .replaceAllMapped(RegExp(r'&#(x[0-9a-fA-F]+|\d+);'), (m) {
      final s = m[1]!;
      final code = int.tryParse(
        s.startsWith('x') ? s.substring(1) : s,
        radix: s.startsWith('x') ? 16 : 10,
      );
      return code != null &&
              code <= 0x10ffff &&
              !(code >= 0xd800 && code <= 0xdfff)
          ? String.fromCharCode(code)
          : '';
    })
    .replaceAll(RegExp(r'\n{3,}'), '\n\n')
    .trim();

/// Remove release tags, retaining title words, non-Latin letters and seasons.
String cleanChannelTitle(String value, {bool ignoreListNumber = true}) {
  var s = cleanVideoReleaseTitle(
    value
        .replaceAll(RegExp(r'https?://\S+|@\w+'), ' ')
        .replaceAll(
          RegExp(
            r'\b(?:completed|ongoing|hindi|bangla|telegram|channel)\b',
            caseSensitive: false,
          ),
          ' ',
        ),
  );
  if (ignoreListNumber) s = stripVideoListNumber(s);
  s = s
      .replaceAllMapped(
        RegExp(r'\bs(?:eason)?\s*0*(\d+)\b', caseSensitive: false),
        (m) => ' season ${m[1]} ',
      )
      .replaceAllMapped(
        RegExp(r'\b(\d+)(?:st|nd|rd|th)\s+season\b', caseSensitive: false),
        (m) => ' season ${m[1]} ',
      )
      .replaceAllMapped(
        RegExp(r'\bpart\s*0*(\d+)\b', caseSensitive: false),
        (m) => ' part ${m[1]} ',
      )
      .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ')
      .toLowerCase();
  s = s.replaceAllMapped(
    RegExp(r'\b(ii|iii|iv|v|vi)\b'),
    (m) => const {'ii': '2', 'iii': '3', 'iv': '4', 'v': '5', 'vi': '6'}[m[1]]!,
  );
  s = s.replaceAllMapped(
    RegExp(r'\b(aot|snk|jjk|kny|mha|bnha|fmab|hxh|opm|csm|sao)\b'),
    (m) => const {
      'aot': 'attack on titan',
      'snk': 'shingeki no kyojin',
      'jjk': 'jujutsu kaisen',
      'kny': 'kimetsu no yaiba',
      'mha': 'my hero academia',
      'bnha': 'boku no hero academia',
      'fmab': 'fullmetal alchemist brotherhood',
      'hxh': 'hunter x hunter',
      'opm': 'one punch man',
      'csm': 'chainsaw man',
      'sao': 'sword art online',
    }[m[1]]!,
  );
  return s.replaceAll(RegExp(r'\s+'), ' ').trim();
}

class ChannelTitleMatcher {
  static double score(String channel, ChannelTitle item) =>
      _score(cleanChannelTitle(channel), item);

  static double _score(String query, ChannelTitle item) {
    if (item.provider == _tmdbProvider && item.format == _TmdbMedia.tv.format) {
      query = _tvTitleQuery(query);
    }
    if (query.isEmpty) return 0;
    var best = 0.0;
    for (final alias in [
      item.title,
      if (item.nativeTitle != null) item.nativeTitle!,
      ...item.aliases,
    ]) {
      final name = cleanChannelTitle(alias);
      if (name.isEmpty) continue;
      if (name == query) return 1;
      final qNumbers = RegExp(r'\b\d+\b')
          .allMatches(query)
          .map((m) => m[0]!)
          .toSet();
      final nNumbers = RegExp(r'\b\d+\b')
          .allMatches(name)
          .map((m) => m[0]!)
          .toSet();
      final year = RegExp(r'\b(?:19|20)\d{2}\b').firstMatch(query)?[0];
      if (year != null && item.year != null && item.year.toString() != year) {
        continue;
      }
      qNumbers.remove(year);
      nNumbers.remove(item.year?.toString());
      final implicitFirst =
          nNumbers.isEmpty && RegExp(r'\bseason 1\b').hasMatch(query);
      if (implicitFirst) qNumbers.remove('1');
      // Never assume a sequel/season when its number conflicts or is missing.
      if (qNumbers.isNotEmpty && !nNumbers.containsAll(qNumbers)) continue;
      final q =
          (implicitFirst
                  ? query.replaceAll(RegExp(r'\bseason 1\b'), '')
                  : query)
              .replaceAll(RegExp(r'\b(?:season|part|19\d{2}|20\d{2})\b'), '')
              .trim()
              .replaceAll(RegExp(r'\s+'), ' ');
      final n = name
          .replaceAll(RegExp(r'\b(?:season|part|19\d{2}|20\d{2})\b'), '')
          .trim()
          .replaceAll(RegExp(r'\s+'), ' ');
      double value;
      if (q == n) {
        value = 1;
      } else {
        final a = q.split(' ').toSet(), b = n.split(' ').toSet();
        value = 2 * a.intersection(b).length / (a.length + b.length);
        final initials = n
            .split(' ')
            .where((s) => s.isNotEmpty)
            .map((s) => s[0])
            .join();
        if (!q.contains(' ') && q.length >= 3 && q == initials) value = .9;
      }
      if (qNumbers.isEmpty && nNumbers.isNotEmpty) value *= .75;
      if (value > best) best = value;
    }
    return best;
  }

  static List<ChannelTitle> ranked(
    String query, Iterable<ChannelTitle> items, {bool useNative = true}
  ) {
    final cleaned = cleanChannelTitle(query);
    final distinct = {for (final item in items) item.key: item};
    final candidates = distinct.values.toList();
    final tvQuery = _tvTitleQuery(cleaned);
    final normalized = <String, String>{};
    String normalize(String title) {
      if (normalized[title] case final saved?) return saved;
      final value = cleanChannelTitle(title);
      if (normalized.length < 4096) normalized[title] = value;
      return value;
    }
    final scores = !useNative || candidates.length < 12
        ? null
        : NativeCore.instance?.metadataScores([
            for (final title in candidates) {
              'query': title.provider == _tmdbProvider && title.format == _TmdbMedia.tv.format
                  ? tvQuery
                  : cleaned,
              'year': ?title.year,
              'aliases': [
                normalize(title.title),
                if (title.nativeTitle case final local?) normalize(local),
                for (final name in title.aliases) normalize(name),
              ],
            },
          ]);
    final rows = [
      for (final (slot, item) in candidates.indexed)
        (item, scores?[slot] ?? _score(cleaned, item)),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    return [for (final row in rows) row.$1];
  }

  static ChannelTitle? confident(String query, List<ChannelTitle> rows) {
    if (rows.isEmpty) return null;
    final cleaned = cleanChannelTitle(query);
    final first = _score(cleaned, rows.first);
    if (first < .9) return null;
    if (rows.length > 1 && first - _score(cleaned, rows[1]) < .12) {
      return null;
    }
    return rows.first;
  }
}

class MetadataMatch {
  const MetadataMatch({
    this.selected,
    this.candidates = const [],
    this.manual = false,
    this.failed = false,
  });
  final ChannelTitle? selected;
  final List<ChannelTitle> candidates;
  final bool manual, failed;
}

/// AniList relationships help distinguish a first release from a sequel.
class AnimeEditions {
  const AnimeEditions({
    required this.hasPrequel,
    this.related = const [],
    this.prequels = const [],
    this.sequels = const [],
    this.relationTypes,
    this.stale = false,
  });

  final bool hasPrequel;
  final List<ChannelTitle> related;
  final List<String> prequels, sequels;
  // A missing map denotes an older cache with untyped related titles.
  final Map<String, String>? relationTypes;
  final bool stale;

  static bool follows(String? relation) => const {
    'PREQUEL',
    'SEQUEL',
    'SIDE_STORY',
    'PARENT',
    'SPIN_OFF',
    'SUMMARY',
    'ALTERNATIVE',
    'COMPILATION',
    'CONTAINS',
  }.contains(relation);
}

typedef TmdbCredential = ({String? token, int updatedAt});

class ChannelMetadataRepository {
  ChannelMetadataRepository(
    this.directory, {
    MetadataFetch? fetch,
    this.portable,
    this._tmdbVault,
    DateTime Function()? now,
    HttpClient Function()? createHttpClient,
    this.thumbnailScope,
    this.jobs,
    this.artworkDiskBytes = const int.fromEnvironment(
      'AURALIS_ARTWORK_CACHE_BYTES', defaultValue: 512 * 1024 * 1024,
    ),
    this.metadataDiskBytes = const int.fromEnvironment(
      'AURALIS_METADATA_CACHE_BYTES', defaultValue: 64 * 1024 * 1024,
    ),
  }) : _customFetch = fetch,
       _createHttpClient = createHttpClient ?? HttpClient.new,
       _now = now ?? DateTime.now;
  final Directory directory;
  final ApplicationJobs? jobs;
  final int artworkDiskBytes, metadataDiskBytes;
  final String? Function()? thumbnailScope;
  late final _artworkDisk = CacheDisk(
    Directory(p.join(directory.path, 'images')), CacheDiskKind.artwork, artworkDiskBytes,
  );
  late final _metadataDisk = CacheDisk(directory, CacheDiskKind.metadata, metadataDiskBytes);
  final MetadataFetch? _customFetch;
  final PortableContent? portable;
  final SecretVault? _tmdbVault;
  TmdbCredential _tmdbCredential = (token: null, updatedAt: 0);
  DateTime? _tmdbCredentialsChanged;
  final _tmdbChanges = ValueNotifier(0);
  Future<void> _tmdbWrites = Future.value();
  ValueListenable<int> get tmdbChanges => _tmdbChanges;
  TmdbCredential get tmdbCredential => _tmdbCredential;
  String? get _tmdbToken => _tmdbCredential.token;
  int get _tmdbRevision => _tmdbChanges.value;
  bool get tmdbConfigured => _tmdbToken != null;
  bool get canConfigureTmdb => _tmdbVault != null;

  final DateTime Function() _now;
  final HttpClient Function() _createHttpClient;
  HttpClient? _httpClient;
  HttpClient get _client =>
      _httpClient ??= _createHttpClient()
        ..connectionTimeout = const Duration(seconds: 8);
  final _identifying =
      <(int, String, int, MetadataSources), Future<MetadataMatch>>{};
  final _searching = <String, Future<List<ChannelTitle>>>{};
  final _images = <String, Future<File?>>{};
  final _artworkWorkers = List.generate(3, (_) => Future<void>.value());
  int _nextArtworkWorker = 0;
  final _thumbnailBytes = <String, Uint8List>{};
  int _thumbnailByteCount = 0;
  int _thumbnailMemoryGeneration = 0;
  static const _thumbnailBudget = 8 * 1024 * 1024;
  final _animeEditions = <int, Future<AnimeEditions?>>{};
  final _animeEditionExpiry = <int, DateTime>{};
  final _animeEditionFailures = <int, ({DateTime until, int attempts})>{};
  final _revisions = <int, int>{};
  final _blocked = <String, DateTime>{};
  final _requests = <String, Future<void>>{};
  final _inFlightRequests = <(Uri, String?, int), Future<Object?>>{};
  final _lastRequest = <String, DateTime>{};
  Future<void> _writes = Future.value();
  bool _closed = false;

  Duration get catalogueRetryDelay {
    final now = _now();
    var delay = Duration.zero;
    for (final until in _blocked.values) {
      final remaining = until.difference(now);
      if (remaining > delay) delay = remaining;
    }
    return delay;
  }

  String _hash(String s) => sha256.convert(utf8.encode(s)).toString();
  File _file(String key) => File('${directory.path}/$key.json');

  Future<void> loadTmdbToken() async {
    final stored = await _tmdbVault?.read();
    if (_closed) return;
    final value = stored?['token'];
    final at = stored?['updatedAt'];
    final updatedAt = at is int && at > 0 && at <= 8640000000000000 ? at : 0;
    _tmdbCredential = (
      token: value is String && isTmdbToken(value) ? value : null,
      updatedAt: updatedAt,
    );
    if (updatedAt > 0) {
      _tmdbCredentialsChanged = DateTime.fromMillisecondsSinceEpoch(updatedAt);
    }
  }

  Future<void> saveTmdbToken(String value) async {
    final token = value.trim().replaceFirst(
      RegExp(r'^Bearer\s+', caseSensitive: false),
      '',
    );
    if (token.isNotEmpty && !isTmdbToken(token)) {
      throw const FormatException('Enter a TMDB API Read Access Token.');
    }
    await _writeTmdbCredential(() {
      final now = _now().millisecondsSinceEpoch;
      final previous = _tmdbCredential.updatedAt;
      return (
        token: token.isEmpty ? null : token,
        updatedAt: now > previous ? now : previous + 1,
      );
    }, refresh: true);
  }

  Future<void> applyTmdbCredential(
    TmdbCredential credential, {
    required TmdbCredential ifUnchanged,
    required bool Function() active,
  }) => _writeTmdbCredential(() {
    return active() && _tmdbCredential == ifUnchanged ? credential : null;
  });

  Future<void> _writeTmdbCredential(
    TmdbCredential? Function() update, {
    bool refresh = false,
  }) {
    final operation = _tmdbWrites.then((_) async {
      if (_closed) return;
      final vault = _tmdbVault;
      if (vault == null) throw StateError('TMDB credentials are unavailable.');
      final next = update();
      if (next == null || next == _tmdbCredential) return;
      await vault.write({'token': ?next.token, 'updatedAt': next.updatedAt});
      if (_closed) return;
      final tokenChanged = _tmdbToken != next.token;
      _tmdbCredential = next;
      if (refresh || tokenChanged) {
        _tmdbCredentialsChanged = _now();
        _blocked.remove(_tmdbHost);
        _tmdbChanges.value++;
      }
    });
    _tmdbWrites = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<Map<String, dynamic>?> _read(String key) async {
    try {
      final shared = key.startsWith('channel-')
          ? await portable?.read(PortableContent.key('metadata', key))
          : null;
      final file = _file(key);
      final decoded = await decodeJsonBytes(shared ?? await file.readAsBytes())
          as Map<String, dynamic>;
      if (shared == null) _metadataDisk.hit(file);
      return decoded;
    } catch (_) {
      return null;
    }
  }

  Future<void> _write(String key, Map<String, Object?> value) {
    final operation = _writes.then((_) async {
      if (_closed) return;
      try {
        final file = _file(key);
        final bytes = utf8.encode(jsonEncode(value));
        if (!await CacheDisk.writeNative(file, bytes)) {
          await atomicWrite(file, bytes);
        }
        _metadataDisk.stored(file, bytes.length);
      } catch (_) {
        /* Metadata cache failure must never interrupt videos. */
      }
    });
    _writes = operation;
    return operation;
  }

  Future<Object?> _request(Uri uri, [Map<String, Object?>? body]) async {
    if (_closed) throw StateError('Metadata closed');
    if (_customFetch != null) return _customFetch(uri, body);
    final encoded = body == null ? null : jsonEncode(body);
    final key = (uri, encoded, uri.host == _tmdbHost ? _tmdbRevision : 0);
    if (_inFlightRequests[key] case final pending?) return pending;
    Future<Object?> fetch() => _requestProvider(uri, encoded);
    final pending = jobs?.run(
      ApplicationJobKind.metadata, fetch,
      active: () => !_closed && (uri.host != _tmdbHost || key.$3 == _tmdbRevision),
    ) ?? fetch();
    _inFlightRequests[key] = pending;
    try {
      return await pending;
    } finally {
      if (identical(_inFlightRequests[key], pending)) _inFlightRequests.remove(key);
    }
  }

  Future<Object?> _requestProvider(Uri uri, String? body) {
    final host = uri.host;
    final needsToken = host == _tmdbHost;
    final completer = Completer<Object?>();
    _requests[host] = (_requests[host] ?? Future.value()).then((_) async {
      try {
        if (_closed) throw StateError('Metadata closed');
        if (_blocked[host]?.isAfter(_now()) == true) {
          throw const HttpException('Catalogue rate limited');
        }
        final last = _lastRequest[host];
        if (last != null) {
          final delay =
              Duration(
                milliseconds: host == 'graphql.anilist.co' ? 2100 : 300,
              ) -
              _now().difference(last);
          if (delay > Duration.zero) await Future<void>.delayed(delay);
        }
        if (_closed) throw StateError('Metadata closed');
        final token = needsToken ? _tmdbToken : null;
        if (needsToken && token == null) {
          throw const TmdbTokenRequired();
        }
        _lastRequest[host] = _now();
        final request = await _client.openUrl(
          body == null ? 'GET' : 'POST',
          uri,
        );
        request.headers.set(
          HttpHeaders.userAgentHeader,
          'Auralis/1.0 (https://github.com/Chowdhury-Siam/Auralis)',
        );
        if (token != null) {
          request.followRedirects = false;
          request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        }
        if (body != null) {
          request.headers.contentType = ContentType.json;
          request.write(body);
        }
        final response = await request.close().timeout(
          const Duration(seconds: 10),
        );
        final rateLimitReached =
            response.statusCode == 429 ||
            host == 'graphql.anilist.co' &&
                response.headers.value('x-ratelimit-remaining') == '0';
        if (rateLimitReached) {
          final retry = response.headers.value('retry-after');
          final seconds = int.tryParse(retry ?? '');
          final reset = int.tryParse(
            response.headers.value('x-ratelimit-reset') ?? '',
          );
          DateTime? retryAt;
          if (seconds != null && seconds >= 0 && seconds <= 31536000) {
            retryAt = _now().add(Duration(seconds: seconds));
          } else if (retry != null) {
            try {
              retryAt = HttpDate.parse(retry);
            } catch (_) {
              // Use the provider cooldown below if the header cannot be read.
            }
          }
          if (reset != null && reset > 0 && reset < 8640000000000) {
            final resetAt = DateTime.fromMillisecondsSinceEpoch(reset * 1000);
            if (retryAt == null || resetAt.isAfter(retryAt)) retryAt = resetAt;
          }
          final minimum = _now().add(const Duration(seconds: 1));
          _blocked[host] = retryAt == null
              ? _now().add(const Duration(minutes: 1))
              : retryAt.isBefore(minimum)
              ? minimum
              : retryAt;
        } else if (needsToken &&
            token == _tmdbToken &&
            (response.statusCode == 401 || response.statusCode == 403)) {
          _blocked[host] = _now().add(const Duration(minutes: 5));
        }
        if (response.statusCode != 200) {
          await response.timeout(const Duration(seconds: 10)).drain<void>();
          if (needsToken &&
              (response.statusCode == 401 || response.statusCode == 403)) {
            throw const TmdbTokenRejected();
          }
          throw HttpException('Catalogue unavailable (${response.statusCode})');
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response.timeout(
          const Duration(seconds: 10),
        )) {
          bytes.add(chunk);
          if (bytes.length > 4 * 1024 * 1024) {
            throw const FormatException('Catalogue response too large');
          }
        }
        completer.complete(await decodeJsonBytes(bytes.takeBytes()));
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  String _searchQuery(String query, MetadataKind kind) =>
      (kind == MetadataKind.anime
          ? null
          : _tmdbQuery(query) ?? _imdbTitleId(query)) ??
      cleanChannelTitle(query);

  String _searchFileKey(
    String query,
    MetadataKind kind, {
    bool legacy = false,
  }) {
    final catalogue = kind == MetadataKind.anime
        ? 'anime'
        : '${kind.name}-tmdb${legacy ? '' : '-media'}';
    return 'search-${_hash('$catalogue:$query')}';
  }

  List<ChannelTitle> _searchRows(
    Map<String, dynamic>? value, {
    required bool allowAnime,
    required bool allowTmdb,
    required MetadataKind kind,
  }) {
    try {
      return [
        for (final row in (value?['rows'] as List?) ?? const [])
          if (ChannelTitle.fromJson(row as Map<String, dynamic>)
              case final title
              when (allowAnime && title.provider == 'AniList') ||
                  (allowTmdb &&
                      title.provider == _tmdbProvider &&
                      (kind != MetadataKind.movie ||
                          title.format == _TmdbMedia.movie.format)))
            title,
      ];
    } catch (_) {
      return [];
    }
  }

  // Keep previously downloaded catalogue artwork accessible when a title
  // cannot be matched by a current provider.
  Future<List<ChannelTitle>> catalogueSearch(
    String query, {
    required MetadataKind kind,
  }) async {
    try {
      final rows = await _searchTitles(query, kind, preferSaved: true);
      if (ChannelTitleMatcher.confident(query, rows) != null) return rows;
      final saved = await _archivedCatalogueMatch(query, kind);
      return saved == null ? rows : [saved];
    } catch (_) {
      final saved = await _archivedCatalogueMatch(query, kind);
      if (saved != null) return [saved];
      rethrow;
    }
  }

  Future<ChannelTitle?> _archivedCatalogueMatch(
    String query,
    MetadataKind kind,
  ) async {
    if (kind == MetadataKind.anime) return null;
    final term = _searchQuery(query, kind);
    // Read snapshots created before TMDB supplied both movies and series.
    for (final key in [
      _searchFileKey(term, kind, legacy: true),
      'search-${_hash('${kind.name}-cinemeta:$term')}',
    ]) {
      try {
        final cached = await _read(key);
        final rows = (cached?['rows'] as List?)
            ?.whereType<Map<String, dynamic>>();
        if (rows == null) continue;
        final titles = rows
            .where((row) => row['provider'] == 'Cinemeta')
            .map(ChannelTitle.fromJson);
        final match = ChannelTitleMatcher.confident(
          query,
          ChannelTitleMatcher.ranked(query, titles),
        );
        if (match != null) return match;
      } catch (_) {
        // A corrupt snapshot should not prevent matching current titles.
      }
    }
    return null;
  }

  Future<List<ChannelTitle>> search(
    String query, {
    MetadataKind kind = MetadataKind.any,
  }) => _searchTitles(query, kind);

  Future<List<ChannelTitle>> _searchTitles(
    String query,
    MetadataKind kind, {
    bool preferSaved = false,
  }) {
    query = _searchQuery(query, kind);
    if (query.isEmpty) return Future.value([]);
    final key = '${kind.name}:$_tmdbRevision:$preferSaved:$query';
    return _searching.putIfAbsent(
      key,
      () => _search(query, kind, preferSaved).whenComplete(() {
        _searching.remove(key);
      }),
    );
  }

  Future<List<ChannelTitle>> _search(
    String query,
    MetadataKind kind,
    bool preferSaved,
  ) async {
    final exact =
        query.startsWith('tmdb:') || _imdbTitleIdPattern.hasMatch(query);
    final allowAnime =
        kind == MetadataKind.anime || (kind == MetadataKind.any && !exact);
    final allowTmdb = kind != MetadataKind.anime;
    final revision = _tmdbRevision;
    final key = _searchFileKey(query, kind);
    var cached =
        await _read(key) ??
        (allowTmdb
            ? await _read(_searchFileKey(query, kind, legacy: true))
            : null);
    List<ChannelTitle> readRows(Map<String, dynamic>? snapshot) => _searchRows(
      snapshot,
      allowAnime: allowAnime,
      allowTmdb: allowTmdb,
      kind: kind,
    );
    if (cached == null &&
        preferSaved &&
        (kind == MetadataKind.anime || kind == MetadataKind.tvAndFilm)) {
      final previous = await _read(_searchFileKey(query, MetadataKind.any));
      if (readRows(previous).isNotEmpty) cached = previous;
    }
    final saved = readRows(cached);
    final stamp = DateTime.tryParse(cached?['at'] as String? ?? '');
    final ttl = saved.isEmpty
        ? const Duration(hours: 6)
        : const Duration(days: 7);
    final complete =
        cached?['complete'] == true ||
        (cached?['complete'] == null &&
            (kind == MetadataKind.anime ||
                (kind == MetadataKind.movie && cached?['tmdbFailed'] != true)));
    if (complete &&
        stamp != null &&
        (saved.isNotEmpty ||
            _tmdbCredentialsChanged?.isBefore(stamp) != false) &&
        (_now().difference(stamp) < ttl ||
            (preferSaved &&
                ChannelTitleMatcher.confident(query, saved) != null))) {
      return saved;
    }

    final items = <ChannelTitle>[];
    Object? failure;
    var searched = false;
    var tmdbComplete = false;
    if (allowAnime) {
      try {
        items.addAll(await _anime(query));
        searched = true;
      } catch (error) {
        failure = error;
      }
    }
    final animeMatch =
        kind == MetadataKind.any &&
        ChannelTitleMatcher.confident(
              query,
              ChannelTitleMatcher.ranked(query, items),
            ) !=
            null;
    if (allowTmdb && !animeMatch && tmdbConfigured) {
      try {
        final result = await _tmdbSearch(query, kind);
        items.addAll(result.rows);
        tmdbComplete = result.complete;
        searched = true;
      } catch (error) {
        failure = error;
      }
    }

    final fullySearched = kind == MetadataKind.anime
        ? searched
        : animeMatch || tmdbComplete;
    final ranked = ChannelTitleMatcher.ranked(
      query,
      fullySearched ? items : [...saved, ...items],
    );
    if (fullySearched && revision == _tmdbRevision) {
      await _write(key, {
        'at': _now().toIso8601String(),
        'rows': [for (final row in ranked) row.toJson()],
        'complete': true,
      });
    }
    if (ranked.isNotEmpty) return ranked;
    if (failure is TmdbTokenRejected) throw failure;
    if (searched) return ranked;
    if (allowTmdb && !allowAnime && !tmdbConfigured) {
      throw const TmdbTokenRequired();
    }
    throw failure ?? const HttpException('Metadata services are unavailable.');
  }

  Future<MetadataMatch> identify(int channelId, String name) =>
      _identifyUsing(channelId, name, MetadataSources.all);

  Future<MetadataMatch> identifyFromSources(
    int channelId,
    String name,
    MetadataSources sources,
  ) => sources == MetadataSources.all
      ? identify(channelId, name)
      : _identifyUsing(channelId, name, sources);

  Future<MetadataMatch> _identifyUsing(
    int channelId,
    String name,
    MetadataSources sources,
  ) {
    final key = (channelId, name, _tmdbRevision, sources);
    return _identifying.putIfAbsent(
      key,
      () => _identify(channelId, name, key.$3, sources).whenComplete(() {
        _identifying.remove(key);
      }),
    );
  }

  String _sourceMatchKey(int id, MetadataSources sources) =>
      sources == MetadataSources.all
      ? 'channel-$id'
      : 'channel-automatic-$id-${sources.name}';

  ChannelTitle? _savedTitle(
    Map<String, dynamic>? record,
    MetadataSources sources,
  ) {
    try {
      if (record?['selected'] case final Map<String, dynamic> selected) {
        final title = ChannelTitle.fromJson(selected);
        if (sources.allows(title)) return title;
      }
    } catch (_) {
      // Ignore damaged optional catalogue data.
    }
    return null;
  }

  Future<MetadataMatch> _identify(
    int id,
    String name,
    int tmdbRevision,
    MetadataSources sources,
  ) async {
    final revision = _revisions[id] ?? 0;
    final saved = await _read('channel-$id');
    final savedTitle = _savedTitle(saved, sources);
    if (saved?['manual'] == true && savedTitle != null) {
      final key = PortableContent.key('metadata', 'channel-$id');
      if (portable?.revision(key) == null) {
        await portable?.write(key, utf8.encode(jsonEncode(saved)));
      }
      return MetadataMatch(selected: savedTitle, manual: true);
    }
    final key = _sourceMatchKey(id, sources);
    final cached = sources == MetadataSources.all
        ? saved
        : await _read(key) ?? (savedTitle == null ? null : saved);
    final previous = _savedTitle(cached, sources);
    final at = DateTime.tryParse(cached?['at'] as String? ?? '');
    final same = cached?['name'] == name;
    if (same &&
        (previous?.provider == 'AniList' ||
            (cached?['catalogue'] == _tmdbProvider &&
                (previous != null ||
                    cached?['tmdbConfigured'] == tmdbConfigured))) &&
        at != null &&
        (previous != null || _tmdbCredentialsChanged?.isBefore(at) != false) &&
        _now().difference(at) <
            (previous == null
                ? const Duration(hours: 6)
                : const Duration(days: 7))) {
      return MetadataMatch(selected: previous);
    }
    try {
      final candidates = (await search(
        name,
        kind: sources.restrict(MetadataKind.any),
      )).where(sources.allows).toList();
      final exactId = _imdbTitleId(name) ?? _tmdbQuery(name);
      var title = exactId != null && candidates.length == 1
          ? candidates.single
          : ChannelTitleMatcher.confident(name, candidates);
      if (title != null) title = await _enrich(title);
      if ((_revisions[id] ?? 0) != revision) {
        return await identifySavedFromSources(id, sources);
      }
      if (_tmdbRevision != tmdbRevision) {
        return await identifyFromSources(id, name, sources);
      }
      if (title == null && same && previous != null) {
        return MetadataMatch(selected: previous, candidates: candidates);
      }
      await _write(key, {
        'name': name,
        'at': _now().toIso8601String(),
        'manual': false,
        'catalogue': _tmdbProvider,
        'tmdbConfigured': tmdbConfigured,
        'selected': title?.toJson(),
      });
      return MetadataMatch(selected: title, candidates: candidates);
    } catch (_) {
      return MetadataMatch(selected: same ? previous : null, failed: true);
    }
  }

  Future<MetadataMatch> identifySaved(int id) async {
    await _writes;
    final value = await _read('channel-$id');
    final title = value?['selected'];
    return MetadataMatch(
      selected: title is Map<String, dynamic>
          ? ChannelTitle.fromJson(title)
          : null,
      manual: value?['manual'] == true,
    );
  }

  Future<MetadataMatch> identifySavedFromSources(
    int id,
    MetadataSources sources,
  ) async {
    final saved = await identifySaved(id);
    if (sources == MetadataSources.all ||
        (saved.manual && sources.allows(saved.selected))) {
      return saved;
    }
    final title = _savedTitle(
      await _read(_sourceMatchKey(id, sources)),
      sources,
    );
    return MetadataMatch(
      selected:
          title ?? (sources.allows(saved.selected) ? saved.selected : null),
    );
  }

  Future<void> select(int id, String name, ChannelTitle title) async {
    final revision = (_revisions[id] ?? 0) + 1;
    _revisions[id] = revision;
    title = await _enrich(title);
    if (_closed || _revisions[id] != revision) return;
    final value = {
      'name': name,
      'at': _now().toIso8601String(),
      'manual': true,
      'selected': title.toJson(),
    };
    await _write('channel-$id', value);
    await portable?.write(
      PortableContent.key('metadata', 'channel-$id'),
      utf8.encode(jsonEncode(value)),
    );
  }

  Future<List<ChannelTitle>> _anime(
    String query, {
    bool simplified = false,
  }) async {
    final response = await _request(Uri.https('graphql.anilist.co', '/'), {
      'query': r'''query($search:String!){Page(page:1,perPage:12){media(search:$search,type:ANIME){id title{romaji english native} synonyms description(asHtml:false) coverImage{extraLarge large} bannerImage genres seasonYear status averageScore episodes duration format siteUrl studios(isMain:true){nodes{name}}}}}''',
      'variables': {'search': query},
    }) as Map<String, dynamic>;
    if (response['errors'] != null) {
      throw const FormatException('AniList unavailable');
    }
    final rows = response['data']?['Page']?['media'] as List? ?? [];
    final base = query
        .replaceAll(RegExp(r'\b(?:season|part) \d+\b'), '')
        .trim();
    if (rows.isEmpty && !simplified && base.isNotEmpty && base != query) {
      return _anime(base, simplified: true);
    }
    return [for (final m in rows) _animeTitle(m as Map<String, dynamic>)];
  }

  ChannelTitle _animeTitle(Map<String, dynamic> m) => ChannelTitle(
    id: '${m['id']}',
    provider: 'AniList',
    title:
        (m['title']['english'] ?? m['title']['romaji'] ?? m['title']['native'])
            as String,
    aliases: [
      for (final s in [
        m['title']['english'],
        m['title']['romaji'],
        m['title']['native'],
        ...?m['synonyms'],
      ])
        if (s is String) s,
    ],
    nativeTitle: m['title']['native'] as String?,
    description: metadataPlainText(m['description'] as String? ?? ''),
    cover:
        (m['coverImage']?['extraLarge'] ?? m['coverImage']?['large'])
            as String?,
    banner: m['bannerImage'] as String?,
    genres: _strings(m['genres']),
    year: m['seasonYear'] as int?,
    status: (m['status'] as String?)?.replaceAll('_', ' '),
    rating: (m['averageScore'] as num?)?.toDouble(),
    episodes: m['episodes'] as int?,
    minutes: m['duration'] as int?,
    format: m['format'] as String?,
    studio: ((m['studios']?['nodes'] as List?) ?? [])
        .map((s) => s['name'])
        .join(', '),
    url: m['siteUrl'] as String?,
  );

  Future<AnimeEditions?> animeEditions(ChannelTitle title) {
    final id = title.provider == 'AniList' ? int.tryParse(title.id) : null;
    if (id == null || _closed) return Future.value(null);
    if (_animeEditions[id] case final cached?) {
      final expiry = _animeEditionExpiry[id];
      if (expiry == null || expiry.isAfter(_now())) return cached;
      _animeEditions.remove(id);
      _animeEditionExpiry.remove(id);
    }
    final attempts = _animeEditionFailures[id]?.attempts ?? 0;
    if (_animeEditionExpiry.length >= 256) {
      final oldest = _animeEditionExpiry.keys.first;
      _animeEditionExpiry.remove(oldest);
      _animeEditions.remove(oldest);
    }
    final request = _loadAnimeEditions(id);
    _animeEditions[id] = request;
    unawaited(
      request.then((result) {
        if (!identical(_animeEditions[id], request)) return;
        if (result == null || result.stale) {
          final attempt = attempts < 6 ? attempts + 1 : 6;
          final backoff = Duration(seconds: 2 << (attempt - 1));
          final blocked = _blocked['graphql.anilist.co'];
          final retry = _now().add(backoff);
          final until = blocked != null && blocked.isAfter(retry)
              ? blocked
              : retry;
          if (_animeEditionFailures.length >= 256) {
            _animeEditionFailures.remove(_animeEditionFailures.keys.first);
          }
          _animeEditionFailures[id] = (until: until, attempts: attempt);
          _animeEditionExpiry[id] = until;
        } else {
          _animeEditionFailures.remove(id);
          _animeEditionExpiry[id] = _now().add(const Duration(days: 7));
        }
      }),
    );
    return request;
  }

  Duration animeRelationshipRetryDelay(String id) {
    final numeric = int.tryParse(id);
    final deadline = _animeEditionFailures[numeric]?.until;
    final delay = deadline?.difference(_now()) ?? Duration.zero;
    return delay.isNegative ? Duration.zero : delay;
  }

  Future<AnimeEditions?> _loadAnimeEditions(int id) async {
    final key = 'anime-editions-$id';
    final cached = await _read(key);
    AnimeEditions parse(Map<String, dynamic> data, {required bool stale}) =>
        AnimeEditions(
          hasPrequel: data['hasPrequel'] as bool,
          related: [
            for (final row in data['related'] as List)
              ChannelTitle.fromJson(row as Map<String, dynamic>),
          ],
          prequels: _strings(data['prequels']),
          sequels: _strings(data['sequels']),
          relationTypes: (data['relationTypes'] as Map?)
              ?.cast<String, String>(),
          stale: stale,
        );
    AnimeEditions? previous;
    if (cached != null) {
      try {
        final stamp = DateTime.tryParse(cached['at'] as String? ?? '');
        previous = parse(
          cached,
          stale:
              cached['relationTypes'] == null ||
              stamp == null ||
              !_now().isBefore(stamp.add(const Duration(days: 7))),
        );
        if (!previous.stale) {
          return previous;
        }
      } catch (_) {}
    }
    try {
      final response = await _request(Uri.https('graphql.anilist.co', '/'), {
        'query': r'''query($id:Int!){Media(id:$id,type:ANIME){relations{edges{relationType(version:2) node{id type format title{romaji english native} synonyms description(asHtml:false) coverImage{large extraLarge} bannerImage genres seasonYear status averageScore episodes duration siteUrl studios(isMain:true){nodes{name}}}}}}}''',
        'variables': {'id': id},
      }) as Map<String, dynamic>;
      final edges = response['data']?['Media']?['relations']?['edges'] as List?;
      if (response['errors'] != null || edges == null) return previous;
      final related = <ChannelTitle>[];
      final prequels = <String>[], sequels = <String>[];
      final relationTypes = <String, String>{};
      var hasPrequel = false;
      for (final edge in edges.whereType<Map<String, dynamic>>()) {
        final node = edge['node'];
        final relation = edge['relationType'];
        if (node is! Map<String, dynamic> ||
            node['type'] != 'ANIME' ||
            relation is! String) {
          continue;
        }
        if (relation == 'PREQUEL' &&
            const ['TV', 'TV_SHORT', 'ONA'].contains(node['format'])) {
          hasPrequel = true;
        }
        if (relation == 'PREQUEL') prequels.add('${node['id']}');
        if (relation == 'SEQUEL') sequels.add('${node['id']}');
        if (AnimeEditions.follows(relation)) {
          relationTypes['${node['id']}'] = relation;
          related.add(_animeTitle(node));
        }
      }
      await _write(key, {
        'at': _now().toIso8601String(),
        'hasPrequel': hasPrequel,
        'related': [for (final title in related) title.toJson()],
        'prequels': prequels,
        'sequels': sequels,
        'relationTypes': relationTypes,
      });
      return AnimeEditions(
        hasPrequel: hasPrequel,
        related: related,
        prequels: prequels,
        sequels: sequels,
        relationTypes: relationTypes,
      );
    } catch (_) {
      return previous;
    }
  }

  Future<ChannelTitle> _enrich(ChannelTitle title) async {
    if (title.provider != _tmdbProvider) return title;
    final key = 'details-${_hash(title.key)}';
    final cached = await _read(key);
    ChannelTitle? saved;
    if (cached != null) {
      try {
        saved = ChannelTitle.fromJson(cached['title'] as Map<String, dynamic>);
        final stamp = DateTime.tryParse(cached['at'] as String? ?? '');
        if (stamp != null &&
            _now().difference(stamp) < const Duration(days: 7)) {
          return saved;
        }
      } catch (_) {}
    }
    final media = title.format == _TmdbMedia.tv.format
        ? _TmdbMedia.tv
        : _TmdbMedia.movie;
    try {
      final details = await _tmdbDetails(media, title.id, preview: title);
      if (details != null) {
        await _write(key, {
          'at': _now().toIso8601String(),
          'title': details.toJson(),
        });
        return details;
      }
    } catch (_) {
      // Catalogue previews are still usable when details cannot load.
    }
    return saved ?? title;
  }

  Future<ChannelTitle> titleDetails(ChannelTitle title) => _enrich(title);

  Future<String?> cachedCatalogueCover(String key) async {
    final value = await _read('catalogue-cover-${_hash(key)}');
    final cover = value?['cover'];
    return cover is String && cover.trim().isNotEmpty ? cover : null;
  }

  Future<void> rememberCatalogueCover(String key, String cover) =>
      _write('catalogue-cover-${_hash(key)}', {'cover': cover});

  Future<String?> cachedVideoCover(String key, {bool catalogue = false}) async {
    final cover = catalogue
        ? await cachedCatalogueCover(key)
        : (await _read('video-cover-${_hash(key)}'))?['cover'];
    if (cover is! String || cover.isEmpty) return null;
    try {
      final info = await _artworkFile(cover).stat();
      return info.type == FileSystemEntityType.file && info.size > 0
          ? cover
          : null;
    } on FileSystemException {
      return null;
    }
  }

  final _videoCoverWrites = <String, (String, Future<File?>, Object)>{};
  final _savedVideoCovers = <String, String>{};

  Future<File?> cacheVideoCover(String key, String cover) {
    final previous = _videoCoverWrites[key];
    if (previous case (final pendingCover, final pending, _)
        when pendingCover == cover) {
      return pending;
    }
    if (previous != null) _savedVideoCovers.remove(key);
    final token = Object();
    final artwork = image(cover);
    _videoCoverWrites[key] = (cover, artwork, token);
    bool current() => !_closed && _videoCoverWrites[key]?.$3 == token;
    artwork
        .then((file) async {
          if (file != null && current() && _savedVideoCovers[key] != cover) {
            final record = 'video-cover-${_hash(key)}';
            final saved = previous == null ? await _read(record) : null;
            if (!current()) return;
            if (saved?['cover'] != cover) {
              await _write(record, {'cover': cover});
            }
            if (current()) {
              if (_savedVideoCovers.length >= 128) {
                _savedVideoCovers.remove(_savedVideoCovers.keys.first);
              }
              _savedVideoCovers[key] = cover;
            }
          }
        })
        .whenComplete(() {
          if (_videoCoverWrites[key]?.$3 == token) {
            _videoCoverWrites.remove(key);
          }
        })
        .ignore();
    return artwork;
  }

  Future<void> cacheTitleArtwork(ChannelTitle title) async {
    final urls = {title.cover?.trim(), title.banner?.trim()};
    await Future.wait([
      for (final url in urls)
        if (url != null && url.isNotEmpty) image(url),
    ]);
  }

  Future<File?> image(String url) {
    url = url.trim();
    return _cachedArtworkFile(url, (file) async {
      final uri = Uri.tryParse(url);
      if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return null;
      for (var attempt = 0; attempt < 2 && !_closed; attempt++) {
        try {
          return await _downloadArtwork(uri, file);
        } on TimeoutException {
          if (attempt == 1) return null;
        } on SocketException {
          if (attempt == 1) return null;
        } on HttpException {
          if (attempt == 1) return null;
        }
      }
      return null;
    });
  }

  String? _thumbnailKey(String id, String? scope) =>
      thumbnailScope == null
      ? 'telegram-thumbnail:$id'
      : scope == null
      ? null
      : 'telegram-thumbnail:$scope:$id';

  Future<Uint8List?> recoverVerifiedVideoThumbnail(String id) async {
    if (thumbnailScope == null) return videoThumbnailArtwork(id);
    final scope = thumbnailScope?.call();
    if (scope == null || _closed) return null;
    try {
      final file = _artworkFile('telegram-thumbnail:$id');
      final bytes = await file.readAsBytes();
      return _closed || thumbnailScope?.call() != scope ? null : bytes;
    } on FileSystemException {
      return null;
    }
  }

  Future<Uint8List?> videoThumbnailArtwork(
    String id, [
    Future<Uint8List?> Function()? download,
  ]) async {
    final scope = thumbnailScope?.call();
    final key = _thumbnailKey(id, scope);
    if (key == null || _closed) return null;
    final generation = _thumbnailMemoryGeneration;
    if (_thumbnailBytes.remove(key) case final cached?) {
      _thumbnailBytes[key] = cached;
      return cached;
    }
    final file = download == null
        ? _artworkFile(key)
        : await _cachedArtwork(key, download);
    try {
      final bytes = await file?.readAsBytes();
      if (_closed || thumbnailScope?.call() != scope) return null;
      if (bytes == null ||
          bytes.isEmpty ||
          bytes.length > _thumbnailBudget ||
          generation != _thumbnailMemoryGeneration) {
        return bytes;
      }
      if (_thumbnailBytes[key] case final cached?) return cached;
      while (_thumbnailBytes.isNotEmpty &&
          (_thumbnailByteCount + bytes.length > _thumbnailBudget ||
              _thumbnailBytes.length >= 128)) {
        _thumbnailByteCount -= _thumbnailBytes
            .remove(_thumbnailBytes.keys.first)!
            .length;
      }
      _thumbnailBytes[key] = bytes;
      _thumbnailByteCount += bytes.length;
      return bytes;
    } on FileSystemException {
      return null;
    }
  }

  Future<File?> cacheVideoThumbnailArtwork(
    String id,
    Future<Uint8List?> Function() download,
  ) async {
    final scope = thumbnailScope?.call();
    final key = _thumbnailKey(id, scope);
    if (key == null || _closed) return null;
    final file = await _cachedArtwork(key, download);
    return _closed || thumbnailScope?.call() != scope ? null : file;
  }

  void trimVideoArtworkMemory() {
    _thumbnailMemoryGeneration++;
    _thumbnailBytes.clear();
    _thumbnailByteCount = 0;
  }

  File _artworkFile(String key) =>
      File('${directory.path}/images/${_hash(key)}.img');

  Future<File?> _cachedArtwork(
    String key,
    Future<Uint8List?> Function() load,
  ) => _cachedArtworkFile(key, (file) => _writeArtwork(file, load));

  Future<File?> _cachedArtworkFile(
    String key,
    Future<File?> Function(File file) install,
  ) => _images.putIfAbsent(
    key,
    () => _storeArtwork(key, install).whenComplete(() {
      _images.remove(key);
    }),
  );

  Future<File?> _storeArtwork(
    String key,
    Future<File?> Function(File file) install,
  ) async {
    try {
      final file = _artworkFile(key);
      final info = await file.stat();
      if (info.type == FileSystemEntityType.file && info.size > 0) {
        _artworkDisk.hit(file);
        return file;
      }
      if (_closed) return null;
      final slot = _nextArtworkWorker++ % _artworkWorkers.length;
      final download = _artworkWorkers[slot].then<File?>(
        (_) => _closed ? null : install(file),
      );
      _artworkWorkers[slot] = download.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      return await download;
    } catch (_) {
      return null;
    }
  }

  Future<File?> _writeArtwork(
    File file,
    Future<Uint8List?> Function() load,
  ) async {
    if (_closed) return null;
    final bytes = await load();
    if (bytes == null ||
        bytes.isEmpty ||
        bytes.length > 12 * 1024 * 1024 ||
        _closed) {
      return null;
    }
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    try {
      await temp.writeAsBytes(bytes, flush: true);
      final saved = await temp.rename(file.path);
      _artworkDisk.stored(saved, bytes.length);
      return saved;
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<File?> _downloadArtwork(Uri uri, File file) {
    Future<File?> fetch() => _fetchArtwork(uri, file);
    return jobs?.run(ApplicationJobKind.artwork, fetch, active: () => !_closed)
        ?? fetch();
  }

  Future<File?> _fetchArtwork(Uri uri, File file) async {
    final request = await _client
        .getUrl(uri)
        .timeout(const Duration(seconds: 8));
    final response = await request.close().timeout(const Duration(seconds: 10));
    if (response.statusCode != 200 ||
        response.headers.contentType?.primaryType != 'image') {
      await response.drain<void>().timeout(const Duration(seconds: 10));
      if (response.statusCode == 502 ||
          response.statusCode == 503 ||
          response.statusCode == 504) {
        throw const HttpException('Artwork temporarily unavailable');
      }
      return null;
    }
    const limit = 12 * 1024 * 1024;
    if (response.contentLength > limit || _closed) {
      await response.listen(null).cancel();
      return null;
    }
    await file.parent.create(recursive: true);
    final staging = await file.parent.createTemp('.auralis-artwork-');
    try {
      final temporary = File(p.join(staging.path, 'incoming'));
      final target = await temporary.open(mode: FileMode.writeOnly);
      var length = 0;
      try {
        await for (final chunk in response.timeout(const Duration(seconds: 10))) {
          length += chunk.length;
          if (length > limit || _closed) return null;
          await target.writeFrom(chunk);
        }
        if (length == 0 || _closed) return null;
        await target.flush();
      } finally {
        await target.close();
      }
      if (_closed) return null;
      final saved = await temporary.rename(file.path);
      _artworkDisk.stored(saved, length);
      return saved;
    } finally {
      try {
        await staging.delete(recursive: true);
      } on FileSystemException {
        // A cache write should not fail after the image was published.
      }
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _inFlightRequests.clear();
    trimVideoArtworkMemory();
    _animeEditions.clear();
    _animeEditionExpiry.clear();
    _animeEditionFailures.clear();
    _httpClient?.close(force: true);
    _tmdbChanges.dispose();
  }
}
