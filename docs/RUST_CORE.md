# Auralis shared Rust core

Auralis 0.1.464 extends the shared native library introduced in 0.1.443. The crate at `native/core` is independent of Flutter and exports native interfaces in `native/core/include/auralis_core.h`. The Android, Windows and Apple Silicon builds package the same Rust source with their pinned TDLib and existing libmpv distributions.

The stateful application API is documented in [APPLICATION_SERVICES.md](APPLICATION_SERVICES.md). It adds account-scoped Library and replica transactions, queue and preference state, events, work leases, Telegram request handles and a room projection. The current production cutover and remaining host responsibilities are listed there.

## Current ownership

| Area | Rust | Dart | Flutter UI | Native libraries and OS | Cloudflare Worker |
| --- | --- | --- | --- | --- | --- |
| Library and queues | Revisioned Telegram Music publication, bounded query and collection services, metadata overrides, durable Music query queues, shared queue edits, leased SQLite snapshots, and Video poster and activity indexes | Portable collections and listening inputs, compatibility restore, explicit playback sources and Video catalogue reconciliation | Library pages, lazy poster and queue rows, playback controls | SQLite library bundled by the Rust crate | Portable user facts and room queues |
| Media identification and metadata | Verified filename hints, explicit release and edition rules, family graph and redirect primitives, provider candidate scoring and reconstructible cache storage | Ambiguous rules, edits, grouping, incremental evidence handling, provider HTTP and pacing, artwork requests | Metadata editing, artwork decoding and presentation | Platform image decoding and credential vault | Syncs permitted portable edits and configuration |
| Streaming, downloads and offline | Revisioned playback state, standalone job scheduling, TDLib request lifetimes and binary transport, explicit byte-range validation and cache file primitives | HTTP loopback, priority and backpressure, seek and preload generations, retries, download scheduling and offline inventory | Controls, buffering, progress and error reporting | TDLib owns Telegram transport and file availability. libmpv owns decoding and playback. OS owns files and sockets. | Authorized room delivery and sync endpoints |
| Sync and accounts | Account generations, standalone durable replica, ordered page reconciliation, counter merges and conflict policy | Compatibility journal, change capture, projection, client encryption and reconnect | Settings and account controls | Native credential protection and TDLib session storage | Worker and Turso implement the merge protocol and ordered change feed. Durable Object publishes live notifications. |
| Listen Together | Room snapshot projection, time offset, retry pacing and playback correction | Authenticated room client, local playback effects, reconnect timers and temporary channel coordination | Room controls, participants, queue and permissions | TDLib delivers authorized Telegram media. libmpv and the platform audio stack play it. | Authoritative participants, permissions, queue, state transitions, alarms and Telegram delivery policy |
| Lyrics and translation | Plain LRC scanning and bounded enhanced LRC and decoded QRC timing extraction | Unicode cleanup, offsets, cue assembly, TTML, QRC XML, embedded lyrics, translation policy, providers, scheduling, editing and cache | Word and syllable rendering and editing | Platform text rendering | Portable synchronization where already supported |
| Spectrum and Visualizer | Opt-in Spectrum FFT | Capture-feed adaptation and fallback DSP | Preset selection, controls and visual composition | PCM capture, libmpv, platform WebView and GPU renderer | No DSP responsibility |
| Scheduling and lifecycle | Application state, subscriptions, request and job lifetimes, bounded C ABI and SQLite transactions | Host lifecycle, isolates, network scheduling and native effect disposal | View lifecycle and scrolling | Platform plugins, vault, sockets and files | Server-side rate limits and alarms |

## Phase 11D revision-bound Single Series queries

Single Series presentation is derived from account-local Video history. A cold preparation classifies at most one bounded publication page at a time into SQLite staging. Edition headers and bounded provider candidates form the response. SQLite computes presentation sort ranks and indexes them by ticket and edition. Warm preparation reuses the same revision and policy, including across restarts. Browse and playback use the same default and adjusted-duration ordering. Captured queue rows preserve the visible metadata and order after edits and deletions.

The derived projection adds tables to the account's existing Video repository. It uses the existing SQLite application ID, schema version and C query export. Earlier cores continue to read the base publication, live overlay and captured queue tables. The new tables can be rebuilt from those publications. The Flutter host keeps bounded publication pages and a bounded presentation cache for a native ticket. Unsupported classification and provider policies continue through the compatibility engine.

v0.1.467 clusters Single Series rows by an internal projection sequence and title rank. The shorter key reduces secondary-index footprint and supports direct title and artist rank seeks. Rebuilding the derived tables leaves account history and frozen playback queues readable by v0.1.466.

The On Device ABI continues to accept whole borrowed descriptors. When `document_ranges` is advertised, a document input can also be a descriptor with a byte offset and declared length. The platform retains ownership and Rust verifies that seeks and reads stay within the granted range. Seekless sources continue through bounded metadata sampling. WAV indexing recognizes RF64 and BW64 sizes and extended PCM or float metadata while preserving playback fallbacks.

## Music Library repository in v0.1.464

The packaged app reads only channel headers when it opens a published Telegram Music Library. Rust owns the account-private Music catalogue, publication and live revisions, browse results, favorite and playlist edits, metadata overrides, and playback queue order. Flutter owns presentation, playback controls, source adapters and the existing portable sync projection.

### Browse and collections

Send UTF-8 JSON to `auralis_music_query` with the account-private absolute Music database path. The response is JSON allocated by Rust and must be released with `auralis_bytes_destroy`. A null pointer indicates a stale revision, invalid request, or storage failure.

| Request | Parameters and result |
| --- | --- |
| Browse | `channels`, `view`, `sort`, `search`, `offset`, `limit` from 1 to 128 and optional `revision`. Returns `revision`, `count`, `offset` and `rows`. |
| Groups | Views `artists` and `albums` return name, key and count. The `songs` view accepts an optional artist or album key for detail. Albums group known album titles and skip empty values. |
| Membership | Views `favorites` and `ordered` accept `membership`. An empty name selects favorites and a named playlist preserves membership order. Compatibility requests can still pass an explicit `ids` array. The recent collection uses the bounded portable recent list. |
| Daily mix | The `mix` view accepts a `mix_seed` and familiar track IDs. It returns a bounded, deterministic selection and a separate `familiar` flag. |
| Edits | `collections_create`, `collections_rename`, `collections_delete`, `collections_add`, `collections_remove` and `collections_favorite` are transactional. `collections_import` accepts portable favorites and an ordered list of playlist name and member-list pairs. `metadata_override` persists title, artist and album fields by media ID. An empty override clears that track's patch. |

The derived SQLite rows, sort indexes, trigram search and artist and album aggregates are keyed to the immutable channel publication. The single-channel fast path uses these tables. Live overlays, multiple channels, aliases and most-played ordering can require a broader SQL scan. Short search literals use substring matching. Browse pages hold a short read transaction per call and compare the returned revisions before combining pages.

### Playback and migration

`queue_create` accepts the browse request, the selected offset and its track ID. Rust validates the query revision and saved occurrence before committing the ordered snapshot. `queue_activate` selects it as the account's recoverable queue. `queue_current` returns its identity, count, selected position and shuffle state. `queue_window` returns up to 128 tracks by position. Select, insert, reorder, shuffle, clear and activation update the durable repository without shipping the full queue. Captures retain stable track metadata through later publications, edits, and deletions. The app resolves file references as needed after recovery.

Rust imports an eligible older SQLite or JSON Music snapshot in a single publication transaction. Source files are retained. The v1 database identifier, base publication tables and ABI exports remain compatible with v0.1.463. The earlier core can read base tracks after an upgrade. It cannot recover the newer local queue order or new metadata overrides. The existing portable queue format still contains at most 500 entries.

The [Phase 11C ownership matrix](PHASE_11C_OWNERSHIP.md) records production coverage, benchmarks and verified limitations.

## Native interfaces and lifetime

The bridge uses Dart FFI against a C ABI with opaque indexes, batched UTF-8 input and flat result buffers. Kotlin can consume the header through JNI, C# through P/Invoke and Swift through a Clang module. Each host should schedule expensive work off its UI thread.

- `auralis_core_abi()` returns the interface version. Additions and incompatible ABI changes require reviewing the corresponding host bindings.
- The host loads its packaged TDLib module and passes its per-client JSON functions to Rust. The host serializes sends, polls and disposal per handle. Rust returns up to 64 events per poll, typically no more than 256 KiB. Large individual events are returned intact. Clients do not share a receive queue. Dart owns the TDLib module lifetime and uses a finalizer as a secondary release path.
- Search input is normalized by the host. The Phase 1 search index remains immutable and supports concurrent reads. The Phase 2 index accepts row deltas and caches stable sort orders. Serialize operations on each Phase 2 handle, including disposal. A handle accepts up to 250,000 slots and roughly 128 MiB of projected text and keys. Mutations and queries are bounded by the ABI input limit. Flutter handles one current request per worker and can use Dart if preparation fails.
- SQLite calls open a narrowly scoped connection with a bounded busy timeout. Rust handles database reads and writes, and Dart retains the current snapshot payload and account namespace. Callers free returned snapshot buffers with `auralis_bytes_destroy` and borrow TDLib batches only until the next poll.
- The plain LRC scan returns UTF-16 ranges into the caller’s input. An optional scanner covers enhanced LRC and decoded QRC. The host preserves fallback behavior for unsupported input and for TTML.

## Library ABI additions

The existing ABI version and Phase 1 exports remain compatible. Hosts can probe for the added symbols. String fields are UTF-8 JSON. Sorting compares normalized title keys in UTF-16 order to preserve Dart's existing Unicode tie rules. The host owns Unicode case normalization.

