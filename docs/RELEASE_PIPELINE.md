# Build, publish, cleanup and update notes

Auralis 0.1.64 adapts the Yutaka pipeline to Android and Windows.

1. **Android APK build** (`android.yml`) analyzes/tests the app, checks the
   release policy, builds the APK and saves its artifacts.
2. **Windows x64 build** (`windows.yml`) independently checks/builds Windows and
   creates the ZIP, custom EXE installer, source and checksums. Existing native
   caches, signing setup, installer checks and streaming smoke checks are retained.
3. **Publish Auralis release** (`publish-release.yml`) runs after either build.
   It waits until both Android arm64 and Windows have successful artifacts for
   the exact same `main` commit. Fork and pull-request artifacts cannot publish.
   It downloads those build artifacts, verifies them with the existing publishers,
   uploads Android to the draft, then verifies Windows and publishes the release.
   A receipt records the exact consumed build-run IDs only after publication.
   A repeat publish checks the stable tag before looking for Windows artifacts.
   An available Android bundle can still add a missing ABI to an existing release.
4. **Clean completed Auralis runs** (`cleanup-runs.yml`) removes completed green
   publisher/signing/older-cleanup runs. Successful `main` build runs
   are kept until a publication receipt proves their artifacts were consumed.
   Cleanup and publishing share a queue so cleanup waits for an active publisher.
   Successful feature/PR/tag builds do not wait for publication. Completed gray
   skipped runs are eligible immediately at the next cleanup. Active runs,
   cancellations and the currently executing cleanup run are retained.
5. Failed/timed-out runs become eligible **ten minutes after completion**. The
   most recent failed `main` publisher stays available for diagnosis. Cleanup
   runs on workflow completion and on a five-minute schedule. GitHub scheduling
   and queues can delay deletion beyond ten minutes; it is not an exact timer.

Use a fresh app version for app changes and push the complete project to `main`.
Configure the two [Telegram application build secrets](TELEGRAM_BUILD.md) before
running release builds. PR checks do not use these secrets.
A tag-only build is an artifact build; automatic publication waits for matching
trusted `main` builds. Manual **Publish Auralis release** retries matching builds
for its selected main revision. Enter a full `tested_commit` SHA to reuse an
earlier `main` commit's artifacts after pushing a workflow fix. A build that fails
checks produces no release.
Published releases and tags are not overwritten; matching drafts can be resumed.
Existing retained Android signing remains required for seamless APK upgrades.
Without a retained key, the existing explicitly labeled development-release APK
path remains available; changing signing keys cannot preserve an installed app.

No workflow or release has been run or modified on GitHub from this workspace.
Add the source to your repository and run the new workflows on that commit.

## GitHub publishing HTTP 403

The guarded publish job requests `contents: write` and normally uses GitHub's
built-in token. GitHub may reject creation of a tag or release for a historical
tested commit if the token cannot modify workflow files. This can happen after
a CI-only fix, even when the job already has write permission.

For automatic recovery with historical artifacts, create a fine-grained GitHub
personal access token scoped only to the Auralis repository, with **Contents:
Read and write** and **Workflows: Read and write**. Save it in repository
**Settings → Secrets and variables → Actions** as `RELEASE_PUBLISH_TOKEN`.
The publisher uses it only in the guarded publishing step; builds and artifact
downloads retain their built-in tokens. If the secret is absent the existing
built-in token remains the default. Respect repository rulesets and keep the
token short-lived; rotate it when necessary.

Alternatively, with your own GitHub credentials, create the missing version tag
at the exact selected tested SHA, then dispatch **Publish Auralis release** with
that SHA. Never force-push or move a tag that already exists. If a release or
tag is protected by a repository policy, resolve that policy with the repository
owner. The publisher still verifies the tested commit and protects published
assets. A CI-only publishing fix does not require a version bump.

The Windows publisher also resumes an unpublished draft when the existing tag
and selected tested commit differ only in the explicitly allowed publishing
infrastructure files. It compares complete Git trees locally; app, native,
build, dependency and packaging changes require a new version. macOS uses
the same check when accompanying that draft. The tag is never moved.
The guarded workflow stages all publishers from current main before checking
out the exact tested artifact commit, so older artifacts can be retried using
the fixed publisher.

## Release notes

Write changes under `## <version>` at the top of `CHANGELOG.md`, bump `pubspec.yaml`,
then run:

```sh
python3 tool/release-notes.py --write
```

This generates `assets/release-notes.json`. Both builds check that it exactly
matches the changelog and current version. The publisher extracts the same current
changes into the GitHub release body. In the app, **Settings → What’s new** shows
the installed version's changes; the first launch after an upgrade shows them
once. The floating update card includes **What changed**, which shows the
verified GitHub release's notes, bounded to 12,000 characters. Dismiss the card
to hide that version for the current session. The update remains available in
Settings.

Automatic checks are on by default: startup, at most every five minutes on resume,
and every thirty minutes while running. Android retains automatic verified
APK download; both platforms require the user to confirm installation. Turning
automatic updates off stops those automatic checks. GitHub API/network errors
remain visible; no release check uses Telegram credentials.

## Local verification

```sh
node --test tool/release-policy.test.cjs
python3 -m unittest discover -s tool -p 'test_android*.py'
python3 tool/release-notes.py
flutter analyze --no-pub --fatal-infos
flutter test --no-pub --reporter expanded
```

Node service/policy and Python tooling checks can run without Flutter. Native
builds, actual GitHub publishing/cleanup and device installations require their
respective runners and accounts.

Completed successful builds for an abandoned commit are also eligible after a paired failure has been completed for ten minutes, provided no paired build retry is active in the cleanup snapshot. Active runs are never deleted.

Optional Android x64 artifacts from the same tested commit are also attached when available. Publication receipts include their run IDs. Older public releases predating 0.1.64 provide legacy cleanup proof through their stable tag and both platform assets; newer builds require exact run receipts.
