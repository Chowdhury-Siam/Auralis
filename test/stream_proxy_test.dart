import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:auralis/models.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/td_transport.dart';
import 'package:auralis/telegram/telegram_service.dart';
import 'package:auralis/telegram/video_stream_cache.dart';

import 'fakes.dart';

class _GatedReadFile implements File {
  _GatedReadFile(this.file);

  final File file;
  Completer<void>? gate;
  final started = Completer<void>();
  int opens = 0;

  @override
  String get path => file.path;

  @override
  bool existsSync() => file.existsSync();

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      file.delete(recursive: recursive);

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    final pending = mode == FileMode.read ? gate : null;
    if (pending != null) opens++;
    final reader = await file.open(mode: mode);
    if (pending != null) {
      if (!started.isCompleted) started.complete();
      await pending.future;
    }
    return reader;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'overlapping cache reads share a file open and clear waits for it',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'auralis-read-drain',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = _GatedReadFile(File('${directory.path}/cache'));
      final cache = VideoStreamCache(file);
      addTearDown(cache.close);
      final key = cache.keyFor(_episode(1));
      final bytes = Uint8List.fromList(_VideoRanges.bytes(0, 32));
      await cache.storeRange(key, 0, bytes, active: () => true);
      file.gate = Completer<void>();
      addTearDown(() {
        if (!file.gate!.isCompleted) file.gate!.complete();
      });

      final first = cache.read(key, 0, 16);
      await file.started.future;
      final second = cache.read(key, 8, 16);
      await Future<void>.delayed(Duration.zero);
      expect(file.opens, 1);

      var cleared = false;
      final clearing = cache.clear().then((_) => cleared = true);
      await Future<void>.delayed(Duration.zero);
      expect(cleared, isFalse);
      file.gate!.complete();

