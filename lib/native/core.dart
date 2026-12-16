import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

part 'library.dart';
part 'catalogue.dart';
part 'spectrum.dart';
part 'application.dart';
part 'application_host.dart';
part 'application_jobs.dart';

typedef _Destroy = Void Function(Pointer<Void>);
typedef _SearchCreate = Pointer<Void> Function(
  Pointer<Uint8>,
  Size,
  Pointer<Uint32>,
  Size,
);
typedef _SearchCreateDart = Pointer<Void> Function(
  Pointer<Uint8>,
  int,
  Pointer<Uint32>,
  int,
);
typedef _SearchFilter = IntPtr Function(
  Pointer<Void>,
  Pointer<Uint8>,
  Size,
  Pointer<Uint32>,
  Size,
);
typedef _SearchFilterDart = int Function(
  Pointer<Void>,
  Pointer<Uint8>,
  int,
  Pointer<Uint32>,
  int,
);
typedef _Read = Pointer<Uint8> Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Int64,
  Pointer<Size>,
);
typedef _ReadDart = Pointer<Uint8> Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  int,
  Pointer<Size>,
);
typedef _Write = Int32 Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Int64,
  Pointer<Uint8>,
  Size,
);
typedef _WriteDart = int Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  int,
  Pointer<Uint8>,
  int,
);
typedef _BytesDestroy = Void Function(Pointer<Uint8>, Size);
typedef _BytesDestroyDart = void Function(Pointer<Uint8>, int);
typedef _TdCreate = Pointer<Void> Function();
typedef _TdSend = Void Function(Pointer<Void>, Pointer<Utf8>);
typedef _TdReceive = Pointer<Utf8> Function(Pointer<Void>, Double);
typedef _TdOpen = Pointer<Void> Function(
  Pointer<NativeFunction<_TdCreate>>,
  Pointer<NativeFunction<_TdSend>>,
  Pointer<NativeFunction<_TdReceive>>,
  Pointer<NativeFunction<_Destroy>>,
);
typedef _TdPoll = Pointer<Utf8> Function(Pointer<Void>, Pointer<Size>);

final class _LyricCue extends Struct {
  @Uint32()
  external int milliseconds;

  @Uint32()
  external int start;

  @Uint32()
  external int end;
}

class NativeCore {
  NativeCore._(this._library);

  static final instance = _load();

  static NativeCore? _load() {
    final program = p.basenameWithoutExtension(Platform.resolvedExecutable);
    final override = switch (program) {
      'dart' ||
      'dartvm' ||
      'flutter_tester' => Platform.environment['AURALIS_CORE_PATH'],
      _ => null,
    };
    final executable = p.dirname(Platform.resolvedExecutable);
    final path =
        override ??
        switch (Platform.operatingSystem) {
          'android' => 'libauralis_core.so',
          'windows' => p.join(executable, 'native', 'auralis_core.dll'),
          'macos' => p.join(
            p.dirname(executable),
            'Frameworks',
            'libauralis_core.dylib',
          ),
          _ => null,
        };
    return path == null ? null : open(path);
  }

  static NativeCore? open(String path) {
    try {
      final library = DynamicLibrary.open(path);
      final abi = library.lookupFunction<Uint32 Function(), int Function()>(
        'auralis_core_abi',
      );
      if (abi() == 1) return NativeCore._(library);
    } on ArgumentError {
      // Standalone Dart and local Flutter builds can use the Dart backend.
    }
    return null;
  }

  final DynamicLibrary _library;
  late final _appOpen = _library.lookupFunction<_AppOpen, _AppOpenDart>(
    'auralis_app_open',
  );
  late final _appClose = _library.lookupFunction<_AppClose, int Function(int)>(
    'auralis_app_close',
  );
  late final _appCommand = _library.lookupFunction<_AppCall, _AppCallDart>(
    'auralis_app_command',
  );
  late final _appQuery = _library.lookupFunction<_AppCall, _AppCallDart>(
    'auralis_app_query',
  );

