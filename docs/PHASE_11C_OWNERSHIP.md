# Phase 11C Telegram and Library ownership

## Phase 11D work in progress after v0.1.465

| Workflow | Production ownership | Remaining dependencies |
| --- | --- | --- |
| Downloaded Music and Video | Rust indexes sidecars, publishes browse revisions, captures queue ordering and applies queue edits. | Flutter handles rendering and player I/O. Older cores retain the compatibility queue. |
| Mixed Video browse and explicit cold construction | Rust validates and incrementally repairs the effective publication. It builds and refreshes supported explicit episodic catalogues, orders their seasons and episodes, and serves poster windows, selected track rows and captured queues. Flutter coalesces refresh notifications. Saved playback checks the media revision and preserves the selected edition order. | Ambiguous titles, Single Series, manual edits and provider reconciliation still use Dart policy. |
| General On Device | Rust owns the folder index, revision checks, browse windows and queues. Rust processes desktop file-event batches and reads embedded MP3, FLAC, MP4-family, WAV, Vorbis and Opus metadata. Android enumerates documents using a persistent tree grant and supplies read descriptors requested by Rust for changes. | Broader container coverage, non-seekable provider metadata and installed-device grant and playback verification remain open. |
| Music browse and Music/Video outage repair | Rust merges indexed Music browse windows and commits history changes with the native repair cursor. After an interruption it continues the paused filter, rechecks earlier pages and verifies the other filter before the bounded deletion pass. | Other Music visibility modes can use slower source queries. Live-account recovery and the device latency gate remain open. |
| Telegram resume and live updates | Rust opens the packaged TDLib module, owns its client transport and destruction, issues typed authorization requests, persists scoped resume intent and journals updates received during database contention. | Flutter still selects the account, reads the platform vault and coordinates session restoration. Live-account and installed-platform verification remain open. |

## v0.1.465 Phase 11D integration

| Area | Production ownership | Remaining work |
| --- | --- | --- |
| Video history and live events | The existing Rust TDLib scanner validates Video and document rows, checkpoints history and publishes a stable generation to the account's Video database. The native broker commits edits and permanent deletions into the same repository. Flutter restores from bounded pinned pages. | Flutter aggregates the active channel and owns substantial classification, grouping, catalogue reconciliation and queue policy. A failed live write can still require a rescan. |
| Downloaded Music and Video | Rust validates the existing media files and sidecars, updates a rebuildable SQLite index, deduplicates media identities and serves visible pages and lookup. Flutter retains the download and playback adapters. | Starting download playback still assembles the existing explicit queue in Dart. General device-folder access, file watching and embedded metadata extraction are open. |
| Telegram discovery | Rust advances main, archive and folder list requests, filters supported channels and resolves unknown IDs using the existing broker. | Flutter retains account orchestration, secure-storage adapters, chat-event projection and reconnect policy. Offline coverage of edits and deletions has no validated incremental checkpoint protocol yet. |
| Music | The Rust query repository and existing durable playback queue remain. Selective substring queries use matching FTS rows first. Known live-write failures can repair the affected channels. | Unknown gaps still require selected-channel scans. Other query paths and device latency need separate verification. |

The [migration checklist](MIGRATION_PROGRESS.md) records which acceptance conditions are still open.

## v0.1.464 Music query cutover

| Workflow | Production ownership | Dependencies and limits |
| --- | --- | --- |
| Startup and publication | Rust publishes account-local Telegram history and live edits. Flutter reads channel counts and revision headers, then requests visible windows. Rust imports compatible earlier SQLite or JSON snapshots when provenance indicates a legacy source. | Offline catch-up can still rescan selected histories. Older builds and development transports without the packaged repository use the compatibility path. |
| Browsing, search and sort | Rust serves songs, artists, album groups and detail, favorites, recent tracks, playlists, bounded previews and the Home mix. Persistent fields, trigram search and groups accelerate supported single-channel views. | Flutter presents existing layouts, supplies listening counters and artist aliases, and retains up to six 64-row windows per browse view. Multi-channel, alias and live-overlay queries can require sorting or grouping more rows. The existing UI has no separate Albums page. |
| Collections and overrides | Rust commits local playlist membership and name edits, favorites and title, artist and album override patches in the Music database. A DB transaction applies the compatible playlist and favorite projection after sync and backup restore. | Flutter retains portable IDs and photos for backups and the existing Worker protocol. Artist merge history and listening statistics still use portable Dart state. Track metadata overrides are local repository data and have a native API. |
| Playback | Rust captures a selected query revision as a durable, account-scoped queue. Flutter retains up to six 128-row queue windows and can seek by position. Native ordered rows survive edits, replacement publications and queue recovery. | The existing 500-entry portable limit applies to synchronization. Android system controls receive a 64-entry window for a query queue. Explicit queues for downloads, small Home selections and room playback keep the established paths. Physical playback still uses the native audio backend and the existing Telegram source adapter. |
| Cache management | Flutter streams pinned repository windows and prepares artwork and lyrics with the existing adapters. | The detailed report retains the first 200 issues on the query path. Cache inventory remains proportional to cached files. |
| Compatibility | v0.1.463 can read the existing Music publication and portable representations. Native queue and override tables are additive. | Device upgrades, physical playback and live Telegram and Worker deployment require separate verification. Video Library retains its existing ownership. |

### 100,000-track production-route fixture

Linux x64 with Flutter 3.47.1, Dart 3.13.1 and the packaged release ABI. The same synthetic publication was opened by both versions. Startup timing begins before the widget app mounts and ends when the first Songs row is rendered. RSS is the process delta at that point and includes the Flutter engine and isolates. These are single, locally observed runs.

| Measure | v0.1.463 | v0.1.464 |
| --- | ---: | ---: |
| Tracks restored into Dart from startup pages | 100,000 | 0 |
| First Songs row | 20.73 s | 6.25 s |
| RSS growth at first Songs row | 368.2 MiB | 130.4 MiB |
| Largest Music browse response | 64 rows | 64 rows |

