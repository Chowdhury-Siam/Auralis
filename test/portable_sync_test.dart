import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:auralis/lyrics.dart';
import 'package:auralis/models.dart';
import 'package:auralis/storage.dart';
import 'package:auralis/sync/content.dart';
import 'package:auralis/sync/credential_cipher.dart';
import 'package:auralis/sync/document.dart';
import 'package:auralis/sync/media_identity.dart';
import 'package:auralis/sync/portable.dart';
import 'package:auralis/video_playback_data.dart';
import 'package:flutter_test/flutter_test.dart';

SyncDocument capture(AppSettings settings) {
  final doc = SyncDocument(settings.syncState);
  doc.capture(settings.toJson());
  doc.capturePortable(PortableData.capture(settings, settings.toJson()));
  return doc;
}

void receive(
  AppSettings settings,
  SyncDocument doc,
  Map<String, dynamic> wire,
) {
  doc.merge(wire);
  final data = doc.project(settings.toJson());
  final records = doc.portable(wire.keys).toList();
  for (final (category, id, value) in records) {
    if (category == 'app' && value is Map) data[id] = value['v'];
  }
  settings.applyJson(data);
  PortableData.apply(settings, records);
  doc.capturePortable(PortableData.capture(settings, data), observeOnly: true);
}

void main() {
  test(
    'seed preference yields to cloud, then concurrent independent edits merge',
    () {
      final a = AppSettings(File('android'))..navigationRadius = 30;
      final b = AppSettings(File('windows'));
      final phone = capture(a), pc = capture(b);
      receive(b, pc, detached(phone.records));
      expect(b.navigationRadius, 30);
      a.navigationStyle = AppNavigationStyle.values.last;
      b.automaticTranslation = false;
      b.hiddenVideoChannelIds.add(-10012);
      b.musicVisualizer.palette = 'ocean';
      b.musicVisualizer.spectrum = 'wave';
      capture(a);
      capture(b);
      receive(a, phone, detached(pc.records));
      receive(b, pc, detached(phone.records));
      expect(a.automaticTranslation, false);
      expect(a.hiddenVideoChannelIds, {-10012});
      expect(a.musicVisualizer.spectrum, 'wave');
      expect(b.navigationStyle, a.navigationStyle);
      b.hiddenVideoChannelIds.clear();
      capture(b);
      final deleted = detached(pc.records);
      receive(a, phone, deleted);
      receive(a, phone, deleted);
      expect(a.hiddenVideoChannelIds, isEmpty);
    },
  );

  test('watching components merge across origins and repeated pages', () {
    const track = Track(
      id: '-12:22',
      title: 'Episode',
      artist: '',
      source: 'TV',
    );
    const video = VideoSource.telegram(track);
    final a = AppSettings(File('android'));
    final b = AppSettings(File('windows'));
    capture(a);
    capture(b);
    final at = DateTime.utc(2026, 12, 4, 0, 0, 2);
    a.videoPlayback.recordWatching(
      video,
      const Duration(seconds: 4),
      newPlay: true,
      at: at,
    );
    b.videoPlayback.recordWatching(
      video,
      const Duration(seconds: 7),
      newPlay: true,
      at: at,
    );
    final phone = capture(a), pc = capture(b);
    final wire = detached(phone.records);
    receive(a, phone, detached(pc.records));
    receive(b, pc, wire);
    receive(b, pc, wire);
    for (final settings in [a, b]) {
      final data = settings.videoPlayback;
      expect(data.watchTime, const Duration(seconds: 11));
      expect(data.watchingTotals(telegram: true, fromDay: '2026-12-04'), (
        milliseconds: 4000,
        plays: 2,
      ));
    }
  });

  test(
    'a matching file resumes across renamed paths with a separate watched flag',
    () async {
      final dir = await Directory.systemTemp.createTemp('auralis-media-id-');
      addTearDown(() => dir.delete(recursive: true));
      final random = Random(19);
      final content = List.generate(93000, (_) => random.nextInt(256));
      final first = await File('${dir.path}/mobile.mp4').writeAsBytes(content);
      final second = await File('${dir.path}/windows.mp4')
          .writeAsBytes(content);
      final a = AppSettings(File('android')), b = AppSettings(File('windows'));
      final firstSource = VideoSource.file(first.uri, 'Episode');
      final secondSource = VideoSource.file(second.uri, 'Episode copy');
      final id = await portableMediaFingerprint(first.uri);
      expect(id, await portableMediaFingerprint(second.uri));
      a.videoPlayback.bindLocalMedia(firstSource.id, id!);
      b.videoPlayback.bindLocalMedia(secondSource.id, id);
      a.videoPlayback.remember(
        firstSource.id,
        const Duration(seconds: 932),
        const Duration(minutes: 20),
      );
      a.videoPlayback.setWatched(firstSource, true);
      final phone = capture(a), pc = capture(b);
      final wire = detached(phone.records);
      expect(jsonEncode(wire), isNot(contains(dir.path)));
      receive(b, pc, wire);
      expect(
        b.videoPlayback.resumePosition(secondSource.id),
        const Duration(seconds: 932),
      );
      expect(b.videoPlayback.isWatched(secondSource), true);
      b.videoPlayback.setWatched(secondSource, false);
      capture(b);
      receive(a, phone, detached(pc.records));
      expect(a.videoPlayback.isWatched(firstSource), false);
      expect(
        a.videoPlayback.resumePosition(firstSource.id),
        const Duration(seconds: 932),
      );
    },
  );

  test('DeepL authentication binds ciphertext to field and account', () async {
    final secret = {'secret': 'fixture-key-01234:fx'};
    final cipher = CredentialCipher('a' * 64, 'one-account');
    final encrypted = await cipher.seal('key-id', secret);
    expect(encrypted, isNot(contains(secret['secret']!)));
    expect(await cipher.seal('key-id', secret), isNot(encrypted));
    expect(await cipher.open('key-id', encrypted), secret);
    await expectLater(
      cipher.open('other-key', encrypted),
      throwsA(isA<Exception>()),
    );
    await expectLater(
      CredentialCipher('a' * 64, 'another-account').open('key-id', encrypted),
      throwsA(isA<Exception>()),
    );
  });

  test('local lyric translations follow the media fingerprint across devices', () {
    final phone = AppSettings(File('android'));
    final desktop = AppSettings(File('windows'));
    final a = PortableContent(phone), b = PortableContent(desktop);
    Track copy(String id) => Track(
      id: id,
      title: 'Song',
      artist: 'Artist',
      source: 'Local',
      localUri: Uri.parse('file:///music/$id.mp3'),
    );
    const variant = 'translation-en-fixture';
    expect(a.trackKey('translation', copy('phone'), variant: variant), isNull);
    phone.localMediaLinks['phone'] = 'a' * 64;
    desktop.localMediaLinks['desktop'] = 'a' * 64;
    desktop.localMediaLinks['other'] = 'b' * 64;
    final shared = a.trackKey('translation', copy('phone'), variant: variant);
    expect(shared, isNotNull);
    expect(b.trackKey('translation', copy('desktop'), variant: variant), shared);
    expect(b.trackKey('translation', copy('other'), variant: variant), isNot(shared));
  });

  test('saved lyrics arrive automatically and refreshed lyrics preserve imports', () async {
    final dir = await Directory.systemTemp.createTemp('auralis-lyrics-sync-');
    addTearDown(() => dir.delete(recursive: true));
    final a = AppSettings(File('${dir.path}/android.json'));
    final b = AppSettings(File('${dir.path}/windows.json'));
    final phone = LyricsRepository(preferences: a);
    final desktop = LyricsRepository(preferences: b);
    addTearDown(phone.dispose);
    addTearDown(desktop.dispose);
    Track audio(int fileId, String remoteId) => Track(
      id: '-12:19',
      title: 'Song',
      artist: 'Artist',
      source: 'Music',
      size: 512,
      fileId: fileId,
      remoteFileUniqueId: remoteId,
    );
    final song = audio(1, 'original');
    final desktopCopy = audio(2, 'original');
    final replacement = audio(3, 'replacement');
    final phoneDoc = capture(a), desktopDoc = capture(b);

    await phone.save(song, Lyrics.parse('From the catalog', online: true));
    capture(a);
    receive(b, desktopDoc, detached(phoneDoc.records));
    expect((await desktop.loadCached(desktopCopy))?.plain, 'From the catalog');
    expect(await desktop.loadCached(replacement), isNull);

    await desktop.save(song, Lyrics.parse('My lyrics', imported: true));
    capture(b);
    await phone.save(song, Lyrics.parse('Updated from the catalog', online: true));
    capture(a);
    receive(a, phoneDoc, detached(desktopDoc.records));
    receive(b, desktopDoc, detached(phoneDoc.records));
    await phone.applySharedLyrics(song);
    expect(phone.cached(song)?.plain, 'My lyrics');
    expect((await desktop.loadCached(desktopCopy))?.plain, 'My lyrics');
    expect((await desktop.loadCached(replacement))?.plain, 'My lyrics');
  });

  test('watching day removals sync with cleared Telegram activity', () {
    final a = AppSettings(File('android'));
    final b = AppSettings(File('windows'));
    final phone = capture(a), desktop = capture(b);
    const source = VideoSource.telegram(
      Track(id: '-12:19', title: 'Episode', artist: '', source: 'Cinema'),
    );
    a.videoPlayback.recordWatching(
      source,
      const Duration(seconds: 12),
      newPlay: true,
      at: DateTime.utc(2026, 12, 5, 12),
    );
    capture(a);
    receive(b, desktop, detached(phone.records));
    expect(
      b.videoPlayback.watchingTotals(telegram: true, fromDay: '2026-12-05'),
      (milliseconds: 12000, plays: 1),
    );

    a.videoPlayback.clearTelegram();
    capture(a);
    receive(b, desktop, detached(phone.records));
    expect(b.videoPlayback.watchingDays, isEmpty);
  });

  test('content pages can arrive out of order and concurrent replacements stay intact', () async {
    final dir = await Directory.systemTemp.createTemp('auralis-portable-');
    addTearDown(() => dir.delete(recursive: true));
    final a = AppSettings(File('${dir.path}/android.json'));
    final b = AppSettings(File('${dir.path}/windows.json'));
    final aContent = PortableContent(a), bContent = PortableContent(b);
    final first = Random(27), second = Random(19);
    final lyrics = List.generate(50000, (_) => first.nextInt(256));
    final updated = List.generate(50000, (_) => second.nextInt(256));
    final id = PortableContent.key('lyrics', '-12:19');
    final phone = capture(a), pc = capture(b);
    await aContent.write(id, lyrics);
    await bContent.write(id, updated);
    capture(a);
    capture(b);
    final aWire = detached(phone.records), bWire = detached(pc.records);
    receive(
      b,
      pc,
      Map.fromEntries(
        aWire.entries.where((e) => !e.key.contains('contentPart')),
      ),
    );
    receive(a, phone, bWire);
    receive(b, pc, aWire);
    final firstResult = await aContent.read(id);
    final secondResult = await bContent.read(id);
    expect(firstResult != null && secondResult != null, isTrue);
    expect(firstResult, secondResult);
    await bContent.write(id, null);
    capture(b);
    receive(a, phone, detached(pc.records));
    expect(await aContent.read(id), isNull);
  });
}