  late final _appSubscribe = _library.lookupFunction<
    Uint64 Function(Uint64), int Function(int)
  >('auralis_app_subscribe');
  late final _appPoll = _library.lookupFunction<
    Pointer<Uint8> Function(Uint64, Uint64, Size, Pointer<Size>),
    Pointer<Uint8> Function(int, int, int, Pointer<Size>)
  >('auralis_app_poll');
  late final _appUnsubscribe = _library.lookupFunction<
    Int32 Function(Uint64, Uint64), int Function(int, int)
  >('auralis_app_unsubscribe');

  late final _appTdOpen = _library.lookupFunction<Uint64 Function(Uint64), int Function(int)>(
    'auralis_app_td_open',
  );
  late final _appTdBegin = _library.lookupFunction<
    Uint64 Function(Uint64, Uint64), int Function(int, int)
  >('auralis_app_td_begin');
  late final _appTdFinish = _library.lookupFunction<
    Int32 Function(Uint64, Uint64, Uint64), int Function(int, int, int)
  >('auralis_app_td_finish');
  late final _appTdClose = _library.lookupFunction<
    Int32 Function(Uint64, Uint64), int Function(int, int)
  >('auralis_app_td_close');
  late final _createSearch = _library
      .lookupFunction<_SearchCreate, _SearchCreateDart>(
        'auralis_search_create',
      );
  late final _filterSearch = _library
      .lookupFunction<_SearchFilter, _SearchFilterDart>(
        'auralis_search_filter',
      );
  late final _destroySearch = _library
      .lookupFunction<_Destroy, void Function(Pointer<Void>)>(
        'auralis_search_destroy',
      );
  late final _searchFinalizer = NativeFinalizer(
    _library.lookup('auralis_search_destroy'),
  );
  late final _read = _library.lookupFunction<_Read, _ReadDart>(
    'auralis_snapshot_read',
  );
  late final _write = _library.lookupFunction<_Write, _WriteDart>(
    'auralis_snapshot_write',
  );
  late final _destroyBytes = _library
      .lookupFunction<_BytesDestroy, _BytesDestroyDart>(
        'auralis_bytes_destroy',
      );
  late final _scanLrc = _library
      .lookupFunction<
        IntPtr Function(Pointer<Uint16>, Size, Pointer<_LyricCue>, Size),
        int Function(Pointer<Uint16>, int, Pointer<_LyricCue>, int)
      >('auralis_lrc_scan');
  late final _openTd = _library.lookupFunction<_TdOpen, _TdOpen>(
    'auralis_td_create',
  );
  late final _sendTd = _library
      .lookupFunction<_TdSend, void Function(Pointer<Void>, Pointer<Utf8>)>(
        'auralis_td_send',
      );
  late final _pollTd = _library.lookupFunction<_TdPoll, _TdPoll>(
    'auralis_td_poll',
  );
  late final _destroyTd = _library
      .lookupFunction<_Destroy, void Function(Pointer<Void>)>(
        'auralis_td_destroy',
      );
  late final _tdFinalizer = NativeFinalizer(
    _library.lookup('auralis_td_destroy'),
  );

  late final _musicRepositoryPage = _lookupMusicRepositoryPage();
  bool get supportsMusicRepository => _musicRepositoryPage != null;

  late final _queryMusic = _lookupRepositoryQuery('auralis_music_query');
  late final _offlineIndex = _lookupRepositoryQuery('auralis_offline_index');

  bool get supportsMusicQueries => _queryMusic != null;

  Pointer<Uint8> Function(Pointer<Utf8>, Pointer<Uint8>, int, Pointer<Size>)?
  _lookupRepositoryQuery(String symbol) {
    try {
      return _library.lookupFunction<
        Pointer<Uint8> Function(Pointer<Utf8>, Pointer<Uint8>, Size, Pointer<Size>),
        Pointer<Uint8> Function(Pointer<Utf8>, Pointer<Uint8>, int, Pointer<Size>)
      >(symbol);
    } on ArgumentError {
      return null;
    }
  }