      expect(await first, isNull);
      expect(await second, isNull);
      await clearing;
      expect(file.existsSync(), isFalse);
    },
  );

  test('preloads one bounded video prefix and hands it to playback', () async {
    final calls = <Map<String, dynamic>>[];
    final proxy = TelegramStreamProxy((request) async {
      calls.add(request);
      return {};
    });
    addTearDown(proxy.close);
    const current = Track(
      id: 'current',
      title: 'Current',
      artist: '',
      source: 'Channel',
      fileId: 1,
      size: 1000,
      duration: Duration(seconds: 30),
    );
    const next = Track(
      id: 'next',
      title: 'Next',
      artist: '',
      source: 'Channel',
      fileId: 2,
      size: 60000000,
      duration: Duration(minutes: 2),
    );
    const other = Track(
      id: 'other',
      title: 'Other',
      artist: '',
      source: 'Channel',
      fileId: 3,
      size: 80000000,
      duration: Duration(seconds: 5),
    );
    await proxy.uri(current);
    await proxy.preload(next);
    await proxy.preload(next);
    expect(proxy.isStreaming(1), isTrue);
    expect(proxy.isPreloading(2), isTrue);
    expect(calls, [
      {'@type': 'getFileDownloadedPrefixSize', 'file_id': 2, 'offset': 0},
      {
        '@type': 'downloadFile',
        'file_id': 2,
        'priority': 2,
        'offset': 0,
        'limit': 5000000,
        'synchronous': false,
      },
    ]);

    await proxy.uri(next);
    expect(proxy.isStreaming(2), isTrue);
    expect(proxy.isPreloading(2), isFalse);
    expect(calls.where((call) => call['@type'] == 'deleteFile'), [
      {'@type': 'deleteFile', 'file_id': 1},
    ]);

    await proxy.preload(other);
    expect(calls.last['limit'], 16 * 1024 * 1024);
    await proxy.stop();
    expect(
      calls
          .where((call) => call['@type'] == 'deleteFile')
          .map((call) => call['file_id']),
      unorderedEquals([1, 2, 3]),
    );
  });

  test('a parked next-video preload serves its bytes before fetching the missing suffix', () async {
    final fixture = await _VideoRanges.create();
    await fixture.proxy.uri(_episode(1));
    final next = _episode(2);
    await fixture.proxy.preload(next);
    await fixture.proxy.preload(next);
    final preload = fixture.downloads.single;
    expect(preload['priority'], 2);
    expect(preload['limit'], next.size ~/ 12);

    await fixture.proxy.stop(keepPreload: true);
    final uri = await fixture.proxy.uri(next, warmStart: true);
    expect(await fixture.read(uri, 0, 1023), _VideoRanges.bytes(0, 1024));
    expect(fixture.downloads, hasLength(1));
    final end = preload['limit'] as int;
    expect(
      await fixture.read(uri, end - 8, end + 7),
      _VideoRanges.bytes(end - 8, 16),
    );
    expect(fixture.downloads, hasLength(2));
    expect(fixture.downloads.last['offset'], end);
    expect(fixture.downloads.last['limit'], 8);
    expect(fixture.downloads.last['priority'], 32);
  });

  test(
    'episode handoff starts a missing download before the first player read',
    () async {
      final fixture = await _VideoRanges.create();
      await fixture.proxy.uri(_episode(1));
      final next = _episode(2);
      final downloading = Completer<void>();
      fixture.override = (json) {
        if (json['file_id'] == next.fileId &&
            json['@type'] == 'downloadFile' &&
            !downloading.isCompleted) {
          downloading.complete();
          return Future.value({});
        }
        return null;
      };
      final uri = await fixture.proxy.uri(next, warmStart: true);
      await downloading.future.timeout(const Duration(seconds: 2));
      expect(fixture.downloads.single['offset'], 0);
      expect(fixture.downloads.single['priority'], 32);

      var checkedWhileWaiting = false;
      fixture.override = (json) {
        if (json['file_id'] == next.fileId &&
            json['@type'] == 'getFileDownloadedPrefixSize' &&
            !checkedWhileWaiting) {
          checkedWhileWaiting = true;
          fixture.available[next.fileId!] = const ByteRange(0, 1023);
          return Future.value({'size': 0});
        }
        return null;
      };
      expect(await fixture.read(uri, 0, 1023), _VideoRanges.bytes(0, 1024));
      expect(checkedWhileWaiting, isTrue);
      expect(fixture.downloads, hasLength(1));
    },
  );

  test('an early decoder seek replaces the episode startup range', () async {
    final fixture = await _VideoRanges.create();
    final next = _episode(2);
    final downloading = Completer<void>();
    fixture.override = (json) {
      if (json['@type'] == 'downloadFile' && !downloading.isCompleted) {
        downloading.complete();
      }
      return null;
    };
    final uri = await fixture.proxy.uri(next, warmStart: true);
    await downloading.future.timeout(const Duration(seconds: 2));
    final start = next.size - 1024;
    expect(
      await fixture.read(uri, start, next.size - 1),
      _VideoRanges.bytes(start, 1024),
    );
    expect(fixture.downloads.map((call) => call['offset']), [0, start]);
  });

  test('opening bytes can play before Telegram acknowledges startup', () async {
    final fixture = await _VideoRanges.create();
    final next = _episode(2);
    final started = Completer<void>(), acknowledged = Completer<Json>();
    fixture.override = (json) {
      if (json['@type'] == 'downloadFile' && !started.isCompleted) {
        started.complete();
        return acknowledged.future;
      }
      return null;
    };
    final uri = await fixture.proxy.uri(next, warmStart: true);
    try {
      await started.future.timeout(const Duration(seconds: 2));
      fixture.available[next.fileId!] = const ByteRange(0, 1023);
      expect(
        await fixture.read(uri, 0, 1023).timeout(const Duration(seconds: 2)),
        _VideoRanges.bytes(0, 1024),
      );
      expect(fixture.downloads, hasLength(1));
    } finally {
      acknowledged.complete({});
    }
  });

  test('video streaming checks a downloaded prefix once per range', () async {
    final fixture = await _VideoRanges.create();
    final episode = _episode(1);
    const page = VideoStreamCache.pageSize;
    fixture.available[episode.fileId!] = ByteRange(0, episode.size - 1);
    final uri = await fixture.proxy.uri(episode);

    for (final start in [0, 5 * page]) {
      const length = 3 * page;
      expect(
        await fixture.read(uri, start, start + length - 1),
        _VideoRanges.bytes(start, length),
      );
    }

    final offsets = fixture.calls
        .where((call) => call['@type'] == 'getFileDownloadedPrefixSize')
        .map((call) => call['offset']);
    expect(offsets, [0, 5 * page]);
    expect(fixture.downloads, isEmpty);
  });

  test(
    'video handoff serves the preload while the previous file is deleted',
    () async {
      final fixture = await _VideoRanges.create();
      final deleting = Completer<void>(), finish = Completer<Json>();
      addTearDown(() {
        if (!finish.isCompleted) finish.complete({});
      });
      fixture.override = (json) {
        if (json['@type'] == 'deleteFile' &&
            json['file_id'] == 1 &&
            !deleting.isCompleted) {
          deleting.complete();
          return finish.future;
        }
        return null;
      };
      final first = _episode(1);
      final second = _episode(2);
      await fixture.proxy.uri(first);
      await fixture.proxy.preload(second);
      final uri = await fixture.proxy
          .uri(second)
          .timeout(const Duration(seconds: 2));
      await deleting.future;
      expect(await fixture.read(uri, 0, 1023), _VideoRanges.bytes(0, 1024));
      expect(fixture.downloads.single['priority'], 2);

      var reopened = false;
      final back = fixture.proxy.uri(first).then((uri) {
        reopened = true;
        return uri;
      });
      await Future<void>.delayed(Duration.zero);
      expect(reopened, isFalse);
      finish.complete({});
      await back;
      expect(fixture.proxy.isStreaming(first.fileId!), isTrue);
    },
  );

  test(
    'obsolete preload does not start after its prefix check returns',
    () async {
      final fixture = await _VideoRanges.create();
      final started = Completer<void>(), blocked = Completer<Json>();
      fixture.override = (json) {
        if (json['@type'] == 'getFileDownloadedPrefixSize' &&
            json['file_id'] == 2) {
          started.complete();
          return blocked.future;
        }
        return null;
      };
      final abandoned = fixture.proxy.preload(_episode(2));
      await started.future;
      final latest = fixture.proxy.preload(_episode(3));
      blocked.complete({'size': 0});
      await Future.wait([abandoned, latest]);
      expect(fixture.downloads.single['file_id'], 3);
      expect(
        fixture.calls,
        contains(
          equals({
            '@type': 'cancelDownloadFile',
            'file_id': 2,
            'only_if_pending': false,
          }),
        ),
      );
    },
  );

  test(
    'a partial next-video preload resumes from disk after a restart',
    () async {
      final fixture = await _VideoRanges.create();
      final episode = _episode(2, remoteFileUniqueId: 'next-video');
      final copied = Completer<void>();
      fixture.override = (request) {
        if (request['@type'] == 'downloadFile') {
          fixture.available[2] = const ByteRange(0, 2047);
          return Future.value({});
        }
        if (request['@type'] == 'getFileDownloadedPrefixSize' &&
            request['offset'] == 2048 &&
            !copied.isCompleted) {
          copied.complete();
        }
        return null;
      };
      final preload = fixture.proxy.preload(episode);
      await copied.future;
      await fixture.proxy.pausePreload(true);
      await preload;
      expect(
        await fixture.cache.preloadedPrefix(
          fixture.cache.keyFor(episode),
          episode.size,
        ),
        2048,
      );
      final reopened = await fixture.reopen();
      await reopened.proxy.preload(
        _episode(2, fileId: 22, remoteFileUniqueId: 'next-video'),
      );
      expect(reopened.downloads.single['file_id'], 22);
      expect(reopened.downloads.single['offset'], 2048);
      expect(reopened.downloads.single['limit'], episode.size ~/ 12 - 2048);
    },
  );

  test('the resume range and next opening both survive a restart and TDLib cleanup', () async {
    final fixture = await _VideoRanges.create(pages: 8);
    final current = _episode(1, remoteFileUniqueId: 'current-video');
    final next = _episode(2, remoteFileUniqueId: 'next-video');
    final position = current.size ~/ 2;
    final limit = next.size ~/ 12;
    final playing = await fixture.proxy.uri(current);
    expect(await fixture.read(playing, 0, 1023), _VideoRanges.bytes(0, 1024));
    expect(
      await fixture.read(playing, position, position + 511),
      _VideoRanges.bytes(position, 512),
    );
    await fixture.proxy.preload(next);
    final reopened = await fixture.reopen();
    expect(fixture.available, isEmpty);
    final resumed = await reopened.proxy.uri(
      _episode(1, fileId: 11, remoteFileUniqueId: 'current-video'),
    );
    expect(await reopened.read(resumed, 0, 1023), _VideoRanges.bytes(0, 1024));
    expect(
      await reopened.read(resumed, position, position + 511),
      _VideoRanges.bytes(position, 512),
    );
    final restoredNext = _episode(
      2,
      fileId: 22,
      remoteFileUniqueId: 'next-video',
    );
    await reopened.proxy.preload(restoredNext);
    final openedNext = await reopened.proxy.uri(restoredNext, warmStart: true);
    expect(
      await reopened.read(openedNext, 0, 1023),
      _VideoRanges.bytes(0, 1024),
    );
    expect(
      await reopened.read(openedNext, limit - 512, limit - 1),
      _VideoRanges.bytes(limit - 512, 512),
    );
    expect(
      reopened.calls.where(
        (call) => const {
          'downloadFile',
          'getFileDownloadedPrefixSize',
          'readFilePart',
        }.contains(call['@type']),
      ),
      isEmpty,
    );
  });

  test('unknown and short videos get a partial preload', () async {
    final fixture = await _VideoRanges.create();
    await fixture.proxy.preload(_episode(1, duration: Duration.zero));
    expect(fixture.downloads.single['limit'], 1024 * 1024);
    await fixture.proxy.preload(
      _episode(2, duration: const Duration(seconds: 3)),
    );
    expect(fixture.downloads.last['limit'], lessThan(_episode(2).size));
  });

  test('a reopened video reuses its own header and resume bytes after TDLib cleanup', () async {
    final fixture = await _VideoRanges.create();
    final episode = _episode(1);
    final offset = episode.size * 9 ~/ 10;
    final first = await fixture.proxy.uri(episode);
    expect(await fixture.read(first, 0, 1023), _VideoRanges.bytes(0, 1024));
    expect(
      await fixture.read(first, offset, offset + 511),
      _VideoRanges.bytes(offset, 512),
    );
    await fixture.proxy.stop();
    expect(fixture.available, isEmpty);
    final reopened = await fixture.proxy.uri(episode);
    expect(await fixture.read(reopened, 0, 1023), _VideoRanges.bytes(0, 1024));
    expect(
      await fixture.read(reopened, offset + 8, offset + 511),
      _VideoRanges.bytes(offset + 8, 504),
    );
    expect(fixture.downloads, hasLength(2));

    final different = await fixture.proxy.uri(_episode(2));
    expect(await fixture.read(different, 0, 1023), _VideoRanges.bytes(0, 1024));
    expect(fixture.downloads.last['file_id'], 2);
  });

  test(
    'the cache retains a resume range while its header is being written',
    () async {
      final fixture = await _VideoRanges.create();
      final episode = _episode(1);
      final key = fixture.cache.keyFor(episode);
      final offset = episode.size * 9 ~/ 10;
      final header = Uint8List.fromList(_VideoRanges.bytes(0, 1024));
      final resume = Uint8List.fromList(_VideoRanges.bytes(offset, 512));
      fixture.cache.store(key, 0, header);
      fixture.cache.store(key, offset, resume);

      expect(await fixture.cache.read(key, offset + 8, 504), resume.sublist(8));
      expect(await fixture.cache.read(key, 0, 1024), header);
    },
  );

  test(
    'a fresh proxy reuses header and resume bytes from a previous launch',
    () async {
      final fixture = await _VideoRanges.create();
      final episode = _episode(1, remoteFileUniqueId: 'same-media');
      final offset = episode.size * 9 ~/ 10;
      final uri = await fixture.proxy.uri(episode);
      await fixture.read(uri, 0, 1023);
      final key = fixture.cache.keyFor(episode);
      expect(
        await fixture.cache.read(key, 0, 1024),
        _VideoRanges.bytes(0, 1024),
      );
      await fixture.read(uri, offset, offset + 511);
      expect(
        await fixture.cache.read(key, offset, 512),
        _VideoRanges.bytes(offset, 512),
      );
      await fixture.proxy.close();

      final restarted = _VideoRanges(fixture.cache.file.parent, 512);
      addTearDown(() async {
        restarted.client.close(force: true);
        await restarted.proxy.close();
        await restarted.cache.close();
      });
      final restored = _episode(
        1,
        fileId: 99,
        remoteFileUniqueId: 'same-media',
      );
      final resumed = await restarted.proxy.uri(restored);
      expect(
        await restarted.read(resumed, 0, 1023),
        _VideoRanges.bytes(0, 1024),
      );
      expect(
        await restarted.read(resumed, offset + 8, offset + 511),
        _VideoRanges.bytes(offset + 8, 504),
      );
      expect(restarted.downloads, isEmpty);

      final replaced = _episode(1, fileId: 99, remoteFileUniqueId: 'new-media');
      final changed = await restarted.proxy.uri(replaced);
      await restarted.read(changed, 0, 1023);
      expect(restarted.downloads.single['file_id'], 99);
    },
  );

  test(
    'adjacent and overlapping startup bytes survive a cold reopen',
    () async {
      final fixture = await _VideoRanges.create();
      final episode = _episode(1, remoteFileUniqueId: 'split-media');
      final uri = await fixture.proxy.uri(episode);
      for (final (start, end) in [
        (200, 399),
        (0, 199),
        (300, 499),
        (500, 519),
      ]) {
        expect(
          await fixture.read(uri, start, end),
          _VideoRanges.bytes(start, end - start + 1),
        );
        // Wait for this page's best-effort write before requesting more bytes.
        final key = fixture.cache.keyFor(episode);
        expect(
          await fixture.cache.read(key, end, 1),
          _VideoRanges.bytes(end, 1),
        );
      }
      await fixture.proxy.close();
      await fixture.cache.close();

      final restarted = _VideoRanges(fixture.cache.file.parent, 512);
      addTearDown(() async {
        restarted.client.close(force: true);
        await restarted.proxy.close();
        await restarted.cache.close();
      });
      final reopened = await restarted.proxy.uri(episode);
      expect(
        await restarted.read(reopened, 0, 519),
        _VideoRanges.bytes(0, 520),
      );
      expect(restarted.calls, isEmpty);
    },
  );

  test(
    'Telegram shutdown keeps the resume cache and logout clears it',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'auralis-video-restart-',
      );
      addTearDown(() => directory.delete(recursive: true));
      TelegramService service() =>
          TelegramService(directory, MemoryVault(), transport: FakeTd());
      final first = service();
      final episode = _episode(1);
      final next = _episode(2);
      final key = first.videoStreamCache.keyFor(episode);
      final bytes = Uint8List.fromList(_VideoRanges.bytes(0, 128));
      first.videoStreamCache.store(key, 0, bytes);
      expect(
        await first.videoStreamCache.storePreloaded(
          first.videoStreamCache.keyFor(next),
          0,
          bytes,
          active: () => true,
        ),
        isTrue,
      );
      await first.shutdown();
      expect(await first.videoStreamCache.file.exists(), isTrue);

      final otherAccount = VideoStreamCache(
        first.videoStreamCache.file,
        namespace: () => 'another database',
      );
      expect(
        await otherAccount.read(otherAccount.keyFor(episode), 0, 128),
        isNull,
      );
      expect(
        await otherAccount.read(otherAccount.keyFor(next), 0, 128),
        isNull,
      );
      final second = service();
      addTearDown(second.shutdown);
      expect(
        await second.videoStreamCache.read(
          second.videoStreamCache.keyFor(episode),
          0,
          128,
        ),
        bytes,
      );
      expect(
        await second.videoStreamCache.read(
          second.videoStreamCache.keyFor(next),
          0,
          128,
        ),
        bytes,
      );
      await second.logout();
      expect(await second.videoStreamCache.file.exists(), isFalse);
      expect(await second.videoStreamCache.bytes, 0);
    },
  );

  test(
    'corrupted and removed cached video data fall back to Telegram',
    () async {
      final fixture = await _VideoRanges.create();
      final episode = _episode(1);
      final first = await fixture.proxy.uri(episode);
      await fixture.read(first, 0, 1023);
      await fixture.proxy.stop();
      await fixture.cache.read(fixture.cache.keyFor(episode), 0, 1024);
      final writer = await fixture.cache.file.open(mode: FileMode.append);
      await writer.setPosition(await writer.length() - 1);
      await writer.writeByte(255);
      await writer.close();
      final restarted = VideoStreamCache(fixture.cache.file);
      expect(await restarted.read(restarted.keyFor(episode), 0, 1024), isNull);

      final reopened = await fixture.proxy.uri(episode);
      expect(
        await fixture.read(reopened, 0, 1023),
        _VideoRanges.bytes(0, 1024),
      );
      expect(fixture.downloads, hasLength(2));
      await fixture.proxy.stop();
      await fixture.cache.clear();
      final uncached = await fixture.proxy.uri(episode);
      expect(
        await fixture.read(uncached, 0, 1023),
        _VideoRanges.bytes(0, 1024),
      );
      expect(fixture.downloads, hasLength(3));
    },
  );

  test(
    'the cache evicts old playback bytes and reserves room for headers',
    () async {
      final fixture = await _VideoRanges.create(pages: 8);
      final cache = fixture.cache;
      const page = VideoStreamCache.pageSize;
      final key = cache.keyFor(_episode(1));
      Future<void> store(int offset) async {
        final bytes = Uint8List.fromList(_VideoRanges.bytes(offset, 32));
        cache.store(key, offset, bytes);
        expect(await cache.read(key, offset, bytes.length), bytes);
      }

      await store(0);
      for (var block = 8; block < 16; block++) {
        await store(block * page);
      }
      expect(await cache.read(key, 8 * page, 32), isNull);
      expect(await cache.read(key, 0, 32), _VideoRanges.bytes(0, 32));
      expect(await cache.bytes, lessThan(page * 9));
    },
  );

  test(
    'a short TDLib read is retried and an expired reference is reported',
    () async {
      final fixture = await _VideoRanges.create();
      var reads = 0;
      fixture.override = (json) {
        if (json['@type'] == 'readFilePart' && ++reads == 1) {
          return Future.value({'data': ''});
        }
        return null;
      };
      final uri = await fixture.proxy.uri(_episode(1));
      expect(await fixture.read(uri, 0, 127), _VideoRanges.bytes(0, 128));
      expect(fixture.downloads, hasLength(2));
      final expired = fixture.proxy.expiredReferences.first;
      fixture.override = (json) =>
          json['@type'] == 'getFileDownloadedPrefixSize'
          ? Future.error(TdException(400, 'FILE_REFERENCE_EXPIRED'))
          : null;
      await expectLater(fixture.read(uri, 200, 219), throwsException);
      expect((await expired).fileId, 1);
    },
  );

  test(
    'closing a proxy during bind joins startup and rejects new sources',
    () async {
      final proxy = TelegramStreamProxy((_) async => {});
      const track = Track(
        id: 'pending',
        title: 'Pending',
        artist: '',
        source: 'Cinema',
        fileId: 1,
        size: 16,
      );
      final opening = expectLater(proxy.uri(track), throwsStateError);
      final closing = proxy.close();
      expect(proxy.close(), same(closing));
      await closing;
      expect(proxy.hasActiveSource, isFalse);
      await opening;
      await expectLater(proxy.uri(track), throwsStateError);
    },
  );

  test('interrupting a video after many chunks releases its socket before its cache', () async {
    const stallOffset = 128 * 1024 * 24;
    const fileSize = stallOffset + 4;
    final calls = <String>[];
    final stalled = Completer<void>();
    var resumed = false;
    final proxy = TelegramStreamProxy((request) async {
      final type = request['@type'] as String;
      calls.add(type);
      switch (type) {
        case 'getFileDownloadedPrefixSize':
          final offset = request['offset'] as int;
          if (resumed) return {'size': fileSize - offset};
          if (offset < stallOffset) return {'size': stallOffset - offset};
          if (!stalled.isCompleted) stalled.complete();
          return {'size': 0};
        case 'readFilePart':
          return {
            'data': base64Encode(List<int>.filled(request['count'] as int, 7)),
          };
        default:
          return {};
      }
    });
    final client = HttpClient();
    addTearDown(() async {
      client.close(force: true);
      await proxy.close();
    });
    const video = Track(
      id: 'video',
      title: 'Video',
      artist: '',
      source: 'Cinema',
      fileId: 1,
      size: fileSize,
    );
    final first = await proxy.uri(video);
    final response = await (await client.getUrl(first)).close();
    final interrupted = expectLater(response.drain<void>(), throwsException);
    await stalled.future;
    expect(calls.where((call) => call == 'readFilePart'), hasLength(24));

    await proxy.interrupt();
    await interrupted.timeout(const Duration(seconds: 2));
    expect(calls, isNot(contains('deleteFile')));
    await proxy.stop();
    expect(calls, contains('deleteFile'));

    resumed = true;
    final second = await proxy.uri(video);
    final tail = await client.getUrl(second);
    tail.headers.set('Range', 'bytes=$stallOffset-');
    final replay = await tail.close();
    expect(await replay.expand((chunk) => chunk).toList(), [7, 7, 7, 7]);
  });

  test(
    'changing or stopping tracks deletes only the previous audio buffer',
    () async {
      final calls = <Map<String, dynamic>>[];
      final proxy = TelegramStreamProxy((json) async {
        calls.add(json);
        return {};
      });
      addTearDown(proxy.close);
      const first = Track(
        id: 'first',
        title: 'First',
        artist: 'Artist',
        source: 'Channel',
        fileId: 1,
        size: 100,
      );
      const second = Track(
        id: 'second',
        title: 'Second',
        artist: 'Artist',
        source: 'Channel',
        fileId: 2,
        size: 100,
      );
      await proxy.uri(first);
      expect(
        calls,
        isEmpty,
        reason: 'Active audio stays available for seeking',
      );
      await proxy.uri(second);
      expect(calls, [
        {'@type': 'cancelDownloadFile', 'file_id': 1, 'only_if_pending': false},
        {'@type': 'deleteFile', 'file_id': 1},
      ]);
      expect(proxy.isStreaming(2), isTrue);
      await proxy.stop();
      expect(calls.last, {'@type': 'deleteFile', 'file_id': 2});
      expect(proxy.isStreaming(2), isFalse);
    },
  );

  test(
    'rapid replay waits for old deletion before activating the same file',
    () async {
      final deleting = Completer<void>(), finish = Completer<void>();
      final proxy = TelegramStreamProxy((json) async {
        if (json['@type'] == 'deleteFile') {
          if (!deleting.isCompleted) {
            deleting.complete();
          }
          await finish.future;
        }
        return {};
      });
      addTearDown(() async {
        if (!finish.isCompleted) {
          finish.complete();
        }
        await proxy.close();
      });
      const track = Track(
        id: 'same',
        title: 'Same',
        artist: 'Artist',
        source: 'Channel',
        fileId: 7,
        size: 100,
      );
      await proxy.uri(track);
      final old = proxy.uri(track);
      final oldError = expectLater(old, throwsStateError);
      await deleting.future;
      var opened = false;
      final latest = proxy.uri(track).then((uri) {
        opened = true;
        return uri;
      });
      await Future<void>.delayed(Duration.zero);
      expect(opened, isFalse);
      expect(proxy.isStreaming(7), isFalse);
      finish.complete();
      await oldError;
      await latest;
      expect(proxy.isStreaming(7), isTrue);
    },
  );

  test('new source wins concurrent opens and old URLs expire', () async {
    final proxy = TelegramStreamProxy((_) async => {});
    addTearDown(proxy.close);
    const track = Track(
      id: 'a',
      title: 'A',
      artist: 'B',
      source: 'Chat',
      fileId: 1,
      size: 100,
    );
    final first = proxy.uri(track);
    final firstError = expectLater(first, throwsStateError);
    final second = await proxy.uri(track);
    await firstError;
    final third = await proxy.uri(track);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final old = await (await client.openUrl('HEAD', second)).close();
    expect(old.statusCode, 403);
    await old.drain<void>();
    final current = await (await client.openUrl('HEAD', third)).close();
    expect(current.statusCode, 200);
    await current.drain<void>();
  });

  test(
    'a new seek supersedes a stalled old range without waiting for its timeout',
    () async {
      final started = Completer<void>();
      final proxy = TelegramStreamProxy((json) async {
        if (json['@type'] == 'downloadFile' ||
            json['@type'] == 'cancelDownloadFile') {
          return {};
        }
        if (json['@type'] == 'getFileDownloadedPrefixSize') {
          if (json['offset'] == 0) {
            if (!started.isCompleted) started.complete();
            return {'size': 0};
          }
          return {'size': 10};
        }
        return {'data': base64Encode(List.filled(json['count'] as int, 7))};
      });
      final client = HttpClient();
      addTearDown(() async {
        client.close(force: true);
        await proxy.close();
      });
      final uri = await proxy.uri(
        const Track(
          id: 'a',
          title: 'A',
          artist: 'B',
          source: 'Chat',
          fileId: 1,
          size: 100,
        ),
      );
      final oldRequest = await client.getUrl(uri);
      final oldResult = oldRequest
          .close()
          .then((r) => r.drain<void>())
          .catchError((Object _) {});
      await started.future;
      final seek = await client.getUrl(uri);
      seek.headers.set('Range', 'bytes=90-99');
      final response = await seek.close().timeout(const Duration(seconds: 2));
      expect(response.statusCode, 206);
      expect(
        await response.fold<List<int>>([], (a, b) => a..addAll(b)),
        List.filled(10, 7),
      );
      await oldResult;
    },
  );
  test('middle and end seeks bypass an in-flight old cache request and ignore its late error', () async {
    final blocked = Completer<Map<String, dynamic>>();
    final started = Completer<void>();
    final errors = <String>[];
    final proxy = TelegramStreamProxy((json) async {
      if (json['@type'] == 'downloadFile' ||
          json['@type'] == 'cancelDownloadFile') {
        return {};
      }
      if (json['@type'] == 'getFileDownloadedPrefixSize') {
        if (json['offset'] == 0) {
          if (!started.isCompleted) started.complete();
          return blocked.future;
        }
        return {'size': 100 - (json['offset'] as int)};
      }
      return {
        'data': base64Encode(
          List.generate(
            json['count'] as int,
            (i) => ((json['offset'] as int) + i) % 251,
          ),
        ),
      };
    });
    final subscription = proxy.errors.listen(errors.add);
    final client = HttpClient();
    addTearDown(() async {
      if (!blocked.isCompleted) blocked.complete({'size': 0});
      client.close(force: true);
      await proxy.close();
      await subscription.cancel();
    });
    final uri = await proxy.uri(
      const Track(
        id: 'pending',
        title: 'Pending',
        artist: 'Fixture',
        source: 'Test',
        fileId: 1,
        size: 100,
      ),
    );
    final old = await client.getUrl(uri);
    final oldResult = old
        .close()
        .then((r) => r.drain<void>())
        .catchError((Object _) {});
    await started.future.timeout(const Duration(seconds: 2));
    for (final offset in [50, 90, 20]) {
      final request = await client.getUrl(uri);
      request.headers.set('Range', 'bytes=$offset-${offset + 9}');
      final response = await request.close().timeout(
        const Duration(seconds: 1),
      );
      expect(
        await response.fold<List<int>>([], (a, b) => a..addAll(b)),
        List.generate(10, (i) => offset + i),
      );
    }
    blocked.completeError(StateError('Late failure from superseded range'));
    await oldResult;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(errors, isEmpty);
  });

  test('seeking past a backpressured abandoned response still streams middle and tail bytes', () async {
    const size = 64 * 1024 * 1024;
    final chunk = base64Encode(List.filled(128 * 1024, 13));
    var reads = 0;
    final errors = <String>[];
    final proxy = TelegramStreamProxy((json) async {
      if (json['@type'] == 'downloadFile' ||
          json['@type'] == 'cancelDownloadFile') {
        return {};
      }
      if (json['@type'] == 'getFileDownloadedPrefixSize') {
        return {'size': size - (json['offset'] as int)};
      }
      reads++;
      final count = json['count'] as int;
      return {
        'data': count == 128 * 1024
            ? chunk
            : base64Encode(List.filled(count, 13)),
      };
    });
    final errorsSubscription = proxy.errors.listen(errors.add);
    final client = HttpClient();
    StreamSubscription<List<int>>? paused;
    addTearDown(() async {
      client.close(force: true);
      await paused?.cancel();
      await proxy.close();
      await errorsSubscription.cancel();
    });
    final uri = await proxy.uri(
      const Track(
        id: 'slow-reader',
        title: 'Slow reader',
        artist: 'Fixture',
        source: 'Test',
        fileId: 4,
        size: size,
      ),
    );
    final response = await (await client.getUrl(uri)).close();
    final received = Completer<void>();
    paused = response.listen((_) {
      paused!.pause();
      if (!received.isCompleted) received.complete();
    }, onError: (Object _) {});
    await received.future.timeout(const Duration(seconds: 2));
    // Wait for the old response's socket send buffer to stop accepting data.
    var unchanged = 0, previous = reads;
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (unchanged < 3 && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
      unchanged = reads == previous ? unchanged + 1 : 0;
      previous = reads;
    }
    expect(unchanged, 3, reason: 'Fixture must reach socket backpressure');
    expect(reads * 128 * 1024, lessThan(size));
    for (final offset in [size ~/ 2, size - 1024]) {
      final seek = await client.getUrl(uri);
      seek.headers.set('Range', 'bytes=$offset-${offset + 1023}');
      final result = await seek.close().timeout(const Duration(seconds: 2));
      expect(result.statusCode, 206);
      expect(
        await result.fold<List<int>>([], (a, b) => a..addAll(b)),
        List.filled(1024, 13),
      );
    }
    expect(errors, isEmpty);
  });

  test('byte ranges cover full, open-ended, suffix and invalid requests', () {
    expect(ByteRange.parse(null, 100).length, 100);
    expect(ByteRange.parse('bytes=20-', 100).start, 20);
    expect(ByteRange.parse('bytes=-10', 100).start, 90);
    expect(ByteRange.parse('bytes=20-999', 100).end, 99);
    for (final header in [
      'bytes=-0',
      'bytes=200-',
      'bytes=30-20',
      'bytes=0-1,3-4',
      'bytes=-',
      'garbage',
    ]) {
      expect(
        () => ByteRange.parse(header, 100),
        throwsFormatException,
        reason: header,
      );
    }
  });

  test(
    'original file bytes survive full streaming, buffering and seek ranges',
    () async {
      final bytes = List.generate(600000, (i) => i % 251);
      var waits = 0;
      final calls = <Map<String, dynamic>>[];
      final proxy = TelegramStreamProxy((json) async {
        calls.add(json);
        switch (json['@type']) {
          case 'downloadFile':
            return {'@type': 'file'};
          case 'getFileDownloadedPrefixSize':
            if (waits++ == 0) return {'size': 0};
            return {'size': bytes.length - (json['offset'] as int)};
          case 'readFilePart':
            final offset = json['offset'] as int, count = json['count'] as int;
            return {
              'data': base64Encode(bytes.sublist(offset, offset + count)),
            };
          default:
            throw StateError('Unexpected request');
        }
      });
      final client = HttpClient();
      addTearDown(() async {
        client.close(force: true);
        await proxy.close();
      });
      final uri = await proxy.uri(
        Track(
          id: 'a',
          title: 'A',
          artist: 'B',
          source: 'Chat',
          fileId: 12,
          size: bytes.length,
          mime: 'audio/mpeg',
        ),
      );
      final full = await (await client.getUrl(uri)).close();
      expect(full.statusCode, 200);
      expect(full.contentLength, bytes.length);
      expect(full.headers.contentType?.mimeType, 'audio/mpeg');
      final streamed = await full.fold<List<int>>(
        [],
        (previous, chunk) => previous..addAll(chunk),
      );
      expect(streamed.length, bytes.length);
      expect(sha256.convert(streamed), sha256.convert(bytes));
      expect(
        calls.where((c) => c['@type'] == 'readFilePart').length,
        greaterThan(1),
      );
      expect(calls.first['offset'], 0);
      expect(calls.first['limit'], bytes.length);
      final get = await client.getUrl(uri);
      get.headers.set('Range', 'bytes=100-350000');
      final response = await get.close();
      expect(response.statusCode, 206);
      expect(
        response.headers.value('Content-Range'),
        'bytes 100-350000/600000',
      );
      final actual = await response.fold<List<int>>(
        [],
        (previous, chunk) => previous..addAll(chunk),
      );
      expect(actual, bytes.sublist(100, 350001));
      expect(waits, greaterThan(1));
      final downloads = calls
          .where((c) => c['@type'] == 'downloadFile')
          .toList();
      expect(downloads.last['offset'], 100);
      expect(downloads.last['limit'], 349901);
      final head = await client.openUrl('HEAD', uri);
      final headResponse = await head.close();
      expect(headResponse.contentLength, bytes.length);
      await headResponse.drain<void>();
      final bad = await client.getUrl(uri.replace(path: '/wrong/1'));
      final badResponse = await bad.close();
      expect(badResponse.statusCode, 403);
      await badResponse.drain<void>();
      final invalid = await client.getUrl(uri);
      invalid.headers.set('Range', 'bytes=999999-');
      final invalidResponse = await invalid.close();
      expect(invalidResponse.statusCode, 416);
      await invalidResponse.drain<void>();
      final suffix = await client.getUrl(uri);
      suffix.headers.set('Range', 'bytes=-20');
      final suffixResponse = await suffix.close();
      expect(
        await suffixResponse.fold<List<int>>([], (a, b) => a..addAll(b)),
        bytes.sublist(bytes.length - 20),
      );
      expect(calls.every((c) => c['file_id'] == 12), isTrue);
    },
  );

  test(
    'music keeps streaming past a temporarily unreadable downloaded prefix',
    () async {
      const prefix = VideoStreamCache.pageSize;
      final bytes = _VideoRanges.bytes(0, prefix * 2 + 37);
      final downloads = <int>[];
      final errors = <String>[];
      var retries = 0;
      final proxy = TelegramStreamProxy((json) async {
        final offset = json['offset'] as int? ?? 0;
        switch (json['@type']) {
          case 'downloadFile':
            downloads.add(offset);
          case 'getFileDownloadedPrefixSize':
            return {'size': bytes.length - offset};
          case 'readFilePart':
            final count = json['count'] as int;
            if (offset == prefix) {
              if (retries++ == 0) {
                throw TdException(400, 'File part is not yet available');
              }
              return {'data': base64Encode(bytes.sublist(offset, offset + 17))};
            }
            return {
              'data': base64Encode(bytes.sublist(offset, offset + count)),
            };
        }
        return {};
      });
      final client = HttpClient();
      final subscription = proxy.errors.listen(errors.add);
      addTearDown(() async {
        client.close(force: true);
        await proxy.close();
        await subscription.cancel();
      });
      final uri = await proxy.uri(_song(bytes.length));
      final response = await (await client.getUrl(uri)).close();
      expect(await response.expand((chunk) => chunk).toList(), bytes);
      expect(retries, 2);
      expect(downloads, [0]);
      expect(errors, isEmpty);
    },
  );

  test('music refills a stopped download at the first missing byte', () async {
    const prefix = VideoStreamCache.pageSize;
    final bytes = _VideoRanges.bytes(0, prefix + 495);
    final downloads = <(int, int)>[];
    var probes = 0;
    final proxy = TelegramStreamProxy((json) async {
      final offset = json['offset'] as int? ?? 0;
      switch (json['@type']) {
        case 'downloadFile':
          downloads.add((offset, json['limit'] as int));
        case 'getFile':
          return {
            'local': {
              // A slow but active transfer must get time to deliver more bytes.
              'is_downloading_active': ++probes == 1,
              'download_offset': 0,
            },
          };
        case 'getFileDownloadedPrefixSize':
          final end = downloads.length == 1 ? prefix : bytes.length;
          return {'size': end - offset};
        case 'readFilePart':
          return {
            'data': base64Encode(
              bytes.sublist(offset, offset + (json['count'] as int)),
            ),
          };
      }
      return {};
    }, stallTimeout: const Duration(milliseconds: 1200));
    final client = HttpClient();
    addTearDown(() async {
      client.close(force: true);
      await proxy.close();
    });
    final uri = await proxy.uri(_song(bytes.length));
    final response = await (await client.getUrl(uri)).close();
    expect(await response.expand((chunk) => chunk).toList(), bytes);
    expect(probes, 2);
    expect(downloads, [(0, bytes.length), (prefix, 495)]);
  });

  test('a music seek supersedes a pending refill status check', () async {
    final probing = Completer<void>();
    final oldStatus = Completer<Json>();
    final downloads = <int>[];
    final proxy = TelegramStreamProxy((json) async {
      final offset = json['offset'] as int? ?? 0;
      switch (json['@type']) {
        case 'downloadFile':
          downloads.add(offset);
        case 'getFile':
          probing.complete();
          return oldStatus.future;
        case 'getFileDownloadedPrefixSize':
          return {'size': offset == 0 ? 0 : 10};
        case 'readFilePart':
          return {
            'data': base64Encode(List<int>.filled(json['count'] as int, 7)),
          };
      }
      return {};
    }, stallTimeout: const Duration(seconds: 2));
    final client = HttpClient();
    addTearDown(() async {
      client.close(force: true);
      await proxy.close();
    });
    final uri = await proxy.uri(_song(100));
    final oldRequest = await client.getUrl(uri);
    final oldResult = oldRequest
        .close()
        .then((r) => r.drain<void>())
        .catchError((Object _) {});
    await probing.future.timeout(const Duration(seconds: 3));
    final seek = await client.getUrl(uri);
    seek.headers.set('Range', 'bytes=90-99');
    final response = await seek.close().timeout(const Duration(seconds: 2));
    expect(response.statusCode, 206);
    expect(
      await response.expand((chunk) => chunk).toList(),
      List.filled(10, 7),
    );
    await oldResult;
    oldStatus.complete({
      'local': {'is_downloading_active': false},
    });
    await Future<void>.delayed(Duration.zero);
    expect(downloads, [0, 90]);
  });

  test(
    'a stalled Telegram download reports an error and terminates the request',
    () async {
      final proxy = TelegramStreamProxy(
        (json) async => json['@type'] == 'downloadFile' ? {} : {'size': 0},
        stallTimeout: const Duration(milliseconds: 50),
      );
      final client = HttpClient();
      addTearDown(() async {
        client.close(force: true);
        await proxy.close();
      });
      final error = proxy.errors.first;
      final uri = await proxy.uri(
        const Track(
          id: 'a',
          title: 'A',
          artist: 'B',
          source: 'Chat',
          fileId: 9,
          size: 50,
        ),
      );
      final request = await client.getUrl(uri);
      final result = request
          .close()
          .then((r) => r.drain<void>())
          .catchError((Object _) {});
      expect(
        await error.timeout(const Duration(seconds: 3)),
        contains('buffer'),
      );
      await result;
    },
  );
}

