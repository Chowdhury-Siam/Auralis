#!/usr/bin/env bash
set -euo pipefail
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]]

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
version=$(sed -nE 's/^version: ([0-9]+\.[0-9]+\.[0-9]+)\+[0-9]+$/\1/p' pubspec.yaml)
[[ -n "$version" ]]
if [[ "${GITHUB_REF_TYPE:-}" == tag ]]; then
  test "$GITHUB_REF_NAME" = "v$version"
fi

app="$root/build/macos/Build/Products/Release/Auralis.app"
native="$root/native/macos"
out="$root/dist/macos"
pkg_name="macos-universal.pkg"
pkg_identifier="com.auralis.siam.pkg"
title="Auralis"
if [[ $# -gt 0 ]]; then
  app="$1"
  out="${2:?Specify an output directory for the standalone package}"
  pkg_name="auralis-$version-native-macos-arm64.pkg"
  pkg_identifier="com.auralis.siam.standalone.pkg"
  title="Auralis Standalone"
fi
mkdir -p "$out" "$app/Contents/Resources/licenses"
if [[ $# -eq 0 ]]; then
  cp "$native/libtdjson.dylib" "$app/Contents/Frameworks/"
  cp "$root/native/core/target/release/libauralis_core.dylib" "$app/Contents/Frameworks/"
fi
cp "$native/licenses/"*.txt "$app/Contents/Resources/licenses/"
cp LICENSE THIRD_PARTY_NOTICES.md "$app/Contents/Resources/licenses/"
cp "$native/build-manifest.json" "$app/Contents/Resources/native-build-manifest.json"

plist="$app/Contents/Info.plist"
test "$(plutil -extract CFBundleShortVersionString raw "$plist")" = "$version"
executable=$(plutil -extract CFBundleExecutable raw "$plist")
test "$(lipo -archs "$app/Contents/MacOS/$executable")" = arm64
test -f "$app/Contents/Frameworks/Mpv.framework/Mpv"

# Flutter plugins may bundle universal frameworks even for an arm64 app.
while IFS= read -r -d '' binary; do
  [[ "$(file -b "$binary")" == *Mach-O* ]] || continue
  lipo "$binary" -verify_arch arm64
  if [[ "$(lipo -archs "$binary")" != arm64 ]]; then
    lipo "$binary" -thin arm64 -output "$binary.arm64"
    chmod +x "$binary.arm64"
    mv "$binary.arm64" "$binary"
  fi
done < <(find "$app/Contents" -type f -print0)

for library in "$app/Contents/Frameworks/libtdjson.dylib" \
    "$app/Contents/Frameworks/libauralis_core.dylib" \
    "$app/Contents/Frameworks/Mpv.framework/Mpv"; do
  test "$(lipo -archs "$library")" = arm64
  otool -L "$library" | awk 'NR>1 && $1 !~ /^(\/usr\/lib\/|\/System\/Library\/|@rpath\/|@loader_path\/|@executable_path\/)/ { print; failed=1 } END { exit failed }'
done

identity=${MACOS_APPLICATION_IDENTITY:--}
sign=(--force --sign "$identity")
if [[ "$identity" != - ]]; then
  sign+=(--options runtime --timestamp)
fi
while IFS= read -r -d '' library; do
  codesign "${sign[@]}" "$library"
done < <(find "$app/Contents/Frameworks" -type f -name '*.dylib' -print0)
while IFS= read -r -d '' framework; do
  codesign "${sign[@]}" "$framework"
done < <(find "$app/Contents/Frameworks" -depth -type d -name '*.framework' -print0)
codesign "${sign[@]}" --entitlements macos/Runner/Release.entitlements "$app"
codesign --verify --deep --strict "$app"

temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
pkgbuild --component "$app" --install-location /Applications \
  --identifier "$pkg_identifier" --version "$version" "$temp/Auralis.pkg"
cat > "$temp/Distribution.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<installer-gui-script minSpecVersion="2">
  <title>$title</title>
  <options hostArchitectures="arm64" customize="never" require-scripts="false"/>
  <choices-outline><line choice="auralis"/></choices-outline>
  <choice id="auralis" visible="false"><pkg-ref id="$pkg_identifier"/></choice>
  <pkg-ref id="$pkg_identifier" version="$version">Auralis.pkg</pkg-ref>
</installer-gui-script>
EOF
installer=(--distribution "$temp/Distribution.xml" --package-path "$temp")
if [[ -n "${MACOS_INSTALLER_IDENTITY:-}" ]]; then
  installer+=(--sign "$MACOS_INSTALLER_IDENTITY")
fi
pkg="$temp/$pkg_name"
productbuild "${installer[@]}" "$pkg"
if [[ -n "${MACOS_NOTARY_PROFILE:-}" ]]; then
  notary=(--keychain-profile "$MACOS_NOTARY_PROFILE")
  if [[ -n "${MACOS_NOTARY_KEYCHAIN:-}" ]]; then
    notary+=(--keychain "$MACOS_NOTARY_KEYCHAIN")
  fi
  xcrun notarytool submit "$pkg" "${notary[@]}" --wait
  xcrun stapler staple "$pkg"
  xcrun stapler validate "$pkg"
fi

if [[ -n "${MACOS_INSTALLER_IDENTITY:-}" ]]; then
  pkgutil --check-signature "$pkg"
fi

pkgutil --expand-full "$pkg" "$temp/expanded"
grep -F 'hostArchitectures="arm64"' "$temp/expanded/Distribution"
payload=$(find "$temp/expanded" -type d -name "$(basename "$app")" -print -quit)
test -n "$payload"
test "$(lipo -archs "$payload/Contents/MacOS/$executable")" = arm64
test -f "$payload/Contents/Frameworks/libtdjson.dylib"
test -f "$payload/Contents/Frameworks/libauralis_core.dylib"
core_exports=$(nm -gU "$payload/Contents/Frameworks/libauralis_core.dylib")
for symbol in _auralis_core_abi _auralis_library_select _auralis_media_cursor_open _auralis_cache_trim _auralis_metadata_scores \
  _auralis_catalogue_page _auralis_artist_summary _auralis_td_poll_media _auralis_spectrum_power; do
  grep -Eq "[[:space:]]${symbol}$" <<< "$core_exports"
done
test -f "$payload/Contents/Frameworks/Mpv.framework/Mpv"
mv "$pkg" "$out/"
(cd "$out" && shasum -a 256 "$pkg_name" > SHA256SUMS-macos-arm64.txt)