| Function | Input and result |
| --- | --- |
| `auralis_library_create`, `auralis_library_destroy` | Open and free a mutable index. |
| `auralis_library_apply` | Apply `{"remove":[slot],"upsert":[row]}`. Rows contain `slot`, `id`, normalized `name` and optional `artist`, `search` fragments, `kind`, `date`, `oldest`, `duration`, `year`, `rating`, and `members` IDs. Music durations use microseconds. |
| `auralis_library_select` | Select by `text`, `sort`, optional integer `kind`, and optional `played` and `progress` maps keyed by track ID. The caller supplies storage for one unsigned 32-bit result slot per live row. |
| `auralis_media_identify` | Pass an array of filename and caption pairs. Each response provides optional episode or edition and caption hints. Use the full parser for absent hints. |
| `auralis_franchise_resolve` | Pass an object with `nodes`, ordered `sequence` pairs, optional `parents` child-parent pairs, `seeds` node-season pairs, and `split_cours` IDs. The result includes a component ID and inferred season per slot. |
| `auralis_collection_destinations` | Pass an array of optional target slots in title-key order. The corresponding result slot identifies the terminal group or smallest ID in a cycle. |
| `auralis_media_write`, `auralis_media_read` | Write a version-1 compatibility snapshot plus indexed rows. Read an offset and limit in stable snapshot order. A zero limit returns the title with no media rows. |

Release the returned buffers with `auralis_bytes_destroy`. An unsupported input leaves Flutter's existing parser or cache path available.

## Phase 3 storage and metadata ABI

| Function | Contract |
| --- | --- |
| `auralis_media_cursor_open`, `auralis_media_cursor_next`, `auralis_media_cursor_close` | Open a read transaction for an account directory, scope, and legacy timestamp. Read up to 512 rows per page, then free each returned buffer with `auralis_bytes_destroy`. Close on completion or cancellation. |
| `auralis_media_write_bounded` | Write the same snapshot format as v0.1.444, with a logical budget shared by old SQLite mirrors and their row projections. |
| `auralis_cache_read`, `auralis_cache_write`, `auralis_cache_trim` | Read a bounded cache file, atomically replace a reconstructible file, or update and prune a disk index. The host supplies the directory scope and the recent filename batch. |
| `auralis_metadata_scores` | Pass JSON rows with normalized `query`, `aliases` and an optional `year`. The output contains one double per input row. The Flutter matcher preserves duplicate and tie behavior. |
| `auralis_listening_summary` | Pass normalized track titles and artist keys with track IDs, play counts and elapsed milliseconds. The JSON result contains totals, two order vectors and two artist rankings. |

Each page begins with four little-endian unsigned 32-bit integers for format version, total rows, offset and page length. A length-prefixed UTF-8 title follows. Every row has a mask for optional numeric fields, signed 64-bit date, size and duration, and any present file ID, cover ID, width and height. Then come nine length-prefixed UTF-8 fields in this order: media ID, title, artist, source, MIME, remote ID, preview, original filename, and caption. A length of `0xffffffff` represents null. No Flutter object crosses the C ABI.

## Upgrading and recovering Library snapshots

The database remains a reconstructible cache under the existing hashed account directory. SQLite keeps `user_version=1`, and earlier versions can read the compatibility mirror and invalidate the row projection when they write. Restores use the validated rows in ordinal order. A consistent read transaction protects an in-progress restore while another refresh commits through SQLite WAL. Cancellation releases the cursor. A missing, invalid or incompatible projection falls back to the earlier mirror or legacy file.

Dirty rows are identified by exact encoded row equality against the previously committed snapshot. New and changed rows are written to SQLite and removed tail rows are deleted. Identical rows and their secondary indexes stay in place. The old mirror is still updated transactionally for downgrade recovery. The active commit and last Music cache are protected from eviction.

| Build define | Default |
| --- | ---: |
| `AURALIS_LIBRARY_CACHE_BYTES` | 512 MiB per account for indexed snapshots and SQLite mirrors |
| `AURALIS_ARTWORK_CACHE_BYTES` | 512 MiB for provider artwork |
| `AURALIS_METADATA_CACHE_BYTES` | 64 MiB for provider JSON caches |
| `AURALIS_TELEGRAM_ARTWORK_CACHE_BYTES` | 512 MiB per account for Telegram art |

These are logical cache budgets. SQLite reuses freed pages, while the database file can retain its allocated size. Small file caches avoid creating an index until there are enough entries or the budget is exceeded. Manual channel metadata, user settings, Telegram sessions, sync records, user lyrics, downloads and legacy standalone JSON files are outside eviction. Recently written artwork is protected while a decoder opens it.

Telegram thumbnails use the hashed account scope for in-memory keys and new disk entries. A request from the current account can recover an existing thumbnail through its previous cache path. Public provider artwork shares its cache across accounts.

## Build and verify

Use the pinned Rust toolchain in `native/core/rust-toolchain.toml`. For a Linux host, run the following from the source root.

```sh
(cd native/core && cargo fmt --check && cargo clippy --locked --all-targets -- -D warnings)
(cd native/core && cargo test --locked && cargo build --locked --release)
export AURALIS_CORE_PATH="$PWD/native/core/target/release/libauralis_core.so"
flutter test --no-pub test/native_core_test.dart test/video_catalogue_engine_test.dart
dart run tool/td_core_smoke.dart /absolute/path/to/libtdjson.so
dart compile exe tool/benchmark_rust_core.dart -o /tmp/auralis-core-benchmark
/tmp/auralis-core-benchmark "$AURALIS_CORE_PATH"
```

On Windows, build the crate with the MSVC toolchain and copy `native/core/target/release/auralis_core.dll` to `native/auralis_core.dll` before the Flutter release build. On Android, run `bash tool/build-rust-android.sh arm64-v8a` or use `x86_64` to match the Flutter build and TDLib ABI. On Apple Silicon, build Rust with deployment target 12.0. The macOS package script stages and signs the dylib in the application bundle. Linux is a host test environment for Rust and Flutter.

## Phase 2 benchmarks

Run the release-optimized AOT driver to compare identical Music queries, Phase 1 Video queries, and offset reads from both cache representations. Run the Flutter benchmark separately to compare media parsing and catalogue rebuilding with and without native identification.

```sh
dart compile exe tool/benchmark_library_phase2.dart -o /tmp/auralis-library-bench
/tmp/auralis-library-bench "$AURALIS_CORE_PATH"
AURALIS_LIBRARY_BENCHMARK=1 flutter test --no-pub test/library_phase2_benchmark_test.dart
```

The recorded fixtures contain 5,000, 10,000 and 50,000 media entries. The AOT measurements include FFI and host conversion costs. They exclude UI frames, real network traffic, and device battery measurements.

Linux x64 medians with release Rust 1.88.0 and AOT Dart 3.13.1 for the query workloads. The parse-and-group workload ran in the Flutter test VM.

| Entries | Music query, before → after | Video query, before → after | Read 100 cached rows, before → after | Video parse and group, before → after |
| ---: | ---: | ---: | ---: | ---: |
| 5,000 | 827 → 105 µs | 170 → 41 µs | 12.4 → 0.62 ms | 773 → 280 ms |
| 10,000 | 1,636 → 211 µs | 362 → 97 µs | 26.5 → 0.59 ms | 1,453 → 498 ms |
| 50,000 | 23,958 → 3,769 µs | 2,318 → 648 µs | 151.2 → 0.71 ms | 7,728 → 2,673 ms |

The 50,000-entry Music index took 479 ms to prepare, and the corresponding grouped Video index took 59 ms. Production indexes prepare in background Flutter workers. Query figures are warm and the SQLite figures cover a 100-row window. Bulk restore still uses the contiguous compatibility mirror.

## Phase 3 benchmarks

Use `AURALIS_PHASE2_CORE_PATH` to point at a release library built from v0.1.444 and run the following with `AURALIS_CORE_PATH` set to the current native library.

```sh
AURALIS_PHASE3_BENCHMARK=1 flutter test --no-pub test/library_phase3_benchmark_test.dart
```

Linux x64 medians after one warm-up, with release Rust 1.88.0 and the Flutter test VM. Timings are in milliseconds. The baseline restore uses the Phase 2 contiguous mirror path. Writes compare the two compiled core versions with the same encoded snapshot.

| Entries | First rows | Read all rows | Update one row | Rank metadata | 1,000 warm artwork reads | Peak RSS increase during restore |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 5,000 | 27.0 → 2.5 | 27.0 → 11.1 | 23.0 → 7.7 | 721 → 50 | 7.5 → 4.6 | 4.07 → 0.04 MiB |
| 10,000 | 62.6 → 2.6 | 62.6 → 23.3 | 40.8 → 10.1 | 1,361 → 67 | 5.8 → 2.6 | 9.26 → 0.06 MiB |
| 50,000 | 313.7 → 3.0 | 313.8 → 113.6 | 165.3 → 68.1 | 7,145 → 282 | 6.1 → 3.0 | 83.52 → 0.17 MiB |

The paged probe decodes every row and releases each page after consumption. RSS measures transient allocation in the test process and depends on its allocator and timing. The update test excludes the host's snapshot encoding. The metadata fixture repeats titles and aliases, which exercises the per-batch normalization cache. The artwork benchmark measures file reads. Widget construction, retained catalogues, real provider requests and image decoding require separate measurements on target devices.

## Phase 4 collection storage and media ABI

| Function | Contract |
| --- | --- |
| `auralis_catalogue_save` | Write one account-scoped, channel-specific projection in one transaction. The input includes a rules fingerprint, a fingerprint of the ordered media evidence, provider and manual evidence, and the resolved collection rows. Changes to rows, order and removals commit together. |
| `auralis_catalogue_header`, `auralis_catalogue_page` | Validate the rules fingerprint and read up to 64 collections per page under the revision returned by the header. A concurrent rewrite invalidates the revision so one restore cannot mix commits. Release the JSON buffers with `auralis_bytes_destroy`. |
| `auralis_artist_summary` | Aggregate exact host-normalized artist and alias strings with counts, dates, durations and plays. The overview sorts and filters the resulting small group list and preserves original names and merge aliases. |
| `auralis_td_poll_media` | Ordered event frames with little-endian 32-bit header and payload lengths. A payload length of `UINT32_MAX` marks a JSON event. Otherwise the header contains the request ID and a raw TDLib file part follows. The borrowed frame buffer lasts until the next poll. |
| `auralis_spectrum_power` | Resample unsigned 8-bit or little-endian float32 PCM to the Spectrum renderer's actual rate and return 512 float32 powers from a 1,024-sample Hann-window FFT. The host owns the input and output buffers. |