Track _song(int size) => Track(
  id: 'song',
  title: 'Music',
  artist: '',
  source: 'Music',
  fileId: 10,
  size: size,
  mime: 'audio/mpeg',
);

Track _episode(
  int number, {
  Duration duration = const Duration(minutes: 2),
  int? fileId,
  String? remoteFileUniqueId,
}) => Track(
  id: '-100:$number',
  title: 'Episode $number',
  artist: '',
  source: 'Test channel',
  fileId: fileId ?? number,
  remoteFileUniqueId: remoteFileUniqueId,
  size: 60 * 1024 * 1024,
  duration: duration,
  mime: 'video/mp4',
);

class _VideoRanges {
  _VideoRanges(Directory directory, this.pages)
    : cache = VideoStreamCache(
        File('${directory.path}/resume.cache'),
        pages: pages,
      );

  static Future<_VideoRanges> create({int pages = 512}) async {
    final directory = await Directory.systemTemp.createTemp(
      'auralis-video-cache-test',
    );
    final fixture = _VideoRanges(directory, pages);
    addTearDown(() async {
      fixture.client.close(force: true);
      await fixture.proxy.close();
      await fixture.cache.clear();
      await directory.delete(recursive: true);
    });
    return fixture;
  }

  final VideoStreamCache cache;
  final int pages;
  final client = HttpClient();
  final calls = <Json>[];
  final available = <int, ByteRange>{};
  Future<Json>? Function(Json)? override;
  late final proxy = TelegramStreamProxy(request, videoCache: cache);

