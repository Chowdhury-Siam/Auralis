import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

typedef Json = Map<String, dynamic>;

String mergeId(Object value) =>
    base64UrlEncode(sha256.convert(utf8.encode(jsonEncode(value))).bytes)
        .replaceAll('=', '');

String mergeNonce() {
  final random = Random.secure();
  return base64UrlEncode(List.generate(24, (_) => random.nextInt(256)));
}

final portableTrack = RegExp(r'^(?:-?\d{1,19}:\d{1,19}|media:[a-f0-9]{64})$');

const counterDomains = {'listenTrack', 'listenDay', 'watch', 'watchDay'};

class MergeField {
  MergeField(this.path, this.value);

  factory MergeField.parse(Object? raw) {
    if (raw is! List || raw.length != 2 || raw.first is! List) {
      throw const FormatException('Invalid sync record.');
    }
    final path = raw.first as List;
    if (path.length < 2 ||
        path.length > 4 ||
        path.any(
          (part) => part is! String || part.isEmpty || part.length > 220,
        )) {
      throw const FormatException('Invalid sync record path.');
    }
    return MergeField(path.cast<String>(), raw.last);
  }

  final List<String> path;
  final Object? value;
  String get domain => path.first;
  bool get favorite => domain == 'favorite';
  late final String id = favorite
      ? 'favorites:${path[1]}'
      : 'merge:${mergeId(path)}';
  Object toJson() => [path, value];
  late final String fingerprint = mergeId(toJson());
}

class MergeEdit {
  MergeEdit(
    this.field,
    this.time, {
    this.deleted = false,
    this.seed = false,
    String? opId,
  }) : opId = opId ?? mergeNonce();

  factory MergeEdit.parse(Object? raw) {
    if (raw is! List ||
        raw.length != 5 ||
        raw[1] is! int ||
        raw[2] is! bool ||
        raw[3] is! bool ||
        raw[4] is! String) {
      throw const FormatException('Invalid queued sync operation.');
    }
    return MergeEdit(
      MergeField.parse(raw[0]),
      raw[1] as int,
      deleted: raw[2] as bool,
      seed: raw[3] as bool,
      opId: raw[4] as String,
    );
  }

  final MergeField field;
  final int time;
  final bool deleted, seed;
  final String opId;
  Object toJson() => [field.toJson(), time, deleted, seed, opId];

  Json request(int version) => {
    'operationId': opId,
    'entityType': field.favorite ? 'favorites' : 'merge',
    'entityId': field.id.split(':').skip(1).join(':'),
    'operation': deleted ? 'delete' : 'upsert',
    'baseVersion': version,
    'clientUpdatedAt': time,
    'payload': field.favorite
        ? (deleted ? null : {'mediaId': field.path[1], 'favorite': true})
        : {
            'path': field.path,
            'editedAt': time,
            if (!deleted) 'value': field.value,
          },
  };
}

class MergeReplica {
  MergeReplica({required this.account, required this.device});
  factory MergeReplica.parse(Json raw) {
    final result = MergeReplica(
      account: raw['account'] as String,
      device: raw['device'] as String,
    );
    result.cursor = raw['cursor'] as int;
    result.clock = raw['clock'] as int;
    result.records.addEntries(
      (raw['records'] as Map<String, dynamic>).entries.map(
        (entry) => MapEntry(entry.key, MergeField.parse(entry.value)),
      ),
    );
    result.pending.addEntries(
      (raw['pending'] as Map<String, dynamic>).entries.map(
        (entry) => MapEntry(entry.key, MergeEdit.parse(entry.value)),
      ),
    );
    result.versions.addAll(
      (raw['versions'] as Map<String, dynamic>).cast<String, int>(),
    );
    result.observed.addAll(
      (raw['observed'] as Map<String, dynamic>).cast<String, String>(),
    );
    result.playlistIds.addAll(
      (raw['playlistIds'] as Map<String, dynamic>).cast<String, String>(),
    );
    result.listeningView.addAll(
      (raw['listeningView'] as Map<String, dynamic>)
          .cast<String, List<dynamic>>(),
    );
    return result;
  }

  final String account, device;
  int cursor = 0, clock = 0;
  final records = <String, MergeField>{};
  final pending = <String, MergeEdit>{};
  final versions = <String, int>{};
  final observed = <String, String>{};
  final playlistIds = <String, String>{};
  final listeningView = <String, List<dynamic>>{};

  Json toJson() => {
    'account': account,
    'device': device,
    'cursor': cursor,
    'clock': clock,
    'records': records.map((id, record) => MapEntry(id, record.toJson())),
    'pending': pending.map((id, edit) => MapEntry(id, edit.toJson())),
    'versions': versions,
    'observed': observed,
    'playlistIds': playlistIds,
    'listeningView': listeningView,
  };

