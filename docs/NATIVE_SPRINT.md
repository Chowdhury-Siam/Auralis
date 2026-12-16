# Native migration sprint

Source baseline is v0.1.471. Version advancement requires feature parity. The existing Flutter publisher remains the public release path.

## Implemented

- WinUI 3 and SwiftUI browse and play local and managed media using bounded Rust queries, captured queues, and persistent volume and positions.
- Both desktop apps use the shared TDLib broker for credential-based sign-in, main/archive channel discovery, Music and Video indexing, and verified downloads into account-specific offline stores. Windows uses DPAPI. macOS uses the existing Keychain vault adapter. Desktop OS players can stream indexed Telegram media through a loopback capability URL with bounded TDLib reads, HTTP byte ranges and revocation on stop, sign-out or a new stream. Saved Telegram media also plays locally.
- Android exposes shared local and saved media search, Google and MyMemory translation, and Japanese catalogue lookup with shared recording matching, line and word timing, and persistent lyrics-provider preferences.
- Windows and macOS send local and Telegram range playback through a shared Rust libmpv transport. It provides pause, seeking, speed, volume, subtitles, and queue completion. Windows uses a separate D3D11 video window with HDR colorspace negotiation. macOS uses an embedded OpenGL surface. MediaPlayer and AVPlayer remain available if libmpv cannot open or decode the media.
- The standalone workflow packages pinned TDLib and libmpv and builds matching Windows installer and macOS package artifacts with independent standalone identities. Native update workflows expose a user-initiated installer handoff after verification.
- All three apps share captured-queue repeat calculations. Both desktop apps edit indexed Telegram Music metadata through the existing Rust override store.

- Shared Rust playback sampling measures activity across all three native apps. Android retains its compatible activity store. Windows and macOS expose account-scoped recent music and video history.
- All three native apps can export and restore the supported preference fields using the Flutter partial backup format. Each restore records an atomic undo point. Undo reverts the fields that still match the restored snapshot and preserves later edits to other values.
- Desktop Telegram restores a saved session on launch and keeps indexing and downloading while its dialog is closed. Both apps report download progress, support cancellation, surface stalled downloads for retry, and resume interrupted downloads from an account-scoped request journal.
- The desktop Saved Music and Saved Video libraries query the selected account’s actual offline store, including before Telegram reconnects. Rust rejects captured pages, queues, and bookmarks from a previous account after sign-out.
- All three apps retain separate resume positions for each video. Near-end videos retain their position, and completed videos start over. Music retains the last-track resume behavior. Desktop activity reports include newly recorded daily totals, and Android reads its existing compatible daily history.

- All three native apps accept the Telegram video-history section of a checksummed Flutter backup. Imports are scoped to the selected account and add recent titles, watched markers and fallback resume positions. Existing native positions take precedence. Undo removes the latest import batch while leaving subsequent native playback changes intact.
- Windows and macOS can attach LRC, textual QRC or plain UTF-8 lyrics to the playing music track. The desktop views use shared Rust line timing and account-scoped storage. All three native clients share lookup and response selection for LRCLIB, lyrics.ovh and the Japanese catalogue. They also mark videos watched at 85% and show the watched status in playback history.

## Native continuation

- Windows and macOS list the libmpv subtitle tracks, support explicit selection and Off, and retain external subtitle import. Desktop player fallback carries over position, speed and pause state from the last ready libmpv sample. macOS keeps its seek slider in sync with observed playback.
- Windows and macOS display timed LRC and QRC segments from the shared parser. Files with standard line timing retain their original display.
- Android, Windows and macOS can export selected-account Telegram video history and watched markers as a Flutter v3 partial backup. Native history and bookmarks take precedence over imported entries. The existing import and rollback are available on all three platforms. Android continues to update the compatible settings file and separately records current Telegram video activity with an account identifier for export. Import a Flutter export to bring in earlier Flutter history.
- Android journals one pending offline save per Telegram account in Rust SQLite. It retries after the same account next reaches Telegram Ready, or when the user taps Retry. Cancelling clears the intent. Completed files still use the compatible managed-download store.
- The standalone Rust replica commits supported resolved preference fields with the record and cursor in the same SQLite transaction. It emits the existing preferences event for changes. Native account sign-in and Worker transport still need integration before this reaches a device.
- The standalone macOS packager retains the bundled shared core with the install name set by the SwiftUI build.

## Music backups, HDR, translation and signed desktop packaging

