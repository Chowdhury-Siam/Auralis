# Auralis changes

## 0.1.472

- Add standalone player layouts and gestures, temporary speed, desktop shortcuts, local libmpv tuning, and custom player buttons.
- Add ambient frame effects, HDR processing with bundled shaders, and Android display refresh matching.
- Schedule catalogue refresh and restore inherited assignment rules from Flutter settings or catalogue provenance.
- Sync saved-library ordering across devices and show supported native media records in Flutter.
- Keep the Flutter publisher available while native build, device, and signing acceptance are pending.

## 0.1.471

- Play standalone Android video with the same pinned libmpv build used by Flutter. Route local and Telegram data through private seekable sources and retry with Media3 if libmpv fails.
- Highlight timed lyric syllables, search LRCLIB and lyrics.ovh, translate lyrics through Google, and show a live waveform alongside Spectrum.
- Restore captured playback queues after a process restart when their source remains available.
- Check for dedicated standalone Android updates, verify release digests in Rust, and reuse Android’s same-signature APK installer.
- Verify the standalone ARM64 package includes libmpv and its JNI bridge. Keep the Flutter publisher active.

## 0.1.470

- Stream Telegram media in bounded, seekable byte ranges through the Rust TDLib broker. Preload the next track and invalidate older reads when playback changes.
- Keep queue advancement and playback bookmarks in the Android media service. Add shuffle, repeat and resume on reselect.
- Browse Mixed Media groups in a separate Rust projection and capture the selected collection's playback order.
- Manage Music playlists and favorites, edit track metadata, and remove compatible saved downloads.
- Scan Telegram login QR codes from an authorized device and look up synced or plain lyrics on LRCLIB.
- Strengthen the signed ARM64 build gate and keep the Flutter release path active while native parity and installation checks remain open.

## 0.1.469

- Add a standalone Kotlin and Jetpack Compose Android build with Material 3 Expressive, paged Music and Video libraries, Single Series editions, Telegram authorization and indexing, document grants, and compatible saved media.
- Add a Media3 playback service and Android media session for available files, a local lyric file viewer and Rust spectrum analysis, and a read-only view of existing listening statistics.
- Share the packaged Android Keystore and document adapters with the Flutter runner. Add an ARM64 build workflow and signed installation-test variant.
- Support Rust-native download import and lookup using the existing offline directory format.

The standalone Android build has remaining feature and installed-device verification gaps. The existing Android release workflow continues to publish the Flutter application.

## 0.1.468

- Add Kotlin/JNI, C# and Swift bindings for independent native hosts, using the same application contract as Flutter.
- Validate Telegram sign-in vault updates in Rust and invalidate existing media readers and correlations on every account generation change.
- Support labelled Unicode Video captions and bounded AIFF/AIFC metadata indexing.
- Share provider ordering, translation batch limits, stream range planning, and offline transfer decisions with native clients.
- Bind Listen Together operations to the active room and allow a native client to resume from a pinned merge-only sync checkpoint.

## 0.1.467

- Use compact Single Series keys, direct title and artist rank seeks, and narrower playback capture queries.
- Recognize more explicit release names, move provider-linked collections as a unit, and reset inherited pins in supported saved projections.
- Bootstrap saved Telegram sessions through native vault adapters and retire the protected session on sign-out.
- Index provider-granted file ranges, RF64 and BW64 audio, and extended PCM Wave files.

## 0.1.466

- Persist revision-bound Single Series projections in SQLite and use indexed edition and sort queries for browse and playback.
- Classify more explicit bracketed, versioned and numbered Video releases. Retain portable labels and metadata pins when provider aliases resolve into one collection.
- Restore automatic metadata for compatible saved collections when removing a sole direct pin.
- Recover the selected Telegram scope from an independent application host and read the app's existing OS-protected session and proxy vault formats.
- Read QuickTime keyed text tags and leading FLAC ID3 metadata with bounded parsers.

- Capture Music and Video download queues in Rust against a revision-checked browse result and load playback rows in bounded windows.
- Persist Telegram resume intent by account and use the native foreground recovery decision.
- Browse desktop and Android folders through the On Device index and capture native playback queues.
- Play saved Video catalogue selections through bounded native queue windows.
- Queue accepted Telegram media updates during database contention and replay them across restarts.
- Merge bounded indexed Music song pages across channels and live overlays.
- Open saved Mixed Media Video catalogues against a revision-checked Rust publication and load individual collections on demand.
- Commit Music outage repairs incrementally and reconcile missing IDs after both Telegram media filters complete.
- Repair saved Video publications in Rust on refresh and reconnect. Reuse the open catalogue when the revision is unchanged.
- Index embedded MP4/M4A title, artist, album and duration for desktop On Device libraries.
- Open and own the packaged TDLib client in Rust, with callback-based startup available to older hosts.
- Checkpoint the Music index before browsing and query selective searches directly across indexed and live rows.
- Rebind saved Video catalogues to fresh file references without restoring the full history. Coalesce bursts of committed updates on the saved view.
- Batch saved poster lookups and verify the media revision and selected edition order when capturing Video queues.
- Apply desktop On Device file events in bounded native batches. Index WAV tags and duration, FLAC duration, and Vorbis and Opus tags.
- Route new and sent Video posts through committed Rust updates in saved catalogues.
- Read embedded metadata from new and changed Android On Device files in Rust using descriptors from the selected document provider.
- Skip Dart history reads made solely to reopen a saved Video projection when its Rust publication fingerprint has changed.
- Resume interrupted Telegram Music and Video history repair from the last committed cursor. Recheck earlier pages and both media filters before deleting entries.
- Build and refresh supported explicit episodic Video catalogues in Rust and serve poster, search and playback queries from the native projection.

Phase 11D remains open. See the migration checklist for remaining production work.

## 0.1.465

- Publish Telegram Video history and live edits through an account-scoped Rust repository.
- Index saved Music and Video downloads in SQLite and browse them in bounded pages.
- Drive selective Music searches from the trigram index and scope known live-write repairs to affected channels.

Phase 11D acceptance remains open. The implementation checklist records remaining production dependencies and verification results.

## 0.1.464

- Open published Music Libraries from channel headers and load songs, artists and collections in bounded pages.
- Create and recover Music playback queues in the account repository while preserving lazy Telegram source resolution.
- Persist Music playlists, favorites and metadata overrides in Rust and add indexed song and album queries.

## 0.1.463

- Browse Telegram Music songs, artists, favorites, recent tracks, and selected playlists through revision-checked SQLite pages.
- Keep the existing Music layouts while retaining only a bounded set of query result windows per view.
- Music query checkpoint. Startup restoration and playback queue creation still use the Dart track projection.

## 0.1.462

- Commit Telegram Music refreshes to the native repository without transferring staging track rows or rewriting compatibility snapshots.
- Repair Music history after a reconnect or live database write failure, preserving the previous publication while an updated scan runs.
- Ignore committed change events already included in the loaded Music publication.
- Phase 11C.5 recovery checkpoint. Flutter still aggregates Music Library rows and owns several collection queries.

## 0.1.461

- Apply new, edited and permanently deleted Telegram Music messages to the account's Rust repository while connected.
- Deliver committed track changes to Music views without starting a Library reload. Revision-pinned Music reads reject changes that arrived while reading.
- Keep live Music changes across an overlapping history scan and retain the existing compatibility snapshots.

## 0.1.460

- Commit Telegram Music history pages and scan checkpoints directly from Rust into the account's SQLite repository.
- Resume interrupted scans from the saved cursor and publish completed Music channel scans atomically.
- Restore completed Music channel results from bounded Rust queries while retaining the downgrade snapshot.

## 0.1.459

- Execute Telegram Music history scans in Rust. Rust advances the audio and document filters and returns normalized track pages to the existing Library.
- Commit ordinary playback queue edits as small SQLite records. Recover edits after an interrupted exit and checkpoint the legacy queue on a clean close or account switch.

## 0.1.458

- Validate Telegram phone, code, password, email and QR sign-in commands in Rust against the active TDLib client's authorization state. Flutter still provides secure settings and displays the existing sign-in interface.
- Apply playback activity after selecting a Video collection page for static sorts. Progress sorts still rank using the playback activity.
- Ignore stale Telegram updates after an account switch while allowing the old client's close notification to finish cleanup.

## 0.1.457

- Dispatch managed TDLib requests directly from Rust, with bounded admission, priority for playback and authorization, deadlines, and cancellation of stale replies.
- Use the shared request broker in Flutter when the loaded core supports it. Verify binary media replies and client shutdown in the standalone C host.

## 0.1.456

- Restore shared preferences from the durable Rust store and import settings changed by older Auralis versions.
- Invalidate Telegram media leases, stream URLs and queued work on an account change.
- Schedule production streaming, preload, offline saving, artwork, metadata, lyrics and translation I/O through Rust job leases.
- Checkpoint the production sync journal in Rust after the compatibility save and use the checkpoint to preview Worker pages.

## 0.1.455

- Add a native application session for Library reads, Music queues, playback state and selected preferences.
- Coordinate Telegram request lifetimes and Listen Together timing in the Rust application session.
- Share sync-page reconciliation and provide a durable standalone replica with a non-Flutter C host.

## 0.1.454

- Restore large Music queues from shuffle in linear time while preserving duplicate track occurrences.
- Use shared Rust policy for Listen Together timing and ordinary online sync conflicts.

## 0.1.453

- Read small Library snapshot windows through the shared binary cursor.
- Discard stale Music cache and scan results when the Telegram account changes.
- Document the C ABI and the integration boundaries for future native interfaces.
- Build secondary SQLite indexes in bulk on a fresh media or catalogue cache.
- Share overlapping Video cache reads and release open readers before clearing the cache.

## 0.1.452

- Build Telegram Video playback sources on demand from a frozen queue order.
- Accelerate long enhanced LRC and QRC timing scans with the Rust core when available.

## 0.1.451

- Load saved Video playback order and provider matching evidence without sending the full collection to Flutter.
- Bulk-load first-use Video progress before building its temporary lookup index.

## 0.1.450

- Reuse a revision-scoped Video progress index and update affected collections when watching history changes.
- Write catalogue membership changes through the existing secondary index.

## 0.1.449

- Load saved Video catalogue posters and watched progress from lightweight SQLite pages.
- Resolve the collection for a selected video without restoring the other collections.

## 0.1.448

- Page saved Video collections from SQLite and load collection details as they are opened.
- Reduce the cost of writing a new Video catalogue cache while keeping the existing indexes and downgrade path.

## 0.1.447

- Search and sort saved Video collections directly in SQLite and load individual collection records for title matching.
- Recognize explicit episode batches and additional edition labels in Rust, and resolve franchise aliases from normalized title evidence.
- Validate playback byte ranges in Rust and finish saving offline media as soon as TDLib returns a complete file.

## 0.1.446

- Restore recently resolved Video collection indexes with their original provider matches and manual edits.
- Aggregate large Music Libraries by artist in the Rust worker and reuse their counts and rankings across searches.
- Transfer Telegram playback parts as binary data from the Rust TDLib worker. Keep the existing preload, retry, cancellation and range policies.
- Reclaim unused pages in newly created Library caches and add an opt-in native Spectrum analysis path.

## 0.1.445

