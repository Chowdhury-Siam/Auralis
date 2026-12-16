<div align="center">

<img src="docs/images/auralis-readme-banner.svg" alt="Auralis — a Telegram music and video player." width="900">

**Your music. Your space.**

A music and video player for **Android, Windows, and Apple Silicon Macs**, built with Flutter.<br>
Bring your Telegram channels together for music, synced lyrics, and video. Save selected Telegram media for offline playback.

<p>
  <a href="https://github.com/Chowdhury-Siam/Auralis/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/Chowdhury-Siam/Auralis?style=for-the-badge&color=BFA5F5&label=Latest"></a>
  <a href="https://github.com/Chowdhury-Siam/Auralis"><img alt="Repository size" src="https://img.shields.io/github/repo-size/Chowdhury-Siam/Auralis?style=for-the-badge&color=E8DFF5"></a>
  <a href="LICENSE"><img alt="AGPL-3.0-or-later license" src="https://img.shields.io/badge/License-AGPL--3.0--or--later-BFA5F5?style=for-the-badge"></a>
  <br>
  <a href="https://flutter.dev"><img alt="Flutter" src="https://img.shields.io/badge/Powered_by-Flutter-02569B?style=for-the-badge&logo=flutter&logoColor=white"></a>
  <a href="https://dart.dev"><img alt="Dart" src="https://img.shields.io/badge/Language-Dart-0175C2?style=for-the-badge&logo=dart&logoColor=white"></a>
  <a href="https://core.telegram.org/tdlib"><img alt="Telegram connectivity through TDLib" src="https://img.shields.io/badge/Telegram-TDLib-2AABEE?style=for-the-badge&logo=telegram&logoColor=white"></a>
</p>

