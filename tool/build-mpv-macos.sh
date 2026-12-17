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
  pins="$(python3 "$(dirname "${BASH_SOURCE[0]}")/read-mpv-macos-pins.py" "$scratch/Makefile")"
  digest="$(printf '%s\n' "$pins" | sed -n '1p')"
  version="$(printf '%s\n' "$pins" | sed -n '2p')"
  # Explicitly reject invalid digests. A missing tag uses checksum-only metadata
  # lookup below, never malformed /download// URLs.
  test "${#digest}" -eq 64
  # Release tags and asset filenames can differ by a leading "v", or an
  # asset may be renamed. Accept only the bytes pinned by the pub package.
  repository=https://github.com/getmydia/libmpv-darwin-build
  alternate="v$version"
  if [[ "$version" == v* ]]; then alternate="${version#v}"; fi
  download_verified() {
    local url="$1"
    echo "Fetching pinned HDR libmpv: $url" >&2
    rm -f "$archive"
    if curl --fail --silent --show-error --location --retry 3 --proto '=https' --proto-redir '=https' \
      --output "$archive" "$url" &&
      printf '%s  %s\n' "$digest" "$archive" | shasum -a 256 --check; then
      return 0
    fi
    rm -f "$archive"
    return 1
  }
  found=false
  if [[ -n "$version" ]]; then
  for tag in "$version" "$alternate"; do
    for filename_version in "$version" "$alternate"; do
      if download_verified "$repository/releases/download/$tag/libmpv-xcframeworks_${filename_version}_macos-universal-video-hdr.tar.gz"; then
        found=true
        break 2
      fi
    done
  done
  fi
  if [[ "$found" == false && -n "$version" ]]; then
    # Resolve renamed release assets using metadata, without accepting a
    # different build or executing the upstream Makefile.
    for tag in "$version" "$alternate"; do
      if ! curl --fail --silent --show-error --location --retry 3 --proto '=https' --proto-redir '=https' \
        -H 'Accept: application/vnd.github+json' \
        --output "$scratch/assets.json" "https://api.github.com/repos/getmydia/libmpv-darwin-build/releases/tags/$tag"; then
        continue
      fi
      python3 - "$scratch/assets.json" "$digest" "$repository/releases/download/" > "$scratch/urls" <<'PYASSETS'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as stream:
    release = json.load(stream)
digest = "sha256:" + sys.argv[2]
prefix = sys.argv[3]
for asset in release.get("assets", []):
    url = asset.get("browser_download_url", "")
    name = asset.get("name", "").lower()
    published = asset.get("digest")
    if not url.startswith(prefix) or any(c.isspace() for c in url):
        continue
    if published == digest or (
        not published and "macos" in name and "hdr" in name and name.endswith(".tar.gz")
    ):
        print(url)
PYASSETS
      while IFS= read -r url; do
        if download_verified "$url"; then
          found=true
          break
        fi
      done < "$scratch/urls"
      if [[ "$found" == true ]]; then break; fi
    done
  fi
  if [[ "$found" == false ]]; then
    # The release tag might not be a literal Makefile variable. Locate the
    # pinned bytes by exact SHA-256 across release metadata instead.
    for page in 1 2 3 4 5; do
      if ! curl --fail --silent --show-error --location --retry 2 --proto '=https' --proto-redir '=https' \
        -H 'Accept: application/vnd.github+json' \
        --output "$scratch/releases.json" "https://api.github.com/repos/getmydia/libmpv-darwin-build/releases?per_page=100&page=$page"; then
        break
      fi
      python3 - "$scratch/releases.json" "$digest" "$repository/releases/download/" > "$scratch/urls" <<'PYRELEASES'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as stream:
    releases = json.load(stream)
for release in releases:
    for asset in release.get("assets", []):
        url = asset.get("browser_download_url", "")
        if (asset.get("digest") == "sha256:" + sys.argv[2]
                and url.startswith(sys.argv[3])
                and not any(c.isspace() for c in url)):
            print(url)
PYRELEASES
      while IFS= read -r url; do
        if download_verified "$url"; then
          found=true
          break
        fi
      done < "$scratch/urls"
      if [[ "$found" == true ]]; then break; fi
      if python3 -c 'import json,sys; sys.exit(0 if len(json.load(sys.stdin)) < 100 else 1)' < "$scratch/releases.json"; then break; fi
    done
  fi
  if [[ "$found" == false ]]; then
    echo "Pinned HDR libmpv archive unavailable (tag: $version, SHA-256: $digest)." >&2
    echo "Set NATIVE_MACOS_MPV_ARCHIVE and NATIVE_MACOS_MPV_SHA256 to a verified compatible HDR archive, or restore the pinned asset." >&2
    exit 1
  fi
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
