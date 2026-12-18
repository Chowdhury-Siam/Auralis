import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:auralis/models.dart';
import 'package:auralis/player.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/telegram/stream_proxy.dart';

import 'fakes.dart';

void main() {
  test('Telegram audio and audio documents preserve metadata; other documents are rejected', () {
    final message = <String, dynamic>{
      'id': 100,
      'chat_id': -20,
      'date': 1700000000,
      'content': {
        '@type': 'messageAudio',
        'audio': {
          'title': 'Night drive',
          'performer': 'Example artist',
          'duration': 210,
          'album_cover_minithumbnail': {'data': 'AQID'},
          'file_name': 'night.mp3',
          'mime_type': 'audio/mpeg',
          'album_cover_thumbnail': {
            'width': 90,
            'height': 90,
            'file': {'id': 90},
          },
          'external_album_covers': [
            {
              'width': 640,
              'height': 640,
              'file': {'id': 91},
            },
          ],
          'audio': {'id': 7, 'size': 5000},
        },
      },
    };
    final track = Track.fromMessage(message, 'My channel')!;
    expect(track.title, 'Night drive');
    expect(track.fileId, 7);
    expect(track.coverFileId, 91);
    expect(track.duration.inSeconds, 210);
    expect(track.date, 1700000000);
    expect(track.coverPreview, [1, 2, 3]);
    message['content'] = {
      '@type': 'messageDocument',
      'document': {
        'file_name': 'music.FLAC',
        'minithumbnail': {'data': 'BAUG'},
        'thumbnail': {
          'file': {'id': 92},
        },
        'document': {'id': 8, 'size': 10},
      },
    };
    expect(Track.fromMessage(message, 'Chat')!.title, 'music');
    expect(Track.fromMessage(message, 'Chat')!.coverFileId, 92);
    expect(Track.fromMessage(message, 'Chat')!.coverPreview, [4, 5, 6]);
    message['content']['document']['file_name'] = 'readme.pdf';
    expect(Track.fromMessage(message, 'Chat'), isNull);
    message['content'] = {'@type': 'messageVoiceNote'};
    expect(Track.fromMessage(message, 'Chat'), isNull);
  });

  test('channel previews decode safely and invalid previews use fallback', () {
    final chat = MusicChat.fromChat({
      'id': -1,
      'title': 'Music',
      'type': {'@type': 'chatTypeSupergroup', 'is_channel': true},
      'photo': {
        'minithumbnail': {'data': 'AQID'},
      },
    });
    expect(chat!.photoPreview, [1, 2, 3]);
    expect(decodePreview('%%%'), isNull);
    expect(decodePreview('A' * 70000), isNull);
    expect(decodePreview(null), isNull);
  });

  test('Library sort merges channel dates and handles case, ties and unknown fields', () {
    const a = Track(
      id: '1',
      title: 'beta',
      artist: 'Zed',
      source: 'One',
      date: 300,
      duration: Duration(seconds: 60),
    );
    const b = Track(
      id: '2',
      title: 'Alpha',
      artist: 'able',
      source: 'Two',
      date: 100,
      duration: Duration(seconds: 180),
    );
    const c = Track(
      id: '3',
      title: 'alpha',
      artist: 'Able',
      source: 'One',
      date: 200,
      duration: Duration(seconds: 120),
    );
    const unknown = Track(
      id: '4',
      title: 'Unknown',
      artist: 'Unknown',
      source: 'One',
    );
    final original = [a, b, c, unknown];
    final expected = {
      LibrarySort.newest: ['1', '3', '2', '4'],
      LibrarySort.oldest: ['2', '3', '1', '4'],
      LibrarySort.title: ['2', '3', '1', '4'],
      LibrarySort.artist: ['2', '3', '4', '1'],
      LibrarySort.duration: ['1', '3', '2', '4'],
      LibrarySort.mostPlayed: ['2', '3', '1', '4'],
    };
    for (final sort in LibrarySort.values) {
      final ordered = [...original]..sort(sort.compare);
      expect(ordered.map((t) => t.id), expected[sort], reason: sort.name);
    }
    expect(original, [a, b, c, unknown]);
  });

  test(
    'settings can write past a stale temp path and retry a failed save',
    () async {
      final dir = await Directory.systemTemp.createTemp('auralis-save-retry-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/settings.json');
      await Directory('${file.path}.tmp').create();
      final settings = AppSettings(file);
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy((_) async => {}),
        settings,
      );
      addTearDown(player.shutdown);
      const track = Track(id: '1', title: 'Song', artist: '', source: 'Test');

      // A directory at the destination forces the atomic rename to fail.
      final blocked = await Directory(file.path).create();
      await player.toggleFavorite(track);
      expect(player.settingsSaveFailed, isTrue);
      expect(settings.favoriteIds, {track.id});
      await blocked.delete();

      await player.retrySavingChanges();
      expect(player.settingsSaveFailed, isFalse);
      final reloaded = AppSettings(file);
      await reloaded.load();
      expect(reloaded.favoriteIds, {track.id});
      expect(
        await dir
            .list()
            .where((entry) => entry.path.contains('.auralis-write-'))
            .isEmpty,
        isTrue,
      );
    },
  );

  test('settings serialize rapid writes and clamp persisted volume', () async {
    final dir = await Directory.systemTemp.createTemp('auralis-settings-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/settings.json');
    final settings = AppSettings(file)
      ..volume = 23
      ..lyricsFirst = LyricsSource.lyricsOvh
      ..lyricsFallback = null
      ..translationFirst = TranslationSource.myMemory
      ..translationFallback = TranslationSource.google
      ..translationDirection = TranslationDirection.englishJapanese
      ..reducedMotion = true
      ..librarySort = LibrarySort.artist
      ..selectedChannels = [
        const MusicChat(-20, 'Music'),
        const MusicChat(-30, 'Albums'),
      ];
    final first = settings.save();
    settings.volume = 45;
    final last = settings.save();
    await Future.wait([first, last]);
    final restored = AppSettings(file);
    await restored.load();
    expect(restored.volume, 45);
    expect(restored.lyricsFirst, LyricsSource.lyricsOvh);
    expect(restored.lyricsFallback, isNull);
    expect(restored.translationFirst, TranslationSource.myMemory);
    expect(restored.translationFallback, TranslationSource.google);
    expect(restored.translationDirection, TranslationDirection.englishJapanese);
    restored.applyJson({
      ...restored.toJson(),
      'artworkPreload': 50,
      'keepArtwork': false,
    });
    expect(restored.toJson().containsKey('artworkPreload'), isFalse);
    expect(restored.toJson().containsKey('keepArtwork'), isFalse);
    final defaults = AppSettings(File('unused-defaults'));
    expect(defaults.automaticLyrics && defaults.automaticTranslation, isTrue);
    expect(restored.reducedMotion, isTrue);
    expect(restored.toJson()['reducedMotion'], isFalse);
    restored.applyJson(restored.toJson());
    expect(
      restored.reducedMotion,
      isTrue,
      reason: 'Portable preferences preserve this device’s motion setting',
    );
    expect(restored.librarySort, LibrarySort.artist);
    expect(restored.selectedChannels.map((c) => c.id), [-20, -30]);
    expect(restored.selectedChannels.map((c) => c.title), ['Music', 'Albums']);
    await file.writeAsString(
      jsonEncode({
        'volume': 200,
        'localFiles': ['C:/old.wav'],
        'librarySort': 'invalid',
        'reducedMotion': true,
      }),
    );
    await restored.load();
    expect(restored.volume, 100);
    expect(restored.reducedMotion, isFalse);
    expect(restored.selectedChannels, isEmpty);
    expect(restored.librarySort, LibrarySort.title);
    await restored.save();
    expect(
      jsonDecode(await file.readAsString()),
      isNot(contains('localFiles')),
    );
  });

  test(
    'Windows DPAPI vault encrypts and restores secrets; rejects tampering',
    () async {
      final dir = await Directory.systemTemp.createTemp('auralis-vault-');
      addTearDown(() => dir.delete(recursive: true));
      final vault = SecretVault(File('${dir.path}/vault.dpapi'));
      await vault.write({
        'apiHash': 'test-only-value',
        'databaseKey': SecretVault.newDatabaseKey(),
      });
      expect((await vault.read())['apiHash'], 'test-only-value');
      expect(
        latin1
            .decode(await vault.file.readAsBytes())
            .contains('test-only-value'),
        isFalse,
      );
      final damaged = await vault.file.readAsBytes();
      damaged[damaged.length ~/ 2] ^= 1;
      await vault.file.writeAsBytes(damaged);
      await expectLater(vault.read(), throwsA(isA<FileSystemException>()));
    },
    skip: Platform.isWindows ? false : 'Requires Windows DPAPI.',
  );

  test('queue advances across duplicate tracks, preserves playing item on reorder, and clears', () async {
    final audio = FakeAudio();
    final proxy = TelegramStreamProxy((_) async => {});
    final player = PlayerController(audio, proxy, AppSettings(File('unused')));
    addTearDown(player.shutdown);
    const a = Track(
      id: '1:1',
      title: 'A',
      artist: 'Artist',
      source: 'Music',
      fileId: 1,
      size: 100,
    );
    const b = Track(
      id: '1:2',
      title: 'B',
      artist: 'Artist',
      source: 'Music',
      fileId: 2,
      size: 100,
    );
    player.enqueue(a);
    player.enqueue(a);
    player.enqueue(b);
    await player.playAt(0);
    await player.next();
    expect(player.index, 1);
    player.reorder(1, 0);
    expect(player.index, 0);
    player.reorder(0, 1);
    expect(player.index, 1);
    await player.next();
    expect(player.current, b);
    expect(audio.uri, startsWith('http://127.0.0.1:'));
    player.reorder(2, 0);
    expect(player.index, 0);
    expect(player.current, b);
    await player.playAt(2);
    player.toggleRepeat();
    await player.next();
    expect(player.index, 0);
    audio.position = const Duration(seconds: 12);
    await player.previous();
    expect(audio.position, Duration.zero);
    await player.clear();
    expect(player.current, isNull);
    expect(player.queue, isEmpty);
    expect(audio.playing, isFalse);
  });
}