- All three apps can export and merge Telegram playlists and favorites using the Flutter v3 partial-backup format. An import appends missing tracks to existing playlists and preserves their current order. Undo removes additions from the most recent successful import when the music repository revision still matches. Desktop Telegram can browse Favorites and playlists within the selected channel. Android uses the existing index and imports compatible legacy collections before merging.
- On an HDR-eligible Mac, AVPlayer handles local videos it can play whose format advertises PQ or HLG. If the AVPlayer item fails, libmpv takes over from the best known position. Telegram range streams and formats unsupported by AVFoundation continue through libmpv.
- Windows and macOS can translate saved lyrics using Google and MyMemory in the configured provider order. Rust validates response alignment, skips existing translations and English-only lines in Japanese-to-English mode, and refuses results for lyrics that were changed during a request. Android stores attached and fetched lyrics and aligned translations in the same account-scoped Rust format. Existing Android per-track language and provider controls remain available.
- The standalone desktop workflow supports an optional signed run on the default branch. On Windows the launcher, installer and uninstaller are signed with SHA-256 and an RFC 3161 timestamp. On macOS the workflow signs the app and package with Developer ID, notarizes the package, staples the ticket and checks its signature. Signed runs upload private workflow artifacts.

| Signing input | Repository configuration |
| --- | --- |
| Windows code signing certificate | Secrets `NATIVE_WINDOWS_SIGNING_PFX` as base64 and `NATIVE_WINDOWS_SIGNING_PASSWORD` |
| macOS certificates | Secrets `NATIVE_MACOS_APP_P12`, `NATIVE_MACOS_INSTALLER_P12` as base64 and their shared `NATIVE_MACOS_P12_PASSWORD` |
| macOS certificate names | Variables `NATIVE_MACOS_APPLICATION_IDENTITY` and `NATIVE_MACOS_INSTALLER_IDENTITY` |
| macOS notarization | Variable `NATIVE_MACOS_NOTARY_TEAM` and secrets `NATIVE_MACOS_NOTARY_APPLE_ID` and `NATIVE_MACOS_NOTARY_PASSWORD` |

## R3 source implementation

- Android, Windows and macOS use a shared Worker request planner and merge-only replica. The native preference, playlist, favorites and Telegram video-history paths use the existing Worker merge protocol. Device identity, operation receipts and cursors are durable. Refresh credentials are stored through Android Keystore, Windows DPAPI or macOS Keychain. The native collection projection checks for concurrent edits before updating a music repository.
- All three hosts can capture a closed TDLib database and export it in the Flutter v2 password-protected account envelope. Restore writes to a fresh database directory, then records credentials in the target platform vault. Supported preferences, Telegram video activity and music collections travel in the checksummed data payload. Native lyrics, artwork, metadata and audio processing travel in an optional encrypted extension. Import fills missing native media records and records an undo receipt for items unchanged since import.
- Listen Together has native room creation, invitations, joining, queue and playback commands, and synchronized playback for Telegram tracks already accessible to the member. The bundled Worker adds room snapshots to the authenticated membership endpoint for native polling. Deploy this Worker revision before using native room polling. Existing WebSocket clients continue to use delivery protocol 2.
- The native players share account-scoped artwork and metadata overrides. The shared TMDB matcher provides selectable movie and TV records and validates cached poster images. Native DeepL requests use the same line selection and response alignment as the shared lyric translation policy.
- Rust generates libmpv equalizer, preamp, ReplayGain and limiter options for the three native players. Windows and macOS expose the shared captured-queue shuffle operation. macOS can request AVPlayer HDR for compatible Telegram range streams, with libmpv fallback.

## R4 source implementation

- Android, Windows and macOS expose Listen Together participant permissions, removal and shared seek controls. The Worker returns an updated snapshot after a command so the host can see permission changes and rotated invitations immediately. The Rust room state backs off after failed polls, pauses following playback while disconnected and resumes from the next usable snapshot. Membership expiry and revocation clear the room. Closing permissions and independent Worker or Telegram connections still follow the existing account lifecycle.
- Native room clients can share an optional public channel username with a queued song. TDLib resolves the username and confirms the channel ID before playback. Members can open a channel or join it in Telegram using the validated link supplied by the room. Automatic private-channel enrollment and bot delivery remain open.
- All three clients display synced listening and watching totals and daily activity. Rust stages Flutter-compatible per-origin counters and merges cumulative values without adding a replay twice. Android also records scoped samples in the shared store with replay receipts, while continuing to maintain the existing activity file for Flutter. Windows and macOS add libmpv subtitle delay adjustment and reset.
- Targeted local checks covered the bundled Worker's room permissions, public channel references, membership revocation and invite rotation, plus SQLite counter ordering, replay receipts and account isolation.

