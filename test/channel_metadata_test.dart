import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:auralis/channel_metadata.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';
import 'updater_test.dart' show Client, Headers, Response;

class _ImageHeaders extends Headers {
  @override
  ContentType get contentType => ContentType('image', 'webp');
}

class _ImageResponse extends Response {
  _ImageResponse(super.bytes);

  final _headers = _ImageHeaders();

  @override
  Headers get headers => _headers;
}

const first = ChannelTitle(
  id: '1',
  provider: 'AniList',
  title: 'Attack on Titan',
  aliases: ['Shingeki no Kyojin'],
  year: 2013,
);
const third = ChannelTitle(
  id: '3',
  provider: 'AniList',
  title: 'Attack on Titan Season 3',
  aliases: ['Shingeki no Kyojin 3'],
  year: 2018,
);

Map<String, Object?> anime(String title, {int id = 1}) => {
  'id': id,
  'title': {'english': title, 'romaji': title, 'native': null},
  'description': 'A <b>story</b> &amp; a journey.',
  'genres': ['Drama'],
  'seasonYear': 2020,
  'averageScore': 85,
  'episodes': 12,
  'duration': 24,
  'status': 'FINISHED',
  'format': 'TV',
  'studios': {
    'nodes': [
      {'name': 'Studio'},
    ],
  },
};
Object animeResponse(List<Object?> rows) => {
  'data': {
    'Page': {'media': rows},
  },
};

const show = {
  'id': 1396,
  'name': 'Breaking Bad',
  'original_name': 'Breaking Bad',
  'first_air_date': '2008-01-20',
  'poster_path': '/breaking-bad.jpg',
};
const film = {
  'id': 157336,
  'title': 'Interstellar',
  'release_date': '2014-11-05',
};

MemoryVault _tmdbVault() =>
    MemoryVault()..data = {'token': 'fake.header.signature'};

