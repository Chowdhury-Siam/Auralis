import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef MusicVisualizerFrame = ({
  Uint8List samples,
  int rate,
  String format,
  double? gain,
  int? deviceVolume,
});

/// Foreground-only output analysis, separate from Auralis's playback backend.
/// Serializes permission/start/stop and never queues overlapping sample reads.
class MusicVisualizerCapture {
  MusicVisualizerCapture({
    MethodChannel? channel,
    required this.onFrame,
    required this.onError,
    this.canRead,
    this.sessionId,
  }) : _channel = channel ?? const MethodChannel('app.auralis/visualizer');

  final MethodChannel _channel;
  final ValueChanged<MusicVisualizerFrame> onFrame;
  final void Function(String message) onError;
  final bool Function()? canRead;
  final Future<int?> Function()? sessionId;
  Timer? _timer;
  Future<void> _pending = Future.value();
  bool _desired = false, _disposed = false, _reading = false;
  int _generation = 0, _fps = 30;

  void setActive(bool active, {int fps = 30}) {
    final nextFps = fps.clamp(20, 60);
    if (_disposed || (_desired == active && _fps == nextFps)) return;
    _fps = nextFps;
    if (_desired == active) {
      if (_timer != null) _scheduleReads(_generation);
      return;
    }
    _desired = active;
    final generation = ++_generation;
    _timer?.cancel();
    _timer = null;
    _pending = _pending.then((_) async {
      try {
        await _channel.invokeMethod<void>('stop');
        if (!_desired || _disposed || generation != _generation) return;
        final id = await sessionId?.call();
        if (!_desired || _disposed || generation != _generation) return;
        await _channel.invokeMethod<void>(
          'start',
          id == null ? null : {'sessionId': id},
        );
        if (!_desired || _disposed || generation != _generation) {
          await _channel.invokeMethod<void>('stop');
          return;
        }
        _scheduleReads(generation);
      } catch (error) {
        if (!_disposed && generation == _generation) {
          _desired = false;
          onError(
            error is PlatformException && error.message != null
                ? error.message!
                : 'Output audio analysis is unavailable on this device.',
          );
        }
      }
    });
  }

  void _scheduleReads(int generation) {
    _timer?.cancel();
    _timer = Timer.periodic(
      Duration(microseconds: (1000000 / _fps).ceil()),
      (_) => unawaited(_read(generation)),
    );
  }

  Future<void> _read(int generation) async {
    if (_reading || !_desired || _disposed || canRead?.call() == false) return;
    _reading = true;
    final requested = Stopwatch()..start();
    try {
      final frame = await _channel.invokeMapMethod<String, dynamic>('read');
      if (_disposed ||
          generation != _generation ||
          frame == null ||
          canRead?.call() == false ||
          requested.elapsedMilliseconds > 120) {
        return;
      }
      final samples = frame['samples'], rate = frame['rate'];
      final format = frame['format'] ?? 'uint8';
      final sampleBytes = switch (format) {
        'uint8' => 1,
        'float32le' => 4,
        _ => 0,
      };
      if (sampleBytes > 0 &&
          samples is Uint8List &&
          samples.length >= 128 * sampleBytes &&
          samples.length <= 4096 * sampleBytes &&
          samples.length % sampleBytes == 0 &&
          rate is int &&
          rate >= 8000 &&
          rate <= 192000) {
        final gain = frame['gain'], deviceVolume = frame['deviceVolume'];
        onFrame((
          samples: samples,
          rate: rate,
          format: format as String,
          gain: gain is num && gain.isFinite && gain >= 0 && gain <= 1
              ? gain.toDouble()
              : null,
          deviceVolume: deviceVolume is int && deviceVolume >= 0
              ? deviceVolume
              : null,
        ));
      }
    } catch (_) {
      if (!_disposed && generation == _generation) {
        setActive(false);
        onError(
          'Output audio analysis stopped. Check your output device and retry.',
        );
      }
    } finally {
      _reading = false;
    }
  }

  @visibleForTesting
  Future<void> get settled => _pending;

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _desired = false;
    ++_generation;
    _timer?.cancel();
    _timer = null;
    await _pending;
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (_) {
      // Missing plugins or a closing engine must not interrupt audio playback.
    }
  }
}
