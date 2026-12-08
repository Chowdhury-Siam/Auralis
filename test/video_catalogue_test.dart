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

  test('saved collection edits and old assignment targets survive removing list numbers', () {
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
            const ChannelTitle(id: '1', title: 'Bonus film', provider: 'TMDB'),
          );
    final index = VideoCatalogueIndex(edits)
      ..add(extra)
      ..add(first)
      ..add(second);
    expect(index.groupId(extra.id), index.groupId(first.id));
    expect(index.groupId(first.id), isNot(oldFirst));
    expect(index.groupId(second.id), oldSecond);
    expect(index.group(oldSecond)?.name, 'Extras');
    expect(index.group(oldSecond)?.pinned?.id, '1');
    edits.merge(oldSecond, oldFirst);
    expect(index.refreshEdits(), isTrue);
    expect(index.groups.single.entries, hasLength(3));
  });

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
