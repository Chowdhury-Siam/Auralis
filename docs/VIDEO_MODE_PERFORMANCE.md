# Video Mode performance and stability

Baseline 0.1.429. Candidate 0.1.430.

## Source findings

| Path | Observed source behavior in the baseline | Candidate change |
| --- | --- | --- |
| Catalogue refresh | Starting a reload replaced the current results and stopped its metadata work while Telegram pages repopulated the index. | Keep the current view, edition anchors, and index live. Reconcile removals and changed posts only after a complete successful scan. Use a worker isolate to parse larger batches. |
| Anime relationships | A failed relationship lookup was marked as seen. Only locally matched releases were reliably scheduled for enrichment. | Traverse supported relationship edges through releases missing from the channel. Retry transient failures with bounded backoff and provider cooldowns. Continue to use saved relationships during an outage. |
| Collection edits | A saved name or artwork identity could block automatic alias and franchise routing. | Resolve structure from filenames, verified relationships, and explicit assignments or redirects. Resolve saved presentation independently and retain the original portable records. |
| Collection navigation | Catalogue order and per-collection edition options were recomputed on unrelated rebuilds. Single Series reparsed earlier pages when more files arrived. | Reuse revision-keyed views and append edition classifications for incremental pages. Group large collection detail snapshots on a worker isolate. |
| Artwork | Concurrent cache misses could start overlapping downloads and repeated thumbnail reads could produce new decoded-image keys. | Limit concurrent artwork loads and reuse thumbnail bytes within a bounded cache. Keep existing image decode sizes and full-size artwork previews. |
| Playback exit | A buffering decoder could still be reading the local streaming socket when the Windows exit path tried to stop it. | Interrupt reads before releasing a buffering decoder, while keeping the existing native surface and buffer teardown order. |

These are source findings. They do not establish the cause of a specific device crash. No v0.1.429 crash dump, DevTools recording, or device session was available for this pass. The frame and memory measurements below are a reproducible collection plan, not recorded results.

## Reproduce the catalogue workload

Place the same `test/video_catalogue_scale_test.dart` in each checkout. Run both on the same machine, with the same Flutter SDK and dependency lock. The fixture indexes 5,000 videos across 250 collections in 40-video pages and reports the median of three trials after warm-up. It exercises the shared synchronous index API to compare catalogue CPU cost. App-level parsing, frame timing, decoder load, and sustained memory use are measured separately.

```sh
flutter pub get --enforce-lockfile
flutter analyze --no-pub --fatal-infos
flutter test --no-pub --reporter expanded
flutter test --no-pub --reporter expanded test/video_catalogue_scale_test.dart
```

## Capture Android and Windows playback profiles

Use matching media, device settings, display refresh rates, and artwork-cache states for both builds. Compare cold and warm runs. Run the frame logger in each build with the existing `AURALIS_PROFILE_FRAMES` switch. The candidate adds `VideoCatalogue.parse` and `VideoCatalogue.rebuild` timeline events for correlating index work with frame spikes.

```sh
flutter run --profile -d ANDROID_DEVICE --dart-define=AURALIS_PROFILE_FRAMES=true
flutter run --profile -d windows --dart-define=AURALIS_PROFILE_FRAMES=true
# Run during or immediately after an Android reproduction
adb logcat -d -v threadtime -b crash
```

| Scenario | Capture |
| --- | --- |
| Load and reload the same large Telegram channel | Time to first usable grid, Flutter frame p95, over-budget frames, time until Telegram pagination ends, Dart CPU stacks |
| Scroll posters, search rapidly, and switch filters | Build and raster frame p95, UI isolate CPU, image allocation and cache behavior |
| Open a large franchise while metadata requests run | Time to first usable episode list, frame p95, pending request count, retries and cache hits |
| Repeat Library → collection → player → back at least 20 times | Process RSS, DevTools heap diff snapshots after return to idle, retained player and route instances |
| Close video while buffering and resume or replace it | Decoder and stream teardown, process RSS, crash log, successful reopening, preserved watching progress |

Flutter's Performance and Memory views show application frame timings and Dart retention. Pair them with Android Perfetto or Windows ETW/PresentMon when measuring native renderer, decoder, GPU, or display activity.

- [Flutter DevTools performance](https://docs.flutter.dev/tools/devtools/performance)
- [Flutter DevTools memory](https://docs.flutter.dev/tools/devtools/memory)
- [AniList rate limits](https://anilist.gitbook.io/anilist-apiv2-docs/docs/guide/rate-limiting)
