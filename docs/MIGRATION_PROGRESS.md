# Phases 11 and 12 migration progress


## Current native sprint

See the [native sprint checklist](NATIVE_SPRINT.md) for desktop libmpv and Telegram range playback, account-scoped offline libraries, restartable downloads, standalone installer builds and handoff, shared queue repeat, preference restore undo, Android lyric timing and provider preferences, and the open implementation and acceptance items.

## Standalone Android parity continuation

The source remains at **v0.1.471**. The native player now captures filtered flat Video queues through the existing Rust query service and exposes playback speed for Media3 and libmpv. The playback service writes compatible local activity counters and recent history. Shared startup, reduced-motion and Video preload preferences are available in native Settings. Update downloads expose progress and cancellation.

The complete parity milestone remains open. See [the Android checklist](ANDROID_NATIVE.md) for the remaining implementation and installed-device verification requirements. The Flutter release path stays active.

## v0.1.471 standalone Android video, saved queues, lyrics and updates

The Kotlin playback service uses libmpv for video. Both player paths use the same private Telegram data source and Android document grants. Captured queue identifiers can be restored after process restart. The standalone app reuses the Rust timed lyric parser and translation batch planner. Rust validates the version, dedicated asset metadata and hash for a standalone Android update, and Android checks the downloaded APK against its installed signing identity.

[Standalone Android architecture and verification boundaries](ANDROID_NATIVE.md) records the remaining feature and device requirements. No migration phase closes in this revision.

## v0.1.470 standalone Android playback and catalogue integration

Android reads seekable Telegram byte ranges through the Rust stream planner and binary TDLib JNI bridge. Media3 owns playback and the media session. The service advances captured queues, persists scoped playback positions and preloads the next Telegram item. The standalone catalogue adds a revision-checked Mixed Media projection and reuses native playlist, favorite and metadata operations.

Rust formatting, strict Clippy, 97 Rust tests, 84 ABI export comparisons, C and JVM JNI integration, synthetic 100,000-row Music, On Device and download checks, and Worker and release tooling suites passed. Flutter analysis passed. The full Flutter suite passed 899 tests with 32 skips. The Kotlin and Compose build and three Android JVM tests passed. A locally signed ARM64 debug APK passed package ABI and 16 KiB ELF and ZIP alignment checks.

The native Android target still has open [feature parity and installed verification requirements](ANDROID_NATIVE.md). The existing Flutter release path remains available.


## v0.1.469 standalone Android target

The [Android implementation and release boundaries](ANDROID_NATIVE.md) record the Compose app and its open parity requirements. Rust exposes paged published channels and compatible offline import and lookup. JNI exposes native lyric cues, spectrum and listening summaries. The regular Flutter Android publisher remains active while the standalone build has open functionality and installation gates.

Linux verification passed 94 Rust tests, strict Clippy, the standalone C and JVM JNI hosts, and all 84 ABI export comparisons. The full Flutter regression suite passed 899 tests with 32 skips. Worker type checking and 13 Worker tests, 45 Android tooling tests, and 11 release-policy tests passed. Synthetic 100,000-entry checks and interrupted Telegram catch-up passed. The older Rust core could index a file saved through the new native download operation.

The Android Gradle distribution could not be downloaded in the executor. Kotlin, Compose, Android APK and instrumentation verification remain open. The standalone target has implementation gaps as detailed in its architecture document.


## v0.1.468 shared backend and native host status

This revision extends the shared production backend and ships Android Kotlin/JNI, Windows C# and macOS Swift host bindings. Phases 11 and 12 remain open. The standalone C and JVM hosts exercise the application without Flutter. Production Flutter retains the established compatibility paths where native coverage is partial.

| Area | Result in this revision | Implementation remaining |
| --- | --- | --- |
| Library and metadata | Rust accepts explicit Unicode Video caption labels and resolves associated episode codes. The 100,000-row Video fixture verified alias reconciliation, merge, split, batch moves and revision-checked playback. On Device reads bounded AIFF and AIFF-C metadata from files or supported document grants. | Ambiguous releases, the full legacy collection edit and inheritance resolver, provider-heavy presentation parity and additional metadata outside bounded provider reads. |
| Telegram and vaults | The application plans first sign-in from the existing vault and a platform-generated database key. Standalone hosts can write the compatible protected settings. Account changes invalidate media leases and TDLib correlations, and saved selection and resume intent commit together. | Portable encrypted archive import, account database swap and rollback, plus remaining Flutter orchestration of TDLib and OS channel calls. |
| Playback, streaming, downloads and background execution | Native hosts can request HTTP range responses. The production download loop follows the Rust plan for progress and yielding the TDLib file to playback. | Flutter and native adapters still execute player, loopback, cache transfer and file-write effects. Complete the shared playback and resume projection and restart recovery for general background work. |
| Artwork, lyrics and translation | Native APIs expose cache, identification and lyric timing primitives. Production lyric lookup and translation use Rust source ordering and batch limits when a current core is present. | Provider I/O, credentials, cooldowns, results assembly and translation and artwork cache orchestration still use Flutter workflows. |
| Settings and merge-only sync | A native app can seed an empty replica from an exact matching compatibility checkpoint, preserving raw pending rows, tombstones and cursor. Older cores can still reopen the settings and queue journal. | Flutter still projects encrypted credentials, portable settings and user data into the production model and sends Worker requests. Complete bidirectional installed migration. |
| Listen Together | Room leases guard commands against a replaced room session. Native state retains clock and retry policy and the production host sends the lease with its operations. | Authenticated room I/O, delivery and membership and playback effects remain host workflows. |
| Native APIs | Kotlin/JNI and Swift session APIs, all 84 C# imports, and platform vault adapters are included. The C declarations and exports remain ABI 1. | Build, exercise and sign real Kotlin, .NET and Swift target apps, then verify feature parity on installed packages. |

### Automated verification

- Linux Rust release build, formatting, strict Clippy and 92 unit tests passed. C11/C++17 header checks and all 84 export names matched the compatibility baseline. The independent C host and its ASan/UBSan-instrumented build passed with leak detection disabled. The JVM fixture passed against the JNI bridge and synthetic TDLib. The C# imports match the header. The Windows GNU cross-check type-checked the vault module.
- Full Linux Flutter passed 899 tests with 32 skips, with the production-path fixture flags enabled. Fatal-info analysis passed. The runner used loopback networking for test traffic.
- Worker TypeScript checking, all 13 Worker tests, its local deployment bundle dry run, 44 Android tooling tests, 11 release-policy tests and visualizer source checks passed.
- Synthetic native and Flutter coverage exercised 100,000-entry Music, Single Series and Mixed Media Video, On Device and managed downloads. Telegram broker fixtures applied missed edits, an addition and a deletion after restart at 100,000 Music and Video rows each. Settings and queue state survived an older-core → updated-core → older-core reopen. Playback fixtures exercised captured queues with synthetic media and backends.