The account's `catalogue.sqlite3` has its own 48 MiB logical budget and retains up to 32 channel projections. Membership and manual names reference the existing media rows by Telegram message ID. The projection is reusable for up to two hours, keyed by edits, provider selection and credential revision. A changed ordered media fingerprint, expired projection, missing file or incompatible rules triggers the established catalogue rebuild. A warm worker answers queries from the resolved projection and constructs the full rules engine when a mutation requires it. Saved matches are derived cache entries. User edits and credentials still live in their existing stores.

New Library databases enable incremental SQLite vacuuming. The writer reclaims a bounded number of free pages after eviction. Existing databases continue to reuse free pages, and the legacy schema and JSON format remain available on downgrade. The compatibility encoder writes UTF-8 directly, removing the intermediate complete JSON string.

The Dart worker opts in to native binary parts through private TDLib request IDs. Other TDLib replies, unsupported base64 encodings, and older Rust libraries use the original JSON behavior. Native calls do not transcode playback bytes. The range server keeps the same validation, bounded chunks, cancellation generations, HTTP backpressure and download priority. An extra nonblocking poll can service locally available media with less delay than waiting for the normal receive tick.

Native Spectrum is enabled with `--dart-define=AURALIS_NATIVE_SPECTRUM=true`. It uses the renderer's reported sample rate and requires a capture of at least 4 KiB to reduce the volume of the WebView message. Smaller frames, unsupported cores, and the animated Visualizer use the retained path. Rendering, decay, gain compensation and the palette remain with the existing integrations.

## Phase 4 benchmarks

Measure the warm collection projection against the previous rebuild path with the same track objects in the Flutter test VM. The streamed fixture is offline and exercises the actual TDLib worker, FFI, loopback HTTP server and client with synthetic bytes. Spectrum uses the existing renderer bridge in a Node harness and verifies smoothed bins against the v0.1.445 bridge.

```sh
cc -shared -fPIC -O3 tool/fixtures/td_media_fixture.c -o /tmp/libauralis-test-td.so
export AURALIS_TD_MEDIA_FIXTURE=/tmp/libauralis-test-td.so
export AURALIS_SPECTRUM_BENCH_FRAMES=/tmp/auralis-spectrum-frames.json
AURALIS_PHASE4_BENCHMARK=1 flutter test --no-pub test/library_phase4_benchmark_test.dart
node tool/benchmark_visualizer_feed.mjs /path/to/v0.1.445/bridge.js "$AURALIS_SPECTRUM_BENCH_FRAMES"
```

Linux x64 medians for elapsed time in the Flutter test VM with release Rust 1.88. Peak RSS increases are sampled during the worker operation and vary with allocator reuse. This test starts with media references already loaded. It measures reconstruction of the resolved catalogue, including worker startup, data transfer, validation and decoding.

| Videos | Rebuild → restore resolved catalogue | Initial projection write | Peak RSS increase, rebuild → restore |
| ---: | ---: | ---: | ---: |
| 5,000 | 264.1 → 35.0 ms | 58.0 ms | 9.13 → 7.27 MiB |
| 10,000 | 535.1 → 58.9 ms | 86.6 ms | 11.86 → 4.46 MiB |
| 50,000 | 2,692.0 → 364.4 ms | 345.1 ms | 25.26 → 2.96 MiB |

| Offline media fixture | JSON transport | Binary transport |
| --- | ---: | ---: |
| Process 100 TDLib parts of 128 KiB | 79.6 ms | 23.2 ms |
| Proxy startup through first complete 128 KiB range | 65.4 ms | 45.3 ms |
| Seek to first byte at a new offset | 60.1 ms | 39.8 ms |
| Read 1 MiB over loopback | 338.1 ms (2.96 MiB/s) | 181.1 ms (5.52 MiB/s) |
| Recover after 125 ms of simulated unavailable bytes | 260.1 ms | 240.7 ms |

For the 8 KiB float PCM fixture, Dart preparation fell from 29.9 to 22.2 µs per frame, including Rust resampling, FFT and Base64 encoding. The renderer harness fell from 53.4 to 7.4 µs per frame. Encoded audio payload size fell from 10,924 to 2,732 characters. All 512 smoothed bins matched for this fixture. The renderer measurement excludes the platform WebView message bridge and drawing.

## Phase 5 collection queries and media ABI

| Function | Contract |
| --- | --- |
| `auralis_catalogue_exists` | Check the account database, channel, rules fingerprint and reuse window without reading the evidence blob. |
| `auralis_catalogue_query` | With `by_id=0`, accept a JSON request containing normalized `text`, `sort`, optional integer `kind`, `offset` and `limit`. Return ordered collection IDs. With `by_id=1`, accept a collection ID and return its Phase 4 row, including members and episode order. Both use the exact catalogue revision from the header. |
| `auralis_media_identify_v2` | Extend the existing release hints with explicit same-season `SxxExx-yy` / `SxxExx-Eyy` batches and colon-attached edition labels. Batch hints have a season and no single episode number. The original symbol keeps its original contract. |
| `auralis_franchise_aliases` | Accept the host-normalized alias-to-base map, base release years and ordered edition aliases with their release years. Return a base only when one distinct candidate remains after excluding the edition itself and the known years permit the link. |
| `auralis_parse_range` | Validate one explicit `bytes=` range and write two inclusive signed 64-bit bounds. Invalid or unsupported input returns zero so the proxy can apply its existing fallback behavior. |

The query projection is committed with the existing account-scoped collection rows and uses their revision. Searches return IDs without reading membership blobs. Search fragments are stored with zero-byte delimiters, and a search cannot match across fragment boundaries. Sorting uses Dart-normalized keys encoded in UTF-16 order. SQLite supports title, reverse title, date, release year, rating and member count. The current worker handles live title overlays and playback progress. Repeated filename searches can warm its in-memory index off the UI isolate.

During warm restore, Flutter still receives and validates the complete display mirror because its existing widget paths share collection and track references. The worker retains the lightweight collection IDs, source track references and cached provider evidence. For title matching it reads the requested collection and members by ID. It materializes the full worker view only when a fallback search, repeated-query index or mutation needs it. An expired, missing or replaced revision can fall back to rebuilding from the ordered tracks and saved evidence.

The added tables live in `catalogue.sqlite3` under the existing account namespace and count against the existing cache budget. Older projections and Rust cores use the original paged restore and worker queries. A Phase 4 writer can replace or evict a projection after downgrade. Phase 5 rejects an auxiliary query revision that no longer matches and reclaims its rows during a subsequent save. The Phase 4 projection and older media snapshot mirrors keep their formats. If an expanded projection exceeds the cache budget, the writer retries with the smaller Phase 4 representation.

The range proxy keeps the existing loopback HTTP handling, playback priority, buffers, seek cancellation, cache keys and original media bytes. Offline saves continue using the existing staged-file copy and size check. A valid completed reply skips the next polling interval. Incomplete replies follow the existing download path.

## Phase 5 verification and benchmarks

Compare the same `test/library_phase5_benchmark_test.dart` against the v0.1.446+447 source and v0.1.447+448. Build each version's release Rust library and point `AURALIS_CORE_PATH` to that version. Use the same Flutter SDK and benchmark test file for both runs.

```sh
AURALIS_PHASE5_BENCHMARK=1 flutter test --no-pub test/library_phase5_benchmark_test.dart
cc -shared -fPIC -O3 tool/fixtures/td_media_fixture.c -o /tmp/libauralis-test-td.so
AURALIS_TD_MEDIA_FIXTURE=/tmp/libauralis-test-td.so AURALIS_PHASE4_BENCHMARK=1 \
  flutter test --no-pub test/library_phase4_benchmark_test.dart \
  --plain-name 'binary TDLib transport and local streaming'
```

Flutter regression suite completed with 893 passing and 9 skipped on Linux. The Phase 4 native-library compatibility run passed 67 tests. Flutter static analysis, Rust formatting and strict Clippy checks passed. Rust passed 20 tests.

Linux x64 medians in milliseconds with Flutter 3.47.1, Dart 3.13.1 and release Rust 1.88. The synthetic catalogue has 20 videos per collection. Restore starts with the media tracks already in memory and includes the cache check, worker round trip and display mirror. Repeated queries run after background index preparation. Initial saves use fresh databases.

| Videos | Initial save | Warm restore | First filtered search | Repeated search |
| ---: | ---: | ---: | ---: | ---: |
| 5,000 | 68.60 → 117.09 | 79.16 → 70.59 | 9.64 → 2.51 | 0.55 → 0.56 |
| 10,000 | 130.98 → 162.48 | 113.83 → 128.50 | 18.57 → 4.95 | 0.66 → 0.79 |
| 50,000 | 575.73 → 1,013.81 | 628.22 → 539.55 | 99.83 → 17.10 | 2.02 → 1.74 |

| Offline media fixture | Phase 4 → Phase 5 |
| --- | ---: |
| Proxy startup through a complete 128 KiB range | 52.83 → 47.76 ms |
| Seek to first byte at a new offset | 39.56 → 38.84 ms |
| Read 1 MiB over loopback | 180.94 → 179.65 ms |
| Recover after 125 ms of simulated unavailable bytes | 241.99 → 239.88 ms |
| Save 128 KiB when TDLib replies with a completed file | 759.71 → 4.86 ms |
| Download status polls on that completion path | 2 → 1 |

The streaming rows use the binary TDLib worker in both versions. They measure the synthetic TDLib fixture, FFI, loopback HTTP and Flutter client together. The offline-save fixture returns a complete local file in TDLib’s initial download response and checks that the saved file has the expected length. The latency reduction in that fixture comes from skipping the next 750 ms status poll.

## Phase 6 collection loading and cache writes

A valid warm Mixed Media cache opens without building every collection object in Flutter. The worker reads the header, verifies the ordered media fingerprint, and keeps the saved revision and provider evidence. Filter, title search and static sort requests fetch 32 collection IDs at a time. The first window also returns the matching count in the same SQLite read transaction, which lets the existing grid keep its scroll range. The view retains up to eight ID windows and 64 decoded poster groups. The poster cache also trims retained member entries toward 4,096 while allowing at least 24 posters for the viewport. Very large individual collections can exceed that soft entry budget. At most 64 poster reads can be queued, and filter changes disregard obsolete window results.

