part of 'core.dart';

typedef _AppOpen = Pointer<Uint8> Function(Pointer<Uint8>, Size, Pointer<Size>);
typedef _AppOpenDart = Pointer<Uint8> Function(
  Pointer<Uint8>,
  int,
  Pointer<Size>,
);
typedef _AppCall = Pointer<Uint8> Function(
  Uint64,
  Pointer<Uint8>,
  Size,
  Pointer<Size>,
);
typedef _AppCallDart = Pointer<Uint8> Function(
  int,
  Pointer<Uint8>,
  int,
  Pointer<Size>,
);
typedef _AppClose = Int32 Function(Uint64);
typedef _AppMediaOpen = Uint64 Function(Uint64, Pointer<Uint8>, Size);
typedef _AppMediaRead = Pointer<Uint8> Function(
  Uint64,
  Uint64,
  Size,
  Size,
  Pointer<Size>,
);
typedef _AppMediaClose = Int32 Function(Uint64, Uint64);

/// One application across the Flutter host and its cancellable Library workers.
/// Device-specific work still runs through its corresponding platform APIs.
class NativeApplication {
  NativeApplication._(this._core, this.address, this._generation) {
    _finalizer.attach(this, (_core, address), detach: this);
  }

  final NativeCore _core;
  final int address;
  int _generation;
  int get generation => _generation;
  bool _closed = false;
  late final bool supportsProduction =
      query({'op': 'preference_mirror'}) != null;
  late final ApplicationJobs jobs = ApplicationJobs._(this);
  late final _events = StreamController<NativeApplicationEvent>.broadcast(
    onListen: _subscribe,
    onCancel: _unsubscribe,
  );
  int _subscription = 0;
  bool _pollScheduled = false;
  Stream<NativeApplicationEvent> get events => _events.stream;

  void _subscribe() {
    if (_closed) return;
    _subscription = _core._appSubscribe(address);
    _schedulePoll();
  }

  void _unsubscribe() {
    if (_subscription == 0) return;
    _core._appUnsubscribe(address, _subscription);
    _subscription = 0;
  }

  void _schedulePoll() {
    if (_closed || _subscription == 0 || _pollScheduled) return;
    _pollScheduled = true;
    scheduleMicrotask(() {
      _pollScheduled = false;
      _poll();
    });
  }

  void _poll() {
    if (_closed || _subscription == 0) return;
    final result = using((arena) {
      final length = arena<Size>();
      final pointer = _core._appPoll(address, _subscription, 64, length);
      return _core._appResult(pointer, length.value);
    });
    if (result == null) return;
    if (result['reset'] case final Map<String, dynamic> state) {
      _events.add(
        NativeApplicationEvent(
          state['generation'] as int,
          'application',
          state,
          reset: true,
        ),
      );
    }
    final batch = result['events'] as List<dynamic>;
    for (final event in batch.cast<Map<String, dynamic>>()) {
      final generation = event['generation'] as int;
      if (generation != _generation) continue;
      _events.add(
        NativeApplicationEvent(
          generation,
          event['service'] as String,
          event['change'] as Map<String, dynamic>,
        ),
      );
    }
    if (batch.length == 64) _schedulePoll();
  }

  static final _finalizer = Finalizer<(NativeCore, int)>((resource) {
    resource.$1._appClose(resource.$2);
  });

  static NativeApplication? open({String? storage, String? account}) {
    final core = NativeCore.instance;
    if (core == null) return null;
    try {
      final open = core._appOpen;
      final value = core._appJson({
        'storage': storage,
        'account': account,
      }, open);
      if (value == null) return null;
      return NativeApplication._(
        core,
        value['handle'] as int,
        value['generation'] as int,
      );
    } on ArgumentError {
      return null;
    }
  }

  Map<String, dynamic>? command(
    Map<String, Object?> command, {
    int? generation,
  }) {
    if (_closed || (generation != null && generation != _generation)) {
      return null;
    }
    final call = _core._appCommand;
    final result = _core._appJson({
      'generation': _generation,
      'command': command,
    }, (data, size, output) => call(address, data, size, output));
    if (result?['generation'] case final int generation) {
      if (_generation != generation) {
        _generation = generation;
        jobs._invalidate();
      }
    }
    if (result != null) _schedulePoll();
    return result;
  }