### Verification requiring external access

The Linux environment does not have an installed Android, Windows or macOS target, the target SDKs and full toolchains, or authorized live Telegram and provider test credentials. Installed 100,000-entry acceptance, real multi-account changes, live provider reconciliation, Android document grants and revocation, platform vault execution, playback and audio routing, native host packaging, and installed upgrade and downgrade still require those environments. Synthetic repository and playback tests do not cover those gates.

## Phase 11D history

## v0.1.467 verification and outstanding acceptance

Phase 11D remains open. The Linux release core and synthetic Flutter production paths are verifiable here. Installed app behavior, live Telegram and remaining legacy catalogue paths still determine phase closure.

### Implementation checklist

- [x] Move Rust-resolved Video collections as a unit through portable merges, including provider aliases and related seasons. Explicit media moves and splits still take precedence. The native catalogue accepts explicit episode markers with a wider range of title punctuation and non-ASCII release names. Supported saved compatibility projections can reset a sole inherited pin by identifying its pinned source.
- [ ] Finish Rust parity for ambiguous captions and filenames and structural edits over compatibility projections that still require Dart reconciliation. Competing inherited pins still need the complete resolver. Verify Single Series and Mixed Media presentation with installed provider results.
- [x] Bootstrap saved sessions through the native application service. Windows opens DPAPI directly. Android and macOS invoke their existing protected vault adapters. Scope digests survive restart, protected proxy settings are sent through native authorization, and protected sign-out removes saved API details without deleting TDLib's database key. Graceful desktop shutdown preserves saved resume intent.
- [ ] Finish native ownership of portable archive import, account database replacement and initial sign-in vault creation. Flutter still coordinates these host flows and mobile OS method-channel dispatch. Verify actual account switching, sign-out and restored proxy behavior on the installed targets.
- [x] Read provider-granted seekable file ranges without reading surrounding data, while retaining whole descriptors and bounded pipe sampling. Read RF64, BW64 and PCM or float WAVE_FORMAT_EXTENSIBLE containers. Stable IDs and the playback source remain unchanged.
- [ ] Verify Android grants, revocation and document-provider runtime behavior. Unknown or slow non-seekable providers still use filename and playback-derived metadata when the bounded sample cannot reach the required headers.
- [x] Pass the Linux Flutter 100,000-entry fixtures for Music, Single Series, Mixed Media, On Device and managed downloads, including the captured playback windows.
- [ ] Complete installed 100,000-entry acceptance across Music, Single Series, Mixed Media, On Device and managed downloads. Release-ABI and Flutter fixtures exercise bounded browsing and queue advancement with synthetic data. Actual package upgrades, downgrades and output-device playback remain external gates.

### Verification on this revision

| Check | Result |
| --- | --- |
| Rust and ABI | 86 tests passed. Rustfmt, strict Clippy, Linux release build, standalone C host and C11/C++17 header checks passed. All 84 exports match v0.1.466. The Windows DPAPI authorization and vault code type-checked for Windows GNU. |
| Worker and tooling | All 13 Worker tests, TypeScript checking, 44 Android tooling tests, 11 release-policy tests, release-note validation and visualizer source checks passed. |
| Release-ABI scale | Music, Single Series, Mixed Media, On Device and managed-download synthetic 100,000-entry checks passed. Automatic reconnect applied missed edits, a new post and a deletion after restarting simulated Music and Video clients. |
| Core compatibility | v0.1.466 read the upgraded 100,000-track Music repository. Both cores rebuilt the derived Video projection and returned the same stored playback queue across upgrade and downgrade. |
| Flutter full suite | 899 passed and 32 skipped with all production-path scale flags enabled. Static analysis with fatal infos passed. The protected bootstrap and proxy suite also passed all 23 tests in isolation. |
| Flutter production-path fixtures | The isolated scale suite passed all 19 tests. First Songs render was 4.13 s, with zero rows restored at startup, browse windows up to 64 and queue windows up to 128. The managed download refresh and queue checks took 6.09 s. Test playback used fixture media and fake backends. |
| External services | A fresh public AniList result was used to reconcile a synthetic episode and film through their actual side-story relationship in Rust. TMDB credentials, a live Telegram test account and installed platform access were unavailable. |
| Installed targets | The runner has no Android SDK or installed test device and is Linux-only. Platform credential access, document grants, hardware A/V and installed upgrades and downgrades remain unverified. |

### Single Series performance on 100,000 synthetic rows

Both Linux x64 release cores ran the same fixture in separate processes. All 18 browse and three queue results matched. RSS measures process growth and includes the Rust library and harness. A separate Flutter VM-service probe forced collection before and after browsing and queue capture. The Dart isolate retained about 1.06 MiB more in each release. The pre-existing synthetic fixture was present for both samples. Both repository sizes start from fresh fixture databases. SQLite can reuse freed derived pages after an upgrade. Browse results are medians of five warm calls per case.

| Measurement | v0.1.466 | v0.1.467 |
| --- | ---: | ---: |
| Cold preparation | 2,341 ms | 1,626 ms |
| Retained RSS after preparation | 7.52 MiB | 7.77 MiB |
| Retained RSS after browse and queue captures | 9.46 MiB | 9.85 MiB |
| Repository growth after projection and three captures | 84.34 MiB | 71.34 MiB |
| Title page at offset 80,000 | 3.37 ms | 1.07 ms |
| Artist page at offset 80,000 | 4.26 ms | 1.38 ms |
| Adjusted-duration page at offset 80,000 | 4.82 ms | 5.16 ms |
| Full title queue capture | 469 ms | 279 ms |
| Filtered title queue capture | 55 ms | 66 ms |
| Full adjusted-duration queue capture | 802 ms | 733 ms |

Repeat the Dart heap probe by setting AURALIS_VIDEO_HEAP_FIXTURE=1 and AURALIS_VIDEO_PUBLICATION_FIXTURE=1 and running `flutter test --enable-vmservice test/library_phase4_test.dart` against the selected release core.

