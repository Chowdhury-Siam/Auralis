#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
core="${1:-$root/native/core/target/release/libauralis_core.so}"
core="$(realpath "$core")"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -pthread \
    -I"$root/native/core/include" "$root/tool/fixtures/application_host.c" "$root/tool/fixtures/td_media_fixture.c" "$core" \
    -Wl,-rpath,"$(dirname "$core")" -o "$scratch/application-host"
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -fPIC -shared \
    "$root/tool/fixtures/td_media_fixture.c" -o "$scratch/td-fixture.so"
umask 022
"$scratch/application-host" "$scratch/application.sqlite3" "$scratch/legacy.sqlite3" "$scratch/td-fixture.so"
test "$(stat -c %a "$scratch/application.sqlite3")" = 600
