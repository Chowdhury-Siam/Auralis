# Auralis 0.1.398 Settings audit and change log

The Settings directory is shared by Music and Video. It groups playback and library controls, app preferences and accounts, and storage and support. The search field matches page titles, labels, and common terms such as autoplay, worker, and cache. Selecting a result opens that page. Back restores the filter, and keyboard submission opens a single match.

## Walkthrough and findings

| Step | Area | Finding and resolution |
|---|---|---|
| 1 | Directory and search | The former flat list split accounts across two categories and used the same storage icon for two different destinations. The directory now groups pages, uses distinct category icons, and supports search. Desktop lays out each group in two columns. Narrow windows and large text use one column. |
| 2 | Music playback, Video player and Library | Music repeat and sorting shared a generic page, even in Video. Music playback and Video player now have distinct homes. Library shows both independent sort orders, and common Video controls are visible on the page. |
| 3 | Lyrics & translation | The old “first” and “fallback” labels required users to infer whether they referred to lyric sources or translations. The page distinguishes primary and fallback sources, translation providers, usage figures, and DeepL credentials. |
| 4 | Appearance & startup | Opening mode and the immediate mode switch sat apart from navigation. They now share a page with navigation style, corners, and an app-level motion control. |
| 5 | Accounts & sync and Listen Together | Telegram status, authentication, and cloud sync were split between Privacy & security and a page under Data & sync. The account page now includes both. Bot verification, delivery tests, and permissions stay together on the separately titled Listen Together page. |
| 6 | Storage & backup | Opening one cache depended on the current interface. Both caches are now explicit destinations next to backup and activity. Cache selection and deletion, restore previews, and recovery stay in their existing workflows. |
| 7 | About & updates | Version information and update controls were split. They now share a page with Release notes, the Setup wizard, and Open-source licenses. |
| 8 | Detailed Video controls | Common playback controls required a modal. Editing a custom slot or mpv configuration also required a chooser. Playback controls are now inline, with direct entries for each command and each configuration file. Detailed gesture and layout editors retain their own compact dialogs. Live diagnostics appear in the playing video’s settings, where the decoder and current media are available. |

## Added

| Setting or control | Location | Behavior |
|---|---|---|
| Search settings | Settings directory | Filters categories by page and control terms. It retains the current filter when returning from a page. |
| Reduce animations | Appearance & startup → Accessibility | Saves a preference for this device. The system accessibility preference also applies and takes priority. |
| Preload the next video | Video player → Playback | Enabled by default. Turning it off stops automatic next-video preloads on this device. Normal playback and reuse of already-cached ranges are available. |
| Music and Video cache links | Storage & backup → Temporary storage | Both existing caches can now be opened from either interface. |
| Separate sort controls on one page | Library | Both existing sort preferences are visible and can be set independently without changing interface. |
| Select matches | Music and Video cache search | Bulk selection applies to the filtered results. A status line identifies any previously selected items outside the search. |

## Moved or renamed