The cutover fixture also selects and advances a queue of 100,000 tracks, switches sort, searches and opens artist groups, edits a playlist and favorite, and applies a simulated portable favorite update. It records 324 browse rows and 512 queue rows cumulatively across those interactions. No browse or queue response exceeds 64 or 128 rows respectively. Audio uses the normal player controller with a fixture source and a fake output backend.

The native TDLib simulation published 100,000 tracks in both releases. Each sent 90,984 bytes of scan progress frames without track bodies. The cutover's simulated publication took 1.66 seconds, compared with 2.24 seconds for the checkpoint in separate runs. Both retain the existing catch-up protocol.

### Paired release ABI benchmark

Both release cores received the same 100,000-row SQLite fixture on Linux. Medians use seven requests after the initial request. End-to-end values include the production FFI call, host copying and JSON decoding. The per-case response size is for v0.1.464.

| Query | v0.1.463 median | v0.1.464 median | Response |
| --- | ---: | ---: | ---: |
| Songs by title, first page | 121.73 ms | 23.80 ms | 9,825 bytes |
| Songs by title, offset 40,000 | 149.56 ms | 42.85 ms | 10,432 bytes |
| Song substring search | 148.18 ms | 37.66 ms | 10,426 bytes |
| Artists by newest, offset 128 | 320.25 ms | 23.33 ms | 3,451 bytes |
| Favorites, 33 IDs | 9.39 ms | 21.89 ms | 5,096 bytes |
| Ordered playlist, three IDs | 8.99 ms | 22.64 ms | 505 bytes |

The 20 ms browse target was missed in this fixture. Large browse and search queries improved, while the two small compatibility membership calls regressed. The first native title request took 2.77 seconds with a fresh index, compared with 0.12 seconds in the checkpoint. For the first title page, host copy, decode and free took a median of 0.175 ms in v0.1.463 and 0.336 ms in v0.1.464. These figures exclude Dart isolate scheduling. Native benchmark process peak RSS was 28,260 KiB and 28,768 KiB respectively.

Capturing the 100,000-entry queue took 1.37 seconds and returned 56 bytes of queue state. An independent 64-row queue read at offset 40,000 took 0.69 ms and returned 10,378 bytes. The fixture database used about 106 MiB after indexing and queue activity, compared with 24 MiB for the initial publication. The pre-cutover core read the upgraded database and returned the same first Songs page.

Run `python3 tool/benchmark_music_query.py CORE 100000 --queue --compare-core PREVIOUS_CORE` for the current ABI comparison. Use `--fixture-directory DIRECTORY` and set `AURALIS_MUSIC_QUERY_FIXTURE=DIRECTORY` for the Flutter fixture. A fresh database makes the cold indexing cost reproducible.

### Verification

- Linux Flutter reported 900 passes and 24 skips, including a passing production 100,000-track fixture and the enabled workload benchmarks. Fatal-info analysis passed. Platform-specific cases and the historical Phase 3 comparison requiring a Phase 2 core were skipped.
- Rust 1.88 passed 39 tests, strict Clippy, formatting, and the release build. Native tests cover old snapshot import, stable queue rows through live changes, collection mutations and account scope. The C application host passed, including a build of its fixture code with address and undefined-behavior sanitizers. Rust itself used standard release flags. C11 and C++17 headers and the v0.1.463 export comparison passed.
- All 13 Worker tests, TypeScript checking, 11 release-policy tests, and 44 Android tooling tests passed. The Worker and TDLib workflows in these runs use fixtures. Live Telegram, deployed Worker behavior, real audio output, and Android, Windows and macOS device upgrades remain unverified.

## v0.1.463 Music browse query checkpoint

The 100,000-track acceptance criterion remains open. Flutter now pages the Library results directly from SQLite, but startup restoration still populates the Dart track list and ID map. Selecting a song still builds a playback queue from that projection.

| Workflow | Production ownership at this checkpoint | Remaining dependencies |
| --- | --- | --- |
| Library browse | Rust queries the selected channels' immutable publications and live overlays. Song windows, artist groups and details, favorites, recent tracks, and playlist contents use the same query API. Flutter retains six 64-row windows per active result view and invalidates them on account, channel, revision, or query changes. | Compatibility fallback, startup restoration, artist merge dialogs, Discovery, and cache management still use the Dart projection. |
| Playlist previews | Visible cards request up to four cover tracks and the available member count from SQLite. | Flutter owns portable membership, playlist names and photos, and favorite mutations. Independent album and metadata override operations still need an implementation. |
| Refresh and playback | The existing publication and recovery mechanisms remain in use. Single-channel startup reads use the pinned Music reader. The existing playback queue and lazy file-reference resolution still run. | Initial restoration still transfers every selected track. Offline catch-up still rescans selected histories when recovery requires it. Revision-stable query-backed playback queues remain open. |
| Compatibility | The Music database schema is unchanged. The optional ABI symbol reads existing publications, including databases created before the live overlay. | Device upgrade, live Telegram, and physical playback testing remain outstanding. |

### Synthetic Linux benchmarks

The benchmark calls the production ABI against an on-disk synthetic publication. Each result contains at most 64 rows. Timings include SQLite work, one FFI call, and JSON decoding in Python.

| Query | 50,000 rows, median ms | 100,000 rows, median ms | FFI response at 100,000 rows |
| --- | ---: | ---: | ---: |
| Songs, first page by title | 68.540 | 115.791 | 10,913 bytes |
| Songs, offset 40,000 | 98.614 | 157.997 | 11,520 bytes |
| Song text search | 77.666 | 137.856 | 11,514 bytes |
| Artists, offset 128 | 154.313 | 301.950 | 3,451 bytes |
| Favorites, 33 IDs | 1.089 | 8.747 | 5,657 bytes |
| Playlist, three IDs | 0.550 | 7.767 | 556 bytes |

