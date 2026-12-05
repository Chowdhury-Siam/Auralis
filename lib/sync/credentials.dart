part of 'controller.dart';

extension CredentialSync on SyncController {
  bool get credentialSyncReady =>
      _account?.data['credentialManaged'] == true && _credentialCipher != null;

  Future<void> _selectCredentialVault(SyncAccount user) async {
    try {
      await deepL?.useSyncScope(_scope(user));
      if (credentialSyncReady) document.state['retryCredentials'] = true;
    } catch (_) {
      // Keep the account usable. Credential sync will retry opening its vault.
    }
  }

  Future<void> _ensureCredentialSync(int generation) async {
    final user = _account, api = deepL;
    if (user == null ||
        api == null ||
        credentialSyncReady ||
        (_credentialRetryAfter?.isAfter(DateTime.now()) ?? false)) {
      return;
    }
    bool active() => !_closed && generation == _generation;

    try {
      final scope = _scope(user);
      await api.useSyncScope(scope);
      if (!active()) return;
      final existing = user.data['credentialCode'];
      final reply = await accountRequest(
        '/v1/account/sync-key',
        endpoint: user.url,
        token: user.token,
        data: {'code': existing ?? newSyncKey(), 'scope': scope},
      );
      if (!active()) return;
      credentialWorkerUpdateNeeded = false;
      if (reply['status'] == 'migrationPending') {
        credentialError = 'Open the updated Auralis app on a previously linked device once to move its encrypted DeepL keys.';
        _credentialRetryAfter = DateTime.now().add(const Duration(seconds: 10));
        return;
      }
      if (reply['status'] == 'differentWorkerUrl') {
        credentialError =
            'Use the same Worker URL as your other devices to sync DeepL keys.';
        _credentialRetryAfter = DateTime.now().add(const Duration(seconds: 30));
        return;
      }
      final code = reply['code'];
      if (reply['status'] != 'ready' ||
          code is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(code) ||
          user.data['credentialLinked'] == true && existing != code) {
        throw const FormatException('Invalid credential sync key.');
      }
      final previous = Map<String, dynamic>.of(user.data);
      user.data.addAll({
        'credentialCode': code,
        'credentialLinked': true,
        'credentialManaged': true,
      });
      try {
        await _saveAccounts();
      } catch (_) {
        user.data
          ..clear()
          ..addAll(previous);
        rethrow;
      }
      if (!active()) return;
      document.state['retryCredentials'] = true;
      credentialError = null;
    } catch (failure) {
      if (!active()) return;
      if (failure case _AccountRequestFailure(statusCode: 404 || 405)) {
        credentialWorkerUpdateNeeded = true;
        credentialError = user.admin
            ? 'Update the sync Worker to enable encrypted DeepL key sync.'
            : 'Ask the Worker owner to update it for encrypted DeepL key sync.';
      } else {
        credentialError = 'DeepL key sync is pending. Auralis will retry.';
      }
      _credentialRetryAfter = DateTime.now().add(const Duration(seconds: 30));
    }
  }

  CredentialCipher? get _credentialCipher {
    final user = _account;
    if (user == null || user.data['credentialLinked'] != true) return null;
    final code = user.data['credentialCode'];
    final scope = _scope(user);
    if (code is! String || deepL?.boundScope != scope) return null;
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

  Future<void> _tryApplyCredentials(SyncDocument doc, int generation) async {
    if (_credentialCipher == null) return;
    try {
      if (await _applyCredentials(doc, generation)) {
        doc.state.remove('retryCredentials');
      } else {
        doc.state['retryCredentials'] = true;
      }
    } catch (_) {
      if (_closed || generation != _generation) return;
      credentialError = 'Encrypted DeepL keys could not be applied. Auralis will retry.';
      doc.state['retryCredentials'] = true;
    }
  }

  Future<bool> _applyCredentials(SyncDocument doc, int generation) async {
    final cipher = _credentialCipher;
    final api = deepL;
    if (cipher == null || api == null) return false;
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
    if (_closed || generation != _generation) return false;
    if (records.length > DeepLApi.maxKeys) {
      credentialError = 'The combined devices have more than 10 DeepL keys. Remove unused keys on a device and sync again.';
      return true;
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
      return true;
    }
    _again = true;
    return false;
  }
}
