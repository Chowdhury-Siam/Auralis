import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:io';

import 'package:ffi/ffi.dart';

import '../native/core.dart';

typedef Json = Map<String, dynamic>;
typedef TdRequest = Future<Json> Function(Json request);

class TdException implements Exception {
  TdException(this.code, this.message);
  final int code;
  final String message;
  @override
  String toString() => 'Telegram ($code): $message';
}

/// One receiver isolate owns the native client and preserves update ordering.
class TdTransport {
  TdTransport({this._useRust = true, this.application});

  final NativeApplication? application;
  ApplicationTelegramRequests? _requests;
  StreamSubscription<NativeApplicationEvent>? _accountEvents;
  bool _stale = false;

  final bool _useRust;
  bool _usingRust = false;
  bool _managed = false;
  bool _authorizes = false;
  bool get usesNativeAuthorization => _authorizes;
  bool _scansMusic = false;
  bool get usesNativeMusicScan => _scansMusic;
  bool get usesNativeMusicPublication =>
      _scansMusic && NativeCore.instance?.supportsMusicPublication == true;
  bool get usesNativeVideoScan =>
      _scansMusic && NativeCore.instance?.supportsVideoScan == true;
  bool get usesNativeVideoRepair =>
      usesNativeVideoScan &&
      NativeCore.instance?.supportsIncrementalVideoRepair == true;
  bool get usesRust => _usingRust;
  bool get schedulesReconnectRepairs => _schedulesReconnectRepairs;
  bool get hasNativeChatState => _hasNativeChatState;
  bool _schedulesReconnectRepairs = false;
  bool _hasNativeChatState = false;

  Future<void> watchMedia(
    Iterable<(int, String)> channels, {
    bool video = false,
    bool catchUp = false,
  }) async {
    if (!schedulesReconnectRepairs) return;
    await _request({
      'op': 'watch',
      'video': video,
      'catch_up': catchUp,
      'channels': [for (final (id, title) in channels) [id, title]],
    }, musicScan: true);
  }
  Future<void> repairWatchedMedia(int? chatId) async {
    if (!schedulesReconnectRepairs) return;
    await _request({
      'op': 'repair_watched',
      'chat_id': ?chatId,
    }, musicScan: true);
  }

  final _updates = StreamController<Json>.broadcast();
  final _pending = <String, Completer<Json>>{};
  final _closed = Completer<void>();
  ReceivePort? _receive;
  SendPort? _send;
  Isolate? _isolate;
  int _sequence = 0;
  bool _closing = false;
  Stream<Json> get updates => _updates.stream;

