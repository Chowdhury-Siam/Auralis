#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
root="$PWD"
output="${1:-$root/macos-native/build}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
export MACOSX_DEPLOYMENT_TARGET=13.0
bundle="$output/Auralis Standalone.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Frameworks" "$bundle/Contents/Resources/licenses"
bash tool/build-mpv-macos.sh "$bundle/Contents/Frameworks"
(cd native/core && cargo build --locked --release --target-dir "$output/rust")
cp native/macos/libtdjson.dylib "$bundle/Contents/Frameworks/libtdjson.dylib"
cp native/macos/licenses/*.txt "$bundle/Contents/Resources/licenses/"
cp LICENSE "$bundle/Contents/Resources/licenses/Auralis.txt"
cp macos-native/fonts/LICENSE.txt "$bundle/Contents/Resources/licenses/Open-Sans.txt"
cp macos-native/fonts/NOTICE.txt "$bundle/Contents/Resources/licenses/Open-Sans-Notice.txt"
ditto macos-native/fonts "$bundle/Contents/Resources/fonts"
cp assets/release-notes.json "$bundle/Contents/Resources/"
# The Flutter SDK contains the actual rounded Material glyphs, not system substitutes.
# Use its existing local installation, without downloading anything.
flutter_root="${FLUTTER_ROOT:-}"
if [[ -z "$flutter_root" ]] && command -v flutter >/dev/null 2>&1; then
  flutter_root="$(cd "$(dirname "$(command -v flutter)")/.." && pwd)"
fi
if [[ -f "$root/native/material-icons/MaterialIcons-Regular.otf" && -f "$root/native/material-icons/glyphs.json" ]]; then
  ditto "$root/native/material-icons" "$bundle/Contents/Resources/material-icons"
  cp "$bundle/Contents/Resources/material-icons/LICENSE.txt" "$bundle/Contents/Resources/licenses/Flutter-MaterialIcons.txt"
  cp "$bundle/Contents/Resources/material-icons/NOTICE.txt" "$bundle/Contents/Resources/licenses/Flutter-MaterialIcons-Notice.txt"
elif [[ -n "$flutter_root" && -f "$flutter_root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf" ]]; then
  python3 tool/import-flutter-material-icons.py "$flutter_root" "$bundle/Contents/Resources/material-icons"
  cp "$bundle/Contents/Resources/material-icons/LICENSE.txt" "$bundle/Contents/Resources/licenses/Flutter-MaterialIcons.txt"
  cp "$bundle/Contents/Resources/material-icons/NOTICE.txt" "$bundle/Contents/Resources/licenses/Flutter-MaterialIcons-Notice.txt"
else
  echo "Original Flutter MaterialIcons font required. Run tool/import-flutter-material-icons.py with the local Flutter SDK." >&2
  exit 1
fi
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
  macos-native/AuralisApp.swift macos-native/NativeChrome.swift macos-native/NativeDialog.swift macos-native/NativeSetupCache.swift macos-native/NativeTranslationDirection.swift macos-native/NativeArtworkPalette.swift macos-native/NativeWorker.swift macos-native/NativeAccountBackup.swift macos-native/LibraryModel.swift macos-native/TelegramView.swift macos-native/MpvSurface.swift macos-native/VisualizerView.swift \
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
