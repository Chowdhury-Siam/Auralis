<div align="center">

<img src="docs/images/auralis-readme-banner.svg" alt="Auralis — a Telegram music and video player for Android and Windows." width="900">

**Your music. Your space.**

A music and video player for **Android and Windows**, built with Flutter.<br>
Browse your Telegram media, build playlists with custom photos, follow lyrics, or watch Telegram and local video files.

<p>
  <a href="https://github.com/Siam19395/Auralis/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/Siam19395/Auralis?style=for-the-badge&color=BFA5F5&label=Latest"></a>
  <a href="https://github.com/Siam19395/Auralis"><img alt="Repository size" src="https://img.shields.io/github/repo-size/Siam19395/Auralis?style=for-the-badge&color=E8DFF5"></a>
  <a href="LICENSE"><img alt="AGPL-3.0-or-later license" src="https://img.shields.io/badge/License-AGPL--3.0--or--later-BFA5F5?style=for-the-badge"></a>
  <br>
  <a href="https://flutter.dev"><img alt="Flutter" src="https://img.shields.io/badge/Powered_by-Flutter-02569B?style=for-the-badge&logo=flutter&logoColor=white"></a>
  <a href="https://dart.dev"><img alt="Dart" src="https://img.shields.io/badge/Language-Dart-0175C2?style=for-the-badge&logo=dart&logoColor=white"></a>
  <a href="https://core.telegram.org/tdlib"><img alt="Telegram connectivity through TDLib" src="https://img.shields.io/badge/Telegram-TDLib-2AABEE?style=for-the-badge&logo=telegram&logoColor=white"></a>
</p>

