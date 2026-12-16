import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_popups.dart';
import 'models.dart';
import 'native/core.dart';
import 'native/library_queue.dart';
import 'preference_widgets.dart';

class DeviceLibrary {
  DeviceLibrary(Directory directory) : _root = directory.absolute.path;

  final String _root;
  static const _platform = MethodChannel('app.auralis/platform');
  late final bool supported = switch (Platform.operatingSystem) {
    'android' => _request({'op': 'capabilities'})?['documents'] == true,
    'windows' ||
    'macos' ||
    'linux' => _request({'op': 'capabilities'})?['folders'] == true,
    _ => false,
  };
  late final _documentRanges =
      _request({'op': 'capabilities'})?['document_ranges'] == true;
  Future<bool>? _refreshing;

  Map<String, dynamic>? _request(Map<String, Object?> request) =>
      _run((_root, request));

  Future<Map<String, dynamic>?> _work(Map<String, Object?> request) =>
      compute(_run, (_root, request));

  static Map<String, dynamic>? _run((String, Map<String, Object?>) input) =>
      NativeCore.instance?.offlineIndex(input.$1, {
        'op': 'device',
        'request': input.$2,
      });

  Future<bool> refresh() => _refreshing ??= _refresh().whenComplete(() {
    _refreshing = null;
  });

  Future<bool> reconcileFiles(String folder, List<String> paths) async {
    if (_refreshing case final pending?) await pending;
    return _refreshing ??= _reconcileFiles(folder, paths).whenComplete(() {
      _refreshing = null;
    });
  }

  Future<bool> _reconcileFiles(String folder, List<String> paths) async {
    final reply = await _work({
      'op': 'reconcile_files',
      'folder': folder,
      'paths': paths,
    });
    return reply?['folder'] == folder || await _refresh();
  }

  Future<bool> _refresh() async {
    if (Platform.isAndroid) {
      final current = folder;
      if (current == null) return false;
      try {
        return await _scanDocuments(current);
      } on PlatformException {
        return false;
      }
    }
    return (await _work({'op': 'refresh'}))?['folder'] is String;
  }

  Future<bool> chooseFolder() async {
    final folder = Platform.isAndroid
        ? await _platform.invokeMethod<String>('chooseDeviceTree')
        : await getDirectoryPath();
    return folder != null && await selectFolder(folder);
  }

  Future<bool> selectFolder(String folder) async {
    for (var pending = _refreshing; pending != null; pending = _refreshing) {
      await pending;
    }
    return _refreshing = _selectFolder(folder).whenComplete(() {
      _refreshing = null;
    });
  }

  Future<bool> _selectFolder(String folder) async {
    if (Platform.isAndroid) return _scanDocuments(folder);
    final result = await _work({'op': 'set_folder', 'path': folder});
    if (result == null) {
      throw const FileSystemException('Could not index folder');
    }
    return result['folder'] is String;
  }

  Future<bool> _scanDocuments(String folder) async {
    final scan = await _platform.invokeMethod<int>('openDeviceTree', {
      'folder': folder,
    });
    if (scan == null) return false;
    try {
      final begun = await _work({'op': 'begin_documents', 'folder': folder});
      final generation = begun?['generation'] as int?;
      if (generation == null) return false;
      while (true) {
        final response = await _platform.invokeMapMethod<String, Object?>(
          'readDeviceTree',
          {'scan': scan},
        );
        final rows = response?['rows'] as List?;
        if (rows == null) return false;
        if (rows.isNotEmpty) {
          final added = await _work({
            'op': 'add_documents',
            'generation': generation,
            'rows': rows,
          });
          if (added == null) return false;
          final pending = added['metadata'] as List?;
          if (pending != null && pending.isNotEmpty) {
            final files = await _openDocumentFiles(scan, pending);
            if (files != null &&
                files.isNotEmpty &&
                await _work({
                  'op': 'add_document_metadata',
                  'generation': generation,
                  'files': files,
                }) == null) {
              return false;
            }
          }
        }
        if (response?['done'] == true) {
          return (await _work({
                'op': 'finish_documents',
                'generation': generation,
              }))?['folder'] ==
              folder;
        }
      }
    } finally {
      await _platform.invokeMethod<void>('closeDeviceTree', {'scan': scan});
    }
  }

