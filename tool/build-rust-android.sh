#!/usr/bin/env bash
set -euo pipefail
ndk_version=28.2.13676358
root=$(cd "$(dirname "$0")/.." && pwd)
abi=${1:?Expected arm64-v8a or x86_64}
case "$abi" in
  arm64-v8a) target=aarch64-linux-android ;;
  x86_64) target=x86_64-linux-android ;;
  *) printf 'Unsupported ABI: %s\n' "$abi" >&2; exit 1 ;;
esac
sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:?Android SDK is required}}
llvm="$sdk/ndk/$ndk_version/toolchains/llvm/prebuilt/linux-x86_64/bin"
clang="$llvm/${target}24-clang"
test -x "$clang"
cd "$root/native/core"
rustup target add "$target"
target_env=${target^^}
target_env=${target_env//-/_}
cc_env=${target//-/_}
env "CARGO_TARGET_${target_env}_LINKER=$clang" "CC_${cc_env}=$clang" \
  "AR_${cc_env}=$llvm/llvm-ar" \
  "CARGO_TARGET_${target_env}_RUSTFLAGS=-C link-arg=-Wl,-z,max-page-size=16384" \
  cargo build --locked --release --target "$target"
install -D -m 0755 "target/$target/release/libauralis_core.so" \
  "$root/android/app/src/main/jniLibs/$abi/libauralis_core.so"