The loopback-only Flutter runner used SHA-256-verified SDK dependencies and the project's existing lockfile. The suite uses fake or fixture media transports for playback. Run the existing scale fixtures with a matching release core and the fixture flags listed below.

## v0.1.466 implementation and release gate

Phase 11D remains open. This source revision includes native implementation changes and synthetic verification across all four media paths. Closure still requires complete compatibility parity and the packaged acceptance run.

### Implementation checklist

- [x] Persist Single Series presentation by account repository, Video publication revision and provider policy. Stage classification in bounded pages, store compact sort ranks, and use indexed full-channel and edition windows. Capture the selected order through SQLite and preserve the existing durable queue format.
- [x] Recognize explicit bracketed and versioned episodes, numbered extras and season-zero specials. Preserve labels and pins inherited through automatic provider aliases. Restore automatic metadata for a compatible saved collection when removing its sole direct pin.
- [ ] Complete native Video handling of ambiguous releases and provider-heavy Single Series and Mixed Media combinations. Compatibility catalogue structural moves, merges, splits and ambiguous or inherited metadata resets can still require Dart reconciliation. Verify live provider results before marking parity complete.
- [x] Recover the last selected Telegram scope and resume intent through the application ABI. The standalone host can use the platform's existing protected session and proxy formats without a Flutter engine. Native authorization checks the account scope and applies the chosen startup route.
- [ ] Finish moving packaged bootstrap off Flutter's protected settings read. Verify live multi-account sign-in, proxy failure recovery, process restoration and sign-out on each platform. Runtime coverage for Windows DPAPI, Android Keystore and macOS Keychain requires installed builds under the appropriate app identity.
- [x] Read additional QuickTime keyed metadata and leading FLAC ID3 tags. Keep the document read limits, stable media identities and the filename and playback-duration fallbacks.
- [ ] Complete remaining uncommon metadata and long or slow non-seekable provider cases. Verify Android persisted grants, revocation and actual media playback.
- [x] Exercise all six native Music views and sorts on a 100,000-track publication. Album search by artist now uses the same semantics for single- and multi-channel queries. Verify bounded Music queue capture, committed updates, managed repair and automatic reconnect repair through the release ABI with synthetic TDLib.
- [ ] Pass the packaged 100,000-entry production gate for Music, Single Series and Mixed Media Video, On Device and managed downloads. Measure retained Dart heap and installed playback. Verify upgrades and downgrades with installed app packages.

### Verification on this source revision

| Check | Result |
| --- | --- |
| Rust and ABI | 84 tests passed, including account scope, queue ordering, stale revision rejection and bounded metadata parsing. Rustfmt, strict Clippy, Linux release build, the standalone C host, C11 and C++17 header checks and the 84-symbol comparison passed. The isolated Windows DPAPI module compiled for Windows GNU. |
| Worker and release tooling | 13 Worker tests and TypeScript checking passed. 44 Android tooling tests, 11 release-policy tests, release-note generation and visualizer source checks passed. |
| Music, synthetic | 100,000 native rows through all six views and sorts. The older core read the upgraded Music repository and returned the same first page. |
| Video, synthetic | 100,000 native rows. Single Series pages and queue windows matched v0.1.465 on the paired workload. Mixed Media probes covered provider alias reconciliation, renames, moves and revision-checked membership. |
| Telegram, simulated TDLib | Both Music and Video resumed an interrupted repair on 100,000 rows. Both manual broker repair and the automatic reconnect trigger applied missed prefix and tail edits, a new post and a deletion. No live credentials or real Telegram traffic were used. |
| On Device and managed downloads, synthetic | Each fixture indexed 100,000 files split between Music and Video, captured two bounded playback queues, applied an incremental deletion per media type, and kept the earlier queue snapshot readable. The local fixtures use synthetic paths and sidecars. |
| Flutter, Dart memory and packaged acceptance | Pending. Automatic execution review rejected the offline Flutter dependency step after it attempted to reach a cloud metadata endpoint. No Flutter test or installed-device result from this revision establishes the production gate. |
| External runtime | Live Telegram and metadata providers, OS vault access, installed document grants and revocation, audible and visible playback and installed upgrades and downgrades remain pending. |

### Single Series performance on 100,000 synthetic rows

Linux x64 release builds used identical fixtures in separate Python ABI processes. All 18 browse cases and three queue cases produced the same row and presentation digest. Warm page timings are medians of five calls per case. RSS is the change in the combined native benchmark process after the call. Dart heap and installed playback timings are pending.

| Measurement | v0.1.465 | v0.1.466 |
| --- | ---: | ---: |
| Retained RSS after initial preparation | 73.22 MiB | 7.32 MiB |
| Retained RSS after browse and playback capture | 77.75 MiB | 9.27 MiB |
| Cold preparation and indexing | 559 ms | 1,971 ms |
| Repeat preparation | 540 ms | 1.04 ms |
| First 64 rows, five default sorts | 0.56–1.29 ms | 0.99–1.70 ms |
| 64 rows at offset 80,000, five default sorts | 0.60–0.91 ms | 3.24–3.82 ms |
| 64 rows at offset 768 in a 1,000-row edition, five default sorts | 0.98–1.52 ms | 1.03–1.29 ms |
| Duration overrides, deep full-channel page | 0.94 ms | 5.55 ms |
| Full title-order capture and subsequent 128-row read | 263 ms / 8.71 ms | 325 ms / 1.03 ms |
| Filtered title-order capture and subsequent 128-row read | 66 ms / 8.73 ms | 44 ms / 1.22 ms |
| Full adjusted-duration capture and subsequent 128-row read | 745 ms / 19.24 ms | 732 ms / 1.28 ms |
| Repository growth after projection and all three queues | 48.28 MiB | 84.34 MiB |

Repeat the release-ABI checks with `tool/test_phase11d_native_scale.py`, `tool/test_video_native_projection.py`, `tool/benchmark_video_series.py` and `tool/test_telegram_repair_restart.py`. Set `AURALIS_CORE_PATH` for the Video and Telegram tests. Set `AURALIS_RECONNECT_REPAIR=1` for the automatic reconnect restart check. For a packaged Flutter runner, enable `AURALIS_MUSIC_QUERY_FIXTURE`, `AURALIS_VIDEO_PUBLICATION_FIXTURE=1`, `AURALIS_DEVICE_LIBRARY_FIXTURE=1` and `AURALIS_OFFLINE_QUEUE_FIXTURE=1`, using the Rust library built from the same source.