The selected collection loads by ID with its original grouping, manual title, pinned provider result, edition flags and member order. Flutter still supplies the existing episode rows, playback queue and scroll behavior. Artwork keeps the existing URL and disk keys. A paged grid starts artwork work from visible posters, and cached equivalent provider relation refreshes avoid rebuilding the index. A refresh with unchanged media also leaves the paged view active. Mutations that can move a member or change grouping, live progress sorts, and playback that needs a collection queue from outside the current detail use the complete reconciliation path. Cores without the new symbols and saved projections without a valid query index use the existing restore path.

Phase 5 added normalized search bytes and SQLite index maintenance to the initial save. Phase 6 supplies the normalized text as a separate byte buffer. Rust borrows block slices for SQLite bindings, avoiding JSON escaping and decoding the same strings again. A new scope skips the temporary incoming-ID population and obsolete row scans. Existing scopes still update changed rows, remove deleted IDs and commit the projection with its query revision in one transaction. The persisted tables, sort keys, search semantics, raw media fingerprint, and compatibility projection keep their formats. For unsupported search input or an over-budget query projection, the writer can still use the smaller projection without the query index.

| Optional C ABI symbol | Contract |
| --- | --- |
| `auralis_catalogue_window` | Accepts the same normalized query as `auralis_catalogue_query`, with up to 64 IDs per call. Returns `[total, ids]` at offset zero and `[null, ids]` for later offsets. A missing or stale revision returns no buffer. Pass zero for the reserved argument and free a returned buffer with `auralis_bytes_destroy`. |
| `auralis_catalogue_save_v2` | Accepts the JSON projection and a separate normalized UTF-8 search buffer with one block per group in projection order. One NUL separates fragments and two NUL bytes separate groups. An empty block is used for uncategorized entries. The existing save symbol still accepts its JSON format. |

## Phase 6 verification and benchmarks

Offline Linux x64, Flutter 3.47.1, Dart 3.13.1 and release Rust 1.88. The same generated input contains 20 episodes per collection. Restore starts with source tracks already in memory. Phase 5 measures the entire display restore. Phase 6 measures opening the cache and returning the first 32 IDs, then times reading one collection separately. UI rendering and artwork require separate profiling. Initial save medians use new databases. The benchmark test is `test/library_phase5_benchmark_test.dart` with `AURALIS_PHASE5_BENCHMARK=1` and the matching release core selected by `AURALIS_CORE_PATH`.

| Videos | Initial save, Phase 5 → 6 | Phase 5 full restore | Phase 6 first ID window | Phase 6 first collection |
| ---: | ---: | ---: | ---: | ---: |
| 5,000 | 114.11 → 72.77 ms | 115.07 ms | 50.29 ms | 3.11 ms |
| 10,000 | 248.01 → 185.87 ms | 148.25 ms | 48.95 ms | 0.72 ms |
| 50,000 | 864.19 → 709.05 ms | 956.05 ms | 288.50 ms | 0.85 ms |

At 50,000 entries the initial write was 18% faster than the Phase 5 rerun and remained above the historical Phase 4 result of 575.73 ms. The original Phase 5 report measured 1,013.81 ms. The Phase 6 full restore fallback took 484.42 ms at 50,000 entries in the same benchmark. The worker measurement validates bounded outputs and timed I/O, while process allocator overhead and device memory remain unmeasured.

The standard Flutter suite passed 894 tests on Linux. A follow-up run of 21 catalogue and widget tests passed after the final refresh guard and warm-view widget regression were added. The Phase 5 core compatibility run passed 29 targeted Flutter tests. A separate ABI check opened a Phase 6 cache with both Phase 4 and Phase 5 libraries and verified that a Phase 4 rewrite invalidates the Phase 6 window while leaving its legacy projection readable. Rust passed 20 tests, strict Clippy passed with warnings denied, Dart static analysis reported no issues, and the C header passed compilation checks.

All nine standard-suite skips were reviewed. Seven are opt-in performance cases and passed in separate runs with their fixtures. Two still require a Windows host.

| Standard-suite skip | Phase 6 verification |
| --- | --- |
| Phase 2 media identification | Passed with `AURALIS_LIBRARY_BENCHMARK=1`. |
| Phase 3 restore, incremental writes, metadata and artwork | Passed with the release core built from v0.1.444 and `AURALIS_PHASE3_BENCHMARK=1`. |
| Phase 4 catalogue reopen, binary TDLib transport, and Spectrum | All three passed with `AURALIS_PHASE4_BENCHMARK=1` and the synthetic TDLib library. |
| Phase 5 catalogue and offline save | Both passed with `AURALIS_PHASE5_BENCHMARK=1`. |
| DPAPI secret round trip | Requires native Windows DPAPI. |
| Updater handoff integration | Requires a native Windows executable. |

The Cloudflare Worker passed 13 tests and TypeScript checking against its locked dependencies. Packaging verification covered the Flutter packaging fixtures with PowerShell, 44 Python tool tests, 11 release-policy tests, shell and PowerShell syntax checks, and archive integrity. Native Android, Windows and macOS build and installation checks remain open. The Linux TDLib fixture measured approximately 179 ms to read 1 MiB of binary loopback media and 240 ms of recovery after 125 ms of simulated unavailability. Spectrum host preparation measured 40.79 µs for the PCM feed and 34.45 µs for native precomputed bins on the same synthetic audio. The preset and renderer checks passed on the Linux host.

## Phase 7 poster and membership storage

A warm Mixed Media view uses compact poster records. Each row contains display metadata, optional artwork references, member and episode counts, and watched progress. The worker returns at most 32 posters per Flutter request. Flutter retains eight windows and discards results from obsolete requests. The first page includes the filtered count. A visible poster with missing provider metadata can still request its own collection for the existing preview lookup.

SQLite joins sparse playback values from the host against the persistent media-to-collection index. Progress and Unwatched use the same completion fraction as the existing view and the persisted normalized title and ID as tie-breakers. The watched and position data remain in the host's existing portable playback store. The SQL join starts from that sparse data and uses the scoped media index for lookups. Searches retain normalized substring matching over titles and filenames.

Playback from a warm Mixed Media channel resolves the selected media ID and reads only its collection, using the original Dart edition and queue rules. A separate bounded member-ID cursor is available to native and Dart callers. The current player and collection detail still assemble the selected collection in one operation.

The poster and membership tables share the projection revision and commit with the legacy and query tables. Initial schema creation shares the row-write transaction. Later writes replace membership rows only for changed or removed collections. Moving members between groups deletes affected memberships before creating new ones. The cache retains its logical payload and scope budgets and reclaims discarded sidecar pages through the existing bounded vacuum. Physical SQLite index pages can exceed the logical payload budget. A downgraded writer can still read and replace the legacy projection. Its replacement invalidates the newer sidecars, which the next compatible save can reclaim. If the sidecar save fails, the host retries with the previous projection formats. None of these tables is the source of record for media, edits, playback history or credentials.

| Optional C ABI symbol | Contract |
| --- | --- |
| `auralis_catalogue_browse`, mode 0 | The request uses the existing normalized window parameters, with optional `progress` (media ID to fraction) and `watched` (media IDs). Returns `[totalOrNull, [[id, memberCount, watchedCount, fraction, poster], ...]]`. Each poster contains name, type, year, pinned title index, manual name, recognized title index, thumbnail media ID, and episode count. Title indexes refer to the projection's evidence dictionary. Maximum 64 posters. |
| `auralis_catalogue_browse`, mode 1 | Pass `{"media":"..."}` for an owning collection ID or JSON null. Pass `{"group":"...","offset":0,"limit":128}` for media IDs in resolved playback order. Maximum 128 IDs. |

Both modes require the matching projection revision. A missing or stale projection returns no buffer. Free successful results with `auralis_bytes_destroy`. Existing exports and the ABI version are unchanged.

## Phase 7 verification and benchmarks

Paired Linux x64 runs used Flutter 3.47.1, Dart 3.13.1 and Rust 1.88 release cores. The Phase 7 test harness selected the Phase 6 or Phase 7 release library via `AURALIS_CORE_PATH`. Each generated group has 20 episodes. Results are medians of four measured trials after an excluded warm-up. Save uses a fresh SQLite file per trial. Page and queue timings start after cache open and validation, with the source tracks already in memory. The Phase 6 page loads 32 IDs and their detail records. The Phase 7 page reads 32 compact posters and includes watched activity. The queue column measures finding the selected media and fetching its one complete group. It excludes playback startup and decoder work.

| Videos | Fresh save, Phase 6 → 7 | First 32 posters, Phase 6 → 7 | Find and load selected group, Phase 6 → 7 |
| ---: | ---: | ---: | ---: |
| 5,000 | 71.32 → 114.89 ms | 37.96 → 6.38 ms | 26.78 → 2.01 ms |
| 10,000 | 140.23 → 181.46 ms | 27.45 → 5.17 ms | 45.96 → 1.47 ms |
| 50,000 | 869.27 → 1,212.37 ms | 34.64 → 19.63 ms | 436.93 → 1.84 ms |

The fresh save remained slower at every tested size with the additional poster and membership indexes. The source fingerprint batches UTF-8 conversion and the writer commits the schema with the data, but those changes did not offset the extra writes in this benchmark. The page and queue cases show the benefit of the new index. The benchmark runs with `AURALIS_PHASE7_BENCHMARK=1 flutter test test/library_phase7_benchmark_test.dart`. These timings measure offline worker and cache operations. They exclude UI rendering, artwork requests and application-wide or device memory use. A separate 50,000-member ABI stress fixture with 45,020 watched IDs verified progress, a late Unwatched page and a filtered search. Those single calls took about 190–225 ms each, including request serialization. Dense playback history still incurs work on every page.

The final release core passed 895 Flutter tests on Linux, plus a separate run of 16 targeted catalogue and UI cases. The Phase 6 native library passed 36 fallback tests using the Phase 7 Dart code. The ABI verification checked all 43 existing exports, opened a Phase 7 cache with Phase 6 and Phase 4, and verified recovery after a Phase 6 rewrite. Rust passed 21 tests. Formatting, strict Clippy, Flutter static analysis and the C header check passed.

The standard Flutter run skipped ten tests. Eight are opt-in benchmarks covering the Phase 2–7 fixtures. Two require Windows for DPAPI and the updater executable handoff. All eight opt-in tests passed in separate runs, including the synthetic TDLib transport and Spectrum checks.

