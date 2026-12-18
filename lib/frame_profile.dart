import 'dart:io';
import 'dart:ui' show FrameTiming;

import 'package:flutter/widgets.dart';

/// Compile-time opt-in for profile/release comparisons on a target device.
void startFrameProfile(WidgetsBinding binding, Stopwatch startup) {
  if (!const bool.fromEnvironment('AURALIS_PROFILE_FRAMES')) return;
  binding.addPostFrameCallback((_) {
    debugPrint(
      'Auralis startup first Flutter frame: ${startup.elapsedMicroseconds} µs',
    );
  });
  final build = <int>[], raster = <int>[], total = <int>[];
  var pipelineOverBudget = 0, spanOverBudget = 0;
  double? windowHz;

  String summarize(List<int> times) {
    times.sort();
    final mean = times.reduce((sum, time) => sum + time) / times.length;
    final p95 = times[(times.length * .95).ceil() - 1];
    return '${mean.toStringAsFixed(0)}/$p95/${times.last}';
  }

  void report() {
    if (build.isEmpty) return;
    debugPrint(
      'Auralis frames n=${build.length} Hz=$windowHz '
      'mean/p95/max µs build=${summarize(build)} raster=${summarize(raster)} '
      'span=${summarize(total)} pipelineOverBudget=$pipelineOverBudget '
      'spanOverBudget=$spanOverBudget rssBytes=${ProcessInfo.currentRss}',
    );
    build.clear();
    raster.clear();
    total.clear();
    pipelineOverBudget = spanOverBudget = 0;
  }

  binding.addTimingsCallback((List<FrameTiming> timings) {
    final refreshRate =
        binding.platformDispatcher.implicitView?.display.refreshRate;
    final hz = refreshRate != null && refreshRate.isFinite && refreshRate > 0
        ? refreshRate
        : 60.0;
    if (hz != windowHz) report();
    windowHz = hz;
    final budget = 1000000 / hz;
    for (final timing in timings) {
      final ui = timing.buildDuration.inMicroseconds;
      final gpu = timing.rasterDuration.inMicroseconds;
      final span = timing.totalSpan.inMicroseconds;
      build.add(ui);
      raster.add(gpu);
      total.add(span);
      if (ui > budget || gpu > budget) pipelineOverBudget++;
      if (span > budget) spanOverBudget++;
      if (build.length == 120) report();
    }
  });
}