  List<Json> get downloads =>
      calls.where((json) => json['@type'] == 'downloadFile').toList();

  Future<_VideoRanges> reopen() async {
    client.close(force: true);
    await proxy.close();
    await cache.close();
    final reopened = _VideoRanges(cache.file.parent, pages);
    addTearDown(() async {
      reopened.client.close(force: true);
      await reopened.proxy.close();
      await reopened.cache.close();
    });
    return reopened;
  }

  static List<int> bytes(int offset, int length) =>
      List.generate(length, (index) => (index + offset) % 251);

  Future<Json> request(Json json) async {
    calls.add(json);
    if (override?.call(json) case final result?) return result;
    final id = json['file_id'] as int;
    final offset = json['offset'] as int? ?? 0;
    switch (json['@type']) {
      case 'downloadFile':
        available[id] = ByteRange(offset, offset + (json['limit'] as int) - 1);
      case 'deleteFile':
        available.remove(id);
      case 'getFileDownloadedPrefixSize':
        final range = available[id];
        return {
          'size': range == null || offset < range.start || offset > range.end
              ? 0
              : range.end - offset + 1,
        };
      case 'readFilePart':
        return {'data': base64Encode(bytes(offset, json['count'] as int))};
    }
    return {};
  }

  Future<List<int>> read(Uri uri, int start, int end) async {
    final request = await client.getUrl(uri);
    request.headers.set('Range', 'bytes=$start-$end');
    final response = await request.close();
    expect(response.statusCode, 206);
    return response.expand((chunk) => chunk).toList();
  }
}