Cloudflare Worker verification passed 13 tests and TypeScript checking. Local packaging verification covered the Android source layout, 44 Python tool tests, 11 release-policy tests, PowerShell and shell syntax, and the source archive. The Visualizer preset assets and renderer checks passed on Linux, with zero smoothed-bin difference on the synthetic feed. These checks leave the Rust FFT opt-in.

## Phase 8 revision-scoped playback reader

Flutter still owns positions, known runtimes and watched state, including sync and backup behavior. The warm Video grid snapshots that state when its playback data or source track revision changes. Unchanged pages send only sort, filter and pagination parameters to the worker. A changed host snapshot crosses the isolate boundary once. The worker diffs it and sends changed media IDs to Rust. The first request with history builds the reader's temporary per-media and per-collection tables. Subsequent changes replace the affected media records and aggregate only their collections. A large individual collection still requires recomputing that collection's sum on update. The current host diff still scans the changed snapshot.

The reader uses a read-only connection to the catalogue file and isolates activity in SQLite TEMP tables. These tables cannot update the persistent playback or cache format, and separate readers cannot overwrite each other. Each query verifies the projection revision in its read transaction. A stale revision returns no page. The worker releases the reader on close or when it moves to the reconciliation path. Cancellation drops queued results and then closes the reader on the worker. An already running synchronous native call can finish before it closes. Phase 7's stateless browse call remains available when the reader symbol or cache sidecar is unavailable.

Membership writes reuse the existing scoped group index to delete changed and removed groups without walking every media row. A fresh database loads the membership rows before building their secondary index in bulk. Large fresh inserts can order their primary keys before insertion. Search bytes, poster records, group details, the original compatibility projection and its index formats are unchanged. This improves native writes in some workloads. The full Flutter cold-write path still encodes and fingerprints the complete catalogue and maintains both projections for downgrade recovery.

| Optional ABI | Contract |
| --- | --- |
| `auralis_catalogue_reader_open` | Open one disposable reader for account database path, channel scope and current 32-character cache revision. |
| `auralis_catalogue_reader_page` | Use the browse mode 0 window request and result. The optional `activity` JSON object maps a Telegram media ID to `[fraction, watchedInteger]` or null to delete. Seed with the current snapshot once, then send only changes. Fractions are 0–1 and watched values 0 or 1. Use at most 64 posters. Serialize operations per reader and free result bytes with `auralis_bytes_destroy`. |
| `auralis_catalogue_reader_close` | Release the connection and its temporary state. The handle is invalid after close. |

The ABI version and the older exports are unchanged. The Rust core has no Flutter dependencies.

## Phase 8 verification and benchmarks

The native comparison used the exact Phase 7 and Phase 8 release cores on Linux x64 with Rust 1.88. It uses synthetic databases with 90% watching history and one collection holding 20% of the catalogue. There are seven measured trials per core and size after a warm-up. Reads include request encoding and result decoding. Cache writes use identical pre-encoded buffers. Peak RSS is the whole benchmark process, including fixture allocations.

| Media | Initial dense page (ms) | Later dense page (ms) | Filtered search (ms) | Update one watched entry (ms) |
| ---: | ---: | ---: | ---: | ---: |
| 5,000 | 22.39 → 23.04 | 17.26 → 0.88 | 19.45 → 0.80 | 20.68 → 1.15 |
| 10,000 | 30.04 → 41.51 | 34.78 → 0.92 | 30.75 → 0.98 | 34.21 → 1.17 |
| 50,000 | 167.18 → 227.07 | 161.54 → 1.99 | 165.83 → 1.84 | 155.25 → 2.96 |

| Media | Fresh native write (ms) | Rewrite one group's membership (ms) | Change history in large group (ms) | Peak process RSS (MiB) |
| ---: | ---: | ---: | ---: | ---: |
| 5,000 | 22.58 → 24.65 | 13.11 → 13.86 | 20.78 → 2.18 | 19.04 → 19.46 |
| 10,000 | 53.40 → 38.06 | 23.01 → 14.03 | 30.95 → 2.91 | 23.30 → 23.97 |
| 50,000 | 244.10 → 140.12 | 97.69 → 62.92 | 159.93 → 9.16 | 58.86 → 56.42 |

The late member-ID page in the 10,000-member collection took 0.69 ms on Phase 8. Reading the same entire compatibility detail took 14.81 ms. The existing Flutter detail still uses the full record. An initial dense page can be slower because it constructs the temporary index. Subsequent pages reuse that work. A single-media update in the large group still re-sums the active members of that group.

A separate run of the existing Flutter worker benchmark includes host projection, encoding and SQLite. Both cores use the same Phase 8 test harness, with 20 episodes per group. Read times start after cache open and fingerprint validation. Each save uses a fresh SQLite file. These are offline worker operations without rendering, artwork I/O, playback or network access.

| Media | Fresh worker save (ms) | First 32 posters (ms) | Find and load one collection (ms) |
| ---: | ---: | ---: | ---: |
| 5,000 | 90.12 → 91.27 | 3.79 → 3.03 | 1.23 → 1.31 |
| 10,000 | 223.34 → 128.03 | 4.35 → 4.95 | 1.30 → 1.15 |
| 50,000 | 1159.18 → 738.27 | 13.74 → 10.30 | 1.77 → 1.82 |

The cold-write regression is not universally resolved. Fresh and incremental writes still include a complete downgrade-compatible projection, and first-use timings vary with file cache, workload and host load. No change to cache formats or budgets was required.

Run either core with `python3 tool/benchmark_catalogue_phase8.py /path/to/libauralis_core.so 50000`. Run the Flutter case with `AURALIS_PHASE7_BENCHMARK=1 AURALIS_CORE_PATH=/path/to/libauralis_core.so flutter test --no-pub test/library_phase7_benchmark_test.dart`.

The full Linux Flutter suite passed 895 tests and skipped ten opt-in or Windows-only cases. A further targeted run covered the final core's Video catalogue and view. The Phase 7 core passed 29 Phase 8 Dart fallback tests. Native checks exercised a watched change and removal, rollback for an invalid delta, and stale revision rejection. The Flutter regression also verifies cancellation of a queued page. A downgrade check confirmed all prior exports, a Phase 7 read and rewrite of a Phase 8 cache, and rejection of the stale Phase 8 reader.

Rust passed 21 tests. Strict Clippy, Rust formatting, strict Flutter analysis, C header compilation, 13 Worker tests and TypeScript checking passed. Packaging verification covered 44 Python tool tests, 11 release-policy tests, Android source layout, shell syntax, Visualizer source and renderer checks, and source archive integrity. The synthetic TDLib loopback and native Spectrum checks passed on Linux.

## Phase 9 production integration

The warm Mixed Media play action can resolve an ordered queue of Telegram media IDs and the selected index using the saved membership index and the existing resolved episode order. The worker checks the catalogue revision in the SQLite read transaction. Flutter resolves IDs against the current channel and captures the ordered `VideoSource` list at player handoff. Library refreshes and collection edits can change later launches while the active player retains its source order and selection. Regular episodes and unambiguous edition sections use the compact path. Film editions and selections tied to provider family editions still use the existing Dart rules. Older Rust cores, missing tracks and unavailable revisions keep the existing collection fallback.

The warm artwork and title lookup derives compact local evidence from the selected stored collection. It returns the source name, type, year, singleton ID, episode flags and maximum episode. The shared Flutter matcher applies the same provider ranking, film eligibility, year and episode-count rules to this evidence. The normal visible-poster path keeps the associated thumbnail without loading collection members into Flutter. Retries whose poster window has been evicted can recover its thumbnail from the existing detail path. Provider HTTP, pacing, manual edits, credentials and relationship reconciliation retain their existing owners.

The playback store records up to 512 recently changed Telegram media IDs with monotonically increasing revisions. Ordinary position, watched and runtime changes send just the affected media values from the UI to the worker, then to the native reader. A changed track source, a bulk history replacement or a reader that falls behind triggers a fresh full snapshot. The worker preserves a current copy for older cores and the stateless fallback. The playback settings and sync format are unaffected. The initial native activity load builds its private group index in bulk after inserting rows. The reader encodes requests directly as UTF-8. Cancellation still drops a pending reply and releases the worker reader after an in-flight synchronous query returns.

The existing C ABI exposes both additive operations via `auralis_catalogue_browse`. All 47 Phase 8 exports are present, the ABI version is unchanged, and older cores return null for the new modes. The operations read the existing cache projection. The SQLite schema and the compatibility snapshot format stay the same.

| Mode | Input and output |
| --- | --- |
| 2 | JSON string media ID. Returns `[selectedIndex, orderedIds]` for a resolved queue or no buffer for a stale, unavailable or ambiguous queue. The host owns the captured list after decoding. |
| 3 | JSON string collection ID. Returns `[id, sourceName, sourceKind, sourceYear, memberCount, singletonMediaId, hasEpisodeMarkers, allFilmEditions, hasRegularMembers, maxEpisode]`. Flags are 0 or 1. A missing or stale collection returns no buffer. |

Both modes return owned bytes that must be freed with `auralis_bytes_destroy`. `sourceKind` is the existing catalogue kind ordinal. `singletonMediaId` and `maxEpisode` can be null. Queue and preview preparation still read and parse the selected SQLite compatibility record on the Rust side. This avoids transferring that record and constructing its member objects in Flutter. Memory remains proportional to the selected collection in the native read and active queue. The Music and All Videos live data models are unchanged.

Current Phase 11D mode 2 also accepts an object with `media` and the account Video `repository` path to capture a durable playback queue. The optional `publication_revision` is checked before queue allocation. For explicit editions, put these fields in a `selection` object with `expected_order`, the lowercase SHA-256 of the concatenated UTF-8 JSON media ID strings in playback order. Rust captures only a matching order. Older cores reject the nested request and the application keeps its existing explicit selection path.

## Phase 9 verification and benchmarks

Offline Linux x64 medians, using Rust 1.88 release builds and seven measured repetitions per core and size. The fixture has 90% watching history, and the requested collection holds 20% of the catalogue. The Phase 8 ABI probe follows the original lookup and decodes the full detail before extracting queue IDs or match evidence. The Phase 9 probe decodes the compact result. Fresh and incremental writes use the same pre-encoded projections. None of these figures measures UI frames, playable startup, a live network or device memory.

