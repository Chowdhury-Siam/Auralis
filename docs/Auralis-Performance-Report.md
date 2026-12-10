# Auralis performance report

**Source baseline** Auralis 0.1.324, build 325  
**Deliverable** Optimized Android and Windows source with regression coverage and opt-in profiling

This pass targeted repeated work found in the shared Flutter UI, Telegram Library, catalogue and artwork handling, lyrics, startup, video controls, and both native visualizer capture paths. The results below cover isolated workloads. Native frame pacing, startup, and playback stability still require profile or release runs on the target devices.

## Findings and changes

| Area | Root cause found in the supplied source | Change |
| --- | --- | --- |
| Music Library and search | All songs normalized every title, artist, and channel and sorted the result each time its view rebuilt. Text selection changes also notified the shell. Playlist previews rebuilt an ID table for the same library. | Reuse the ordered and filtered results by track revision and sort, including play-count changes in Most played. Normalize each track's search text once when needed. Debounce typing by 100 ms for libraries with at least 1,500 tracks. Playlist previews use the existing ID index. |
| Music Library refresh | An overlapping refresh for the same channel selection restarted the scan. Empty or duplicate pages notified the shell. | Coalesce same-selection refreshes in flight and publish track changes only when a page adds tracks. A new manual refresh still scans after the previous request completes. Selection changes and sign-out still invalidate old responses. |
| Video Library | Rebuilds repeatedly filtered the complete sorted episode list by season or edition. Visible rows separately resolved their episode presentation for the title and artwork. | Reuse the edition queue while its sort, grouping, and selection match. Resolve each row's presentation once. |
| Video controls | Position and buffer notifications recreated static chapter, bookmark, and skip markers. Hidden playback could still update the timeline. | Give live timeline updates a stable marker widget and gate hidden timeline notifications. The slider and time labels continue to read current playback state. Watch accounting, resume, cached preloading, and the 85% watched threshold stay on their existing paths. |
| Synchronized lyrics | Height-only viewport changes remeasured all lines. Each line allocated a text layout object, including repeated chorus lines. | Keep wrap calculations across height-only changes, recenter the active line, reuse the text layout object, and measure identical text once per wrap calculation. |
| Translation | Fingerprinting long lyrics and decoding large cached translations ran synchronously on the UI isolate. | Use a worker isolate for long-source fingerprints and the existing background JSON decoder for large cache entries. Preserve cache keys, all provider routes, language detection, batching, alignment, and cancellation checks. |
| Listening Stats | A fixed stats snapshot was fully ranked again during layout and UI updates. | Reuse the time sort and visible ranking rows until a new snapshot is taken. |
| Catalogue and artwork | Each sort comparison normalized the query and rescored titles. Each artwork arrival could trigger another full cache-directory scan. A disk hit checked existence and size separately. | Score each deduplicated result once per ranking and reuse a confident AniList ranking. Use one stat on a disk hit and serialize eviction with a coalesced follow-up. Reuse the placeholder painter's stroke across record grooves. |
| Startup | Independent package information, translation data, offline media index, and audio-session setup were awaited serially. | Start them together after settings load and join them before assembling the player and app. |
| Spectrum and Visualizer | The bridge ran general resampling and gain logic for already normalized 44.1 kHz unsigned PCM. It made a separate pass for the mean, and the first FFT stage operated on a buffer with known zero imaginary input. Changing read cadence reopened capture. | Add an exact unsigned PCM fast path, combine mean collection with conversion, and fuse the first FFT stage with bit-reversal setup. Reschedule reads while the effect remains active. |
| Android native capture | The native visualizer allocated a waveform byte array for every read. | Reuse the byte buffer across serialized effect reads. |
| Windows native capture | Publishing a WASAPI ring snapshot copied samples individually while holding the capture mutex. | Publish the chronological contents in up to two contiguous copies. Preserve sample format, precision, and the recording thread. |

The source audit also covered the shell and navigation, Home and Browse, Now Playing, popup and settings paths, Watching Stats, media caches and downloads, TDLib transport and sync, and native playback lifecycle. The supplied release already scopes high-frequency playback progress to smaller UI listeners, uses lazy lists, coalesces Telegram requests, and preserves certain video preload buffers across episode changes. Those paths remain in place. This pass preserves the supplied Material 3 Expressive interface, visual effects, artwork sizes, visualizer presets, and frame-rate choices. The supplied archive provides Telegram Library browsing and direct local video opening. Its earlier performance notes document the retirement of the separate On Device Library source.