void main() {
  test(
    'stale AniList relationships survive downtime and retry on recovery',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'auralis-relation-recovery',
      );
      addTearDown(() => root.delete(recursive: true));
      var now = DateTime.utc(2026, 1, 1);
      var failed = false;
      var relatedId = 2;
      var requests = 0;
      final repository = ChannelMetadataRepository(
        root,
        now: () => now,
        fetch: (_, _) async {
          requests++;
          if (failed) throw const SocketException('Unavailable');
          return {
            'data': {
              'Media': {
                'relations': {
                  'edges': [
                    {
                      'relationType': 'SEQUEL',
                      'node': {
                        ...anime('The sequel', id: relatedId),
                        'type': 'ANIME',
                      },
                    },
                  ],
                },
              },
            },
          };
        },
      );
      addTearDown(repository.close);
      final initial = await repository.animeEditions(first);
      expect(initial?.sequels, ['2']);
      expect(await repository.animeEditions(first), same(initial));
      expect(requests, 1);

      now = now.add(const Duration(days: 8));
      failed = true;
      final cached = await repository.animeEditions(first);
      expect(cached?.stale, isTrue);
      expect(cached?.sequels, ['2']);

      failed = false;
      relatedId = 3;
      expect(await repository.animeEditions(first), same(cached));
      expect(requests, 2);
      now = now.add(const Duration(seconds: 2));
      final recovered = await repository.animeEditions(first);
      expect(recovered?.stale, isFalse);
      expect(recovered?.sequels, ['3']);
      expect(requests, 3);
    },
  );

  test(
    'video metadata sources independently limit channel lookups and preserve manual choices',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'auralis-channel-sources',
      );
      addTearDown(() => directory.delete(recursive: true));
      final requests = <String>[];
      final repository = ChannelMetadataRepository(
        directory,
        tmdbVault: _tmdbVault(),
        fetch: (uri, _) async {
          requests.add(uri.host);
          if (uri.host == 'graphql.anilist.co') {
            return animeResponse([anime('Interstellar')]);
          }
          return switch (uri.path) {
            '/3/search/movie' => {
              'results': [film],
            },
            '/3/search/tv' => {'results': []},
            '/3/movie/157336' => film,
            _ => throw StateError('Unexpected metadata request'),
          };
        },
      );
      addTearDown(repository.close);
      await repository.loadTmdbToken();

    const channel = -451;
    final animeTitle = (await repository.identifyFromSources(
      channel,
      'Interstellar',
      MetadataSources.aniList,
    )).selected;
    expect(animeTitle?.provider, 'AniList');
    expect(requests.toSet(), {'graphql.anilist.co'});
    await repository.select(channel, 'Interstellar', animeTitle!);
    requests.clear();
    final movie = await repository.identifyFromSources(
      channel,
      'Interstellar',
      MetadataSources.tmdb,
    );
    expect(movie.selected?.provider, 'TMDB');
    expect(movie.manual, isFalse);
    expect(requests.toSet(), {'api.themoviedb.org'});
    expect(
      (await repository.identifySavedFromSources(
        channel,
        MetadataSources.tmdb,
      )).selected?.key,
      movie.selected?.key,
    );
    final saved = await repository.identifyFromSources(
      channel,
      'Interstellar',
      MetadataSources.all,
    );
    expect(saved.selected?.key, animeTitle.key);
    expect(saved.manual, isTrue);
  });

  test('AniList keeps franchise edge types in the offline cache', () async {
    final root = await Directory.systemTemp.createTemp(
      'auralis-anime-relations',
    );
    addTearDown(() => root.delete(recursive: true));
    const title = ChannelTitle(
      id: '1',
      provider: 'AniList',
      title: 'Sky Watch',
      format: 'TV',
    );
    var fetches = 0;
    final online = ChannelMetadataRepository(
      root,
      fetch: (_, _) async {
        fetches++;
        return {
          'data': {
            'Media': {
              'relations': {
                'edges': [
                  {
                    'relationType': 'SEQUEL',
                    'node': {
                      ...anime('Wings of Ice', id: 2),
                      'type': 'ANIME',
                      'format': 'MOVIE',
                    },
                  },
                  {
                    'relationType': 'SPIN_OFF',
                    'node': {
                      ...anime('Under Cloud', id: 3),
                      'type': 'ANIME',
                      'format': 'ONA',
                    },
                  },
                  {
                    'relationType': 'CHARACTER',
                    'node': {...anime('Other show', id: 4), 'type': 'ANIME'},
                  },
                ],
              },
            },
          },
        };
      },
    );
    final first = (await online.animeEditions(title))!;
    online.close();
    final offline = ChannelMetadataRepository(
      root,
      fetch: (_, _) async {
        fetches++;
        throw const SocketException('Offline');
      },
    );
    addTearDown(offline.close);
    final cached = (await offline.animeEditions(title))!;
    expect(fetches, 1);
    expect(cached.relationTypes, {'2': 'SEQUEL', '3': 'SPIN_OFF'});
    expect(cached.sequels, ['2']);
    expect(
      cached.related.map((entry) => entry.key),
      first.related.map((entry) => entry.key),
    );
  });

  test(
    'release tags, abbreviations, seasons and non-Latin names stay meaningful',
    () {
      expect(
        cleanChannelTitle('[1080p] AOT S03 Dual Audio @some_channel'),
        'attack on titan season 3',
      );
      expect(
        cleanChannelTitle('JJK 2nd Season x265'),
        'jujutsu kaisen season 2',
      );
      expect(cleanChannelTitle('炎炎ノ消防隊 S03'), '炎炎ノ消防隊 season 3');
      expect(cleanChannelTitle('Overlord III'), 'overlord 3');
      expect(
        ChannelTitleMatcher.confident(
          'AOT S03 1080p',
          ChannelTitleMatcher.ranked('AOT S03 1080p', [first, third]),
        ),
        third,
      );
      expect(
        ChannelTitleMatcher.confident('Shingeki no Kyojin', [first]),
        first,
      );
      expect(
        ChannelTitleMatcher.confident('Attack on Titan S02', [first, third]),
        isNull,
      );
      expect(ChannelTitleMatcher.confident('Attack on Titan', [third]), isNull);
      expect(ChannelTitleMatcher.confident('AOT S01', [first]), first);
    },
  );

  test('catalogue rank retains equal-score order and last duplicate provider entry', () {
    const replacement = ChannelTitle(
      id: '1',
      provider: 'AniList',
      title: 'Shingeki no Kyojin',
    );
    const sameScore = ChannelTitle(
      id: '5',
      provider: 'AniList',
      title: 'Shingeki no Kyojin',
    );
    final rows = ChannelTitleMatcher.ranked('Shingeki no Kyojin', [
      first,
      third,
      sameScore,
      replacement,
    ]);
    expect(rows, [replacement, sameScore, third]);
    expect(ChannelTitleMatcher.confident('Shingeki no Kyojin', rows), isNull);
  });

  test(
    'ambiguity and conflicting years never select the first result blindly',
    () {
      const original = ChannelTitle(
        id: '1',
        provider: 'TMDB',
        title: 'Dune',
        year: 1984,
      );
      const remake = ChannelTitle(
        id: '2',
        provider: 'TMDB',
        title: 'Dune',
        year: 2021,
      );
      expect(
        ChannelTitleMatcher.confident(
          'Dune',
          ChannelTitleMatcher.ranked('Dune', [original, remake]),
        ),
        isNull,
      );
      expect(
        ChannelTitleMatcher.confident(
          'Dune 2021',
          ChannelTitleMatcher.ranked('Dune 2021', [original, remake]),
        ),
        remake,
      );
      expect(ChannelTitleMatcher.confident('random channel', [first]), isNull);
      expect(
        metadataPlainText('<p>A &amp; B<br>Hi &#39;there&#39;</p>'),
        "A & B\nHi 'there'",
      );
    },
  );

  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('auralis-metadata-');
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });

  test('AniList is first, in-flight requests coalesce, and restart uses saved metadata', () async {
    var calls = 0;
    final repository = ChannelMetadataRepository(
      root,
      fetch: (uri, body) async {
        calls++;
        expect(uri.host, 'graphql.anilist.co');
        expect(body!['variables'], {'search': 'example'});
        return animeResponse([anime('Example')]);
      },
    );
    addTearDown(repository.close);
    final matches = await Future.wait([
      repository.identify(-1, 'Example'),
      repository.identify(-1, 'Example'),
    ]);
    expect(calls, 1);
    expect(matches.first.selected?.title, 'Example');
    expect(matches.first.selected?.description, 'A story & a journey.');
    expect(matches.first.selected?.episodes, 12);
    final restarted = ChannelMetadataRepository(
      root,
      fetch: (_, _) async => throw StateError('offline'),
    );
    addTearDown(restarted.close);
    expect(
      (await restarted.identify(-1, 'Example')).selected?.title,
      'Example',
    );
    expect((await repository.search('Example')).single.title, 'Example');
    expect(
      (await restarted.catalogueSearch(
        'Example',
        kind: MetadataKind.anime,
      )).single.title,
      'Example',
    );
    expect(calls, 1);
  });

  test('TMDB provides movie and TV previews and enriches a TV match', () async {
    final requests = <Uri>[];
    final repository = ChannelMetadataRepository(
      root,
      tmdbVault: _tmdbVault(),
      fetch: (uri, _) async {
        requests.add(uri);
        if (uri.host == 'graphql.anilist.co') return animeResponse([]);
        expect(uri.host, 'api.themoviedb.org');
        return switch (uri.path) {
          '/3/search/movie' => {
            'results': [film],
          },
          '/3/search/tv' => {
            'results': [
              show,
              {'id': 123, 'name': 'Adult', 'adult': true},
            ],
          },
          '/3/tv/1396' => {
            ...show,
            'overview': 'Series overview',
            'backdrop_path': '/banner.jpg',
            'vote_average': 9.5,
            'vote_count': 200,
            'number_of_episodes': 62,
            'episode_run_time': [0, 49],
            'genres': [
              {'name': 'Drama'},
            ],
            'status': 'Ended',
          },
          _ => throw StateError('Details unavailable'),
        };
      },
    );
    addTearDown(repository.close);
    await repository.loadTmdbToken();

    final selected = (await repository.identify(
      -2,
      'Breaking Bad S02 2008',
    )).selected;
    expect(selected?.provider, 'TMDB');
    expect(selected?.format, 'TV series');
    expect(selected?.description, 'Series overview');
    expect(selected?.cover, 'https://image.tmdb.org/t/p/w500/breaking-bad.jpg');
    expect(selected?.banner, 'https://image.tmdb.org/t/p/w780/banner.jpg');
    expect(selected?.episodes, 62);
    expect(selected?.minutes, 49);
    expect(selected?.rating, 9.5);
    expect(selected?.year, 2008);
    expect(selected?.status, 'Ended');
    expect(selected?.genres, ['Drama']);
    expect(selected?.url, 'https://www.themoviedb.org/tv/1396');
    expect(requests.first.host, 'graphql.anilist.co');
    expect(
      requests.singleWhere((uri) => uri.path == '/3/search/tv').queryParameters,
      {
        'query': 'breaking bad',
        'first_air_date_year': '2008',
        'include_adult': 'false',
      },
    );

    final rows = await repository.search(
      'Interstellar',
      kind: MetadataKind.tvAndFilm,
    );
    expect(rows.map((row) => row.title), ['Interstellar', 'Breaking Bad']);
    expect(rows.first.year, 2014);
    expect(rows.first.format, 'Film');
    await repository.select(-3, 'Interstellar', rows.first);
    expect((await repository.identifySaved(-3)).selected?.id, '157336');
    expect((await repository.identifySaved(-3)).manual, isTrue);
  });

  test(
    'IMDb IDs and links share exact TMDB lookups for movies and TV',
    () async {
      final paths = <String>[];
      final repository = ChannelMetadataRepository(
        root,
        tmdbVault: _tmdbVault(),
        fetch: (uri, _) async {
          expect(uri.host, 'api.themoviedb.org');
          paths.add(uri.path);
          return switch (uri.path) {
            '/3/find/tt0816692' => {
              'movie_results': [film],
              'tv_results': [],
            },
            '/3/find/tt0903747' => {
              'movie_results': [],
              'tv_results': [show],
            },
            '/3/movie/157336' => film,
            '/3/tv/1396' => show,
            _ => throw StateError('Unexpected request'),
          };
        },
      );
      addTearDown(repository.close);
      await repository.loadTmdbToken();
      final rows = await repository.search(
        'https://www.imdb.com/title/tt0816692/?ref_=example',
      );
      expect(rows.single.id, '157336');
      expect(
        (await repository.search('TT0816692')).single.key,
        rows.single.key,
      );
      expect(paths, ['/3/find/tt0816692']);
      final match = await repository.identify(-8, 'tt0816692');
      expect(match.selected?.key, rows.single.key);
      expect(
        (await repository.identifySaved(-8)).selected?.key,
        rows.single.key,
      );

      final tv = await repository.search(
        'https://www.imdb.com/title/tt0903747/',
      );
      expect(tv.single.key, 'TMDB:tv:1396');
      expect(
        (await repository.search(
          'https://www.themoviedb.org/tv/1396-breaking-bad',
        )).single.key,
        tv.single.key,
      );
      expect(
        await repository.search(
          'https://www.themoviedb.org/tv/1396-breaking-bad',
          kind: MetadataKind.movie,
        ),
        isEmpty,
      );
    },
  );

  test(
    'movies and TV with identical TMDB IDs use separate cache entries',
    () async {
      final repository = ChannelMetadataRepository(
        root,
        tmdbVault: _tmdbVault(),
        fetch: (uri, _) async => switch (uri.path) {
          '/3/search/movie' => {
            'results': [
              {...film, 'id': 1396},
            ],
          },
          '/3/search/tv' => {
            'results': [show],
          },
          '/3/movie/1396' => {...film, 'id': 1396, 'runtime': 169},
          '/3/tv/1396' => {...show, 'number_of_episodes': 62},
          _ => throw StateError('Unexpected request'),
        },
      );
      addTearDown(repository.close);
      await repository.loadTmdbToken();
      final rows = await repository.search(
        'Breaking Bad',
        kind: MetadataKind.tvAndFilm,
      );
      expect(rows.map((row) => row.key), ['TMDB:tv:1396', 'TMDB:1396']);
      expect((await repository.titleDetails(rows.first)).episodes, 62);
      expect((await repository.titleDetails(rows.last)).minutes, 169);
    },
  );

  test(
    'legacy automatic matches refresh while user selections remain saved',
    () async {
      const old = ChannelTitle(
        id: 'tt0903747',
        provider: 'Cinemeta',
        title: 'Breaking Bad',
        year: 2008,
      );
      final now = DateTime(2026, 1, 1);
      final oldQuery = sha256.convert(utf8.encode('any-tmdb:breaking bad'));
      await File('${root.path}/search-$oldQuery.json').writeAsString(
        jsonEncode({
          'at': now.toIso8601String(),
          'rows': [old.toJson()],
        }),
      );
      for (final manual in [true, false]) {
        await File('${root.path}/channel-${manual ? -6 : -7}.json')
            .writeAsString(
              jsonEncode({
                'name': old.title,
                'at': now.toIso8601String(),
                'manual': manual,
                'selected': old.toJson(),
              }),
            );
      }
      final requests = <Uri>[];
      final repository = ChannelMetadataRepository(
        root,
        now: () => now,
        tmdbVault: _tmdbVault(),
        fetch: (uri, _) async {
          requests.add(uri);
          if (uri.host == 'graphql.anilist.co') return animeResponse([]);
          return switch (uri.path) {
            '/3/search/movie' => {'results': []},
            '/3/search/tv' => {
              'results': [show],
            },
            '/3/tv/1396' => show,
            _ => throw StateError('Unexpected request'),
          };
        },
      );
      addTearDown(repository.close);
      await repository.loadTmdbToken();
      final pinned = await repository.identify(-6, old.title);
      expect(pinned.selected?.key, old.key);
      expect(pinned.manual, isTrue);
      expect(requests, isEmpty);
      final refreshed = await repository.identify(-7, old.title);
      expect(refreshed.selected?.key, 'TMDB:tv:1396');
      expect(refreshed.manual, isFalse);
      expect(requests.map((uri) => uri.host).toSet(), {
        'graphql.anilist.co',
        'api.themoviedb.org',
      });
    },
  );

  test(
    'manual selection wins a late automatic response and survives renaming',
    () async {
      final pending = Completer<Object?>();
      final repository = ChannelMetadataRepository(
        root,
        fetch: (_, _) => pending.future,
      );
      addTearDown(repository.close);
      final auto = repository.identify(-3, 'Example');
      // Ensure the lookup has started, then pin another title.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await repository.select(-3, 'Example', third);
      pending.complete(animeResponse([anime('Example')]));
      expect((await auto).selected?.id, third.id);
      expect(
        (await repository.identify(-3, 'Renamed channel')).selected?.id,
        third.id,
      );
      expect((await repository.identify(-3, 'Renamed channel')).manual, isTrue);
    },
  );

  test(
    'a failed lookup does not poison the cache or replace saved information',
    () async {
      var offline = false;
      var date = DateTime(2026, 1, 1);
      final repository = ChannelMetadataRepository(
        root,
        now: () => date,
        fetch: (uri, _) async {
          if (offline) throw const HttpException('offline');
          if (uri.host == 'graphql.anilist.co') {
            return animeResponse([anime('Example')]);
          }
          return [];
        },
      );
      addTearDown(repository.close);
      expect((await repository.identify(-4, 'Example')).selected, isNotNull);
      date = date.add(const Duration(days: 8));
      offline = true;
      expect(
        (await repository.identify(-4, 'Example')).selected?.title,
        'Example',
      );
      expect(
        (await repository.identify(-4, 'Different channel name')).selected,
        isNull,
      );
      final unknown = await repository.identify(-5, 'New title');
      expect(unknown.failed, isTrue);
      offline = false;
      expect(
        (await repository.identify(-5, 'Example')).selected?.title,
        'Example',
      );
    },
  );

  test('catalogue artwork URLs survive the search TTL and restart', () async {
    var now = DateTime(2026);
    var requests = 0;
    var offline = false;
    final vault = _tmdbVault();
    ChannelMetadataRepository open() => ChannelMetadataRepository(
      root,
      tmdbVault: vault,
      now: () => now,
      fetch: (uri, _) async {
        requests++;
        if (offline) throw const SocketException('offline');
        return switch (uri.path) {
          '/3/search/movie' => {
            'results': [
              {...film, 'poster_path': '/poster.jpg'},
            ],
          },
          '/3/movie/157336' => {
            ...film,
            'backdrop_path': '/backdrop.jpg',
            'runtime': 169,
          },
          _ => throw StateError('Unexpected request'),
        };
      },
    );

    final original = open();
    await original.loadTmdbToken();
    final preview = (await original.catalogueSearch(
      'Interstellar',
      kind: MetadataKind.movie,
    )).single;
    final details = await original.titleDetails(preview);
    expect(details.banner, 'https://image.tmdb.org/t/p/w780/backdrop.jpg');
    original.close();

    now = now.add(const Duration(days: 30));
    offline = true;
    requests = 0;
    final restarted = open();
    addTearDown(restarted.close);
    final saved = (await restarted.catalogueSearch(
      'Interstellar',
      kind: MetadataKind.movie,
    )).single;
    expect(saved.cover, 'https://image.tmdb.org/t/p/w500/poster.jpg');
    expect((await restarted.titleDetails(saved)).banner, details.banner);
    expect(requests, 0);
  });

  test('catalogue can display an archived poster without exposing the old provider in search', () async {
    const title = ChannelTitle(
      id: 'tt0816692',
      provider: 'Cinemeta',
      title: 'Interstellar',
      format: 'Film',
      cover: 'https://example.com/archived-poster.jpg',
    );
    final query = sha256.convert(utf8.encode('movie-cinemeta:interstellar'));
    await File('${root.path}/search-$query.json').writeAsString(
      jsonEncode({
        'rows': [title.toJson()],
      }),
    );
    var requests = 0;
    final repository = ChannelMetadataRepository(
      root,
      fetch: (_, _) async {
        requests++;
        throw const SocketException('offline');
      },
    );
    addTearDown(repository.close);
    await expectLater(
      repository.search('Interstellar', kind: MetadataKind.movie),
      throwsA(isA<TmdbTokenRequired>()),
    );
    final rows = await repository.catalogueSearch(
      'Interstellar',
      kind: MetadataKind.movie,
    );
    expect(rows.single.cover, title.cover);
    expect(requests, 0);
  });

  test('retries transient artwork responses and caches the image', () async {
    final bytes = await File('assets/branding/video-thumbnail-placeholder.webp')
        .readAsBytes();
    final client = Client([
      Response([], statusCode: 503),
      _ImageResponse(bytes),
    ]);
    await HttpOverrides.runZoned(() async {
      final repository = ChannelMetadataRepository(root);
      try {
        const url = 'https://example.com/poster.webp';
        expect(await (await repository.image(url))?.readAsBytes(), bytes);
        expect(await repository.image(url), isNotNull);
        expect(client.requests, hasLength(2));
      } finally {
        repository.close();
      }
    }, createHttpClient: (_) => client);
  });

  test(
    'a Telegram fallback thumbnail is available offline after restart',
    () async {
      final bytes = await File(
        'assets/branding/video-thumbnail-placeholder.webp',
      ).readAsBytes();
      final repository = ChannelMetadataRepository(root);
      var requests = 0;
      Future<Uint8List?> download() async {
        requests++;
        return bytes;
      }

      final images = await Future.wait([
        repository.videoThumbnailArtwork('-123:1', download),
        repository.videoThumbnailArtwork('-123:1', download),
      ]);
      expect(images, [bytes, bytes]);
      expect(requests, 1);
      repository.close();
      final restarted = ChannelMetadataRepository(root);
      addTearDown(restarted.close);
      expect(
        await restarted.videoThumbnailArtwork('-123:1', () async => null),
        bytes,
      );
    },
  );

  test('a large artwork cache stays available after restart', () async {
    final urls = List.generate(
      140,
      (i) => 'https://example.com/poster-$i.webp',
    );
    final bytes = await File('assets/branding/video-thumbnail-placeholder.webp')
        .readAsBytes();
    final network = Client([for (final _ in urls) _ImageResponse(bytes)]);
    await HttpOverrides.runZoned(() async {
      final repository = ChannelMetadataRepository(root);
      try {
        for (final url in urls) {
          expect(await repository.image(url), isNotNull);
        }
        expect(network.requests, hasLength(urls.length));
      } finally {
        repository.close();
      }
    }, createHttpClient: (_) => network);

    final offline = Client([]);
    await HttpOverrides.runZoned(() async {
      final restarted = ChannelMetadataRepository(root);
      try {
        final files = await Future.wait(urls.map(restarted.image));
        expect(files, everyElement(isNotNull));
        expect(offline.requests, isEmpty);
      } finally {
        restarted.close();
      }
    }, createHttpClient: (_) => offline);
  });

  test(
    'existing artwork is served from disk without an HTTP request',
    () async {
      const url = 'https://example.com/poster.jpg';
      final hash = sha256.convert(utf8.encode(url));
      final file = File('${root.path}/images/$hash.img');
      await file.parent.create(recursive: true);
      await file.writeAsBytes([1, 2, 3]);
      final repository = ChannelMetadataRepository(root);
      addTearDown(repository.close);
      expect((await repository.image(url))?.path, file.path);
    },
  );

  test(
    'movie searches prefer TMDB, cache results, and accept IMDb and TMDB links',
    () async {
      final vault = MemoryVault()..data = {'token': 'fake.header.signature'};
      final requests = <Uri>[];
      const movie = {
        'id': 438631,
        'title': 'Dune',
        'release_date': '2021-09-15',
        'poster_path': '/poster.jpg',
        'vote_average': 8.0,
        'vote_count': 100,
      };
      final repository = ChannelMetadataRepository(
        root,
        tmdbVault: vault,
        fetch: (uri, _) async {
          requests.add(uri);
          return switch (uri.path) {
            '/3/search/movie' => {
              'results': [movie],
            },
            '/3/find/tt1160419' => {
              'movie_results': [movie],
            },
            '/3/movie/438631' => {
              ...movie,
              'runtime': 155,
              'overview': 'A desert world.',
            },
            _ => throw StateError('Unexpected request'),
          };
        },
      );
      addTearDown(repository.close);
      await repository.loadTmdbToken();
      final rows = await repository.search(
        'Dune (2021)',
        kind: MetadataKind.movie,
      );
      expect(requests.single.queryParameters, {
        'query': 'dune',
        'primary_release_year': '2021',
        'include_adult': 'false',
      });
      expect(requests.single.host, 'api.themoviedb.org');
      expect(rows.single.provider, 'TMDB');
      expect(rows.single.cover, 'https://image.tmdb.org/t/p/w500/poster.jpg');
      expect(rows.single.url, 'https://www.themoviedb.org/movie/438631');
      expect(
        (await repository.search(
          'Dune 2021',
          kind: MetadataKind.movie,
        )).single.key,
        rows.single.key,
      );
      expect(requests, hasLength(1));
      expect((await repository.titleDetails(rows.single)).minutes, 155);
      expect(
        (await repository.search(
          'https://www.imdb.com/title/tt1160419/',
          kind: MetadataKind.movie,
        )).single.id,
        '438631',
      );
      expect(requests.last.queryParameters, {'external_source': 'imdb_id'});
      expect(
        (await repository.search(
          'https://www.themoviedb.org/movie/438631-dune',
        )).single.id,
        '438631',
      );
      expect(requests.every((uri) => uri.host == 'api.themoviedb.org'), isTrue);
    },
  );

  test(
    'TMDB movie search retries when the title itself ends in a year',
    () async {
      final requests = <Uri>[];
      final repository = ChannelMetadataRepository(
        root,
        tmdbVault: _tmdbVault(),
        fetch: (uri, _) async {
          requests.add(uri);
          return {
            'results': [
              if (uri.queryParameters['query'] == 'blade runner 2049')
                {
                  'id': 335984,
                  'title': 'Blade Runner 2049',
                  'release_date': '2017-10-04',
                },
            ],
          };
        },
      );
      addTearDown(repository.close);
      await repository.loadTmdbToken();
      final rows = await repository.search(
        'Blade Runner 2049',
        kind: MetadataKind.movie,
      );
      expect(requests.first.queryParameters['primary_release_year'], '2049');
      expect(requests.last.queryParameters['primary_release_year'], isNull);
      expect(
        ChannelTitleMatcher.confident('Blade Runner 2049', rows)?.id,
        '335984',
      );
    },
  );

  test(
    'TMDB token changes retry failed requests and unlock automatic matching',
    () async {
      final vault = MemoryVault();
      final requests = <Uri>[];
      var online = false;
      final repository = ChannelMetadataRepository(
        root,
        tmdbVault: vault,
        fetch: (uri, _) async {
          requests.add(uri);
          if (uri.host == 'graphql.anilist.co') return animeResponse([]);
          expect(uri.host, 'api.themoviedb.org');
          if (!online) throw const TmdbTokenRejected();
          return switch (uri.path) {
            '/3/search/movie' => {
              'results': [film],
            },
            '/3/search/tv' => {'results': []},
            '/3/movie/157336' => film,
            _ => throw StateError('Unexpected request'),
          };
        },
      );
      addTearDown(repository.close);
      await expectLater(
        repository.saveTmdbToken('bad-token'),
        throwsFormatException,
      );
      await expectLater(
        repository.search('Interstellar', kind: MetadataKind.movie),
        throwsA(isA<TmdbTokenRequired>()),
      );
      expect(requests, isEmpty);
      expect((await repository.identify(-4, 'Interstellar')).selected, isNull);

      await repository.saveTmdbToken('fake.first.token');
      expect(vault.data['token'], 'fake.first.token');
      await expectLater(
        repository.search('Interstellar', kind: MetadataKind.movie),
        throwsA(isA<TmdbTokenRejected>()),
      );
      expect(requests.map((uri) => uri.path), ['/', '/3/search/movie']);

      online = true;
      await repository.saveTmdbToken('Bearer fake.second.token');
      expect(
        (await repository.search(
          'Interstellar',
          kind: MetadataKind.movie,
        )).single.provider,
        'TMDB',
      );
      expect(
        (await repository.identify(-4, 'Interstellar')).selected?.key,
        'TMDB:157336',
      );
      await repository.saveTmdbToken('');
      expect(vault.data['token'], isNull);
      expect(vault.data['updatedAt'], greaterThan(0));
      expect(repository.tmdbConfigured, isFalse);
    },
  );
}