- Restore cached Music and Video Libraries in bounded SQLite pages and retain recovery through earlier snapshot formats.
- Rank catalogue candidates and listening statistics in Rust and order large active Music collections in the background.
- Index and prune reconstructible artwork and provider caches with separate storage budgets.

## 0.1.444

- Use the Rust core to order large Music and Video Libraries, including watching progress and play counts.
- Recognize common release filenames and labelled captions in batches and resolve anime franchise and season relationships in Rust.
- Index Library snapshots in SQLite with partial reads and recovery through the existing snapshot formats.

## 0.1.443

- Introduce a shared Rust core for TDLib transport, large Video Library search, account-scoped Library snapshots, and plain LRC timing.
- Read existing Library snapshots after upgrading and retain the existing Telegram session and settings formats.
- Include and verify the Rust library in Android, Windows, and Apple Silicon builds.

## 0.1.442

- Restore backups that include the Library scroll direction and support older backups.
- Verify that signing out isolates the saved Library index and that Library tests wait for disk activity.

## 0.1.441

- Show three posters per row in Video Library and Browse on phones.
- Fix a video playback lint that caused strict static analysis to fail.

## 0.1.440

- Reopen saved Music and Video libraries from disk and refresh them on request.
- Choose vertical or horizontal Library scrolling in Settings and jump to either end after a long scroll.

## 0.1.439

- Set a Telegram proxy from the setup screen before sign-in. Enter a server, port, and secret, paste a link, or choose a public proxy.

## 0.1.438

- Set up Telegram MTProto proxies from the SoliSpirit verified list or a pasted link, and switch back to a direct connection from Accounts & sync.

## 0.1.437

- Center speed and seek badges above the play button, and align the side meters vertically with the playback controls.

## 0.1.436

- Group playback buttons in a single player bar, simplify the Controls button, and restyle seek, speed, volume, and brightness indicators.
- Wait for artwork decoding before cleaning up the Video Home widget test on Windows.

## 0.1.435

- Restore cached Video Home posters and thumbnails after restart, including Continue watching and Recently opened.

## 0.1.434

- Fix Apple Silicon installer packaging and check that the macOS build matches the release tag before selecting it for publication.

## 0.1.433

- Float the collapsed Video Library menu over the catalogue and reclaim the space above the posters.

## 0.1.432

- Add an Apple Silicon macOS installer with bundled Telegram and playback libraries.
- Store macOS credential encryption keys in the user's Keychain.

## 0.1.431

- Move large Video Library catalogue grouping, title matching and ordering to a dedicated isolate.
- Apply refresh changes to affected catalogue entries while keeping existing collections visible and retaining unaffected collection details.
- Reuse cached AniList relationships across channels and apply metadata changes in batches.
- Limit artwork memory use and offscreen decoding while keeping downloaded artwork cached on disk.

## 0.1.430

- Follow indirect AniList franchise relationships and retry transient lookup failures while retaining cached metadata.
- Keep renamed collections and custom artwork eligible for franchise grouping while respecting explicit splits and assignments.
- Keep the Video Library open during refresh, parse larger Telegram batches off the UI isolate, and reuse catalogue ordering and artwork.

## 0.1.429

- Restyle video controls with separate translucent transport buttons, a media details strip, and a more visible seek bar.

## 0.1.428

- Minimize the Mixed Media Library header as you scroll down and reopen it from the top-right menu.

## 0.1.427

- Simplify the Mixed Media Library header and open Uncategorized directly from the toolbar.

## 0.1.426

- Choose AniList, TMDB, or both metadata sources and an organization mode when selecting a video channel. Edit the saved choices from the Library’s channel organization button.

## 0.1.425

- Hide release tags such as [1080p BDRip] from Mixed Media episode titles when season metadata is unavailable.

## 0.1.424

- Select multiple episodes in Uncategorized and merge them into an existing or new collection.
- Group anime seasons, films, and specials using AniList titles and relationships, including franchises whose editions have different names.

## 0.1.423

- Group numbered episodes, compact season labels, and OVAs into their series in Mixed Media. Recognize bracketed series names when consecutive episodes confirm them, and keep numbered films individually selectable under their parent collection.

## 0.1.422

- Keep the Video Library responsive during reload. Prevent long release tags from stalling title parsing and group related titles after all Telegram pages arrive.

## 0.1.421

- Keep the Mixed Media Library poster grid steady while dragging or using the mouse wheel. Apply catalogue updates after scrolling settles and size poster decoding for the display.

## 0.1.420

- Group an anime's seasons and identifiable films and specials under one card in Mixed Media. Keep the seasons and editions selectable inside the card, and preserve unrelated titles and manual collections.

## 0.1.419

- Stop pull-down stretching in the What's new popup while keeping release notes scrollable and other popups unchanged.
- Sync existing and new artist merges and undo actions between devices on the same account.

## 0.1.418

- Use the same release-tag cleanup for video names, catalogue grouping, and metadata searches.

## 0.1.417

- See the changes from every release between your installed version and an available update.

## 0.1.416

- Drain background lyrics writes before removing their temporary test storage.
- Make Mixed Media playback and catalogue cleanup deterministic in widget tests while keeping real socket and offline artwork coverage.

## 0.1.415

- Open Mixed Media Library search with the same magnifying-glass button, search field, and Cancel controls as Browse.

## 0.1.414

- Use the same season and edition dropdown in Mixed Media and Single Series, with matching artwork, episodes, and playback queues.

## 0.1.413

- Group bare episode numbers and SP specials under their series in Mixed Media.
- Join automatic anime collections that share a confirmed AniList title or alias.

## 0.1.412

- Keep Mixed Media scrolling steady by preserving the poster grid during scrolls and applying title updates when scrolling stops.
- Match more anime using caption titles, alternate names, episode markers, and release years. Retry temporary lookup failures and let matching continue while artwork downloads.

## 0.1.411

- Move the Mixed Media channel name, search, shortcuts, media type, and sort controls into the Library header.

## 0.1.410

- Keep Mixed Media posters and Telegram thumbnails available in Video history after restarting, including offline.
- Recover artwork for existing history from saved metadata or the original Telegram thumbnail when available.

## 0.1.409

- Sync TMDB API tokens and removals with your other devices using the existing sync encryption passphrase.
- Refresh movie and TV metadata when a TMDB token is saved or received.

## 0.1.408

- Ignore leading list numbers in video titles, catalogue grouping and metadata searches.

## 0.1.407

- Give single-video movies larger artwork and playback details in the header, with video actions in the menu.
- Try an alternate catalogue when a confident movie or anime match lacks artwork, retry temporary download failures, and cache Telegram thumbnails for use when catalogue artwork is unavailable.

## 0.1.406

- Press and hold an Uncategorized video to open Find a title and assign the chosen title to that video.

## 0.1.405

- Use TMDB for movie and TV metadata, and keep AniList as the first source in automatic anime matching.
- Find movies and series by title, IMDb ID or link, or TMDB link. Set the TMDB API Read Access Token in Library settings.

## 0.1.404

- Give Library films the same detail layout as series, with a large poster, faded backdrop, metadata and playback controls.
- Cache catalogue posters and backdrops in the background and keep downloaded artwork available offline after restarting.

## 0.1.403

- Sort Mixed Media collections by either title direction, date added, release year, rating, video count, or watching progress.
- Use TMDB for movie metadata with a saved API Read Access Token. Movie-only searches skip the TV catalogue.

## 0.1.402

- Organize Telegram video channels automatically or choose Single Series or Mixed Media in the Library.
- Browse searchable poster collections with season and edition groups, watching progress, All Videos, and Uncategorized.
- Correct collection metadata, move videos, and split or merge collections. Manual edits sync individually across devices.

## 0.1.401

- Search TV series and films in one Cinemeta catalogue by title, IMDb ID, or IMDb link.

## 0.1.400

- Smooth the Windows transition between the mini-player and Now Playing by reusing a small blurred image and pausing updates to the hidden dock.

## 0.1.399

- Fix a static analysis lint in Telegram video preloading.

## 0.1.398

- Organize Settings into searchable groups shared by Music and Video, with direct access to player controls, both caches, accounts, and updates.
- Choose whether to preload the next video and reduce animations on this device.

## 0.1.397

- Keep recent Telegram video ranges on disk for resume after reopening Auralis.
- Preload about ten seconds of the next queued Telegram video as soon as the current player is ready, and retain completed preload bytes across app restarts.

## 0.1.396

- Use indexed lookups for sync uploads to avoid scanning an account’s entire library for each batch.
- Skip empty sync pulls and merge playback totals once per sync cycle.

## 0.1.395

- Highlight whole words in timed lyrics with a soft glow and lift, including lyrics that provide syllable timestamps.
- Compensate for Android media volume in Spectrum and Visualizer on supported outputs, and prevent volume adjustments from triggering song-driven preset changes.

## 0.1.394

- Play Telegram songs for your Listen Together room directly from the Library.
- Redesigned Listen Together with clearer playback, invitations and participant controls.

## 0.1.393

- Choose separate music and video history, statistics, library, visualizer and video settings sections when exporting a backup.
- Keep same-line lyric progress and artwork updates local to the components that need them.
- Reuse unchanged sync records, narrow matching Library searches and reduce Spectrum processing work.

## 0.1.392

- Start songs from the beginning when selected or reached in the queue. Resume the last played song from its saved position.

## 0.1.391

- Require both Listen Together delivery permissions before joining or creating a room, and a verified Telegram bot before creating one.
- Start a private Telegram bot chat as needed for song delivery, without adding the bot to the music channel.

## 0.1.390

- Open Resume and Listen Together from the shortcut cards below Your Mix on Music Home.
- Sign in to Telegram by scanning a QR code with an already signed-in phone.

## 0.1.389

- Play Listen Together songs through Telegram using existing access, temporary channel joins, or permitted bot forwarding.
- Configure and test a Telegram bot from Settings. Bot credentials are stored on the device.
- Keep synchronized playback and participant controls while removing audio transfers through the Worker.
- Keep offline music and video downloads on the device where they were saved.

## 0.1.388

- Open Listen Together from the Music Home header and scan room invitations in Auralis on Android.
- Require an Auralis account on the room’s Worker to join Listen Together.

## 0.1.387

- Merge music queues, hidden channels, video display settings, playlist artwork, and offline selections between devices.
- Sync encrypted Telegram login details and restore offline selections from Account & sync.

## 0.1.386

- Sync individual syllables and words to playback with progressive highlighting and accurate seeks.
- Find detailed timing online or import TTML, QRC, and enhanced LRC. Preserve timing when saving lyrics or reopening cached songs.

## 0.1.385

- Host or join Listen Together rooms with synchronized playback, shared queues and guest invitations.
- Share authorized Telegram music temporarily with room members and manage individual playback permissions.
- Upgrade an existing Auralis Worker from Account & sync and enable automatic updates on the deployment device.

## 0.1.384

- Accept regional Turso database URLs during Worker deployment.

## 0.1.383

- Merge library data automatically, at sign-in, and when you select Sync now.
- Keep offline edits, sync intentional deletions, and deduplicate Listening and Watching Stats.
- Sync DeepL API keys with a separate encryption passphrase.

## 0.1.382

- Set up a self-hosted Cloudflare Worker and Turso database from Account & sync.
- Check Worker readiness and create the first owner account. Library sync is still in development.