  Future<void> start(String libraryPath) async {
    _requests = ApplicationTelegramRequests.open(application);
    final owner = application;
    final generation = owner?.generation;
    _accountEvents = owner?.events.listen((event) {
      if (event.generation == generation || _stale) return;
      _stale = true;
      if (_managed) _send?.send(false);
      _failPending(StateError('The Telegram session changed.'));
    });
    final ready = Completer<void>();
    _receive = ReceivePort();
    _receive!.listen((dynamic event) {
      if (event == null) {
        if (!_closed.isCompleted) {
          final error = StateError('The Telegram client stopped.');
          if (!ready.isCompleted) ready.completeError(error);
          _failPending(error);
        }
        _send = null;
      } else if (event case (
        final SendPort port,
        final bool native,
        final bool managed,
        final bool authorizes,
        final bool scansMusic,
      )) {
        _send = port;
        _usingRust = native;
        _managed = managed;
        _authorizes = authorizes;
        _scansMusic = scansMusic;
        final capabilities = application?.query({'op': 'telegram_session'});
        _schedulesReconnectRepairs = scansMusic && capabilities?['reconnect_repair'] == true;
        _hasNativeChatState = scansMusic && capabilities?['chat_state'] == true;
        ready.complete();
      } else if (event case (final SendPort port, final bool native)) {
        _send = port;
        _usingRust = native;
        ready.complete();
      } else if (event case (
        final String key,
        final TransferableTypedData part,
      )) {
        _takePending(key)?.complete({
          '@type': 'filePart',
          'data': part.materialize().asUint8List(),
        });
      } else if (event is Map) {
        final json = Map<String, dynamic>.from(event);
        if (json.containsKey('bridgeError')) {
          final error = StateError(
            'TDLib could not load. Reinstall the complete Auralis package for your device.',
          );
          if (!ready.isCompleted) ready.completeError(error);
          _failPending(error);
          return;
        }
        final extra = json['@extra'];
        final pending = _takePending(extra);
        if (pending != null) {
          if (json['@type'] == 'auralisRequestTimeout') {
            pending.completeError(
              TimeoutException('Telegram request timed out'),
            );
          } else if (json['@type'] == 'error') {
            pending.completeError(
              TdException(json['code'] as int, json['message'] as String),
            );
          } else {
            pending.complete(json);
          }
        }
        final closed =
            json['@type'] == 'updateAuthorizationState' &&
            json['authorization_state']?['@type'] == 'authorizationStateClosed';
        if ((closed || (!_stale && owner?.generation == generation)) &&
            !_updates.isClosed &&
            json['@type'] != 'auralisRequestTimeout' &&
            json['@type'] != 'auralisMusicScanPage') {
          _updates.add(json);
        }
        if (closed && !_closed.isCompleted) _closed.complete();
      }
    });
    try {
      _isolate = await Isolate.spawn(_tdWorker, [
        libraryPath,
        _receive!.sendPort,
        _useRust,
      ], onExit: _receive!.sendPort);
      await ready.future.timeout(const Duration(seconds: 10));
    } catch (_) {
      _isolate?.kill(priority: Isolate.immediate);
      _receive?.close();
      await _accountEvents?.cancel();
      _requests?.close();
      _requests = null;
      rethrow;
    }
  }

  Future<Json> request(
    Json value, {
    Duration timeout = const Duration(seconds: 30),
  }) => _request(value, timeout: timeout);

  Future<Json> requestMediaPart(Json value) =>
      _usingRust ? _request(value, media: true) : request(value);

  Future<Json> authorize(Json command) {
    if (!usesNativeAuthorization) {
      throw StateError('Native Telegram authorization is unavailable.');
    }
    return _request(command, authorization: true);
  }

  Future<Json> authorizationStatus({
    Duration timeout = const Duration(seconds: 30),
  }) {
    if (usesNativeAuthorization &&
        application?.query({'op': 'telegram_session'})?['typed_lifecycle'] == true) {
      return _request({'op': 'status'}, timeout: timeout, authorization: true);
    }
    return request({'@type': 'getAuthorizationState'}, timeout: timeout);
  }

  void attachMusicRepository(String path) {
    if (_usingRust && !_closing && !_stale) {
      _send?.send((path, 'attach_music_repository'));
    }
  }

  void attachVideoRepository(String path) {
    if (usesNativeVideoScan && !_closing && !_stale) {
      _send?.send((path, 'attach_video_repository'));
    }
  }

  Stream<List<Object?>> scanMusic(
    int chatId,
    String title, {
    required Future<Json> Function(Future<Json> Function()) run,
    String? repository,
    bool publishOnly = false,
    bool restart = false,
    bool video = false,
  }) {
    final incremental = restart && publishOnly &&
        (video
            ? usesNativeVideoRepair
            : NativeCore.instance?.supportsIncrementalMusicRepair == true);
    final request = <String, Object?>{
      'op': 'start',
      'chat_id': chatId,
      'title': title,
      'repository': ?repository,
      if (publishOnly) 'publish_only': true,
      if (restart) 'restart': true,
      if (incremental) 'incremental': true,
      if (video) 'video': true,
    };
    if (incremental && repository != null &&
        application?.query({'op': 'telegram_session'})?['managed_repair'] == true) {
      return _repairLibrary({
        'op': 'repair',
        'chat_id': chatId,
        'title': title,
        'repository': repository,
        if (video) 'video': true,
      }, request, run);
    }
    return _scanLibrary(request, run);
  }

