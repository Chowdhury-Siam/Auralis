import 'dart:io';

import 'package:auralis/channel_metadata.dart';
import 'package:auralis/models.dart';
import 'package:auralis/video_channel_editions.dart';
import 'package:flutter_test/flutter_test.dart';

const mainTitle = ChannelTitle(
  id: '20458',
  provider: 'AniList',
  title: 'The Irregular at Magic High School',
  format: 'TV',
  episodes: 26,
);
const sequel = ChannelTitle(
  id: '2',
  provider: 'AniList',
  title: 'The Irregular at Magic High School: Visitor Arc',
  format: 'TV',
  episodes: 13,
);
const third = ChannelTitle(
  id: '3',
  provider: 'AniList',
  title: 'The Irregular at Magic High School Season 3',
  format: 'TV',
);
const movie = ChannelTitle(
  id: '4',
  provider: 'AniList',
  title: 'The Girl Who Summons the Stars',
  format: 'MOVIE',
  minutes: 90,
);
const ova = ChannelTitle(
  id: '5',
  provider: 'AniList',
  title: 'A Summer Story',
  format: 'OVA',
);
const ona = ChannelTitle(
  id: '6',
  provider: 'AniList',
  title: 'Online Side Story',
  format: 'ONA',
);
const special = ChannelTitle(
  id: '7',
  provider: 'AniList',
  title: 'Reminiscence Arc',
  format: 'SPECIAL',
);

const relations = {
  '20458': AnimeEditions(
    hasPrequel: false,
    related: [sequel, movie, ova, ona, special],
    sequels: ['2'],
  ),
  '2': AnimeEditions(
    hasPrequel: true,
    related: [third],
    prequels: ['20458'],
    sequels: ['3'],
  ),
};

class Catalogue extends ChannelMetadataRepository {
  Catalogue() : super(Directory('unused'));
  final calls = <String>[];

  @override
  Future<AnimeEditions?> animeEditions(ChannelTitle title) async {
    calls.add(title.id);
    return relations[title.id];
  }
}

void main() {
  test(
    'only visible editions are grouped from explicit and catalogue names',
    () {
      final filenames = {
        'first': '[Judas] Mahouka S1 - 01.mkv',
        'second': '[Judas] Mahouka S2 - 02.mkv',
        'subtitle': 'The Irregular at Magic High School: Visitor Arc - 03.mkv',
        'third': 'Mahouka S3 - 04.mkv',
        'movie': 'The Girl Who Summons the Stars.mkv',
        'ova': 'A Summer Story - 01.mkv',
        'ona': 'Online Side Story - 02.mkv',
        'special': 'Reminiscence Arc.mkv',
        'extra': 'Mahouka S00E01.mp4',
        'unknown': 'Behind the scenes.mp4',
        'other': 'Other Series S01E02.mp4',
        'missing': 'Mahouka S4 - 01.mkv',
      };
      final groups = groupVideoChannelEditions(
        MusicChat(1, mainTitle.title),
        [
          for (final entry in filenames.entries)
            Track(
              id: entry.key,
              title: entry.value,
              artist: '',
              source: mainTitle.title,
            ),
        ],
        const MetadataMatch(selected: mainTitle),
        relations,
      );
      expect(groups.byVideo['first']?.title, mainTitle);
      expect(groups.byVideo['second']?.title, sequel);
      expect(groups.byVideo['subtitle']?.key, groups.byVideo['second']?.key);
      expect(groups.byVideo['third']?.title, third);
      expect(groups.byVideo['movie']?.title, movie);
      expect(groups.byVideo['ova']?.title, ova);
      expect(groups.byVideo['ona']?.title, ona);
      expect(groups.byVideo['special']?.title, special);
      expect(groups.byVideo['extra']?.title, isNull);
      expect(groups.byVideo['unknown'], isNull);
      expect(groups.byVideo['other']?.title, isNull);
      expect(groups.byVideo['other']?.key, isNot(groups.byVideo['first']?.key));
      expect(groups.byVideo['missing']?.label, 'Season 4');
      expect(groups.byVideo['missing']?.title, isNull);
    },
  );

  test(
    'follows a sequel to match later seasons and stops when identified',
    () async {
      final catalogue = Catalogue();
      addTearDown(catalogue.close);
      final found = await loadVideoChannelEditions(catalogue, mainTitle, {
        1,
        2,
        3,
      }, active: () => true);
      expect(found.keys, ['20458', '2']);
      expect(catalogue.calls, ['20458', '2']);
    },
  );
}