## 0.1.381

- Account & sync now shows an upcoming feature page.
- Keep your library, playback activity, and backups available on this device.

## 0.1.380

- Let administrators use a verified custom domain for their existing Sync Worker.
- Keep the same account, local sync history and automatic Worker updates when switching domains.

## 0.1.379

- Update the linked Worker through Cloudflare when its public URL is unavailable.
- Preserve the Worker’s database, account storage and secrets during automatic updates.
- Show deployment errors and let owners retry automatic updates from Deploy Database.

## 0.1.378

- Keep video resume bytes when the cache is still writing the video header.

## 0.1.377

- Retry transient Cloudflare connection failures during read-only Worker checks.
- Show specific deployment connection and access errors.

## 0.1.376

- Show automatic Worker update progress and make deployment controls available when the operation finishes.
- Keep Worker update checks connected during library sync retries.

## 0.1.375

- Keep Listen Together room requests connected when background sync retries.
- Show specific connection and Worker errors when a room cannot open.

## 0.1.374

- Let guests join Listen Together without an Auralis account and let signed-in participants share playback controls.
- Share Listen Together rooms using an invite link or QR code.
- Fix encrypted DeepL key sync when switching accounts and remove the informational sync card.

## 0.1.371

- Redesign Listen Together with distinct create, join, and active room layouts.

## 0.1.370

- Check the selected Cloudflare Worker before generating a JWT secret, even when another Worker is already linked.

## 0.1.369

- Deploy the bundled Sync Worker from the owner’s Auralis app after each app update.

## 0.1.368

- Move Resume music into the Music Home header.

## 0.1.367

- Remove Geiss - Spiral Artifact from the Visualizer picker and rotation.

## 0.1.366

- Move Listen Together into the Music Home header on Android and Windows.
- Show notices at the top and animate dialogs downward into view.
- Identify Workers that lack encrypted DeepL key sync and retry queued changes after an update.

## 0.1.365

- Close the Telegram video stream cleanly when leaving the player during startup or playback.
- Fit all lyrics options in a shorter desktop menu.

## 0.1.364

- Fix the analyzer lint for optional media IDs in the lyrics cache.

## 0.1.363

- Remove obsolete design references from project documentation, release notes, and test fixtures.

## 0.1.362

- Report lyrics saved to disk accurately during Library refresh and retry failed writes using synced lyrics.
- Refresh cached lyrics when the Telegram audio file changes, while retaining imported lyrics and user edits.
- Keep Watching Stats consistent across date ranges when clearing Telegram activity.

## 0.1.361

- Add the missing description to the Find word timing menu item and fix analyzer warnings in lyrics, playback, and sync.

## 0.1.360

- Play music and videos from Telegram channels and Auralis-managed Telegram downloads.
- Remove device media opening, Android video sharing and external audio attachments.
- List downloaded Telegram tracks and videos on Home for offline playback.

## 0.1.359

- Merge artist names in Library and undo merges without rewriting songs or listening history.
- Highlight native word and syllable timing in lyrics, with line timing as a fallback.
- Create and join Listen Together rooms to follow the host’s Telegram music queue and playback.
- Add optional AutoMix preloading and crossfades for compatible local or downloaded tracks.
- Discover new Telegram channels on chat-list updates and improve the contrast of the previous and next video controls.

## 0.1.358

- Give Spectrum an opaque backdrop, full palette colors, and more headroom for loud passages.
- Brighten Visualizer midtones and keep preset transitions visible while limiting highlights.
- Capture Android audio more frequently and make short musical attacks easier to see in both views.

## 0.1.357

- Sync DeepL keys and usage automatically after Auralis sign-in, with background migration from existing linked devices.
- Resume Telegram device linking after an app restart while the sign-in authorization is valid.
- Sync saved lyrics and reuse translations across devices, including matching copies of local audio files.

## 0.1.356

- Remove the sort button from Recently played and display the latest plays first.

## 0.1.355

- Let video playback close promptly while a local file or Telegram source is being identified.
- Serialize video audio handoffs so replay cannot compete with an interrupted song resuming.
- Make video playback tests deterministic on Windows and run the CPU workload benchmark in the default suite.

## 0.1.354

- Track the current song more closely in Spectrum and Visualizer, with isolated music capture where supported and a faster response to changes in frequency and level.
- Drop outdated audio frames and reset the analysis when seeking.

## 0.1.353

- Share portable settings, Telegram media progress, lyrics, playlist photos, artwork associations, and offline download records across devices.
- Add encrypted DeepL key and usage sync, connected device management, and Watching Stats date ranges.
- Match copies of local videos by media fingerprints to share position and watched status.

## 0.1.351

- Rename Lyrics & artwork to Lyrics management.
- Align recovery cards, item details, selectors, and player notices across Music and Video.
- Keep synced lyrics sharp while reading manually and give playback controls more space at large text sizes.

## 0.1.350

- Redesign Music and Video Settings with shared headers, compact cards, and responsive control layouts.
- Carry the same design into playback and visualizer controls, lyrics and DeepL, account and sync, storage, backups, activity, updates, setup, and licenses.
- Keep preferences and settings actions intact and restore scroll position when returning to a section.

## 0.1.349

- Prevent bright feedback from washing out the FractalDrop visualizer preset.
- Refresh the README with current playback, lyrics, video, sync, and setup features.

## 0.1.348

- Translate short Japanese lyric fragments and keep single English words such as “surviving” in place.

## 0.1.347

- Keep English phrases in mixed Japanese lyrics and translate the Japanese text at its original timestamp.
- Reuse valid cached translations and retry Japanese fragments echoed by a translator.

## 0.1.346

- Optionally change the song title and artist when updating a Telegram song with lyrics.

## 0.1.345

- Shorten the Video Library edition selector label to Special.

## 0.1.344

- Choose source and target lyrics languages in a centered, searchable dialog with 119 language options.

## 0.1.343

- Skip automatic translation when reopening an audio file edited by Auralis.
- Clean up duplicate English translations already saved at the same timestamp.

## 0.1.342

- Open the current Video Library poster in a larger, uncropped preview by clicking or tapping it.

## 0.1.341

- Reduce bright flashes across all Visualizer presets and Spectrum styles while preserving darker detail.
- Look up missing lyrics in more Japanese catalogs and keep available line timing and source attribution.

## 0.1.340

- Reuse translations already embedded in a song and only send lyric lines that still need a translation.
- Keep the embedded translation when reopening a song updated on Telegram.

## 0.1.339

- Unify app dialogs with centered layouts, artwork-themed surfaces and shared motion across Music and Video.
- Give media actions, video controls, metadata pickers, backup actions and text selection menus consistent option cards.
- Keep dialog actions reachable when the keyboard is open or the window is small, and prevent overlapping dialogs without delaying the selected action.

## 0.1.338

- Keep tiny Telegram previews out of the main Now Playing and Lyrics covers, and show available artwork while the app checks for a sharper embedded cover.
- Fix the Telegram request used to update an existing song post with embedded lyrics.

## 0.1.337

- Start fetching missing opening bytes during Telegram episode handoff so the decoder can reuse the transfer when it opens the next episode.

## 0.1.336

- Remove the full-width background behind the bottom video player controls.

## 0.1.335

- Start eligible next-episode preloads when playback resumes or buffering clears, even if the playback position has not changed.
- Correct the autoplay regression test to use the player's normalized local path.

## 0.1.334

- Preload about 10 seconds of the next Telegram episode once playback reaches 80%.

## 0.1.333

- Keep video player controls hidden until the first tap when opening a video or autoplaying the next episode.

## 0.1.332

- Remove the full-width background behind the top video player controls.

## 0.1.331

- Keep the side launcher compact in short video players so it leaves room for brightness and volume gestures.
- Show the current edition’s poster or placeholder when switching titles and keep missing banners visually neutral.

## 0.1.330

- Keep the video Controls drawer focused on speed, skip segments, repeat, sleep timer, and Android picture-in-picture.

## 0.1.329

- Open Chapters and bookmarks from the video title. Press and hold the title to add a bookmark.

## 0.1.328

- Redesign the video player’s top bar, playback dock, and side launcher with grouped controls and a clearer timeline.

## 0.1.327

- Show placeholder artwork for video editions and titles when their poster is missing or unavailable.
- Remove more filename release tags, including shorthand source, audio, subtitle, and resolution labels, from video display titles.

## 0.1.326

- Use compact playlist rows with smaller covers and inline actions in Music Library.

## 0.1.325

- Reuse Music Library sort and search results and merge overlapping refreshes for the same Telegram channels.
- Reuse video edition lists and timeline markers, and reduce repeated text layout in synchronized lyrics.
- Reduce Spectrum and Visualizer waveform processing and reuse native capture buffers on Android and Windows.
- Run independent startup tasks together and move large cached translation decoding off the UI isolate.

## 0.1.324

- Give dropdowns and choice dialogs compact individual cards with an accent and checkmark for the current selection.
- Keep large option lists scrollable and render their cards as needed.

## 0.1.323

- Redesign the Video Library title picker with a compact source menu, clearer poster cards, and search controls that stay visible while scrolling.

## 0.1.322

- Choose seasons, movies, and other videos from a compact dropdown in the Video Library.

## 0.1.321

- Label the movie selector Movie, with numbers when several movies are available.
- Give each Video History entry its own card.

## 0.1.320

- Use compact Video labels for movie choices in the Library while keeping full titles in the details panel.

## 0.1.319

- Recognize more anime release filenames and match movies, specials, and other editions across related seasons automatically.

## 0.1.318

- Show every channel from Video Browse on Home. The desktop list scrolls within the height of the featured card.

## 0.1.317

- Rename the All videos collection in Video mode to Library.

## 0.1.316

- Open the first season or edition by default in the Video Library selector. Show an Other videos option for files without a recognized edition.

## 0.1.315

- Redesign DeepL API key settings with a centered layout, a clear setup action, and separate account quota and device usage sections.

## 0.1.314

- Choose a season, movie, OVA, ONA, or special from the Video Library information panel when a channel contains multiple editions.
- Show the selected edition’s catalogue details and artwork when available, and keep its playback queue within that edition.

## 0.1.313

- Match Mahouka S1 filenames to the saved first season of The Irregular at Magic High School so episode cards use the full title and season poster.

## 0.1.312

- Use the same individual song cards across All songs, artist pages, Favorites, playlists, and Recently played in Music Library.

## 0.1.311

- Keep lyrics already in the target language and send only the text that needs translation to Google Translate, MyMemory, and DeepL API.
- Reuse repeated lines and cached translations, resume incomplete work, and preserve lyric timestamps.
- Copy only text that needs translation to DeepL in the browser and match the pasted result to the original lyrics.
- Show submitted characters and successful translations for each provider and DeepL API key.

## 0.1.310

- Give Music Home a full-width mix banner, clearer playback buttons, and aligned Daily Mix, recent tracks, and listening stats on desktop.
- Reuse the daily shuffle until the date or library changes, and decode Home cover art at the size it needs for the screen.
- Fix the Windows test for updating lyrics in an existing Telegram post by checking the native file path.

## 0.1.309

- Place the track and artist ranking controls side by side in wide Listening stats layouts and give them room to wrap on smaller screens.
- Start Library’s Most played sort at the top and show each song’s recorded play count.
- Group artist names consistently across both rankings and clarify when the dated timeline differs from the all-time totals.

