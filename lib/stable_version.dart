class StableVersion implements Comparable<StableVersion> {
  StableVersion(this.major, this.minor, this.patch);
  final int major, minor, patch;
  static final _pattern = RegExp(
    r'^v?(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$',
  );

  static StableVersion parse(String value) =>
      tryParse(value) ??
      (throw const FormatException('Stable version required'));

  static StableVersion? tryParse(Object? value) {
    if (value is! String) return null;
    final match = _pattern.firstMatch(value);
    if (match == null) return null;
    final major = int.tryParse(match[1]!);
    final minor = int.tryParse(match[2]!);
    final patch = int.tryParse(match[3]!);
    if (major == null || minor == null || patch == null) return null;
    return StableVersion(major, minor, patch);
  }

  @override
  int compareTo(StableVersion other) {
    for (final pair in [
      (major, other.major),
      (minor, other.minor),
      (patch, other.patch),
    ]) {
      final compared = pair.$1.compareTo(pair.$2);
      if (compared != 0) return compared;
    }
    return 0;
  }

  @override
  String toString() => '$major.$minor.$patch';
}