## R5 source implementation

- Android, Windows and macOS resume Listen Together with encrypted, account-bound room data. Playback waits for an authenticated snapshot. The same recovery state stores the selected room bot and delivery receipts. The bundled Worker recognizes REST clients for bot requests while keeping each request private to the participant who queued the song. Deploy the bundled Worker revision before testing this path.
- Native room participants can connect a bot, request delivery and receive a song from a native or Flutter sender. Native senders use Telegram forwarding for regular channel posts. Add the bot to the source channel first. Native clients can share and consent to temporary private-channel invites. They verify the joined channel and reconcile recorded temporary memberships when a room ends or the account reconnects.
- All three clients can unlock the selected Flutter-synced DeepL key and import a Flutter-synced TMDB token with the sync passphrase. Imported TMDB credentials use the platform vault and are bound to the sync account. Native playback can fill a missing Telegram lyrics record from Flutter-synced edited lyrics, including syllable timing, and show recent synced listening entries with per-track totals.
- Native playback uses Flutter's merge-only default video speed. The setting also survives preference backup and rollback. Account data restore retains additional Flutter backup sections for re-export and can roll back newly retained sections. The native clients cache posters for unambiguous TMDB matches and show embedded music artwork from readable files. Windows and macOS can select libmpv audio tracks.
- Local checks exercised Worker REST reconnect, delivery-request privacy, membership revocation and the synced listening query. Native builds, installed migration, live Telegram and provider behavior still require acceptance testing.

## R6 source implementation

- All three native apps can merge a user-selected Flutter v1–v3 backup or installed Flutter settings file. The migration path preserves existing native preferences and imports scoped Telegram collections, recent video titles, watched markers, resume points and statistics. Earlier Flutter video history is read from the original settings structure. Native backups include current listening and watching counters, and native activity screens display the imported totals separately.
- Android, Windows and macOS can publish encrypted DeepL and TMDB credentials using the Flutter sync format. A new passphrase is confirmed by the Worker before any credentials are sent. Native clients also publish attached Telegram lyrics in Flutter's portable format and can refresh synced copies while preserving manually attached local lyrics.
- File-backed music can crossfade into the next captured queue entry on all three platforms. Windows and macOS use shared libmpv playback. Android uses two Media3 players. The playback settings include merge-only video autoplay, auto advance and pitch correction. Desktop subtitle controls include scale and timing.
- Automatic TMDB matching recognizes episode filenames and release years. Unambiguous series matches can fetch and cache the poster for the identified season. On a supported Mac, libmpv can request an HDR window for PQ and HLG formats outside the AVFoundation playback path.

## R7 source implementation

- Android can import installed Flutter settings from its application support directory. The shared migration projects video bookmarks, skip segments, subtitle styling, standalone video resume positions and music history. Local media with existing Flutter fingerprint links can use portable positions without uploading paths or copying media files.
- Android can buffer an uncached Telegram track with a second playback capability. Windows and macOS capture the indexed music order and use shared Rust range delivery and libmpv fading for uncached tracks. Native playback can exchange portable Telegram music positions and linked local audio and video positions using Flutter’s record format.
- Native TMDB searches can use a unique AniList title and release year to corroborate a movie or series when TMDB alone yields no automatic match. Android offers primary and secondary embedded subtitle selection and audio-track selection. All three clients expose a configurable seek step and imported video markers. macOS preserves seek, speed and pause during HDR fallback.
- The standalone macOS build accepts a pinned replacement libmpv xcframework archive with its dependent frameworks. Configure `NATIVE_MACOS_MPV_ARCHIVE` and `NATIVE_MACOS_MPV_SHA256` on the standalone workflow. The selected archive must provide libmpv’s `gpu-next` and Vulkan `macvk` backend and all non-system dependencies in the same framework layout. The default package still uses the existing media-kit frameworks. Physical HDR acceptance remains pending.

## R8 source implementation