| Entries | Large queue (ms) | Match evidence (ms) | First dense native page (ms) | Fresh native write (ms) | One-group rewrite (ms) |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 5,000 | 1.93 → 1.27 | 1.84 → 0.90 | 18.96 → 22.16 | 19.46 → 18.30 | 8.74 → 8.09 |
| 10,000 | 3.42 → 1.58 | 3.30 → 0.97 | 44.87 → 26.29 | 41.05 → 34.48 | 16.31 → 9.37 |
| 50,000 | 13.83 → 10.93 | 13.41 → 6.29 | 223.33 → 225.19 | 218.26 → 172.13 | 64.03 → 60.52 |

Peak process RSS in the 50,000-entry native benchmark was 58.3 → 57.7 MiB, including the Python fixture. The later dense page took 2.70 → 2.83 ms. One history update in the large collection took 12.95 → 13.06 ms.

The first dense page still builds the temporary index. The large-group single-change case still recomputes the affected group's aggregate to preserve the established floating-point order. The first dense native page was slower at 5,000 entries and slightly slower at 50,000. The write measurements include host and disk-cache variability. A cold cache build still performs full encoding and persistence for compatibility.

A separate paired Flutter worker workload uses one compiled Phase 9 core for both paths and 20 episodes per group. It compares the Phase 8-style host snapshot on each change with the Phase 9 journal, including host preparation, isolate transfer, delta conversion, FFI and SQLite. Both queries return identical posters. Medians use four trials after warm-up.

| Entries | One watched change, full snapshot (ms) | One watched change, journal (ms) |
| ---: | ---: | ---: |
| 5,000 | 8.21 | 2.93 |
| 10,000 | 18.12 | 4.10 |
| 50,000 | 99.16 | 13.28 |

Run the ABI benchmark with `python3 tool/benchmark_catalogue_phase8.py /path/to/core.so 50000`. Add `--compact` for Phase 9. Use `AURALIS_PHASE7_BENCHMARK=1 AURALIS_PHASE9_BENCHMARK=1 AURALIS_CORE_PATH=/path/to/core.so flutter test --no-pub test/library_phase7_benchmark_test.dart` for the worker comparison.

The Linux Flutter suite passed 895 tests and skipped 10 default opt-in or Windows-dependent cases. The final targeted catalogue, playback window and packaging tests passed 20 cases. The Phase 8 core passed 17 tests with the Phase 9 Dart host. Rust passed 21 tests, formatting and strict Clippy. Flutter strict static analysis reported no issues. The native compatibility check verified all previous exports, real Phase 8 read and rewrite of the cache, and rejection of stale compact requests.

All eight opt-in Flutter benchmarks passed separately, including the synthetic TDLib transport and Linux Spectrum cases. Worker verification passed 13 tests and TypeScript checking. PowerShell packaging fixtures and source checks passed. Packaging checks included 44 Android tool tests, 11 release-policy tests, C header checks, shell syntax, the Visualizer assets and renderer, and source archive integrity. Native release packages and installed Android, Windows and Apple Silicon behavior are outside this Linux verification. Live Telegram and cross-device playback remain unverified. Rust Spectrum stays opt-in.

## Phase 10 production changes

Telegram Video playback captures the ordered Track references once. The player constructs a playable source when it reads a position and stores updated TDLib file references only for affected positions. Ordinary Library and metadata refreshes preserve the captured order and selection. Explicit Library sort, manual reorder and removal still use their existing actions. Those edits can materialize a mutable source list. The application can still load a fallback queue when its saved revision is stale or the selection needs Dart edition rules. The immutable snapshot retains one Track reference per active queue position.

Large enhanced LRC and decoded QRC now pass a UTF-16 buffer through the shared core. Rust returns timing markers and UTF-16 text spans. Dart applies the same offsets, trimming, time clamps, duplicate cues and word or syllable grouping. Tiny inputs, an older core and inputs outside the native scanner's limits use Dart. QRC XML, TTML, language detection, translation caching and provider calls continue on their current paths.

The additive `auralis_lyric_timing` export takes UTF-16 code units, a count and a format (0 for enhanced LRC or 1 for decoded QRC). Each little-endian result row contains a cue-count and part-count, cue start times in milliseconds, and four words per part (start/end UTF-16 positions and start/end times). `UINT32_MAX` marks an unavailable time. The caller frees returned bytes with `auralis_bytes_destroy`. The existing ABI version and 47 Phase 9 exports are preserved. SQLite schema, compatibility wire format, Worker APIs and portable sync payloads stay compatible with the baseline.

## Phase 10 offline performance

The repeated ABI comparison uses the Phase 9 and Phase 10 release cores, a 90% watching history, 20% of the catalogue in the large collection and seven measured trials per size. The queue column is the SQLite ABI query with JSON decoding, separate from Dart player handoff. Reads and writes exercise the same SQLite implementation in both versions, so the differences in this table measure run-to-run variation. Fresh writes include the complete compatibility projection and still vary by fixture and host. The catalogue writer regression was reduced in prior phases and remains workload-dependent.

| Entries | Fresh SQLite write (ms) | First dense page (ms) | Later dense page (ms) | One-group rewrite (ms) | Large-group history update (ms) | Large queue ABI (ms) | Peak process RSS (MiB) |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 5,000 | 18.43 → 15.97 | 12.26 → 11.58 | 0.51 → 0.48 | 8.25 → 6.92 | 1.11 → 1.16 | 0.81 → 0.79 | 19.68 → 19.78 |
| 10,000 | 22.47 → 29.08 | 22.73 → 21.72 | 0.72 → 0.58 | 8.31 → 8.44 | 1.76 → 1.72 | 1.31 → 1.38 | 24.15 → 24.36 |
| 50,000 | 188.16 → 207.12 | 163.81 → 158.13 | 2.03 → 2.28 | 50.58 → 49.34 | 8.41 → 10.54 | 8.77 → 7.19 | 58.29 → 56.87 |

Use `python3 tool/benchmark_catalogue_phase8.py /path/to/core.so 50000 --compact` and substitute 5,000 and 10,000 for the smaller fixtures. RSS includes Python and its generated input. The source wrapper benchmark uses already loaded tracks and excludes the SQLite query, TDLib, media decoding and rendering. Run it with `AURALIS_FINAL_BENCHMARK=1 AURALIS_CORE_PATH=/path/to/core.so flutter test --no-pub test/phase10_workloads_test.dart`.

The queue test times the old eager wrapper and copy path alongside the production snapshot on the same Flutter Linux host, over nine measured trials after warm-up. The 50,000-entry handoff avoids constructing 50,000 `VideoSource` wrappers and reduces the two retained lists of source references to one captured list of Track references, plus sparse replacements. That is an allocation count derived from the handoff code. The RSS numbers above measure the separate ABI process.

| Workload | Phase 9 approach (ms) | Phase 10 approach (ms) |
| --- | ---: | ---: |
| 5,000-entry Video queue handoff | 0.520 | 0.039 |
| 10,000-entry Video queue handoff | 0.321 | 0.057 |
| 50,000-entry Video queue handoff | 14.686 | 1.760 |
| 512-line enhanced LRC | 6.775 | 2.145 |
| 512-line QRC | 7.073 | 2.252 |

The lyric comparison uses the same Dart host with the Phase 9 fallback and Phase 10 library selected separately. A standalone Dart merge-capture workload with 2,000 favorites, 2,000 playlist entries and 2,000 positions returned identical replica fingerprints. Its median was 8.07 → 8.47 ms. The sync implementation is the same and the difference is within the run-to-run variation. A separate AOT projection-encoding probe kept the bytes identical with larger JSON buffers. At 50,000 rows, using a 32 KiB buffer took 79.36 ms versus 76.46 ms with the existing 256-byte buffer. The production encoder retains its existing buffer.

## Performance record across the migration

The phase-specific sections retain their own baselines, host setup and workloads. Numbers across different rows are independent comparisons.

| Phase | Representative measured workload |
| --- | --- |
| 1 | Added the portable search ABI and plain LRC scanning. The baseline records no independently comparable Phase 1 before-and-after series. |
| 2 | Warm 50,000-entry Music query 23.96 → 3.77 ms. |
| 3 | First indexed rows from a 50,000-entry snapshot 313.7 → 3.0 ms. |
| 4 | Restore resolved catalogue versus rebuild, 50,000 entries, 2,692.0 → 364.4 ms. Synthetic TDLib transport for 100 parts of 128 KiB, 79.6 → 23.2 ms. |
| 5 | First filtered search at 50,000 99.83 → 17.10 ms. Fresh save 575.73 → 1,013.81 ms. Synthetic completed offline save 759.71 → 4.86 ms. |
| 6 | First cache write at 50,000 864.19 → 709.05 ms on its paired fixture. |
| 7 | Find and load one collection at 50,000 436.93 → 1.84 ms. Initial write 869.27 → 1,212.37 ms on that fixture. |
| 8 | Later dense progress page at 50,000 161.54 → 1.99 ms. First page 167.18 → 227.07 ms. |
| 9 | Send a watched change in the 50,000-entry worker workload 99.16 → 13.28 ms. |
| 10 | See the queue handoff, timing parser and fresh-cache comparisons above. |

## Final verification and platform coverage

Host verification used Flutter 3.47.1, Dart 3.13.1 and Rust 1.88 on Linux x64. The bundled Worker passed its 13 Node tests, TypeScript checking and a Wrangler dry run. Worker cases cover account isolation, retries and idempotent receipts, conflict and deletion handling, room permissions, and queued playback state.