Earlier results below are historical checkpoint measurements.

## Saved catalogue edits and restore continuation

### Implementation checklist

- [x] Apply explicit collection renames and provider title pins directly to a pinned SQLite projection, including projections created by the compatibility catalogue. Rust updates poster and search rows and publishes a fresh revision while retaining member and episode order. Flutter stages the same portable edit and can reopen the current collection without loading the channel's track history.
- [x] Extend native release classification for recognized uploaders, release checksums, dash-delimited and versioned episodes, ranges, short uppercase title suffixes, and season-zero specials. The Single Series view also resolves supported unseasoned numbered releases against channel or provider evidence.
- [x] Queue the saved MTProto route from the Rust restore broker before TDLib configuration. A route failure produces a credential-free UI event without aborting the account restore. The platform vault still controls access to the saved route.
- [x] Read declared fragmented MP4 movie duration and retain trailing metadata for unknown-size non-seekable documents that reach EOF within the sampling budget. Larger or slower streams keep the bounded fallback.
- [ ] Finish native classification of remaining ambiguous releases and the legacy compatibility paths for structural collection edits, metadata resets, and provider reconciliation.
- [ ] Finish standalone Android and macOS vault integration and the remaining Flutter dependency on protected account settings during bootstrap.
- [ ] Complete metadata recovery for unsupported container forms and documents that exceed the read limits.

The source remains at **v0.1.465**. The new catalogue edit and restore request fields use existing C ABI exports.

### Local verification

Six focused Rust checks passed, covering catalogue renames and title pins, release classification, fragmented and non-seekable MP4 metadata, Telegram restore with proxy dispatch, and Single Series browse and queue parity. Rustfmt, strict Clippy and Dart fatal-info analysis passed. The Linux release build retained all 84 C exports.

### External verification

Packaged Flutter acceptance, live Telegram and provider results, platform vault runtime checks, installed document grants and playback, and upgrades remain open.

## Single Series and standalone recovery continuation

### Implementation checklist

- [x] Use one revision-bound native Single Series ticket for supported Video publications. Rust resolves provider aliases, seasons, split cours and known named editions, formats labels and artwork references, and returns filtered 64-row browse windows. Playback captures the same edition and sort into the existing Rust queue. Flutter projects these results and uses the existing provider service for unresolved candidates, with at most 128 distinct candidate IDs per ticket. Compatibility paths stay available for older cores and filenames the native grammar cannot resolve.
- [x] Persist the last explicitly selected Telegram scope in the primary account repository. An independent host can recover that opaque scope, bind it with the existing application command, recover its resume intent and validate its vault during Rust authorization. Clearing the selection removes the saved scope. Upgraded installations populate the record when they next bind an account.
- [x] Read footer metadata from non-seekable On Device documents that complete within the sampling budget. Rust retains a compact head and tail for supported streams of up to 32 MiB and can read trailing MP4 atoms and Ogg granules. Rust reads metadata outside the index write transaction and verifies the staged row and scan generation before publishing. Small MP3s without a Xing or VBRI count can derive duration from their actual frame sequence.
- [ ] Extend the native Video grammar for ambiguous release names and complete direct presentation and manual reconciliation for the remaining compatibility catalogues. Provider requests for unsupported or ambiguous matches still use the existing metadata service.
- [ ] Complete standalone platform-vault integration on Android and macOS and remove the remaining Flutter startup dependency on protected account settings and proxy preparation.
- [ ] Complete duration and footer recovery for files outside the supported container forms and for slow, oversized or unknown-size non-seekable provider streams.

The implementation remains at **v0.1.465**. The Single Series operations share the existing Music query ABI and Video queue service. The device index refreshes the affected metadata entries while preserving file identities and document URIs.

### Local verification

Five targeted Rust checks passed for provider-backed Single Series browse and queue parity, stale publication rejection, Telegram scope recovery and clearing, non-seekable MP4 metadata, MP3 frame duration, and document metadata refresh. Rustfmt for changed files, strict Clippy and Dart fatal-info analysis passed. The Linux release build retained all 84 exports from the original C header.

### External verification

Packaged Flutter acceptance, live Telegram and provider results, platform vault runtime behavior, installed document-provider grants and revocation, device playback, and upgrades remain open. These checks are separate from the remaining production implementation.

## Managed-repair continuation

### Implementation checklist

- [x] Reuse the Rust broker for reconnect catch-up. The host registers the selected Music publications and active Video publication. Rust owns connection transitions, applies the existing concurrency limit, cancels work for removed selections, and emits completion and failure events. Native live-write failures can schedule a repair for the affected publication. Manual refresh still uses the existing scan and repair commands.
- [x] Track Telegram channel identity, title, photo, main and archive membership, and folder membership per TDLib client in Rust. The native request queue resolves unknown listed chats. The packaged host renders the native state and keeps compatibility paths for older cores.
- [x] Route packaged saved-session authorization through native scope-checked vault restore. On Windows the restore command opens the existing DPAPI file. Android and macOS use the existing platform vault adapters and give Rust the credentials and expected account scope.
- [x] Extend native Video projection for explicit scene filenames, labelled captions, numbered specials and numbered films. Reuse the franchise graph for provider sequels, split cours, parent and side-story links and ambiguous crossover lineages. Native projection resolves supported aliases and applies portable redirects and assignments before committing the revision. Native Single Series browse and queue capture can use provider-independent sorts.
- [x] Extend On Device metadata with AAC frame duration, MPEG program and transport clocks, Ogg Theora comments and granule duration, and older ID3 tags. Seekable document descriptors can report size through seek. Small non-seekable documents can be sampled through EOF under the existing time limit. The source URI and stable media ID are preserved.
- [ ] Migrate general Video release classification that still falls back through the Dart cleaner and complete parity for provider-heavy Single Series presentation, title ordering, edition filtering and queue capture. Complete manual reconciliation for projections that still need the compatibility catalogue engine.
- [ ] Move the remaining account bootstrap and platform adapter ownership into the independent native host. Flutter still reads protected account settings to bind repositories and apply proxy configuration before restoration. Android and macOS standalone hosts still require their platform vault adapter.
- [ ] Complete metadata for documents with end-of-file metadata beyond the bounded sample on non-seekable providers and formats whose duration still depends on playback probing. Large or slow provider streams retain the filename and runtime fallback.

