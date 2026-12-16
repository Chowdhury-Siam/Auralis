#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
log=$(mktemp)
trap 'rm -f "$log"' EXIT

for attempt in 1 2 3; do
  if bash android/gradlew -p android-native "$@" 2>&1 | tee "$log"; then
    exit 0
  else
    status=$?
  fi
  if (( attempt == 3 )) || ! grep -Eq 'repo\.maven\.apache\.org/.*Received status code 429' "$log"; then
    exit "$status"
  fi
  delay=$((attempt * 30))
  printf 'Maven Central rate limited Gradle. Retrying in %s seconds.\n' "$delay" >&2
  sleep "$delay"
done