## 0.1.308

- Add DeepL API Free to the in-app lyrics translators, with the DeepL browser shortcut still available.
- Manage up to 10 labeled DeepL API Free keys and view account quotas and device usage in Lyrics & translation settings.

## 0.1.307

- Open the DeepL translator directly after copying lyrics.
- Protect Telegram song downloads while embedding lyrics and show which step failed when an update cannot finish.

## 0.1.306

- Open preloaded Telegram episodes without waiting for unrelated buffer cleanup or stopping the decoder twice.
- Keep the series poster from flashing during short episode switches.

## 0.1.305

- Give every track in All songs its own compact card on mobile and desktop.

## 0.1.304

- Group the video player's central playback controls in a compact capsule with a clearer play and pause button.

## 0.1.303

- Show the matched AniList poster in the Your channels chips on Video Home.

## 0.1.302

- Recognize dotted Telegram uploader tags such as [T4TSA.cc] and use the matched season poster and episode title for those MKV files.

## 0.1.301

- Recover episode titles and AniList posters from unrecognized Telegram uploader tags when the saved series and episode count confirm the match.

## 0.1.300

- Use the same saved AniList match for the Library series header and episode cards.
- Fix Yamada Season 1 posters and episode labels when saved title metadata lacks the romaji alias or a Telegram uploader tag contains invisible formatting.

## 0.1.299

- Recognize episode numbers in uploader-tagged filenames and reuse the identified AniList poster on episode cards while season details load.
- Recognize the verified first TV season of Yamada-kun to 7-nin no Majo from the saved AniList entry.

## 0.1.298

- Use season-matched AniList cover artwork for video episodes and a neutral placeholder when the edition is uncertain.
- Standardize identified episodes as Anime Name - S01E01 across Video Mode and cache the AniList edition metadata.

## 0.1.297

- Keep Telegram music streaming through temporary read failures and resume interrupted downloads from the first missing byte.

## 0.1.296

- Clean up video episode titles and normalize season and episode numbers across Video Home, Library, History, and the player.
- Use identified series names for episode-only filenames and sort Video Library naturally by display title.

## 0.1.295

- Redesign Video Home with a poster, blurred artwork, and a Resume button beside the playback progress.
- Share the Music Home wordmark and open watch history from Video Library.

## 0.1.294

- Give Video Home artwork a landscape frame on phones and show the episode thumbnail when available.

## 0.1.293

- Reduce frame drops in Spectrum and Visualizer on Android by adapting drawing resolution and sharing mono audio analysis.

## 0.1.292

- Give Continue watching a clearer progress display with the saved position and total runtime.
- Restore episode thumbnails for Recently opened and use series art when an episode has no preview.

## 0.1.291

- Remove the vertical seam where series artwork fades into the desktop Video Library header.

## 0.1.290

- Reduce Telegram requests during video streaming and decode smaller images for episode and watch history lists.

## 0.1.289

- Improve desktop layouts for Music and Video Home, Browse, Library, and Settings.
- Show series details beside the artwork and display more episodes and songs per row on wide windows.

## 0.1.288

- Load release notes in What changed before installing an update, including when the GitHub API is unavailable.

## 0.1.287

- Use the same Library header in Music and Video. Tap the collection shortcuts or swipe between collections.

## 0.1.286

- Swipe the music mini-player sideways to dismiss the playback queue. Tap Undo to restore the queue at the same song and position.

## 0.1.285

- Refresh the Music Library header with a themed vinyl design and shortcuts to every collection.
- Group Sort, Search, and Settings in the Library toolbar.

## 0.1.284

- Show the available episode thumbnail while a Telegram video opens or resumes.
- Keep adjacent cached video bytes together so reopening can reuse more of the stream.

## 0.1.283

- Swipe vertically on the left for Android brightness and on the right for volume. The compact meter appears on the opposite side and fades after release.
- Use horizontal swipes for seeking.

## 0.1.282

- On Android, swipe right for brightness on the left or swipe left for volume on the right.

## 0.1.281

- Reuse cached Telegram video ranges after reopening Auralis for faster resume playback.

## 0.1.280

- Redesign Video Home with a cinematic featured video, playback progress, and artwork shelves for recently opened videos and channels.
- Open watch history directly from Video Home.

## 0.1.279

- Remove Anime4K from video playback and drop its bundled shaders.

## 0.1.278

- Browse Music and Video channels with redesigned headers that show channel counts.
- Show the series poster in Video Library when an episode thumbnail is unavailable.

## 0.1.277

- Open video speed, audio, subtitle, and queue controls in bottom sheets. Use the side drawer for direct access to player tools.
- Adjust playback speed in 0.05× steps, save a default speed, and control audio pitch correction.
- Select external audio, adjust audio output, and switch the playing queue between list and grid views.

## 0.1.276

- Save video positions on pause, exit and episode changes, including videos already marked watched.
- Reuse recent Telegram video ranges for faster resume, with automatic eviction and streaming fallback.
- Preload the next episode in playback order and pause background transfers when the current player buffers.

## 0.1.275

- Match Watching stats to the Listening stats dashboard and show Telegram and on-device activity.
- Use a more compact Browse header and a themed channel search button in both modes.
- Recover settings writes from stale temporary files and clear save notices after a successful retry.

## 0.1.274

- Sync watch time and video play counts across devices signed in to the same Auralis account.

## 0.1.273

- Match Listening stats and Music Library’s Most played ranking by play count, with a listening-time ranking available in stats.

## 0.1.272

- Open Watching stats from Video mode to see watch time, plays and videos marked watched.

## 0.1.271

- Keep Music Library collection names fully visible on narrow screens.
- Show the number of songs on each artist card.
- Show channels in Browse only after finding audio or video for the active mode.

## 0.1.270

- Keep Artists in a grid and use Sort Library to order the artist cards and their songs.

## 0.1.269

- Use the channel card grid as the only layout in Music Browse.
- Open Music Library search from a magnifying-glass button in the toolbar.

## 0.1.268

- Show channels with audio in Music Browse and channels with video in Video Browse.

## 0.1.267

- Align the Download and Install buttons with the App updates card on narrow screens.

## 0.1.266

- Hide channels without videos in Music Browse and channels without music in Video Browse.
- Press and hold a channel in Music Browse to delete it from Auralis Music on this device.

## 0.1.265

- Pull down to refresh Music Browse in the grid and list layouts.

## 0.1.264

- Open channel search from a magnifying-glass icon in the top-right corner of Browse in Video and Music modes.

## 0.1.263

- Remove the Video Library collection dropdown and move the content up below the page indicators.

## 0.1.262

- Use the available desktop width on Music Home and Browse and on Video Home, Browse and Library.

## 0.1.261

- Keep the poster grid as the only channel layout in Video Browse.

## 0.1.260

- Remove the sort button from the Video Library toolbar and default videos to Title (A–Z) when no video sort preference is saved.

## 0.1.259

- Remove the Offline collection and the three-dot toolbar menu from Music Library.

## 0.1.258

- Move the Video Library toolbar higher on desktop and bring the details panel closer to it.

## 0.1.257

- Open the metadata source selector in a scrollable dialog and fit the title search to its results.
- Press and hold a channel in Video Browse to delete it from Auralis Video on this device.
- Move the Video Library controls and artwork higher on phones and tighten the spacing around the page indicators.

## 0.1.256

- Replace the Video Browse refresh buttons with pull-to-refresh on the channel grid, list, and episode list.

## 0.1.255

- Redesign Video Browse with a responsive poster grid, an optional list view, and a Recently opened channel filter.
- Use saved title posters when available and Telegram channel photos as a fallback.

## 0.1.254

- Make the Video Library selector smaller and remove the Offline collection.
- Remove the repeated channel name and channel video count from the details card. Find metadata attribution under Change title.

## 0.1.253

- Remove video playlists and the Snapshots gallery from Video mode.
- Save captured PNG frames directly to the Snapshots folder in Downloads.

## 0.1.252

- Redesign Video History as a plain list grouped by local calendar date, with poster artwork, episode numbers, playback times and saved resume positions.
- Use identified channel titles and posters when available, with video artwork as a fallback.
- Keep watched toggles and direct delete buttons beside each entry. Hold a row for its other video actions.

## 0.1.251

- Remove the Video Library toolbar's three-dot menu.
- Make the video collection selector shorter with smaller text, padding and dropdown so the All videos label fits on phones.

## 0.1.250

- Remove the remaining Open video files folder shortcut from Video Home.

## 0.1.249

- Remove search fields from Video Library All videos and Playlists while keeping channel search in Browse and manual metadata title selection.

## 0.1.248

- Remove the On this device libraries, source switches and folder management from Music and Video. Retire old source preferences without deleting media files.
- Keep seek-bar animation in the paint layer and suspend hidden player animations, without reducing visual quality or the selected frame rates.
- Use structural playback updates in Video and the visualizer, and refresh Home statistics on whole-second changes while retaining every original playback event.
- Encode large settings histories away from the UI isolate, skip identical disk writes, and avoid reapplying unchanged sync responses.
- Reduce temporary memory used by downloaded channel artwork and large metadata responses.

## 0.1.247

- Fix Library controls remaining visible above the keyboard in Music and Video for both Telegram and On this device.
- Add channel title identification with AniList, TVmaze and Wikipedia, conservative matching, manual title selection and persistent metadata and artwork caches.
- Show channel posters, banners, expandable synopses, genres and available title details above the existing video list without changing Telegram playback, watched status or resume progress.

## 0.1.246

- Remove an unused import that caused Flutter analysis to fail in CI.

## 0.1.245

- Share the Library layout, search, collection menu, and sorting controls between Telegram and On this device in Music and Video. Each source retains its own content and search state.

## 0.1.244

- Preserve library scroll position when the playback dock appears or a pull-to-refresh updates the view.
- Keep imported lyrics safe from pending lookups and stop provider fallback when the lyrics repository closes.

## 0.1.243

- Keep Telegram and On this device libraries loaded when switching sources. Pull down to refresh the active library.
- Enable embedded and online lyrics, Favorites, and Listening Stats for local music.
- Fix a test timeout in the offline video download progress check.

## 0.1.242

- Show download progress along the bottom of video rows. An Offline badge marks videos saved for offline playback.

## 0.1.241

- Swipe vertically on the left to adjust Android brightness and on the right to adjust volume. Brightness feedback appears on the left and volume feedback appears on the right.
- Show brightness and volume with compact vertical meters and live percentages.

## 0.1.240

- Add a haptic pulse when pressing and holding the video to boost playback speed.

## 0.1.239

- Tap the video playback speed button to toggle between 1× and 2×. Press and hold it to open the speed picker.

## 0.1.238

- Save Telegram songs and videos for offline playback. Find downloaded media in the Offline collection in each library.
- Preload a bounded starting range for the next queued Telegram video once the current video is playing smoothly. The range targets about ten seconds, based on the next video’s average bitrate.

## 0.1.237

- Make the lyrics options popup more compact with tighter rows and grouped actions while retaining every option and its description.

## 0.1.236

- Fix the Windows CI smoke check by keeping saved media folder data independent of the Flutter folder picker.

## 0.1.235