  Map<String, dynamic>? query(Map<String, Object?> query) {
    if (_closed) return null;
    final call = _core._appQuery;
    return _core._appJson(
      query,
      (data, size, output) => call(address, data, size, output),
    );
  }

  void close() {
    if (_closed) return;
    _closed = true;
    jobs._invalidate();
    _unsubscribe();
    unawaited(_events.close());
    _finalizer.detach(this);
    _core._appClose(address);
  }
}

class NativeApplicationEvent {
  const NativeApplicationEvent(
    this.generation,
    this.service,
    this.change, {
    this.reset = false,
  });

  final int generation;
  final String service;
  final Map<String, dynamic> change;
  final bool reset;
}

extension _ApplicationBindings on NativeCore {
  Map<String, dynamic>? _appJson(Object payload, _AppOpenDart call) =>
      using((arena) {
        final bytes = utf8.encode(jsonEncode(payload));
        if (bytes.length > 16 * 1024 * 1024) return null;
        final input = arena<Uint8>(bytes.length);
        input.asTypedList(bytes.length).setAll(0, bytes);
        final output = arena<Size>();
        final pointer = call(input, bytes.length, output);
        return _appResult(pointer, output.value);
      });

  Map<String, dynamic>? _appResult(Pointer<Uint8> pointer, int size) {
    if (pointer == nullptr) return null;
    try {
      final value = jsonDecode(
        utf8.decode(pointer.asTypedList(size)),
      ) as Map<String, dynamic>;
      return value['ok'] == true
          ? value['value'] as Map<String, dynamic>
          : null;
    } finally {
      _destroyBytes(pointer, size);
    }
  }
}

/// Borrow an application-owned SQLite transaction on the calling isolate.
class ApplicationMediaReader {
  ApplicationMediaReader._(this._core, this._app, this._reader);
  final NativeCore _core;
  final int _app, _reader;

  static ApplicationMediaReader? open(
    int app,
    int generation,
    String? database,
    String scope,
    int? stamp,
  ) {
    final core = NativeCore.instance;
    if (core == null) return null;
    try {
      final open = core._library
          .lookupFunction<
            _AppMediaOpen,
            int Function(int, Pointer<Uint8>, int)
          >('auralis_app_media_open');
      return using((arena) {
        final input = utf8.encode(
          jsonEncode({
            'generation': generation,
            'path': database,
            'scope': scope,
            'legacy_stamp': stamp,
          }),
        );
        final bytes = arena<Uint8>(input.length);
        bytes.asTypedList(input.length).setAll(0, input);
        final reader = open(app, bytes, input.length);
        return reader == 0 ? null : ApplicationMediaReader._(core, app, reader);
      });
    } on ArgumentError {
      return null;
    }
  }

  T? readAt<T>(int offset, int limit, T Function(Uint8List) decode) {
    final read = _core._library
        .lookupFunction<
          _AppMediaRead,
          Pointer<Uint8> Function(int, int, int, int, Pointer<Size>)
        >('auralis_app_media_read');
    return using((arena) {
      final length = arena<Size>();
      final result = read(_app, _reader, offset, limit, length);
      if (result == nullptr) return null;
      try {
        return decode(result.asTypedList(length.value));
      } finally {
        _core._destroyBytes(result, length.value);
      }
    });
  }

  void close() =>
      _core._library.lookupFunction<_AppMediaClose, int Function(int, int)>(
        'auralis_app_media_close',
      )(_app, _reader);
}

/// TDLib correlation slots. The Flutter adapter still resolves Dart futures.
class ApplicationTelegramRequests {
  ApplicationTelegramRequests._(this.application, this.transport);

  final NativeApplication application;
  final int transport;

  static ApplicationTelegramRequests? open(NativeApplication? application) {
    if (application == null) return null;
    final transport = application._core._appTdOpen(application.address);
    return transport == 0
        ? null
        : ApplicationTelegramRequests._(application, transport);
  }

  int begin() => application._core._appTdBegin(application.address, transport);
  bool finish(int id) =>
      application._core._appTdFinish(application.address, transport, id) == 1;
  void close() => application._core._appTdClose(application.address, transport);
}
