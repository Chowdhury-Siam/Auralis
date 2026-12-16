part of 'core.dart';

typedef _LibraryApply = Int32 Function(Pointer<Void>, Pointer<Uint8>, Size);
typedef _LibraryApplyDart = int Function(Pointer<Void>, Pointer<Uint8>, int);
typedef _LibrarySelect = IntPtr Function(
  Pointer<Void>,
  Pointer<Uint8>,
  Size,
  Pointer<Uint32>,
  Size,
);
typedef _LibrarySelectDart = int Function(
  Pointer<Void>,
  Pointer<Uint8>,
  int,
  Pointer<Uint32>,
  int,
);
typedef _NativeJson = Pointer<Uint8> Function(
  Pointer<Uint8>,
  Size,
  Pointer<Size>,
);
typedef _NativeJsonDart = Pointer<Uint8> Function(
  Pointer<Uint8>,
  int,
  Pointer<Size>,
);

Pointer<Uint8> _wireBytes(Arena arena, List<int> bytes) {
  final input = arena<Uint8>(bytes.length);
  input.asTypedList(bytes.length).setAll(0, bytes);
  return input;
}

extension NativeLibraryBindings on NativeCore {
  NativeLibraryIndex? openLibrary() {
    try {
      final bind = _library;
      final create = bind.lookupFunction<_TdCreate, _TdCreate>(
        'auralis_library_create',
      );
      final apply = bind.lookupFunction<_LibraryApply, _LibraryApplyDart>(
        'auralis_library_apply',
      );
      final select = bind.lookupFunction<_LibrarySelect, _LibrarySelectDart>(
        'auralis_library_select',
      );
      final destroy = bind.lookup<NativeFunction<_Destroy>>(
        'auralis_library_destroy',
      );
      return NativeLibraryIndex._(create(), apply, select, destroy);
    } on ArgumentError {
      // An older shared core can still provide the Phase 1 entry points.
      return null;
    }
  }

  ({List<int> roots, List<int?> seasons})? franchise({
    required int nodes,
    required List<(int, int)> sequence,
    List<(int, int)> parents = const [],
    List<(int, int)> seeds = const [],
    List<int> splitCours = const [],
  }) {
    try {
      final result = _requestJson('auralis_franchise_resolve', {
        'nodes': nodes,
        'sequence': [
          for (final (a, b) in sequence) [a, b],
        ],
        'parents': [
          for (final (a, b) in parents) [a, b],
        ],
        'seeds': [
          for (final (id, season) in seeds) [id, season],
        ],
        'split_cours': splitCours,
      }) as Map<String, dynamic>?;
      return result == null
          ? null
          : (
              roots: (result['roots'] as List).cast<int>(),
              seasons: (result['seasons'] as List).cast<int?>(),
            );
    } on ArgumentError {
      return null;
    }
  }

  List<int>? collectionDestinations(List<int?> edges) {
    try {
      return (_requestJson('auralis_collection_destinations', edges) as List?)
          ?.cast<int>();
    } on ArgumentError {
      return null;
    }
  }

  Object? _requestJson(String symbol, Object request) {
    final call = _library.lookupFunction<_NativeJson, _NativeJsonDart>(symbol);
    final bytes = utf8.encode(jsonEncode(request));
    return using((arena) {
      final length = arena<Size>();
      final result = call(_wireBytes(arena, bytes), bytes.length, length);
      if (result == nullptr) return null;
      final size = length.value;
      try {
        return jsonDecode(utf8.decode(result.asTypedList(size)));
      } finally {
        _destroyBytes(result, size);
      }
    });
  }
}

class NativeLibraryIndex implements Finalizable {
  NativeLibraryIndex._(this._handle, this._apply, this._select, this._destroy) {
    _finalizer = NativeFinalizer(_destroy)..attach(this, _handle, detach: this);
  }

  Pointer<Void> _handle;
  final _LibraryApplyDart _apply;
  final _LibrarySelectDart _select;
  final Pointer<NativeFunction<_Destroy>> _destroy;
  late final NativeFinalizer _finalizer;

