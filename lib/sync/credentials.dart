part of 'controller.dart';

extension CredentialSync on SyncController {
  String? get credentialCode => _account?.data['credentialLinked'] == true
      ? _account?.data['credentialCode'] as String?
      : null;

  Future<String> linkCredentials({String? code}) async {
    final user = _account;
    if (user == null || !signedIn) {
      throw const FormatException(
        'Sign in before linking encrypted credentials.',
      );
    }
    final existing = credentialCode;
    if (existing != null) return existing;
    final key =
        code?.trim().toLowerCase() ??
        user.data['credentialCode'] as String? ??
        newSyncKey();
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(key)) {
      throw const FormatException(
        'Enter the 64-character credential sync code.',
      );
    }
    final scope = _scope(user);
    if (deepL?.boundScope case final String owner when owner != scope) {
      throw const FormatException(
        'The DeepL vault is already linked to another Auralis account.',
      );
    }
    // Keep the candidate in the platform vault before registering its
    // fingerprint. An interrupted response can be retried with the same key.
    user.data['credentialCode'] = key;
    await _saveAccounts();
    final cipher = CredentialCipher(key, scope);
    await accountRequest(
      '/v1/account/sync-key',
      method: 'PUT',
      data: {'fingerprint': cipher.digest('pairing')},
    );
    if (!identical(user, _account)) {
      throw const FormatException('The active account changed.');
    }
    await deepL?.bindSyncScope(scope);
    user.data['credentialLinked'] = true;
    try {
      await _saveAccounts();
    } catch (_) {
      user.data.remove('credentialLinked');
      rethrow;
    }
    await _captureCredentials(_generation);
    await settings.save();
    await sync();
    await _applyCredentials(document, _generation);
    await settings.save();
    return key;
  }

  CredentialCipher? get _credentialCipher {
    final user = _account, code = credentialCode;
    if (user == null || code == null) return null;
    final scope = _scope(user);
    if (deepL?.boundScope != scope) return null;
    return CredentialCipher(code, scope);
  }

  Map<String, Object> _credentialFields(CredentialCipher cipher) {
    final fields = <String, Object>{};
    final entries = deepL!.syncConfiguration;
    for (final entry in entries) {
      final id = cipher.digest('key:${entry['secret']}');
      fields[id] = {
        'id': id,
        'label': entry['label'],
        'secret': entry['secret'],
      };
      if (entry['selected'] == true) fields['selected'] = id;
    }
    return fields;
  }

  Future<void> _captureCredentials(int generation) async {
    final cipher = _credentialCipher;
    if (cipher == null || deepL == null) return;
    await deepL!.load();
    final doc = document;
    final fields = _credentialFields(cipher);
    for (final entry in deepL!.syncUsage.entries) {
      final key = cipher.digest('key:${entry.key}');
      fields['usage:$key:${doc.device}'] = entry.value;
    }
    final previous = doc.state['credentialObserved'] as Map? ?? const {};
    final first = !doc.state.containsKey('credentialObserved');
    final observed = <String, String>{};
    final sealed = <String, String>{};
    for (final entry in fields.entries) {
      final digest = cipher.digest(jsonEncode(entry.value));
      observed[entry.key] = digest;
      if (previous[entry.key] != digest) {
        sealed[entry.key] = await cipher.seal(entry.key, entry.value);
      }
    }
    if (_closed || _generation != generation) return;
    for (final entry in sealed.entries) {
      final parts = ['portable', 'credential', entry.key];
      if (first && doc.records.containsKey(SyncDocument.key(parts))) continue;
      doc.put(parts, entry.value, seed: first);
    }
    for (final id in previous.keys.cast<String>()) {
      if (!fields.containsKey(id)) {
        doc.put(['portable', 'credential', id], null);
      }
    }
    doc.state['credentialObserved'] = observed;
    doc.state['dirty'] = doc.dirty.toList();
  }

  Future<void> _applyCredentials(SyncDocument doc, int generation) async {
    final cipher = _credentialCipher;
    final api = deepL;
    if (cipher == null || api == null) return;
    final before = jsonEncode(api.syncConfiguration);
    final records = <String, Map<String, dynamic>>{};
    final usage = <String, Map<String, int>>{};
    String? selected;
    for (final (_, id, value) in doc.portable(
      doc.records.keys.where(
        (key) => key.startsWith('["portable","credential",'),
      ),
    )) {
      if (value is! String) continue;
      final clear = await cipher.open(id, value);
      if (id == 'selected') {
        if (clear is String) selected = clear;
      } else if (id.startsWith('usage:') && clear is Map) {
        final parts = id.split(':');
        if (parts.length != 3 || parts.last == doc.device) continue;
        final current = usage.putIfAbsent(parts[1], () => {});
        for (final name in [
          'billed',
          'submittedCharacters',
          'requests',
          'translatedSegments',
        ]) {
          final amount = clear[name];
          if (amount is int && amount >= 0 && amount <= (1 << 42)) {
            current[name] = (current[name] ?? 0) + amount;
          }
        }
      } else if (clear is Map<String, dynamic>) {
        records[id] = clear;
      }
    }
    if (_closed || generation != _generation) return;
    if (records.length > DeepLApi.maxKeys) {
      credentialError = 'The combined devices have more than 10 DeepL keys. Remove unused keys on a device and sync again.';
      return;
    }
    if (await api.applySyncConfiguration(
      records.values,
      selected: records[selected]?['secret'] as String?,
      ifUnchanged: before,
    )) {
      api.applySharedUsage({
        for (final entry in records.entries)
          if (entry.value['secret'] is String && usage.containsKey(entry.key))
            entry.value['secret'] as String: usage[entry.key]!,
      });
      final observed = Map<String, dynamic>.from(
        doc.state['credentialObserved'] as Map? ?? {},
      )..removeWhere((id, _) => !id.startsWith('usage:'));
      observed.addAll({
        for (final entry in _credentialFields(cipher).entries)
          entry.key: cipher.digest(jsonEncode(entry.value)),
      });
      doc.state['credentialObserved'] = observed;
      credentialError = null;
    } else {
      _again = true;
    }
  }
}
