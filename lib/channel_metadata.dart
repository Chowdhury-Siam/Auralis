import 'library_content.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'json_processing.dart';
import 'storage.dart';

import 'package:crypto/crypto.dart';

part 'tmdb_movies.dart';

typedef MetadataFetch = Future<Object?> Function(
  Uri uri,
  Map<String, Object?>? body,
);

enum MetadataKind { any, anime, tvAndFilm, movie }

const _cinemetaHost = 'v3-cinemeta.strem.io';
const _cinemetaProvider = 'Cinemeta';
const _cinemetaFormats = {'series': 'TV series', 'movie': 'Film'};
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
  String get key => '$provider:$id';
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
String cleanChannelTitle(String value) {
  var s = value
      .replaceAll(RegExp(r'https?://\S+|@\w+'), ' ')
      .replaceAll(
        RegExp(
          r'\b(?:480|720|1080|1440|2160)p\b|\b[248]k\b',
          caseSensitive: false,
        ),
        ' ',
      )
      .replaceAll(
        RegExp(
          r'\b(?:dual|multi)[ -]*(?:audio|sub(?:s|bed)?)\b|\b(?:judas|subsplease|erai[ -]raws|ember|asw|x26[45]|hevc|av1|aac|bluray|blu-ray|web-dl|webrip|hdtv|batch|complete|completed|ongoing|dubbed|dub|subbed|sub|eng(?:lish)?|hindi|bangla|telegram|channel)\b',
          caseSensitive: false,
        ),
        ' ',
      )
      .replaceAllMapped(
        RegExp(r'\bs(?:eason)?\s*0*(\d+)\b', caseSensitive: false),
        (m) => ' season ${int.parse(m[1]!)} ',
      )
      .replaceAllMapped(
        RegExp(r'\b(\d+)(?:st|nd|rd|th)\s+season\b', caseSensitive: false),
        (m) => ' season ${m[1]} ',
      )
      .replaceAllMapped(
        RegExp(r'\bpart\s*0*(\d+)\b', caseSensitive: false),
        (m) => ' part ${int.parse(m[1]!)} ',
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
    if (query.isEmpty) return 0;
    var best = 0.0;
    for (final alias in [item.title, ...item.aliases]) {
      final name = cleanChannelTitle(alias);
      if (name.isEmpty) continue;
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

  static List<ChannelTitle> ranked(String query, Iterable<ChannelTitle> items) {
    final cleaned = cleanChannelTitle(query);
    final distinct = {for (final item in items) item.key: item};
    final rows = [
      for (final item in distinct.values) (item, _score(cleaned, item)),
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
  });

  final bool hasPrequel;
  final List<ChannelTitle> related;
  final List<String> prequels, sequels;
}

class ChannelMetadataRepository {
  ChannelMetadataRepository(
    this.directory, {
    MetadataFetch? fetch,
    this.portable,
    this._tmdbVault,
    DateTime Function()? now,
  }) : _customFetch = fetch,
       _now = now ?? DateTime.now;
  final Directory directory;
  final MetadataFetch? _customFetch;
  final PortableContent? portable;
  final SecretVault? _tmdbVault;
  String? _tmdbToken;
  DateTime? _tmdbCredentialsChanged;
  int _tmdbRevision = 0;
  bool get tmdbConfigured => _tmdbToken != null;
  bool get canConfigureTmdb => _tmdbVault != null;

  final DateTime Function() _now;
  final _client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  final _identifying = <(int, String), Future<MetadataMatch>>{};
  final _searching = <String, Future<List<ChannelTitle>>>{};
  final _images = <String, Future<File?>>{};
  final _animeEditions = <int, Future<AnimeEditions?>>{};
  final _revisions = <int, int>{};
  final _blocked = <String, DateTime>{};
  final _requests = <String, Future<void>>{};
  final _lastRequest = <String, DateTime>{};
  Future<void> _writes = Future.value();
  bool _closed = false;
  String _hash(String s) => sha256.convert(utf8.encode(s)).toString();
  File _file(String key) => File('${directory.path}/$key.json');

  Future<void> loadTmdbToken() async {
    final value = (await _tmdbVault?.read())?['token'];
    if (value is String && isTmdbToken(value)) _tmdbToken = value;
  }

  Future<void> saveTmdbToken(String value) async {
    final vault = _tmdbVault;
    if (vault == null) throw StateError('TMDB credentials are unavailable.');
    final token = value.trim().replaceFirst(
      RegExp(r'^Bearer\s+', caseSensitive: false),
      '',
    );
    if (token.isNotEmpty && !isTmdbToken(token)) {
      throw const FormatException('Enter a TMDB API Read Access Token.');
    }
    await vault.write({if (token.isNotEmpty) 'token': token});
    _tmdbToken = token.isEmpty ? null : token;
    _tmdbCredentialsChanged = _now();
    _tmdbRevision++;
    _blocked.remove(_tmdbHost);
  }

  Future<Map<String, dynamic>?> _read(String key) async {
    try {
      final shared = key.startsWith('channel-')
          ? await portable?.read(PortableContent.key('metadata', key))
          : null;
      return jsonDecode(
        shared == null ? await _file(key).readAsString() : utf8.decode(shared),
      ) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> _write(String key, Map<String, Object?> value) {
    final operation = _writes.then((_) async {
      if (_closed) return;
      try {
        await directory.create(recursive: true);
        final file = _file(key), temp = File('${_file(key).path}.tmp');
        await temp.writeAsString(jsonEncode(value), flush: true);
        if (Platform.isWindows && await file.exists()) await file.delete();
        await temp.rename(file.path);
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
          throw const HttpException('TMDB needs an API Read Access Token.');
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
          request.write(jsonEncode(body));
        }
        final response = await request.close().timeout(
          const Duration(seconds: 10),
        );
        if (response.statusCode == 429) {
          final seconds =
              int.tryParse(response.headers.value('retry-after') ?? '') ?? 60;
          _blocked[host] = _now().add(
            Duration(seconds: seconds.clamp(30, 3600).toInt()),
          );
        } else if (needsToken &&
            token == _tmdbToken &&
            (response.statusCode == 401 || response.statusCode == 403)) {
          _blocked[host] = _now().add(const Duration(minutes: 5));
        }
        if (response.statusCode != 200) {
          await response.drain<void>();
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
          : _tmdbMovieQuery(query) ?? _imdbTitleId(query)) ??
      cleanChannelTitle(query);

  String _searchFileKey(String query, MetadataKind kind, bool useTmdb) {
    final catalogue = kind == MetadataKind.anime
        ? 'anime'
        : '${kind.name}-${useTmdb ? 'tmdb' : 'cinemeta'}';
    return 'search-${_hash('$catalogue:$query')}';
  }

  List<ChannelTitle> _searchRows(Map<String, dynamic> value) =>
      (value['rows'] as List)
          .map((row) => ChannelTitle.fromJson(row as Map<String, dynamic>))
          .toList();

  // A confident saved match keeps its artwork accessible after the search TTL.
  Future<List<ChannelTitle>> catalogueSearch(
    String query, {
    required MetadataKind kind,
  }) => _searchTitles(query, kind, preferSaved: true);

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
    final useTmdb = kind != MetadataKind.anime && tmdbConfigured;
    final revision = _tmdbRevision;
    final key = _searchFileKey(query, kind, useTmdb);
    final cached = await _read(key);
    final stamp = DateTime.tryParse(cached?['at'] as String? ?? '');
    final fallback = cached?['tmdbFailed'] == true;
    if (cached != null &&
        stamp != null &&
        !(fallback && _tmdbCredentialsChanged?.isBefore(stamp) == false)) {
      try {
        final rows = _searchRows(cached);
        final ttl = fallback
            ? const Duration(minutes: 15)
            : rows.isEmpty
            ? const Duration(hours: 6)
            : const Duration(days: 7);
        if (_now().difference(stamp) < ttl ||
            (preferSaved &&
                !fallback &&
                ChannelTitleMatcher.confident(query, rows) != null)) {
          return rows;
        }
      } catch (_) {
        // Ignore invalid caches.
      }
    }
    final items = <ChannelTitle>[];
    var successes = 0;
    var tmdbFailed = false;
    List<ChannelTitle>? confidentRanking;
    final explicitTmdb = query.startsWith('tmdb:');
    final imdb = _imdbTitleIdPattern.hasMatch(query);
    final movieLookup = _tmdbMovies;
    for (final (lookup, preferred) in [
      if (kind == MetadataKind.anime ||
          (kind == MetadataKind.any && !imdb && !explicitTmdb))
        (_anime, true),
      if (useTmdb) (movieLookup, kind != MetadataKind.tvAndFilm),
      if (kind != MetadataKind.anime && !explicitTmdb)
        (
          (String term) => _cinemeta(
            term,
            movieOnly: kind == MetadataKind.movie,
            seriesOnly:
                kind == MetadataKind.tvAndFilm &&
                items.any((title) => title.provider == _tmdbProvider),
          ),
          false,
        ),
    ]) {
      try {
        items.addAll(await lookup(query));
        successes++;
      } catch (_) {
        /* Try the next catalogue. */
        if (lookup == movieLookup) tmdbFailed = true;
      }
      if (preferred && items.isNotEmpty) {
        final ranked = ChannelTitleMatcher.ranked(query, items);
        if (kind == MetadataKind.movie ||
            imdb ||
            explicitTmdb ||
            ChannelTitleMatcher.confident(query, ranked) != null) {
          confidentRanking = ranked;
          break;
        }
      }
    }
    if (successes == 0) {
      if (cached != null) {
        try {
          return _searchRows(cached);
        } catch (_) {}
      }
      throw const HttpException(
        'Metadata services are unavailable. Try again later.',
      );
    }
    final ranked = confidentRanking ?? ChannelTitleMatcher.ranked(query, items);
    if (!useTmdb || revision == _tmdbRevision) {
      await _write(key, {
        'at': _now().toIso8601String(),
        'rows': [for (final row in ranked) row.toJson()],
        if (tmdbFailed) 'tmdbFailed': true,
      });
    }
    return ranked;
  }

  Future<MetadataMatch> identify(int channelId, String name) =>
      _identifying.putIfAbsent(
        (channelId, name),
        () => _identify(channelId, name).whenComplete(() {
          _identifying.remove((channelId, name));
        }),
      );

  Future<MetadataMatch> _identify(int id, String name) async {
    final revision = _revisions[id] ?? 0;
    final cached = await _read('channel-$id');
    final selected = cached?['selected'];
    ChannelTitle? previous;
    try {
      if (selected is Map<String, dynamic>) {
        previous = ChannelTitle.fromJson(selected);
      }
    } catch (_) {}
    if (cached?['manual'] == true && previous != null) {
      final key = PortableContent.key('metadata', 'channel-$id');
      if (portable?.revision(key) == null) {
        await portable?.write(key, utf8.encode(jsonEncode(cached)));
      }
      return MetadataMatch(selected: previous, manual: true);
    }
    final at = DateTime.tryParse(cached?['at'] as String? ?? '');
    final same = cached?['name'] == name;
    if (same &&
        (previous?.provider == 'AniList' ||
            cached?['catalogue'] == _cinemetaProvider) &&
        at != null &&
        _now().difference(at) <
            (previous == null
                ? const Duration(hours: 6)
                : const Duration(days: 7))) {
      return MetadataMatch(selected: previous);
    }
    try {
      final candidates = await search(name);
      final exactId = _imdbTitleId(name) ?? _tmdbMovieQuery(name);
      var title = exactId != null && candidates.length == 1
          ? candidates.single
          : ChannelTitleMatcher.confident(name, candidates);
      if (title != null) title = await _enrich(title);
      if ((_revisions[id] ?? 0) != revision) return await identifySaved(id);
      await _write('channel-$id', {
        'name': name,
        'at': _now().toIso8601String(),
        'manual': false,
        'catalogue': _cinemetaProvider,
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
    if (_animeEditions[id] case final cached?) return cached;
    if (_animeEditions.length >= 96) {
      _animeEditions.remove(_animeEditions.keys.first);
    }
    final request = _loadAnimeEditions(id);
    _animeEditions[id] = request;
    unawaited(
      request.then((result) {
        if (result == null && identical(_animeEditions[id], request)) {
          _animeEditions.remove(id);
        }
      }),
    );
    return request;
  }

  Future<AnimeEditions?> _loadAnimeEditions(int id) async {
    final key = 'anime-editions-$id';
    final cached = await _read(key);
    AnimeEditions parse(Map<String, dynamic> data) => AnimeEditions(
      hasPrequel: data['hasPrequel'] as bool,
      related: [
        for (final row in data['related'] as List)
          ChannelTitle.fromJson(row as Map<String, dynamic>),
      ],
      prequels: _strings(data['prequels']),
      sequels: _strings(data['sequels']),
    );
    AnimeEditions? previous;
    if (cached != null) {
      try {
        previous = parse(cached);
        final stamp = DateTime.parse(cached['at'] as String);
        if (cached.containsKey('sequels') &&
            _now().difference(stamp) < const Duration(days: 7)) {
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
      var hasPrequel = false;
      for (final edge in edges.whereType<Map<String, dynamic>>()) {
        final node = edge['node'];
        final relation = edge['relationType'];
        if (node is! Map<String, dynamic> || node['type'] != 'ANIME') continue;
        if (relation == 'PREQUEL' &&
            const ['TV', 'TV_SHORT', 'ONA'].contains(node['format'])) {
          hasPrequel = true;
        }
        if (relation == 'PREQUEL') prequels.add('${node['id']}');
        if (relation == 'SEQUEL') sequels.add('${node['id']}');
        if (const [
          'PREQUEL',
          'SEQUEL',
          'SIDE_STORY',
          'PARENT',
          'SUMMARY',
        ].contains(relation)) {
          related.add(_animeTitle(node));
        }
      }
      await _write(key, {
        'at': _now().toIso8601String(),
        'hasPrequel': hasPrequel,
        'related': [for (final title in related) title.toJson()],
        'prequels': prequels,
        'sequels': sequels,
      });
      return AnimeEditions(
        hasPrequel: hasPrequel,
        related: related,
        prequels: prequels,
        sequels: sequels,
      );
    } catch (_) {
      return previous;
    }
  }

  Future<List<ChannelTitle>> _cinemeta(
    String query, {
    bool movieOnly = false,
    bool seriesOnly = false,
  }) async {
    final id = _imdbTitleId(query);
    final results = <ChannelTitle>[];
    var receivedCatalogue = false;
    for (final type in _cinemetaFormats.keys) {
      if ((movieOnly && type != 'movie') || (seriesOnly && type != 'series')) {
        continue;
      }
      // A series catalogue lists shows rather than individual seasons.
      final term = type == 'series'
          ? query.replaceAll(RegExp(r'\s*\bseason \d+\b'), '').trim()
          : query;
      if (term.isEmpty) continue;
      try {
        final response = await _request(
          Uri.https(_cinemetaHost, '/catalog/$type/top/search=$term.json'),
        );
        if (response is! Map<String, dynamic> || response['metas'] is! List) {
          throw const FormatException('Invalid Cinemeta catalogue');
        }
        receivedCatalogue = true;
        for (final row
            in (response['metas'] as List).whereType<Map<String, dynamic>>()) {
          final title = _cinemetaTitle(row, type);
          if (title == null) continue;
          if (id == title.id) return [title];
          if (id == null) results.add(title);
        }
      } catch (_) {
        // A failed catalogue should not hide the other category.
      }
    }
    if (!receivedCatalogue) {
      throw const HttpException('Cinemeta is unavailable.');
    }
    return results;
  }

  ChannelTitle? _cinemetaTitle(
    Map<String, dynamic> row,
    String type, {
    ChannelTitle? preview,
  }) {
    final id = row['imdb_id'] ?? row['id'];
    final name = row['name'];
    if (id is! String ||
        !_imdbTitleIdPattern.hasMatch(id) ||
        (preview != null && id != preview.id) ||
        row['type'] != type ||
        name is! String ||
        name.trim().isEmpty) {
      return null;
    }
    final episodes = <(int, int)>{};
    if (row['videos'] case final List videos when type == 'series') {
      for (final video in videos.whereType<Map<String, dynamic>>()) {
        final season = video['season'], episode = video['episode'];
        if (season is int && season > 0 && episode is int && episode > 0) {
          episodes.add((season, episode));
        }
      }
    }
    final year = RegExp(
      r'\b\d{4}\b',
    ).firstMatch('${row['releaseInfo'] ?? row['year'] ?? row['released']}')?[0];
    final minutes = RegExp(
      r'^\s*(\d+)\s*(?:min)?\s*$',
      caseSensitive: false,
    ).firstMatch('${row['runtime']}')?[1];
    final rating = double.tryParse('${row['imdbRating']}');
    final description = row['description'];
    final genres = _strings(row['genres'] ?? row['genre']);
    String? field(String key) => switch (row[key]) {
      final String value when value.isNotEmpty => value,
      _ => null,
    };
    return ChannelTitle(
      id: id,
      provider: _cinemetaProvider,
      title: name.trim(),
      description: description is String
          ? metadataPlainText(description)
          : preview?.description ?? '',
      cover: field('poster') ?? preview?.cover,
      banner: field('background') ?? preview?.banner,
      genres: genres.isNotEmpty ? genres : preview?.genres ?? const [],
      year: int.tryParse(year ?? '') ?? preview?.year,
      status: field('status'),
      rating: rating != null && rating > 0 && rating <= 10 ? rating : null,
      episodes: episodes.isEmpty ? null : episodes.length,
      minutes: int.tryParse(minutes ?? ''),
      format: _cinemetaFormats[type],
      url: 'https://www.imdb.com/title/$id/',
    );
  }

  Future<ChannelTitle> _enrich(ChannelTitle title) async {
    final isTmdb = title.provider == _tmdbProvider;
    if (!isTmdb && title.provider != _cinemetaProvider) return title;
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
    final type = title.format == _cinemetaFormats['series']
        ? 'series'
        : 'movie';
    try {
      final details = isTmdb
          ? await _tmdbMovieDetails(title)
          : switch (await _request(
              Uri.https(_cinemetaHost, '/meta/$type/${title.id}.json'),
            )) {
              {'meta': final Map<String, dynamic> row} => _cinemetaTitle(
                row,
                type,
                preview: title,
              ),
              _ => null,
            };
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

  Future<void> cacheTitleArtwork(ChannelTitle title) async {
    final urls = {title.cover?.trim(), title.banner?.trim()};
    await Future.wait([
      for (final url in urls)
        if (url != null && url.isNotEmpty) image(url),
    ]);
  }

  Future<File?> image(String url) {
    url = url.trim();
    final existing = _images[url];
    if (existing != null) return existing;
    final job = _image(url).whenComplete(() {
      _images.remove(url);
    });
    _images[url] = job;
    return job;
  }

  Future<File?> _image(String url) async {
    try {
      final file = File('${directory.path}/images/${_hash(url)}.img');
      final info = await file.stat();
      if (info.type == FileSystemEntityType.file && info.size > 0) return file;
      final uri = Uri.parse(url);
      if (_closed || uri.scheme != 'https' || uri.host.isEmpty) return null;
      final request = await _client
          .getUrl(uri)
          .timeout(const Duration(seconds: 8));
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      if (response.statusCode != 200 ||
          response.headers.contentType?.primaryType != 'image') {
        await response.drain<void>();
        return null;
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(const Duration(seconds: 10))) {
        bytes.add(chunk);
        if (bytes.length > 12 * 1024 * 1024) return null;
      }
      if (bytes.isEmpty || _closed) return null;
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.tmp');
      try {
        await temp.writeAsBytes(bytes.takeBytes(), flush: true);
        return await temp.rename(file.path);
      } finally {
        if (await temp.exists()) await temp.delete();
      }
    } catch (_) {
      return null;
    }
  }

  void close() {
    _closed = true;
    _client.close(force: true);
  }
}