  Stream<List<Object?>> _repairLibrary(
    Json command,
    Json fallback,
    Future<Json> Function(Future<Json> Function()) run,
  ) async* {
    try {
      final result = await _request(
        command,
        musicScan: true,
        timeout: const Duration(hours: 1),
      );
      yield result['tracks'] as List<Object?>;
    } on TdException catch (error) {
      if (error.code != 429) rethrow;
      // A second view can request a repair while both native slots are busy.
      // The existing coordinator still queues an ordinary scan when needed.
      yield* _scanLibrary(fallback, run);
    }
  }

  Stream<List<Object?>> discoverChats(
    Json list, {
    required bool collect,
    required Iterable<int> known,
    required Future<Json> Function(Future<Json> Function()) run,
  }) => _scanLibrary({
    'op': 'discover',
    'list': list,
    'collect': collect,
    'known': known.take(2048).toList(growable: false),
  }, run);

  Stream<List<Object?>> _scanLibrary(
    Map<String, Object?> command,
    Future<Json> Function(Future<Json> Function()) run,
  ) async* {
    String? scan;
    try {
      while (true) {
        final page = await run(() => _request(command, musicScan: true));
        scan = page['scan'] as String;
        if (!_stale && !_updates.isClosed) {
          if (page['changes'] case final Json changes) _updates.add(changes);
        }
        yield page['tracks'] as List<Object?>;
        if (page['done'] == true) return;
        command = {'op': 'next', 'scan': scan};
      }
    } finally {
      if (scan != null) _send?.send((scan, 'cancel_music_scan'));
    }
  }

  Future<Json> _request(
    Json value, {
    Duration timeout = const Duration(seconds: 30),
    bool media = false,
    bool authorization = false,
    bool musicScan = false,
  }) async {
    if (_send == null || _closing || _stale) {
      throw StateError('Telegram is disconnected');
    }
    final requests = _requests;
    final id = requests?.begin() ?? ++_sequence;
    if (id == 0) throw StateError('Too many pending Telegram requests');
    final key = '${media ? 'auralis-media:' : ''}$id';
    final pending = Completer<Json>();
    _pending[key] = pending;
    final payload = {...value, '@extra': key};
    // The isolate's native poll normally delivers the deadline. Keep a host
    // watchdog for a stopped isolate or a caller's exceptional timeout value.
    final managed = _managed;
    final milliseconds = timeout.inMilliseconds.clamp(1, 3600000);
    _send!.send(
      authorization
          ? (payload, milliseconds, true)
          : musicScan
          ? (payload, milliseconds, 'music_scan')
          : managed
          ? (payload, milliseconds)
          : payload,
    );
    try {
      return await pending.future.timeout(
        managed ? timeout + const Duration(seconds: 1) : timeout,
      );
    } finally {
      if (_pending.remove(key) != null) {
        requests?.finish(id);
        if (managed) _send?.send(key);
      }
    }
  }

  Completer<Json>? _takePending(Object? extra) {
    if (extra is! String) return null;
    final pending = _pending[extra];
    if (pending == null) return null;
    final requests = _requests;
    if (requests != null) {
      final id = int.tryParse(extra.substring(extra.lastIndexOf(':') + 1));
      if (id == null || !requests.finish(id)) {
        _pending
            .remove(extra)
            ?.completeError(StateError('The Telegram session changed.'));
        return null;
      }
    }
    return _pending.remove(extra);
  }

  void _failPending(Object error) {
    for (final key in _pending.keys.toList()) {
      (_takePending(key) ?? _pending.remove(key))?.completeError(error);
    }
  }