- Android, Windows and macOS exchange custom media artwork through the shared portable replica. Playlist covers use Flutter's existing playlist artwork keys and content format. The native apps can choose, display and remove covers. The shared importer can fill missing entries in retained Flutter sections and roll back an unchanged merge.
- Native players publish Telegram music queues in Flutter's merge-compatible format and can resume a shared queue or an installed Flutter queue. Desktop streams support previous and next, repeat-one recovery and sequential playback when a fade cannot complete. Video players expose watched controls, and linked local media can exchange watched markers. Automatic skipping follows the synchronized video setting and saved segments.
- Windows and macOS can recover a closed Flutter installation into an empty standalone account. The source session lock prevents copying a live TDLib database. The native apps keep the source installation in place and recover account-scoped indexes and storage. Shared channel preferences restore channel visibility and ordering. Desktop video browsing can use the shared season and edition index.
- When TMDB has no unambiguous result, native catalogue lookup can use AniList's supported aliases to run a second TMDB search. Identity matching requires agreement on release year, media type and a title alias. Desktop libmpv now supports secondary subtitle selection, timing and size.

## R9 source implementation

- Windows and macOS can recover Flutter’s flat TDLib database using the installation’s protected credentials and session lock. Recovery leaves source files in place. The native apps recover legacy offline downloads only when the selected account’s published index corroborates the Telegram post, media size and date. Android uses an account-scoped offline index and keeps compatible saved-file entries for Flutter.
- All three apps can set default video speed, start in Video mode and persist primary and secondary subtitle timing and size. Android can open an external subtitle document with libmpv. Android navigation uses the synchronized style and radius. Its native visualizer uses the Flutter spectrum style, palette, frame rate and song-motion preferences.
- Native season browsing uses the shared AniList matcher for an unambiguous channel title and its direct related editions. Manual episode season pins are scoped to the selected Telegram account and participate in the Rust season ticket. Desktop apps can browse and play mixed collections. All three hosts reuse an installed Flutter provider catalogue when its fingerprint matches the current channel publication.
- Opening a readable local file registers a content identity using size and three bounded content samples. Cross-device native playback can use the matching identity for portable positions, artwork and watched markers. Imported Flutter links still take precedence. Files that a document provider exposes as a non-seekable stream can still play with their device-local identity.
- The default standalone macOS packager uses the universal HDR libmpv recipe from media_kit_hdr_libs_macos 0.1.0. It checks the recipe and framework archive, then requires the packaged library to contain the Vulkan macvk and gpu-next backend names. The package override variables remain available.

## R10 source implementation

- Android, Windows and macOS load the existing Butterchurn renderer and installed projectM presets. The renderer uses the shared preset catalogue and rotation state. Windows captures the Auralis process's audio through WASAPI. macOS captures only Auralis audio through ScreenCaptureKit and requires the relevant macOS permission. Android uses its existing audio-session capture.
- Native Telegram season browsing follows bounded AniList franchise relations through the shared Rust season graph. It refreshes provider data when opening the desktop season browser and expires the Android channel lookup. The native replica syncs season pins and clear operations through the portable content protocol.
- Desktop libmpv captures Telegram video orders for all videos, a collection or an edition. Previous, next, repeat and video auto-advance use the captured order. Desktop activity can reopen recent local and Telegram items and change watched status.
- Auralis remembers selected audio and subtitle tracks per Telegram channel on all native hosts. The choices use Flutter's channel settings record. Native playback applies supported channel volume and picture controls, and Android applies the saved screen brightness while the video view is visible.
- Flutter and native apps register the same file identity from byte length and three content ranges. Android can also identify readable provider streams by reading a temporary copy up to 64 MiB. The native replica seeds linked bookmarks and watched statuses when it first sees them and defers to existing sync records. Paths and media bytes stay on the device.

## R11 source implementation

- Mixed Media on Android, Windows and macOS can refresh a published catalogue from AniList and TMDB in resumable batches of eight. Rust binds the results to the published Telegram revision and reuses the existing franchise and edition reconciler. The refreshed native view has its own projection. A matching installed Flutter catalogue remains available through the regular collection browser.
- WinUI and SwiftUI fallback video players can step through a captured Telegram queue, auto-advance and repeat the current video. Queue transitions validate the outgoing playback capability and keep history scoped to the selected account.
- Android can derive a portable identity from a non-seekable document of known length without copying it. For unknown sizes it can use temporary storage, or count and reopen the stream if temporary storage runs out. The identity format remains compatible with existing seekable copies. The shared replica exchanges local metadata overrides and edited lyrics. It seeds existing linked metadata, artwork, bookmarks and skip segments. Local watched marks use the same fingerprint key as Flutter.
- Android video supports double-tap seek and play or pause, horizontal seek, left-side brightness and right-side volume. It reads supported gesture options from the existing backup and sync records. A Telegram channel can remember its brightness separately.

