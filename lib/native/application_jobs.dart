part of 'core.dart';

enum ApplicationJobKind {
  stream('stream'),
  telegramRequest('telegram_request'),
  preload('preload'),
  download('download'),
  telegramScan('telegram_scan'),
  metadata('metadata'),
  artwork('artwork'),
  lyrics('lyrics'),
  translation('translation'),
  background('background');

  const ApplicationJobKind(this.wire);
  final String wire;
}

class ApplicationJobCancelled implements Exception {
  const ApplicationJobCancelled();
}

/// Dart provides I/O callbacks. Rust owns order, admission and lease validity.
class ApplicationJobs {
  ApplicationJobs._(this._application);
  final NativeApplication _application;
  final _pending = <int, _ApplicationJob>{};
  bool _scheduled = false;
  int get generation => _application.generation;
  Stream<NativeApplicationEvent> get events => _application.events;

  Map<String, dynamic>? translationBatches(
    String provider,
    List<int> lengths,
  ) => _application.query({
    'op': 'translation_batches',
    'provider': provider,
    'lengths': lengths,
  });

  Future<T> run<T>(
    ApplicationJobKind kind,
    Future<T> Function() operation, {
    bool Function()? active,
  }) async {
    if (_application._closed || active?.call() == false) {
      throw const ApplicationJobCancelled();
    }
    if (!_application.supportsProduction) return operation();

    final generation = _application.generation;
    final created = _application.command({
      'op': 'start_job',
      'request': {'kind': 'adapter', 'service': kind.wire},
    });
    if (created == null) throw StateError('Could not queue application work.');
    final id = created['id'] as int;
    final result = Completer<T>();
    bool current() =>
        !_application._closed &&
        _application.generation == generation &&
        active?.call() != false;
    void cancel() {
      if (!result.isCompleted) {
        result.completeError(const ApplicationJobCancelled());
      }
    }

    _pending[id] = _ApplicationJob(cancel, (lease) async {
      var success = false;
      try {
        if (!current()) throw const ApplicationJobCancelled();
        final value = await operation();
        if (!current()) throw const ApplicationJobCancelled();
        success = true;
        if (!result.isCompleted) result.complete(value);
      } catch (error, stack) {
        if (!result.isCompleted) result.completeError(error, stack);
      } finally {
        _pending.remove(id);
        _application.command({
          'op': 'finish_job',
          'id': id,
          'lease': lease,
          'outcome': {'status': success ? 'success' : 'failed'},
        }, generation: generation);
        _schedule();
      }
    });
    _schedule();
    return result.future;
  }

  void _schedule() {
    if (_application._closed || _scheduled || _pending.isEmpty) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      _dispatch();
    });
  }

  void _dispatch() {
    if (_application._closed || _pending.isEmpty) return;
    final generation = _application.generation;
    final response = _application.command({'op': 'claim_jobs', 'limit': 8});
    if (response == null) {
      _invalidate();
      return;
    }
    for (final entry
        in (response['jobs'] as List).cast<Map<String, dynamic>>()) {
      final id = entry['id'] as int;
      final lease = entry['lease'] as int;
      final pending = _pending[id];
      if (pending != null) {
        unawaited(pending.run(lease));
      } else {
        _application.command({
          'op': 'finish_job',
          'id': id,
          'lease': lease,
          'outcome': {'status': 'failed'},
        }, generation: generation);
      }
    }
  }

  void _invalidate() {
    final pending = _pending.values.toList();
    _pending.clear();
    for (final job in pending) {
      job.cancel();
    }
  }
}

class _ApplicationJob {
  const _ApplicationJob(this.cancel, this.run);
  final void Function() cancel;
  final Future<void> Function(int lease) run;
}