  bool get supportsOfflineIndex => _offlineIndex != null;

  Map<String, dynamic>? queryMusic(String path, Map<String, Object?> request) =>
      _repositoryQuery(_queryMusic, path, request);

  Map<String, dynamic>? offlineIndex(String root, Map<String, Object?> request) =>
      _repositoryQuery(_offlineIndex, root, request);

  Map<String, dynamic>? _repositoryQuery(
    Pointer<Uint8> Function(Pointer<Utf8>, Pointer<Uint8>, int, Pointer<Size>)? query,
    String path,
    Map<String, Object?> request,
  ) {
    if (query == null) return null;
    final input = utf8.encode(jsonEncode(request));
    return using((arena) {
      final data = arena<Uint8>(input.length);
      data.asTypedList(input.length).setAll(0, input);
      final length = arena<Size>();
      final bytes = query(
        path.toNativeUtf8(allocator: arena), data, input.length, length,
      );
      if (bytes == nullptr) return null;
      try {
        return jsonDecode(utf8.decode(bytes.asTypedList(length.value)))
            as Map<String, dynamic>;
      } finally {
        _destroyBytes(bytes, length.value);
      }
    });
  }

  NativeMusicReader? openMusicReader(String path, int channel) {
    if (!supportsMusicPublication) return null;
    return using((arena) {
      final handle = _openMusicReader(
        path.toNativeUtf8(allocator: arena), channel,
      );
      return handle == nullptr ? null : NativeMusicReader._(this, handle);
    });
  }

  late final _openMusicReader = _library.lookupFunction<
    Pointer<Void> Function(Pointer<Utf8>, Int64),
    Pointer<Void> Function(Pointer<Utf8>, int)
  >('auralis_music_reader_open');

  late final _nextMusicPage = _library.lookupFunction<
    Pointer<Uint8> Function(Pointer<Void>, Size, Pointer<Size>),
    Pointer<Uint8> Function(Pointer<Void>, int, Pointer<Size>)
  >('auralis_music_reader_next');

  late final _closeMusicReader = _library.lookup<NativeFunction<_Destroy>>(
    'auralis_music_reader_close',
  );
  late final _musicReaderFinalizer = NativeFinalizer(_closeMusicReader);

  String? legacyMusicFingerprint(String database) {
    if (!supportsMusicPublication) return null;
    final read = _legacyMusicFingerprint;
    return using((arena) {
      final length = arena<Size>();
      final bytes = read(database.toNativeUtf8(allocator: arena), length);
      if (bytes == nullptr) return null;
      try {
        return jsonDecode(utf8.decode(bytes.asTypedList(length.value))) as String;
      } finally {
        _destroyBytes(bytes, length.value);
      }
    });
  }

  late final _legacyMusicFingerprint = _library.lookupFunction<
      Pointer<Uint8> Function(Pointer<Utf8>, Pointer<Size>),
      Pointer<Uint8> Function(Pointer<Utf8>, Pointer<Size>)
    >('auralis_legacy_music_fingerprint');

  bool get supportsMusicPublication => _scanProtocol >= 2;
  bool get supportsVideoScan => _scanProtocol >= 3;
  bool get supportsIncrementalMusicRepair => _scanProtocol >= 4;
  bool get supportsIncrementalVideoRepair => _scanProtocol >= 5;

  late final int _scanProtocol = _readScanProtocol();

  int _readScanProtocol() {
    try {
      return _library.lookupFunction<Uint32 Function(), int Function()>(
        'auralis_music_scan_protocol',
      )();
    } on ArgumentError {
      return 0;
    }
  }

  Pointer<Uint8> Function(Pointer<Utf8>, int, int, int, int, Pointer<Size>)?
  _lookupMusicRepositoryPage() {
    try {
      return _library.lookupFunction<
        Pointer<Uint8> Function(Pointer<Utf8>, Int64, Int64, Int64, Size, Pointer<Size>),
        Pointer<Uint8> Function(Pointer<Utf8>, int, int, int, int, Pointer<Size>)
      >('auralis_music_repository_page');
    } on ArgumentError {
      return null;
    }
  }