| Check | Result |
| --- | --- |
| Full Flutter suite | 897 passed and 11 skipped in the default run. Nine opt-in benchmark cases passed separately. The updater handoff and DPAPI tests require Windows. |
| Native toolchain | 23 Rust tests passed, and release build, formatting and strict Clippy passed. |
| Flutter analysis | Passed with fatal infos enabled. |
| Older native core | 19 Flutter compatibility and lyrics tests passed with Phase 9. The SQLite downgrade probe verified that Phase 9 and Phase 4 can read a Phase 10 cache and that a Phase 9 rewrite invalidates the stale poster projection. |
| C ABI | Linux export comparison retained all 47 Phase 9 symbols and the ABI version. The C11 and C++17 header checks passed. |
| Synthetic media and data | Eight opt-in Library, TDLib, download and Spectrum benchmarks passed. The separate Phase 10 large-queue and timing probe passed with both cores. |
| Packaging and renderer | 44 Android tool tests, 11 release-policy tests, Android source validation, shell syntax, PowerShell version validation and Visualizer source and renderer checks passed. |
| Android ARM64 and x86_64 | No Android SDK/NDK or test devices on this host. The workflow retains both ABI choices and its 16 KiB output check. ABI alignment, installation and upgrades were not tested on an APK. |
| Windows x64 | Native compiler, installer and device checks require Windows. Linux can execute the PowerShell packaging fixtures. |
| Apple Silicon macOS | The arm64 workflow is configured to package with the pinned libraries. Xcode, signing and native installer verification require a macOS runner. |

The synthetic TDLib fixture measured 66.00 → 46.75 ms to read the initial 128 KiB and 338.71 → 180.28 ms for 1 MiB over loopback when switching from the existing JSON transport to the existing binary transport. The same fixture simulates 125 ms of unavailable bytes. Its recovery took 260.50 → 241.10 ms. Spectrum host preparation was 74.59 → 51.79 µs per frame for the synthetic input. These comparisons exercise the existing fallback and native paths in a single host version, using an offline TDLib fixture.

## Retained implementation boundaries and open verification

The following paths remain part of the supported architecture. The migration effort ends with 0.1.452. Future improvements can ship as regular Auralis updates.

| Area | Current boundary and evidence needed for a replacement |
| --- | --- |
| Music and All Videos | Bounded SQLite restore feeds live Dart track maps still shared by merged channels, favorites, playlists, artwork, history and playback. A fully on-demand display needs a stable merged projection and incremental events for local and Telegram scopes. |
| Collection details, seasons, editions and queues | Saved posters and member-ID windows are SQLite-backed. Collection details still load a complete resolved group for duplicate, season and edition rules. A launch captures the queue references and performs lazy source wrapping. A bounded queue across refresh and eviction needs persisted immutable queue revisions or another backing store with explicit lifetimes. |
| Incremental edits, filename rules and provider scheduling | SQLite membership updates affected groups, and native media hints cover verified patterns. Edit, provider and franchise changes may still require broader Dart re-evaluation. Safe partial reconciliation needs dependency invalidation for removals, family cycles, merges and splits. Provider requests require parity for credential changes, per-host pacing and shared cancellation. |
| Fresh writes and progress | Full compatibility encoding and writes remain necessary for older versions. The first dense progress view still seeds a temporary index. Later views reuse it. A large affected collection can still require a re-sum to preserve floating-point order. |
| Streaming, preloading and downloads | The native TDLib transport and explicit range validation are active. Dart still binds range lifetimes to libmpv requests and owns socket backpressure, seek generations, priority, cache writes and interrupted retry. Linux fixtures exercise synthetic transport only. Live TDLib traces across seeks, slow clients and reconnect are needed to compare a replacement. |
| Merge-only sync and Listen Together | The Dart client, native secret storage and Worker remain responsible for durable acknowledgements, conflict resolution, account boundaries and authorized room transitions. Moving those policies requires replayed reconnect, deletion and conflict traces with the Worker, and clock, drift and Telegram delivery verification on connected players. |
| Advanced lyrics and translation | The native timing path covers validated enhanced LRC and decoded QRC. Dart owns TTML tree semantics and provider scheduling and caching. Nested TTML, backing vocals and embedded translations need equivalence fixtures before moving tree processing. |
| Spectrum, packages and device performance | The Rust FFT remains opt-in. Supported-platform capture, preset fidelity, frame pacing, audio startup, dropped frames, native installer upgrade and downgrade, 16 KiB APK alignment and real-device CPU, GPU, memory and battery remain separate checks. |


## Post-migration update in 0.1.453

The public C ABI adds `auralis_media_cursor_read_at` and `auralis_media_cursor_find`. Both return the existing packed Media page and leave sequential iteration unchanged. Random windows and media-ID lookups see the same committed snapshot even when a refresh publishes new rows. A zero-length window returns the header. Flutter uses the packed path for Video cache headers and bounded reads, and keeps the JSON reader and legacy file fallback for older cores or incomplete packed windows. The [native UI architecture](NATIVE_UI_ARCHITECTURE.md) records ownership, platform adapters, compatibility and the work needed for independent apps.

Media and catalogue cache writers now create their secondary indexes after inserting the initial rows, within the same transaction. Existing databases keep the same indexes and continue to update affected rows. The schema, compatibility mirror, cache budgets and sync format remain compatible. A dirty rewrite still retains the old rollback mirror and performs the required durable write.

Music restore and scan work now checks the captured account cache on completion. A changed scope clears previous results, invalidates pending loads and starts a new restore. Library page workers also wait for their first demand before opening SQLite, so cancelling before the worker handshake cannot leave a reader open. On a later cancellation the worker receives a stop request and closes the cursor after its current read.

The Video stream cache shares one in-flight disk read and checksum across overlapping requests for the same cached slice. Clear and close wait for those readers before touching the file. A deterministic test holds a file open, overlaps two reads, verifies a single open, starts a clear and releases the read only after confirming the clear is pending. This guards cache disposal and deletion without changing bytes, cache format, TDLib download policy or libmpv playback.

### Paired offline storage measurements

Linux x64, Rust release builds, exact 0.1.452 and 0.1.453 libraries. Media results are medians over nine trials after warm-up. Catalogue results use the existing seven-trial fixture, with 90% watching history and the largest collection holding 20% of entries. Fresh timings cover writing a pre-encoded payload and indexes into a temporary SQLite database. Window timings include opening and closing the reader, Rust serialization, the FFI call and copying the output buffer. They exclude Flutter row construction. The cold ID baseline decodes a whole JSON cache read before locating one ID. The new lookup uses the existing index and one packet. The old app can already use a retained map after a full restore.

| Rows | Fresh Media write (ms) | Fresh Video catalogue write (ms) | 128-row Media window (ms) | Result bytes | Cold Media ID lookup (ms) |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 5,000 | 35.19 → 40.73 | 16.76 → 16.53 | 0.802 → 0.717 | 35,142 → 17,297 | 44.08 → 1.23 |
| 10,000 | 84.42 → 67.40 | 42.83 → 46.71 | 0.867 → 0.637 | 35,396 → 17,297 | 102.16 → 1.89 |
| 50,000 | 390.57 → 301.21 | 231.09 → 157.20 | 0.866 → 0.651 | 35,780 → 17,681 | 517.27 → 7.77 |

The 50,000-row one-media rewrite took 99.65 → 102.73 ms, and a one-group catalogue rewrite took 60.48 → 56.51 ms. Cold lookup workload process peak RSS was 133.2 → 95.2 MiB, including Python fixture allocations. The catalogue probe process RSS stayed near 58 MiB. Large cold writes improved in this run. Small cold writes and selected incremental operations were slower, so there is still workload-dependent write cost. Scope, graph reconciliation, compression and the compatibility mirror can dominate end-to-end startup or save time. Run the probes from the project root with `python3 tool/benchmark_media_windows.py /path/to/core.so 50000` and `python3 tool/benchmark_catalogue_phase8.py /path/to/core.so 50000 --compact` for each core and fixture size.

### Architecture and lifecycle audit

| Path | Verified or retained boundary |
| --- | --- |
| Startup and Music | Snapshot headers and native row cursors can answer bounded requests. Current Music startup still drains the selected-channel snapshot into the live model used by playback, favorites, discovery, artwork and local merges. Account changes now cancel application of old data. |
| All Videos and scrolling | Mixed Video posters and member IDs use SQLite pages. Several single-series, search and edition branches still resolve against the full track map, and the Flutter widget layer retains sorted references. Host tests cover scroll continuity and rebuild behavior. Device frame timings were unavailable. |
| Collections and playback | The collection worker has fast paths for plain episode removals and payload changes. Provider families, aliases, manual assignments and edits that change grouping can still rebuild broader state. A preserved player order currently retains Track references across refreshes. Persistent paged queues need immutable revisions and recovery semantics. |
| Playback, preload and cache | Loopback generation cancellation and backpressure stay in the Dart proxy. Binary TDLib payloads, range validation and the cache's per-slice read sharing cover expensive transfers. Live startup, seek recovery, battery and memory need on-device tests with the pinned native libraries. |
| Background sync and rooms | Dart owns local generation, acknowledgements and replica projection. Worker tests exercise permissions, reconnect, isolated accounts and merge idempotence. Moving those services requires a shared storage and event boundary with the same credential protection and offline behavior. |
| Lyrics, audio and rendering | Native timing extraction and testable Spectrum DSP are portable. TTML, provider requests, capture, audio routing and rendering keep their current owners. Rust Spectrum stays opt-in. Test fixtures cover timing parity and Visualizer behavior, including bounded preset and frame handling. |

For comparable device runs, use the existing `AURALIS_PROFILE_FRAMES=true` build define in a profile build. Capture first-frame elapsed time, p95 UI and raster time while scrolling, playback startup and seek, peak and steady-state memory, and background jobs with the same library and account in both versions. Record the device refresh rate, cache state, network and native library versions alongside the measurements.

### Host performance fixtures

The existing offline TDLib fixture measured 64.06 → 47.40 ms to return the first complete 128 KiB slice and 339.44 → 201.14 ms to read 1 MiB when switching from the existing JSON path to the existing binary path. These describe the two transport modes in 0.1.453. Synthetic completed-file saving took 5.88 ms. A 50,000-entry worker fixture measured 160.82 ms for a full watching snapshot versus 14.57 ms for an activity delta. Spectrum preparation measured 47.91 → 33.41 µs per synthetic frame. The cache lifecycle test separately verifies one file open per overlapping slice and no early deletion. These workloads exclude device playback, network jitter, UI frame timing and real downloads.

### Verification

