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
mkdir -p "$out" "$app/Contents/Resources/licenses"
cp "$native/libtdjson.dylib" "$app/Contents/Frameworks/"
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
  lipo -verify_arch arm64 "$binary"
  if [[ "$(lipo -archs "$binary")" != arm64 ]]; then
    lipo "$binary" -thin arm64 -output "$binary.arm64"
    chmod +x "$binary.arm64"
    mv "$binary.arm64" "$binary"
  fi
done < <(find "$app/Contents" -type f -print0)

for library in "$app/Contents/Frameworks/libtdjson.dylib" "$app/Contents/Frameworks/Mpv.framework/Mpv"; do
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
  --identifier com.auralis.siam.pkg --version "$version" "$temp/Auralis.pkg"
cat > "$temp/Distribution.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<installer-gui-script minSpecVersion="2">
  <title>Auralis</title>
  <options hostArchitectures="arm64" customize="never" require-scripts="false"/>
  <choices-outline><line choice="auralis"/></choices-outline>
  <choice id="auralis" visible="false"><pkg-ref id="com.auralis.siam.pkg"/></choice>
  <pkg-ref id="com.auralis.siam.pkg" version="$version">Auralis.pkg</pkg-ref>
</installer-gui-script>
EOF
installer=()
if [[ -n "${MACOS_INSTALLER_IDENTITY:-}" ]]; then
  installer=(--sign "$MACOS_INSTALLER_IDENTITY")
fi
pkg="$temp/macos-universal.pkg"
productbuild --distribution "$temp/Distribution.xml" --package-path "$temp" "${installer[@]}" "$pkg"
if [[ -n "${MACOS_NOTARY_PROFILE:-}" ]]; then
  xcrun notarytool submit "$pkg" --keychain-profile "$MACOS_NOTARY_PROFILE" --wait
  xcrun stapler staple "$pkg"
  xcrun stapler validate "$pkg"
fi

pkgutil --expand-full "$pkg" "$temp/expanded"
grep -F 'hostArchitectures="arm64"' "$temp/expanded/Distribution"
payload=$(find "$temp/expanded" -type d -name 'Auralis.app' -print -quit)
test -n "$payload"
test "$(lipo -archs "$payload/Contents/MacOS/$executable")" = arm64
test -f "$payload/Contents/Frameworks/libtdjson.dylib"
test -f "$payload/Contents/Frameworks/Mpv.framework/Mpv"
mv "$pkg" "$out/"
(cd "$out" && shasum -a 256 macos-universal.pkg > SHA256SUMS-macos-arm64.txt)
