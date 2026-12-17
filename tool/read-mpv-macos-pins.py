#!/usr/bin/env python3
"""Read literal pins from the upstream Makefile without executing it."""
import pathlib
import re
import sys

source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
assignments = {}
for line in source.splitlines():
    if line.startswith("\t"):
        continue  # Make recipe
    match = re.match(r"^\s*(?:export\s+|override\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*(?:::=|::=|:=|\?=|=)\s*(.*?)\s*(?:#.*)?$", line)
    if match:
        assignments[match[1]] = match[2].strip().strip("'\"")


def resolve(name, active=()):
    if name in active:
        return ""
    value = assignments.get(name, "")
    return re.sub(r"\$\(([A-Za-z_][A-Za-z0-9_]*)\)|\$\{([A-Za-z_][A-Za-z0-9_]*)\}",
                  lambda m: resolve(m[1] or m[2], (*active, name)), value)


digest = resolve("MPV_XCFRAMEWORKS_SHA256SUM").lower()
if not re.fullmatch(r"[0-9a-f]{64}", digest):
    sys.exit("The pinned Makefile has no valid MPV_XCFRAMEWORKS_SHA256SUM")
# Known names first; support a renamed or indirectly defined version/tag.
names = ("MPV_XCFRAMEWORKS_VERSION", "MPV_XCFRAMEWORKS_TAG",
         "MPV_XCFRAMEWORKS_RELEASE_TAG", "MPV_XCFRAMEWORKS_RELEASE",
         "LIBMPV_VERSION", "MPV_VERSION")
names += tuple(k for k in assignments if "MPV" in k and ("VERSION" in k or "TAG" in k))
version = ""
for name in names:
    value = resolve(name)
    if re.fullmatch(r"v?[0-9][A-Za-z0-9._-]*", value):
        version = value
        break
# Some recipes pin the full asset URL instead.
if not version:
    for name in assignments:
        match = re.search(r"/releases/download/([A-Za-z0-9._-]+)/libmpv-xcframeworks_", resolve(name))
        if match:
            version = match[1]
            break
print(digest)
print(version)
