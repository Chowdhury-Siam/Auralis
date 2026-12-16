import 'dart:io';
import 'dart:math';

import 'package:auralis/native/core.dart';

void main() {
  stdout.writeln(
    'Configured native core loaded = ${NativeCore.instance != null}',
  );
  final rng = Random(443);
  for (final count in [5000, 10000, 50000]) {
    final original = List.generate(count, (_) => Object());
    final shuffled = [...original]..shuffle(rng);

    List<Object> legacy() {
      final remaining = [...shuffled], restored = <Object>[];
      for (final item in original) {
        final index = remaining.indexWhere(
          (candidate) => identical(candidate, item),
        );
        if (index >= 0) restored.add(remaining.removeAt(index));
      }
      return [...restored, ...remaining];
    }

    final older = <double>[], shared = <double>[];
    double time(List<Object> Function() action) {
      final watch = Stopwatch()..start();
      final result = action();
      watch.stop();
      if (result.length != original.length) {
        throw StateError('Queue length mismatch');
      }
      for (var i = 0; i < result.length; i++) {
        if (!identical(result[i], original[i])) {
          throw StateError('Queue order mismatch at $i');
        }
      }
      return watch.elapsedMicroseconds / 1000;
    }

    for (var i = 0; i < 6; i++) {
      final legacyMs = time(legacy);
      final sharedMs = time(() => restoreQueueOrder(shuffled, original));
      if (i > 0) {
        older.add(legacyMs);
        shared.add(sharedMs);
      }
    }
    older.sort();
    shared.sort();
    stdout.writeln('$count entries: ${older[2]} ms → ${shared[2]} ms');
  }
}
