#!/usr/bin/env bash
# Use the same media-kit libmpv build as Flutter's Android runner.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
output=android/app/src/main/jniLibs/arm64-v8a/libmpv.so
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
jar="$scratch/mpv.jar"
curl --fail --silent --show-error --location --retry 3 --output "$jar" \
  https://github.com/media-kit/libmpv-android-video-build/releases/download/v1.1.7/default-arm64-v8a.jar
echo "4363dfa5d3d415b91c1f16f6fb90c3fe59a77dfd3f9b824d2b24b492d6b09df9  $jar" | sha256sum --check
unzip -p "$jar" lib/arm64-v8a/libmpv.so > "$scratch/libmpv.so"
test -s "$scratch/libmpv.so"
install -D -m 0644 "$scratch/libmpv.so" "$output"