  Map<String, dynamic>? musicRepositoryPage(
    String path,
    int chat,
    int revision,
    int after,
    int limit,
  ) {
    final read = _musicRepositoryPage;
    if (read == null) return null;
    return using((arena) {
      final size = arena<Size>();
      final bytes = read(path.toNativeUtf8(allocator: arena), chat, revision, after, limit, size);
      if (bytes == nullptr) return null;
      try {
        return jsonDecode(utf8.decode(bytes.asTypedList(size.value))) as Map<String, dynamic>;
      } finally {
        _destroyBytes(bytes, size.value);
      }
    });
  }

  late final _parseRange = _lookupRange();

  int Function(Pointer<Uint8>, int, int, Pointer<Int64>)? _lookupRange() {
    try {
      return _library.lookupFunction<
        Int32 Function(Pointer<Uint8>, Size, Int64, Pointer<Int64>),
        int Function(Pointer<Uint8>, int, int, Pointer<Int64>)
      >('auralis_parse_range');
    } on ArgumentError {
      return null;
    }
  }

  (int, int)? parseRange(String header, int size) {
    final parse = _parseRange;
    if (parse == null || header.length > 8192) return null;
    final bytes = utf8.encode(header);
    return using((arena) {
      final bounds = arena<Int64>(2);
      if (parse(_wireBytes(arena, bytes), bytes.length, size, bounds) != 1) {
        return null;
      }
      return (bounds[0], bounds[1]);
    });
  }

  /// The input is already normalized by Dart to preserve existing search rules.
  NativeSearchIndex? searchIndex(int length, Iterable<String> rows) {
    if (length == 0 || length > 250000) return null;
    final bytes = BytesBuilder(copy: false);
    final ends = Uint32List(length);
    var row = 0;
    for (final text in rows) {
      if (row == length || _hasLoneSurrogate.hasMatch(text)) return null;
      bytes.add(utf8.encode(text));
      if (bytes.length > 32 * 1024 * 1024) return null;
      ends[row++] = bytes.length;
    }
    if (row != length) return null;
    return using((arena) {
      final buffer = bytes.takeBytes();
      final text = arena<Uint8>(buffer.length);
      text.asTypedList(buffer.length).setAll(0, buffer);
      final offsets = arena<Uint32>(length);
      offsets.asTypedList(length).setAll(0, ends);
      final handle = _createSearch(text, buffer.length, offsets, length);
      return handle == nullptr
          ? null
          : NativeSearchIndex._(this, handle, length, buffer.length);
    });
  }

  static final _hasLoneSurrogate = RegExp(r'[\uD800-\uDFFF]', unicode: true);

  // Decode in the calling worker before releasing Rust's bytes.
  T? readSnapshot<T>(
    String path,
    String key,
    int legacyStamp,
    T? Function(Uint8List) decode,
  ) => using((arena) {
    final length = arena<Size>();
    final data = _read(
      path.toNativeUtf8(allocator: arena),
      key.toNativeUtf8(allocator: arena),
      legacyStamp,
      length,
    );
    if (data == nullptr) return null;
    final size = length.value;
    try {
      return decode(data.asTypedList(size));
    } finally {
      _destroyBytes(data, size);
    }
  });

  bool writeSnapshot(
    String path,
    String key,
    int legacyStamp,
    Uint8List bytes,
  ) => using((arena) {
    final data = arena<Uint8>(bytes.length);
    data.asTypedList(bytes.length).setAll(0, bytes);
    return _write(
          path.toNativeUtf8(allocator: arena),
          key.toNativeUtf8(allocator: arena),
          legacyStamp,
          data,
          bytes.length,
        ) ==
        1;
  });