- Open the same Video Playlists, History, and Snapshots from either Telegram or On this device. The local Library also offers Folders.

## 0.1.234

- Choose which folders appear in On this device on Android and Windows. Music and Video browse the selected folders and their subfolders.
- Manage saved folders from the local Library menu. Android remembers access to the folders you choose.

## 0.1.233

- Switch between Telegram and On this device with one compact button in the Music and Video Library headers.
- Match local music and video to the Telegram Library layout, with shared search and media rows.

## 0.1.232

- Browse MediaStore audio and video on Android or add recursive media folders on Windows. The Music and Video libraries remember their Telegram and On this device selections independently.
- Search and sort local songs, albums, artists, genres, folders and videos. Play the displayed list in order with the existing players, and see video running times and watched and resume status in the local library.
- Keep local media information on the device, with Android access management and refresh controls for both platforms.

## 0.1.231

- Redesign Video Home with Continue watching, an Open video files shortcut, channel access and recent videos from Telegram and this device.
- Show durations in Video Library and Info. Read missing runtimes from supported video headers and remember durations discovered during playback.

## 0.1.230

- Dismiss Skip Intro and Skip Opening prompts after 15 seconds. The prompt returns if you leave the segment and seek back into it.

## 0.1.229

- Restore the Android video surface after it is reclaimed in the background. Resume from the current position and reopen a stalled stream without restarting the app.
- Mark videos watched at 85% and keep resume positions independently, including for watched videos.
- Sort season and episode numbers numerically in the Video Library Title (A–Z) order, including mixed leading zeros.
- Match the Settings & diagnostics page to the compact Settings rows.
- Manage Music and Video caches separately. Review usage and delete individual entries, categories or all available entries.

## 0.1.228

- Add Most played to Music Library sorting and Music settings, using recorded play counts with stable title/ID ties and independent Video sorting.
- Reduce video progress rebuilds, collection swipe rebuilds, lyric parsing work and Home listening-history sorting without changing effects or animation timing.
- Separate Android system-control progress updates from queue and artwork work, decode large settings and sync replies in a background isolate, and reduce sync response buffer allocations.
- Keep video control bars across the full player window, including black side bars, while preserving video aspect ratio and safe insets.
- Add pasted DeepL or other translations alongside original lyrics and optionally export both in MP3, FLAC and M4A metadata without re-encoding audio.
- Customize individual video gestures, seek zones, swipe and zoom sensitivity, temporary speed and control timing in Video settings. Preserve locked skip access and provide a Show controls fallback.

## 0.1.227

- Show video skip buttons automatically for timed intro/opening, OP, ED/ending, outro and other marked chapters, without needing to import those chapters first.
- Keep the skip button usable while video controls are locked or hidden. Skipping preserves the lock and play/pause state.
- Prefer saved/manual or AniSkip ranges over overlapping chapter timings, retain post-credit scenes, and avoid guessing sections in videos without timing metadata.

## 0.1.226

- Keep the Visualizer visible through quiet passages and compensate for desktop listening-volume changes.
- Preserve Windows output samples at full precision so quiet music still drives beats and energy.
- Prevent listening-volume adjustments from being treated as song section changes.

## 0.1.225

- Restore Visualizer response to quiet beats and energy changes in imported presets.
- Drive added motion from bass, midrange and treble attacks, and prevent held notes from producing repeated false beats.
- Let quiet passages recover their beat sensitivity quickly after louder sections.

## 0.1.224

- Remember audio track, subtitles, volume and brightness for each Telegram video channel.
- Release video and music playback files after use and retain only lyrics and cover art in the music cache.

## 0.1.223

- Keep playback controls available during recoverable decoder errors and show Retry when the video actually aborts.

## 0.1.222

- Remove Visualizer presets with no authored beat response and ProjectM presets with consistently broken warp geometry.
- Use the curated catalogue in both the preset picker and the persistent shuffle.

## 0.1.221

- Adapt Windows Visualizer resolution under rendering pressure and recover the full drawing size when there is enough headroom.
- Use fresh Windows loopback samples and let the renderer release its reaction between audio packets.

## 0.1.220

- Reduce desktop Now Playing transition stutter by reusing a small asynchronously blurred image of the origin page while the card moves.
- Keep transition preview controls at a stable layout size while expanding and collapsing the mini-player.

## 0.1.219

- Add the compatible MilkDrop presets from the supplied ProjectM Add on Presets 2.0 pack. Load preset pages on demand and make the full catalogue searchable.
- Save the shuffled preset rotation across tracks and restarts. Keep song-driven transitions and vary the animation with the music.

## 0.1.218

- Use sustained changes in loudness, tone, or rhythm to switch Visualizer presets in Song-driven mode. Individual beats continue to animate the current preset.
- Use gentler crossfades when Song-driven motion changes scenes.

## 0.1.217

- In Song-driven motion, cycle presets on detected musical accents. Show the Change every setting only for timed cycling.

## 0.1.216

- Reduce Android Spectrum drawing and adaptive Visualizer rendering costs. Add 10 Spectrum styles, 10 palettes, six frame limits and compact settings dialogs.
- Vary automatic Visualizer presets by song and avoid reusing presets within a cycle. Hide visual expansion controls on phones and add rounded floating music controls on Android and Windows.
- Save MP3, FLAC and M4A songs with the selected lyrics embedded and optionally update an editable Telegram post.
- Use an explicit Japanese language code in MyMemory and recover translations that lose lyric line breaks.

## 0.1.215

- Make song response visible across all animated presets with bass-onset movement and smooth energy-driven visibility, rather than relying only on each preset's equations. Keep original preset appearance available through the Song-driven motion setting.
- Detect positive spectral attacks even when overall loudness stays nearly constant, and map normal music levels into the useful preset-energy range without amplifying playback or waveform samples.
- Preserve all presets, Spectrum, Lyrics, artwork effects, playback controls, Windows focus behavior and the UI lag fixes.

## 0.1.214

- Preserve Android output loudness instead of normalizing quiet and loud passages to similar waveform levels.
- Drive animated preset bass, mid and treble values from measured song energy and band transients, with silence/stale-input release. Remove artificial waveform gain and retain all presets, phone optimizations and Windows focus behavior.
- Test the pinned Butterchurn audio pipeline and preset energy values for sustained quiet/loud contrast, independent frequency bands and silence, rather than only checking that samples reach the renderer.
- Keep playback progress, lyric following and live listening stats local instead of rebuilding the library, artwork and app shell on every audio tick.
- Avoid synchronous page-image capture during Windows mini-player expansion/collapse while retaining the origin blur, spring transition, artwork effects, reading/scroll state and every control.

## 0.1.213

- Render Spectrum at full display resolution and give animated visualizers native-DPI drawing buffers instead of stretching half-resolution or 960-pixel output.
- Start visualizers automatically when their panel is selected, without an extra Enable button. Keep Lyrics as the default, respect Android system permission, and retain all pause, visibility and reduced-motion protections.
- Reduce phone visualizer overhead with lazy engine/preset startup, cached FFT tables, renderer reuse, backpressure and bounded audio reads. Adapt animated pixel work under frame pressure without removing presets, frame limits or full-resolution Spectrum.
- Follow real song transients more closely with faster Spectrum attack, headroom-limited animated beat emphasis and beat-aware preset cycling, without changing playback or generating a fixed beat clock.
- Keep Windows Spectrum and Visualizer running behind other apps instead of stopping on focus loss. Still stop when Auralis is minimized/hidden, covered by an in-app page or dialog, paused or using reduced motion; retain Android background protections.

## 0.1.212

- Make Spectrum fill its panel at every pixel density, size the animated visualizer canvas to the panel's aspect ratio, and refresh both renderers when resizing or switching modes.
- Center the Lyrics/Spectrum/Visualizer selector, visualizer controls and wrapped preset titles while keeping Lyrics, artwork and playback controls intact.

## 0.1.211

- Fix Windows visualizer compilation by avoiding a PCM variable name reserved by Windows SDK RPC headers.

## 0.1.210

- Keep Lyrics import and paste actions ahead of the longer help text so taller fallback fonts do not push them below the visible content panel.

## 0.1.209

- Add offline Spectrum and Butterchurn visualizer panels on Android and Windows alongside the redesigned Lyrics page, which remains the default.
- Add spectrum styles, colors and frame limits, 99 bundled visualizer presets with search and cycling, and an expanded panel that retains playback controls.
- Make local output-audio analysis opt-in and stop it when paused, buffering, covered, unfocused, backgrounded or using reduced motion. Android requests its required audio permission; no microphone is opened and no audio is recorded or uploaded.

## 0.1.208

- Give Lyrics a split artwork and lyric layout on desktop, a compact phone header, centered lyric lines, and a full-width playback bar.

## 0.1.207

- Give music more time to buffer at startup and keep repeated selections and stale completion events from restarting an opening song.
- Resume music at the same position when Android restores temporary audio focus or when an Auralis video finishes or closes.

## 0.1.206

- Make the Video History and Snapshots banners more compact, remove their search bars, and tighten History episode cards while keeping their playback status and actions.

## 0.1.205

- Remove unused Music history, transition, lyrics and sync code, and discard outdated delivery instructions.

## 0.1.204

- Keep a pending Music playlist photo selection open when sync refreshes an unchanged playlist.
- Show the 1,000-video playlist limit when an addition would exceed it, and preserve the existing playlist.
- Stop retrying the same sync page when a Worker reports more data without advancing its cursor. Keep local changes queued for the next sync.

## 0.1.203

- Keep separate limits for local and Telegram video resume points so watching videos from one source does not displace saved progress from the other.

## 0.1.202

- Keep loaded music and channel counts if a channel-selection change cannot be saved, and reload the Music Library when Telegram reconnects during a channel-selection save.

## 0.1.201

- Keep a song selected manually when the previous song finishes at the same time, and prevent a pending song from starting after Stop.
- Refresh the playback position immediately after seeking from Android system media controls, including short jumps.

## 0.1.200

- Avoid a potential Android rendering crash when opening Now Playing by animating over the live page without capturing or blurring it.

## 0.1.199

- Buffer Telegram music before playback begins to avoid a short burst of audio followed by a gap when starting or switching songs.

## 0.1.198

- Refresh Video Settings & diagnostics with responsive action cards, descriptive groups, rounded pop-ups, clearer player/layout controls and dedicated configuration/custom-command editors. Replace inactive diagnostics rows with guidance; keep working diagnostics inside the video player and refresh playback information and console surfaces.
- Remove the Settings search box in Music and Video. Keep categories directly accessible without changing library, channel or lyrics searches.
- Refresh Listening stats with a new overview, clearer metric cards, timeline highlights, rankings and listening habits. Preserve period filters, chart/ranking switches, saved listening data, and separate backup/restore actions.

## 0.1.197

- Make Song name and Artist editable in the Music Search lyrics by dialog, prefilled from the current track. Search either field with its search button or the keyboard Search action, including tracks with missing metadata. Keep edits search-only, preserve lyrics until a match is chosen, and discard outdated results after editing or switching songs. Keep the covered player layout stable while the dialog handles the keyboard on compact screens.
- Auto-detect lyric languages for translation to English, including Latin and non-Latin scripts, with Google Translate or MyMemory. Keep original text, timestamps, provider choices, fallback and the optional English-to-Japanese direction. Update DeepL to detect the source language too, and keep new translations separate from old Japanese-only caches. Provider language support and free-service limits still apply.