  Future<Map<String, Object?>?> _openDocumentFiles(int scan, List uris) async {
    if (_documentRanges) {
      try {
        return await _platform.invokeMapMethod<String, Object?>(
          'openDeviceTreeAssets',
          {'scan': scan, 'uris': uris},
        );
      } on MissingPluginException {
        // An older Android runner supplies whole descriptors.
      }
    }
    try {
      return await _platform.invokeMapMethod<String, Object?>(
        'openDeviceTreeFiles',
        {'scan': scan, 'uris': uris},
      );
    } on MissingPluginException {
      return null;
    }
  }

  String? get folder => _request({'op': 'folder'})?['folder'] as String?;

  bool containsIndexFile(String path) =>
      path.startsWith('$_root${Platform.pathSeparator}.device-index.sqlite3');

  ({int revision, int count})? header(bool video) {
    final result = _page(video, 0, 0);
    if (result == null) return null;
    return (revision: result['revision'] as int, count: result['count'] as int);
  }

  Map<String, dynamic>? _page(
    bool video,
    int offset,
    int limit, [
    int? revision,
  ]) => _request({
    'op': 'page',
    'video': video,
    'offset': offset,
    'limit': limit,
    'revision': ?revision,
  });

  List<Track> window(bool video, int offset, int revision) => [
    for (final row
        in (_page(video, offset, 64, revision)?['rows'] as List? ?? []))
      _track(row as Map<String, dynamic>),
  ];

  Future<RepositoryQueue?> capture(bool video, String id, int revision) async {
    final info = await _work({
      'op': 'capture',
      'video': video,
      'id': id,
      'revision': revision,
    });
    if (info?['queue'] is! int) return null;
    return RepositoryQueue(
      (command) => _request({'op': 'queue', 'command': command}),
      info!,
      decode: _track,
    );
  }

  static Track _track(Map<String, dynamic> row) {
    final path = row['path'] as String?;
    final document = row['uri'] as String?;
    final local = document != null
        ? Uri.parse(document)
        : path != null
        ? Uri.file(path)
        : null;
    if (local == null) return Track.fromTelegramMusicRecord(row);
    return Track(
      id: row['id'] as String,
      title: row['title'] as String,
      artist: row['artist'] as String,
      album: row['album'] as String?,
      source: row['source'] as String,
      mime: row['mime'] as String,
      size: row['size'] as int,
      date: row['date'] as int,
      duration: Duration(milliseconds: row['duration'] as int? ?? 0),
      localUri: local,
    );
  }
}

class DeviceLibraryCard extends StatelessWidget {
  const DeviceLibraryCard({
    super.key,
    required this.library,
    required this.video,
    required this.onPlay,
  });

  final DeviceLibrary library;
  final bool video;
  final Future<void> Function(RepositoryQueue) onPlay;

  @override
  Widget build(BuildContext context) {
    if (!library.supported) return const SizedBox.shrink();
    return PreferenceCard(
      child: ListTile(
        leading: const Icon(Icons.folder_outlined),
        title: const Text('On Device'),
        subtitle: Text(
          video ? 'Browse videos in a folder' : 'Browse music in a folder',
        ),
        onTap: () => _browse(context),
      ),
    );
  }

  Future<void> _browse(BuildContext context) async {
    try {
      final configured = library.folder != null;
      final available = configured && await library.refresh();
      if (!context.mounted) return;
      if (!available && !await library.chooseFolder()) return;
      if (!context.mounted) return;
      final header = library.header(video);
      if (header == null) return;
      final selection = await showAuralisDialog<({String id, int revision})>(
        context: context,
        builder: (dialog) => AuralisDialog(
          title: Text(video ? 'On Device videos' : 'On Device music'),
          scrollable: false,
          content: SizedBox(
            width: 440,
            height: MediaQuery.sizeOf(dialog).height * .48,
            child: _DeviceRows(
              library: library,
              video: video,
              initial: header,
              onSelect: (id, revision) =>
                  Navigator.pop(dialog, (id: id, revision: revision)),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, (id: '', revision: 0)),
              child: const Text('Choose folder'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Close'),
            ),
          ],
        ),
      );
      if (!context.mounted || selection == null) return;
      if (selection.id.isEmpty) {
        if (await library.chooseFolder() && context.mounted) {
          await _browse(context);
        }
        return;
      }
      final queue = await library.capture(
        video,
        selection.id,
        selection.revision,
      );
      if (!context.mounted) return;
      if (queue == null) {
        showAuralisNotice(context, 'The folder changed. Open On Device again.');
      } else {
        await onPlay(queue);
      }
    } on Exception catch (error) {
      if (error is! FileSystemException && error is! PlatformException) rethrow;
      if (context.mounted) {
        showAuralisNotice(context, 'Could not access the selected folder.');
      }
    }
  }
}

