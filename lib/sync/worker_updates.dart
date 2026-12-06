import 'package:flutter/foundation.dart';

import '../storage.dart';
import 'worker_deployment.dart';

class WorkerUpdates extends ChangeNotifier {
  WorkerUpdates({
    required this.vault,
    required this.appVersion,
    WorkerDeploymentService? service,
  }) : _service = service ?? WorkerDeploymentService();

  final SecretVault vault;
  final String appVersion;
  final WorkerDeploymentService _service;
  WorkerUpdateTarget? _target;
  Future<void>? _running;
  bool _disposed = false, failed = false;
  bool get busy => _running != null;
  Uri? get backend => _target?.backend;
  String? message;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> restore() async {
    try {
      final saved = await vault.read();
      if (_disposed || _target != null || saved.isEmpty) return;
      _target = WorkerUpdateTarget.stored(saved);
      await update();
    } catch (_) {
      failed = true;
      message = 'Saved Worker update settings could not be restored.';
      _notify();
    }
  }

  Future<void> update({WorkerUpdateTarget? target, bool remember = false}) {
    if (_disposed) return Future.value();
    final chosen = target ?? _target;
    if (chosen == null) return Future.value();
    final running = _running;
    if (running != null) return running;
    _running =
        Future<void>.microtask(() async {
          failed = false;
          try {
            var unchanged = false;
            await _service.update(
              chosen,
              appVersion: appVersion,
              onProgress: (stage) {
                message = '${stage.label}…';
                _notify();
              },
              onVerified: remember ? () => save(chosen) : null,
              onUnchanged: () => unchanged = true,
            );
            message = unchanged
                ? 'The Worker is up to date.'
                : 'The Worker update is ready.';
          } catch (error) {
            failed = true;
            message = error is WorkerDeploymentException ? error.message : 'Could not update the Worker. Check the connection and try again.';
          }
        }).whenComplete(() {
          _running = null;
          _notify();
        });
    _notify();
    return _running!;
  }

  Future<void> save(WorkerUpdateTarget target) async {
    await vault.write(target.toJson());
    _target = target;
    _notify();
  }

  Future<void> forget() async {
    if (busy || _disposed) return;
    await vault.write({});
    _target = null;
    failed = false;
    message = null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
