import 'dart:convert';

import 'package:auralis/channel_metadata.dart';
import 'package:auralis/library_content.dart';
import 'package:auralis/models.dart';
import 'package:auralis/sync/merge_projection.dart';
import 'package:auralis/sync/merge_replica.dart';
import 'package:auralis/video_catalogue.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

const _channel = -100123;

Track _track(int id, String filename, {String? caption, int minutes = 0}) =>
    Track(
      id: '$_channel:$id',
      title: filename.replaceFirst(RegExp(r'\.mkv$'), ''),
      originalFilename: filename,
      videoCaption: caption,
      artist: '',
      source: 'Cinema archive',
      duration: Duration(minutes: minutes),
    );

void main() {
  test(
    'worker parsing and reconcile preserve keys and portable assignments',
    () async {
      final tracks = [
        for (var index = 1; index <= 40; index++)
          _track(index, 'Archive Drama S01E$index [1080p BluRay HEVC].mkv'),
      ];
      final edits = VideoCatalogueEdits(
        PortableContent(MemorySettings()),
        _channel,
      );
      final split = VideoCatalogueEdits.newCollectionId();
      edits.assign(tracks.last.id, split);
      final syncIndex = VideoCatalogueIndex(edits)..addAll(tracks);
      final asyncIndex = VideoCatalogueIndex(edits)
        ..addPrepared(await PreparedVideoCatalogueBatch.parse(tracks));
      expect(
        tracks.map((track) => asyncIndex.groupId(track.id)),
        tracks.map((track) => syncIndex.groupId(track.id)),
      );
      final updated = _track(2, 'A Different Story S02E02.mkv');
      final reconciled = asyncIndex.reconcile([
        tracks.first,
        updated,
        ...tracks.skip(3),
      ], await PreparedVideoCatalogueBatch.parse([updated]));
      expect(reconciled.groupId(tracks.last.id), split);
      expect(reconciled.entry(updated.id)?.name, 'A Different Story');
      expect(reconciled.entry(tracks[2].id), isNull);
      expect(edits.assignment(tracks.last.id), split);
    },
  );

  test('Mixed Media hides release tags in fallback episode titles', () {
    final track = _track(11, 'Bakemonogatari 01 [1080p BDRip].mkv');
    final entry = catalogueVideo(track);
    expect(entry.displayTitle, 'Bakemonogatari 01');
    expect(entry.searchable, contains('1080p bdrip'));
    expect(entry.track.originalFilename, 'Bakemonogatari 01 [1080p BDRip].mkv');
  });

  test('official franchise links join editions without joining a crossover’s parents', () {
    final edits = VideoCatalogueEdits(
      PortableContent(MemorySettings()),
      _channel,
    );
    final index = VideoCatalogueIndex(edits);
    final first = _track(
      401,
      '[SubsPlease] Northern Lights S01E01 [1080p HEVC Dual Audio].mkv',
    );
    final second = _track(
      402,
      '[Erai-raws] The Long Winter S01E01 [720p x264 English Sub].mkv',
    );
    final ova = _track(403, 'A Restless Night - Episode 01.mkv');
    final ona = _track(404, 'Cloud Dispatch S01E01.mkv');
    final movie = _track(
      405,
      'Northern Lights - Midnight Sun Movie.mkv',
      minutes: 90,
    );
    final unrelated = _track(406, 'Northern Lights Academy S01E01.mkv');
    final crossover = _track(407, 'Festival of Stars Movie.mkv', minutes: 90);
    final picked = _track(408, 'S01E02-The Return.mkv');
    const main = ChannelTitle(
      id: '401',
      provider: 'AniList',
      title: 'Northern Lights: Aurora',
      aliases: ['Northern Lights'],
      format: 'TV',
      year: 2020,
      cover: 'https://example.com/first.jpg',
    );
    const next = ChannelTitle(
      id: '402',
      provider: 'AniList',
      title: 'The Long Winter',
      aliases: ['Northern Lights Season 2'],
      format: 'TV',
      year: 2022,
      cover: 'https://example.com/next.jpg',
    );
    const bridge = ChannelTitle(
      id: '403',
      provider: 'AniList',
      title: 'Northern Lights: Aurora - The Movie: Midnight Sun',
      format: 'MOVIE',
      year: 2021,
      cover: 'https://example.com/film.jpg',
    );
    const special = ChannelTitle(
      id: '404',
      provider: 'AniList',
      title: 'A Restless Night',
      format: 'OVA',
      episodes: 1,
    );
    const online = ChannelTitle(
      id: '405',
      provider: 'AniList',
      title: 'Cloud Dispatch',
      format: 'ONA',
    );
    const academy = ChannelTitle(
      id: '406',
      provider: 'AniList',
      title: 'Northern Lights Academy',
      format: 'TV',
      year: 2021,
    );
    const festival = ChannelTitle(
      id: '407',
      provider: 'AniList',
      title: 'Festival of Stars Movie',
      format: 'MOVIE',
    );
    index.addAll([
      first,
      second,
      ova,
      ona,
      movie,
      unrelated,
      crossover,
      picked,
    ]);
    final firstId = index.groupId(first.id)!;
    final secondId = index.groupId(second.id)!;
    final otherId = index.groupId(unrelated.id)!;
    final festivalId = index.groupId(crossover.id)!;
    edits.assign(picked.id, secondId);
    expect(index.refreshEdits(), isTrue);
    index.acceptAnimeMatches(
      {firstId: main, secondId: next, otherId: academy, festivalId: festival},
      relations: const {
        '401': AnimeEditions(
          hasPrequel: false,
          related: [bridge, special, online, festival, academy],
          sequels: ['403'],
          relationTypes: {
            '403': 'SEQUEL',
            '404': 'SIDE_STORY',
            '405': 'SPIN_OFF',
            '407': 'SIDE_STORY',
            '406': 'CHARACTER',
          },
        ),
        '402': AnimeEditions(
          hasPrequel: true,
          related: [bridge],
          prequels: ['403'],
          relationTypes: {'403': 'PREQUEL'},
        ),
        '406': AnimeEditions(
          hasPrequel: false,
          related: [festival],
          relationTypes: {'407': 'SIDE_STORY'},
        ),
      },
    );

    expect(
      index.group(firstId)!.entries.map((entry) => entry.track),
      unorderedEquals([first, second, ova, ona, movie, picked]),
    );
    expect(index.recognizedTitle(firstId)?.cover, main.cover);
    expect(index.familyEdition(movie.id)?.cover, bridge.cover);
    expect(index.familyEdition(second.id)?.cover, next.cover);
    expect(index.entry(second.id)?.section, 'Season 2');
    expect(index.entry(ova.id)?.section, 'Specials');
    expect(index.entry(ona.id)?.section, 'ONAs');
    expect(index.entry(movie.id)?.section, 'Films');
    expect(index.groupId(unrelated.id), otherId);
    expect(index.groupId(crossover.id), festivalId);
    expect(edits.assignment(picked.id), secondId);
  });

  test('a film trilogy groups through official links without a TV anchor', () {
    final index = VideoCatalogueIndex(
      VideoCatalogueEdits(PortableContent(MemorySettings()), _channel),
    );
    final first = _track(421, 'Ashes of Tomorrow.mkv', minutes: 90);
    final last = _track(422, 'The Last Ember.mkv', minutes: 90);
    const origin = ChannelTitle(
      id: '421',
      provider: 'AniList',
      title: 'Ashes of Tomorrow',
      year: 2010,
      format: 'MOVIE',
    );
    const middle = ChannelTitle(
      id: '422',
      provider: 'AniList',
      title: 'City of Fire',
      year: 2011,
      format: 'MOVIE',
    );
    const sequel = ChannelTitle(
      id: '423',
      provider: 'AniList',
      title: 'The Last Ember',
      year: 2012,
      format: 'MOVIE',
    );
    index.addAll([last, first]);
    final firstId = index.groupId(first.id)!;
    final lastId = index.groupId(last.id)!;
    index.acceptAnimeMatches(
      {lastId: sequel, firstId: origin},
      relations: const {
        '421': AnimeEditions(
          hasPrequel: false,
          related: [middle],
          sequels: ['422'],
          relationTypes: {'422': 'SEQUEL'},
        ),
        '423': AnimeEditions(
          hasPrequel: true,
          related: [middle],
          prequels: ['422'],
          relationTypes: {'422': 'PREQUEL'},
        ),
      },
    );
    expect(index.groups.single.id, firstId);
    expect(index.familyEdition(last.id), sequel);
    expect(index.entry(last.id)?.section, 'Films');
  });

  test('groups numbered and compact filenames across Telegram pages', () {
    final edits = VideoCatalogueEdits(
      PortableContent(MemorySettings()),
      _channel,
    );
    final index = VideoCatalogueIndex(edits);
    final original = [
      _track(301, 'Dragon Ball 131 Walking Their Own Ways.mkv', minutes: 24),
      _track(302, 'Dragon Ball 132 Hotter Than Lava.mkv', minutes: 24),
      _track(303, 'Dragon Ball 133 Changes.mkv', minutes: 24),
      _track(304, 'Dragon Ball 02 The Emperor’s Quest.mkv', minutes: 24),
    ];
    final gt = [
      _track(311, 'Dragon Ball GT - 01 devastating wish.mkv', minutes: 24),
      _track(312, 'Dragon Ball GT - 02 pan blasts off.mkv', minutes: 24),
      _track(313, 'Dragon Ball GT - 03 terror on imecka.mkv', minutes: 24),
    ];
    final z = [
      _track(321, 'Dragon Ball Z 27 Nimbus Speed.mkv', minutes: 24),
      _track(322, 'Dragon Ball Z 28 Goku’s Arrival.mkv', minutes: 24),
      _track(323, 'Dragon Ball Z 29 Battle Begins.mkv', minutes: 24),
      _track(
        324,
        "Dragon Ball Z 123 Goku's Special Technique.mkv",
        minutes: 24,
      ),
    ];
    final ronja = [
      _track(331, "Ronja, the Robber's DaughterS01E02.mkv"),
      _track(332, "Ronja, the Robber's DaughterS01E03.mkv"),
    ];
    final monster = [
      for (var episode = 72; episode <= 74; episode++)
        _track(340 + episode, '[Monster] 720p - S01E$episode.mkv'),
    ];
    final ova = _track(351, 'One Punch Man - S01OVA01.mkv');
    final main = _track(352, 'One-Punch Man S01E04.mkv');
    final unnamed = _track(353, 'S02E12-Summer Festival [B1BF6F63].mkv');
    final oneOff = _track(354, 'District 9.mkv', minutes: 25);
    final manual = _track(355, 'Dragon Ball 04 Oolong the Terrible.mkv');
    final manualId = VideoCatalogueEdits.newCollectionId();
    edits
      ..rename(manualId, 'Keep this card separate')
      ..assign(manual.id, manualId);
    index.addAll([original[0], gt[1], z[0], ronja[0], monster[2], ova, manual]);
    expect(index.groupId(monster[2].id), uncategorizedVideos);
    index.addAll([
      ...original.skip(1),
      gt[0],
      gt[2],
      ...z.skip(1),
      ronja[1],
      ...monster.take(2),
      main,
      unnamed,
      oneOff,
    ]);

    void expectSeries(List<Track> tracks, String label, List<int> episodes) {
      final ids = tracks.map((track) => index.groupId(track.id)).toSet();
      expect(ids, hasLength(1), reason: label);
      final group = index.group(ids.single!)!;
      expect(group.name, label);
      expect(
        group.entries.map((entry) => entry.episode),
        unorderedEquals(episodes),
      );
    }

    expectSeries(original, 'Dragon Ball', [2, 131, 132, 133]);
    expectSeries(gt, 'Dragon Ball GT', [1, 2, 3]);
    expectSeries(z, 'Dragon Ball Z', [27, 28, 29, 123]);
    expectSeries(ronja, "Ronja, the Robber's Daughter", [2, 3]);
    expectSeries(monster, 'Monster', [72, 73, 74]);
    expect(index.groupId(ova.id), index.groupId(main.id));
    expect(index.entry(ova.id)?.section, 'Specials');
    expect(index.entry(ova.id)?.season, 1);
    expect(index.entry(ova.id)?.episode, 1);
    expect(index.groupId(unnamed.id), uncategorizedVideos);
    expect(index.entry(oneOff.id)?.episode, isNull);
    expect(index.groupId(manual.id), manualId);
    expect(index.group(manualId)?.name, 'Keep this card separate');
  });

  test(
    'keeps numbered films individually selectable under a verified series',
    () {
      final index = VideoCatalogueIndex(
        VideoCatalogueEdits(PortableContent(MemorySettings()), _channel),
      );
      final main = _track(361, 'Naruto S01E12.mkv', minutes: 24);
      final first = _track(
        362,
        'Naruto Shippuden Movie 01~ @Uploader Name.mkv',
        minutes: 90,
      );
      final second = _track(
        363,
        'Naruto Shippuden Movie 02 Bonds~ @Uploader Name.mkv',
        minutes: 90,
      );
      index.addAll([first, second, main]);
      final id = index.groupId(main.id)!;
      expect(index.groupId(first.id), isNot(id));
      index.acceptAnimeMatches({
        id: const ChannelTitle(
          id: '360',
          provider: 'AniList',
          title: 'Naruto',
          aliases: ['Naruto: Shippuden'],
          format: 'TV',
        ),
      });
      expect(index.groupId(first.id), id);
      expect(index.groupId(second.id), id);
      final one = index.entry(first.id)!.numberedFilm!;
      final two = index.entry(second.id)!.numberedFilm!;
      expect(one.label, 'Movie 01');
      expect(two.label, 'Movie 02 Bonds');
      expect(one.key, isNot(two.key));
    },
  );

  test('one anime card retains individual seasons, films and specials', () {
    final edits = VideoCatalogueEdits(
      PortableContent(MemorySettings()),
      _channel,
    );
    final index = VideoCatalogueIndex(edits);
    final root = _track(120, 'Classroom of the Elite S01E01.mkv');
    final second = _track(
      121,
      'Classroom of the Elite Second Year - Episode 1.mkv',
    );
    final third = _track(122, 'Youkoso Elite Third Year - Episode 1.mkv');
    final movie = _track(
      123,
      'Classroom of the Elite: The Motion Picture.mkv',
      minutes: 90,
    );
    final special = _track(124, 'Classroom of the Elite - Quieter Days.mkv');
    final similar = _track(125, 'Classroom for Heroes S01E01.mkv');
    final spinoff = _track(126, 'Classroom of the Elite Reimagined S01E01.mkv');
    index.addAll([movie, special, third, second, root, similar, spinoff]);
    final rootId = index.groupId(root.id)!;
    final secondId = index.groupId(second.id)!;
    final thirdId = index.groupId(third.id)!;
    final specialId = index.groupId(special.id)!;
    expect(secondId, isNot(rootId));
    expect(index.groupId(movie.id), rootId);
    expect(index.entry(movie.id)?.section, 'Films');

    const main = ChannelTitle(
      id: '21',
      provider: 'AniList',
      title: 'Classroom of the Elite',
      format: 'TV',
      year: 2017,
    );
    const s2 = ChannelTitle(
      id: '22',
      provider: 'AniList',
      title: 'Classroom of the Elite Season 2',
      format: 'TV',
      year: 2022,
    );
    const s3 = ChannelTitle(
      id: '23',
      provider: 'AniList',
      title: 'Youkoso Elite Third Year',
      format: 'TV',
      year: 2024,
    );
    const extra = ChannelTitle(
      id: '24',
      provider: 'AniList',
      title: 'Classroom of the Elite Quieter Days',
      format: 'SPECIAL',
    );
    const alternate = ChannelTitle(
      id: '25',
      provider: 'AniList',
      title: 'Classroom of the Elite Reimagined',
      format: 'TV',
      year: 2025,
    );
    index.acceptAnimeMatches({
      secondId: s2,
      rootId: main,
      thirdId: s3,
      specialId: extra,
    });
    expect(index.groupId(second.id), rootId);
    expect(index.entry(second.id)?.season, 2);
    expect(index.groupId(third.id), isNot(rootId));

    index.acceptAnimeRelations(const {
      '21': AnimeEditions(
        hasPrequel: false,
        related: [s2, extra, alternate],
        sequels: ['22'],
      ),
      '22': AnimeEditions(
        hasPrequel: true,
        related: [main, s3],
        prequels: ['21'],
        sequels: ['23'],
      ),
    });
    expect(index.recognizedTitle(rootId), main);
    expect(
      index.group(rootId)!.entries.map((e) => e.track.id),
      unorderedEquals([root.id, second.id, third.id, movie.id, special.id]),
    );
    expect(index.entry(third.id)?.section, 'Season 3');
    expect(index.familyEdition(third.id), s3);
    expect(index.entry(special.id)?.section, 'Specials');
    expect(index.groupId(similar.id), isNot(rootId));
    expect(index.groupId(spinoff.id), isNot(rootId));
    edits.rename(thirdId, 'My catalogue');
    edits.setTitle(thirdId, s3);
    expect(index.refreshEdits(), isTrue);
    expect(index.groupId(third.id), rootId);
    expect(index.group(rootId)?.name, 'My catalogue');
    expect(index.group(rootId)?.pinnedSourceId, thirdId);
    expect(index.group(rootId)?.pinned, isNotNull);
    final split = VideoCatalogueEdits.newCollectionId();
    edits
      ..rename(split, 'My separate season')
      ..assign(third.id, split);
    expect(index.refreshEdits(), isTrue);
    expect(index.groupId(third.id), split);
    expect(index.group(split)?.name, 'My separate season');
  });

  test('uses known series to group unmarked episodes and SP specials', () {
    final index = VideoCatalogueIndex(
      VideoCatalogueEdits(PortableContent(MemorySettings()), _channel),
    );
    final aho = _track(
      201,
      'Aho Girl 03 Security in Senior Citizenship! Aho Girl.mkv',
    );
    final finalBattle = _track(
      202,
      'Aho Girl 11 Final Battle! Decisive Blow! Aho Girl.mkv',
    );
    final bake = _track(203, 'Bakemonogatari 10.mkv');
    final special = _track(204, 'Daily Lives of High School Boys - SP01.mkv');
    final numberedMovie = _track(205, 'Bakemonogatari 2.mkv', minutes: 80);
    final numberInName = _track(206, 'Mob Psycho 100 11 Area 51.mkv');
    index.addAll([
      aho,
      finalBattle,
      bake,
      special,
      numberedMovie,
      numberInName,
    ]);
    expect(index.entry(aho.id)?.episode, isNull);
    expect(index.entry(bake.id)?.episode, isNull);
    expect(index.entry(special.id)?.episode, 1);
    expect(index.entry(special.id)?.section, 'Specials');
    index.addAll([
      _track(211, 'AHO-GIRL 01.mkv'),
      _track(212, 'Bakemonogatari 09.mkv'),
      _track(213, 'Daily Lives of High School Boys S01E01.mkv'),
      _track(214, 'Mob Psycho 100 S01E01.mkv'),
      _track(215, 'Daily Lives of High School Boys - SP02.mkv'),
    ]);
    List<VideoCatalogueEntry> collection(Track track) =>
        index.group(index.groupId(track.id)!)!.entries;
    expect(
      collection(aho).map((entry) => entry.episode),
      unorderedEquals([1, 3, 11]),
    );
    expect(
      collection(bake).map((entry) => entry.episode),
      unorderedEquals([9, 10]),
    );
    expect(
      collection(special).where((entry) => entry.section == 'Specials'),
      hasLength(2),
    );
    expect(
      collection(numberInName).map((entry) => entry.episode),
      unorderedEquals([1, 11]),
    );
    expect(collection(numberedMovie), hasLength(1));
  });

  test(
    'joins verified anime aliases while preserving edits and distinct editions',
    () {
      final edits = VideoCatalogueEdits(
        PortableContent(MemorySettings()),
        _channel,
      );
      final index = VideoCatalogueIndex(edits);
      final boruto = _track(221, 'Boruto S01E25.mkv');
      final full = _track(222, 'Boruto Naruto Next Generations S01E01.mkv');
      final bungo = _track(223, 'Bungo Stray Dogs S01E01.mkv');
      final bungou = _track(224, 'Bungou Stray Dogs S02E08.mkv');
      final spinoff = _track(225, 'Bungo Stray Dogs WAN! S01E01.mkv');
      final film = _track(226, 'Boruto (2015).mkv', minutes: 90);
      final edition = _track(227, 'Bungou Stray Dogs S03E01.mkv');
      final manual = VideoCatalogueEdits.newCollectionId();
      edits
        ..rename(manual, 'My picks')
        ..assign(edition.id, manual);
      index.addAll([boruto, full, bungo, bungou, spinoff, film, edition]);
      final borutoGroup = index.groupId(full.id)!;
      final bungoGroup = index.groupId(bungo.id)!;
      final originalAlias = index.groupId(bungou.id)!;
      index.acceptAnimeMatches({
        borutoGroup: const ChannelTitle(
          provider: 'AniList',
          id: '97938',
          title: 'Boruto: Naruto Next Generations',
          format: 'TV',
          year: 2017,
        ),
        bungoGroup: const ChannelTitle(
          provider: 'AniList',
          id: '21311',
          title: 'Bungo Stray Dogs',
          aliases: ['Bungou Stray Dogs'],
          format: 'TV',
          year: 2016,
        ),
      });
      expect(index.groupId(boruto.id), borutoGroup);
      expect(index.groupId(bungou.id), bungoGroup);
      expect(index.recognizedTitle(bungoGroup)?.provider, 'AniList');
      expect(index.groupId(spinoff.id), isNot(bungoGroup));
      expect(index.groupId(film.id), isNot(borutoGroup));
      expect(index.groupId(edition.id), manual);
      edits.rename(originalAlias, 'Saved title');
      expect(index.refreshEdits(), isTrue);
      expect(index.groupId(bungou.id), bungoGroup);
      expect(index.group(bungoGroup)?.name, 'Saved title');
    },
  );

  test('isolates list numbering from names, grouping and catalogue search', () {
    final first = _track(1, '01. The Expanse S01E01.mkv');
    final second = _track(2, '02 The Expanse S01E02.mkv');
    final edits = VideoCatalogueEdits(
      PortableContent(MemorySettings()),
      _channel,
    );
    final index = VideoCatalogueIndex(edits)
      ..add(first)
      ..add(second);
    final group = index.groups.single;
    expect(group.name, 'The Expanse');
    expect(group.entries.map((entry) => entry.episode), [1, 2]);
    expect(group.entries.first.displayTitle, 'The Expanse S01E01');
    expect(first.originalFilename, '01. The Expanse S01E01.mkv');
    final captioned = catalogueVideo(
      _track(3, 'VID_20260101.mkv', caption: 'Series: 01. Tokyo Ghoul'),
    );
    expect(captioned.name, 'Tokyo Ghoul');
    expect(
      ChannelTitleMatcher.confident('02. Tokyo Ghoul', const [
        ChannelTitle(id: '1', title: 'Tokyo Ghoul', provider: 'AniList'),
      ])?.title,
      'Tokyo Ghoul',
    );
  });

  test(
    'saved collection edits and old assignment targets survive removing list numbers',
    () {
      final first = _track(1, '01. The Expanse S01E01.mkv');
      final second = _track(2, '02. The Expanse S01E02.mkv');
      final extra = _track(3, 'VID_20260101.mkv');
      final oldFirst = 'auto-${sha256.convert(utf8.encode('01 the expanse'))}';
      final oldSecond = 'auto-${sha256.convert(utf8.encode('02 the expanse'))}';
      final edits =
          VideoCatalogueEdits(PortableContent(MemorySettings()), _channel)
            ..assign(extra.id, oldFirst)
            ..rename(oldSecond, '02. Extras')
            ..setTitle(
              oldSecond,
              const ChannelTitle(
                id: '1',
                title: 'Bonus film',
                provider: 'TMDB',
              ),
            );
      final index = VideoCatalogueIndex(edits)
        ..add(extra)
        ..add(first)
        ..add(second);
      expect(index.groupId(extra.id), index.groupId(first.id));
      expect(index.groupId(first.id), isNot(oldFirst));
      expect(index.groupId(second.id), index.groupId(first.id));
      expect(index.groups.single.name, 'Extras');
      expect(index.groups.single.pinned?.id, '1');
      expect(index.groups.single.pinnedSourceId, oldSecond);
      edits.merge(oldSecond, oldFirst);
      expect(index.refreshEdits(), isTrue);
      expect(index.groups.single.entries, hasLength(3));
    },
  );

  test('a named cut with a release year joins its original film', () {
    final original = catalogueVideo(_track(20, 'Blade Runner (1982).mkv'));
    final cut = catalogueVideo(
      _track(21, "Blade Runner (1982) - Director's cut.mkv"),
    );
    final remake = catalogueVideo(_track(22, 'Blade Runner (2026).mkv'));
    expect(cut.autoKey, original.autoKey);
    expect(cut.section, 'Director’s cut');
    expect(remake.autoKey, isNot(original.autoKey));
  });

  test('one series keeps the single-series experience until independent titles arrive', () {
    final edits = VideoCatalogueEdits(
      PortableContent(MemorySettings()),
      _channel,
    );
    final index = VideoCatalogueIndex(edits);
    final first = _track(1, 'The Expanse.S01E02.1080p.mkv');
    final second = _track(2, 'The Expanse.S02E01.mkv');
    final film = _track(3, 'Dune (2021).mkv');
    final duplicate = _track(4, 'Dune (1984).mkv');
    final special = _track(6, 'The Expanse - Special - The Making Of.mkv');
    index
      ..add(first)
      ..add(second)
      ..add(first)
      ..add(special);
    expect(index.mixed, isFalse);
    final series = index.groups.single;
    expect(series.entries.map((entry) => entry.section), [
      'Season 1',
      'Season 2',
      'Specials',
    ]);
    expect(series.entries.first.track, same(first));
    expect(
      series.entries.first.track.originalFilename,
      'The Expanse.S01E02.1080p.mkv',
    );

    index
      ..add(film)
      ..add(duplicate);
    expect(index.mixed, isTrue);
    expect(index.groups.map((group) => group.year).whereType<int>(), [
      2021,
      1984,
    ]);
    expect(index.group(series.id), same(series));
    edits.setMode(VideoChannelMode.singleSeries);
    expect(index.refreshEdits(), isTrue);
    expect(index.mixed, isFalse);
    edits.setMode(VideoChannelMode.mixedMedia);
    index.refreshEdits();
    expect(index.mixed, isTrue);
  });

  test(
    'caption metadata can classify a generic filename without replacing it',
    () {
      final documentary = _track(
        9,
        'VID_20260101.mkv',
        caption: 'Documentary: Planet Earth\nSeason 2 Episode 3',
      );
      final entry = catalogueVideo(documentary);
      expect(entry.name, 'Planet Earth');
      expect(entry.type, CatalogueType.documentary);
      expect(entry.section, 'Season 2');
      expect(entry.episode, 3);
      expect(entry.track, same(documentary));
      expect(
        catalogueVideo(_track(10, 'VID_20260101.mkv')).autoKey,
        uncategorizedVideos,
      );
      expect(
        catalogueVideo(_track(11, 'The Lego Movie (2014).mkv')).name,
        'The Lego Movie',
      );
    },
  );

  test('recognizes anime title fields and season packs', () {
    final episode = catalogueVideo(
      _track(12, 'VID_20260101.mkv', caption: '🎬 Anime: Pluto\nEpisode: 3'),
    );
    expect(episode.name, 'Pluto');
    expect(episode.type, CatalogueType.anime);
    expect(episode.episode, 3);

    final pack = catalogueVideo(
      _track(13, '[ToonsHub] Pluto S01E01-E08 (1080p).mkv'),
    );
    expect(pack.autoKey, episode.autoKey);
    expect(pack.season, 1);
    expect(pack.episode, isNull);
  });

  test(
    'anime matches distinguish a film, a special and a same-name remake',
    () {
      final catalogue =
          VideoCatalogueIndex(
            VideoCatalogueEdits(PortableContent(MemorySettings()), _channel),
          )..add(
            _track(
              14,
              'Star Voyage S01E01.mkv',
              caption: 'Anime: Star Voyage (2024)',
            ),
          );
      final group = catalogue.groups.single;
      const candidates = [
        ChannelTitle(
          id: '1',
          provider: 'AniList',
          title: 'Star Voyage',
          year: 2024,
          format: 'MOVIE',
        ),
        ChannelTitle(
          id: '2',
          provider: 'AniList',
          title: 'Star Voyage',
          year: 2024,
          format: 'SPECIAL',
        ),
        ChannelTitle(
          id: '3',
          provider: 'AniList',
          title: 'Star Voyage',
          year: 1999,
          format: 'TV',
        ),
        ChannelTitle(
          id: '4',
          provider: 'AniList',
          title: 'Hoshi no Tabi',
          aliases: ['Star Voyage'],
          year: 2024,
          format: 'TV',
        ),
      ];
      expect(group.year, 2024);
      expect(matchVideoCatalogueTitle(group, candidates)?.id, '4');
      expect(matchVideoCatalogueTitle(group, candidates.take(3)), isNull);
    },
  );

  test(
    'collection edits merge independently and redirects include new videos',
    () {
      final local = MemorySettings();
      final remote = MemorySettings();
      final localEdits = VideoCatalogueEdits(PortableContent(local), _channel);
      final remoteEdits = VideoCatalogueEdits(
        PortableContent(remote),
        _channel,
      );
      final index = VideoCatalogueIndex(localEdits);
      final lookup = VideoCatalogueIndex(remoteEdits);
      final first = _track(1, 'The Expanse S01E01.mkv');
      final extra = _track(2, 'The Expanse Bonus S01E01.mkv');
      final incoming = _track(3, 'The Expanse Bonus S01E02.mkv');
      for (final target in [index, lookup]) {
        target
          ..add(first)
          ..add(extra);
      }
      final series = index.groupId(first.id)!;
      final incorrect = index.groupId(extra.id)!;
      final newCollection = VideoCatalogueEdits.newCollectionId();
      localEdits.setMode(VideoChannelMode.mixedMedia);
      localEdits.merge(incorrect, series);
      localEdits.setTitle(
        series,
        const ChannelTitle(
          id: 'tt3230854',
          provider: 'TMDB',
          title: 'The Expanse',
        ),
      );
      remoteEdits.rename(newCollection, 'Bonus footage');
      remoteEdits.assign(extra.id, newCollection);
      // Feed the same independent portable records through the production merge
      // projection used by both devices.
      final base = MergeReplica(account: 'account', device: 'left');
      final next = base.copy();
      next.records.addAll(MergeProjection(local).read(base, local.toJson()));
      next.records.addAll(MergeProjection(remote).read(base, remote.toJson()));
      MergeProjection(local).apply(next, base, next.records.keys.toSet());
      MergeProjection(remote).apply(next, base, next.records.keys.toSet());
      for (final target in [index, lookup]) {
        target
          ..refreshEdits()
          ..add(incoming);
        expect(target.mode, VideoChannelMode.mixedMedia);
        expect(target.groupId(extra.id), newCollection);
        expect(target.group(newCollection)?.name, 'Bonus footage');
        expect(target.groupId(incoming.id), series);
        expect(target.group(series)?.pinned?.id, 'tt3230854');
      }
    },
  );

  test('concurrent redirects resolve to one collection without looping', () {
    final edits = VideoCatalogueEdits(
      PortableContent(MemorySettings()),
      _channel,
    );
    final index = VideoCatalogueIndex(edits);
    final first = _track(1, 'Alpha S01E01.mkv');
    final second = _track(2, 'Bravo S01E01.mkv');
    index
      ..add(first)
      ..add(second);
    final left = index.groupId(first.id)!;
    final right = index.groupId(second.id)!;
    edits.merge(left, right);
    edits.merge(right, left);
    index.refreshEdits();
    expect(index.groups.single.entries.length, 2);
    expect(index.groupId(first.id), index.groupId(second.id));
  });
}
