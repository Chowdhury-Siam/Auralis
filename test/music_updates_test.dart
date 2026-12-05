import 'dart:convert';

import 'package:auralis/artist_merges.dart';
import 'package:auralis/lyrics.dart';
import 'package:auralis/models.dart';
import 'package:auralis/player.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

void main() {
  test('artist merge resolves chains and undo leaves older groups intact', () {
    final operations = {
      '001': {
        'target': 'Example',
        'aliases': ['EXAMPLE feat. Guest'],
      },
      '002': {
        'target': 'Example Official',
        'aliases': ['Example', 'Example Band'],
      },
    };
    final aliases = ArtistMerges(operations);
    expect(aliases.resolve()['example feat. guest'], 'Example Official');
    expect(aliases.resolve()['example band'], 'Example Official');

    operations.remove('002');
    expect(aliases.resolve()['example feat. guest'], 'Example');
    expect(aliases.resolve()['example band'], isNull);
  });

  test('enhanced LRC preserves sung timing and line timing fallback', () {
    final lyrics = Lyrics.parse(
      '[offset:100]\n[00:01.000]<00:01.000>Hel<00:01.300>lo <00:01.600>world'
      '\n[00:04.000]Plain line',
    );
    final first = lyrics.lines.first;
    expect(first.text, 'Hello world');
    expect(first.segments.map((part) => first.text.substring(part.from, part.to)),
        ['Hel', 'lo', 'world']);
    expect(first.segments.map((part) => part.start), [1100, 1400, 1700]);
    expect(first.segments.first.end, 1400);
    expect(lyrics.lines.last.segments, isEmpty);
    expect(first.withText('Hello world\nTranslation').segments.length, 3);
  });

  test('older lyric cache records and unsafe timing windows fall back to lines', () {
    final legacy = LyricLine.fromRecord(jsonDecode('[1000,"Hello"]') as List);
    expect(legacy.text, 'Hello');
    expect(legacy.segments, isEmpty);
    final malformed = LyricLine.fromRecord(
      jsonDecode('[1000,"Hello",[[0,20,1000,900]]]') as List,
    );
    expect(malformed.segments, isEmpty);
  });

  test('music accepts Telegram downloads and rejects direct local files', () async {
    final audio = FakeAudio();
    final file = Uri.parse('file:///music/private.mp3');
    final download = Uri.parse('file:///auralis/offline/telegram/media');
    final local = Track(id: 'local', title: 'Private', artist: '', source: 'Device', localUri: file);
    const saved = Track(id: '-100:7', title: 'Saved song', artist: '', source: 'Telegram');
    final player = PlayerController(
      audio,
      TelegramStreamProxy((_) async => throw StateError('Offline playback must not use TDLib')),
      MemorySettings(),
      offlineUri: (track) => track.id == saved.id ? download : null,
    );
    addTearDown(player.shutdown);
    player.enqueue(local);
    player.playNext(local);
    await player.play(local);
    expect(player.queue, isEmpty);
    expect(audio.uri, isNull);
    await player.play(saved, from: [local, saved]);
    expect(player.queue, [saved]);
    expect(audio.uri, download.toString());
    expect(audio.playing, isTrue);
  });

  test('room follower corrects drift, mirrors pause and restores the personal queue', () async {
    final audio = FakeAudio()..duration = const Duration(minutes: 3);
    final player = PlayerController(
      audio,
      TelegramStreamProxy((_) async => {}),
      MemorySettings(),
      offlineUri: (_) => Uri.parse('file:///music/test.mp3'),
    );
    addTearDown(player.shutdown);
    const personal = Track(id: 'personal', title: 'Personal', artist: '', source: 'Local');
    const shared = Track(id: '-100:8', title: 'Shared', artist: '', source: 'Telegram');
    player.queue.add(personal);
    Future<void> receive(Duration position, bool playing) => player.followRoomQueue(
      [shared.id], 0, () => position, playing, (_) => shared,
    );
    await receive(const Duration(seconds: 12), true);
    expect(player.current, shared);
    expect(audio.playing, isTrue);
    await receive(const Duration(seconds: 17), false);
    expect(audio.position, const Duration(seconds: 17));
    expect(audio.playing, isFalse);
    await player.leaveRoomPlayback();
    expect(player.queue, [personal]);
  });
}