## 0.1.196

- Remove the Clear history button from Music's Recently played collection. Preserve saved listening history, browsing, search and playback; leave Video history controls unchanged.
- Keep Music and Video Library sort choices independent in their sort menus and Settings. Preserve the previous shared choice on upgrade, then save Video sorting with its separate device-local settings without changing Music backups or Worker Sync.

## 0.1.195

- Keep the Android and Windows screen awake while the Music Lyrics page is visible and focused, including paused playback, Static lyrics and loading/empty states. Restore normal timeout on leaving Lyrics, covering the page, minimizing or switching away. Share reference-counted ownership with video playback so neither releases the other's wake lock.

## 0.1.194

- Reduce mini-player opening work by snapshotting the existing page instead of building a duplicate Home or Library tree for the transition blur. Cache the bounded blur once per snapshot, reuse it across animation frames, and release transition textures when fully expanded or returned. Keep the same expansion timing, gestures, reduced-motion behavior and uninterrupted playback.

## 0.1.193

- Use the same playlist card layout, spacing, artwork and menus in Music and Video. Add Change playlist photo and Reset photo, with bounded device-local image copies, rename support and safe cancellation/error handling.
- Add gentle vertical scroll elasticity and spring press feedback to suitable buttons and cards. Respect reduced-motion accessibility settings; preserve precise horizontal paging, seeking, sliders and video reordering.
- Refresh the README for current Music/Video workflows, playlist photos, motion behavior, sync boundaries and feature limits.

## 0.1.192

- Match Music Playlists to the rest of the app with rounded artwork cards, song counts, empty states and a prominent Create playlist action. Keep playlist search, editing and saved song order.
- Give Video Playlists, History and Snapshots the same rounded search-and-content panel as All videos. Keep separate section filters, existing cards and actions, original playback queue indices and unfiltered playlist reordering.

## 0.1.191

- Remove song-row duration labels from Music lists and the separate add-to-queue shortcut from Daily Mix. Keep the three-dot Options / Info menu, its queue actions, duration details and existing playback behavior.

## 0.1.190

- Fix CI hangs in the video History thumbnail and combined music Library widget tests. Wait for the cache refresh summary before checking saved artwork and lyrics.

## 0.1.189

- Load full Telegram thumbnails for video History, including entries saved before restarting. Release completed streaming reads throughout playback to prevent memory from growing with the amount streamed.

## 0.1.188

- Keep video controls in place when the first picture appears. Hide the Android status and navigation bars during full-player playback, with an edge swipe to reveal them temporarily.

## 0.1.187

- Remove the video Quality menu and alternate stream switching. Telegram and local videos play their original files.

## 0.1.186

- Move Sort to the Library header and remove the collection Shuffle and totals in Music and Video. Use Browse to refresh and see each Telegram channel's media count. Music track rows keep queue actions in the three-dot menu.

## 0.1.185

- Fix the snapshot gallery's Windows CI test by waiting for real filesystem deletion and gallery reload instead of a fixed number of zero-delay polling turns. Add a deliberately slow filesystem regression case. Keep snapshot behavior and video quality controls unchanged.

## 0.1.184

- Add a Quality menu to the video player's controls using real Telegram alternate resolutions, with a marked current selection and an Original option. Keep playback position, play/pause state, speed, volume and available audio/subtitle choices when switching, and restore the previous quality if a source switch fails. Local and single-source videos show only their original quality.

## 0.1.183

- Swipe horizontally between Library collections in Music and Video, with tappable page indicators and the existing dropdown selector. Keep Video playlists, history and snapshots inside Library without leaving its navigation.

## 0.1.182

- Fix Android CI verification of compact playlist action sheets by scrolling to off-screen buttons and using consistent test fonts. Keep the existing item actions and playback behavior unchanged.

## 0.1.181

- Add three-dot item actions to Music and Video lists, cards and video queues, opening an artwork-led Options / Info sheet with mode-specific playback, playlist and collection actions.

## 0.1.180

- Redesign Video playlists, history and snapshots with responsive cards, clearer summaries, larger frame previews and helpful empty states.

## 0.1.179

- Remove duplicate Previous chapter and Next chapter shortcuts; keep chapter navigation in Chapters and bookmarks.
- Match the Video Library header to Music with a split collection menu, video count, shuffle and sort toolbar, and a separate video search field.

## 0.1.178

- Prefer Japanese audio and English subtitles automatically in Video mode, recognizing language names and codes while preserving manual track choices for the current video.

## 0.1.177

- Move Settings & diagnostics into Video Settings. Open Video settings from the playback menu to use live diagnostics.

## 0.1.176

- Hide Lyrics & artwork in Video mode Settings and Settings search.

## 0.1.175

- Move manual video refresh to Browse. Refresh the selected video channel and discover new Telegram channels from the same control.

## 0.1.174

- Fade in Now Playing artwork and controls as the panel expands, removing the blank panel pause on mobile and desktop.

## 0.1.173

- Fix the Flutter analyzer warning in the Music Browse layout toggle.

## 0.1.172

- Make the mini-player follow vertical drags with a blurred background and a staged Now Playing reveal. Fade the full artwork and controls in once the panel settles.

## 0.1.171

- Select multiple music channels in Browse. Move Artists to the Library collection menu and remove the Telegram navigation item and Home sync shortcut.

## 0.1.170

- Rename Music Search to Browse and use the same compass icon as Video on mobile and desktop. Show Browse channels or Browse artists above the music collection.

## 0.1.169

- Remove the cloud, Telegram, and Settings shortcuts from mobile Music Home. Let the Music Search field fill the header.

## 0.1.168

- Remove Settings shortcuts from Video Home and Browse on mobile. Let channel search fill the Browse header.

## 0.1.167

- Add Orientation to the default Android portrait controls, remove A–B Loop, and make Fullscreen desktop-only.

## 0.1.166

- Center video loading on play and pause, show brightness and volume on their gesture sides, and move seek feedback above the transport controls.

## 0.1.165

- Start Android videos in landscape in Match video mode. Switch to portrait once portrait playback is ready.

## 0.1.164

- Align video controls and the seek bar to the picture on desktop and mobile.
- Tap Space to play or pause on desktop. Hold Space for 2× speed and release to restore the previous speed.

## 0.1.163

- Redesign the video queue with compact rows, a subtler highlight for the current video, and a visible shuffle toggle.

## 0.1.162

- Remove the chevron from unselected channel rows in Video Browse.

## 0.1.161

- Remove the Music shortcut from Video Home and Library and the Telegram shortcut from the desktop Video sidebar.

## 0.1.160

- Rename the Video Search tab to Browse on phones and desktop. Search channels within Browse.

## 0.1.159

- Dim watched video titles and show their thumbnails in grayscale while keeping the videos available for replay.

## 0.1.158

- Move Playlists, History, and Snapshots into the Video Library options menu.

## 0.1.157

- Open Android videos in landscape or portrait according to the video, with a per-video orientation override.
- Keep Android playback responsive while Telegram buffers. Show Retry when startup stalls.
- Interrupt pending video reads and wait for the Android decoder to shut down before releasing its surface.

## 0.1.156

- Verify the Telegram backup switch by toggling it on phone and desktop layouts.

## 0.1.155

- Keep the backup selection summary and options reachable when resizing at large text sizes.

## 0.1.154

- Update CI widget tests for channel selection and make the Telegram account backup setup deterministic.

## 0.1.153

- Remove the unused Telegram Video field flagged by static analysis.

## 0.1.152

- Wait for Windows video textures and the renderer to shut down before closing the player.

## 0.1.151

- Mark Telegram episodes watched after playback, or change the watched status manually.
- Sync Telegram video history, resume positions, and watched markers between devices.
- Select channels directly from Browse channels. Remove Telegram link opening and video compression.

## 0.1.150

- Group video controls by task and improve the audio, subtitle, decoder, speed, chapters, and queue panels.
- Stop Windows video playback before detaching the video surface and releasing the decoder.

## 0.1.149

- Accept either startup order for concurrent artwork requests in CI.

## 0.1.148

- Synchronize video shutdown assertions with decoder and stream disposal in CI.

## 0.1.147

- Fix the video shutdown test's asynchronous cleanup in CI.

## 0.1.146

- Fix build analysis errors in Video mode.

## 0.1.145

- Simplify first-run setup and Appearance settings.

## 0.1.144

- Remove Web playback, Syncplay, and the Open files, Browse folders, Open stream, and Open playlist actions from Video mode.
- Release the video decoder before closing its Telegram stream and wait for video cleanup on app exit.

## 0.1.143

- Trim, center-crop, and compress local videos to MP4 with presets, audio removal, progress, and cancellation.
- Save and reorder video playlists, discover local M3U and M3U8 files in browsed folders, and reopen videos from persistent playback history.
- Capture frames to a snapshot library with preview, PNG export, and deletion. Remember subtitle styling and ambient lighting, and import skip segments from marked chapters.

## 0.1.142

- Browse pinned local video folders with grid and list views, queue selection, sorting, and resume markers. Open videos shared to Auralis from Android.
- Resolve video website URLs with yt-dlp and set resolution, frame rate, codec, container, audio bitrate, and HDR preferences.
- Add HDR Toys processing presets for GPU-next, an optional Android GPU-next renderer, and Android display refresh-rate matching.

## 0.1.141

- Keep video playback running in a mini-player while browsing Video mode, and import M3U playlists into the video queue.
- Add Syncplay rooms, Wyzie subtitle search, AniSkip lookups, and editable skip segments with seekbar markers and optional automatic skipping.
- Add custom mpv command buttons, Lua and JavaScript script loading, mpv configuration editing, live playback statistics, and black-bar detection.

## 0.1.140

- Rework Video playback with portrait and landscape controls, editable control layouts, playback gestures, chapters, bookmarks, and per-video resume.
- Open Telegram videos, local files, and HTTP streams in a shared player with an editable queue, dual subtitles, frame controls, and Android picture in picture.
- Add Anime4K presets, ambient lighting, decoder settings, and video processing controls.

## 0.1.139

- Give Music Library a split collection selector and a themed toolbar for shuffle, refresh, and sorting. Keep search in its own field and retain the optional collection tabs.

## 0.1.138

- Match Video Search to Music’s browse layout with themed channel tiles and a list toggle. Highlight the active Library channel in both views.

## 0.1.137

- Give the Library search field and collection selector their own cards, with a gap between them on phones and desktops.

## 0.1.136

- Redesign the Android and Windows mini-player with round artwork, a compact tinted layout, and circular playback controls. Keep seeking available below the Android controls and inline on Windows.
- Connect the linked Telegram account automatically after an Auralis password sign-in when an updated, already connected device is online. Keep Telegram two-step verification when Telegram requires it.

## 0.1.135

- Let Video Library and channel results scroll behind the floating navigation bar, matching Music. Keep the last item above the bar when fully scrolled.

## 0.1.134

- Use one Auralis layout for in-app dialogs, including Telegram sign-in, playlists, lyrics, backups, sync accounts, video controls, and updates.
- Match menu choices, selected rows, search fields, cards, buttons, chips, tooltips, and notifications to the active artwork theme.

## 0.1.133