  Future<void> close() async {
    if (_closing) return;
    _closing = true;
    _send?.send({'@type': 'close'});
    try {
      if (_send != null) {
        await _closed.future.timeout(const Duration(seconds: 8));
      }
    } finally {
      _failPending(StateError('Telegram was closed'));
      await _accountEvents?.cancel();
      _requests?.close();
      _requests = null;
      _isolate?.kill(priority: Isolate.immediate);
      _receive?.close();
      _send = null;
      await _updates.close();
    }
  }
}

void _tdWorker(List<dynamic> arguments) {
  final output = arguments[1] as SendPort;
  try {
    final path = arguments[0] as String;
    final core = arguments[2] == true ? NativeCore.instance : null;
    if (core != null && core.ownsTdLibrary) {
      final client = core.openTdLibrary(path);
      if (client == null) throw StateError('TDLib could not initialize.');
      _rustTdWorker(client, output);
      return;
    }
    final library = _loadLibrary(path);
    _silenceTdLog(library);
    final native = core?.openTd(library);
    if (native case final client?) {
      _rustTdWorker(client, output);
      return;
    }
    final create = library.lookupFunction<Int32 Function(), int Function()>(
      'td_create_client_id',
    );
    final send = library
        .lookupFunction<
          Void Function(Int32, Pointer<Utf8>),
          void Function(int, Pointer<Utf8>)
        >('td_send');
    final receive = library
        .lookupFunction<
          Pointer<Utf8> Function(Double),
          Pointer<Utf8> Function(double)
        >('td_receive');
    final client = create();
    final input = ReceivePort();
    output.send((input.sendPort, false));
    input.listen((dynamic event) {
      final pointer = jsonEncode(event).toNativeUtf8();
      try {
        send(client, pointer);
      } finally {
        calloc.free(pointer);
      }
    });
    Timer? timer;
    timer = Timer.periodic(const Duration(milliseconds: 20), (_) {
      // Nonblocking receive, bounded batch; no native waits on Flutter's UI isolate.
      for (var i = 0; i < 64; i++) {
        final pointer = receive(0);
        if (pointer == nullptr) break;
        final event = jsonDecode(pointer.toDartString()) as Json;
        if (event['@client_id'] != client) continue;
        output.send(event);
        if (event['@type'] == 'updateAuthorizationState' &&
            event['authorization_state']?['@type'] ==
                'authorizationStateClosed') {
          timer?.cancel();
          input.close();
          break;
        }
      }
    });
  } catch (_) {
    // Never forward native errors that could embed request payloads or secrets.
    output.send({'bridgeError': true});
  }
}