class _DeviceRows extends StatefulWidget {
  const _DeviceRows({
    required this.library,
    required this.video,
    required this.initial,
    required this.onSelect,
  });

  final DeviceLibrary library;
  final bool video;
  final ({int revision, int count}) initial;
  final void Function(String id, int revision) onSelect;

  @override
  State<_DeviceRows> createState() => _DeviceRowsState();
}

class _DeviceRowsState extends State<_DeviceRows> {
  late var _header = widget.initial;
  final _windows = <int, List<Track>>{};
  StreamSubscription<FileSystemEvent>? _watch;
  Timer? _poll, _debounce;
  bool _refreshing = false;
  bool _needsRescan = false;
  final _changedPaths = <String>{};
  late final String? _watchedFolder;

  @override
  void initState() {
    super.initState();
    final folder = _watchedFolder = widget.library.folder;
    if (!Platform.isAndroid && folder != null) {
      try {
        _watch = Directory(folder)
            .watch(recursive: Platform.isWindows || Platform.isMacOS)
            .listen(_changed, onError: (Object _) => _scheduleRescan());
      } on FileSystemException {
        // Periodic checks cover providers without a usable filesystem watcher.
      }
    }
    _poll = Timer.periodic(
      const Duration(seconds: 20),
      (_) => unawaited(_refresh()),
    );
  }

  void _changed(FileSystemEvent event) {
    if (!mounted) return;
    final destination = event is FileSystemMoveEvent ? event.destination : null;
    final paths = [event.path, ?destination];
    paths.removeWhere(widget.library.containsIndexFile);
    if (paths.isEmpty) return;
    if (event.isDirectory ||
        (event is FileSystemMoveEvent && destination == null)) {
      _scheduleRescan();
      return;
    }
    if (!_needsRescan) {
      _changedPaths.addAll(paths);
      if (_changedPaths.length > 128) {
        _scheduleRescan();
        return;
      }
    }
    _scheduleChanges();
  }

  void _scheduleRescan() {
    if (!mounted) return;
    _needsRescan = true;
    _changedPaths.clear();
    _scheduleChanges();
  }

  void _scheduleChanges() {
    _debounce?.cancel();
    _debounce = Timer(
      const Duration(milliseconds: 600),
      () => unawaited(_refresh(full: false)),
    );
  }

  Future<void> _refresh({bool full = true}) async {
    if (_refreshing ||
        !mounted ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused) {
      return;
    }
    final folder = _watchedFolder;
    final rescan = full || _needsRescan || folder == null;
    final paths = _changedPaths.toList();
    if (!rescan && paths.isEmpty) return;
    _needsRescan = false;
    _changedPaths.clear();
    _refreshing = true;
    try {
      final refreshed = rescan
          ? await widget.library.refresh()
          : await widget.library.reconcileFiles(folder, paths);
      if (!refreshed || !mounted) return;
      final next = widget.library.header(widget.video);
      if (next != null && next.revision != _header.revision) {
        setState(() {
          _header = next;
          _windows.clear();
        });
      }
    } finally {
      _refreshing = false;
      if (mounted && (_needsRescan || _changedPaths.isNotEmpty)) {
        _scheduleChanges();
      }
    }
  }

  @override
  void dispose() {
    unawaited(_watch?.cancel());
    _poll?.cancel();
    _debounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final header = _header;
    if (header.count == 0) {
      return const Center(child: Text('No supported media in this folder.'));
    }
    return ListView.builder(
      itemCount: header.count,
      itemBuilder: (context, index) {
        final offset = index - index % 64;
        final rows =
            _windows.remove(offset) ??
            widget.library.window(widget.video, offset, header.revision);
        _windows[offset] = rows;
        if (_windows.length > 4) _windows.remove(_windows.keys.first);
        if (index - offset >= rows.length) return const SizedBox.shrink();
        final track = rows[index - offset];
        return AuralisChoiceTile(
          leading: Icon(
            widget.video ? Icons.movie_rounded : Icons.music_note_rounded,
          ),
          title: Text(
            track.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: track.artist.isEmpty ? null : Text(track.artist),
          onTap: () => widget.onSelect(track.id, header.revision),
        );
      },
    );
  }
}