Benchmark process peak RSS, including Python and SQLite, was 25,696 KiB at 50,000 rows and 27,408 KiB at 100,000 rows. Those figures exclude the Flutter startup projection and player. During a concurrent artist browse query, the median one-track repository read was 0.183 ms and 0.156 ms respectively. The separate application-host workload measured durable queue moves during concurrent Library writes at 0.096 ms and 0.187 ms. These workloads exercise storage concurrency without physical playback.

### Production Flutter fixture

The app test opened Songs and Artists from a 100,000-track repository through the production Library routes. SQLite returned 128 rows across both views, with a maximum of 64 in one response. Startup restored all 100,000 tracks into the Dart projection. The process RSS delta was about 287 MiB in this run, including the Flutter test engine and rendering. The test verifies bounded browsing and demonstrates that the overall startup memory requirement remains unmet.

Run `python3 tool/benchmark_music_query.py CORE 100000 --fixture-directory DIRECTORY` to generate a fixture and repeat the benchmark. Set `AURALIS_MUSIC_QUERY_FIXTURE=DIRECTORY` when running `test/library_refresh_test.dart` to exercise the production Flutter browse path against the same fixture.

### Verification

- The Linux Flutter suite passed 922 tests, including the production query fixture and the opt-in benchmarks. The Windows executable handoff and DPAPI tests were skipped on Linux.
- Static analysis, 38 Rust tests, formatting, strict Clippy, the Linux release build, and 13 Worker tests and TypeScript checking passed.
- The C application host, C11 and C++17 headers, and Linux export comparison passed. The query ABI adds one optional symbol. Both the v0.1.462 and v0.1.463 cores read the same 100,000-row publication with its original schema and revision.

## v0.1.462 Phase 11C.5 recovery checkpoint

The acceptance criterion remains open. Rust is authoritative for publishing and reading Telegram Music history. Flutter still retains `_tracks` and `_tracksById` and derives collection views from that full projection.

| Workflow | Production ownership | Remaining dependencies |
| --- | --- | --- |
| Music history and live changes | Rust writes and publishes account-scoped channel revisions. A protocol 2 scan sends progress without track bodies. After publication, Rust serves bounded channel windows through a pinned SQLite transaction. Live events include their committed revision. | Flutter still consumes every window to construct the selected-channel projection. The background scan and live update tests use simulated TDLib responses. |
| Repair and offline catch-up | Rust can supersede an incomplete stage and preserve the last completed publication while rescanning. Flutter coalesces connection events and native write errors and schedules recovery. On a persistent failure it waits for reconnect or a manual retry. | Catch-up scans the selected histories. It does not have a bounded incremental offline changelog. Live Telegram timing, coverage of downtime edits and deletes, and physical-device recovery remain unverified. |
| Search and collections | The existing search index and Dart artist, playlist, favorite, album, and metadata paths supply the current views. | Replace the full projection and the existing aggregations with revision-aware SQLite collection queries and page-driven views. |
| Playback | The existing queue persistence and source resolution paths continue to run. The reader permits concurrent SQLite writes in WAL mode. | Independent Music query queues and playback responsiveness on Android and Windows still need verification. |
| Migration and downgrade | Protocol 2 adds optional ABI exports without changing the Music schema. A successful refresh keeps the v0.1.461 compatibility snapshot as an older checkpoint. The provenance marker recognizes legacy Music writes and ignores unrelated Video writes. | Earlier app versions can show the last compatibility checkpoint. End-to-end upgrades on devices with live accounts still need verification. |

### Verification

- The 37 Rust tests cover checkpoint restart, concurrent failed writes, legacy Music fingerprinting, and reading a pinned publication while live edits commit. Strict Clippy, formatting, and the Linux release build passed.
- The C application host exercised both scan protocols and read windows, account isolation, queue recovery, and concurrent edits. It also passed with its C code compiled with AddressSanitizer and UndefinedBehaviorSanitizer. The linked Rust library used standard release flags. The sanitizer run disabled leak detection.
- C11 and C++17 header checks passed. The Linux export comparison retained all v0.1.461 exports and added five optional symbols for the scan protocol, Music reader, and legacy Music fingerprint. The isolated cross-version probe read a 50,000-row publication in both directions. A separate process held the SQLite write lock while the native transport emitted a scoped repair event. The pinned publication stayed readable.
- Flutter was tested on Linux with the packaged-core ABI enabled. The Dart migration probe verifies 128-row playback-independent reads, native restore after an unrelated Video write, and compatibility restore after a legacy Music write. Windows DPAPI and executable handoff require Windows. Android and Windows device upgrades and physical playback remain unverified.
- All 13 Worker tests and TypeScript checking passed. No deployment or live account operations were run.

### Synthetic Linux benchmarks

The baseline returns each scanned track to the host. The checkpoint sends scan progress and reads the completed publication through 128-row windows. The traversal measures the Rust ABI and JSON decoding in Python. It excludes Flutter aggregation, artwork and physical playback.

| Rows | History scan, v0.1.461 → v0.1.462 (ms) | Scan frames, v0.1.461 → v0.1.462 (bytes) | Published traversal, v0.1.461 → v0.1.462 (ms) |
| ---: | ---: | ---: | ---: |
| 50,000 | 1,089.880 → 563.168 | 11,000,550 → 45,482 | 921.021 → 120.285 |
| 100,000 | 1,670.618 → 1,434.338 | 22,045,554 → 90,984 | 1,331.107 → 223.372 |

Process peak RSS was 17.6–17.8 MiB including the Python fixture. The scan emits approximately 99.6% fewer bytes. The completed tracks are still transferred once into Flutter. The figures do not establish an end-to-end memory improvement or device speedup.