[**Download Latest**](https://github.com/Siam19395/Auralis/releases/latest) · [**Setup Guide**](#get-started) · [**Report a Bug**](https://github.com/Siam19395/Auralis/issues) · [**Build from Source**](#development)

</div>

> [!TIP]
> **Use your own Telegram account.** Select accessible channels in Music, or choose a channel in Video Browse. Music and Video keep separate collections and settings. Local video files are supported; local music importing is not included.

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
- [Stats, exports, and backups](#stats-exports-and-backups)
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

Auralis has two interfaces: **Music** combines audio from selected Telegram channels; **Video** browses Telegram video posts and opens local video files. Hold **Home** to switch modes, or choose the startup interface in Settings.

The charcoal and violet interface adapts from phone navigation to a desktop sidebar. Music and Video share swipeable Library collections and consistent content panels. Artwork, lyrics, and playback controls remain specific to each mode.

Music and Video keep independent Library sort choices, including in Settings.
Changing one mode's order does not change the other. Video sorting is saved with
its device-local settings; Music sorting keeps its existing backup and sync behavior.

The current source version is **0.1.347+348**. Recent releases since 0.1.229 include:

- **Video Library editions:** the former **All videos** collection is now called **Library**. Choose a season, movie, OVA, ONA, or special (labelled **Special**) from the edition selector, see that edition's poster and catalogue details, and click or tap the poster for a larger, uncropped preview.
- **Smoother episode playback:** about 10 seconds of the next Telegram episode preloads once playback reaches 80%, and the redesigned player keeps its controls hidden until the first tap when a video opens or autoplays.
- **Watching stats:** Video mode has its own Watching stats dashboard for watch time, plays, and videos marked watched, and watch time and video play counts sync across devices signed in to the same Auralis account — matching the Music Listening stats.
- **Lyrics translation:** pick the source and target languages in a centered, searchable dialog with 119 language options. Translations already embedded in a song or held in the cache are reused, only lines that still need translating are sent to a provider, and English phrases inside Japanese lyrics stay in English while the Japanese text is translated at its original timestamp.
- **Lyrics editing:** look up missing lyrics in more Japanese catalogs, and optionally update a song's title and artist when updating a Telegram song with lyrics.
- **Visualizer:** bright flashes are reduced across all Visualizer presets and Spectrum styles while preserving darker detail.
- **Polish and performance:** Music and Video share unified, centered dialogs and consistent option cards; Music Library uses compact playlist rows and individual song cards; and repeated sort, search, and refresh work is reused across both modes.

Separate Music and Video cache controls remain under **Settings → Cache management**. Video Library sorts season and episode numbers numerically. Videos are marked watched at 85%, and resume from the last saved position.
See [gesture and translation details](docs/INPUT_AND_TRANSLATIONS.md), the
[performance audit, verification and profiling limits](docs/PERFORMANCE.md), and
[CHANGELOG.md](CHANGELOG.md) for the full release history.

Playback uses **libmpv**, and Telegram connectivity uses **TDLib**. Auralis streams the original file bytes without re-encoding; the source file and your audio device determine the resulting quality.

---

<a id="features"></a>

## 💎 Your Music, in One Place

### 🎵 One Library from Your Channels

Select multiple Telegram channels, search by title, artist, or channel, and sort by post date, title, artist, or duration. Older audio posts load automatically, with progress and partial errors shown as the library grows.

### 💜 Favorites & Playlists

Keep favorites, create ordered playlists, and return to recently played music. Music collections save locally and can be included in a backup; custom playlist photos stay on the device.

### 🎧 A Queue That Follows You

Add and reorder tracks, use Play next, shuffle upcoming songs, and repeat the queue or a single track. Seek or set a sleep timer. Android uses device volume buttons; desktop Up/Down keys adjust volume with an on-screen percentage. Shuffle toggles a visible selected state and restores upcoming order when switched off.

### 📝 Lyrics with the Music

Follow line-synced lyrics with the highlighted line sharp and all other lines softly blurred. Line advances retain a brief motion-blur transition; reduced motion skips that animation. Click a line to seek, or switch to Static for clear selectable lyrics. Lyrics load automatically when playback starts, preferring saved or embedded words before the configured online sources. Translation auto-detects the source language by default, or you can choose the source and target languages yourself in a searchable dialog with 119 language options; the translation appears alongside the original words, preserving timestamps. Provider order is configurable in Settings. Translations already embedded in the song or saved in the cache are reused, and only lines that still need translating are sent to the provider. You can also import an `.lrc` file or paste lyrics.

On Android and Windows, the screen stays awake while Music Lyrics is visible and the app is focused, even when paused or reading Static lyrics. Normal screen timeout resumes when you leave Lyrics, cover the page, minimize the app or switch away; video playback keeps its independent screen-awake ownership.

### Spectrum and animated visualizers

On Android and Windows, open Lyrics and select **Lyrics / Spectrum / Visualizer**. Lyrics remains the default, and switching panels preserves its reading state, artwork, search and translation features. Spectrum offers line, bars and radial styles, three palettes and 20/30/60 FPS limits. The Butterchurn/MilkDrop-style visualizer includes a curated offline preset collection with visible beat response, searchable selection, previous/next/random controls and automatic cycling. Expand hides the header/artwork while keeping playback controls; it is an in-app panel, not OS fullscreen.

Selecting **Spectrum** or **Visualizer** starts it automatically during active playback; there is no extra Enable button. Opening Lyrics alone does not start output analysis. Spectrum renders at full display pixel density. Animated visuals use native-DPI buffers within a desktop 4096-edge/approximately 8.4-megapixel ceiling or a phone 2048-edge/approximately 2.1-megapixel ceiling. On phones, animated resolution adapts between 75–100% of that bounded size under frame pressure and recovers when possible; Spectrum labels stay full-resolution, and all presets and frame-limit choices remain available.

Engines and preset data initialize only when needed. Cached FFT tables, renderer reuse, frozen hidden Lyrics and backpressure reduce repeated work; Android waveform reads stay below 30 Hz even with 60 FPS animation. Spectrum follows real transients with fast attack and slower release. Android capture preserves output loudness rather than automatically normalizing it. Animated preset bass/mid/treble values combine measured loudness with spectral attacks, including hits in compressed music whose overall level barely changes. The waveform is not amplified or clipped.

**Song-driven motion** is on by default. Bass hits add a stronger pulse to the visualizer, while midrange and treble attacks add faster rotation and waveform accents. Quiet passages stay visible and the visualizer fades during silence. With preset cycling enabled, sustained changes in the music bring in the next preset on a nearby detected beat when one occurs. Turn Song-driven motion off to use the original preset effects and timed cycling.

Output analysis stays on the device: it never opens a microphone, records/uploads audio, or gives media URLs or account credentials to the renderer. Because analysis observes the output mix, other apps sharing that output can appear too. Android still requires the permission labeled “microphone” for its output Visualizer effect; declining it leaves Lyrics and playback usable, and Retry requests another attempt only when chosen. Windows observes the default render endpoint through WASAPI loopback; non-default output routing may not be reflected.

On Windows, bringing another app in front no longer stops Spectrum or Visualizer; minimizing that front app does not restart capture. Minimizing/hiding Auralis itself still stops analysis and rendering. Android still stops on focus loss/backgrounding. Both platforms stop for pause, buffering, covered/hidden in-app routes or dialogs, disposal and reduced motion. Bright flashes are reduced across all presets and Spectrum styles, but animated presets may still flash: use Lyrics if sensitive. Rendering requires an up-to-date Android System WebView or Microsoft Edge WebView2 and a compatible GPU. Restricted Android devices may not support output visualization. Preferences are device-local and excluded from Music backup and Worker Sync. Bundled renderer licenses and exact upstream sources are documented in `third_party/visualizer/README.md`.

Playback-position updates now refresh the seek bars, Lyrics and live stats locally instead of rebuilding the whole library/player shell. Windows mini-player expansion/collapse keeps its spring, blur and page state without synchronously capturing and blurring page bitmaps. Artwork, hover/swipe effects and all controls remain. See [performance changes and verification limits](docs/PERFORMANCE.md).

Hold or right-click **Find lyrics online** to open **Search lyrics by**.
Edit the prefilled **Song name** or **Artist**, then use that field's search
button or the keyboard Search action. These edits only change the search, not
the track's metadata; existing lyrics stay in place until you choose a match.

Google Translate, MyMemory, DeepL API Free and the DeepL browser shortcut support automatic
source-language detection for English translation. Actual language coverage,
availability and free-service limits depend on the provider.

### 🖼️ Artwork Where It Belongs

See Telegram covers, channel avatars, and supported embedded MP3, FLAC, and M4A artwork. Library Refresh saves available artwork and lyrics and reports their separate totals. Saved covers are kept automatically; damaged images are treated as missing and retried. The current cover and the next ten saved queue covers decode before use, including repeat wraparound. Tracks without an available image use original procedural artwork.

### 📊 Listening Stats

View listening time and play counts by period in a responsive dashboard, with clearer overview cards, timeline highlights, listening habits, and all-time Tracks and Artists rankings. Use Backup & Restore in Settings to save a restorable copy.

### 💾 Backup & Restore

Back up stats, collections, selected channels, and preferences. Preview a restore before replacing saved data, with a local recovery copy kept for the previous state.

### Everyday details

- Responsive layouts, gentle vertical scroll elasticity and spring feedback on suitable buttons/cards. The system's reduced-motion/remove-animations preference disables these effects; seeking, sliders, horizontal paging and reordering retain precise behavior.
- Android background playback with notification, lock-screen, and headset controls.
- Android audio interruption handling and pause on headphone removal.
- Desktop Up/Down volume keys, temporary volume feedback, and focused media-key controls.
- Windows update checks, checksum-verified downloads, and confirmed install/restart.
- Encrypted credential storage using Windows DPAPI or Android Keystore.

---

<a id="screenshots"></a>

## 🖼️ A Look Inside

<p align="center">
  <img src="docs/screenshots/adaptive-1280.png" alt="Desktop Library with collections, Now Playing, and playback controls" width="900">
</p>

<table>
  <tr>
    <td align="center"><strong>Now Playing</strong></td>
    <td align="center"><strong>Lyrics</strong></td>
    <td align="center"><strong>Collections</strong></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/now-playing-390.png" alt="Compact Now Playing layout" width="260"></td>
    <td><img src="docs/screenshots/lyrics-360.png" alt="Compact immersive lyrics view" width="260"></td>
    <td><img src="docs/screenshots/collections-360.png" alt="Compact collections view" width="260"></td>
  </tr>
</table>

<p align="center"><sub>Automated Flutter reference frames with synthetic tracks and original fixture artwork, not live account captures. Some frames predate the current playlist and Library header styling.</sub></p>

---

<a id="get-started"></a>

## 🚀 Get Started

### Download and install

Choose a matching asset from [the latest GitHub release](https://github.com/Siam19395/Auralis/releases/latest). If an Android asset is not attached yet, check the successful **Android APK build** run's artifacts.

| Platform | Package | Installation |
| --- | --- | --- |
| **Android 7.0+** | ARM64 APK | Open the APK to install on a compatible phone. x86_64 builds are also available for compatible devices or emulators; no 32-bit APK is provided. |
| **Windows x64** | `auralis-<version>-windows-x64-setup.exe` | Run the custom per-user installer; choose an install location and optional desktop shortcut. The Microsoft Visual C++ 2015–2022 x64 runtime is required. |
| **Windows portable** | Windows x64 release ZIP | Extract the complete package and launch `auralis.exe`; keep its DLLs and data folders together. |

Now Playing artwork supports left/right swipes and mouse-wheel track changes. Timed lyric intros and instrumental gaps use blurred text with a gentle music animation.

The Windows installer uses the Yutaka-style dark setup layout with Auralis branding, progress and automatic app opening/installer closing after one Install click. See the [installer guide](docs/INSTALLER.md) for build and verification details.

Android APKs now always use optimized release mode. Run **Set up Android signing** once to generate and retain a signing identity automatically; later builds reuse it. APKs labelled **development-release** use a temporary development signature. See [signing and upgrades](docs/ANDROID.md#signing-and-upgrades).

### First launch

A fresh install opens with **Worker Sync**. Sign in or create an account with your Worker URL, or connect later in **Settings → Data & sync → Account & sync**. Choose **Customize setup** for Telegram, backup restore, Android permissions, lyrics and interactive appearance previews, or **Skip setup** to go straight to Home. You can reopen setup under **Settings → About → Set up Auralis**.

| Welcome | Navigation | Translation menu |
| --- | --- | --- |
| ![Auralis setup welcome](docs/screenshots/setup-welcome-390.png) | ![Navigation choices](docs/screenshots/setup-navigation-390.png) | ![Compact translation menu](docs/screenshots/translation-menu-390.png) |


1. Open **Browse** and choose **Connect Telegram**. Release builds configured with the application's Telegram credentials do not ask for an API ID or API hash.
2. Choose your country/calling code and enter your phone number, or paste a full international number beginning with `+`. Enter the Telegram login code and two-step password if requested. The code page shows the destination number; use **Change number** to correct it and request a replacement code.
3. Select one or more channels in **Browse**, then open **Library** to play their music together.
4. Wait for the selected channels' audio posts to load, then choose a track to play.

Choose **Music** or **Video** as your default interface in setup or **Settings → General → Open on startup**. Hold **Home** for about a second to switch interfaces. Pick a Telegram channel in **Video → Browse**, then view its video posts in **Library**. See the [video playback guide](docs/GUIDE.md#telegram-video).

Maintainers must set the two [Telegram build secrets](docs/TELEGRAM_BUILD.md) before building releases. Local/PR builds without application credentials retain manual API setup using an application registered at [my.telegram.org](https://my.telegram.org).

Use **Refresh library** in Browse to discover more accessible channels, scan selected channels for new music, or retry partial failures. Refresh caches only missing artwork or lyrics and reuses valid saved items, including after restart. Auralis respects your account's existing channel access; it does not join channels automatically.

---

<a id="library-and-collections"></a>

## 🎼 Library and Collections

| View | What it holds |
| --- | --- |
| **All songs** | Audio from the currently selected Telegram channels |
| **Artists** | Tracks grouped by artist from the selected channels |
| **Favorites** | Tracks you have marked with the heart action |
| **Playlists** | Named, ordered collections you can create, rename, and delete |
| **Recently played** | The last 100 unique successfully opened tracks; Music has no Clear history button |

Swipe between Library collections, tap a page indicator, or use the collection dropdown. Sort sits in the header; Browse owns channel counts and refresh. Music Home shows Daily Mix, recent songs and listening stats. Open Browse to search/select channels in the channel card grid; pull down to refresh it. On phones, open Settings from Library.

Each song is shown as its own compact card with only its three-dot actions menu: use **Options** for favorite, queue, Play next and playlist actions, or **Info** for duration and file details. Playlists use compact rows with smaller covers and inline actions. The standalone row durations/queue shortcuts are removed. Sorting leaves saved playlist order unchanged; deleting a playlist does not delete Telegram media.

Saved collections hold channel/message references. To play those tracks later, sign into the appropriate account, select the source channels, and load their messages. Optional private multi-device sync shares these collection references; the playback queue remains session-only.

See the [collection guide](docs/GUIDE.md#favorites-playlists-and-recent-music) for limits and unavailable-track behavior.

---

<a id="playback-and-lyrics"></a>

## 🎧 Playback and Lyrics

Open **Now Playing** from the floating player’s artwork/title, or swipe the mini-player upward. The player shows an Up Next preview where space allows.

| Control | Behavior |
| --- | --- |
| **Repeat** | Cycles Off → Queue → One track |
| **Play next** | Inserts after the current queue entry without interrupting it |
| **Sleep timer** | Pauses after 15, 30, 45, 60, or 90 minutes, or at the end of the track |
| **Wave seek bar** | Seeks through the song; its wave is decorative, not an audio waveform |
| **Lyrics** | Opens synced or static text while keeping playback controls available |

The bottom player floats above the page, showing content through its margins and behind sideways movement. Releasing a drag springs it back while music continues. Desktop layouts include the song artwork. Repeat and sleep controls are on Now Playing; Android volume uses hardware buttons and desktop volume uses Up/Down keys.

Embedded lyrics load when supported tags are available. Use **Lyrics options** to retry reading the music file, import `.lrc`, or paste text. If saved or embedded lyrics are missing, automatic lookup uses the source order in **Settings → Lyrics & artwork → Lyrics & translation**. The default lookup tries LRCLIB, then lyrics.ovh, then Japanese catalogs through LiriQo when fallback is enabled. You can also select Japanese catalogs as the first source or as the fallback. **Find lyrics** retries the lookup. Hold or right-click **Find lyrics online** in **Lyrics options** to search LRCLIB by song name or artist and choose a match. Back and the single options menu are at the top; the source footer is removed. **Follow song** returns to automatic scrolling after you browse elsewhere.

Favorites, playlists, listening statistics, recent music, channels and shared preferences can sync across Android and Windows through your own Cloudflare Worker and Turso database. Open Settings → Data & sync → Account & sync to deploy, sign in with a username, switch accounts or recover access. Owner credentials enable automatic updates when an app bundles a newer Worker. See [multi-device sync setup](docs/SYNC.md). Artwork, original lyrics and translations have an account-scoped device cache and are excluded from backups. In-app translation runs automatically by default. Choose the source and target languages (119 options, with automatic source detection) and set Google Translate, MyMemory, or DeepL API Free as a translator in Settings. You can manage up to 10 labeled DeepL API Free keys there, with account quota and device usage shown per key. The DeepL website shortcut is also available from Lyrics. Word-level karaoke is not included.

See the [lyrics guide](docs/GUIDE.md#now-playing-lyrics) and [audio-quality notes](docs/GUIDE.md#streaming-audio-quality).

---

<a id="video-mode"></a>

## 🎬 Video Mode

| Collection | What you can do |
| --- | --- |
| **Library** | Browse the selected Telegram channel, choose a season, movie, or **Special** edition, sort, open item Options / Info, and mark episodes watched |
| **History** | Resume opened videos, see Telegram thumbnails, toggle watched status, remove entries or clear history |

Search for channels in Browse, or use the channel details title picker to correct metadata. **Save video frame** writes a PNG directly to `Download/Snapshots` on Android or `Downloads/Snapshots` on Windows.

The full player supports audio/subtitle track selection, external and secondary subtitles, chapters/bookmarks, speed, sleep timer, snapshots, video sizing, and picture-processing options. Open Chapters and bookmarks from the video title, and press and hold the title to add a bookmark.

When a Telegram episode is playing smoothly, Auralis preloads about 10 seconds of the next episode in playback order once playback reaches 80%, starting the preload when playback resumes or buffering clears if needed. Background transfers pause while the current player is buffering. Japanese audio and English subtitles are preferred when available; manual choices apply to the current video. Android supports immersive full-player controls and picture in picture where the device permits it. Video settings and playback diagnostics stay separate from Music's Lyrics & artwork settings.

**Skip intro/opening and ending/outro:** a skip button appears during recognized
timed chapters, including OP/ED and common variants, without first importing
them. It stays tappable even when controls are locked or auto-hidden, and
skipping does not unlock or pause/resume the video. The button seeks to the
section's end/next chapter, preserving a following post-credit scene. Saved
manual/AniSkip ranges override overlapping chapter timings. Videos without
chapter timings can use **More player controls → Playback → Skip segments**
to mark a range or choose **Find AniSkip segments** with a MyAnimeList ID and
episode. No section lengths are guessed and no new automatic network lookup
is added. Existing automatic skipping remains limited to saved ranges.
See [video skip-button behavior and verification](docs/VIDEO_SKIP.md).

Telegram videos and local files play their **original sources**. There is no quality selector or alternate-stream switching. Picture processing does not create new source resolutions. Telegram history/resume/watched metadata can sync; local file access, snapshots and Music playlist photos remain device-local.

See [Video mode](docs/VIDEO_PORT.md) and [the playback guide](docs/GUIDE.md#telegram-video). Hardware decoding, HDR and platform integration depend on the device and native build.

---

<a id="playlist-photos-and-motion"></a>

## 🖼️ Playlist Photos and Motion

In Music, open **Library → Playlists → the card's three-dot menu → Change playlist photo**. Choose a PNG, JPEG or WebP image (up to 12 MiB). Android's image picker can supply other decodable formats. Auralis keeps a normalized PNG copy, bounded to 512 pixels on its longest side, rather than depending on the original file path. Animated inputs use their first frame.

**Reset photo** restores the automatic artwork/fallback. Cancelling the picker or choosing an invalid image leaves the existing photo unchanged. Photos follow playlist renames. Music photo references are scoped to the local sync-account namespace. Custom photos and their file references are not uploaded or included in portable backups.

Long lists and grids have a gentle bounce for direct vertical drags. Mouse-wheel scrolling, horizontal paging, seek bars and sliders remain precise. Tappable playlist/discovery cards and themed buttons have subtle spring press feedback without changing layout or touch targets. The system's **Reduce Motion / Remove animations** setting disables the added effects; there is no separate app-specific motion toggle.

---

<a id="stats-exports-and-backups"></a>

## 💾 Stats, Exports, and Backups

| Task | Where to go |
| --- | --- |
| View listening time, play counts, and all-time rankings | **Home → Listening stats** or **Settings → Data & sync → Listening stats** |
| View watch time, video play counts, and videos marked watched | **Watching stats** in Video mode; watch time and play counts sync across devices on the same Auralis account |
| Export or restore a backup | **Settings → Data & sync → Backup & Restore** |
| Recover the data replaced by the last restore | **Restore recovery copy** in the backup section |

**Export Backup** lets you select listening stats, favorites, playlists, recent music, Telegram channels, and app preferences. **Include Telegram account** adds your Telegram sign-in to a password-protected backup when connected.

The restore preview lists the included sections. Restoring replaces those sections, keeps data outside them, and saves a recovery copy before clearing playback. Auralis still opens older full backups. Selective backups require Auralis 0.1.117 or later. Telegram may require a fresh login if a restored session expired or was revoked.

See the [backup guide](docs/GUIDE.md#listening-stats-export-and-backups) for validation, recovery, and stats counting.

---

<a id="settings-and-privacy"></a>

## ⚙️ Settings and Privacy

Settings opens directly to its categories in Music and Video; there is no
Settings search box. Library, channel and lyrics searches are unchanged.

Video's **Settings & diagnostics** uses responsive cards and grouped pop-ups for
player behavior, portrait/landscape control layouts, custom buttons and mpv
configuration. Live decoder controls, playback information, console and scripts
remain available from an open video's **More → Video settings** panel.

| Setting or action | Purpose |
| --- | --- |
| **General** | Choose playback repeat and library sort order |
| **Appearance** | Choose phone navigation style and corner radius |
| **Video settings** | Configure video playback and picture/subtitle options; open live diagnostics from the player |
| **Lyrics & artwork → Lyrics & translation** | Automatic lookup and translation, source/target languages (119 options), provider order, and up to 10 labeled DeepL API Free keys with quota and device usage |
| **Data & sync → Listening stats** | Review listening activity and rankings |
| **Data & sync → Backup & Restore** | Save and recover your Telegram account, collections, stats, and preferences |
| **App updates** | Check stable releases and choose whether to install |
| **Privacy & security → Sign out of Telegram** | Stop playback, clear queue/channel selections, and forget saved API credentials after successful logout |

API credentials and the TDLib database key are encrypted with **Windows DPAPI** or **Android Keystore**. Login codes and two-step verification passwords are not saved by Auralis. Android's Windows installer/update controls are disabled; upgrade by installing an APK signed with the same key.

Current audio uses temporary playback buffering. Extracted artwork and lyrics remain in the device cache; artwork is kept automatically. Logout does not promise secure erasure of cached media or backups.

Song artwork uses Telegram or embedded metadata; playlist photos are explicitly chosen local images. Automatic lookup contacts the selected lyric sources during playback if saved/embedded lyrics are unavailable; only song metadata is sent, not Telegram credentials or message/file IDs. Translation sends original lyric text to the selected translator. Optional Worker Sync shares supported collection/listening metadata and can link Telegram connection values, but never uploads playlist photos, original media or Telegram session databases. See [sync setup](docs/SYNC.md) and [storage notes](docs/GUIDE.md#storage-and-architecture).

---

<a id="development"></a>

## 🛠️ Development

Use **Flutter 3.47.1 / Dart 3.13.1**, matching the workflows. Keep the vendored `third_party/media_kit` runtime and `pubspec.lock` with the source.

```bash
git clone https://github.com/Siam19395/Auralis.git
cd Auralis
flutter pub get --enforce-lockfile
flutter analyze --no-pub --fatal-infos
flutter test --no-pub --reporter expanded
python3 tool/release-notes.py
python3 tool/verify-android.py --source-only
```

| Target | Additional requirements | Build guide |
| --- | --- | --- |
| **Windows x64** | Visual Studio 2022 C++ desktop tools, Windows SDK, CMake, PowerShell 7.4+, and a TDLib native build | [Windows dependencies and build](docs/GUIDE.md#dependencies-and-build) |
| **Android** | Java 17, Android SDK 36, build tools 36.0.0, NDK 28.2.13676358, and an ABI-matched TDLib build | [Android local build](docs/ANDROID.md#local-build-on-linux) |

TDLib must be built before running a native app; `flutter pub get` alone does not provide it. The first native build can take substantial time and disk space. GitHub Actions reuses compatible native/dependency caches while continuing to run checks and final packaging.

---

<a id="publishing"></a>

## 📦 Publishing

GitHub Actions builds Android and Windows independently. A separate **Publish Auralis release** workflow waits for successful artifacts from the same trusted `main` commit before publishing the APK, Windows ZIP and custom EXE installer.

- Existing APK verification, native checks, persistent signing setup and Windows installer checks are retained.
- Optional Android x64 artifacts are attached when available for that same commit.
- A separate cleanup action removes green runs after publishing and failures after a minimum ten-minute retention period. It keeps active runs and artifacts still needed for publication.
- `CHANGELOG.md` generates matching GitHub and bundled app release notes. Settings has **What’s new**, installed updates show their changes once, and update notices include **What changed**.
- Both Android and Windows check for new stable updates automatically when enabled. Android can download a verified APK automatically; tap Install update to start installation. Android 12+ requests a self-update without further confirmation where allowed, with a system prompt as fallback. There is no Play Store publishing flow.
- Pull requests and other branches build artifacts without publishing. Published files/tags are not overwritten.

See [build/publish/cleanup and release notes](docs/RELEASE_PIPELINE.md), [sync setup](docs/SYNC.md), [Android signing](docs/ANDROID.md), and [third-party notices](THIRD_PARTY_NOTICES.md).

---

<a id="troubleshooting"></a>

## 🩺 Troubleshooting

| Problem | First check |
| --- | --- |
| Library is empty | Sign in, select accessible channels, and wait for audio indexing; try Refresh |
| A saved playlist track will not play | Select its source channel and reload its messages using the appropriate account |
| A playlist photo is missing on another device | Custom playlist photos are device-local; choose the photo on that device |
| A photo cannot be imported | Try a decodable PNG/JPEG/WebP below 12 MiB; extremely large image dimensions are rejected |
| Elastic effects do not appear | Check the system accessibility motion setting; mouse-wheel scrolling and short pages intentionally do not bounce |
| Cover or embedded lyrics are missing | The file may lack supported tags, or metadata may not be buffered yet; retry after more of the track downloads |
| Lyrics lookup finds no match | Check title/artist metadata, import `.lrc`, or paste lyrics |
| Seeking into uncached music buffers | The new position fetches its own byte range; update older versions that block new seeks behind abandoned requests |
| Android APK will not update | Confirm the same app ID and signing key; back up data before uninstalling a development build |
| Windows portable app cannot start | Keep the complete extracted folder and install the Visual C++ x64 runtime |
| A second instance cannot open Telegram | Close the first instance; a session lock protects the account database |
| An old Windows installation cannot apply an update | Install the latest setup manually; see [updater recovery](docs/UPDATES.md#recovery-from-the-v013-updater-failure) |

When [reporting a bug](https://github.com/Siam19395/Auralis/issues), include your platform, app version, steps, and expected result. Remove credentials, phone numbers, login codes, session files, and private channel details from attachments.

---

<a id="project-status"></a>

## 🚧 Project Status

Auralis is under active development. This archive contains source version **0.1.347+348**, with [Video mode](docs/VIDEO_PORT.md), [multi-device sync](docs/SYNC.md), and [separate build, publish, and cleanup actions](docs/RELEASE_PIPELINE.md).

Automated tests cover UI layouts, player/queue behavior, storage, metadata readers, and simulated Telegram responses. Existing native smoke and CI results are recorded in [VERIFICATION.md](docs/VERIFICATION.md). **Live account authentication, real Telegram music playback, Android device behavior, and fresh-machine installation remain unverified in that record.**

Current limits include no local music importer, equalizer, crossfade, persistent playback queue, standalone camera QR scanner, or automatic cache eviction. Music playlist references can sync; custom playlist photos and local Video collections cannot. Network/IPTV browsing, saved web media, AI video tools, Android TV and external-display support are not included. Windows global media controls and tray mode are not included. Native licensing/source review, hardware, accessibility and performance checks remain outstanding.

---

<a id="developers"></a>

## 👩‍💻 Developers

### Project map

| Path | Responsibility |
| --- | --- |
| `lib/app.dart` | Responsive navigation, Library, collections, player screens, and Telegram forms |
| `lib/player.dart` | Native audio backend, queue, and playback state |
| `lib/music_playlist_widgets.dart` / `lib/playlist_photos.dart` | Music playlist cards and device-local custom photos |
| `lib/app_motion.dart` | Accessibility-aware scrolling and spring press feedback |
| `lib/lyrics.dart` / `lib/lyrics_view.dart` | Lyrics loading, parsing, and display |
| `lib/telegram/` | TDLib transport, channel indexing, metadata extraction, and streaming proxy |
| `lib/storage.dart` | Settings and platform credential storage |
| `lib/updater.dart` / `lib/update_widgets.dart` | Windows stable-release updates |
| `android/` / `windows/` | Platform runners and integrations |
| `third_party/media_kit/` | Vendored playback runtime and documented patches |
| `test/` / `tool/` | Regression tests, native builds, verification, and packaging |
| `.github/workflows/` | Platform CI and release publishing |
| `docs/` | Guides, screenshots, audits, and verification history |

For changes, describe the affected flow and include relevant verification. Preserve collections, preferences, and account data across upgrades, and keep private credentials and generated native binaries out of Git.

---

<a id="license"></a>

## 📜 License

Original Auralis application code and procedural artwork are licensed under **AGPL-3.0-or-later**, copyright 2026 Auralis contributors. See [LICENSE](LICENSE).

Auralis implements its own Flutter player using [mpvRx](https://github.com/Riteshp2001/mpvRx) as a design and workflow reference. [PixelPlayer](https://github.com/PixelPlayerHQ/PixelPlayer) is a Music interface reference.

Third-party libraries retain their own licenses, including Flutter's generated host code and the vendored playback runtime. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and the [upstream audit](docs/UPSTREAM_AUDIT.md) for notices, corresponding-source obligations, and outstanding native distribution review.

<p align="center"><sub>Your music. Your space.</sub></p>


Android 0.1.52 uses the package ID `com.auralis.siam` and includes automatic
update checks/downloads with user-initiated Android self-updates. This package needs
one manual install because the ID changed. Keep your existing app until your
available backups have been restored. See [Android setup and migration](docs/ANDROID.md)
for signing, updates, and unreadable Telegram credential recovery.

### Playback storage

Telegram audio is temporary: its local copy is removed when switching tracks, stopping playback or exiting normally. The current track can use disk buffering for playback and seeking. On an idle startup connection, Auralis clears audio/document cache left by older versions, while preserving images, the account database and lyric caches. Metadata-only audio fragments are removed after artwork or lyrics have been extracted.

### Android efficiency and Library sources

The “On this device” library source, source switch and folder-management interface have been removed in both modes. Existing installations ignore the retired source preferences; this does not delete media files, favorites, playlists or playback history. Telegram collections, Save for offline, and explicit video opening remain available.

Seek-bar animation now repaints the existing slider instead of rebuilding it on every animation frame. Hidden player/library layers stop unnecessary painting and ticking. Video browsing and visualizer controls use structural playback notifications, while lyrics, seeking, statistics recording, Android media controls and sync retain their original playback event stream. Home statistics refresh on displayed-second changes. Large settings snapshots encode off the UI isolate, identical persisted snapshots skip the disk write, and idle sync responses no longer reapply an unchanged library. Channel artwork uses chunked byte buffers and large metadata replies decode off the UI isolate.

All visualizer presets and frame-rate choices, animations, artwork/blur, processing effects, decoder choices and playback controls remain available. These changes target unnecessary CPU, GPU, memory, storage and network-processing work; real battery usage and frame-time improvements still require comparison on a physical phone. See [verification and profiling limits](docs/PERFORMANCE_0248.md).

### Video channel title information

The Video Library can identify a selected Telegram channel from its name and show a poster, available banner, expandable synopsis, genres and catalogue information above the existing video rows. Use **Identify title** or **Change title** to search for a different entry. The search dialog offers separate Anime, TV series and Film catalogues, so similarly named adaptations can be selected explicitly. The original Telegram channel name remains visible.

AniList is searched first for anime; TVmaze supplies series information and Wikipedia supplies film introductions and available lead images. No API keys are required. Automatic selection requires a strong match with a clear lead over other candidates. Alternate names, common anime abbreviations, release tags and season numbers are normalized; ambiguous names and conflicting season/year numbers require manual selection. Catalogue episode totals are labelled separately from the number of videos in the channel. Unavailable metadata fields are omitted.

Title matches are cached for seven days, unresolved matches for six hours, and explicit user selections remain pinned across restarts and channel renames. Nonempty search results are also cached for seven days; empty results expire after six hours. Poster and banner files are cached on disk, with artwork capped at 100 MiB / 120 images. Failed requests never prevent browsing or playing videos; existing cached details remain usable offline. Metadata uses a separate HTTP client with bounded responses, request spacing and rate-limit backoff. Only the cleaned search title is sent to the public metadata services; Telegram credentials, session data, messages, playback state and channel IDs are not sent.

Source attribution is available below each synopsis. TVmaze metadata is provided under CC BY-SA 4.0; Wikipedia text is by Wikipedia contributors under its applicable CC BY-SA terms, with image rights described by the source article. AniList information and artwork are attributed to AniList. This feature does not add tracking accounts or change Telegram synchronization, channel membership, sorting, video titles, watched status or resume positions.