  bool apply({
    Iterable<int> remove = const [],
    List<Map<String, Object?>> upsert = const [],
  }) {
    if (_handle == nullptr) return false;
    final bytes = utf8.encode(
      jsonEncode({'remove': remove.toList(), 'upsert': upsert}),
    );
    return using(
      (arena) => _apply(_handle, _wireBytes(arena, bytes), bytes.length) == 1,
    );
  }

  Uint32List? select(
    String sort,
    String text,
    int capacity, {
    int? kind,
    Map<String, int> played = const {},
    Map<String, double> progress = const {},
  }) {
    if (_handle == nullptr || capacity < 0 || capacity > 250000) return null;
    final bytes = utf8.encode(
      jsonEncode({
        'sort': sort,
        'text': text,
        'kind': ?kind,
        if (played.isNotEmpty) 'played': played,
        if (progress.isNotEmpty) 'progress': progress,
      }),
    );
    return using((arena) {
      final output = arena<Uint32>(capacity);
      final count = _select(
        _handle,
        _wireBytes(arena, bytes),
        bytes.length,
        output,
        capacity,
      );
      return count < 0 ? null : Uint32List.fromList(output.asTypedList(count));
    });
  }

  void close() {
    if (_handle == nullptr) return;
    _finalizer.detach(this);
    _destroy.asFunction<void Function(Pointer<Void>)>()(_handle);
    _handle = nullptr;
  }
}

typedef _MediaRead = Pointer<Uint8> Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Int64,
  Size,
  Size,
  Pointer<Size>,
);
typedef _MediaReadDart = Pointer<Uint8> Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  int,
  int,
  int,
  Pointer<Size>,
);

extension NativeMediaBindings on NativeCore {
  bool writeMedia(String path, String name, int stamp, Uint8List bytes) {
    try {
      final write = _library.lookupFunction<_Write, _WriteDart>(
        'auralis_media_write',
      );
      return using(
        (arena) =>
            write(
              path.toNativeUtf8(allocator: arena),
              name.toNativeUtf8(allocator: arena),
              stamp,
              _wireBytes(arena, bytes),
              bytes.length,
            ) ==
            1,
      );
    } on ArgumentError {
      return false;
    }
  }

  bool writeBoundedMedia(
    String path,
    String name,
    int stamp,
    Uint8List bytes,
    int budget,
  ) {
    if (budget < 0) return false;
    try {
      final write = _library
          .lookupFunction<
            Int32 Function(
              Pointer<Utf8>,
              Pointer<Utf8>,
              Int64,
              Pointer<Uint8>,
              Size,
              Uint64,
            ),
            int Function(
              Pointer<Utf8>,
              Pointer<Utf8>,
              int,
              Pointer<Uint8>,
              int,
              int,
            )
          >('auralis_media_write_bounded');
      return using(
        (arena) =>
            write(
              path.toNativeUtf8(allocator: arena),
              name.toNativeUtf8(allocator: arena),
              stamp,
              _wireBytes(arena, bytes),
              bytes.length,
              budget,
            ) ==
            1,
      );
    } on ArgumentError {
      return false;
    }
  }

