import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:auralis/library_content.dart';
import 'package:auralis/models.dart';
import 'package:auralis/native/core.dart';
import 'package:auralis/telegram/stream_proxy.dart';
import 'package:auralis/telegram/td_transport.dart';
import 'package:auralis/video_catalogue.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';
import 'library_phase4_test.dart' show projectionRules;

final _enabled = Platform.environment['AURALIS_PHASE4_BENCHMARK'] == '1';
int median(List<int> values) => (values..sort())[values.length ~/ 2];

List<Track> videos(int count) => List.generate(count, (i) {
  final group = i ~/ 20;
  final name = String.fromCharCodes([
    for (var factor in [676, 26, 1]) 65 + group ~/ factor % 26,
  ]);
  final title = 'Archive Adventure Beacon${name}wood S01E${i % 20 + 1}';
  return Track(
    id: '12:$i',
    title: title,
    originalFilename: '[SubsPlease] $title [1080p].mkv',
    source: 'Archive',
    artist: '',
    date: i,
  );
});

void main() {
  test(
    'cold catalogue construction and persistent reopen',
    () async {
      final folder = await Directory.systemTemp.createTemp(
        'auralis-catalogue-bench',
      );
      addTearDown(() => folder.delete(recursive: true));
      final edits = VideoCatalogueEdits(PortableContent(MemorySettings()), 12)
        ..setMode(VideoChannelMode.mixedMedia);
      final rules = projectionRules(edits);
      for (final size in [5000, 10000, 50000]) {
        final tracks = videos(size);
        final cold = <int>[],
            warm = <int>[],
            beforeRss = <int>[],
            afterRss = <int>[];
        var save = 0;
        for (var trial = 0; trial < 4; trial++) {
          for (final cached in (trial.isEven ? [false, true] : [true, false])) {
            final worker = VideoCatalogueEngine(12);
            final db = '${folder.path}/$size.sqlite3';
            final startRss = ProcessInfo.currentRss;
            var peak = startRss;
            final memory = Timer.periodic(const Duration(milliseconds: 2), (_) {
              peak = max(peak, ProcessInfo.currentRss);
            });
            final clock = Stopwatch()..start();
            final outcome = cached
                ? (await worker.restoreCatalogue(
                    db,
                    rules,
                    tracks,
                    edits.workerEdits(),
                  ))?.delta
                : await worker.update(
                    upserts: tracks,
                    edits: edits.workerEdits(),
                  );
            memory.cancel();
            final elapsed = clock.elapsedMicroseconds;
            expect(outcome?.changed.length, size ~/ 20);
            if (trial > 0) {
              (cached ? warm : cold).add(elapsed);
              (cached ? afterRss : beforeRss).add(peak - startRss);
            }
            if (!cached && trial == 0) {
              clock.reset();
              expect(await worker.saveCatalogue(db, rules), true);
              save = clock.elapsedMicroseconds;
            }
            worker.close();
          }
        }
        stdout.writeln(
          'catalogue $size cold_us=${median(cold)} warm_us=${median(warm)} '
          'initial_save_us=$save peak_rss_before=${median(beforeRss)} peak_rss_after=${median(afterRss)}',
        );
      }
    },
    skip: !_enabled,
    timeout: const Timeout(Duration(minutes: 6)),
  );

  test(
    'binary TDLib transport and local streaming',
    () async {
      final core = NativeCore.instance!;
      final library = Platform.environment['AURALIS_TD_MEDIA_FIXTURE']!;
      final module = DynamicLibrary.open(library);
      final decode = [<int>[], <int>[]];
      for (var trial = 0; trial < 8; trial++) {
        for (final binary in (trial.isEven ? [false, true] : [true, false])) {
          final client = core.openTd(module)!;
          final extra = binary ? 'auralis-media:1' : '1';
          final request =
              '{"@type":"readFilePart","count":131072,"@extra":"$extra"}';
          final clock = Stopwatch()..start();
          for (var i = 0; i < 100; i++) {
            client.send(request);
            final event = binary
                ? client.pollMedia().single
                : client.poll().single;
            final bytes = switch (event) {
              (String _, final TransferableTypedData data) =>
                data.materialize().asUint8List(),
              Map event => base64Decode(event['data'] as String),
              _ => throw StateError('Unexpected TDLib frame'),
            };
            if (bytes.length != 131072 ||
                bytes.first != 120 ||
                bytes.last != 120) {
              throw StateError('Changed media data');
            }
          }
          if (trial > 0) decode[binary ? 1 : 0].add(clock.elapsedMicroseconds);
          client.close();
        }
      }
      stdout.writeln(
        'TDLib part decode+transfer 100 x 128 KiB '
        'legacy_us=${median(decode[0])} binary_us=${median(decode[1])}',
      );

      final timings = [
        <(int, int, int, int, int)>[],
        <(int, int, int, int, int)>[],
      ];
      for (var trial = 0; trial < 4; trial++) {
        for (final binary in (trial.isEven ? [false, true] : [true, false])) {
          final application = NativeApplication.open();
          if (application != null) addTearDown(application.close);
          final td = TdTransport(application: application);
          await td.start(library);
          Stopwatch? stalled;
          var emptyPrefixes = 0;
          final proxy = TelegramStreamProxy((request) {
            if (request['@type'] == 'getFileDownloadedPrefixSize' &&
                stalled != null &&
                  stalled.elapsedMilliseconds < 125) {
              emptyPrefixes++;
              return Future.value({'size': 0});
            }
            return td.request(request);
          }, readPart: binary ? td.requestMediaPart : null, jobs: application?.jobs);
          final http = HttpClient();
          try {
            final clock = Stopwatch()..start();
            final uri = await proxy.uri(
              const Track(
                id: '12:15',
                title: 'Fixture',
                artist: '',
                source: 'Tests',
                size: 64 * 1024 * 1024,
                fileId: 12,
                mime: 'audio/mpeg',
              ),
            );
            Future<(int, int)> read(int start, int length) async {
              final watch = Stopwatch()..start();
              final request = await http.getUrl(uri);
              request.headers.set(
                'range',
                'bytes=$start-${start + length - 1}',
              );
              final reply = await request.close();
              expect(reply.statusCode, 206);
              var seen = 0;
              var first = 0;
              await for (final bytes in reply) {
                if (seen == 0) first = watch.elapsedMicroseconds;
                if (bytes.isNotEmpty) {
                  expect(bytes.first, 120);
                  expect(bytes.last, 120);
                }
                seen += bytes.length;
              }
              expect(seen, length);
              return (first, watch.elapsedMicroseconds);
            }

            final (first, _) = await read(0, 128 * 1024);
            final startup = clock.elapsedMicroseconds;
            final (seek, _) = await read(16 * 1024 * 1024, 128 * 1024);
            final (_, full) = await read(24 * 1024 * 1024, 1024 * 1024);
            stalled = Stopwatch()..start();
            final (buffered, _) = await read(42 * 1024 * 1024, 128 * 1024);
            expect(emptyPrefixes, greaterThan(0));
            expect(buffered, greaterThanOrEqualTo(125000));
            if (trial > 0) {
              timings[binary ? 1 : 0].add((
                first,
                startup,
                seek,
                full,
                buffered,
              ));
            }
          } finally {
            http.close(force: true);
            await proxy.close();
            await td.close();
          }
        }
      }
      for (final (i, result) in timings.indexed) {
        stdout.writeln(
          'Local stream ${i == 0 ? 'legacy' : 'binary'} '
          'first_byte_us=${median(result.map((row) => row.$1).toList())} '
          'startup_us=${median(result.map((row) => row.$2).toList())} '
          'seek_first_byte_us=${median(result.map((row) => row.$3).toList())} '
          'one_mib_us=${median(result.map((row) => row.$4).toList())} '
          'buffer_recovery_us=${median(result.map((row) => row.$5).toList())}',
        );
      }
    },
    skip: !_enabled || Platform.environment['AURALIS_TD_MEDIA_FIXTURE'] == null,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test('prepare Spectrum frames and measure Dart to Rust overhead', () {
    final engine = NativeCore.instance!.openSpectrum()!;
    addTearDown(engine.close);
    final samples = List.generate(64, (frame) {
      final wave = ByteData(2048 * 4);
      for (var i = 0; i < 2048; i++) {
        final sample =
            0.4 * sin((i + frame * 37) * 0.13) + 0.08 * cos(i * 0.31);
        wave.setFloat32(i * 4, sample, Endian.little);
      }
      return wave.buffer.asUint8List();
    });
    String prepare(Uint8List bytes) =>
        engine.analyze(bytes, 'float32le', 48000, 44100, 0.8, base64Encode)!;
    final runs = [<int>[], <int>[]];
    for (var trial = 0; trial < 8; trial++) {
      for (final native in (trial.isEven ? [false, true] : [true, false])) {
        final clock = Stopwatch()..start();
        var length = 0;
        for (var i = 0; i < 4500; i++) {
          final input = samples[i % samples.length];
          length += (native ? prepare(input) : base64Encode(input)).length;
        }
        expect(length, 4500 * (native ? 2732 : 10924));
        if (trial > 0) runs[native ? 1 : 0].add(clock.elapsedMicroseconds);
      }
    }
    stdout.writeln(
      'Spectrum host median us/frame '
      'legacy=${median(runs[0]) / 4500} native=${median(runs[1]) / 4500}',
    );
    if (Platform.environment['AURALIS_SPECTRUM_BENCH_FRAMES']
        case final destination?) {
      File(destination).writeAsStringSync(
        jsonEncode([
          for (final input in samples) [base64Encode(input), prepare(input)],
        ]),
      );
    }
  }, skip: !_enabled);
}