  List<T>? scanLrc<T>(
    String text,
    T Function(int milliseconds, String line) cue,
  ) {
    if (text.length > 256 * 1024) return null;
    const capacity = 2000;
    return using((arena) {
      final input = arena<Uint16>(text.length);
      final units = input.asTypedList(text.length);
      for (var i = 0; i < units.length; i++) {
        units[i] = text.codeUnitAt(i);
      }
      final output = arena<_LyricCue>(capacity);
      final count = _scanLrc(input, units.length, output, capacity);
      if (count < 0) return null;
      final spans = output.cast<Uint32>().asTypedList(count * 3);
      return [
        for (var i = 0; i < spans.length; i += 3)
          cue(spans[i], text.substring(spans[i + 1], spans[i + 2])),
      ];
    });
  }

  late final _lyricTiming = _lookupLyricTiming();

  Pointer<Uint8> Function(Pointer<Uint16>, int, int, Pointer<Size>)?
  _lookupLyricTiming() {
    try {
      return _library.lookupFunction<
        Pointer<Uint8> Function(Pointer<Uint16>, Size, Int32, Pointer<Size>),
        Pointer<Uint8> Function(Pointer<Uint16>, int, int, Pointer<Size>)
      >('auralis_lyric_timing');
    } on ArgumentError {
      return null;
    }
  }

  T? readLyricTiming<T>(
    String text, {
    required bool qrc,
    required T Function(ByteData) decode,
  }) {
    final timing = _lyricTiming;
    if (timing == null || text.isEmpty || text.length > 256 * 1024) return null;
    return using((arena) {
      final input = arena<Uint16>(text.length);
      final units = input.asTypedList(text.length);
      for (var i = 0; i < units.length; i++) {
        units[i] = text.codeUnitAt(i);
      }
      final length = arena<Size>();
      final result = timing(input, units.length, qrc ? 1 : 0, length);
      if (result == nullptr) return null;
      try {
        return decode(ByteData.sublistView(result.asTypedList(length.value)));
      } finally {
        _destroyBytes(result, length.value);
      }
    });
  }

  late final _openTdLibrary = _lookupTdLibrary();

  Pointer<Void> Function(Pointer<Utf8>)? _lookupTdLibrary() {
    try {
      return _library.lookupFunction<
        Pointer<Void> Function(Pointer<Utf8>),
        Pointer<Void> Function(Pointer<Utf8>)
      >('auralis_td_open_library');
    } on ArgumentError {
      return null;
    }
  }

  bool get ownsTdLibrary => _openTdLibrary != null;

  NativeTdClient? openTdLibrary(String path) {
    final open = _openTdLibrary;
    if (open == null || path.contains('\u0000')) return null;
    return using((arena) {
      final handle = open(path.toNativeUtf8(allocator: arena));
      return handle == nullptr ? null : NativeTdClient._(this, handle, null);
    });
  }

  NativeTdClient? openTd(DynamicLibrary td) {
    try {
      final handle = _openTd(
        td.lookup('td_json_client_create'),
        td.lookup('td_json_client_send'),
        td.lookup('td_json_client_receive'),
        td.lookup('td_json_client_destroy'),
      );
      return handle == nullptr ? null : NativeTdClient._(this, handle, td);
    } on ArgumentError {
      return null;
    }
  }
}

class NativeMusicReader implements Finalizable {
  NativeMusicReader._(this._core, this._handle) {
    _core._musicReaderFinalizer.attach(this, _handle, detach: this);
  }

  final NativeCore _core;
  Pointer<Void> _handle;

  Map<String, dynamic>? next(int limit) {
    if (_handle == nullptr) return null;
    return using((arena) {
      final length = arena<Size>();
      final bytes = _core._nextMusicPage(_handle, limit, length);
      if (bytes == nullptr) return null;
      try {
        return jsonDecode(utf8.decode(bytes.asTypedList(length.value)))
            as Map<String, dynamic>;
      } finally {
        _core._destroyBytes(bytes, length.value);
      }
    });
  }