  T? readMedia<T>(
    String path,
    String name,
    int stamp,
    int offset,
    int limit,
    T? Function(Uint8List) decode,
  ) {
    try {
      final read = _library.lookupFunction<_MediaRead, _MediaReadDart>(
        'auralis_media_read',
      );
      return using((arena) {
        final length = arena<Size>();
        final data = read(
          path.toNativeUtf8(allocator: arena),
          name.toNativeUtf8(allocator: arena),
          stamp,
          offset,
          limit,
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
    } on ArgumentError {
      return null;
    }
  }
}

typedef EpisodeHint = ({
  String name,
  int? season,
  int? episode,
  String? edition,
  bool anime,
  bool batch,
});
typedef CaptionHint = ({String? first, String? label, String? title});
typedef MediaHint = ({EpisodeHint? episode, CaptionHint? caption});

extension NativeMediaIdentification on NativeCore {
  List<String?>? franchiseAliasParents(Object input) {
    try {
      return (_requestJson('auralis_franchise_aliases', input) as List?)
          ?.cast<String?>();
    } on ArgumentError {
      return null;
    }
  }

  List<MediaHint>? identifyMedia(List<(String, String)> files) {
    try {
      final input = [
        for (final (file, caption) in files)
          if (caption.length <= 1200 && file.length <= 512)
            [file, caption]
          else
            ['', ''],
      ];
      List? result;
      try {
        result = _requestJson('auralis_media_identify_v2', input) as List?;
      } on ArgumentError {
        result = _requestJson('auralis_media_identify', input) as List?;
      }
      if (result == null || result.length != files.length) return null;
      return result.map((row) {
        final episode = row['episode'];
        final caption = row['caption'];
        final named = caption?['named'];
        return (
          episode: episode == null
              ? null
              : (
                  name: episode['name'] as String,
                  season: episode['season'] as int?,
                  episode: episode['episode'] as int?,
                  edition: episode['edition'] as String?,
                  anime: episode['anime'] as bool,
                  batch: episode['batch'] == true,
                ),
          caption: caption == null
              ? null
              : (
                  first: caption['first'] as String?,
                  label: named?[0] as String?,
                  title: named?[1] as String?,
                ),
        );
      }).toList();
    } on ArgumentError {
      return null;
    }
  }
}

typedef _CursorOpen = Pointer<Void> Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Int64,
);
typedef _CursorOpenDart = Pointer<Void> Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  int,
);
typedef _CursorNext = Pointer<Uint8> Function(Pointer<Void>, Pointer<Size>);

typedef _CursorReadAt = Pointer<Uint8> Function(
  Pointer<Void>,
  Size,
  Size,
  Pointer<Size>,
);
typedef _CursorReadAtDart = Pointer<Uint8> Function(
  Pointer<Void>,
  int,
  int,
  Pointer<Size>,
);

extension NativeMediaCursorBindings on NativeCore {
  NativeMediaCursor? openMediaCursor(
    String path,
    String name,
    int stamp, {
    bool randomAccess = false,
  }) {
    try {
      final readAt = randomAccess
          ? _library.lookupFunction<_CursorReadAt, _CursorReadAtDart>(
              'auralis_media_cursor_read_at',
            )
          : null;
      final open = _library.lookupFunction<_CursorOpen, _CursorOpenDart>(
        'auralis_media_cursor_open',
      );
      final next = _library.lookupFunction<_CursorNext, _CursorNext>(
        'auralis_media_cursor_next',
      );
      final destroy = _library.lookup<NativeFunction<_Destroy>>(
        'auralis_media_cursor_close',
      );
      return using((arena) {
        final handle = open(
          path.toNativeUtf8(allocator: arena),
          name.toNativeUtf8(allocator: arena),
          stamp,
        );
        return handle == nullptr
            ? null
            : NativeMediaCursor._(handle, next, readAt, destroy, _destroyBytes);
      });
    } on ArgumentError {
      return null;
    }
  }
}

/// Owned and operated by one background worker.
class NativeMediaCursor implements Finalizable {
  NativeMediaCursor._(
    this._handle,
    this._next,
    this._readAt,
    this._destroy,
    this._free,
  ) {
    _finalizer = NativeFinalizer(_destroy)..attach(this, _handle, detach: this);
  }

  Pointer<Void> _handle;
  final _CursorNext _next;
  final _CursorReadAtDart? _readAt;
  final Pointer<NativeFunction<_Destroy>> _destroy;
  final _BytesDestroyDart _free;
  late final NativeFinalizer _finalizer;

  T? next<T>(T Function(Uint8List) decode) =>
      _read((length) => _next(_handle, length), decode);

  T? readAt<T>(int offset, int limit, T Function(Uint8List) decode) {
    final read = _readAt;
    if (read == null ||
        offset < 0 ||
        offset > 250000 ||
        limit < 0 ||
        limit > 512) {
      return null;
    }
    return _read((length) => read(_handle, offset, limit, length), decode);
  }