The independent application host exercised concurrent queue changes and Library writes. Queue move times during writes were 0.098 ms at 50,000 rows and 0.187 ms at 100,000 rows. This harness uses the shared application repository. It measures queue storage operations without playback output.

Reproduce with `tool/benchmark_music_repository.py CORE 50000` and `tool/benchmark_music_repository.py CORE 100000`. Add `--publish-only` with a protocol 2 core. The concurrent workload uses `tool/benchmark_application_host.py CORE --include-100k --concurrent --memory`.

## v0.1.461 Phase 11C.4 increment

Phase 11C remains open. Rust now executes the connected-session Telegram Music update path and commits it to the account's repository. The Flutter Music view consumes committed deltas without starting a new history scan. Flutter still materializes the aggregate Library, and existing compatibility snapshots remain in normal execution.

| Workflow | v0.1.460 baseline | v0.1.461 production ownership | Remaining dependencies |
| --- | --- | --- | --- |
| Connected Telegram Music changes | History scans persisted in Rust. Live changes had no Music repository subscriber. | Rust consumes new messages, successful sends, content edits and permanent deletes from the bound TDLib client. Updates are committed before deltas are emitted. The C fixture exercises additions, edits, cache-only notifications, deletion and session detachment. | Live Telegram and device tests remain outstanding. Offline catch-up, recovery after write errors, and missing dates in content-only updates for unseen tracks still need a complete synchronization workflow. |
| History, pagination and downgrade | Completed channel history published immutable scan revisions and served bounded pages. | Revision-aware reads merge that history with committed changes. Rust keeps changes arriving during a history pass and sends bounded reconciliation after publication. Older readers can still read the immutable history and the compatibility snapshot. | Older releases may lack live-only changes until a later compatibility checkpoint. Flutter still publishes the downgrade snapshot. |
| Flutter presentation | The selected-channel projection was a Dart track list and ID map. | The projection applies selected-channel inserts, replacements and removals without rescanning, and invalidates its existing search and sort views. Playback queue journaling and the existing lazy source interfaces remain on their established paths. | Flutter still holds a full projection. Artist and album grouping, favorites, playlists, metadata overrides and filtering and sorting are not fully owned by the SQLite repository. |
| Other libraries and account workflows | Native history and catalogue readers supported the existing Flutter workflows. | Ownership stays as in v0.1.460. | Account recovery, channel discovery, Video and On Device reconciliation and platform parity remain separate work. |

### v0.1.461 verification

- All 33 Rust unit tests, formatting, strict Clippy and the Linux release build passed. The standalone C host passed simulated additions, edits and permanent deletions, cache eviction handling, detachment, interrupted scan recovery and the established queue and repository checks. The standalone host also passed with address and undefined-behavior sanitizers enabled for its C code and leak detection disabled.
- The production Dart transport received a committed Music edit from a simulated TDLib module, and an already pinned read rejected the stale revision. A v0.1.460-created Music database accepted v0.1.461 live writes. The v0.1.460 core read the original publication and the v0.1.461 core read the edited Music row.
- The full Flutter suite passed with 911 tests and 11 default skips. Dart static analysis, all 13 Worker tests, and TypeScript checking passed. The Linux C ABI comparison kept every v0.1.460 export and added one optional repository attachment export. C11 and C++17 header checks passed.
- A focused Flutter regression confirmed that committed changes affect selected tracks without triggering a new history scan.
- The opt-in Flutter run passed 8 benchmark cases. The historical Phase 2 compatibility fixture still requires its original binary.

Telegram tests used simulated channel traffic. Live synchronization and physical playback remain unverified.

### v0.1.461 paired Linux benchmarks

Both release cores ran the same synthetic history and shared-Library workload. The live benchmark measured 256 edited tracks through the TDLib callback, SQLite commit and event serialization. Times are milliseconds. RSS includes the Python fixture. There was no network traffic or audio device.

| Workload | Rows | v0.1.460 | v0.1.461 |
| --- | ---: | ---: | ---: |
| Durable Telegram Music scan | 50,000 | 1125.119 | 821.943 |
| Music scan page median | 50,000 | 1.506 | 1.467 |
| Published Music traversal | 50,000 | 665.390 | 796.173 |
| Committed Music edit median | 50,000 | — | 0.089 |
| Music fixture peak RSS (MiB) | 50,000 | 17.582 | 17.598 |
| Shared Library search page | 50,000 | 0.429 | 1.311 |
| Shared queue move | 50,000 | 0.041 | 0.043 |
| Queue move during a Library write | 50,000 | 0.095 | 0.252 |
| Video initial projection | 50,000 | 110.944 | 127.184 |
| Video projection update | 50,000 | 47.379 | 44.056 |
| Durable Telegram Music scan | 100,000 | 1781.034 | 2030.500 |
| Music scan page median | 100,000 | 1.319 | 1.488 |
| Published Music traversal | 100,000 | 1335.794 | 1050.408 |
| Committed Music edit median | 100,000 | — | 0.051 |
| Music fixture peak RSS (MiB) | 100,000 | 17.582 | 17.473 |
| Shared Library search page | 100,000 | 0.525 | 0.481 |
| Shared queue move | 100,000 | 0.124 | 0.102 |
| Queue move during a Library write | 100,000 | 0.818 | 0.191 |
| Video initial projection | 100,000 | 206.214 | 317.126 |
| Video projection update | 100,000 | 76.070 | 87.937 |

The v0.1.460 core did not implement a live edit path. History scans and full traversal timings varied across the two dataset sizes. A live write modifies one Music row and its revision metadata, and the reader evaluates new committed state without rewriting the complete history. Flutter presentation still retains its aggregate rows.

Reproduce these measurements with `tool/benchmark_music_repository.py CORE [50000|100000]`, `tool/benchmark_application_host.py CORE --include-100k --concurrent --memory`, and `tool/benchmark_catalogue_phase8.py CORE [50000|100000] --compact --trials 3`.

