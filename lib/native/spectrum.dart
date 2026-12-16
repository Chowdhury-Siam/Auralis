part of 'core.dart';

typedef _SpectrumPower = Int32 Function(
  Pointer<Uint8>,
  Size,
  Uint8,
  Uint32,
  Uint32,
  Double,
  Pointer<Float>,
);
typedef _SpectrumPowerDart = int Function(
  Pointer<Uint8>,
  int,
  int,
  int,
  int,
  double,
  Pointer<Float>,
);

extension NativeAudioBindings on NativeCore {
  NativeSpectrum? openSpectrum() {
    try {
      return NativeSpectrum._(
        _library.lookupFunction<_SpectrumPower, _SpectrumPowerDart>(
          'auralis_spectrum_power',
        ),
      );
    } on ArgumentError {
      return null;
    }
  }
}

class NativeSpectrum {
  NativeSpectrum._(this._power);

  static const _inputBytes = 4096 * 4;
  static const _outputBytes = 512 * 4;
  final _SpectrumPowerDart _power;
  final _input = calloc<Uint8>(_inputBytes);
  final _output = calloc<Float>(512);
  bool _closed = false;

  /// The callback borrows 512 little-endian f32 powers until the next call.
  T? analyze<T>(
    Uint8List input,
    String format,
    int rate,
    int outputRate,
    double gain,
    T Function(Uint8List) consume,
  ) {
    if (_closed || input.length > _inputBytes) return null;
    final kind = switch (format) {
      'uint8' => 0,
      'float32le' => 1,
      _ => -1,
    };
    if (kind < 0) return null;
    _input.asTypedList(input.length).setAll(0, input);
    final ok = _power(
      _input,
      input.length,
      kind,
      rate,
      outputRate,
      gain,
      _output,
    );
    return ok == 1
        ? consume(_output.cast<Uint8>().asTypedList(_outputBytes))
        : null;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    calloc.free(_input);
    calloc.free(_output);
  }
}
