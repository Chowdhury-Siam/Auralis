#!/usr/bin/env bash
set -euo pipefail
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]]

root=$(cd "$(dirname "$0")/.." && pwd)
work="$root/.native-build/macos"
out="$root/native/macos"
td_revision=a94b83d67ab4c8397c6245e541b31a4131ea2f79
openssl_revision=c1eeb9406b6142148f267594197d853403d10208
jobs=${JOBS:-2}
export MACOSX_DEPLOYMENT_TARGET=12.0
sdk=$(xcrun --sdk macosx --show-sdk-path)
mkdir -p "$work" "$out/licenses"

checkout() {
  local url=$1 revision=$2 destination=$3
  if [[ ! -d "$destination/.git" ]]; then
    git init -q "$destination"
    git -C "$destination" remote add origin "$url"
    git -C "$destination" fetch --depth 1 origin "$revision"
    git -C "$destination" checkout --quiet --detach FETCH_HEAD
  fi
  test "$(git -C "$destination" rev-parse HEAD)" = "$revision"
}
checkout https://github.com/tdlib/td.git "$td_revision" "$work/td"
checkout https://github.com/openssl/openssl.git "$openssl_revision" "$work/openssl"

prefix="$work/openssl-install"
mkdir -p "$work/openssl-build"
(
  cd "$work/openssl-build"
  "$work/openssl/Configure" darwin64-arm64-cc no-shared no-tests \
    --prefix="$prefix" --libdir=lib
  make -j"$jobs"
  make install_sw
)

cmake -S "$work/td" -B "$work/build" -G 'Unix Makefiles' \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET" -DCMAKE_OSX_SYSROOT="$sdk" \
  -DOPENSSL_ROOT_DIR="$prefix" -DOPENSSL_USE_STATIC_LIBS=ON \
  -DZLIB_LIBRARY="$sdk/usr/lib/libz.tbd" -DZLIB_INCLUDE_DIR="$sdk/usr/include" \
  -DTD_ENABLE_JNI=OFF -DTD_ENABLE_DOTNET=OFF -DTD_ENABLE_LTO=OFF -DTD_INSTALL_STATIC_LIBRARIES=OFF
cmake --build "$work/build" --target tdjson --parallel "$jobs"
cp -L "$work/build/libtdjson.dylib" "$out/libtdjson.dylib"
install_name_tool -id @rpath/libtdjson.dylib "$out/libtdjson.dylib"
test "$(lipo -archs "$out/libtdjson.dylib")" = arm64
cp "$work/td/LICENSE_1_0.txt" "$out/licenses/TDLib.txt"
cp "$work/openssl/LICENSE.txt" "$out/licenses/OpenSSL.txt"
printf '{"architecture":"arm64","tdlib":"%s","openssl":"%s"}\n' \
  "$td_revision" "$openssl_revision" > "$out/build-manifest.json"
