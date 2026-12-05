# Video mode

Auralis uses Flutter and libmpv to play Telegram videos, including Auralis-managed downloads.

## Library and playback

- Video Library includes **All videos** and **History**. Channel search is in Browse, and the channel details title picker can correct metadata and show the source.
- **Save video frame** writes a PNG directly to `Download/Snapshots` on Android or `Downloads/Snapshots` on Windows. **Player settings** controls whether the capture includes rendered subtitles.
- **History** lists opened Telegram videos and shows saved resume positions. Episodes are marked watched during playback or with the check button beside the episode. Update the Auralis sync Worker to share Telegram history, resume positions, and watched markers between devices.

## Player features

| Area | Features |
| --- | --- |
| Subtitles | Embedded and external tracks, secondary tracks, Wyzie lookup, delay, and supported style and position settings |
| Skip segments | Manual ranges, AniSkip, seekbar markers, automatic skipping of saved segments, and import from recognized chapter titles |
| Gestures | Tap controls, double-tap seek, horizontal scrub, vertical volume and brightness, hold for speed, and pinch and pan |
| Player controls | Editable portrait and landscape layouts, custom command buttons, bookmarks, chapters, frame steps, and sleep timer |
| HDR | Android GPU-next option, HDR Toys profiles, tone mapping, and refresh-rate matching |
| Ambient rendering | Texture-based blurred letterbox fill with thermal throttling and a saved mode |
| Background playback | In-app mini-player, continued playback setting, and Android picture-in-picture |
| Scripting | Manual Lua and JavaScript loading, saved mpv and input configuration, and command buttons |

## Original implementation checks

The Android workflow still uses SDK-provided Ninja and a checksum-verified gperf fallback on TDLib cache misses. The TDLib build script matches the supplied CI-fix archive byte for byte.

Host checks passed for Android tooling, release policy, release notes, and the sync worker. A synthetic FFmpeg clip test verified trim duration, H.264 output, audio removal, and 480×480 crop and resize. Flutter and the Android SDK were unavailable in the delivery workspace. The added Flutter tests, full GitHub Actions APK assembly, and playback/export on an actual Android device still need to run.

For the first ARM64 device check, open a Telegram video and close it using the player Back button and the mini-player Close button. Switch to Music and reopen Video mode. Exit the app with video playing, repeat while opening a video, and check the resume position after relaunch. Capture a frame and check for the PNG in `Download/Snapshots`.
