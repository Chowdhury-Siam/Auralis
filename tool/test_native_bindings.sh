#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
core="$(realpath "${1:-$root/native/core/target/release/libauralis_core.so}")"
java_home="${JAVA_HOME:-$(dirname "$(dirname "$(realpath "$(command -v java)")")")}"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
binding="$root/native/bindings/kotlin"
if command -v javac >/dev/null; then
    compiler=(javac)
else
    compiler=(java -m jdk.compiler/com.sun.tools.javac.Main)
fi
jni_include="${JNI_INCLUDE_DIR:-$java_home/include}"
"${compiler[@]}" -h "$scratch" -d "$scratch" \
    "$binding/src/main/java/app/auralis/core/CoreNative.java" "$root/tool/fixtures/JniHost.java"
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -shared -fPIC \
    -I"$jni_include" -I"$jni_include/linux" -I"$root/native/core/include" \
    -include "$scratch/app_auralis_core_CoreNative.h" \
    "$binding/core_jni.c" "$core" -Wl,-rpath,"$(dirname "$core")" \
    -o "$scratch/libauralis_core_jni.so"
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -shared -fPIC -I"$root/native/core/include" \
    "$root/tool/fixtures/td_media_fixture.c" -o "$scratch/libtdjson_fixture.so"
java -cp "$scratch" -Djava.library.path="$scratch" app.auralis.core.JniHost "$scratch/libtdjson_fixture.so"
python3 - "$root" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
header = (root / "native/core/include/auralis_core.h").read_text()
declarations = (root / "native/bindings/csharp/Native.g.cs").read_text()
header = re.sub(r"/\*.*?\*/", "", header, flags=re.S)
names = re.findall(r"\b(auralis_\w+)\s*\(", header)
assert len(names) == len(set(names))
assert names == re.findall(r"public static extern \w+ (auralis_\w+)\(", declarations)
print(f"C# declarations cover all {len(names)} C exports")
PY