- Linux full Flutter suite passed 899 tests with 11 default skips. A separate run passed seven opt-in performance cases. Two Windows tests require native DPAPI and updater handoff. The Video stream suite passed all 34 independently.
- Rust formatting, strict Clippy, the release build and all 23 Rust tests passed. Flutter analysis passed with fatal infos enabled.
- The v0.1.452 native library passed 18 targeted fallback tests. Both cores opened compatible cache files, a legacy mirror rewrite invalidated the structured rows, and the new core rebuilt them. All 48 existing exports and ABI version 1 are intact. The two cursor operations are additive. C11 and C++17 header checks passed.
- Worker TypeScript checks, 13 tests and the Wrangler dry-run bundle passed. The packaged Worker logic is unchanged.
- Android source validation and 44 tool tests, 11 release-policy tests, PowerShell packaging verification, shell syntax and Visualizer checks passed.

The Linux host has no Android SDK/NDK or connected Android device. Windows x64 installer execution and Apple Silicon macOS packaging need their respective runners. Source, package-tool and fixture verification can run on Linux. Android APK 16 KiB alignment, signed installer upgrades, real-device startup and scrolling, and live Telegram performance remain unverified.



## Shared application policy integration in 0.1.454

Production Music unshuffle now restores saved object occurrences in linear time. Rust receives compact per-item identity slots and returns an ordinal permutation. Existing duplicates, removed items, and new items retain the same behavior as the previous sequential identity search. Flutter keeps the active queue, shuffle randomness, persistence, Track objects and playback integration. The compatibility path uses a linear identity-indexed Dart implementation.

Listen Together uses the native room clock and correction policy. The thresholds are unchanged, with corrections over 180 ms for a state change and over 650 ms after a two-second cooldown for steady playback. Completed playback can seek when a changed state has more than 500 ms remaining. The Worker remains the authority for permissions and room state. The Dart coordinator still owns network and audio effects.

Ordinary pending online sync edits use one shared native decision after validation and receipt checks. Seed handling, device ordering, timestamp ties and tombstone precedence are retained. Dart still owns durable change tracking, counters, encryption and merge projection. No account, database, credential, settings, or Worker wire-format migration is required.

See [NATIVE_UI_ARCHITECTURE.md](NATIVE_UI_ARCHITECTURE.md#shared-application-policies) for the typed C ABI inputs and lifetimes. Independent native applications still need shared service state, subscriptions and persistence, along with host adapters. Fully on-demand Library queries, Telegram and download orchestration, metadata and lyrics providers, settings, durable replication and room lifecycle remain partly or wholly host-owned.

### Offline benchmark

Deterministically shuffled Music queues in the Linux Dart VM with the Rust release library loaded. Each row is the median of five measured trials after one warm-up, including Dart slot mapping, allocation, FFI and Track restoration. Both paths preserved the same Track identities in the original order. The baseline uses the exact previous ordered identity search. The test measures queue restoration in isolation and excludes playback, library paging and UI rendering.

| Queue entries | Previous Music restoration (ms) | Shared native policy with Dart binding (ms) |
| ---: | ---: | ---: |
| 5,000 | 119.410 | 2.488 |
| 10,000 | 292.322 | 6.455 |
| 50,000 | 5,352.413 | 29.188 |

Run `AURALIS_CORE_PATH=/absolute/path/to/libauralis_core.so dart tool/benchmark_application_services.dart`. The same command without a configured core exercises the linear Dart fallback. The queue improvement comes from replacing repeated identity searches with indexed matching. Room and sync policies are parity changes without a measured end-to-end speedup.

### Verification

- Full Linux Flutter suite passed 902 tests with 11 default skips. The v0.1.453 core passed 39 targeted fallback tests, including application policy parity, Listen Together and online sync.
- Rust formatting, strict Clippy, the release build and all 26 Rust tests passed. Flutter analysis passed with fatal infos enabled.
- ABI version 1 and all 50 v0.1.453 exports were retained. The probe verified the four optional additions, SQLite upgrade and downgrade recovery, C11 and C++17 header compatibility, and 128 concurrent queue operations across independent buffers.
- Worker TypeScript checking, 13 integration tests and the Wrangler dry run passed. Worker application code and wire formats are unchanged. Android source validation, 44 Android tool tests, 11 release-policy tests and Windows packaging-script version validation passed.
- A separate no-core process verified the linear Dart fallback with the same synthetic queues. It took 1.38 ms at 5,000 entries, 3.39 ms at 10,000 and 36.88 ms at 50,000. These separate process results vary with host load and do not establish a native-versus-Dart speedup.

Live Telegram, native packages, and real-device profiling remain unverified on this Linux host.


## v0.1.461 connected Music updates

The TDLib worker attaches the active account's Music repository. Rust handles new and edited Music messages and permanent deletions, commits the changes, and emits deltas for the selected-channel view. It layers live changes over the immutable history publication. Readers pin the combined publication and change revision, and a history pass preserves changes that arrived during its execution. The account session reset detaches the database from the client.

The [application service contract](APPLICATION_SERVICES.md#connected-music-changes) describes the wire events and downgrade behavior. The [ownership matrix](PHASE_11C_OWNERSHIP.md) identifies the aggregate views still built by Flutter.

## v0.1.460 Telegram Music repository

A production Telegram Music scan passes its account-private repository path to the Rust TDLib transport. Rust commits normalized rows and the next scan position in one SQLite transaction before emitting page events. A replacement scan keeps the previous channel publication available until both filters complete. Staged pages are replayed on resume before requesting further TDLib history. Revisions, bounded reads, and the legacy compatibility rules are defined in the [application service contract](APPLICATION_SERVICES.md#durable-music-repository).

This cutover covers Telegram Music history and its persisted channel reads. See the [current ownership matrix](PHASE_11C_OWNERSHIP.md#v01460-phase-11c3-increment) for remaining Library work.

## v0.1.459 Music scans and queue recovery

Rust executes Telegram Music history scans through the existing per-session TDLib broker. The scan selects the audio and document filters, tracks page cursors, normalizes supported audio records, and returns a bounded page as a managed frame. Flutter paces the scan by requesting each next page after it consumes the previous page. Old-generation work is discarded and cancelling a scan cancels its pending request.

Durable queue edits use an account-scoped SQLite journal. The existing selected occurrence and queue read interfaces stay in place. The application replays committed edits on open and checkpoints them into the legacy queue document using the same transaction as journal deletion. See the [application service contract](APPLICATION_SERVICES.md) and the [v0.1.459 ownership matrix](PHASE_11C_OWNERSHIP.md#v01459-phase-11c2-increment).

## v0.1.458 authorization and Video collection reads

The production Telegram isolate probes `auralis_td_auth_command` when it loads the Rust TDLib client. The Rust client observes ordered TDLib authorization updates and uses that state to validate and dispatch phone, verification code, password, email, QR, configuration and logout commands. The host reads configuration from its secure credential vault and keeps the existing UI, proxy setup and recovery flow. The C host can inspect the observed phase with `auralis_td_auth_state` and consume further events through framed polling.

For static Video poster sorts, SQLite selects the revision-checked page in collection order before joining playback activity. Progress and unwatched sorts still depend on activity before pagination. Both paths retain the existing packed collection detail and queue interfaces, schema and compatibility writes.

The [Phase 11C ownership matrix](PHASE_11C_OWNERSHIP.md) records the production paths and remaining work.

## v0.1.457 managed TDLib requests

The production Flutter TDLib worker uses `auralis_td_request`, `auralis_td_cancel_request` and `auralis_td_poll_media` when those symbols are available. Rust admits and dispatches managed requests directly to TDLib and matches binary or JSON replies to the requesting client. It enforces a monotonic deadline and invalidates replies from cancelled requests. An account-generation change cancels the old transport’s managed requests. A managed request already accepted by TDLib may still run inside TDLib.

Existing ABI 1 clients can keep using unmanaged send and poll. Flutter retains its legacy TDLib path for builds using an older core. Authorization orchestration, discovery, HTTP streaming, offline copy, and provider workflows retain existing Dart execution paths. See the [Phase 11B ownership matrix](PHASE_11B_OWNERSHIP.md).

## v0.1.456 production integration

Flutter opens the Rust application against a separate account-scoped SQLite database. Shared preferences recover from an interrupted compatibility write, and sync checkpoints preserve the pending operations and versions committed by the existing projection. The ABI retains all v0.1.455 symbols. The new operations use the existing JSON command and query functions. See [APPLICATION_SERVICES.md](APPLICATION_SERVICES.md) for generation rules, the legacy playback boundaries, worker scheduling and storage recovery.

| Verification | Linux result |
| --- | --- |
| Flutter and Dart | 889 passed and 32 skipped in the full suite with the new core. Dart analysis passed with fatal infos. The v0.1.455 core passed 20 targeted tests and skipped five tests that require the v0.1.456 commands. |
| Rust and non-Flutter host | 26 Rust tests, strict Clippy, formatting and the release build passed. The C host passed production preference recovery, generation invalidation, scoped source leases, sync previews and checkpoints, scheduler admission, concurrent queue mutations and reopen. |
| C ABI | ABI number 1 and all 68 v0.1.455 symbols were retained. C11 and C++17 header checks passed. |
| Worker and packaging | 13 Worker tests, TypeScript checking, the deployment dry run, Android source checks, 44 Android tool tests, 11 release-policy tests and Visualizer checks passed. The Worker JavaScript bundle matches v0.1.455 byte for byte. |

Independent iOS/macOS, Android and Windows clients, device playback and signed installers remain outside the Linux test matrix. The account and transfer tests use synthetic Worker and TDLib fixtures.

### Performance

Linux x64, Rust 1.88 release builds and the Python ABI driver with a local durable SQLite file. The 50,000-row fixture reported a 64-row page in 0.345 ms and an ID lookup in 0.017 ms. The durable queue move took 5.828 ms and still writes the full logical order. The v0.1.455 comparison run reported 0.341 ms, 0.021 ms and 7.569 ms respectively. These runs include marshalling and reflect local filesystem and host timing.

The 5,000-row compatibility journal import took 38.897 ms. A one-row durable checkpoint took 1.406 ms, a pull preview took 0.022 ms, and one job submit, claim and completion cycle took 0.031 ms. Warm figures use medians of 31 trials. The loopback TDLib fixture read 1 MiB in 178.52 ms on the binary path and 339.51 ms on the JSON path, with Rust scheduling enabled for both. It verified the returned byte count and sampled the byte content of every chunk. The timing excludes a live network, a hardware decoder and device rendering.