- Mark the selected channel in Video Search and automatically load all playable videos as Telegram pages arrive.
- Upgrade cached low-resolution previews when sharper artwork is available. Preload neighboring covers, use sharper artwork on high-density displays, and keep blur, swipe, and player transitions.
- Use the active artwork theme across app dialogs, menus, notifications, and video controls.

## 0.1.132

- Remove the channel dropdowns from Video Library and Search. Find channels by name in Video Search.
- Open a channel's videos inside Search with the same compact rows, square artwork, and sort order as Library. Library remembers the last channel opened.

## 0.1.131

- Fall back to the public GitHub release and its published checksums if the Releases API is unavailable. Keep platform, installer size, and SHA-256 checks.
- Show a more specific update-check error and add a GitHub Releases button for manual downloads.

## 0.1.130

- Find Telegram channels by name in Video Search and open them in Library. Filter the channel picker to switch channels from either tab.
- Use square thumbnails in Video Library and apply the shared Library sort order. Title (A–Z) is the default when no order is saved.

## 0.1.129

- Refresh Telegram channels on entering Video, returning to the app, or tapping Refresh. The open channel picker updates when a new channel arrives.
- Load recent videos from channel history while Telegram search catches up, and add newly posted videos to the open Library.
- Use compact rows with smaller thumbnails in Video Library.

## 0.1.128

- Center and style Video dialogs for choosing channels, opening Telegram links, and changing playback speed, audio tracks, or subtitles.
- Keep Video Search results separate from the Library's channel videos. List channels on Video Home once a playable video is found.

## 0.1.127

- Match Video to Music with shared Home cards, channel browsing tiles, desktop sidebar and all three navigation styles; use the same saved appearance settings in both interfaces.
- Give Video Search a compact search field and channel grid, keep channel searches in Search, and adapt Home, Search and Library to narrow screens and large text.

## 0.1.126

- Add Music and Video interfaces with separate navigation, a startup choice in setup and General settings, and Home hold to switch between modes.

## 0.1.125

- Hold Home to open Telegram Video. Browse a channel or paste a message link, then stream with fullscreen, seek gestures, speed, and audio and subtitle track controls.

## 0.1.124

- Retry missing local thumbnails and confirm lyrics are saved to disk before counting them. Tap the Library cache totals to see which tracks still need artwork or lyrics.

## 0.1.123

- Sync recently played tracks and qualified plays promptly, send listening progress every five seconds, and refresh open listening stats when another device syncs.

## 0.1.122

- Merge the full cloud copy with the existing local sync document and keep pending changes for the next upload.
- Add playback repeat and library sort order to General and move the setup shortcut to About.

## 0.1.121

- Removed standalone CSV and JSON exports and the Backup & Restore section from Listening stats.

## 0.1.120

- Show listening time or play count for every timeline period and wrap monthly bars on narrow screens.

## 0.1.119

- Redesigned Backup & Restore with a compact dialog and distinct export, restore, and recovery actions.

## 0.1.118

- Fixed cloud sync reverting corrected listening-stat titles and artists when a backup restored names without changing listening time or play counts.

## 0.1.117

- Added a dedicated Export Backup page with section switches, a live selection count, and Select all and Deselect all controls.
- Selective backups restore the sections they contain and keep other local data. Full backups and password-protected Telegram backups remain supported.

## 0.1.116

- Added Home with a Daily Mix, recently played music, and a listening stats preview.
- Added a Search tab with song, artist, and channel search, plus grid and list views for browsing channels and artists.
- Redesigned Listening Stats with time ranges, an interactive timeline, track and artist rankings, and listening habits.
- Put sync status and manual sync first in Account & sync, with separate sections for Telegram, the Worker, and account management.

## 0.1.115

- Fixed HTTP 503 on Turso-backed sync by using a Workers-compatible fetch call and rejecting Turso redirects explicitly. Deploy the updated Worker to apply the repair.
- Worker logs now show the database operation stage and the upstream HTTP status when available.

## 0.1.114

- Fixed a sync stall where separately received listening counters could block favorites, playlists, and other library changes from reaching another device.
- Account & sync now offers **Sync now** for a two-way sync and shows clearer messages when a Worker rejects the request or its database is unavailable.

## 0.1.113

- Replaced the full-width update banner with a compact floating card on Android and Windows. It shows download progress and release notes. Dismiss it to hide the notice for the current session.

## 0.1.112

- Hold or right-click **Find lyrics online** to search LRCLIB by song name or artist, then choose the matching track.

## 0.1.111

- Connect to your Worker Sync account on the first screen, create an account, or skip setup and connect later in Settings.
- Redesigned optional setup with clearer progress, interactive previews for library and navigation styles, and a shortcut to skip the remaining steps.
- Fixed the navigation test to match the three phone tabs and removed a missed tap from the lyrics settings test.

## 0.1.110

- Removed the Now Playing shortcut from phone and narrow-window navigation. Tap the mini-player to open the full player.
- Worker validation opens owner account setup when no owner exists. Worker update warnings clear when checks succeed, and the Worker base URL shows public health status after updating.

## 0.1.109

- Removed the Now Playing shortcut from the desktop sidebar. Open the full player from the mini-player.
- Reduced rendering work when opening and closing Now Playing by reusing the blurred background and cover artwork across animation frames.

## 0.1.108

- Now Playing carries the visible cover from the mini-player into the full artwork position, and back when collapsed. The expanding panel keeps its existing spring motion, while the cover follows the same progress instead of entering from beneath the screen.

## 0.1.107

- Kept artwork and lyric cache keys stable when Telegram file or thumbnail IDs change. Existing cache entries are read and migrated without deleting saved files.
- Saved artwork warming now notifies the player when a prior cover lookup missed. Explicit refresh can retry a thumbnail that failed earlier, and a cached lyric miss no longer hides words subsequently saved to disk.
- Changed the Library tooltip to describe saved cache totals and retrying uncached media, without claiming that the original artwork or lyrics are unavailable.

## 0.1.106

- Removed the desktop Now Playing side panel so Library and Telegram use the available width. The bottom player and full Now Playing page remain available.
- Moved the compact Library collection dropdown into the right end of the search bar, with room for search clearing and bounded labels on narrow windows.

## 0.1.105

- Account & sync now fills the Worker URL as soon as deployment or a saved connection updates it, including when returning from Deploy Database. Unrelated updates preserve a Worker URL being edited.
- Owner sign-in, account recovery, account switching and restored owner sessions recover all saved deployment fields and the automatic-update preference from the encrypted recovery vault. If that recovery copy is missing, a signed-in owner can replenish it from complete saved local credentials. Other accounts cannot recover those credentials.

## 0.1.104

- Separated Windows updater test fixture compilation from the 30-second executable handoff check. Cold PowerShell/.NET startup now has a bounded setup allowance, and compilation, launch and missing-output failures report their own diagnostics. Fixture arguments are published only after the complete file is written.

- Accepted regional Turso database hostnames in the app and bundled Worker while retaining strict endpoint checks. The bundled Worker version advances so automatic updates can install the matching fix.

- Matched setup direction, lyric-source and translator dropdowns to the app’s rounded, themed choice menus. Menus are anchored below their fields, bounded in width and mark the current choice; field labels stay visible and setup busy states disable selection.

## 0.1.103

- Restored the original artwork hover zoom, lift and pointer-following tilt. The animation now wraps the carousel viewport so the rounded cover and its clipping area move together, preserving the full artwork. Reduced motion and artwork navigation remain supported.

## 0.1.102

- Removed the decorative artwork zoom, lift and tilt on mouse hover. Now Playing keeps the full rounded cover inside its carousel at every pointer position; artwork swipe and wheel navigation are unchanged.

## 0.1.101

- Replaced the expandable lyrics settings panel with a regular scrolling card. Removed artwork preload and retention controls from Settings and setup; saved artwork is kept automatically and old switches are ignored on restore.
- Saved covers now load independently of the two-job metadata limit. Uncached visible requests wait for a slot instead of completing with no cover; upcoming queue artwork is decoded from saved files without starting another library caching pass.
- Cache checks decode images to reject damaged files. Refresh retries missing artwork and reports actual saved artwork/lyric totals, preserving existing valid files.

## 0.1.100

- Expressive and Classic navigation pills now float over the page. Music and other scrolling content remain visible through the surrounding margins and the gap beside Search, with no reserved solid strip behind the pills.
- Bottom scroll padding keeps the last item reachable above navigation and the mini-player, including the gesture inset.

## 0.1.99

- Restyled every Settings category with compact rounded cards, themed icon tiles, clearer actions and grouped update status. Library and preference choices use bounded rounded menus with a checkmark for the selected item.
- Matched active shuffle and repeat colors to the favorite button, and removed the redundant Settings shortcut from Now Playing. Settings remains available through the normal app navigation.

## 0.1.98

- Fixed the dark strip above Now Playing by extending its artwork background into the top system inset while keeping player and lyric controls inside the safe area.
- Library, navigation and the mini-player retain their safe positions during opening, collapse and rotation; the volume overlay also stays below the top inset.

## 0.1.97

- Fixed the refresh-cache widget test’s Windows CI shutdown hang by running refresh filesystem work outside the fake clock and pumping until cleanup actually completes.
- The regression still verifies partial caches, repeated refreshes, disk reuse after restart and unchanged existing files. Incremental app caching behavior is unchanged.

## 0.1.96

- Library Refresh now checks the saved cache first and queues only tracks missing artwork or lyrics. The progress total counts those tracks, and a fully cached library has no caching pass.
- Cached artwork and lyrics are reused without rewriting their files. Missing or invalid entries can be retried; cache keys still isolate accounts and changed song metadata.

## 0.1.95

- Matched Settings to Auralis with its compact header, accent-colored back control and icon tiles, quieter rounded category surfaces, and the same search-field shape as Library.
- Settings uses the active artwork color scheme throughout; category search, navigation and existing controls remain available.

## 0.1.94

- Fixed the compact Library collection dropdown overflowing in narrow windows when Recently played or another long label is selected. The pill keeps its natural width when space permits and constrains the selected text when needed.
- Added a regression check using Flutter’s wide fallback test font, which reproduces the Windows CI failure. Setup screenshot tests now load the Windows font on Windows and the Linux font on Linux.

## 0.1.93

- Redesigned Settings as a searchable directory with compact grouped rows and rounded outer corners, followed by focused General, Appearance, Lyrics & artwork, Data & sync, Privacy & security, App updates and About pages.
- Search recognizes settings/features and provider names. Category Back returns to the filtered directory; another Back returns to Library. Existing media controls, setup, backups, stats, sync, update installation and sign-out remain available, with the floating player retained.

## 0.1.92

- Added a first-run setup with a welcome screen, Telegram connection/channel selection, optional Android notification and battery settings, backup restore, lyrics/translation and artwork preferences, library layout and navigation choices, and a completion screen. Existing installs keep their library; setup can be reopened from Settings.
- Added compact collection navigation and expressive/classic floating navigation styles, with a configurable corner radius. Appearance choices persist and are included in backups; desktop retains its sidebar.
- Copy lyrics & open DeepL now includes available LRC timestamps, preserving milliseconds, offsets and multiline originals. Plain lyrics still copy as plain text. Both translation menus share a compact rounded surface.

## 0.1.91

