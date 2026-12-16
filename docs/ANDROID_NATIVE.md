# Standalone Android in Auralis 0.1.471

The Android target in [android-native](../android-native) uses Kotlin, Jetpack Compose and Material 3 Expressive. It binds the existing Rust core and TDLib through JNI without launching a Flutter engine. This target still has functional and installed-device verification gaps. The established Flutter Android, Windows and macOS release paths remain active.

| Workflow | Standalone implementation |
| --- | --- |
| Library | Account-scoped Music and Video pages, Music artist and album groups, playlist and favorite edits, and track information overrides. Video supports Single Series editions and an isolated native Mixed Media projection with revision-checked section playback. Ambiguous releases can still use the flat Video view. |
| Telegram | API credentials, phone, email, code, password and QR authorization, protected saved-session and proxy restoration, and sign-out. The target reuses the existing Android Keystore adapter and TDLib directories. A replacement native client is created for a restored session. |
| Local files and downloads | Storage Access Framework folder grants, bounded Rust indexing of document rows and descriptors, saved media browsing and removal, and complete Telegram file saves. Rust verifies the source file and publishes it using the existing offline directory and JSON formats. |
| Playback | Android media session, foreground notification, audio focus and headset disconnect handling. Video uses the pinned libmpv build with Android surface controls and falls back to Media3 if the primary decoder fails. Both players use private byte sources backed by bounded Rust-planned TDLib reads. The service advances and restores saved queue snapshots, saves scoped bookmarks and preloads the next Telegram file. |
| Lyrics and Spectrum | Local LRC and QRC import, LRCLIB and lyrics.ovh search, Rust-parsed syllable spans, explicit Google translation and a live waveform. The audio-session capture effect opens only in the foreground while audio is playing. |
| Settings and statistics | Shared Rust volume, repeat and update-check preferences and a read-only view of saved listening totals and top artists. The shared Android installer validates standalone updates against the installed package, version and signing identity. |

The source retains the production application ID, Android Keystore aliases, app-private file paths, document grants and version-code offset for the explicitly signed variant. Debug uses a separate application ID. A debug APK cannot restore existing production vault data. Both variants use the same native source. Native import does not replace a valid saved download. Existing settings, vaults, accounts and package upgrade behavior still need verification with installed release builds.

## Build and verification

The existing checksum-pinned Gradle wrapper is shared. The standalone build has no Flutter Gradle plugin. It expects SDK and Build Tools 36, NDK 28.2.13676358, CMake 3.22.1 and Java 17. Compose Material 3 is pinned to `1.5.0-alpha01` for the public, experimental Expressive theme API used by this target.

```sh
bash tool/build-tdlib-android.sh arm64-v8a
bash tool/build-rust-android.sh arm64-v8a
bash tool/build-mpv-android.sh
bash android/gradlew -p android-native testDebugUnitTest lintDebug assembleDebug assembleDebugAndroidTest
python3 tool/verify-android.py android-native/app/build/outputs/apk/debug/app-debug.apk arm64-v8a --standalone
```

The standalone GitHub workflow builds ARM64 and checks that all packaged ELF load segments and APK entries align for 16 KiB pages. A manually triggered signed build on the default branch requires the retained signing identity. Its standalone APK uses the distinct native filename accepted by the updater. The standalone workflow only uploads private installation artifacts. Public releases still follow the existing publisher and use the Flutter Android artifact. Until a compatible standalone asset is published to a public stable release, the native updater reports that no update is available.

## Post-0.1.471 source checkpoint

- Flat Video search captures the filtered Rust result set in browse order. libmpv and Media3 share the playback-speed selector.
- The foreground playback service records listening and watching activity into the existing Flutter settings format. It measures observed playback advancement, writes daily counters and recent history, and marks sampled videos watched at 85%. Settings shows daily totals and recent activity and reuses the Rust listening summary. Rust stores video resume positions per title and retains the latest bookmark for earlier cores. The statistics views remain partial.
- Settings uses existing shared preferences for startup mode, Video preloading and reduced motion. Native update downloads expose progress and cancellation before installer handoff. Captured queue navigation uses the shared Rust repeat policy. Preference backup restores support undo and preserve any subsequent changes to field values.

The source version stays at **0.1.471**. The Flutter publisher, application ID, version-code offset, Keystore aliases, and Rust C ABI remain the release contracts. The Gradle wrapper could not download its pinned distribution in the checkpoint environment. The Android tests below describe the preceding verified release. The new sampler and compatibility tests need an Android build runner.

The native sprint also adds searchable On Device and Downloads pages with revision-matched playback queues. The Android lyric panel offers MyMemory alongside Google. Build and device acceptance for these additions remain open in the [native sprint checklist](NATIVE_SPRINT.md).

## Remaining implementation

- Complete the Flutter screen and preference inventory, motion and accessibility parity, Video provider reconciliation and edit workflows, all Music and Video artwork sources, and portable account transfers.
- Verify libmpv surface transitions, codec and HDR behavior, playback queues, notification commands and seek behavior on installed devices.
- Complete translation provider and preference parity, the full visualizer, complete listening and watching statistics and history workflows, online merge-only synchronization, and Listen Together.
- Run installed ARM64 upgrade and downgrade tests, live account and provider checks, and memory, startup, scrolling, battery and playback measurements before changing the public publisher.

## Verification boundaries

The Java 17 Gradle build compiled Kotlin and Compose, passed all four Android JVM tests and built both the debug and instrumentation APKs. Android lint reported zero errors and nine warnings. The debug APK passed its signature check and both the ELF and ZIP checks for ARM64 and 16 KiB alignment, including the libmpv and Rust libraries and their JNI bridges.

Rust formatting, release Clippy, 98 Rust tests, all 84 ABI export comparisons, the C and JVM JNI host tests, 13 Worker tests, 45 Android tooling tests and 11 release-policy tests passed. The 100,000-row host checks used synthetic Music, On Device and managed-download datasets.

Flutter analysis passed. A targeted run covering the updater, handoff and Library refresh passed 30 tests with one platform skip. The full Flutter suite stopped progressing after recording 777 passes and 27 skips. The Library refresh case shown in its last update passed in the targeted run. The full Flutter result remains open.

The pinned media-kit libmpv artifact was verified by SHA-256 before packaging. The workspace has no authenticated GitHub workflow access, retained release signing identity or attached Android device. Real libmpv rendering, the on-device demux and seek instrumented test, live Telegram streaming, installed upgrades and downgrades, production vault recovery, binary HDR behavior and platform performance remain unverified.