## v0.1.460 Phase 11C.3 increment

Phase 11C remains open. Production Telegram Music history scans now write directly to an account-scoped Rust repository. The change moves the write, deduplication, recovery, publication, and paginated channel read paths into Rust. Flutter still materializes selected channel results into its existing aggregate Library.

| Workflow | v0.1.459 baseline | v0.1.460 production ownership | Remaining work and verification boundary |
| --- | --- | --- | --- |
| Music history scan and persistence | The native client produced normalized pages for a Dart-owned Library. | Rust stores rows and the TDLib cursor in the same transaction. A restarted scan replays its committed rows and resumes with the saved filter and cursor. A completed pass publishes the new channel revision. | The C host verifies checkpoint recovery after process exit with simulated TDLib traffic. Live synchronization and incremental message updates still need implementation and verification. |
| Music query and Flutter restore | The UI read a compatibility snapshot and built aggregated views. | Flutter reads completed native channel revisions by bounded pages when the selected channels and compatibility provenance match. It falls back to the compatible snapshot or legacy scan where applicable. | Dart still constructs aggregate Library views, favorites, playlists, artist and album grouping, and sorting and filtering. Retiring materialization and the downgrade snapshot needs query parity across those views. |
| Account lifecycle, channel discovery and recovery | Flutter supplied account lifecycle and channel discovery. Rust handled typed sign-in and TDLib brokering. | The Music repository uses the existing private account scope and the account’s TDLib client. | Account recovery and channel discovery remain in Dart. Real account and device verification remain outstanding. |
| Video Library | Native catalogue stores and revision-checked readers supported Flutter collection construction. | Existing Video workflow. | Automatic, Single Series and Mixed Media reconciliation, episodes and seasons, provider matching, incremental discovery and writes remain separate from the new Music repository. |
| On Device Library | Existing discovery and file reconciliation remained in Dart and OS adapters. | Existing workflow. | A native file identity and change index and view parity remain. |
| Queue | Rust persisted an incremental SQLite journal. | The Music repository is separate from the application queue database. | The C host continues to test queue recovery, concurrent edits and account isolation. There is no live playback or physical-device verification in this release. |
| Downgrade | Older releases used compatible Library snapshots. | v0.1.460 retains that snapshot and stores native history separately. Older writes that change the compatibility source cause Flutter to use the compatibility path. | The v0.1.460 repository can recover an interrupted historical scan. Earlier versions load the last compatibility snapshot written on successful completion. |

### v0.1.460 verification

- All 32 Rust unit tests passed, including checkpoint replay, deduplication, retention of the previous publication, and rejection of a stale write or pinned revision. Formatting, strict Clippy, and the release build passed. The standalone C host recovered a Music scan after process exit and continued using simulated TDLib responses. It also passed the queue, concurrent edit, account isolation, existing migration and application lifecycle cases.
- C11 and C++17 header checks passed. The Linux export comparison retained every v0.1.459 symbol and added one optional bounded Music repository read export. A separate native TDLib bootstrap and close smoke test used no credentials or network activity.
- The full Flutter suite passed with 910 tests and 11 default skips. Two require native Windows facilities and nine are opt-in cases. Dart static analysis, all 13 Worker tests and TypeScript checks passed.
- A focused Flutter run verified the new repository reader and the fallback after an older-style compatibility write. The ordinary Dart TDLib transport also read back its committed Music rows in a separate simulated smoke test.
- The separate opt-in Flutter run passed 8 cases. The historical Phase 2 compatibility benchmark requires its original native binary.

No live Telegram channel or physical-device testing was performed.

### v0.1.460 paired Linux benchmarks

The two release cores ran the same synthetic workloads on Linux. The new scan writes SQLite rows and checkpoints, while the v0.1.459 scan has no repository write. The published read measures a full traversal in pages of 32. Durations are in milliseconds and peak RSS is in MiB. The scan benchmark has no network or audio device and its RSS includes the Python TDLib fixture.

| Workload | Rows | v0.1.459 | v0.1.460 |
| --- | ---: | ---: | ---: |
| Telegram Music scan | 50,000 | 456.653 | 678.175 |
| Telegram scan page median | 50,000 | 0.781 | 1.241 |
| Published Music traversal | 50,000 | — | 416.538 |
| Music scan peak RSS (MiB) | 50,000 | 14.695 | 17.789 |
| Shared Library search page | 50,000 | 0.547 | 0.421 |
| Shared queue move | 50,000 | 0.043 | 0.042 |
| Queue move during a Library write | 50,000 | 0.077 | 0.119 |
| Video initial projection | 50,000 | 109.813 | 89.730 |
| Video projection update | 50,000 | 51.849 | 41.192 |
| Video member page of 128 | 50,000 | 0.434 | 0.420 |
| Telegram Music scan | 100,000 | 833.211 | 1563.602 |
| Telegram scan page median | 100,000 | 0.743 | 1.324 |
| Published Music traversal | 100,000 | — | 1006.794 |
| Music scan peak RSS (MiB) | 100,000 | 14.820 | 17.645 |
| Shared Library search page | 100,000 | 0.499 | 0.459 |
| Shared queue move | 100,000 | 0.098 | 0.118 |
| Queue move during a Library write | 100,000 | 0.147 | 0.173 |
| Video initial projection | 100,000 | 272.459 | 229.247 |
| Video projection update | 100,000 | 85.016 | 86.371 |
| Video member page of 128 | 100,000 | 0.355 | 0.371 |

Run these measurements with `tool/benchmark_music_repository.py CORE [50000|100000]`, `tool/benchmark_application_host.py CORE --include-100k --concurrent --memory`, and `tool/benchmark_catalogue_phase8.py CORE [50000|100000] --compact --trials 3`. The independent C fixture checks checkpoint behavior beyond the throughput benchmark. SQLite persistence is bounded per page. Actual playback latency during network traffic remains unverified.