## Before and after measurements

Same Linux host and fixed synthetic inputs. Results are median per operation across nine alternating trials. The slowest column is the largest **trial mean**.

| Workload | Before median | After median | Before slowest | After slowest |
| --- | ---: | ---: | ---: | ---: |
| Spectrum feed and FFT, 1,024 samples at 44.1 kHz, Node/V8 | 56.21 µs | 51.16 µs | 60.73 µs | 55.48 µs |
| 10,000-track title order, warm result and unchanged query, Dart AOT | 13.19 ms | <0.001 ms | 13.60 ms | <0.001 ms |
| 10,000-track title order, warm cache and changing queries, Dart AOT | 7.47 ms | 1.04 ms | 10.11 ms | 1.18 ms |

The Spectrum harness ran both actual bridge files and compared all 512 output bins for its deterministic fixture. The library harness compared the original filter-then-sort equivalent against the production cache and verified identical track order. It excludes cold indexing, row construction, device rendering, and input debounce. The Spectrum benchmark excludes WebView composition, platform messaging, and native audio capture. Both benchmark commands and fixtures are in the source ZIP under `tool/`.

## Verification

- Passed the offline visualizer suite on the original and updated bridge. It covers Butterchurn audio response, float and byte inputs, volume compensation, preset behavior, silence, sizing, adaptation, and pacing.
- Passed 41 Android tooling tests and 9 release-policy tests. These exercise repository tooling and policy, without producing an APK.
- Verified the exact Windows ring copy fragment against the original loop at all 1,024 possible ring offsets in a portable C++ check.
- Analyzed the new Dart library cache and frame logger with the pinned SDK. Changed Dart files passed formatter parsing, and the source patch passed whitespace checks.
- Added or extended Flutter regression coverage for sorted search reuse and invalidation, overlapping Library refreshes, visualizer cadence changes, timeline marker reuse, lyrics resizing, large cached translations, and catalogue rank ties.
- Flutter 3.47.1 and Dart 3.13.1 were available. Whole-project Flutter analysis and the Flutter unit and widget suite stopped during dependency resolution because the cache lacked the required Pub packages and the executor could not retrieve them. The Flutter regression tests still need to run with a populated package cache. Android and Windows native builds and device smoke tests remain pending.

## Device profiling and release validation

The `AURALIS_PROFILE_FRAMES` build flag enables startup and frame logs. Standard builds leave the logger off. Use the same profiler on the original archive and this candidate. For a baseline with the original behavior, copy `lib/frame_profile.dart` and its import and initialization call near the top of `lib/main.dart`.

```sh
flutter run --profile -d ANDROID_DEVICE --dart-define=AURALIS_PROFILE_FRAMES=true
flutter run --release -d windows --dart-define=AURALIS_PROFILE_FRAMES=true
```

The logger reports Dart bootstrap to first Flutter frame, display refresh rate, process RSS, and mean, p95, and maximum Flutter build, raster, and total span for each window of 120 rendered frames. It counts pipeline and span over-budget frames using the display cadence. Android Perfetto and Windows ETW with PresentMon can measure actual presentation drops and native WebView or decoder work.

| Device scenario | Measurements to collect |
| --- | --- |
| Mid-range Android at 60 Hz and a device at 90 or 120 Hz | Cold and warm startup, rapid Home/Browse/Library/Settings navigation, scrolling and typing through thousands of tracks and episodes, Lyrics blur and translation, both visualizers, foreground and background playback, and sustained CPU, GPU, RSS, battery, and thermals |
| Windows at standard and high DPI with a high-refresh monitor | Startup, navigation, list and grid scrolling, window resizing and monitor changes, both visualizers, keyboard and mouse transport controls, CPU/GPU/RSS, and presentation cadence |
| Both with the same local and Telegram media | Track and episode switching, offline and cached versus cold opens, resume and seek, 85% watched behavior, manual refresh, downloads, sync, and audible interruptions during long playback |

Start with the existing Android and Windows CI build and test workflows. Compare both revisions with the same cache state, files, brightness, output hardware, decoder, display mode, visualizer settings, and network. If mobile jank remains, capture Flutter, WebView, and decoder traces together before changing visual quality or capture cadence. Device-level FPS, actual dropped frames, CPU/GPU, memory, startup, navigation and switching latency, battery impact, and thermal behavior remain unverified.
