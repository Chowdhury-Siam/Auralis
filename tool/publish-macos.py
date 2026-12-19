#!/usr/bin/env python3
"""Attach a checked Apple Silicon installer to its tested stable release."""

import hashlib
import json
import os
import re
import subprocess
from pathlib import Path

from release_source_check import verify


def github_json(*args):
    return json.loads(subprocess.check_output(["gh", "api", *args]))


def digest(file):
    with file.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def main():
    repo = os.environ["GITHUB_REPOSITORY"]
    sha = os.environ["GITHUB_SHA"]
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repo):
        raise ValueError("Invalid repository.")
    if not re.fullmatch(r"[a-f0-9]{40}", sha) or os.environ.get("GITHUB_REF") != "refs/heads/main":
        raise ValueError("A tested main commit is required.")
    version = re.search(r"^version: (\d+\.\d+\.\d+)\+\d+$", Path("pubspec.yaml").read_text(), re.M)
    if version is None:
        raise ValueError("The app needs a stable version.")
    tag = f"v{version[1]}"
    tagged = github_json(f"repos/{repo}/commits/{tag}")["sha"]
    if tagged != sha:
        verify(Path.cwd(), tagged, sha)
    release_path = f"repos/{repo}/releases/tags/{tag}"
    release = github_json(release_path)
    if release["draft"] or release["prerelease"] or release["tag_name"] != tag:
        raise ValueError("A published stable release is required.")

    folder = Path("dist/macos")
    package = folder / "macos-universal.pkg"
    checksum = folder / "SHA256SUMS-macos-arm64.txt"
    with package.open("rb") as stream:
        if stream.read(4) != b"xar!":
            raise ValueError("The installer is not a macOS package.")
    package_digest = digest(package)
    if checksum.read_text().split() != [package_digest, package.name]:
        raise ValueError("The installer checksum is missing or does not match.")

    files = {package: package_digest, checksum: digest(checksum)}
    existing = {asset["name"]: asset.get("digest") for asset in release["assets"]}
    missing = []
    for file, expected in files.items():
        if file.name not in existing:
            missing.append(str(file))
        elif existing[file.name] != f"sha256:{expected}":
            raise ValueError(f"Existing release asset has a different digest: {file.name}")
    if missing:
        subprocess.run(["gh", "release", "upload", tag, *missing, "--repo", repo], check=True)
    published = {asset["name"]: asset.get("digest") for asset in github_json(release_path)["assets"]}
    if any(published.get(file.name) != f"sha256:{expected}" for file, expected in files.items()):
        raise ValueError("Published macOS release asset digests could not be verified.")


if __name__ == "__main__":
    main()