  MergeReplica copy() => MergeReplica(account: account, device: device)
    ..cursor = cursor
    ..clock = clock
    ..records.addAll(records)
    ..pending.addAll(pending)
    ..versions.addAll(versions)
    ..observed.addAll(observed)
    ..playlistIds.addAll(playlistIds)
    ..listeningView.addAll(listeningView);

  void edit(MergeField field, {bool deleted = false, bool seed = false}) {
    final id = field.id;
    if (deleted && !records.containsKey(id)) return;
    if (deleted) {
      records.remove(id);
    } else {
      records[id] = field;
    }
    clock = max(clock + 1, DateTime.now().millisecondsSinceEpoch);
    pending[id] = MergeEdit(field, clock, deleted: deleted, seed: seed);
  }

  // Apply only complete pages. The receiver works on a copy and publishes the
  // cursor, records and queued changes in the same local settings write.
  Set<String> receive(Json page, void Function(MergeField, bool) validate) {
    final list = page['changes'];
    final end = page['cursor'];
    final more = page['hasMore'];
    if (page['ok'] != true ||
        list is! List ||
        list.length > 25 ||
        end is! int ||
        more is! bool ||
        (list.isEmpty && more)) {
      throw const FormatException('Invalid sync page.');
    }
    final affected = <String>{};
    for (final raw in list) {
      if (raw is! Json) throw const FormatException('Invalid sync change.');
      final sequence = raw['sequence'], version = raw['version'];
      final actor = raw['deviceId'], opId = raw['operationId'];
      final operation = raw['operation'];
      if (sequence is! int ||
          sequence <= cursor ||
          version is! int ||
          actor is! String ||
          opId is! String ||
          (operation != 'upsert' && operation != 'delete')) {
        throw const FormatException('Out-of-order sync change.');
      }
      final deleted = operation == 'delete';
      final payload = raw['payload'];
      final entityId = raw['entityId'];
      final entityType = raw['entityType'];
      final int time;
      final MergeField field;
      if (entityType == 'favorites' &&
          entityId is String &&
          portableTrack.hasMatch(entityId)) {
        if (deleted
            ? payload != null
            : payload is! Json ||
                  payload['mediaId'] != entityId ||
                  payload['favorite'] != true) {
          throw const FormatException('Invalid favorite change.');
        }
        field = MergeField(['favorite', entityId], true);
        final changed = raw['changedAt'];
        if (changed is! int || changed < 0) {
          throw const FormatException('Invalid change timestamp.');
        }
        time = changed;
      } else if (entityType == 'merge' &&
          payload is Json &&
          payload.containsKey('value') != deleted &&
          payload['editedAt'] is int) {
        field = MergeField.parse([payload['path'], payload['value']]);
        time = payload['editedAt'] as int;
        if (field.id != 'merge:$entityId' || time <= 0) {
          throw const FormatException('Invalid sync record identity.');
        }
      } else {
        throw const FormatException('Unsupported sync change.');
      }
      validate(field, deleted);
      final id = field.id;
      if (version != (versions[id] ?? 0) + 1) {
        throw const FormatException('Missing or outdated sync record version.');
      }
      cursor = sequence;
      versions[id] = version;
      final local = pending[id];
      if (local != null && local.opId != opId) {
        if (counterDomains.contains(field.domain) && !deleted) {
          final combined = _maxCounter(field, local.field);
          if (combined.fingerprint != field.fingerprint) {
            records[id] = combined;
            pending[id] = MergeEdit(combined, local.time);
            affected.add(id);
            continue;
          }
        } else if (!local.seed &&
            (actor == device ||
                (!deleted &&
                    (local.deleted ||
                        local.time > time ||
                        (local.time == time &&
                            device.compareTo(actor) > 0))))) {
          pending[id] = MergeEdit(
            local.field,
            local.time,
            deleted: local.deleted,
          );
          continue;
        }
      }
      pending.remove(id);
      if (deleted) {
        records.remove(id);
      } else {
        records[id] = field;
      }
      affected.add(id);
    }
    if (cursor != end) throw const FormatException('Invalid sync cursor.');
    return affected;
  }

  static MergeField _maxCounter(MergeField remote, MergeField local) {
    final a = remote.value as Json, b = local.value as Json;
    final labels =
        (a['lastListened'] as String? ?? '').compareTo(
              b['lastListened'] as String? ?? '',
            ) <
            0
        ? b
        : a;
    return MergeField(remote.path, {
      ...labels,
      'milliseconds': max(a['milliseconds'] as int, b['milliseconds'] as int),
      'plays': max(a['plays'] as int, b['plays'] as int),
    });
  }
}
