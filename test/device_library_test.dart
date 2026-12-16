import 'dart:io';

import 'package:auralis/device_library.dart';
import 'package:auralis/player.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/video_playback_data.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

void main() {
  testWidgets(
    'On Device uses native browse and captured playback for 100,000 files',
    (tester) async {
      final temporary = Directory.systemTemp.createTempSync(
        'auralis-device-scale-',
      );
      final folder = Directory('${temporary.path}/media')..createSync();
      final library = DeviceLibrary(Directory('${temporary.path}/index'));
      final player = PlayerController(
        FakeAudio(),
        TelegramStreamProxy(
          (_) => throw StateError('unexpected Telegram request'),
        ),
        MemorySettings(),
      );
      addTearDown(() async {
        await player.shutdown();
        temporary.deleteSync(recursive: true);
      });
      expect(library.supported, isTrue);
      for (var subfolder = 0; subfolder < 50; subfolder++) {
        final dir = Directory('${folder.path}/$subfolder')..createSync();
        for (var row = 0; row < 1000; row++) {
          final id = (subfolder * 1000 + row).toString().padLeft(5, '0');
          File('${dir.path}/Song $id.mp3').writeAsStringSync('audio');
          File('${dir.path}/Video $id.mp4').writeAsStringSync('video');
        }
      }
      expect(
        await tester.runAsync(() => library.selectFolder(folder.path)),
        isTrue,
      );
      final music = library.header(false)!;
      final video = library.header(true)!;
      expect(music.count, 50000);
      expect(video.count, 50000);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeviceLibraryCard(
              library: library,
              video: false,
              onPlay: (queue) => player.playDeviceQueue(library, queue),
            ),
          ),
        ),
      );

      Future<void> until(bool Function() done) async {
        for (var attempt = 0; attempt < 500; attempt++) {
          if (done()) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        fail('The On Device view did not reach the expected state.');
      }

      await tester.tap(find.text('On Device'));
      await until(() => find.text('Song 00000').evaluate().isNotEmpty);
      await tester.tap(find.text('Song 00000'));
      await until(
        () => player.current?.title == 'Song 00000' && !player.loading,
      );
      expect(player.queue.length, 50000);
      await tester.runAsync(player.next);
      expect(player.current?.title, 'Song 00001');

      final sample = library.window(true, 40000, video.revision);
      expect(sample.length, 64);
      final captured = await tester.runAsync(
        () => library.capture(true, sample.first.id, video.revision),
      );
      expect(captured?.selected, 40000);
      final videoQueue = VideoSessionQueue(
        VideoTrackQueue(captured!, onDevice: true),
      );
      expect(videoQueue.length, 50000);
      expect(videoQueue[40000].title, 'Video 40000');
      expect(videoQueue[40000].uri?.scheme, 'file');
      expect(videoQueue.move(40000, 40001), isTrue);
      expect(videoQueue[40001].title, 'Video 40000');
      await tester.pumpWidget(const SizedBox());

      final indexed = library.folder!;
      final separator = Platform.pathSeparator;
      final previous = File('$indexed${separator}0${separator}Song 00000.mp3');
      final updated = '$indexed${separator}0${separator}A new title.mp3';
      previous.renameSync(updated);
      File('$indexed${separator}0${separator}Video 00000.mp4').deleteSync();
      expect(
        await tester.runAsync(
          () => library.reconcileFiles(indexed, [previous.path, updated]),
        ),
        isTrue,
      );
      final next = library.header(false)!;
      expect(next.count, music.count);
      expect(next.revision, greaterThan(music.revision));
      expect(
        library.window(false, 0, next.revision).first.title,
        'A new title',
      );
      // This unreported deletion becomes visible on the next full scan.
      expect(library.header(true), video);
    },
    skip: Platform.environment['AURALIS_DEVICE_LIBRARY_FIXTURE'] != '1',
  );
}