The source version stays at **v0.1.465** while these production paths remain open. The continuation uses additive request fields and operations on existing C exports. Existing repository and portable edit formats remain readable.

### Local verification

Nine targeted Rust checks passed for reconnect repair, ordered chat state, delayed chat lookup, container metadata, Video classification, provider alias and sequel reconciliation, portable edits, and native queue capture. Strict Clippy, Rustfmt for changed Rust files, and Dart fatal-info analysis passed. The Linux release build retained all 84 exports from the original C header, which also compiled as C11 and C++17. The release On Device ABI read AAC, MPEG-TS, MPEG-PS, Ogg Theora and ID3v1 fixtures.

### External verification

- Packaged Flutter all-mode acceptance, including the full 100,000-entry gate, still needs an approved runner. Previous scale results are recorded below.
- Live Telegram sign-in, session restoration and missed update reconciliation still need a real account. Live provider reconciliation and Windows DPAPI, Android Keystore and macOS Keychain runtime checks still need their respective services or platforms.
- Installed Android document providers, persisted grant restoration and revocation, real audio and video playback, and installed app upgrades still need devices.

## v0.1.465 managed-repair checkpoint

### Implementation checklist at the checkpoint

- [x] Execute Video history pagination and parsing in the existing TDLib scanner. Publish to the account repository and consume pinned Video history pages from the packaged app.
- [x] Commit Video live updates and permanent deletions. Apply committed deltas through the existing Video reconciliation entry point.
- [x] Build and refresh supported explicit episodic Video catalogues in Rust. Browse posters and collections and capture playback from revision-aware native queries without loading Dart history pages.
- [ ] Make Video classification, provider-backed reconciliation, season and episode grouping, every view and queue native. The native projection now accepts supported edition suffixes and explicit episode ranges. The provider-backed path accepts labels, pins and assignments when the existing family graph remains valid. Bulk selection and manual identification use saved collection membership and paged metadata. General ambiguous release forms, complex franchise links, provider-backed Single Series presentation and combinations that redirect provider aliases still use compatibility processing.
- [x] Index managed offline downloads for Music and Video in Rust. Validate persisted sidecars, deduplicate by media ID, detect file changes on scan and app writes, and browse in 64-row windows.
- [x] Capture managed download playback against the selected native browse revision. Use bounded Rust queue windows for Music and Video. Route seek-by-ID and explicit queue edits through the native repository.
- [ ] Finish general On Device metadata and installed-device verification. Rust now extracts Xing, Info and VBRI MP3 duration where a frame count is available, and reads global Matroska and WebM title, artist and album tags. Earlier metadata support and the bounded Android document prefix reader remain available. Other containers and metadata beyond a non-seekable prefix still use filename or playback runtime fallbacks. Installed-device grants, revocation and playback require device checks.
- [x] Run main, archive and folder discovery through the native TDLib broker. Native clients can perform the same continuation sequence through the C ABI.
- [x] Persist Telegram resume intent in the scoped application repository. Expose resume state to native clients and use the Rust foreground recovery decision in Flutter.
- [ ] Finish independent account restoration and lifecycle, including platform vault integration. Native Windows DPAPI restore and scope-verified platform vault input remain available. A single native broker request now advances a Music or Video repair across history pages, deletion batches and the persistent restart cursor. Flutter still selects which channels to repair when a connection returns and maintains the visible chat mirror. Platform vault runtime and live restored-account checks are pending.
- [x] Drive selective Music search from the FTS candidate set and scope repairs when the native error identifies a channel.
- [x] Persist the native Music and Video history repair cursor across process restarts. Resume the interrupted filter and recheck its earlier pages and the other filter before deleting missing rows.
- [ ] Verify catch-up against a live Telegram account and complete Music query acceptance. The managed broker fixture passed process restart at 100,000 rows separately for Music and Video. Previous selective two-channel Music search matched source results and measured a 10.12 ms warm median on Linux. Broader query modes, installed-device timing and live Telegram catch-up remain open.
- [ ] Meet the full 100,000-entry production acceptance gate for all three libraries. The native Video fixture passed provider collection rename, batch moves, revision-bound membership and bounded browse and playback at 100,000 rows. Earlier fixtures cover packaged Music, managed downloads and On Device individually. All-mode packaged parity and installed-device playback remain open.

## Managed repair, bulk Video edits and On Device tags

The source remains at **v0.1.465**. The existing authorization, scan, catalogue and device exports support the added request shapes. The packaged clients can use the native repair broker for incremental publication repairs. The broker advances each job once per poll and returns one completion, keeping its internal network request IDs separate from the host queue. Two repairs can progress concurrently. Aborting a process preserves the existing SQLite cursor, and reconnect repair validates missed edits and deletions before completing.

Video bulk selection validates media ownership in batches of up to 128 against the catalogue revision. Manual identification searches paged collection metadata for an existing provider match. Native assignments keep user-selected destinations and edition metadata consistent with the current family graph. Redirects that change the family graph still use the complete compatibility path.

The release On Device ABI read a VBR MP3 duration of 3,030 ms and the title, artist, album and 1,000 ms duration of a Matroska fixture. Metadata reindex stamps refresh previous records as needed. The file IDs and playback sources retain the existing format.

### Local verification

- All 70 Rust tests, Rustfmt, strict Clippy, Dart fatal-info analysis, the Linux release build, the standalone C host and C11/C++17 header checks passed. The release library keeps all 84 exports from the previous checkpoint.
- The managed repair fixture seeded 100,000 rows per library, exited during a repair and resumed from the durable cursor. A Music repair resumed at 99,300 and a Video repair at 99,720. Both applied an unseen edit at each end of the history, an addition and a deletion through one repair command.
- The 100,000-row native Video fixture verified provider-backed manual edits, bulk lookup and rejection of a stale catalogue revision. Playback still uses bounded queue windows.

To repeat the managed restart check, set `AURALIS_CORE_PATH` to the release library and run `AURALIS_MANAGED_REPAIR=1 python3 tool/test_telegram_repair_restart.py`.

### External verification

Packaged Flutter all-mode acceptance remains open. Earlier Flutter SDK execution was blocked by automatic review, and an isolated network namespace is unavailable in this workspace. Live Telegram synchronization, protected-vault runtime behavior, and installed-device grants, playback and upgrades still require their respective accounts and devices.

## Continuation from the native progress checkpoint

The source and ABI remain at **v0.1.465**. The native paths still use the existing catalogue projection, portable edits, device index and Telegram authorization export.

