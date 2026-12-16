#!/usr/bin/env bash
set -euo pipefail

if command -v gperf >/dev/null; then exit 0; fi
cd "$RUNNER_TEMP"
curl --fail --silent --show-error --location --retry 3 --connect-timeout 10 --max-time 60 \
  --output gperf-3.1.tar.gz https://ftp.gnu.org/gnu/gperf/gperf-3.1.tar.gz
printf '%s  %s\n' 588546b945bba4b70b6a3a616e80b4ab466e3f33024a352fc2198112cdbb3ae2 gperf-3.1.tar.gz | sha256sum --check
tar -xzf gperf-3.1.tar.gz
cd gperf-3.1
./configure --prefix="$RUNNER_TEMP/auralis-gperf"
make -j"${JOBS:-2}"
make install
echo "$RUNNER_TEMP/auralis-gperf/bin" >> "$GITHUB_PATH"
