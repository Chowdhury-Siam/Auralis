#!/usr/bin/env bash
# Bundle the checksummed universal HDR frameworks used by media_kit_hdr.
set -euo pipefail
destination="${1:?Specify the app Frameworks directory}"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
archive="$scratch/mpv.tar.gz"
if [[ -n "${AURALIS_MACOS_MPV_ARCHIVE:-}" ]]; then
  digest="${AURALIS_MACOS_MPV_SHA256:?Supply the pinned SHA-256 for the native libmpv archive}"
  [[ "$digest" =~ ^[a-f0-9]{64}$ ]]
  if [[ "$AURALIS_MACOS_MPV_ARCHIVE" == https://* ]]; then
    curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
      --output "$archive" "$AURALIS_MACOS_MPV_ARCHIVE"
  else
    cp "$AURALIS_MACOS_MPV_ARCHIVE" "$archive"
  fi
else
  release=0.1.0
  package=media_kit_hdr_libs_macos
  curl --fail --silent --show-error --location --retry 3 --proto '=https' --proto-redir '=https' \
    "https://pub.dev/api/packages/$package/versions/$release" -o "$scratch/release.json"
  package_digest="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["archive_sha256"])' < "$scratch/release.json")"
  [[ "$package_digest" =~ ^[a-f0-9]{64}$ ]]
  curl --fail --silent --show-error --location --retry 3 --proto '=https' --proto-redir '=https' \
    "https://pub.dev/api/archives/$package-$release.tar.gz" -o "$scratch/manifest.tar.gz"
  printf '%s  %s\n' "$package_digest" "$scratch/manifest.tar.gz" | shasum -a 256 --check
  # Read only the two literal pins from the immutable package. Do not execute its Makefile.
  tar -xOzf "$scratch/manifest.tar.gz" macos/Makefile > "$scratch/Makefile"
  version="$(sed -nE 's/^MPV_XCFRAMEWORKS_VERSION[[:space:]]*[?:]?=[[:space:]]*([a-zA-Z0-9._-]+)[[:space:]]*$/\1/p' "$scratch/Makefile")"
  digest="$(sed -nE 's/^MPV_XCFRAMEWORKS_SHA256SUM[[:space:]]*[?:]?=[[:space:]]*([0-9a-f]{64})[[:space:]]*$/\1/p' "$scratch/Makefile")"
  [[ "$version" =~ ^[a-zA-Z0-9._-]+$ && "$digest" =~ ^[a-f0-9]{64}$ ]]
  curl --fail --silent --show-error --location --retry 3 --proto '=https' --proto-redir '=https' \
    "https://github.com/getmydia/libmpv-darwin-build/releases/download/$version/libmpv-xcframeworks_${version}_macos-universal-video-hdr.tar.gz" \
    --output "$archive"
fi
printf '%s  %s\n' "$digest" "$archive" | shasum -a 256 --check
tar -xzf "$archive" -C "$scratch"
while IFS= read -r -d '' framework; do
  ditto "$framework" "$destination/$(basename "$framework")"
done < <(find "$scratch" -type d -path '*.xcframework/macos-*/*.framework' -prune -print0)
test -f "$destination/Mpv.framework/Mpv"
# Ensure both the library and its Vulkan backend are present before packaging.
# The backend may be linked into Mpv rather than shipped as a separate framework.
LC_ALL=C grep -aq 'macvk' "$destination/Mpv.framework/Mpv"
LC_ALL=C grep -aq 'gpu-next' "$destination/Mpv.framework/Mpv"