- Android Install update now starts installation directly from the update banner and Settings, without a second Auralis confirmation dialog. Android 12+ uses a self-update install session that requests no further confirmation when the device permits it. Download and pre-install SHA-256 checks, APK validation, install permission handling and retry remain in place. A system confirmation remains available when Android requires it.

## 0.1.90

- Made Listening Stats compact with tighter totals, a seven-day chart, tabbed rankings and expandable backup controls. Settings groups lyrics, artwork and updates into compact sections.
- Removed volume sliders. Android uses the device volume buttons; desktop Up/Down keys change playback volume and show a temporary on-screen percentage while preserving text editing and dialog navigation.
- The mini-player floats over the page with content visible behind its margins and sideways movement. Desktop layouts include artwork and track information. Now Playing keeps its smooth collapse into the same retained player card.
- Shuffle is a visible on/off mode, with selected styling and restoration of upcoming order when disabled. Playback and queued additions are preserved.
- Current-song lyrics and bilingual translation load automatically. Choose primary/fallback lyric and translation providers, including disabling a fallback, and Japanese–English direction in Settings. Original lyrics, imports, timestamps, cache reuse and the DeepL website option remain available.
- Artwork preloads and decodes the current song plus the next 10 queued songs by default. The window follows queue changes and can be adjusted. Saved artwork is kept indefinitely by default; temporary artwork can be selected without retaining music files.

## 0.1.89

- Fixed the pause and layout jump when Now Playing lands in the mini-player. The original page and player bar stay mounted, and the card and cached background blur fade away to reveal the real controls before the spring finishes.
- The spring now settles at a pixel-based tolerance, avoiding an invisible tail that kept the mini-player locked. Opening, dragging, cancellation, navigation and reduced motion keep the same playback behavior.

## 0.1.88

- Lyrics automatically fall back from LRCLIB exact lookup to LRCLIB search and then lyrics.ovh when a source is missing, empty, unavailable, invalid or timed out. Embedded lyrics remain first, and both translation options remain available.
- Search results are checked against title, artist and duration to avoid unrelated songs/versions. Successful source attribution persists with the lyric cache, and each request has a bounded timeout and response size.
- Find lyrics online retries the sources explicitly. Failed retries keep the existing lyrics; imported lyrics, newer requests and account changes stop stale fallback results from being saved.

## 0.1.87

- Kept both translation options in the translate button and Lyrics options: Translate in Auralis restores the cached Japanese-to-English Google/MyMemory flow, while Translate with DeepL keeps the free website workflow in both directions.
- In-app translations retain original text, timestamps, offline cache reuse and original/bilingual toggling. DeepL copies only the original lyrics and leaves results in the browser. Both choices require no API key.

## 0.1.86

- Replaced the Google/MyMemory lyric translation path with DeepL’s free website, as requested. Translate copies original lyrics and opens the selected Japanese–English or English–Japanese page in the browser, with no API key.
- The dialog explains copying and browser results. Cancellation leaves the clipboard unchanged; stale song changes and browser failures are handled without replacing the original lyrics. Removed the unused online translation client and its cache path.

## 0.1.85

- Added on-demand Japanese-to-English lyrics with a translation button and original/bilingual toggle on phone and desktop. Original lyrics, timestamps and instrumental gaps remain intact.
- Free Google Translate web lookup falls back to the MyMemory API without an API key. The lyrics dialog explains text sharing and free-service limits; unavailable services show a retry message.
- Translations persist in the account-scoped device cache, keyed by original lyric content. Late song/account changes and failed responses cannot replace the original or cache an error.

## 0.1.84

- The desktop sidebar now spans the full window height, keeping its tagline and Settings button at the bottom beside the player bar.

## 0.1.83

- Shutdown now drains pending artwork/lyric cache reads and atomic writes before returning, preventing Windows file-lock failures during cleanup.
- Widget-test cleanup pumps pending real file completions before leaving the fake clock. Added a multiple-cache-instance drain regression without retrying or suppressing failed directory deletion.

## 0.1.82

- Library Refresh now preloads artwork and available embedded/online lyrics in the background, with progress in the library header. Extracted artwork and lyrics persist in an account-scoped device cache for reuse after restart; audio remains temporary.
- Cache work stops on another refresh, channel/account changes or shutdown. Failed and unavailable entries do not stop the remaining library. Explicit lyric import and lookup actions remain available.
- Moved the desktop bottom player to the right of the sidebar and removed its redundant artwork/title preview in wide layouts, keeping the playback controls and seek bar in the main content area.

## 0.1.81

- Smoothed the player card transition with direct finger tracking and one velocity-preserving spring on release, replacing the compounded easing curve. Quick drags are measured before the first expanded frame.
- Cached the fixed background blur and full player layers, paused decorative tickers during the transition, removed the competing page fade and brought player content in earlier to avoid the blank-card flash.
- Added pixel-distance, retained-blur and frame-interval motion checks alongside existing gesture, cancellation, resize and reduced-motion coverage.

## 0.1.80

- Now Playing grows out of the mini-player card and shrinks back into it, with rounded corners, fading content and a blurred page underneath. Tap or drag up to open; use the down arrow or drag down to close. Short drags settle back into place.
- Horizontal mini-player drags follow the finger and spring back in either direction while playback, queue and sleep timer stay active. Seeking and transport buttons keep their own gestures.
- Added transition, drag-cancellation, screen-resize and reduced-motion checks on phone and desktop layouts.

## 0.1.79

- Fixed widget-test shutdown hangs by releasing completed audio-cleanup futures instead of retaining their original async clock. Pending audio deletions remain serialized before replay.
- Updated adaptive Now Playing checks to allow horizontal artwork swipes while still requiring every control to fit without vertical scrolling. Added a regression check for cleanup across test clocks.
- Live sync uses its account controller's HTTP transport, keeping test requests inside the fake client and closing pending handshakes with their connection.

## 0.1.78

- Added Include Telegram account to Account & sync. Auralis remembers the linked Telegram identity and protects its application connection values in the private Worker.
- New devices can connect that Telegram account with a six-digit approval code entered on an already connected device. Each device receives its own Telegram session; session databases, login codes and two-step passwords are not copied to sync.
- Added approval expiry, one-use requests, account isolation, unlink controls and phone-login fallback. Existing playback, artwork, audio cleanup and rounded media-control changes are retained.

## 0.1.77

- Redesigned the Android system media Stop control with a smaller rounded outline, replacing the oversized solid square in the notification and launcher media player. The icon follows Android’s artwork tint and keeps the existing Stop behavior.

## 0.1.76

- Added username/password accounts, saved account switching, sign-out choices and password-confirmed account deletion. Each account keeps its own library and offline edits.
- Added one-use recovery codes and an owner administration page, with revocable sign-ins and encrypted deployment-credential recovery after reinstalling.
- Redesigned Account & sync and Deploy Database, including automatic Worker updates when an app bundles a newer Worker. Existing private-key Workers migrate using the same secret and database.

## 0.1.75

- Played songs are no longer retained as a growing offline audio cache: previous audio files are removed when playback switches, stops or exits normally.
- Audio fragments used to extract embedded artwork or lyrics are cleaned up after reading; image and lyric caches are retained. Active playback and metadata reads are protected from deletion.
- Connecting Telegram while idle clears audio/document cache left by older versions without clearing thumbnails, photos, account data or the library. The current song can still use a temporary playback/seek buffer.

## 0.1.74

- Replaced the clipped next-cover strip in Now Playing with a full-size artwork carousel. Covers follow horizontal swipes and snap completely into view.
- The artwork stays synchronized with playback controls and supports previous/next swipes, queue boundaries and repeat wrapping.

## 0.1.73

- The Now Playing down arrow smoothly reveals the Library and mini-player underneath as the full player slides down and fades away.
- The returning mini-player stays protected from accidental taps until the transition finishes. Reduced motion and interrupted navigation remain supported.

## 0.1.72

- Now Playing slides smoothly upward when opened from the mini-player, navigation or desktop lyrics preview, matching its downward close animation.
- Opening respects reduced motion, and Back or navigation can safely interrupt the transition without restarting playback.

## 0.1.71

- Fixed sync setup URL validation on Android and Windows: explicit ports, credentials, paths, queries and fragments are rejected before network requests.
- Valid HTTPS, libsql and turso database URLs continue to work, with or without a trailing slash.

## 0.1.70

- Fixed the four reported Android/Windows analyzer lints in sync deployment code and its test fixtures by adding required blocks and override annotations.

## 0.1.69

- Added a searchable Telegram country/calling-code picker to phone sign-in on Android and Windows.
- The verification-code page shows the destination number and offers Change number, with editable phone/country fields, cancellation and a new-code action.
- Correcting a number keeps the same Telegram login session and clears stale verification codes. Pasting a full international number remains supported without duplicating the selected calling code.

## 0.1.68

- Added Yutaka-style Cloudflare + Turso setup and redeployment inside Android and Windows Settings.
- The app prepares database tables, uploads its bundled sync Worker, verifies the service and connects the device automatically after deployment.
- Deployment credentials are protected locally and remembered for retries and service updates. Other devices pair using only the service URL and private sync key.
- Added transactional Turso storage with rollback, conflict retries and live notifications after committed changes. Existing sync spaces and unrelated Workers are protected from accidental replacement.

## 0.1.67

- Android and Windows releases can include Auralis's Telegram application credentials from GitHub build secrets, so users no longer enter an API ID or API hash.
- Configured builds initialize Telegram automatically for phone/code sign-in. Existing sessions and restored backups retain their saved API identity; fresh sign-in after logout uses the build identity.
- Release builds validate both Telegram secrets before compiling. Pull-request and local builds without app credentials retain manual API setup.

## 0.1.66

- Kept the bottom player in a single row on short, wide screens so the Library fits in phone landscape mode.
- Updated volume tests to use Now Playing and fixed lyrics import test timing while an online lookup is pending.

## 0.1.65

- Fixed the Android and Windows analyzer failures by updating the timed swipe tests to Flutter's supported gesture API.
- Updated the lyrics animation to the current ticker API and removed a redundant Android audio import.

## 0.1.64

- Added multi-device sync for favorites, playlists, recent music, listening statistics, channel selections and shared preferences on Android and Windows.
- Added a private Cloudflare sync service with live change notifications, offline retries and deletion tracking. Music, Telegram credentials, playback and volume remain local.
- Split release automation into Android/Windows builds, a publisher that waits for both builds of the same commit, and workflow cleanup.
- Successful build runs are cleaned after their artifacts are published. Failed runs become eligible for cleanup ten minutes after completion.
- Added matching release notes in the app and GitHub Releases, a What’s new page, and automatic notes after upgrading.
- Automatic update checks run at startup, on return to the app and every thirty minutes. Installation still requires confirmation.

## 0.1.63

- Rounded the bottom player card and removed its repeat, sleep timer and volume controls.
- Swipe the bottom player left or right to stop playback, clear the playback queue and dismiss it.

## 0.1.62

- Added cover artwork and the Auralis logo to Android system media controls.
- Moved the lyrics back arrow to the top and removed the duplicate menu and source footer.
- Missing embedded lyrics automatically fall back to LRCLIB.

## 0.1.61

- Swipe or scroll over artwork to change songs.
- Added blurred lyrics and a music animation before the first timed line and during timed instrumental gaps.