Implementation still open includes broader Video classification and provider grouping, some provider-backed and bulk-edit Video views, remaining On Device containers, and native ownership of reconnect scheduling. Native title ordering is enabled only when the projection verifies compatible plain labels. Installed Android and macOS hosts still provide their platform vault adapter.

Local verification included the 100,000-row native Video fixture, the 100,000-row cross-channel Music comparison, the standalone C host, C11 and C++17 header checks, Dart analysis, strict Clippy and the Linux release build. The release library retains all 84 checkpoint exports. The Windows DPAPI adapter compiled for the Windows target. Targeted Rust tests covered sequel numbering, queue and browse ordering, protected account scope checks, FLV and Ogg metadata, and Music search with committed edits and deletions.

Packaged Flutter parity and the full production acceptance gate require an approved runner. Network-isolation checks with the available namespace tools could not create a network namespace here. Live Telegram reconnect and provider responses, Windows DPAPI runtime access, and installed-device document grants, playback and upgrades require external verification.

## Native Video, Telegram restore and On Device checkpoint

The source version stays at **v0.1.465**. Supported Video projections keep their existing cache and portable edit formats. Native callers still use the existing request exports. The restore command accepts credentials from the caller’s platform vault and leaves authorization results to TDLib’s ordered events.

### Implementation still open

- Video compatibility paths still handle wider filename classification, compound franchise and edition changes, some bulk edits that load the full index, and provider-backed Single Series presentation and sorting.
- Standalone clients still need a platform vault adapter. The Flutter service still owns the browse mirror, the remaining Telegram chat events and reconnect scheduling.
- Additional container parsers and metadata that occurs beyond a bounded non-seekable stream prefix remain open. Playback uses the original document URI and does not depend on the metadata sample.

### Local verification

- The Rust suite passed 62 tests. Targeted regressions covered same-publication provider reconciliation, exact edition queue checks and ASF metadata. Dart analysis with fatal infos, Rustfmt, strict Clippy, the Linux release build, the standalone C host and the C11/C++17 header checks passed. The release library retains all 84 exports from the cold checkpoint.
- The new 100,000-row Video fixture passed Rust episode identification, manual rename and move, a 64-row Single Series browse, revision-bound capture with two 128-row queue windows, and AniList alias reconciliation against the same publication. Run `AURALIS_CORE_PATH=/path/to/libauralis_core.so python3 tool/test_video_native_projection.py` to repeat the synthetic release C ABI fixture.

### External verification

- Live Telegram sign-in, restored account catch-up, provider requests against live services, and installed-device grants, revocation, playback and upgrades require accounts and devices.
- The Flutter tool could not run in this environment after automatic review detected access to a cloud instance-metadata endpoint during SDK commands. Dart analysis uses the local SDK and checksum-verified locked packages. The production Flutter acceptance gate remains open.

## Work after the v0.1.465 checkpoint

- Mixed Video startup validates or builds the projection against the effective Rust Video publication on an isolate. Poster browsing uses native windows, and selected collections fetch up to 128 tracks per lookup. The production Library widget tests request zero Dart history pages on the saved path and on the supported explicit cold path.
- Saved mixed-media playback captures a Rust queue from the account Video publication. New catalogue projections include the section, provider-family and numbered-film keys needed for the existing playback rules. Flutter reads bounded playback windows for that path. Cold catalogue construction, the active-channel map and the other browse and reconciliation paths remain in Dart.
- On Device is wired into Music and Video Home. Rust indexes desktop folders and Android document batches separately from managed downloads. It publishes revisions by media type and captures playback queues. Desktop reads MP3 and FLAC text tags and MP4/M4A title, artist, album and duration. MP4 metadata is read by file offset and older index entries are refreshed in place. Android requests a persistent read grant and streams a selected document tree in bounded batches. Additional embedded metadata formats and device validation remain open.
- Changes are checked while the On Device dialog is open. Windows and macOS use recursive file notifications, Linux also checks changes below its directory watcher, and Android checks the selected provider periodically.
- Native authorization handles the status request during startup and foreground recovery. A scoped journal holds media updates received while SQLite is busy and replays them in order, including after restart. A history repair with identical rows keeps the prior browse revision. Packaged Music and saved Video repair commit changed rows as each TDLib page arrives and remove missing IDs in batches of 128 after both filters complete. The repair preserves the prior base publication and protects live updates received during the scan. Flutter checks the publication revision once it finishes and reopens changed views.
- Ordinary title, artist, date and duration pages can merge bounded sorted windows across indexed publications and live overlays. Parity tests compare those pages with the source-row query. Filtered, deep and unsupported views can still use the source-row path.
- Flutter fixtures exercise the saved Mixed Media Video path with `AURALIS_VIDEO_PUBLICATION_FIXTURE=1` and On Device with `AURALIS_DEVICE_LIBRARY_FIXTURE=1`. Both use the release Rust library selected by `AURALIS_CORE_PATH`.

- The packaged Flutter transport now asks Rust to load the trusted TDLib module, set logging, create the client and destroy it before unloading the module. The callback constructor still supports older or embedding hosts. Flutter retains credential vault access and account restoration policy.
- Music index initialization now releases its read-only connection before deriving indexes so the writer can checkpoint before browsing. Selective single-channel search searches the immutable index, excludes replaced or deleted IDs and merges matching live replacements with indexed results.

- Saved Video views rebind to fresh media references when Rust reports the same grouping fingerprint. Poster windows fetch their media references as a batch. The saved view coalesces live commits into refresh and deletion flags while retaining one refresh task.
- Rust checks the bound publication revision before capturing a saved Video queue. If the viewer selected an edition, Rust captures the queue only when its order matches the selection.

### Cold Video catalogue for explicit episodes

- Rust reads the pinned publication, groups supported explicit episodes by the existing catalogue IDs and writes the existing projection with season and episode order, poster metadata, search fragments and queue membership. The first browse and playback use the existing revision-aware native stores. Committed changes to these histories can rebuild the projection through the same native path.
- Rust builds only when the complete history matches the explicit parser and can refresh its own projection. Existing provider-enriched projections are protected by the write transaction. Flutter uses the compatibility path for other histories and manual collection edits, and provider matching and reconciliation still apply after the initial projection.