  void close() {
    if (_handle == nullptr) return;
    _core._musicReaderFinalizer.detach(this);
    _core._closeMusicReader.asFunction<void Function(Pointer<Void>)>()(_handle);
    _handle = nullptr;
  }
}

class NativeSearchIndex implements Finalizable {
  NativeSearchIndex._(this._core, this._handle, this.length, int bytes) {
    _core._searchFinalizer.attach(
      this,
      _handle,
      detach: this,
      externalSize: bytes + length * sizeOf<Uint32>(),
    );
  }

  final NativeCore _core;
  Pointer<Void> _handle;
  final int length;

  /// The view is valid only during [consume].
  T? withMatches<T>(String query, T Function(Uint32List) consume) {
    if (_handle == nullptr || NativeCore._hasLoneSurrogate.hasMatch(query)) {
      return null;
    }
    return using((arena) {
      final bytes = utf8.encode(query);
      final input = arena<Uint8>(bytes.length);
      input.asTypedList(bytes.length).setAll(0, bytes);
      final result = arena<Uint32>(length);
      final count = _core._filterSearch(
        _handle,
        input,
        bytes.length,
        result,
        length,
      );
      return count < 0 ? null : consume(result.asTypedList(count));
    });
  }

  void close() {
    if (_handle == nullptr) return;
    _core._searchFinalizer.detach(this);
    _core._destroySearch(_handle);
    _handle = nullptr;
  }
}

class NativeTdClient implements Finalizable {
  NativeTdClient._(this._core, this._handle, this.library) {
    _core._tdFinalizer.attach(this, _handle, detach: this);
  }

  final NativeCore _core;
  // Keep the TDLib module available for the Rust handle and its finalizer.
  final DynamicLibrary? library;
  Pointer<Void> _handle;
  late final _pollMedia = _findMediaPoll();
  bool get supportsMediaFrames => _pollMedia != null;

  Pointer<Utf8> Function(Pointer<Void>, Pointer<Size>)? _findMediaPoll() {
    try {
      return _core._library.lookupFunction<_TdPoll, _TdPoll>(
        'auralis_td_poll_media',
      );
    } on ArgumentError {
      return null;
    }
  }

  late final _request = _findRequest();
  late final _cancelRequest = _findCancel();
  bool get managesRequests =>
      supportsMediaFrames && _request != null && _cancelRequest != null;