  T? _read<T>(
    Pointer<Uint8> Function(Pointer<Size>) fetch,
    T Function(Uint8List) decode,
  ) {
    if (_handle == nullptr) return null;
    return using((arena) {
      final length = arena<Size>();
      final data = fetch(length);
      if (data == nullptr) return null;
      final size = length.value;
      try {
        return decode(data.asTypedList(size));
      } finally {
        _free(data, size);
      }
    });
  }

  void close() {
    if (_handle == nullptr) return;
    _finalizer.detach(this);
    _destroy.asFunction<void Function(Pointer<Void>)>()(_handle);
    _handle = nullptr;
  }
}

typedef _CacheWrite = Int32 Function(Pointer<Utf8>, Pointer<Uint8>, Size);
typedef _CacheWriteDart = int Function(Pointer<Utf8>, Pointer<Uint8>, int);
typedef _CacheRead = Pointer<Uint8> Function(
  Pointer<Utf8>,
  Size,
  Pointer<Size>,
);
typedef _CacheReadDart = Pointer<Uint8> Function(
  Pointer<Utf8>,
  int,
  Pointer<Size>,
);
typedef _CacheTrim = Int32 Function(
  Pointer<Utf8>,
  Uint32,
  Uint64,
  Pointer<Uint8>,
  Size,
);
typedef _CacheTrimDart = int Function(
  Pointer<Utf8>,
  int,
  int,
  Pointer<Uint8>,
  int,
);

extension NativeCacheBindings on NativeCore {
  bool writeCacheFile(String path, Uint8List bytes) {
    try {
      final write = _library.lookupFunction<_CacheWrite, _CacheWriteDart>(
        'auralis_cache_write',
      );
      return using(
        (arena) =>
            write(
              path.toNativeUtf8(allocator: arena),
              bytes.isEmpty ? nullptr : _wireBytes(arena, bytes),
              bytes.length,
            ) ==
            1,
      );
    } on ArgumentError {
      return false;
    }
  }

  T? readCacheFile<T>(String path, int limit, T Function(Uint8List) decode) {
    try {
      final read = _library.lookupFunction<_CacheRead, _CacheReadDart>(
        'auralis_cache_read',
      );
      return using((arena) {
        final length = arena<Size>();
        final bytes = read(path.toNativeUtf8(allocator: arena), limit, length);
        if (bytes == nullptr) return null;
        final size = length.value;
        try {
          return decode(bytes.asTypedList(size));
        } finally {
          _destroyBytes(bytes, size);
        }
      });
    } on ArgumentError {
      return null;
    }
  }

  void trimCache(String path, int kind, int budget, List<String> touched) {
    try {
      final trim = _library.lookupFunction<_CacheTrim, _CacheTrimDart>(
        'auralis_cache_trim',
      );
      final data = utf8.encode(jsonEncode(touched));
      using(
        (arena) => trim(
          path.toNativeUtf8(allocator: arena),
          kind,
          budget,
          _wireBytes(arena, data),
          data.length,
        ),
      );
    } on ArgumentError {
      // The optional disk index is absent on older native libraries.
    }
  }

  Float64List? metadataScores(List<Map<String, Object?>> rows) {
    if (rows.isEmpty) return Float64List(0);
    try {
      final score = _library
          .lookupFunction<
            IntPtr Function(Pointer<Uint8>, Size, Pointer<Double>, Size),
            int Function(Pointer<Uint8>, int, Pointer<Double>, int)
          >('auralis_metadata_scores');
      final data = utf8.encode(jsonEncode(rows));
      return using((arena) {
        final values = arena<Double>(rows.length);
        final length = score(
          _wireBytes(arena, data),
          data.length,
          values,
          rows.length,
        );
        return length == rows.length
            ? Float64List.fromList(values.asTypedList(length))
            : null;
      });
    } on ArgumentError {
      return null;
    }
  }
}

extension NativeListeningBindings on NativeCore {
  Map<String, dynamic>? listeningSummary(List<Map<String, Object?>> rows) {
    try {
      return _requestJson('auralis_listening_summary', rows)
          as Map<String, dynamic>?;
    } on ArgumentError {
      return null;
    }
  }
}
