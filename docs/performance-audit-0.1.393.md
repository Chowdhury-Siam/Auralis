# Auralis 0.1.393 performance audit

## Measured changes

The baseline was Auralis 0.1.392. The measurements compare identical workloads on the same Linux x64 host.

| Workload | 0.1.392 | 0.1.393 | How it was checked |
| --- | ---: | ---: | --- |
| Sync capture with 2,000 favorites, 2,000 playlist entries and 2,000 music positions | 63.85 ms | 4.07 ms | Dart AOT executable, seven trials, identical record fingerprints |
| Changing searches in a warm 10,000-track library | 1.079 ms/query | 0.798 ms/query | Dart AOT executable, nine trials, identical result checksum |
| Typing increasingly specific searches in that library | 1.583 ms/query | 0.602 ms/query | Dart AOT executable, nine trials, identical result checksum |
| Spectrum processing with a 1,024-sample feed | 44.31 µs/feed | 38.86 µs/feed | Node 24, nine trials, identical frequency bins |

Each value is the median of the trial means. The Spectrum test measures signal processing. The graphics workload and the live audio capture are outside that measurement.

## Playback and rendering

Position updates reach the seek bar and the active syllable. The lyrics viewport updates on line changes and changes to its waiting indicator. Hidden lyrics retain their reading position. The interpolator stops scheduling frames once it reaches the end of its existing interpolation window.

Cover arrivals update the matching artwork and the Now Playing backdrop. Library and Settings no longer receive cover-only refreshes. Android artwork processing hashes large images off the UI isolate and skips queue scans on Telegram artwork events.

Seek state has its own notification for the visualizer and syllable timing. The existing transitions, lyric blur, artwork, and visualizer presets remain available.

## Background work and library

Online sync reuses unchanged records and fingerprints while owning a detached copy of changed data. Extending a Library search filters its already matching rows when a sorted library is available. Clearing the search or changing the library order retains the existing results and sorting rules.

Regression coverage includes streaming byte ranges, preload handoffs, downloads, cache cleanup, library pagination, Telegram artwork updates, sync merges, and Android media controls. Audio and video decoding, download priority, and rendering quality settings are unchanged.

## Verification limits

This environment did not have an Android device or emulator, a Windows runner, or a usable desktop graphics session. Flutter widget tests checked update boundaries and rendering behavior. The CPU benchmarks ran in Dart AOT and Node. Native Flutter frame timing, GPU utilization, memory, and battery use during concurrent playback, downloads, and sync remain unverified on Android and Windows.

## Reproduce the benchmarks

Use the 0.1.393 benchmark scripts with each version's package configuration. Build each Dart program with `dart compile exe` and run the executables on the same idle host.

- `tool/benchmark_sync_capture.dart`
- `tool/benchmark_library_search.dart` with the executable argument `--cache-only`
- `node tool/benchmark_visualizer_feed.mjs /path/to/0.1.392/assets/visualizer/bridge.js` from 0.1.393
