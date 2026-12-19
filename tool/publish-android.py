#!/usr/bin/env python3
"""Append verified Android assets; Windows remains the shared release publisher."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import zipfile


def gh(*args):
    result = subprocess.run(["gh", *args], check=True, capture_output=True, text=True)
    if args[0] == "api":
        return json.loads(result.stdout)


def git(root, *args):
    return subprocess.run(["git", "-C", str(root), *args], check=True,
                          capture_output=True, text=True).stdout.strip()


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def find_release(repo, tag):
    pages = gh("api", "--paginate", "--slurp", f"repos/{repo}/releases?per_page=100")
    releases = [release for page in pages for release in page if release["tag_name"] == tag]
    if len(releases) > 1 or (releases and releases[0]["prerelease"]):
        raise ValueError("Expected one stable release or draft for this version.")
    return releases[0] if releases else None


def publish(root, env):
    root = Path(root)
    repo = env.get("GITHUB_REPOSITORY", "")
    commit = env.get("GITHUB_SHA", "")
    ref_type, ref = env.get("GITHUB_REF_TYPE"), env.get("GITHUB_REF_NAME")
    if (env.get("GITHUB_EVENT_NAME") not in ("push", "workflow_dispatch") or
            not (ref_type == "tag" or (ref_type == "branch" and ref == "main"))):
        raise ValueError("Only main and stable version tags can publish Android assets.")
    if not re.fullmatch(r"[A-Za-z0-9-]+/[A-Za-z0-9_.-]+", repo):
        raise ValueError("Invalid repository.")
    if not re.fullmatch(r"[0-9a-f]{40}", commit) or git(root, "rev-parse", "HEAD") != commit:
        raise ValueError("The checkout must match the tested GitHub commit.")
    match = re.search(r"^version:\s*((?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*))\+\d+\s*$",
                      (root / "pubspec.yaml").read_text(), re.MULTILINE)
    if not match:
        raise ValueError("A stable pubspec version is required.")
    version, abi = match[1], env.get("ABI")
    tag = "v" + version
    if ref_type == "tag" and ref != tag:
        raise ValueError("The triggering tag must match pubspec.yaml.")
    signed = env.get("SIGNED", "false")
    if signed not in ("true", "false") or abi not in ("arm64-v8a", "x86_64"):
        raise ValueError("A valid signing state and supported Android ABI are required.")
    mode = "release" if signed == "true" else "development-release"
    suffix = "" if signed == "true" else "-development"

    dist = root / "dist/android"
    apk = dist / f"auralis-{version}-android-{abi}-{mode}.apk"
    checksum = f"{digest(apk)}  {apk.name}"
    if checksum not in (dist / "SHA256SUMS.txt").read_text().splitlines():
        raise ValueError("The APK does not match its verified build checksum.")
    provenance = dist / f"auralis-{version}-android-{abi}{suffix}-provenance.zip"
    notices = [dist / name for name in ("build-manifest.json", "THIRD_PARTY_NOTICES.md", "ANDROID.md")]
    licenses = sorted(path for path in (dist / "licenses").rglob("*") if path.is_file())
    if not licenses or not all(path.is_file() for path in notices):
        raise ValueError("Android native provenance and license notices are required.")
    with zipfile.ZipFile(provenance, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        for path in notices + licenses:
            entry = zipfile.ZipInfo(path.relative_to(dist).as_posix())
            entry.compress_type = zipfile.ZIP_DEFLATED
            entry.external_attr = 0o100644 << 16
            archive.writestr(entry, path.read_bytes())
    sums = dist / f"SHA256SUMS-android-{abi}{suffix}.txt"
    sums.write_text("".join(f"{digest(path)}  {path.name}\n" for path in (apk, provenance)))
    files = [apk, provenance, sums]

    existing = find_release(repo, tag)
    # Same-version reruns preserve the already published Android downloads.
    if existing and not existing["draft"]:
        names = [asset["name"] for asset in existing.get("assets", [])]
        if all(names.count(path.name) == 1 for path in files):
            print(f"{tag}: Android {abi} assets already published; preserving them.")
            return

    refs = gh("api", f"repos/{repo}/git/matching-refs/tags/{tag}")
    refs = [item for item in refs if item["ref"] == f"refs/tags/{tag}"]
    if refs:
        tagged = gh("api", f"repos/{repo}/commits/{tag}")["sha"]
        if not re.fullmatch(r"[0-9a-f]{40}", tagged):
            raise ValueError("Invalid release tag commit.")
        if tagged != commit:
            try:
                git(root, "cat-file", "-e", tagged + "^{commit}")
            except subprocess.CalledProcessError:
                git(root, "fetch", "--no-tags", "--depth=1", "origin", tagged)
            # CI-only fixes may complete an existing version; app changes
            # require a new version and must never reuse another app's tag.
            changed = git(root, "diff", "--name-only", tagged, "HEAD", "--", "lib", "android",
                          "assets", "third_party", "pubspec.yaml", "pubspec.lock",
                          "tool/build-tdlib-android.sh", "THIRD_PARTY_NOTICES.md", "LICENSE")
            if changed:
                raise ValueError(
                    f"{tag} already points to different app sources ({tagged[:12]}). "
                    "Bump the version and build number in pubspec.yaml, commit all changes, "
                    "and push the new version to main. Existing tags and downloads are preserved. "
                    "Changed paths: " + ", ".join(changed.splitlines()))
    elif existing or ref_type == "tag":
        raise ValueError("The release tag is missing; no assets were changed.")
    else:
        gh("api", "--method", "POST", f"repos/{repo}/git/refs",
           "-f", f"ref=refs/tags/{tag}", "-f", f"sha={commit}")
    if not existing:
        # The tag already exists at the verified commit. Do not send an explicit
        # historical target_commitish: it is unnecessary for an existing tag
        # and can trigger GitHub's workflow-file permission guard.
        # The Windows publisher applies the checked release notes on publication.
        try:
            existing = gh("api", "--method", "POST", f"repos/{repo}/releases",
                          "-f", f"tag_name={tag}",
                          "-f", f"name=Auralis {version}",
                          "-F", "draft=true", "-F", "prerelease=false")
        except subprocess.CalledProcessError as create_error:
            # GitHub may have created the draft before its response failed.
            try:
                existing = find_release(repo, tag)
            except subprocess.CalledProcessError:
                raise create_error from None
            if existing is None:
                raise
    release_id = existing.get("id") if isinstance(existing, dict) else None
    if type(release_id) is not int or release_id < 1:
        raise ValueError("GitHub returned an invalid release ID.")
    endpoint = f"repos/{repo}/releases/{release_id}"

    def metadata():
        release = gh("api", endpoint)
        if release["tag_name"] != tag or release["prerelease"] or type(release["draft"]) is not bool:
            raise ValueError("Release metadata changed; no further assets will be uploaded.")
        return release

    release = metadata()
    uploads = []
    replace_draft = False
    for path in files:
        assets = [asset for asset in release["assets"] if asset["name"] == path.name]
        if not assets:
            uploads.append(str(path))
        elif len(assets) != 1:
            raise ValueError(f"Duplicate release asset: {path.name}. No assets were changed.")
        elif (assets[0].get("digest") != "sha256:" + digest(path) or
              assets[0].get("size") != path.stat().st_size):
            if not release["draft"]:
                raise ValueError(f"Existing asset differs: {path.name}. Published files are never replaced. "
                                 "Bump pubspec.yaml and push the new version to main.")
            uploads.append(str(path))
            replace_draft = True
    if uploads:
        # Both platform publishers share one workflow concurrency group. Check
        # again immediately before any destructive draft-only replacement.
        current = metadata()
        if replace_draft and not current["draft"]:
            raise ValueError("Release was published before draft refresh. No assets were replaced; "
                             "bump pubspec.yaml for a new release.")
        gh("release", "upload", tag, *uploads, "--repo", repo,
           *(["--clobber"] if replace_draft else []))
    release = metadata()
    for path in files:
        assets = [asset for asset in release["assets"] if asset["name"] == path.name]
        if (len(assets) != 1 or assets[0].get("digest") != "sha256:" + digest(path) or
                assets[0].get("size") != path.stat().st_size):
            raise ValueError(f"GitHub digest/size mismatch for {path.name}.")
    print(f"{tag}: Android {abi} assets verified. " +
          ("The Windows publisher will publish the shared draft." if release["draft"]
           else "Added to the existing stable release."))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project-root", type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args()
    try:
        publish(args.project_root.resolve(), os.environ)
        return 0
    except ValueError as error:
        message = str(error)
    except subprocess.CalledProcessError as error:
        output = (error.stderr or error.stdout or "").strip()
        command = Path(error.cmd[0]).name
        message = f"{command} exited with status {error.returncode}"
        if command in ("gh", "gh.exe") and len(error.cmd) > 1:
            args = error.cmd[1:]
            if args[0] == "api":
                endpoint = next((arg for arg in args if arg.startswith("repos/")), "")
                method = args[args.index("--method") + 1] if "--method" in args else "GET"
                message += f" ({method} {endpoint})"
            elif args[:2] == ["release", "upload"]:
                message += " (release upload)"
        if output:
            message += f": {output}"
        if command in ("gh", "gh.exe") and (
                "HTTP 403" in output or "Resource not accessible by integration" in output):
            message += (
                " | GitHub denied the publishing operation. If tagging or releasing an older tested "
                "commit, configure the repository Actions secret RELEASE_PUBLISH_TOKEN with "
                "Contents and Workflows read/write access, or create the exact tested version tag "
                "manually. Check repository tag rules and token access. Never move an existing tag."
            )
    annotation = message.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    print(f"::error::Android publishing stopped: {annotation}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