void _rustTdWorker(NativeTdClient client, SendPort output) {
  final input = ReceivePort();
  output.send((
    input.sendPort,
    true,
    client.managesRequests,
    client.managesAuthorization,
    client.managesMusicScan,
  ));
  late final Timer periodic;
  Timer? earlyMediaPoll;

  void stop() {
    earlyMediaPoll?.cancel();
    periodic.cancel();
    input.close();
    client.close();
  }

  void poll() {
    try {
      for (final message in client.pollMedia()) {
        if (message is! Json) {
          output.send(message);
          continue;
        }
        final event = message;
        if (event['@type'] == 'updateAuthorizationState' &&
            event['authorization_state']?['@type'] ==
                'authorizationStateClosed') {
          stop();
          output.send(event);
          return;
        }
        output.send(event);
      }
    } catch (_) {
      stop();
      output.send({'bridgeError': true});
    }
  }

  input.listen((incoming) {
    if (incoming == false) {
      client.cancelRequest();
      return;
    }
    if (incoming is String) {
      client.cancelRequest(incoming);
      return;
    }
    if (incoming case (final String path, 'attach_music_repository')) {
      if (!client.attachMusic(path) && NativeCore.instance?.supportsMusicPublication == true) {
        output.send({'@type': 'auralisMusicSyncError'});
      }
      return;
    }
    if (incoming case (final String path, 'attach_video_repository')) {
      if (!client.attachVideo(path)) {
        output.send({'@type': 'auralisVideoSyncError'});
      }
      return;
    }
    if (incoming case (final String scan, 'cancel_music_scan')) {
      client.musicScan(jsonEncode({'op': 'cancel', 'scan': scan}), 0);
      return;
    }
    if (incoming case (final Json command, final int timeout, 'music_scan')) {
      final result = client.musicScan(jsonEncode(command), timeout);
      if (result != 1) {
        output.send({
          '@type': 'error',
          '@extra': command['@extra'],
          'code': result == -3 ? 507 : (result == 0 ? 429 : 400),
          'message': 'Telegram could not continue the Music scan.',
        });
      }
      return;
    }
    if (incoming case (final Json command, final int timeout, true)) {
      final result = client.authorize(jsonEncode(command), timeout);
      if (result != 1) {
        output.send({
          '@type': 'error',
          '@extra': command['@extra'],
          'code': result == 0 ? 429 : 400,
          'message': switch (result) {
            -1 => 'Check the value entered for this Telegram sign-in step.',
            -2 => 'Telegram sign-in has moved to a different step.',
            _ => 'Telegram request queue is full.',
          },
        });
      }
      return;
    }
    final event = incoming is (Json, int) ? incoming.$1 : incoming;
    if (incoming case (final Json request, final int timeout)) {
      if (!client.submit(jsonEncode(request), timeout)) {
        output.send({
          '@type': 'error',
          '@extra': request['@extra'],
          'code': 429,
          'message':
              'Telegram request queue is full or the request is unsupported.',
        });
        return;
      }
    } else {
      if (event is Json && event['@type'] == 'close') client.cancelRequest();
      client.send(jsonEncode(event));
    }
    if (event is Json &&
        event['@type'] == 'readFilePart' &&
        event['@extra'] is String &&
        (event['@extra'] as String).startsWith('auralis-media:') &&
        client.supportsMediaFrames) {
      // TDLib can satisfy a cached read before the normal receive tick. A
      // single extra nonblocking poll per batch avoids continuous polling.
      earlyMediaPoll ??= Timer(const Duration(milliseconds: 2), () {
        earlyMediaPoll = null;
        poll();
      });
    }
  });
  periodic = Timer.periodic(const Duration(milliseconds: 20), (_) => poll());
}

void _silenceTdLog(DynamicLibrary library) {
  final execute = library
      .lookupFunction<
        Pointer<Utf8> Function(Pointer<Utf8>),
        Pointer<Utf8> Function(Pointer<Utf8>)
      >('td_execute');
  using((arena) {
    execute(
      jsonEncode({'@type': 'setLogVerbosityLevel', 'new_verbosity_level': 0})
          .toNativeUtf8(allocator: arena),
    );
  });
}

DynamicLibrary _loadLibrary(String path) {
  if (!Platform.isWindows) return DynamicLibrary.open(path);
  path = File(path).absolute.path.replaceAll('/', r'\');
  final kernel = DynamicLibrary.open('kernel32.dll');
  final load = kernel
      .lookupFunction<
        Pointer<Void> Function(Pointer<Utf16>, Pointer<Void>, Uint32),
        Pointer<Void> Function(Pointer<Utf16>, Pointer<Void>, int)
      >('LoadLibraryExW');
  final free = kernel
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('FreeLibrary');
  final name = File(path).absolute.path.toNativeUtf16();
  Pointer<Void> handle = nullptr;
  try {
    // Resolve dependencies from this DLL's directory and trusted system folders.
    handle = load(name, nullptr, 0x00000100 | 0x00001000);
    if (handle == nullptr) throw StateError('TDLib dependency missing');
    return DynamicLibrary.open(path);
  } finally {
    calloc.free(name);
    if (handle != nullptr) free(handle);
  }
}