## v0.1.459 Phase 11C.2 increment

Phase 11C remains open. Rust owns the production Telegram Music history paging and audio metadata normalization paths, and ordinary durable shared queue edits. The account, Video, On Device and broader Library migrations remain in progress.

| Workflow | v0.1.458 baseline | v0.1.459 production path | Remaining ownership and next dependency |
| --- | --- | --- | --- |
| Telegram Music history | Dart calls TDLib one page at a time, chooses audio versus documents and maps raw messages to tracks. | The Flutter Library consumes Rust-normalized pages. In the native client Rust selects search filters, issues TDLib searches through the broker, validates cursors and ends or cancels the scan. The independent C fixture verifies both filters, malformed cursor handling, unrelated foreground requests and late reply suppression. | Dart still owns channel selection, merging tracks into its presentation list and compatibility snapshot publication. Rust history scan state is in memory. Live Telegram verification, incremental edit and delete processing, and durable checkpoints remain. |
| Telegram account and channels | Rust runs typed sign-in and TDLib request dispatch. Dart drives account restore, channel lists and recovery. | Existing ownership continues. The new Music scan stays within the same per-account TDLib client. | Independent account restoration, connection recovery, channel discovery and membership management need a native implementation and live verification. |
| Music collections and search | Native bounded queries and helper paths coexist with Dart aggregate collections. | Rust now normalizes scanned audio and supported audio documents. Existing SQLite search and C application queries remain available. | Flutter still constructs artist and album views, applies playlists, favorites, filtering and sorting, and owns the compatibility write workflow. End-to-end parity and an authoritative on-demand Music repository remain. |
| Video collections | Rust stores Video collection projections and serves revision-checked windows. Dart builds collection groups. | Existing Automatic, Single Series and Mixed Media production paths retain the same rules and storage. | Native construction and reconciliation still depend on parity work for provider metadata, overrides, season and episode labels, and progress. |
| On Device media | Dart handles discovery and portable state through OS adapters. | Existing path continues. | A native identity and change index plus adapter parity remains. |
| Shared queue | Durable edits clone and rewrite the queue JSON. | Rust persists a bounded SQLite journal and preserves queue occurrences. Tests cover recovery in a second process, a rejected database write, old-writer supersession, application-account isolation and concurrent edits. | Flutter still supplies Track objects and its compatible settings snapshot. Following abrupt exit, an older core reads the last checkpoint. A graceful close keeps the final queue available to older cores. |
| Real and physical verification | Real TDLib bootstrap on Linux and simulated app workflows. | C uses a synthetic TDLib module and the production ABI. Flutter tests run on Linux. | Live account login, real channel synchronization, Android and Windows device behavior and physical playback remain unverified. |

### v0.1.459 verification

- The Linux C host passed normal and interrupted queue recovery, concurrent application edits, account isolation, old-generation invalidation, and a simulated TDLib Music scan. The simulated scan passed through the production Dart FFI transport in a separate smoke run. The real TDLib 1.8.68 bootstrap, version and close smoke test used no account, credentials or network. No live channel history or device playback was tested.
- All 31 Rust unit tests passed, including a simulated SQLite commit failure and an older writer superseding the pending journal. Formatting, strict Clippy, release build and C11/C++17 header checks passed. The Linux ABI retained the v0.1.458 exports and added one optional Music scan symbol. The C host also passed address and undefined-behavior instrumentation, with leak detection disabled and the Rust library linked as a standard release build.
- The v0.1.458 core read a queue checkpoint produced by v0.1.459, changed its selection, and the v0.1.459 core read that selection on reopen. This downgrade check covered the clean-close path. The abrupt-exit C fixture used the v0.1.459 core to recover the journal.
- The Flutter suite passed 910 tests with 11 default skips. Two need native Windows facilities and nine are opt-in cases. Dart static analysis passed. All 13 Cloudflare Worker tests and the TypeScript check passed.

### v0.1.459 paired Linux benchmarks

Both release cores ran the same synthetic Music and Video workloads on Linux. Time is in milliseconds and memory is in MiB. The concurrent case pairs a durable queue move with a one-row Library transaction through the application ABI. The streaming case uses the Flutter loopback proxy and synthetic TDLib responses.

| Workload | Rows | v0.1.458 | v0.1.459 |
| --- | ---: | ---: | ---: |
| Music index seed | 50,000 | 374.185 | 368.975 |
| Music search page of 64 | 50,000 | 0.473 | 0.464 |
| Music queue move | 50,000 | 4.614 | 0.042 |
| Music queue move with concurrent Library writes | 50,000 | 4.858 | 0.075 |
| Video initial projection | 50,000 | 141.198 | 99.045 |
| Video projection update | 50,000 | 38.435 | 37.784 |
| Video indexed title page | 50,000 | 0.365 | 0.271 |
| Video member page of 128 | 50,000 | 0.429 | 0.351 |
| Video benchmark peak RSS (MiB) | 50,000 | 57.527 | 58.195 |
| Music index seed | 100,000 | 517.673 | 588.055 |
| Music search page of 64 | 100,000 | 0.451 | 0.512 |
| Music queue move | 100,000 | 9.224 | 0.200 |
| Music queue move with concurrent Library writes | 100,000 | 8.983 | 0.176 |
| Video initial projection | 100,000 | 242.244 | 295.343 |
| Video projection update | 100,000 | 79.512 | 78.323 |
| Video indexed title page | 100,000 | 0.360 | 0.346 |
| Video member page of 128 | 100,000 | 0.366 | 0.380 |
| Video benchmark peak RSS (MiB) | 100,000 | 94.508 | 95.941 |
| Music benchmark peak RSS (MiB) | — | 81.840 | 76.629 |
| Synthetic stream seek to first byte | — | 40.165 | 39.260 |
| Synthetic stream transfer of 1 MiB | — | 177.662 | 180.159 |