| Previous location or label | Current location or label |
|---|---|
| General → Interface → Open on startup | Appearance & startup → Startup & interface → Open on startup |
| General → Switch to Music / Video | Appearance & startup → Switch to Music / Video now |
| General → Playback repeat | Music playback → Music repeat |
| General → AutoMix | Music playback → AutoMix crossfade |
| General → Library sort order | Library → Music library order and Video library order |
| Appearance → App navigation and Corner radius | Appearance & startup → Navigation |
| Lyrics management → Lyrics & translation | Lyrics & translation → Lyrics sources |
| Lyrics first / Lyrics fallback | Preferred lyrics source / Fallback lyrics source |
| Translation providers | Translation |
| Translate first / Translate fallback | Preferred translation provider / Fallback translation provider |
| Per-provider “usage on this device” rows | Usage on this device, with individual provider names and the same counts |
| DeepL API keys row | Lyrics & translation → API keys → DeepL API keys |
| Settings & diagnostics → Player settings | Video player → Playback, Gestures & seeking, Audio & snapshots, and Android display & multitasking |
| Play immediately when opened / Play next video automatically | Autoplay on open / Auto-advance to the next video |
| Tap and swipe gestures | Enable touch gestures |
| Customize each gesture / Gesture customization | Gesture shortcuts & sensitivity |
| Require double tap for every seek | Require double-tap to seek with touch |
| GPU-next renderer (reopen video) | GPU-next renderer on next open |
| Match video frame rate | Match display refresh rate to video |
| Picture in picture when leaving the app | Enter picture-in-picture automatically |
| Player control layout | Video player → Player controls → Player control layout |
| Custom buttons chooser | Video player → Custom commands, with a direct entry for each of the three slots and the configured command name shown beneath it |
| mpv configuration chooser | Video player → Advanced configuration → Playback configuration (mpv.conf) and Keyboard bindings (input.conf) |
| Active player “Settings & diagnostics” dialog | Video player settings, with Live diagnostics at the top |
| Data & sync → Account & sync and Privacy & security | Accounts & sync, with Telegram and cloud sync on one page |
| Protected on this device | Accounts & sync → Telegram account → Device protection |
| Online sync setup | Cloud sync setup |
| Deploy Database | Set up sync server |
| Cloud account Sign out | Sign out of cloud sync |
| Telegram account card within cloud sync | Sync Telegram sign-in |
| Cache management for the active interface | Storage & backup → Music cache and Video cache |
| Data & sync → Listening stats, Watching stats, Backup & Restore | Storage & backup → Activity and Backups |
| Standalone App updates | About & updates → App updates and Update status |
| About → What’s new / Set up Auralis / Licenses | About & updates → Release notes / Setup wizard / Open-source licenses |

## Removed navigation and duplication

- Removed the separate General, Privacy & security, Cache management, Data & sync, and App updates destinations after moving their controls.
- Removed the inactive Live diagnostics instruction card from global settings. Decoder selection, playback information, console, and script loading are available in the live player.
- Removed the extra Player settings modal and the file and slot choosers. The actual configuration, command, gesture, and layout editors remain.
- Removed duplicate installed-version information when the updater already provides it. Builds with no updater still show the installed version.
- Removed the duplicate Telegram connection button from the embedded cloud sync view. The Telegram account controls appear at the top of Accounts & sync. A standalone cloud-sync link from Listen Together can still use its own entry point.
- Removed repeated restart instructions from within the mpv config editor. The rows and editor introduction still communicate when changes apply.

## Existing subpages and behavior

| Surface | Controls verified in the audit |
|---|---|
| Telegram sign-in and cloud sync | QR and phone sign-in, device credential protection, Telegram sign-out, Worker check and deployment, owner registration, sync sign-in, manual sync and sign-out, encrypted Telegram handoff, and Worker update settings |
| Listen Together | Bot token add and replace, verification, delivery test, remove, temporary channel joins and bot delivery permissions |
| Lyrics language and DeepL | Language picker with source and target, nullable fallbacks, API key management, selected key, refresh, and quota displays |
| Gestures and layouts | Individual gesture switches and sensitivity, timing, reset, portrait and landscape control positions, button ordering, transparency, animation and reset |
| Video advanced and live | Three command slots, both configuration files, decoder, playback information, console, and script loading |
| Activity, backups and caches | Listening and watching stats, export selection, encrypted Telegram option, restore preview and recovery, both caches, refresh and confirmed deletion |
| About tools | Update checks and install actions when available, installed release notes, setup navigation and device permissions, package license list and details |

Existing saved preferences and portable sync keys retain their meanings. The two new preferences are local to the device and use separate disk keys. Older settings files open with preloading enabled and normal app motion. The application continues to honor the operating system’s motion preference.

## Verification

The visual review uses fresh Flutter renders of the Settings code with test accounts. The [before-and-after screenshot sheet](screenshots/settings-audit.png) includes phone and desktop layouts, the directory at 200% text, the category pages, and a cache detail page. The other subpages were reviewed through source and interaction tests.

The full Flutter suite passed 785 tests. The environment skipped 23 tests that require additional platform capabilities or tools. Automated checks exercise narrow windows with 200% text, keyboard-obscured editors, settings changes, popup dismissal, and playback and sync regressions. Physical Android and Windows device performance and live account services were outside this verification.
