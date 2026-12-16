part of 'core.dart';

T? _applicationBinding<T>(T Function(DynamicLibrary) bind) {
  final core = NativeCore.instance;
  if (core == null) return null;
  try {
    return bind(core._library);
  } on ArgumentError {
    return null;
  }
}

typedef _RestoreQueue = Int32 Function(
  Pointer<Uint32>,
  Size,
  Pointer<Uint32>,
  Size,
  Pointer<Uint32>,
);
typedef _RestoreQueueDart = int Function(
  Pointer<Uint32>,
  int,
  Pointer<Uint32>,
  int,
  Pointer<Uint32>,
);
typedef _RoomPosition = Int64 Function(Int64, Int64, Int64, Int64, Uint32);
typedef _RoomCorrection = Uint32 Function(Int64, Int64, Int64, Int64, Uint32);
typedef _RoomPolicyDart = int Function(int, int, int, int, int);
typedef _SyncConflict = Uint32 Function(Int64, Int64, Uint32);
typedef _SyncConflictDart = int Function(int, int, int);

final _restoreQueue = _applicationBinding(
  (lib) => lib.lookupFunction<_RestoreQueue, _RestoreQueueDart>(
    'auralis_queue_restore',
  ),
);
final _roomPosition = _applicationBinding(
  (lib) => lib.lookupFunction<_RoomPosition, _RoomPolicyDart>(
    'auralis_room_position',
    isLeaf: true,
  ),
);
final _roomCorrection = _applicationBinding(
  (lib) => lib.lookupFunction<_RoomCorrection, _RoomPolicyDart>(
    'auralis_room_correction',
    isLeaf: true,
  ),
);
final _syncConflict = _applicationBinding(
  (lib) => lib.lookupFunction<_SyncConflict, _SyncConflictDart>(
    'auralis_sync_keep_local',
    isLeaf: true,
  ),
);

/// Match saved queue occurrences by identity, then retain unmatched entries
/// in their current order. The host retains Track objects and playback state.
List<T> restoreQueueOrder<T extends Object>(List<T> current, List<T> saved) {
  if (saved.isEmpty || current.length < 2) return current;
  final restore = _restoreQueue;
  if (restore != null &&
      current.length >= 128 &&
      current.length <= 250000 &&
      saved.length <= 250000) {
    final result = using((arena) {
      final now = arena<Uint32>(current.length);
      final before = arena<Uint32>(saved.length);
      final order = arena<Uint32>(current.length);
      final currentSlots = now.asTypedList(current.length);
      final savedSlots = before.asTypedList(saved.length);
      final ids = Map<T, int>.identity();
      for (var i = 0; i < current.length; i++) {
        currentSlots[i] = ids.putIfAbsent(current[i], () => ids.length + 1);
      }
      for (var i = 0; i < saved.length; i++) {
        savedSlots[i] = ids[saved[i]] ?? 0;
      }
      if (restore(now, current.length, before, saved.length, order) != 1) {
        return null;
      }
      return [
        for (final index in order.asTypedList(current.length)) current[index],
      ];
    });
    if (result != null) return result;
  }

  final positions = Map<T, List<int>>.identity();
  final matched = Uint8List(current.length);
  final result = <T>[];
  for (var i = current.length - 1; i >= 0; i--) {
    positions.putIfAbsent(current[i], () => []).add(i);
  }
  for (final item in saved) {
    final slots = positions[item];
    if (slots == null || slots.isEmpty) continue;
    final slot = slots.removeLast();
    matched[slot] = 1;
    result.add(current[slot]);
  }
  for (var i = 0; i < current.length; i++) {
    if (matched[i] == 0) result.add(current[i]);
  }
  return result;
}

Duration roomPlaybackPosition(
  int position,
  int updatedAt,
  int now,
  Duration duration, {
  required bool playing,
}) {
  if (duration > Duration.zero && duration.inMilliseconds == 0) {
    return Duration.zero;
  }
  const day = 86400000;
  return Duration(
    milliseconds:
        _roomPosition?.call(
          position,
          updatedAt,
          now,
          duration.inMilliseconds,
          playing ? 1 : 0,
        ) ??
        (position + (playing ? (now - updatedAt).clamp(0, day) : 0)).clamp(
          0,
          duration > Duration.zero ? duration.inMilliseconds : day,
        ),
  );
}

enum RoomCorrection { none, drift, completed }

RoomCorrection roomPlaybackCorrection(
  Duration position,
  Duration target,
  Duration duration,
  int elapsed, {
  required bool changed,
  required bool buffering,
  required bool completed,
}) {
  final correct = _roomCorrection;
  if (correct != null) {
    final flags = (changed ? 1 : 0) | (buffering ? 2 : 0) | (completed ? 4 : 0);
    return RoomCorrection.values[correct(
      position.inMicroseconds,
      target.inMicroseconds,
      (duration - target).inMicroseconds,
      elapsed,
      flags,
    )];
  }
  if (!buffering &&
      !completed &&
      (changed || elapsed >= 2000) &&
      (position - target).inMilliseconds.abs() > (changed ? 180 : 650)) {
    return RoomCorrection.drift;
  }
  return completed &&
          changed &&
          duration - target > const Duration(milliseconds: 500)
      ? RoomCorrection.completed
      : RoomCorrection.none;
}

bool keepLocalSyncEdit(
  int localTime,
  int remoteTime, {
  required bool seed,
  required bool sameDevice,
  required bool remoteDeleted,
  required bool localDeleted,
  required bool deviceAfterActor,
}) {
  final resolve = _syncConflict;
  if (resolve != null) {
    final flags =
        (seed ? 1 : 0) |
        (sameDevice ? 2 : 0) |
        (remoteDeleted ? 4 : 0) |
        (localDeleted ? 8 : 0) |
        (deviceAfterActor ? 16 : 0);
    return resolve(localTime, remoteTime, flags) == 1;
  }
  return !seed &&
      (sameDevice ||
          (!remoteDeleted &&
              (localDeleted ||
                  localTime > remoteTime ||
                  (localTime == remoteTime && deviceAfterActor))));
}