## R12 source implementation

- Android adds configurable portrait and landscape control zones, fullscreen, picture-in-picture, video size, frame capture, saved orientation, a captured-queue picker, pinch and pan, and a temporary hold speed. Windows and macOS use the same Rust video transform and separate-window shortcut handling, with native host shortcuts, temporary Space speed and synced quick-control layouts. The original Flutter player and release workflows remain available.
- Android, Windows and macOS schedule resumable checks while a Mixed Media catalogue is open. Rust shares a daily deadline for each publication and commits only against the current indexed revision. The refreshed catalogue reuses exact assignment, rename, merge and pin rules when the installed projection records them. For older projections, it keeps resolved membership where the original rule cannot be recovered.
- Native Saved Music and Saved Video use the existing synced library-order preferences. A captured queue follows the same Rust sort as its saved library page. Music can order by native and synced play counts. Downloads remain local to each device. Flutter presents synced local metadata, edited lyrics, bookmarks, skip segments and season pins, and retains the encrypted account backup extension for encrypted re-export.

## R13 source implementation and v0.1.472

- Android, Windows and macOS edit local libmpv tuning, input bindings and three custom commands. The shared parser accepts playback options and commands while Auralis manages the transport. Existing Flutter configurations that use playback commands can migrate from installed settings. Flutter retains the complete original configuration and its release workflows.
- Standalone players use the shared ambient frame filter and HDR plans. The shipped shader assets come from the Flutter player. Ambient rendering uses a blurred frame extension for supported SDR sizes. HDR profiles use gpu-next. Android can request GPU-next and match the display refresh rate to the video. OS fallback players retain their platform presentation capabilities.
- Native migration reads exact hashed legacy moves, merges, names and titles from the original Flutter portable records when available. Refresh applies the rules against the current Telegram publication and includes current native season pins. A catalogue with neither original records nor edit provenance still carries resolved membership. An original rule for future videos cannot be inferred from membership alone.
- Version metadata and the release notes are updated to v0.1.472. Unreadable media and document providers that refuse a required reopen still need a readable local copy.

## Verification gates

The R2 Linux core passed formatting, strict Clippy and 110 tests. The C and JNI hosts and the synthetic desktop fixtures passed. The fixtures cover subtitle controls, timed and translated lyrics, rejection of stale translations, Music collection import and revision-checked rollback, video-history export and rollback, and persistent account-scoped download intents. The targeted Flutter backup and lyrics suite passed 23 tests. The R2 shared ABI was 1 with 85 exports. R3 uses the existing versioned JSON application entry points. R3 and R4 native compilation and device acceptance remain open.

- [ ] Compile WinUI, SwiftUI and Android in their native toolchains and exercise their targeted tests.
- [ ] Verify codecs, OS media services, vaults, live Telegram and providers, installed handover and fallback. Exercise provider credential exchange, bot delivery, temporary membership cleanup and room recovery on all three platforms. Accept HDR output on a physical macOS HDR display.
- [ ] Validate production signing and app identity on each OS before switching any public publisher.

### External toolchain and device blockers

- The R13 source adds focused Rust checks for gzip, playback tuning and display plans. Native compilation, installed migration, renderer behavior, release signing and acceptance on all three platforms remain pending.

- R10 source and packaging inputs were checked locally. Native compilation and runtime tests still require Android, Windows and macOS runners. Live Telegram and provider requests, Windows process audio, macOS capture permissions and physical HDR require device verification.

- R9 passed a local packaging fixture for default Vulkan archive selection, checksum verification and rejection, plus ZIP/source comparisons. The fixture uses synthetic binaries. Actual framework loading, linking, signed packaging and HDR playback still require the macOS runner and an HDR-capable display.
- The R9 environment has no Rust compiler, native SDKs, or JNI development headers. The new Rust regression checks and all native builds still require a configured runner.

- The Android runner could not fetch the pinned Gradle 8.14.3 distribution. Kotlin and Compose compilation, SDK and NDK checks, and APK instrumentation remain open.
- WinUI and SwiftUI builds require Windows and macOS SDK runners. This workspace has no authenticated GitHub Actions session.
- Release signing and notarization require the retained production identities. Installed tests require physical devices and live Telegram and provider access. These include macOS HDR output, Android interrupted downloads, playback switching, and installed upgrade and downgrade compatibility.

The [Android checklist](ANDROID_NATIVE.md) and [shared application service contract](APPLICATION_SERVICES.md) record the contracts and earlier verification.