A separate 769-move run at 100,000 entries recorded a 0.156 ms median for ordinary moves and a 9.955 ms median for the three moves that triggered compaction. The slowest compaction move took 12.512 ms.

The ordinary queue edits no longer clone and serialize every ID. The in-memory move still rotates the affected range. These short benchmark runs do not cross the compaction threshold, so they measure journal edits. A compatibility checkpoint still serializes the queue after 256 edits when the next edit arrives, on a replacement, when switching the application account, or when closing cleanly.

The shared Music search query still uses a substring match over normalized rows. The benchmark measures one term and does not characterize a rare or absent match. The Video projection path did not change in this release. The measured Video and stream variations did not isolate a new cause or establish an improvement across workloads.

Run `tool/benchmark_application_host.py CORE --include-100k --concurrent --production --memory` for the application benchmark and `tool/benchmark_catalogue_phase8.py CORE [50000|100000] --compact` for the Video benchmark. Use the binary transport case in `test/library_phase4_benchmark_test.dart` for the streaming fixture.

A separate opt-in Flutter run passed 8 benchmark cases. The historical Phase 2 comparison still requires its original native binary.

## v0.1.458 baseline

Phase 11C remains open. Production sign-in commands now run through the Rust-owned TDLib client. The existing Library engines still depend on Dart for discovery, orchestration and reconciliation. This release preserves the existing account stores, Library schemas, backups and playback queues.

| Subsystem | v0.1.457 owner | v0.1.458 production path and status | Dart responsibilities and platform adapters | Independent verification and technical blockers |
| --- | --- | --- | --- | --- |
| Phone, codes and two-step verification | Dart selected and built TDLib commands. | Production-integrated. The Flutter isolate forwards typed input. The Rust TDLib client reads authorization updates, validates the command against the current phase and dispatches it through the existing broker. | Flutter renders sign-in and formats the input for its country selector. The transport loads the platform TDLib module. | C fixture covers configuration, phone, code, password, out-of-state rejection and logout. Rust tests cover email steps, phone changes and delayed bootstrap replies. Live login and device checks remain. |
| QR authentication | Dart selected TDLib methods and drove client replacement. | Production-integrated command dispatch. Rust dispatches QR request and cancellation and preserves existing authorization updates for the display. | Flutter presents the QR token and restarts the client when the cancelled session closes. | Rust verifies request and cancel selection. Live scans, token rotation and device restart remain unverified. |
| Initialization, account lifecycle and connection recovery | Rust created and destroyed TDLib clients. Dart owned account restore, connection state and recovery. | Partial. Rust now dispatches validated configuration and sign-out and tracks phase per client. Flutter suppresses old-generation events with an exception for the close notification that completes cleanup. | Flutter selects accounts, coordinates vault and filesystem recovery, applies saved proxy settings, triggers reopen and maps connection states. The secure vault and OS directories remain platform facilities. | C exercises two isolated clients and logical generation invalidation. Real-account switch, restored credentials and recovery from device or network loss remain. |
| TDLib broker and media bytes | Native managed dispatch, correlation, timeouts and binary frames. | Production-integrated transport retained. Typed auth commands use the same admission and deadline policies. | Dart drives framed polling, forwarding and teardown. Existing request-specific retries and reconnect policy remain. | C verifies binary responses, cancelled and expired reply suppression and close. No live stream or physical playback testing. |
| Channel discovery and management | Dart calls TDLib and projects available, selected and newly joined channels. | Retained. Rust brokers the requests. Dart owns main and folder lists, discovery, artwork references and Music/Video settings. | Existing media queries and app settings remain. The platform loads TDLib and writes app-private files. | Existing Flutter tests use fake updates. Native channel discovery, persisted selections and real membership checks remain. |
| Telegram Library synchronization | Dart orchestrates channel pagination, normalization and refresh. Rust stores existing Library snapshots and queries. | Partial. Existing bounded Rust cache reads remain. The production initial scan, explicit refresh, live updates and cursor management still run in Dart. | Dart interprets supported TD messages, applies deduplication and coordinates writes. | C verifies repository deltas, query paging, scope and reopen. A native sync executor with checkpoints, edited and deleted message reconciliation and interrupted-scan recovery remains. |
| Music Library and collections | Dart owns the aggregate Library and portable user state. Rust supports media cursors, grouping helpers and search policy. | Partial. Existing SQLite-backed media windows and standalone repository remain available. The full Flutter Music Library still materializes tracks and constructs rich views. | Dart applies metadata edits, playlist and favorite semantics, artist and album displays, history and offline status. Platform supplies cached file references and audio integration. | C verifies bounded shared repository queries and account isolation. Artist, album, history and playlist queries over the full production Library still need parity and integration. |
| Video Library and collections | Dart classifies and builds the catalogue. Rust stores the query, member and poster projections. | Production-integrated SQLite page optimization. Static sorts select rows before joining activity. Progress sorts still need the activity join before ordering. | Dart retains media classification, provider matching, the Automatic, Single Series and Mixed Media construction paths, and model projection. | Rust verifies static and progress order, activity parity, stale revisions and transaction recovery. Complete native Video reconciliation and real provider/device checks remain. |
| On Device Library | Flutter performs discovery and reconciliation through OS integrations. | Retained. Existing native cache and policy support continues. | Dart retains scanning, metadata extraction and portable edits. Platform document providers and storage permissions remain essential. | Independent indexing, move detection, durable checkpoints and Android/Windows parity remain. |
| Revision-stable playback | Rust supports queue occurrences and catalogue queue leases. Dart builds the playback sources and runs the player. | Retained. Video poster ordering does not update the queue or its revision. | Flutter still resolves parts of the playback source and coordinates playback. The OS provides renderer, focus and system media controls. | C checks queue mutation and persistence. Rust verifies old read tickets invalidate on projection change. Concurrent live synchronization and physical playback remain unverified. |
| Migration and downgrade | Existing account-scoped stores and compatibility mirrors. | No schema migration is required. Writes continue through the established compatibility storage paths. Both new ABI symbols are optional additions. | The OS vault and compatibility paths retain their previous formats. | C verifies application reopen, isolation and legacy read recovery. Full device upgrade and downgrade testing still requires accounts and existing backups. |

