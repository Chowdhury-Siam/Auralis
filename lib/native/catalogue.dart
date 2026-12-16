part of 'core.dart';

typedef _CatalogueStore = Int32 Function(
  Pointer<Utf8>,
  Int64,
  Pointer<Uint8>,
  Size,
);
typedef _CatalogueStoreDart = int Function(
  Pointer<Utf8>,
  int,
  Pointer<Uint8>,
  int,
);
typedef _CatalogueStoreV2 = Int32 Function(
  Pointer<Utf8>,
  Int64,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Size,
);
typedef _CatalogueStoreV2Dart = int Function(
  Pointer<Utf8>,
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  int,
);
typedef _CatalogueHeader = Pointer<Uint8> Function(
  Pointer<Utf8>,
  Int64,
  Pointer<Utf8>,
  Pointer<Size>,
);
typedef _CatalogueHeaderDart = Pointer<Uint8> Function(
  Pointer<Utf8>,
  int,
  Pointer<Utf8>,
  Pointer<Size>,
);
typedef _CataloguePage = Pointer<Uint8> Function(
  Pointer<Utf8>,
  Int64,
  Pointer<Utf8>,
  Size,
  Pointer<Size>,
);
typedef _CataloguePageDart = Pointer<Uint8> Function(
  Pointer<Utf8>,
  int,
  Pointer<Utf8>,
  int,
  Pointer<Size>,
);

typedef _CatalogueQuery = Pointer<Uint8> Function(
  Pointer<Utf8>,
  Int64,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Int32,
  Pointer<Size>,
);
typedef _CatalogueQueryDart = Pointer<Uint8> Function(
  Pointer<Utf8>,
  int,
  Pointer<Utf8>,
  Pointer<Utf8>,
  int,
  Pointer<Size>,
);

extension NativeCatalogueStore on NativeCore {
  List<dynamic>? artistSummary(Object input) {
    try {
      return _requestJson("auralis_artist_summary", input) as List<dynamic>?;
    } on ArgumentError {
      return null;
    }
  }

  bool hasCatalogue(String path, int scope, String rules) {
    try {
      final exists = _library
          .lookupFunction<
            Int32 Function(Pointer<Utf8>, Int64, Pointer<Utf8>),
            int Function(Pointer<Utf8>, int, Pointer<Utf8>)
          >('auralis_catalogue_exists');
      return using(
        (arena) =>
            exists(
              path.toNativeUtf8(allocator: arena),
              scope,
              rules.toNativeUtf8(allocator: arena),
            ) ==
            1,
      );
    } on ArgumentError {
      return catalogueHeader(path, scope, rules) != null;
    }
  }

  Object? catalogueHeader(String path, int scope, String rules) {
    try {
      final read = _library
          .lookupFunction<_CatalogueHeader, _CatalogueHeaderDart>(
            'auralis_catalogue_header',
          );
      return _readCatalogue(
        path,
        rules,
        (db, key, len) => read(db, scope, key, len),
      );
    } on ArgumentError {
      return null;
    }
  }

  List<dynamic>? cataloguePage(
    String path,
    int scope,
    String revision,
    int start,
  ) {
    try {
      final read = _library.lookupFunction<_CataloguePage, _CataloguePageDart>(
        'auralis_catalogue_page',
      );
      return _readCatalogue(
        path,
        revision,
        (db, key, len) => read(db, scope, key, start, len),
      ) as List<dynamic>?;
    } on ArgumentError {
      return null;
    }
  }

  List<String>? selectCatalogue(
    String path,
    int scope,
    String revision, {
    required String sort,
    required String text,
    int? kind,
    int offset = 0,
    int limit = 250000,
  }) => (_queryCatalogue(
    path,
    scope,
    revision,
    jsonEncode({
      'sort': sort,
      'text': text,
      'kind': kind,
      'offset': offset,
      'limit': limit,
    }),
    byId: false,
  ) as List<dynamic>?)?.cast<String>();

  (int?, List<String>)? catalogueWindow(
    String path,
    int scope,
    String revision, {
    required String sort,
    required String text,
    required int offset,
    required int limit,
    int? kind,
  }) {
    final result = _queryCatalogue(
      path,
      scope,
      revision,
      jsonEncode({
        'sort': sort,
        'text': text,
        'kind': kind,
        'offset': offset,
        'limit': limit,
      }),
      byId: false,
      window: true,
    ) as List?;
    if (result == null) return null;
    return (result[0] as int?, (result[1] as List).cast<String>());
  }

  List<dynamic>? catalogueGroup(
    String path,
    int scope,
    String revision,
    String id,
  ) => _queryCatalogue(path, scope, revision, id, byId: true) as List<dynamic>?;

  bool get supportsCatalogueBrowse {
    try {
      _library.lookup<NativeFunction<_CatalogueQuery>>(
        'auralis_catalogue_browse',
      );
      return true;
    } on ArgumentError {
      return false;
    }
  }

