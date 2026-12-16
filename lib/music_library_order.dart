import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'models.dart';
import 'native/core.dart';

typedef MusicOrder = ({LibrarySort? sort, Object version, String query});

typedef _Work = ({
  int revision,
  int generation,
  int epoch,
  int start,
  int total,
  List<Track>? tracks,
  String sort,
  String query,
  Map<String, int> counts,
});

/// A single worker owns the mutable Rust index. At most one query is running
/// and one current request is retained while the worker is busy.
class MusicLibraryOrder {
  MusicLibraryOrder(this.onChanged);

  final void Function() onChanged;
  final _workerReady = Completer<SendPort?>();
  ReceivePort? _receive;
  Isolate? _worker;
  SendPort? _commands;
  ({int revision, MusicOrder order})? _wanted, _done;
  _Work? _queued;
  List<Track>? _source;
  int _trackCount = 0;
  List<Track>? _result;
  int? _sentRevision, _sentEpoch;
  int _sentLength = 0;
  bool get preparing =>
      !_disposed && !_failed && _wanted != null && _done != _wanted;
  int _generation = 0;
  bool _running = false, _disposed = false, _failed = false;

  List<Track>? request(
    List<Track> tracks,
    int revision,
    int epoch,
    MusicOrder order,
    Map<String, int> Function() counts,
  ) {
    if (_failed ||
        _disposed ||
        tracks.length < 2048 ||
        NativeCore.instance == null) {
      return null;
    }
    final key = (revision: revision, order: order);
    if (_done == key) {
      if (_wanted != key) {
        _wanted = key;
        _queued = null;
        ++_generation;
      }
      return _result;
    }
    if (_wanted != key) {
      _wanted = key;
      _source = tracks;
      _trackCount = tracks.length;
      final start = _sentEpoch == epoch && _sentLength <= tracks.length
          ? _sentLength
          : 0;
      _queued = (
        revision: revision,
        generation: ++_generation,
        epoch: epoch,
        start: start,
        total: tracks.length,
        tracks: _sentRevision == revision ? null : tracks.sublist(start),
        sort: order.sort?.name ?? 'input',
        query: order.query,
        counts: order.sort == LibrarySort.mostPlayed ? counts() : const {},
      );
      unawaited(_dispatch());
    }
    return _done?.revision == revision ? _result : null;
  }

  void invalidate(int revision) {
    if (_wanted != null && _wanted!.revision != revision) {
      _wanted = null;
      _queued = null;
      _generation++;
    }
  }

  Future<void> _start() async {
    final port = _receive = ReceivePort();
    port.listen((message) {
      if (message is SendPort) {
        if (!_workerReady.isCompleted) _workerReady.complete(message);
        return;
      }
      if (message case (final int generation, final Uint32List? selected)) {
        _running = false;
        if (selected == null) {
          _fail();
          return;
        }
        if (generation == _generation && _wanted != null) {
          final source = _source!;
          if (source.length != _trackCount) {
            _wanted = null;
            _done = null;
            _sentRevision = _sentEpoch = null;
            _sentLength = 0;
            onChanged();
            return;
          }
          _done = _wanted;
          _result = List.unmodifiable([
            for (final slot in selected) source[slot],
          ]);
          onChanged();
        }
        unawaited(_dispatch());
      } else {
        _fail();
      }
    });
    try {
      final worker = await Isolate.spawn(
        _musicWorker,
        port.sendPort,
        onExit: port.sendPort,
        onError: port.sendPort,
        debugName: 'Auralis Music Library',
      );
      if (_disposed) {
        worker.kill(priority: Isolate.immediate);
        return;
      }
      _worker = worker;
    } catch (_) {
      _fail();
    }
  }

  void _fail() {
    if (_disposed) return;
    _failed = true;
    close();
    scheduleMicrotask(onChanged);
  }

  Future<void> _dispatch() async {
    if (_disposed || _running || _queued == null) return;
    _running = true;
    if (_receive == null) unawaited(_start());
    final commands = await _workerReady.future;
    if (commands == null || _disposed) return;
    _commands = commands;
    if (_queued case final work?) {
      _queued = null;
      _sentRevision = work.revision;
      _sentEpoch = work.epoch;
      _sentLength = work.total;
      commands.send(work);
    } else {
      _running = false;
    }
  }

  void clear() {
    if (_wanted == null &&
        _done == null &&
        _queued == null &&
        _sentRevision == null) {
      return;
    }
    ++_generation;
    _wanted = _done = null;
    _queued = null;
    _source = _result = null;
    _sentRevision = _sentEpoch = null;
    _sentLength = 0;
    _commands?.send(null);
  }

  void close() {
    if (_disposed) return;
    _disposed = true;
    clear();
    if (!_workerReady.isCompleted) _workerReady.complete(null);
    _worker?.kill(priority: Isolate.immediate);
    _receive?.close();
  }
}

void _musicWorker(SendPort output) {
  final commands = ReceivePort();
  output.send(commands.sendPort);
  NativeLibraryIndex? index;
  var count = 0;
  commands.listen((message) {
    if (message == null) {
      index?.close();
      index = null;
      count = 0;
      return;
    }
    final work = message as _Work;
    try {
      if (work.tracks case final tracks?) {
        if (work.start == 0) {
          index?.close();
          index = NativeCore.instance?.openLibrary();
          count = 0;
        }
        if (work.start != count ||
            index?.apply(upsert: musicOrderRows(tracks, start: work.start)) !=
                true) {
          output.send((work.generation, null));
          return;
        }
        count = work.total;
      }
      final selected = index?.select(
        work.sort,
        work.query,
        count,
        played: work.counts,
      );
      output.send((work.generation, selected));
    } catch (_) {
      output.send((work.generation, null));
    }
  });
}

/// The wire projection excludes media paths, artwork, and session references.
List<Map<String, Object?>> musicOrderRows(
  List<Track> tracks, {
  int start = 0,
}) => [
  for (final (slot, track) in tracks.indexed)
    {
      'slot': start + slot,
      'id': track.id,
      'name': track.title.toLowerCase(),
      'artist': track.artist.toLowerCase(),
      'search': [
        '${track.title} ${track.artist} ${track.source}'.toLowerCase(),
      ],
      'date': track.date,
      'duration': track.duration.inMicroseconds,
    },
];