Rust’s authorization and query paths are available without Dart. Telegram account and Library workflows still need a shared native executor before an independent UI can use these features end to end. The [application services contract](APPLICATION_SERVICES.md#telegram-authorization-commands) covers command inputs, errors, events and the compatibility fallback.

## Verification

- All 30 Rust unit tests passed. Formatting, strict Clippy and the Linux release build passed. The standalone C host passed authorization, client isolation, cancellation, concurrent edits and SQLite reopen. The C and C++ headers compiled. The Linux export list retained all v0.1.457 symbols and added two optional authorization exports. The C host also passed with AddressSanitizer and UndefinedBehaviorSanitizer enabled for its C code. The linked Rust build used standard release flags and the C sanitizer run disabled leak detection.
- The full Flutter suite passed with 910 tests and 11 skips. Installing PowerShell in the Linux test environment enabled the packaging, release and workflow fixtures previously skipped for lack of PowerShell. Two native Windows fixtures require DPAPI and a Windows executable. The other nine default skips are opt-in benchmarks, including one historical comparison requiring a Phase 2 core.
- The previously failing Listen Together widget test passed in an isolated v0.1.457 run. The full v0.1.458 run passed it as well. The isolated run confirms the test can pass with the existing assertions. The cause of the older shader error was not reproduced.
- Dart analysis reported no issues. All 13 Cloudflare Worker tests and TypeScript checking passed. The real TDLib 1.8.68 module passed a logged-out bootstrap, version, invalid-action and shutdown smoke test through the Flutter transport. Live credentials, QR scans, Telegram channel traffic, Android and Windows installation, and physical playback need further testing.

## Paired Linux benchmarks

All three release cores ran the same harness on the same Linux environment. Entries represent synthetic Music or Video records. Durations are in milliseconds and peak process memory is in MiB. The transport benchmark uses a synthetic TDLib module and the existing Flutter loopback proxy. It does not measure Telegram network latency or mobile device performance.

| Workload | Rows | v0.1.456 | v0.1.457 | v0.1.458 |
| --- | ---: | ---: | ---: | ---: |
| Music index seed | 50,000 | 246.318 | 245.109 | 248.339 |
| Music page of 64 | 50,000 | 0.417 | 0.361 | 0.421 |
| Music search page of 64 | 50,000 | 0.374 | 0.390 | 0.417 |
| Music durable queue move | 50,000 | 2.975 | 3.168 | 3.756 |
| Video initial projection | 50,000 | 98.188 | 102.869 | 111.293 |
| Video projection update | 50,000 | 36.308 | 42.611 | 49.787 |
| Video indexed title page | 50,000 | 0.373 | 0.478 | 0.429 |
| Video filtered title page | 50,000 | 1.452 | 1.596 | 1.733 |
| Video member page of 128 | 50,000 | 0.422 | 0.384 | 0.409 |
| Video scoped queue construction | 50,000 | 5.327 | 6.829 | 6.364 |
| Video benchmark peak RSS (MiB) | 50,000 | 58.340 | 58.016 | 58.340 |
| Music index seed | 100,000 | 749.916 | 499.331 | 730.428 |
| Music page of 64 | 100,000 | 0.401 | 0.368 | 0.480 |
| Music search page of 64 | 100,000 | 0.406 | 0.375 | 0.707 |
| Music durable queue move | 100,000 | 6.065 | 6.548 | 9.248 |
| Video initial projection | 100,000 | 335.444 | 250.234 | 286.376 |
| Video projection update | 100,000 | 93.229 | 83.354 | 80.025 |
| Video indexed title page | 100,000 | 0.529 | 0.491 | 0.394 |
| Video filtered title page | 100,000 | 2.710 | 2.640 | 2.362 |
| Video member page of 128 | 100,000 | 0.358 | 0.449 | 0.321 |
| Video scoped queue construction | 100,000 | 15.292 | 11.187 | 13.073 |
| Video benchmark peak RSS (MiB) | 100,000 | 92.859 | 92.887 | 96.512 |
| Interleaved durable queue move | 100,000 | 10.340 | 11.149 | 10.740 |
| Synthetic stream seek to first byte | — | 39.622 | 39.514 | 41.059 |
| Synthetic stream transfer of 1 MiB | — | 190.364 | 179.762 | 179.252 |

The durable queue still clones and serializes the whole queue document before its SQLite update. The cost grows with queue size. The queue persistence and Video projection sources were byte-identical between v0.1.456 and v0.1.457, so the earlier timings alone cannot establish a code regression in either path. For static Video sorts, this release moved the playback aggregation join after the page limit and reused prepared statements on the persistent reader. Seek timing includes isolate scheduling and TDLib request timing. These measurements cannot isolate the cause of a seek difference.

Use `tool/benchmark_application_host.py CORE --include-100k --production` for Music and `tool/benchmark_catalogue_phase8.py CORE [50000|100000] --compact` for Video. Run the binary transport case in `test/library_phase4_benchmark_test.dart` with `AURALIS_PHASE4_BENCHMARK=1`, the release core path in `AURALIS_CORE_PATH` and the compiled C transport fixture in `AURALIS_TD_MEDIA_FIXTURE`.

The separate opt-in Flutter run passed 8 benchmark cases. The historical Phase 2 comparison requires its original native binary, which is separate from these three baselines.