- The 100,000-video fixture built 625 collections from a cold Rust publication, browsed poster windows and captured a queue across the 128-row playback boundary. The production widget test read zero Dart history pages on both first open and a committed grouping change.
- The full Linux Flutter suite passed 919 tests and skipped 11 with all four 100,000-entry fixtures enabled. All 59 Rust tests, 13 Worker tests and 44 Android tooling tests passed. Rustfmt, strict Clippy, Dart analysis, TypeScript checking, Linux and both Android native builds, the C host and header checks, all 84 checkpoint exports and Music cache upgrade/downgrade verification passed. The two 100,000-entry Telegram process-restart checks passed with simulated TDLib.

### Native Telegram repair across an interruption

- Music and Video reuse the last committed cursor for the interrupted filter. The new pass reads the remaining tail, verifies the prefix from the head and verifies the other filter before deleting rows. Earlier search results are excluded from the new pass's deletion evidence. A rejected saved cursor is cleared so the following attempt can start at the head.
- The cursor belongs to its account repository, channel and base publication. The existing transaction commits it with the page's changes. An interruption after both filters finish starts fresh verification before continuing to remove missing rows, because a prior scan's absence evidence can go stale while the account is offline.
- The process-restart fixture passed against 100,000 Music and 100,000 Video entries through the release C ABI with simulated TDLib replies. A fresh process resumed at the saved cursor, replayed both sides of the gap and applied two edits, an addition and a deletion while preserving the base publication. Set `AURALIS_CORE_PATH` to the release library and run `python3 tool/test_telegram_repair_restart.py` to repeat it.

The full Linux Flutter suite passed 918 tests and skipped 11 with the four 100,000-entry fixtures enabled. All 58 Rust tests, 13 Worker tests and 44 Android tooling tests passed. Rustfmt, strict Clippy, Dart analysis, TypeScript checking, the Linux and two Android native builds, the standalone C host, the C11 and C++17 header checks, all 84 checkpoint exports and the Music cache upgrade/downgrade probe passed.

### Android document metadata and Video restore

- Rust requests Android file descriptors only for new or changed documents that use a supported parser. The Android adapter limits opens to the latest batch of the selected tree using its persisted read grant. Rust reads the existing tag and duration formats and keeps the indexed metadata across unchanged scans. Unavailable or non-seekable provider files keep filename metadata.
- A stale saved Video projection skips the Dart restore attempt when its fingerprint differs from the Rust publication. The existing rebuild reads history once and still applies the same Video grouping and provider policy.

The full Linux Flutter suite passed 918 tests and skipped 11, with the four 100,000-entry fixtures enabled. All 57 Rust tests, 13 Worker tests and 44 Android tooling tests passed. The Linux and two Android Rust builds, Rustfmt, strict Clippy, Dart analysis, TypeScript checks, standalone C host, C11 and C++17 headers, all 84 prior exports and the Music upgrade/downgrade probe passed. The Android app build and installed provider tests remain pending.

### Desktop file events and saved Video updates

- Desktop On Device sends watcher events to Rust in batches of up to 128 paths. Adds, edits, file moves and deletions update only affected rows and media revisions. Periodic checks and ambiguous directory events still use the full scan.
- Rust reads fixed-rate WAV duration and RIFF INFO text, FLAC duration from STREAMINFO, and Vorbis and Opus comments, including metadata packets that cross pages. An index refresh updates older rows with the new metadata.
- Saved Video views use committed Rust events for TDLib new-message and send-success updates. Compatibility hints stay available for older or unavailable native paths.

- The full Linux Flutter run passed 918 tests and skipped 11. It included the 100,000-entry Music, saved Mixed Media Video, On Device and managed-download fixtures. The On Device test verified that a file rename advances the affected revision while preserving the count and leaving an unreported Video deletion for a full scan.
- All 56 Rust tests, 13 Worker tests and 44 Android tooling tests passed. Rustfmt, strict Clippy, Dart analysis, TypeScript checking, native Linux and Android builds, the standalone application host, the C11 and C++17 headers, all 84 checkpoint exports and the Music cache upgrade/downgrade probe passed.
- The production On Device browse ABI returned embedded metadata from real WAV, FLAC, Vorbis and Opus fixtures. The saved Video fixture still uses a previously constructed catalogue and the installed Android document-provider checks require a device.

### Reconstructed Video checkpoint

The workspace reset lost the previous archive. This source recreates the saved Video playback and refresh changes and coalesces saved-view notifications during live bursts.

- The 13 targeted Video and Library tests passed, including a burst of 256 commit notifications without a Dart history reload, stale-queue rejection and exact edition order.
- All 54 Rust tests and 13 Worker tests passed. Both Android native builds, strict Rust and Dart checks, the standalone application host, C11/C++17 headers, all 84 prior exports and the Music upgrade/downgrade probe passed.
- The loopback-only full Flutter run passed 917 tests and skipped 11. The 100,000-managed-download fixture timed out during the parallel run and passed on an isolated rerun. The 44 Android tooling tests also passed.

### Verification from the Telegram and Music checkpoint

- The 100,000-track Linux ABI comparison returned identical rows, counts and revisions in all six scenarios. Warm medians were 1.26 ms for title browse, 11.99 ms for substring search, 3.01 ms at offset 40,000, 1.52 ms across two channels, 1.48 ms across two channels with a live edit, and 16.13 ms for search with a live edit. Initial index builds, broader searches and installed-device timings have separate limits.
- The C host and Flutter transport fixtures validated native TDLib loading, overlapping clients, close and reopen. Real Linux TDLib also passed three two-client startup and close cycles through the authorization-state request without signing in. Android arm64-v8a and x86_64 native builds passed. The loader adds one C export and retains all 83 v0.1.465 exports.
- The full Flutter run passed 918 tests and skipped 11 with all four 100,000-entry scale fixtures and the TDLib transport fixture enabled. Dart static analysis passed.
- 54 Rust tests passed, along with strict Clippy, Rustfmt, the release build, the standalone C host, C11/C++17 headers, and the v0.1.465 compatibility probe. The migration probe opened Music with both cores after an upgrade and downgrade. Worker tests and TypeScript checking passed.
- A 100,000-entry simulated Video repair applied an unseen edit and removal across 2,502 progress frames without sending track bodies to Flutter. The original publication stayed in place.
- Native scanner tests cover Video and Music repairs, including edits, deletions, and the two-filter completion requirement. The saved Video widget test covers manual refresh, reconnect, and rendering a changed publication. It observes zero Dart history pages when the publication stays unchanged.
- The native On Device test reads MP4 metadata after a sparse 16 MiB media atom, reindexes earlier rows and checks that an unchanged repeat scan preserves its revision.

