#!/usr/bin/env python3
"""Verify that a tested commit differs from its existing tag only in publishing infrastructure."""
import argparse
from pathlib import Path
import re
import subprocess

# Keep this list narrow. Build definitions, packaging, dependency locks, app
# source, native libraries, assets and changelogs must all remain identical.
PUBLISH_ONLY = {
    b".github/workflows/publish-release.yml",
    b".github/workflows/cleanup-runs.yml",
    b"tool/publish-android.py",
    b"tool/publish-release.ps1",
    b"tool/publish-macos.py",
    b"tool/release_source_check.py",
    b"tool/release-policy.cjs",
    b"tool/release-policy.test.cjs",
    b"tool/test_android_publish.py",
    b"tool/test_release_source_check.py",
    b"test/publish_release_test.dart",
    b"test/fixtures/fake_github_publish.ps1",
    b"docs/RELEASE_PIPELINE.md",
}


def verify(project, tagged, tested):
    if not all(re.fullmatch(r"[0-9a-f]{40}", sha) for sha in (tagged, tested)):
        raise ValueError("A valid tag commit and tested commit are required.")
    def git(*args):
        return subprocess.check_output(["git", "-C", str(project), *args])
    # Never trust a working tree or a remote compare API's truncated file list.
    # Unknown objects and failed Git operations fail closed.
    if git("rev-parse", "HEAD").strip().decode() != tested:
        raise ValueError("The checkout must match the tested GitHub commit.")
    for sha in (tagged, tested):
        git("cat-file", "-e", sha + "^{commit}")
    paths = set(git("diff", "--name-only", "-z", "--no-renames", tagged, tested, "--").split(b"\0"))
    changed = sorted(paths - {b""} - PUBLISH_ONLY)
    if changed:
        raise ValueError("The release tag points to different application/build sources. "
                         "Bump pubspec.yaml; tags are never moved. Changed paths: "
                         + ", ".join(repr(path.decode("utf-8", errors="replace")) for path in changed))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project-root", type=Path, required=True)
    parser.add_argument("tagged")
    parser.add_argument("tested")
    args = parser.parse_args()
    try:
        verify(args.project_root, args.tagged, args.tested)
    except (ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Release source verification failed: {error}\n")
    print("Existing tag matches tested application/build sources; only publishing infrastructure differs.")


if __name__ == "__main__":
    main()
