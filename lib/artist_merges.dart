/// Ordered display aliases. The original artist, album and track identity stay
/// in the media library, so edits and undo never rewrite media or statistics.
class ArtistMerges {
  ArtistMerges(this.operations);

  static const domain = 'artistMerge';
  static final operationId = RegExp(r'^\d{16}-[a-f0-9]{16}$');
  // Up to 41 names × 200 UTF-16 units × six JSON escape bytes.
  static const maxSyncBytes = 52 * 1024;
  final Map<String, dynamic> operations;

  static String key(String name) => name.trim().toLowerCase();

  static bool valid(Object? value) =>
      value is Map &&
      value['target'] is String &&
      (value['target'] as String).trim().isNotEmpty &&
      (value['target'] as String).length <= 200 &&
      value['aliases'] is List &&
      (value['aliases'] as List).isNotEmpty &&
      (value['aliases'] as List).length <= 40 &&
      (value['aliases'] as List).every(
        (alias) =>
            alias is String && alias.trim().isNotEmpty && alias.length <= 200,
      );

  Map<String, String> resolve() {
    final names = <String, String>{};
    final ids = operations.keys.toList()..sort();
    for (final id in ids) {
      final operation = operations[id];
      if (!valid(operation)) continue;
      final target = operation['target'] as String;
      final aliases = {
        key(target),
        ...(operation['aliases'] as List).cast<String>().map(key),
      };
      final groups = {
        ...aliases,
        for (final alias in aliases)
          if (names[alias] case final String name) key(name),
      };
      for (final entry in names.entries.toList()) {
        if (groups.contains(key(entry.value))) names[entry.key] = target;
      }
      for (final alias in aliases) {
        names[alias] = target;
      }
    }
    return names;
  }

  static String rawName(String value) =>
      value.trim().isEmpty ? 'Unknown artist' : value.trim();
}