### Prior checkpoint verification

- 52 Rust tests passed. Rustfmt, strict Clippy, the release build, the C application host, C11 and C++17 header checks and the exact checkpoint comparison of all 83 exports and the old → new → old Music repository probe passed. All 13 Worker tests and typechecking, 44 Android tooling tests and Dart static analysis passed.
- The final Flutter suite passed 917 tests and skipped 11 with all four scale fixtures enabled. The Music fixture opened 100,000 tracks with zero startup rows restored into Dart, 64-row browse pages and 128-row queue windows.
- A 100,000-track native TDLib simulation repaired one unseen edit and one unseen deletion with no track bodies in scan progress frames. The base publication stayed in place.
- The native On Device fixture indexed 50,000 Music files and 50,000 Video files, scrolled to a deep page, captured both queues and verified revision changes after deletion. The run took 8.53 seconds, including two rescans and excluding fixture creation. The Flutter fixture also passed against 100,000 synthetic files, including Music advancement and Video queue windows and edits. Android document-provider verification remains pending.
- The Flutter saved Video fixture passed with 100,000 videos in 625 collections. It reopened against the Rust publication, browsed poster windows, fetched a selected collection and captured a playback queue across a 128-row page boundary. The fixture builds its saved projection through the existing Dart writer. Cold production browsing and all-mode ownership remain open.
- A prior warm 100,000-track ABI probe measured 20.24 ms for the title page, 18.19 ms at offset 40,000, and 23.60 ms for substring search. That checkpoint measured 12.43 ms and 27.43 ms for multi-channel and live-overlay probes respectively.

## Entry points

Music uses the account-scoped Music repository, its bounded browse ABI and the revision-stable native queue. Video catalogue windows and some ordered queues already use SQLite. The active view still constructs catalogue state in Dart. Continue from `TelegramService`, `telegram_scan.rs`, `telegram_video_view.dart` and `catalogue_store.rs`. Explicit local Video opens and offline copies exist. The On Device entry point is `DeviceLibraryCard`. Existing explicit-file and download paths retain their own storage and playback adapters.

See [Phase 11C ownership](PHASE_11C_OWNERSHIP.md) and [application services](APPLICATION_SERVICES.md) for the current contracts and compatibility rules.


## Verification boundaries

Live Telegram accounts, real audio output and platform upgrades require device or service verification. This environment has the Android NDK but lacks an installed Android device and the Android platform SDK needed to build the app. Verify persistent grant restoration, real providers, file changes and playback on an installed build. The Linux descriptor fixture verifies the Rust ingestion path.

## Verification at the v0.1.465 checkpoint

| Check | Result |
| --- | --- |
| Flutter Linux | 893 passed and 32 skipped in the full run. Static analysis with fatal infos passed. With PowerShell available, all 19 publisher tests and 5 packaging and workflow-cache tests passed. |
| 100,000-track Music | The production-route Flutter fixture restored zero Dart track rows at startup, showed the first Songs row at 1.87 seconds, and browsed and advanced playback with 64-row browse and 128-row queue windows. It used a fake audio backend. |
| 100,000 Telegram Video rows | The native TDLib fixture published all rows with 228,984 bytes of progress frames and exercised the repository and live edits. The Flutter Video catalogue and playback acceptance test remains open. |
| 100,000 managed downloads | The Flutter fixture indexed 50,000 Music and 50,000 Video files. Refresh, bounded browsing, snapshot capture, fake Music playback and Video queue edits completed in 7.47 seconds. |
| Rust, ABI and migration | 43 Rust tests passed. Rustfmt, strict Clippy, the release build, the standalone C host, and C11 and C++17 header checks passed. The exported symbol sets matched v0.1.465. Both cores read and refreshed the same managed download index during an upgrade/downgrade probe. |
| Worker | All 13 tests and TypeScript checking passed. |

The standalone C host verified that Telegram resume intent survives opening a new application handle and is scoped to the selected Telegram account. It also checked foreground gating and clearing the intent. The native Music benchmark with 100,000 rows exceeded the 20 ms browse goal. Warm title-page medians were 32 ms with one indexed channel, 135 ms across two channels and 180 ms with a live edit. Warm indexed substring search took 55 ms. These are local synthetic measurements.

Run the existing Flutter Music fixture with `AURALIS_MUSIC_QUERY_FIXTURE` and the managed-download fixture with `AURALIS_OFFLINE_QUEUE_FIXTURE=1`. Both require `AURALIS_CORE_PATH` to point to the built Rust library.

A managed download fixture uses the app's existing sidecar format. General folder access on Android and macOS needs platform validation. Live Telegram reconciliation, actual audio and video output, and installed-app upgrades also require service or device verification.

## Verification for v0.1.465

| Check | Result |
| --- | --- |
| Flutter Linux suite | 892 passed and 32 skipped. Fatal-info analysis passed. The run included the optional 100,000-track production Music fixture. |
| 100,000-track Music | Zero track rows restored into Dart at startup. First Songs row at 4.02 seconds and approximately 123 MiB RSS growth at that point. The fixture browsed, searched and sorted, applied a simulated portable update and advanced a 100,000-entry queue through bounded windows. |
| 100,000-entry Video | The standalone TDLib fixture published 100,000 Video rows with 228,984 bytes of progress frames and zero track bodies during scanning. Repository traversal and 256 native live edits passed. This verifies synchronization and storage, with Flutter catalogue and playback scaling still open. |
| 100,000 managed downloads | The native index processed 50,000 Music and 50,000 Video files in 6.91 seconds. It returned 64-row pages and reflected an incremental removal. This check covers saved download files and sidecars. |
| Rust and ABI | 42 Rust tests passed. Rustfmt, strict Clippy, release compilation, the C application host, and C11 and C++17 header checks passed. The two additive exports are the Video repository attachment and managed-download index. |
| Worker | 13 tests and TypeScript checking passed. |

The native Music benchmark measured a median of 22.66 ms for the first warm title page, 26.63 ms at offset 40,000 and 29.77 ms for substring search. The v0.1.464 runs recorded 23.80 ms, 42.85 ms and 37.66 ms respectively. Queue page reads at offset 40,000 took 0.56 ms. The 20 ms browse goal remains open. These are local synthetic results and exclude actual audio, live Telegram, device upgrades and end-to-end Video and On Device queue verification.
