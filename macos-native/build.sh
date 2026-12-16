#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
root="$PWD"
output="${1:-$root/macos-native/build}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
export MACOSX_DEPLOYMENT_TARGET=13.0
(cd native/core && cargo build --locked --release --target-dir "$output/rust")
bundle="$output/Auralis Standalone.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Frameworks" "$bundle/Contents/Resources/licenses"
bash tool/build-mpv-macos.sh "$bundle/Contents/Frameworks"
cp native/macos/libtdjson.dylib "$bundle/Contents/Frameworks/libtdjson.dylib"
cp native/macos/licenses/*.txt "$bundle/Contents/Resources/licenses/"
ditto assets/shaders/hdr-toys "$bundle/Contents/Resources/hdr-toys"
ditto assets/visualizer "$bundle/Contents/Resources/visualizer"
(cd native/ui-color && npm install --no-audit --no-fund && npm run build)
mkdir -p "$bundle/Contents/Resources/ui-color"
cp native/ui-color/palette.js "$bundle/Contents/Resources/ui-color/"
cp native/ui-color/node_modules/@material/material-color-utilities/LICENSE "$bundle/Contents/Resources/ui-color/"
library="$bundle/Contents/Frameworks/libauralis_core.dylib"
cp "$output/rust/release/libauralis_core.dylib" "$library"
install_name_tool -id '@rpath/libauralis_core.dylib' "$library"
version="$(sed -nE 's/^version: ([0-9.]+)\+[0-9]+$/\1/p' pubspec.yaml)"
build="$(sed -nE 's/^version: [0-9.]+\+([0-9]+)$/\1/p' pubspec.yaml)"
test -n "$version" && test -n "$build"
sed -e "s/@VERSION@/$version/g" -e "s/@BUILD@/$build/g" macos-native/Info.plist > "$bundle/Contents/Info.plist"
swiftc -swift-version 5 -O -parse-as-library -framework JavaScriptCore \
  -I native/core/include -L "$bundle/Contents/Frameworks" -lauralis_core \
  -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' \
  native/bindings/swift/AuralisSession.swift macos/Runner/MainFlutterWindow.swift \
  macos-native/AuralisApp.swift macos-native/NativeChrome.swift macos-native/NativeArtworkPalette.swift macos-native/NativeWorker.swift macos-native/NativeAccountBackup.swift macos-native/LibraryModel.swift macos-native/TelegramView.swift macos-native/MpvSurface.swift macos-native/VisualizerView.swift \
  -o "$bundle/Contents/MacOS/Auralis"
codesign --force --sign - "$library"
while IFS= read -r -d '' dependency; do
  codesign --force --sign - "$dependency"
done < <(find "$bundle/Contents/Frameworks" -type f -name '*.dylib' ! -path "$library" -print0)
while IFS= read -r -d '' framework; do
  codesign --force --sign - "$framework"
done < <(find "$bundle/Contents/Frameworks" -depth -type d -name '*.framework' -print0)
codesign --force --sign - "$bundle"
codesign --verify --deep --strict "$bundle"
