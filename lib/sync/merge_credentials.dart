import 'dart:convert';

import 'package:crypto/crypto.dart' as digest;
import 'package:cryptography/cryptography.dart';

import '../deepl_api.dart';
import 'merge_replica.dart';

class MergeCredentials {
  MergeCredentials(this.api, this.key);

  final DeepLApi api;
  final List<int> key;
  static final _cipher = AesGcm.with256bits();

  static Future<List<int>> derive(String passphrase, String userId) async {
    final secret =
        await Pbkdf2(
          macAlgorithm: Hmac.sha256(),
          iterations: 210000,
          bits: 256,
        ).deriveKey(
          secretKey: SecretKey(utf8.encode(passphrase)),
          nonce: utf8.encode('auralis/deepl/v1/$userId'),
        );
    return secret.extractBytes();
  }

  String _credentialId(String secret) => base64UrlEncode(
    digest.Hmac(
      digest.sha256,
      key,
    ).convert(utf8.encode('auralis/deepl/id/$secret')).bytes,
  ).replaceAll('=', '');

  Future<String> _seal(String id, Json value) async {
    final box = await _cipher.encrypt(
      utf8.encode(jsonEncode(value)),
      secretKey: SecretKey(key),
      aad: utf8.encode('auralis/deepl/record/$id'),
    );
    return base64UrlEncode(box.concatenation());
  }

  Future<Json> _open(MergeField field) async {
    final id = field.path[1];
    final box = SecretBox.fromConcatenation(
      base64Url.decode(field.value as String),
      nonceLength: 12,
      macLength: 16,
    );
    final bytes = await _cipher.decrypt(
      box,
      secretKey: SecretKey(key),
      aad: utf8.encode('auralis/deepl/record/$id'),
    );
    final data = jsonDecode(utf8.decode(bytes));
    if (data is! Json ||
        data.length != 2 ||
        data['secret'] is! String ||
        data['label'] is! String ||
        _credentialId(data['secret'] as String) != id) {
      throw const FormatException('Invalid encrypted API key record.');
    }
    return data;
  }

  static String _protectedLabel(Json value) =>
      jsonEncode([value['secret'], value['label']]);

  Future<void> capture(MergeReplica replica) async {
    final proof = MergeField([
      'credentialProof',
      'key',
    ], _credentialId('verification'));
    final known = replica.records[proof.id];
    if (known == null) {
      replica.edit(proof, seed: true);
    } else if (known.value != proof.value) {
      throw const FormatException(
        'The API key sync passphrase does not match this account.',
      );
    }
    final snapshot = api.syncConfiguration;
    final current = <String>{};
    final edits = <MergeField>[];
    String? chosen;
    for (final entry in snapshot) {
      final secret = entry['secret'] as String;
      final id = _credentialId(secret);
      final path = ['credential', id];
      final fieldId = MergeField(path, null).id;
      current.add(fieldId);
      if (entry['selected'] == true) chosen = id;
      final previous = replica.records[fieldId];
      final same =
          previous != null &&
          _protectedLabel(await _open(previous)) == _protectedLabel(entry);
      if (!same) {
        edits.add(
          MergeField(
            path,
            await _seal(id, {'secret': secret, 'label': entry['label']}),
          ),
        );
      }
    }
    if (jsonEncode(api.syncConfiguration) != jsonEncode(snapshot)) return;
    final initial = !replica.observed.containsKey('credential-initialized');
    final missing = replica.records.values
        .where(
          (field) =>
              field.domain == 'credential' && !current.contains(field.id),
        )
        .toList();
    for (final field in missing) {
      if (replica.observed.containsKey(field.id)) {
        replica.edit(field, deleted: true);
      }
    }
    for (final field in edits) {
      replica.edit(field, seed: initial);
    }
    final choice = MergeField(['credentialChoice', 'selected'], chosen);
    if (replica.records[choice.id]?.value != chosen &&
        (!initial || chosen != null)) {
      replica.edit(choice, seed: initial);
    }
    _markObserved(replica);
  }

  Future<void> apply(
    MergeReplica next,
    MergeReplica previous,
    Set<String> affected,
  ) async {
    final proof = next.records[MergeField(['credentialProof', 'key'], null).id];
    if (proof != null && proof.value != _credentialId('verification')) {
      throw const FormatException(
        'The API key sync passphrase does not match this account.',
      );
    }
    if (!affected.any(
      (id) => const {
        'credential',
        'credentialChoice',
      }.contains((next.records[id] ?? previous.records[id])?.domain),
    )) {
      return;
    }
    final snapshot = api.syncConfiguration;
    final upserts = <Json>[];
    final removals = <String>{};
    for (final id in affected) {
      final field = next.records[id] ?? previous.records[id];
      if (field?.domain != 'credential') continue;
      final old = previous.records[id];
      final changed = next.records[id];
      if (changed == null) {
        if (old != null) removals.add((await _open(old))['secret'] as String);
      } else {
        final data = await _open(changed);
        upserts.add({
          ...data,
          'id': digest.sha256
              .convert(utf8.encode(data['secret'] as String))
              .toString(),
        });
      }
    }
    final choiceId = next
        .records[MergeField(['credentialChoice', 'selected'], null).id]
        ?.value;
    final choice = choiceId is String
        ? next.records[MergeField(['credential', choiceId], null).id]
        : null;
    final selected = choice == null
        ? null
        : (await _open(choice))['secret'] as String;
    final applied = await api.applySyncConfiguration(
      upserts,
      selected: selected,
      removed: removals,
      ifUnchanged: jsonEncode(snapshot),
    );
    if (!applied) {
      throw const FormatException(
        'API keys changed during sync. Retrying is safe.',
      );
    }
    _markObserved(next);
  }

  void _markObserved(MergeReplica replica) {
    replica.observed['credential-initialized'] = 'yes';
    final ids = api.syncConfiguration
        .map(
          (entry) => MergeField([
            'credential',
            _credentialId(entry['secret'] as String),
          ], null).id,
        )
        .toSet();
    replica.observed.removeWhere(
      (id, type) => type == 'credential' && !ids.contains(id),
    );
    for (final id in ids) {
      replica.observed[id] = 'credential';
    }
  }
}