  NativeCatalogueReader? openCatalogueReader(
    String path,
    int scope,
    String revision,
  ) {
    try {
      final open = _library
          .lookupFunction<
            Pointer<Void> Function(Pointer<Utf8>, Int64, Pointer<Utf8>),
            Pointer<Void> Function(Pointer<Utf8>, int, Pointer<Utf8>)
          >('auralis_catalogue_reader_open');
      final page = _library
          .lookupFunction<
            Pointer<Uint8> Function(
              Pointer<Void>,
              Pointer<Utf8>,
              Pointer<Size>,
            ),
            Pointer<Uint8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Size>)
          >('auralis_catalogue_reader_page');
      final close = _library.lookup<NativeFunction<_Destroy>>(
        'auralis_catalogue_reader_close',
      );
      return using((arena) {
        final handle = open(
          path.toNativeUtf8(allocator: arena),
          scope,
          revision.toNativeUtf8(allocator: arena),
        );
        return handle == nullptr
            ? null
            : NativeCatalogueReader._(this, handle, page, close);
      });
    } on ArgumentError {
      return null;
    }
  }

  Object? catalogueBrowse(
    String path,
    int scope,
    String revision,
    Object request, {
    bool members = false,
  }) => _queryCatalogue(
    path,
    scope,
    revision,
    jsonEncode(request),
    byId: members,
    symbol: 'auralis_catalogue_browse',
  );

  bool editCatalogueCollectionMetadata(
    String path,
    int scope,
    String revision,
    Map<String, Object?> request,
  ) => _queryCatalogue(
    path, scope, revision, jsonEncode(request),
    byId: false,
    mode: 4,
    symbol: 'auralis_catalogue_browse',
  ) != null;

  List<dynamic>? cataloguePlaybackQueue(
    String path,
    int scope,
    String revision,
    String media,
  ) => _queryCatalogue(
    path,
    scope,
    revision,
    jsonEncode(media),
    byId: false,
    mode: 2,
    symbol: 'auralis_catalogue_browse',
  ) as List<dynamic>?;

  Map<String, dynamic>? captureCataloguePlaybackQueue(
    String path,
    int scope,
    String revision,
    String media,
    String repository, {
    int? publicationRevision,
    String? expectedOrder,
  }) {
    final capture = {
      'media': media,
      'repository': repository,
      'publication_revision': ?publicationRevision,
    };
    return _queryCatalogue(
      path,
      scope,
      revision,
      jsonEncode(
        expectedOrder == null
            ? capture
            : {'selection': {...capture, 'expected_order': expectedOrder}},
      ),
      byId: false,
      mode: 2,
      symbol: 'auralis_catalogue_browse',
    ) as Map<String, dynamic>?;
  }

  List<dynamic>? catalogueMatchEvidence(
    String path,
    int scope,
    String revision,
    String group,
  ) => _queryCatalogue(
    path,
    scope,
    revision,
    jsonEncode(group),
    byId: false,
    mode: 3,
    symbol: 'auralis_catalogue_browse',
  ) as List<dynamic>?;

  Object? _queryCatalogue(
    String path,
    int scope,
    String revision,
    String request, {
    required bool byId,
    bool window = false,
    String? symbol,
    int? mode,
  }) {
    try {
      final query = _library
          .lookupFunction<_CatalogueQuery, _CatalogueQueryDart>(
            symbol ??
                (window
                    ? 'auralis_catalogue_window'
                    : 'auralis_catalogue_query'),
          );
      return using((arena) {
        final encoded = request.toNativeUtf8(allocator: arena);
        return _readCatalogue(
          path,
          revision,
          (db, key, len) =>
              query(db, scope, key, encoded, mode ?? (byId ? 1 : 0), len),
        );
      });
    } on ArgumentError {
      return null;
    }
  }

  Object? _readCatalogue(
    String path,
    String key,
    Pointer<Uint8> Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Size>) read,
  ) => using((arena) {
    final length = arena<Size>();
    final bytes = read(
      path.toNativeUtf8(allocator: arena),
      key.toNativeUtf8(allocator: arena),
      length,
    );
    if (bytes == nullptr) return null;
    try {
      return jsonDecode(utf8.decode(bytes.asTypedList(length.value)));
    } finally {
      _destroyBytes(bytes, length.value);
    }
  });

  bool get supportsCatalogueSaveV2 {
    try {
      _library.lookup<NativeFunction<_CatalogueStoreV2>>(
        'auralis_catalogue_save_v2',
      );
      return true;
    } on ArgumentError {
      return false;
    }
  }

  bool saveCatalogue(
    String path,
    int scope,
    Object projection, {
    Uint8List? search,
  }) {
    try {
      return using((arena) {
        final bytes = JsonUtf8Encoder().convert(projection);
        final db = path.toNativeUtf8(allocator: arena);
        final payload = _wireBytes(arena, bytes);
        if (search != null) {
          final write = _library
              .lookupFunction<_CatalogueStoreV2, _CatalogueStoreV2Dart>(
                'auralis_catalogue_save_v2',
              );
          return write(
                db,
                scope,
                payload,
                bytes.length,
                _wireBytes(arena, search),
                search.length,
              ) ==
              1;
        }
        final write = _library
            .lookupFunction<_CatalogueStore, _CatalogueStoreDart>(
              'auralis_catalogue_save',
            );
        return write(db, scope, payload, bytes.length) == 1;
      });
    } on ArgumentError {
      return false;
    }
  }
}

class NativeCatalogueReader implements Finalizable {
  NativeCatalogueReader._(this._core, this._handle, this._page, this._destroy) {
    _finalizer = NativeFinalizer(_destroy)..attach(this, _handle, detach: this);
  }

  final NativeCore _core;
  Pointer<Void> _handle;
  final Pointer<Uint8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Size>)
  _page;
  final Pointer<NativeFunction<_Destroy>> _destroy;
  late final NativeFinalizer _finalizer;

  List<dynamic>? page(Object request) {
    if (_handle == nullptr) return null;
    return using((arena) {
      final length = arena<Size>();
      final encoded = JsonUtf8Encoder().convert(request);
      final input = arena<Uint8>(encoded.length + 1);
      final view = input.asTypedList(encoded.length + 1);
      view.setAll(0, encoded);
      view[encoded.length] = 0;
      final bytes = _page(_handle, input.cast<Utf8>(), length);
      if (bytes == nullptr) return null;
      try {
        return jsonDecode(utf8.decode(bytes.asTypedList(length.value))) as List;
      } finally {
        _core._destroyBytes(bytes, length.value);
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