  int Function(Pointer<Void>, Pointer<Uint8>, int, int)? _findRequest() {
    try {
      return _core._library.lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Uint32),
        int Function(Pointer<Void>, Pointer<Uint8>, int, int)
      >('auralis_td_request');
    } on ArgumentError {
      return null;
    }
  }

  int Function(Pointer<Void>, Pointer<Utf8>)? _findCancel() {
    try {
      return _core._library.lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Utf8>),
        int Function(Pointer<Void>, Pointer<Utf8>)
      >('auralis_td_cancel_request');
    } on ArgumentError {
      return null;
    }
  }

  bool submit(String json, int milliseconds) {
    if (_handle == nullptr || !managesRequests) return false;
    final bytes = utf8.encode(json);
    return using((arena) {
      final data = arena<Uint8>(bytes.length);
      data.asTypedList(bytes.length).setAll(0, bytes);
      return _request!(_handle, data, bytes.length, milliseconds) == 1;
    });
  }

  late final _authorize = _findAuthorization();

  bool get managesAuthorization => managesRequests && _authorize != null;

  int Function(Pointer<Void>, Pointer<Uint8>, int, int)? _findAuthorization() {
    try {
      return _core._library.lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Uint32),
        int Function(Pointer<Void>, Pointer<Uint8>, int, int)
      >('auralis_td_auth_command');
    } on ArgumentError {
      return null;
    }
  }

  int authorize(String json, int milliseconds) {
    if (_handle == nullptr || !managesAuthorization) return -2;
    final bytes = utf8.encode(json);
    return using((arena) {
      final data = arena<Uint8>(bytes.length);
      final input = data.asTypedList(bytes.length)..setAll(0, bytes);
      try {
        return _authorize!(_handle, data, bytes.length, milliseconds);
      } finally {
        input.fillRange(0, input.length, 0);
      }
    });
  }

  late final _attachMusic = _lookupAttachRepository('auralis_td_attach_music_repository');
  late final _attachVideo = _lookupAttachRepository('auralis_td_attach_video_repository');

  int Function(Pointer<Void>, Pointer<Utf8>)? _lookupAttachRepository(String symbol) {
    try {
      return _core._library.lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Utf8>),
        int Function(Pointer<Void>, Pointer<Utf8>)
      >(symbol);
    } on ArgumentError {
      return null;
    }
  }

  bool attachMusic(String path) {
    if (_handle == nullptr) return false;
    return using((arena) =>
        _attachMusic?.call(_handle, path.toNativeUtf8(allocator: arena)) == 1);
  }

  bool attachVideo(String path) {
    if (_handle == nullptr) return false;
    return using((arena) =>
        _attachVideo?.call(_handle, path.toNativeUtf8(allocator: arena)) == 1);
  }

  late final _musicScan = _findMusicScan();

  bool get managesMusicScan => managesRequests && _musicScan != null;

  int Function(Pointer<Void>, Pointer<Uint8>, int, int)? _findMusicScan() {
    try {
      return _core._library.lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Uint32),
        int Function(Pointer<Void>, Pointer<Uint8>, int, int)
      >('auralis_td_music_scan');
    } on ArgumentError {
      return null;
    }
  }

  int musicScan(String json, int milliseconds) {
    if (_handle == nullptr || !managesMusicScan) return -2;
    final bytes = utf8.encode(json);
    return using((arena) {
      final data = arena<Uint8>(bytes.length);
      data.asTypedList(bytes.length).setAll(0, bytes);
      return _musicScan!(_handle, data, bytes.length, milliseconds);
    });
  }

  void cancelRequest([String? key]) {
    if (_handle == nullptr) return;
    using((arena) {
      _cancelRequest?.call(_handle, key?.toNativeUtf8(allocator: arena) ?? nullptr);
    });
  }

  void send(String json) {
    if (_handle == nullptr) return;
    using(
      (arena) => _core._sendTd(_handle, json.toNativeUtf8(allocator: arena)),
    );
  }

  List<dynamic> poll() {
    if (_handle == nullptr) return const [];
    return using((arena) {
      final length = arena<Size>();
      final data = _core._pollTd(_handle, length);
      return data == nullptr
          ? const []
          : jsonDecode(data.toDartString(length: length.value))
                as List<dynamic>;
    });
  }

  Iterable<Object> pollMedia() sync* {
    final pollMedia = _pollMedia;
    if (pollMedia == null) {
      yield* poll().cast<Object>();
      return;
    }
    if (_handle == nullptr) return;
    final bytes = using((arena) {
      final length = arena<Size>();
      final pointer = pollMedia(_handle, length);
      return pointer == nullptr
          ? null
          : pointer.cast<Uint8>().asTypedList(length.value);
    });
    if (bytes == null) return;
    final words = ByteData.sublistView(bytes);
    var offset = 0;
    while (offset < bytes.length) {
      final headerLength = words.getUint32(offset, Endian.little);
      final payloadLength = words.getUint32(offset + 4, Endian.little);
      offset += 8;
      final header = utf8.decode(
        Uint8List.sublistView(bytes, offset, offset + headerLength),
      );
      offset += headerLength;
      if (payloadLength == 0xffffffff) {
        yield jsonDecode(header) as Object;
      } else {
        yield (
          header,
          TransferableTypedData.fromList([
            Uint8List.sublistView(bytes, offset, offset + payloadLength),
          ]),
        );
        offset += payloadLength;
      }
    }
  }

  void close() {
    if (_handle == nullptr) return;
    _core._tdFinalizer.detach(this);
    _core._destroyTd(_handle);
    _handle = nullptr;
  }
}
