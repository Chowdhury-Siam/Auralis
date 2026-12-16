import 'dart:convert';
import 'dart:io';

import 'package:auralis/lyrics.dart';
import 'package:auralis/models.dart';
import 'package:auralis/native/core.dart';
import 'package:auralis/telegram/library_index_cache.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final requested = Platform.environment.containsKey('AURALIS_CORE_PATH');
  final core = NativeCore.instance;

  test('the configured Rust library and ABI can be loaded', () {
    if (requested) expect(core, isNotNull);
  });

  test('Rust substring filtering matches Dart and respects row boundaries', () {
    final rows = [
      '',
      'sésame 東京',
      'sésame',
      '東京 🎵',
      '🎵 S2 e03',
      'artist 123',
      'artist 124',
    ];
    final index = core!.searchIndex(rows.length, rows)!;
    addTearDown(index.close);
    for (final query in [
      '',
      '東京',
      '🎵',
      'artist 12',
      '123artist',
      'S2 e',
      'sésame東',
    ]) {
      expect(index.withMatches(query, (matches) => matches.toList()), [
        for (final (i, row) in rows.indexed)
          if (row.contains(query)) i,
      ], reason: query);
    }
    final loneSurrogate = String.fromCharCode(0xd800);
    expect(core.searchIndex(1, [loneSurrogate]), isNull);
    expect(
      index.withMatches(loneSurrogate, (matches) => matches.toList()),
      isNull,
    );
    index.close();
    expect(index.withMatches('東京', (matches) => matches.toList()), isNull);
  }, skip: !requested);

  test('native LRC spans preserve Unicode, duplicate cues and offsets', () {
    final rows = [
      '[ar:Fixture]',
      '[offset:-50]',
      '[00:12.5][00:25.123]日本語 🎵',
      '[00:12.50]Translation',
      '[01:99][00:20.00]',
      for (var i = 0; i < 20; i++) '[01:02.29]  original line $i  ',
    ];
    final input = rows.join('\r\n');
    expect(input.length, greaterThan(512));
    final found = core!.scanLrc(input, (time, text) => (time, text.trim()))!;
    expect(found.take(4), [
      (12500, '日本語 🎵'),
      (25123, '日本語 🎵'),
      (12500, 'Translation'),
      (20000, ''),
    ]);
    final lyrics = Lyrics.parse(input);
    expect(lyrics.lines.map((line) => line.time.inMilliseconds), [
      12450,
      19950,
      25073,
      62240,
    ]);
    expect(lyrics.lines.first.text, '日本語 🎵\nTranslation');
    final inline = '[00:01.000]<00:01.500>Word\n${rows.skip(2).join('\n')}';
    expect(core.scanLrc(inline, (time, text) => (time, text)), isNull);
    expect(Lyrics.parse(inline).lines.first.segments, isNotEmpty);
  }, skip: !requested);

  test(
    'the account snapshot reads legacy data, commits to SQLite and recovers',
    () async {
      final root = await Directory.systemTemp.createTemp('auralis-core-');
      addTearDown(() => root.delete(recursive: true));
      final directory = await Directory('${root.path}/one').create();
      final cache = LibraryIndexCache(directory);
      final other = LibraryIndexCache(Directory('${root.path}/another'));
      const channel = MusicChat(7, 'Archive');
      final file = File('${directory.path}/video-7.json');
      await file.writeAsString(
        jsonEncode({
          'version': 1,
          'title': 'Legacy',
          'tracks': [
            {
              'id': '7:500',
              'title': '東京 🎵',
              'artist': '',
              'source': 'Archive',
              'mime': 'video/mp4',
              'date': 2026,
              'size': 10000,
              'duration': 13000,
              'file': 287,
              'remote': 'telegram-remote-id',
              'cover': 11,
              'preview': 'AQID',
              'filename': '東京 S2E03.mp4',
              'caption': 'Episode 3',
            },
          ],
        }),
      );
      final legacy = (await cache.readVideo(channel.id))!;
      expect(legacy.title, 'Legacy');
      expect(legacy.tracks.single.coverPreview, [1, 2, 3]);
      await cache.writeVideo(channel, legacy.tracks);
      final db = File('${directory.path}/snapshots.sqlite3');
      expect(await db.exists(), isTrue);
      final restored = (await LibraryIndexCache(directory)
          .readVideo(channel.id))!;
      expect(restored.title, 'Archive');
      final header = (await cache.readVideoHeader(channel.id))!;
      expect(header.title, restored.title);
      expect(header.tracks, isEmpty);
      final window = (await cache.readVideo(channel.id, limit: 1))!;
      expect(window.tracks.single.originalFilename, '東京 S2E03.mp4');
      expect(window.tracks.single.coverPreview, [1, 2, 3]);
      final pastEnd = (await cache.readVideo(channel.id, offset: 2, limit: 1))!;
      expect(pastEnd.tracks, isEmpty);
      final track = restored.tracks.single;
      expect(track.id, '7:500');
      expect(track.fileId, 287);
      expect(track.remoteFileUniqueId, 'telegram-remote-id');
      expect(track.originalFilename, '東京 S2E03.mp4');
      expect(track.videoCaption, 'Episode 3');
      expect(track.coverPreview, [1, 2, 3]);
      expect(track.duration, const Duration(seconds: 13));
      expect(await other.readVideo(channel.id), isNull);

      final contents = await file.readAsString();
      final previous = await file.lastModified();
      await file.writeAsString(contents.replaceFirst('Legacy', 'Downgraded'));
      await file.setLastModified(previous.add(const Duration(seconds: 5)));
      expect((await cache.readVideo(channel.id))?.title, 'Downgraded');
      await cache.writeVideo(channel, legacy.tracks);
      expect((await cache.readVideo(channel.id))?.title, 'Archive');
      await db.writeAsString('broken database');
      expect((await cache.readVideo(channel.id))?.title, 'Downgraded');
      await cache.writeVideo(channel, legacy.tracks);
      expect((await cache.readVideo(channel.id))?.title, 'Archive');
    },
    skip: !requested,
  );
}