[**Download Latest**](https://github.com/Chowdhury-Siam/Auralis/releases/latest) · [**Setup Guide**](#get-started) · [**Report a Bug**](https://github.com/Chowdhury-Siam/Auralis/issues) · [**Build from Source**](#development)

</div>

> [!TIP]
> **Hold Home to switch between Music and Video.** You can also choose which mode opens first in Settings.

---

## 🧭 Explore

- [Meet Auralis](#meet-auralis)
- [Features](#features)
- [Screenshots](#screenshots)
- [Get started](#get-started)
- [Library and collections](#library-and-collections)
- [Playback and lyrics](#playback-and-lyrics)
- [Video mode](#video-mode)
- [Playlist photos and motion](#playlist-photos-and-motion)
- [Stats and backups](#-stats-and-backups)
- [Settings and privacy](#settings-and-privacy)
- [Development](#development)
- [Publishing](#publishing)
- [Troubleshooting](#troubleshooting)
- [Project status](#project-status)
- [Developers](#developers)
- [License](#license)

---

<a id="meet-auralis"></a>

## ✨ Meet Auralis

**Music** combines tracks from the Telegram channels you select. **Video** browses a selected Telegram channel, and organizes its episodes and films. Each mode has its own Home, Browse, Library, sort preferences and playback controls.

The interface adapts from phone navigation to a desktop sidebar. Song artwork can tint the player, and dialogs and dropdowns share themed surfaces and compact option cards. Flutter handles the interface, **libmpv** handles playback, and **TDLib** connects to Telegram. Streaming uses the original media bytes and supports byte-range seeking.

---

<a id="features"></a>

## 💎 What You Can Do

| | Music | Video |
| --- | --- | --- |
| **Browse** | Combine audio from several channels | Select a channel and browse its video posts |
| **Organize** | Search and sort songs, browse artists and albums, build playlists | Pick a season, movie, OVA, ONA, special, or ungrouped videos |
| **Play** | Shuffle, repeat, reorder the queue, use Play next and a sleep timer | Resume episodes, preload eligible Telegram episodes, and change tracks, subtitles or speed |
| **Explore** | Follow synced lyrics, translate them, or switch to Spectrum and Visualizer | Browse title information, poster previews and watching history |
| **Keep** | Save supported media for offline playback and check listening stats | Save videos for offline playback and check watching stats |

---

<a id="screenshots"></a>

## 🖼️ A Look Inside

<p align="center">
  <img src="docs/screenshots/readme-library.png" alt="Desktop Music Library showing tracks from two Telegram channels and the playback dock" width="900">
</p>

<table>
  <tr>
    <td align="center"><strong>Now Playing</strong></td>
    <td align="center"><strong>Synced Lyrics</strong></td>
    <td align="center"><strong>Playlist</strong></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/readme-now-playing.png" alt="Mobile Now Playing with cover art and playback controls" width="260"></td>
    <td><img src="docs/screenshots/readme-lyrics.png" alt="Mobile lyrics view highlighting the words as the song plays" width="260"></td>
    <td><img src="docs/screenshots/readme-collections.png" alt="Mobile Music Library showing the Late Night Drive playlist" width="260"></td>
  </tr>
</table>

<p align="center"><sub>Captured in Auralis using demo tracks, artwork, and lyrics.</sub></p>

---

<a id="get-started"></a>

## 🚀 Get Started

Choose a package from [GitHub Releases](https://github.com/Chowdhury-Siam/Auralis/releases/latest).

| Platform | Package | Installation |
| --- | --- | --- |
| **Android 7.0+** | ARM64 release APK | Open the APK on a compatible phone. Some releases also have an x86_64 build. |
| **Windows x64** | `auralis-<version>-windows-x64-setup.exe` | Run the per-user installer. It needs the Microsoft Visual C++ 2015–2022 x64 runtime. |
| **Windows portable** | Windows x64 ZIP | Extract the complete archive and run `auralis.exe` with the bundled DLLs and data. |
| **Apple Silicon, macOS 12+** | `macos-universal.pkg` | Open the installer to install Auralis in Applications. The package contains arm64 binaries. |

1. On the welcome screen, choose **Customize setup**, or choose **Skip setup** to go to Home.
2. Open **Browse → Connect Telegram**. Enter your phone number, login code and, if requested, two-step verification password. Custom builds without bundled Telegram application credentials prompt for your own API ID and hash.
3. In Music, select one or more channels and open **Library**. In Video, select a channel in **Browse**. Saved Telegram copies are available from **Home** in either mode.
4. Pull down to refresh supported Library and Browse views after new posts arrive. Music Browse also offers **Refresh library** to scan selected channels and cache missing artwork or lyrics.

See [Android installs and signing](docs/ANDROID.md), the [Windows installer guide](docs/INSTALLER.md), and [first-run setup](docs/GUIDE.md#first-run-setup-and-appearance).

---

<a id="library-and-collections"></a>

## 🎼 Library and Collections

- **All songs, Artists, and Albums** organize music from the selected channels. Search by song, artist, or channel, and choose a sort order such as Most played.
- **Favorites and Playlists** collect tracks you want to keep. Playlist order is editable, and playlists can use a custom photo from your device.
- **Recently played** helps you return to tracks you opened. Music Home also has a Daily Mix and shortcuts to your library and listening activity.
- **Track actions** include Info, Play next, queue, favorites, playlists and offline saving. Playlist entries reference the original Telegram posts, so access to the source can still matter when playing a track that is outside your offline storage.

See [favorites, playlists, and recent music](docs/GUIDE.md#favorites-playlists-and-recent-music).

---

<a id="playback-and-lyrics"></a>

## 🎧 Playback and Lyrics

Open **Now Playing** from the mini-player. Swipe between tracks on the artwork, use the queue to reorder upcoming songs, or use repeat and the sleep timer. Android supports notification, lock-screen and headset controls. Desktop Up and Down adjust volume while the player is focused.

### 📝 Find, translate, and update lyrics

| Task | Where to go |
| --- | --- |
| Read lyrics or seek to a line | **Now Playing → Lyrics → Synced**. Use **Static** for selectable text. |
| Supply your own lyrics | Use **Import .lrc file** or **Paste lyrics** in the Lyrics options. |
| Find a better match | Open **Find lyrics online**. Hold or right-click it to search by an edited song name or artist. |
| Choose translation languages | Open **Settings → Lyrics & translation → Direction**. The searchable dialog has source and target selectors, automatic source detection, and 119 languages. |
| Choose a translator | Set a primary provider and optional fallback. Auralis supports Google Translate, MyMemory and DeepL API Free, and can copy lyrics to the DeepL website. |
| Keep a translated copy | Use **Add translation**, **Save song with lyrics**, or **Update Telegram song** for eligible posts. The Telegram update can also change the title or artist. |

Auralis checks saved and embedded lyrics before contacting online providers such as LRCLIB, Lyrics.ovh and Japanese lyrics catalogs. It reuses cached translations and preserves original text and timestamps. For mixed Japanese and English lines it can send the Japanese fragment while retaining recognized English in place. Lyrics saved in a song edited by Auralis are protected from another automatic translation. The lyric writer supports MP3, FLAC and M4A.

DeepL API Free settings hold up to **10 labeled keys** and show available account quota and device usage. Provider availability, coverage and quotas depend on the service. See [lyrics options and gestures](docs/INPUT_AND_TRANSLATIONS.md).

### 🎛️ Spectrum and Visualizer

Select **Spectrum** or **Visualizer** on the Lyrics screen. Spectrum has multiple styles, palettes and frame-rate options. Visualizer uses a curated offline collection of Butterchurn and ProjectM presets, with search, previous/next, shuffle, cycling and an expanded view. **Song-driven motion** responds to captured bass, mids and treble. Rendering adapts to load, and playback works independently of the visual panels.

Analysis uses local output audio. Android needs the permission labeled **Microphone** for its output-capture API, and Windows uses WASAPI loopback. Spectrum and Visualizer need a suitable Android System WebView or Edge WebView2 and graphics drivers. See the [visualizer guide and test notes](docs/VISUALIZERS.md) and [renderer licenses](third_party/visualizer/README.md).

---

<a id="video-mode"></a>

## 🎬 Video Mode

- **Browse, Library, and History.** Browse Telegram channels and view their episodes and films. History shows progress and watched status.
- **Seasons and editions.** Catalogue matching uses AniList for anime. Use **Change title** to refine the match and click the poster to preview it. Auralis uses matched season artwork where available and short labels for editions such as **Movie** and **Special**.
- **Resume and autoplay.** Video resumes from the last saved position, including titles marked watched after 85%. Once the current player is ready, Auralis starts preloading about ten seconds of the next queued Telegram video, using its average bitrate and a 16 MiB cap. The video cache keeps recent playback ranges and preloaded bytes across app restarts.
- **Playback controls.** Choose a speed, adjust subtitle and audio tracks, use chapters and bookmarks, set a sleep timer, and save snapshots to Downloads. Android supports picture-in-picture and configurable touch gestures. Windows offers keyboard shortcuts and player diagnostics.
- **Offline viewing.** Save a video for later playback and check its download status. Media availability depends on the source and your device storage.

See [video playback](docs/GUIDE.md#telegram-video), [video skip controls](docs/VIDEO_SKIP.md), and [the Video mode overview](docs/VIDEO_PORT.md).

---

<a id="playlist-photos-and-motion"></a>

## 🪄 Playlist Photos and Motion

Choose a device image for a Music playlist. Photos are stored on the device. Phone navigation, artwork colors, centered dialogs and card-based menus adapt to window size and the selected theme. Auralis honors the system’s motion preference. You can also reduce animations in **Settings → Appearance & startup**.

---

<a id="stats-exports-and-backups"></a>

## 💾 Stats and Backups

| Feature | Where to find it |
| --- | --- |
| **Listening stats** | Music Home or **Settings → Storage & backup**. Review listening time, play counts, and track and artist rankings. |
| **Watching stats** | Video Home or **Settings → Storage & backup**. Review watch time and activity. |
| **Backup & Restore** | **Settings → Storage & backup**. Select sections to export, inspect a restore preview, or recover the previous snapshot. |

A password-protected backup can include your Telegram connection. See the [backup and recovery guide](docs/GUIDE.md#listening-stats-export-and-backups).

---

<a id="settings-and-privacy"></a>

## ⚙️ Settings and Privacy

Search **Settings** from either interface. Music and Video have separate playback and library preferences. **Storage & backup** includes both caches, activity, and backups. **Accounts & sync** contains Telegram and cloud sync. Find installed-version information and release notes under **About & updates**. During video playback, open **More → Video settings** for live diagnostics.

Telegram credentials and the database key use Android Keystore or Windows DPAPI. Online lyric lookup sends the song metadata needed for the query, and translation sends the lyric text needed by the selected provider. Catalogue lookup uses the cleaned title. Review the [storage and architecture guide](docs/GUIDE.md#storage-and-architecture) and [Telegram build setup](docs/TELEGRAM_BUILD.md) for details.

---

<a id="development"></a>

## 🛠️ Development

Use the Flutter **3.47.1** and Dart **3.13.1** versions pinned in CI. Release packages also require the pinned Rust toolchain. See [shared Rust core](docs/RUST_CORE.md) for platform build commands and compatibility checks, and the [application service contract](docs/APPLICATION_SERVICES.md) for the production integration and C host.

```bash
git clone https://github.com/Chowdhury-Siam/Auralis.git
cd Auralis
flutter pub get --enforce-lockfile
flutter analyze --no-pub --fatal-infos
flutter test --no-pub --reporter expanded
node tool/verify-visualizer.mjs
node --test tool/release-policy.test.cjs
python3 tool/release-notes.py
python3 tool/verify-android.py --source-only
```

| Target | Requirements | Guide |
| --- | --- | --- |
| **Windows x64** | Visual Studio C++ desktop tools, Windows SDK, CMake, PowerShell and TDLib | [Dependencies and build](docs/GUIDE.md#dependencies-and-build) |
| **Android** | Java 17, Android SDK 36, build tools 36.0.0, NDK 28.2.13676358 and ABI-matched TDLib | [Local Android build](docs/ANDROID.md#local-build-on-linux) |
| **macOS arm64** | Apple Silicon, Xcode, CocoaPods, CMake and Node.js 24 | [macOS installer build](#macos-installer-build) |

### macOS installer build

Run on an Apple Silicon Mac with the Xcode command-line tools selected.

```bash
flutter config --enable-macos-arm64-only
flutter pub get --enforce-lockfile
npm --prefix cloud/worker ci
npm --prefix cloud/worker run bundle:app
bash tool/build-tdlib-macos.sh
(cd native/core && MACOSX_DEPLOYMENT_TARGET=12.0 cargo rustc --locked --release --lib -- -C link-arg=-Wl,-install_name,@rpath/libauralis_core.dylib)
flutter build macos --release --no-pub
bash tool/package-macos.sh
```

The installer and SHA-256 checksum are written to `dist/macos/`. The build uses ad hoc application signing by default and produces an unsigned installer. For Developer ID distribution with an unlocked signing Keychain, set `MACOS_APPLICATION_IDENTITY`, `MACOS_INSTALLER_IDENTITY`, and `MACOS_NOTARY_PROFILE` when running the packaging script.

---

<a id="publishing"></a>

## 📦 Publishing

Android, Windows, and macOS build independently in GitHub Actions. The stable publisher verifies Android and Windows artifacts from the same trusted `main` commit. It can add an optional Android ABI or the Apple Silicon package when a matching build is available.

For app changes, bump the version, match it in `cloud/worker/wrangler.toml`, update [CHANGELOG.md](CHANGELOG.md), and regenerate the bundled notes with `python3 tool/release-notes.py --write`. Use the same retained Android signing identity for upgrades and configure the [Telegram build secrets](docs/TELEGRAM_BUILD.md) for distributable builds. See the [release pipeline](docs/RELEASE_PIPELINE.md) and [updater guide](docs/UPDATES.md).

---

<a id="troubleshooting"></a>

## 🩺 Troubleshooting

| Problem | What to check |
| --- | --- |
| Empty Telegram Library | Check Telegram sign-in, channel access and selection. Pull down to refresh or retry from Browse. |
| Missing lyrics or the wrong match | Check the song title and artist, try the lyrics fallback, or import an .lrc file. |
| Translation stalls | Check the selected language pair, provider availability, and DeepL key and quota if applicable. |
| Spectrum or Visualizer stays blank | Check that a song is playing, that output capture is available, and that the platform WebView is up to date. |
| A video is grouped under the wrong edition | Use **Change title** in Video Library and choose the matching catalogue entry. |
| APK update fails | Check that the APK matches your device architecture and the signed app you already have installed. |
| Windows portable app fails to launch | Extract the whole ZIP and check the Visual C++ x64 runtime. |

Report a problem with the app version, platform and reproduction steps. Remove login codes, API secrets and private Telegram details from attachments. [GitHub Issues](https://github.com/Chowdhury-Siam/Auralis/issues)

---

<a id="project-status"></a>

## 🚧 Project Status

Auralis is under active development. See the [changelog](CHANGELOG.md) for version history and [verification notes](docs/VERIFICATION.md) for test coverage and device checks. The app focuses on Telegram music and video, including offline copies managed by Auralis.

---

<a id="developers"></a>

## 👩‍💻 Developers

| Path | Responsibility |
| --- | --- |
| `lib/app.dart`, `lib/app_popups.dart` | Navigation, settings, Music Library, and shared dialogs and menus |
| `lib/player.dart`, `lib/lyrics*.dart` | Audio playback, queue, lyrics, and translation |
| `lib/telegram/` | TDLib transport, library indexing, streaming, and metadata |
| `lib/telegram_video_view.dart`, `lib/video_playback*.dart` | Video Library, playback, and controls |
| `lib/music_visualizer*.dart`, `assets/visualizer/` | Output capture, Spectrum, and the visualizer |
| `test/`, `tool/`, `.github/workflows/` | Tests, build tools, and release automation |

---

<a id="license"></a>

## 📜 License

Original Auralis code and procedural artwork are licensed under **AGPL-3.0-or-later**. Third-party libraries retain their own licenses. See [LICENSE](LICENSE), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), and the [upstream audit](docs/UPSTREAM_AUDIT.md).

<p align="center"><sub>Your music. Your space.</sub></p>
