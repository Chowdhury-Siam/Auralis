# Shared application services in v0.1.468

The Rust crate exposes an application session through the [public C ABI](../native/core/include/auralis_core.h). It can initialize and run without Dart. The Linux [C integration host](../tool/fixtures/application_host.c) exercises the session using the same ABI that Kotlin, C# and Swift can bind.

## Start a session

1. Call `auralis_app_open` with UTF-8 JSON. Pass an absolute path for a dedicated application SQLite file and an opaque account ID. A null storage path opens an in-memory session. A null account selects the signed-out namespace. Initialize the directory with normal app-private permissions before opening the file.
2. Read `handle` and `generation` from the result. Treat handles as opaque unsigned 64-bit integers. Never persist them or pass them between processes or distinct loaded copies of the library.
3. Subscribe before reading the initial state. Follow with a `state` query. On later polls, apply newer events and requery the relevant service if a reset is reported.
4. Serialize startup and disposal in the host. The ABI serializes calls internally and rejects operations on closed handles. Use a background dispatcher for disk I/O and large operations. A close may wait for a bounded in-progress call. Stop or cancel host-side work when its generation is no longer current.
5. Release returned buffers through `auralis_bytes_destroy` with their exact lengths. Close a media reader, Telegram correlation session or event subscription when its consumer ends. `auralis_app_close` releases all remaining resources for the application.

A successful application call returns `{"ok":true,"value":{…}}`. An error returns `{"ok":false,"error":"…"}`. Codes are `invalid_input`, `invalid_transition`, `stale_generation`, `closed`, `not_found`, `limit`, `busy` and `storage`. Open, command and query accept at most 16 MiB of UTF-8 JSON. The media and TDLib correlation interfaces return zero or null on failure. The shared ABI version remains **1**. A host loading an older native library can probe the application symbols before enabling them.

```json
{"storage":"/private/auralis/application.sqlite3","account":"account-a"}
```

Commands use a generation envelope. Queries pass the query object directly. A successful account switch returns a new generation. Free old account state and reread the new views before presenting them. In-flight asynchronous work must carry the generation captured when it began. The application invalidates its readers, pending work, authorization and room state at a switch. Queues, preferences, Library records and sync data are scoped by account in the independent database.

```json
{"generation":1,"command":{"op":"edit_queue","edit":{"action":"replace","ids":["-1001:7","-1001:8"],"selected":0}}}
```

```json
{"op":"queue","offset":0,"limit":32}
```

## State and commands

| Service | Commands | Queries and effects |
| --- | --- | --- |
| Application | `set_foreground {active}`, `switch_account {account}`, `set_telegram_account {account}`, `recover_telegram_account` | `state` reports the generation, account, lifecycle and selected queue, preference, Telegram, playback and room fields. |
| Preferences | `set_preferences {preferences}`, `set_volume {volume}` | `preferences` reports the typed view. Fields cover audio volume, repeat, automatic updates, reduced motion, AutoMix, video preload, lyrics and translation choices, default interface, navigation, Library sort and scroll direction, and selected Video channel. A complete preference object may be obtained by querying first. Omitted fields in a replacement use defaults. |
| Library | `library_apply {delta}` with optional `remove`, `upsert` and a full `redirects` map | `library {after?,text?,collection?,limit}` returns account-scoped items in ID order, up to 128 per page. `library_item {id}` returns an item and its resolved collection. The transaction supports up to 4,096 changes. |
| Queue | `edit_queue {edit}` supports `replace {ids,selected}`, `insert {id,next}`, `ensure {id}`, `move {from,to}`, `select {index}` and `clear`. `advance_queue {automatic}` commits the next selection using the active repeat mode. | `queue {offset,limit}` returns up to 512 IDs and the selected ordinal. An insert reports its ordinal. Ensure selects the first matching ID or inserts and selects a new occurrence. Duplicated IDs are separate occurrences. `queue_next {repeat,automatic}` previews a selection. The position of the playing occurrence is maintained when items are moved. |
| Playback | `playback_feedback {playback}` with `revision`, `playing`, `buffering`, `position_ms` and `duration_ms` | Hosts feed player observations and retain access to the OS audio/device facilities. A lower playback revision is stale. |
| Telegram | `telegram_authorization {state}` consumes TDLib authorization state names. `telegram_resume {enabled}` initializes or clears the saved-session hint. | The state view exposes authorization and the command result exposes the resume hint. TDLib keeps the authorized session and the credential vault remains with the platform. |
| Jobs | `start_job {request}`, `claim_jobs {limit}`, `progress_job {id,lease,completed,total}`, `finish_job {id,lease,outcome}`, `cancel_job {id}` | `job {id}` returns work, status, current provider attempt and result reference. Claim until the returned jobs list is empty. Run effects in the host and finish using the returned lease. |
| Merge replica | `sync_edit {edit}`, `sync_pull {device,base_cursor,page,retry_ids?}`, `sync_apply {page}` | `sync {after?,limit}` returns records, versions, tombstones and pending Worker push operations. `sync_pending {limit}` returns a batch of outstanding operations. The database commits the cursor and the affected records atomically. |
| Listen Together | `room_begin {id}`, `room_snapshot {snapshot,received_ms,sent_ms?}`, `room_sample {server_ms,received_ms,sent_ms}`, `room_disconnected {terminal}`, `room_leave` | `room {now_ms}` returns the local projection, estimated server offset and position. The host schedules the returned retry delay and uses authenticated Worker room snapshots. |

### Repository inputs and Library leases

An upsert contains `id`, `title`, `artist`, `kind` (`music` or `video`), `duration_ms`, optional `collection` and optional `telegram_file`. A Library page item has `item` and `resolved_collection` fields. The response field `after` is the last ID to pass to the next request or null when done. A collection redirect points from an original group ID to its destination. The shared graph resolver selects the terminal group or the lowest UTF-16 ordered ID within a cycle. Replacing redirects and applying media mutations occur in the same transaction. Legacy projection readers are available for cross-page snapshot consistency when reading a concurrently refreshed existing cache. The standalone repository uses live, independent keyset queries. Use Library events to refresh a window when concurrent writes affect it.

For migration and existing user caches, `auralis_app_media_open` accepts `{generation,path,scope,legacy_stamp}`. The host supplies an approved account-specific database path. It returns a lease on a consistent committed snapshot. Read using the Phase 3 packed format and close the reader when scrolling or restore ends. A page may end at its byte budget before the row limit. Advance by its returned offset and count. A cache directory and its stamp identify one snapshot. They do not authorize Telegram access.

### Managed TDLib transport

Bind `auralis_td_create` to the four callbacks from the host platform’s TDLib module. Give each account transport its own client. Keep the module loaded and serialize operations until destroying that client. Authorization command validation uses the observed Rust client state. The host provides credentials from its secure vault, storage directories and lifecycle integration.

1. Submit a UTF-8 TDLib request through `auralis_td_request`. Include an `@extra` JSON string with a strictly increasing positive decimal ID per client. Use the `auralis-media:` prefix for binary `readFilePart` replies. A return of 1 confirms admission. A return of 0 reports input or capacity rejection. Supply a positive deadline in milliseconds.
2. Continue polling `auralis_td_poll_media` on the same dispatcher. It advances the broker and returns existing JSON and binary frame formats. A deadline produces a JSON event with `@type` set to `auralisRequestTimeout` and the original `@extra`. Copy the result before the next poll or destruction. Use framed polling for managed requests.
3. Call `auralis_td_cancel_request` with the exact request key or with null to invalidate all managed work. Rust removes pending work and suppresses subsequent replies to invalidated work. The host should finish its own pending consumers and discard any reply already copied from a previous poll. Cancellation alone leaves the TDLib client available for new work with higher request IDs.
4. On account switch, cancel the old generation and close the old client once its dispatcher finishes. Never reuse a live authorized client for another account.

The broker bounds each client to 32 in-flight requests, with up to 24 for background requests, and up to 512 queued requests within an 8 MiB queue budget. It prioritizes playback retrieval and selected authorization commands among queued work. It leaves request-specific retry and TDLib file cancellation decisions with the existing caller. The standalone C test uses a deterministic synthetic TDLib module to validate the ABI path.

### Independent saved Telegram session

Submit `recover_telegram_account` on the application generation to bind the last selected Telegram SHA-256 scope. The application reads the resume intent scoped to the current installation account and reports the new generation when binding changes. Read `telegram_session` to check authorization and resume state. Use a fresh TDLib client for that scope. Close the prior client and its managed work before opening another account.

When `telegram_session` advertises `protected_bootstrap`, `bootstrap_telegram_account` accepts either a Windows vault file path in `windows_vault` or the decoded credential document from a platform vault adapter in `credentials`. Rust validates the vault, binds the stable account scope, and returns only the generation and cache-scope digests. The packaged host uses these digests for the same library and media cache paths. Its disposable stream-page cache warms under a new hashed namespace. Android and macOS still use host method channels to enter the OS vault. Importing a password-protected portable archive still uses the existing host rollback flow.

After a successful TDLib sign-out, `retire_windows_telegram_vault` verifies the account scope and atomically replaces the protected Windows document without saved API details. It keeps the database key and rotates the library scope so a new login uses a different repository. The equivalent Android and macOS vault adapters leave the same key and rotation in place. `forget_telegram_account` clears durable resume intent and the selected scope. Graceful application shutdown uses a closed authorization state so saved resume remains available.

Pass the independent host's per-account database and files directories to the authorization command. Windows uses `restore_windows_vault` and can read the separately protected proxy using `vault.proxy_path`. Android and macOS hosts can use the packaged Keystore or Keychain adapters without a Flutter engine, under the same app identity or Keychain access. Pass the UTF-8 credential JSON and optional `proxy_credentials` to `restore_platform_vault`. An empty proxy document selects a direct connection. The authorization broker verifies the credentials against the opaque account scope and dispatches the startup route before TDLib parameters. The request completion contains the caller's correlation key and later authorization updates report whether sign-in is required. The packaged Flutter host still reads account settings for its session, backup and cache features.

### Telegram Music scan

A host that can resolve the optional `auralis_td_music_scan` symbol can run a Music history scan on a dedicated TDLib client without a Dart runtime. Submit a UTF-8 JSON object up to 4 KiB using the same increasing `@extra` IDs and broker timeout as a regular request.

| Operation | Fields and result |
| --- | --- |
| `start` | Supply `chat_id`, the channel `title` and `@extra`. Rust requests the first audio page. |
| `next` | Supply `scan` from the preceding page and a new `@extra`. Rust selects the next cursor and automatically switches from audio to documents. Consume a page before requesting another. |
| `cancel` | Supply `scan`. Rust releases the scan and suppresses a late reply to its pending request. This command does not require an `@extra` or timeout. |

Return values are 1 for admission, 0 for broker rejection, -1 for invalid input and -2 when the requested scan or operation is unavailable. Results use `auralisMusicScanPage` JSON inside the existing framed poll with the original `@extra`, an opaque `scan` string, a `done` flag and a `tracks` array of at most 100 normalized records. The array includes identifiers, metadata, media references and bounded artwork previews. TDLib errors retain their normal result shape. Oversized or nonadvancing pages end the scan with an error. A client admits up to eight scan states with one pending page each. Cancelling all managed work or closing the client releases every scan.

Flutter uses this path for the existing Music channel Library. The fallback uses sequential Dart paging and normalization when an older native core lacks the symbol. A standalone caller may still omit the repository and run a transient scan.

### Durable Music repository

When starting a scan, supply a `repository` field with the absolute path of the SQLite file inside the active account’s private Library directory. The Flutter host derives that directory from the existing account scope. It must never share this path between Telegram accounts. The v0.1.460 release exposes the optional `auralis_music_repository_page` symbol as the capability check. ABI 1 callers may continue using transient scans.

- Each normalized track is keyed by channel, scan revision, and media ID. Duplicate IDs retain the first record and original order. Rust advances the filter and TDLib cursor in the same transaction as the rows. A scan cannot publish over a newer checkpoint.
- After an interrupted scan, starting the channel again with the same title replays up to 32 already committed tracks per page and then resumes at the saved cursor. Network pages remain capped at 100 records. Cancellation closes the scan without publishing partial data. A changed channel title starts a replacement generation.
- The previous published generation serves reads until a scan completes both filters. A scan that succeeds with zero results publishes an empty channel. A failed or cancelled scan leaves the published generation available. Connected message changes are handled through the live repository described below.
- Call `auralis_music_repository_page(path, chat, revision, after, limit, out_length)` with revision 0 for the current publication. A limit of zero returns its header. Continue using the returned revision and `after` ordinal. Pages return at most 32 tracks and a stale pinned revision returns null. Release the UTF-8 JSON buffer with `auralis_bytes_destroy`. Read operations use independent short SQLite transactions.
- The account-private file uses a separate versioned Music schema and WAL. Storage failures are reported before a page can be delivered as committed. Flutter uses the transient scan only with older cores or transports. The protocol 2 publication path reports a failed write and keeps the previous publication instead of writing a transient result over a compatibility cache. Older version snapshots remain readable.

Protocol 2 is available when `auralis_music_scan_protocol()` returns at least 2. The optional `publish_only` field requires a repository and leaves scan response rows empty. A normal start resumes from the durable cursor without replaying staged rows, while `restart` supersedes an interrupted staging revision and starts at the newest messages. Both forms preserve the existing publication until both filters finish.

`auralis_music_reader_open(path, chat)` opens a read-only transaction pinned to one published channel revision. Call `auralis_music_reader_next(reader, limit, out_length)` for ordered pages of 1–128 records and free each JSON buffer with `auralis_bytes_destroy`. Close with `auralis_music_reader_close` after the last page or on cancellation. Finish a traversal promptly so SQLite can reclaim older WAL pages. The handle is single-threaded. Concurrent commits produce new revisions without invalidating the open read transaction. The legacy stateless page API continues to reject a stale revision. Flutter uses the reader off the UI thread for bounded cache traversal. Startup and publication refresh read channel headers.

Native refreshes leave earlier compatibility snapshot contents intact. The account-local provenance marker records the legacy Music JSON file stamp and a digest of the legacy Music snapshot row. `auralis_legacy_music_fingerprint` returns that digest as an owned JSON string. A Video write in the same compatibility database leaves the Music digest unchanged. An older Music writer can change the digest or the legacy JSON stamp, causing Flutter to reconsider that source on restore. A migration from an older core can still load the last compatible snapshot before native history is available.

### Music browse, collections and playback

The production Flutter Music Library opens published channels from their headers and reads bounded result windows from the account Music repository. Songs, artists, artist details, favorites, recent tracks, playlists, and the Home mix use the query API. Album grouping and track metadata override operations are available through the same repository. The shell keeps existing artist merge operations, listening counters, playlist photos and portable sync payloads.

Playback captures a revision and selection in Rust. Queue windows, position changes, reorder, shuffle and recovery use that durable order. The audio backend and Telegram loopback still resolve the current source when it is needed. The explicit small playback queue remains available for sources such as downloads and room playback.

See [Music Library repository](RUST_CORE.md#music-library-repository-in-v01464) for ABI requests, storage details and lifetime rules.

### Native Video history and chat discovery

Protocol 3 extends the existing scan ABI. Send a start command with `video: true` and a separate account-private Video repository path. The scanner issues Video and document searches, preserves the established filename and caption fields, and can publish without returning rows when requested. Video publication uses the same bounded reader contract as Music. Attach the Video repository with `auralis_td_attach_video_repository` to receive persisted `auralisVideoChanges` frames and scoped `auralisVideoSyncError` frames.

A `video_binding` response with `series_protocol: 1` supports Single Series requests through `auralis_music_query`. Every request uses the same repository path, chat and publication revision.

| Request | Result |
| --- | --- |
| `video_series_prepare` with channel aliases, provider descriptors and an optional base provider index | A repository-scoped ticket, edition headers and up to 128 candidate IDs for provider searches. |
| `video_series_page` with ticket, optional edition index, sort, offset and limit (up to 64) | A page of tracks, their display labels and artwork references, and the count of the selected edition or full publication. |
| `video_series_lookup` with ticket and media ID | The edition index and display fields for one track. |
| `video_series_capture` with ticket, optional edition index, sort and media ID | The existing Video queue handle, count and position in the requested display order. |

The public ticket stays opaque and revision-bound. SQLite uses a small internal sequence and title rank as the projection's clustered key. Full-channel title and artist queries seek directly to a dense rank. Edition and other sorts skip rows through compact covering indexes. A current writer reclaims the previous derived layout during a cold rebuild. History, saved catalogue edits and captured queues use their existing tables.

Page and capture accept the same optional size-checked duration overrides. Rust streams an initial classification into a disk-backed SQLite staging table. The durable projection stores presentation fields and compact sort ranks for the pinned publication. Its key includes the channel, publication revision, provider policy and classifier version. Edition and full-channel browsing use separate indexes over the same rows. Repeating an identical preparation can reuse the projection after process restart. Runtime duration overrides can change independently of the publication. Browse merges the small set of valid overrides with an indexed window expanded by the number of overrides. Queue capture applies the same adjustments when ranking the full selection.

The derived cache retains up to six tickets and 350,000 rows per repository. Pages, lookups and captures verify the effective publication revision, including its live overlay. Eviction or a new revision invalidates a ticket. Prepare again against the current binding. Queue capture ranks IDs and copies the pinned visible rows into the existing durable queue in one transaction. It resolves the selected position in SQLite. A later catalogue edit cannot change the captured order.

Mode 4 of `auralis_catalogue_browse` applies a single saved collection rename or provider pin. Pass the pinned catalogue revision with the collection ID in `group`, the prior and new discriminators in `old_rules` and `rules`, the Video publication `fingerprint`, and exactly one of `name`, a `title` provider record or `reset: true`. Reset is available for compatible projections with a direct pin. The host uses full reconciliation for competing alias pins and unsupported cases. The request returns the new revision. Member IDs and their stored playback order stay intact. Persist the portable edit through the normal settings flow so it also applies when the cache is rebuilt.

A `discover` scan command takes a TDLib `list`, a `collect` flag and up to 2,048 known chat IDs. The native scanner runs `loadChats`, optionally reads the results and resolves unknown eligible channels. Continue with the returned scan identifier. Folder loading advances until TDLib signals completion. The host can cancel and the broker disposes the scan on account teardown.

The managed-download ABI `auralis_offline_index` indexes the app's existing download directory and supports refresh, identity updates, lookup and pages of up to 128 records. Media sidecars remain the data source. In the new protocol, `refresh` advertises `queues: true`. `page` returns a revision for its media type and accepts that revision on subsequent calls. `capture {video,id,revision}` freezes the title order and selection, and returns a queue handle, position and count. Stale pages and captures return `stale: true`. Use `queue {command}` for bounded queue reads and the existing queue edit commands. See the [migration checklist](MIGRATION_PROGRESS.md) for production ownership and verification limits.

### Connected Music changes

Call the optional `auralis_td_attach_music_repository` with the active account's private absolute SQLite path. The same client and directory are used for durable history scans. TDLib's unsolicited `updateNewMessage`, `updateMessageSendSucceeded`, `updateMessageContent` and permanent `updateDeleteMessages` events can commit Music rows for an indexed channel. Cache eviction notifications do not remove Music. An edit preserves the stored date when available. A content-only event for a previously unindexed track may lack a date.

The framed poll returns the original TDLib event along with an `auralisMusicChanges` JSON event for a committed change. The latter contains `chat`, `tracks` and `removed` IDs. Protocol 2 live events also include the committed revision. A history scan can also finish by delivering bounded `changes` inside its scan page. This reconciles overlapping events and recovered staging rows. The Flutter transport forwards these deltas to the existing Music presentation. During a refresh the view coalesces them by ID. The account-generation reset detaches the repository and rejects stale callbacks.

Live changes are stored separately from the immutable history rows. A new history publication keeps changes committed after that scan began. A current reader sees both together. Its revision value is opaque. Continue with the exact returned `after` cursor because a deletion can leave gaps. Older versions can still read the last complete history or compatibility snapshot. Older compatibility snapshots can lag behind newer native refreshes and live changes. If an older core publishes its own history later, that history supersedes the old overlay.

The host registers the account's selected Music and active Video publications with the broker. On a new connection, Rust schedules scoped catch-up and can also schedule repair after a failed live write. The durable cursor resumes after an interruption and the scanner revisits earlier pages and the other filter before applying missing-message deletions. The host can request a manual repair and discards changes older than the revision already displayed.

### Application queue persistence

For a durable application handle, insert, ensure, move and select append a small validated operation in SQLite before changing the memory view. Replace and clear write the compatibility document directly. Replay is scoped by account and preserves duplicate track occurrences by ordinal. The core folds pending edits into the compatibility document on graceful close, application account switch, or when the journal reaches its compaction threshold. The compatibility write clears the corresponding journal in the same SQLite statement.

An interrupted process recovers committed moves and selections when opened by this or a newer core. Following an interrupted exit, an older core can read the last compatibility checkpoint. A later queue write by the older core supersedes pending journal entries for that account. After a graceful close an older core reads the final checkpoint. Current fields and the ABI version have not changed.

### Telegram authorization commands

Use one TDLib handle per account session. Send the existing bootstrap request `getAuthorizationState` or poll the initial update. Poll `auralis_td_poll_media` to advance the observed phase. `auralis_td_auth_state` returns the enum declared in the [C header](../native/core/include/auralis_core.h). It returns -1 for a null handle. An ordered TDLib update takes precedence over a delayed bootstrap response.

Submit a UTF-8 command of up to 64 KiB with `auralis_td_auth_command`, an increasing decimal `@extra`, and a broker timeout. A return of 1 means the broker admitted the corresponding TDLib request. Results arrive through the existing framed poll. The other returns are 0 for broker rejection, -1 for invalid input, and -2 for a command that is invalid in the observed phase.

| Operation | Input and execution |
| --- | --- |
| `configure` | A `configuration` object containing `database_directory`, `files_directory`, `database_encryption_key`, `api_id`, `api_hash`, `device_model`, `system_version` and `application_version`. Resolve the vault and paths in the platform adapter. Submit when parameters are requested. |
| `submit` | A string `value`. The observed phase chooses phone, code, password, email address or email code. The Rust client normalizes a full international phone number. |
| `change_phone` | A full international phone number in `value` while awaiting a code. |
| `request_qr` | Request a QR token while awaiting a phone number or code. The UI receives the token through the existing TDLib authorization update and should treat it as sensitive. |
| `cancel_qr` | Sign out an unconfirmed QR session. The host waits for the close update and opens a fresh device session. |
| `sign_out` | Dispatch TDLib logout. The host owns the vault cleanup, account selection and disposal after close. |

A restore command can include `startup_proxy: {"mode":"direct"}` or `startup_proxy: {"mode":"mtproto","server":"host","port":443,"secret":"normalized hex"}` when the application advertises `restore_startup_proxy`. Rust sends the route before session configuration. The framed `auralisTelegramStartupProxyError` event carries no route credentials and is independent of the authorization result.

The command payload goes to TDLib in memory and the core adds no persistence or logging of credentials. Never log command bodies or raw authentication frames. Continue using the TDLib and application account-generation handles until the consumer finishes. Dart uses its legacy TDLib command path when the loaded core lacks the optional symbol. That fallback can be removed when all supported distributions require v0.1.458 or later.

### Local and saved media search

`auralis_offline_index` accepts an optional `search` string on both `page` and `capture`, including requests inside the On Device envelope. The index trims the query and searches folded title, artist, source, album and file name. Pass the same search string and revision from the page when capturing a queue. Capture rejects a selected ID outside the filtered result. Earlier requests without a search retain the unfiltered order and response format.

### Network, playback and provider adapters

The scheduler accepts these request shapes.

| Job kind | Fields beyond `kind` |
| --- | --- |
| `stream` | `media_id`, byte `offset`, byte `length` up to 4 MiB |
| `telegram_request` | `request`, an opaque adapter request key |
| `preload`, `download`, `metadata`, `artwork` | `media_id` |
| `telegram_scan` | `channel_id`, optional `after_message_id`, plus ready Telegram authorization |
| `lyrics` | `media_id`, optional `providers` |
| `translation` | `media_id`, `language`, optional `providers` |

Jobs reserve two of eight running slots for streams and Telegram requests. Active identical jobs coalesce, except independent Telegram requests. Retain shared jobs until all consumers have ended. Finish with `{"status":"success","reference":"adapter-result-id"}` or a `missing`, `retryable` or `failed` status. Success references are opaque adapter-owned identifiers. The scheduler retries transient work up to three times per provider and advances a provider chain on a missing or exhausted retryable result. Claim returns a unique lease so duplicate and late results cannot commit to a later attempt. External I/O must stop or discard data when a job is cancelled. The job table is an in-memory scheduler. Hosts that manage durable download inventories continue using the established offline stores.

The TDLib correlation interface opens one scoped transport handle and allocates one numeric request ID per request. The adapter maps IDs into TDLib `@extra` and into the existing media prefix for raw reads. Finish consumes an ID once and is also used on timeout. The platform owns library loading, the client callbacks, request buffers, file operations and secrets.

Query `standalone_android_update` with the installed stable version as `installed` and the bounded GitHub release response as `release`. The result contains `update: null` or an update with `version`, `url`, `size` and lowercase `sha256`. Drafts, prereleases, older versions and releases without the unique standalone ARM64 asset cannot select an installer. The platform still verifies the downloaded bytes, package identity, version code, native libraries and installed signing identity.

Room snapshots carry `revision`, `server_ms`, `member_present`, `live`, queue IDs, optional `track`, `playing`, `position_ms`, `updated_ms` and `duration_ms`. Each time uses milliseconds. Clock measurements use one monotonic host clock for sent/received timestamps. The host handles TLS, room tokens, reconnect timers and TDLib access, and the Worker remains authoritative for membership, invitations, permissions and channel delivery.

### Worker merge protocol

Supply the exact authenticated `/v1/sync/pull` response as `page` in `sync_pull`, the cursor used to request it as `base_cursor` and the current device ID as `device`. Supply fresh opaque operation IDs from the host's secure random source in `retry_ids` keyed by sequence when unacknowledged edits can require rebasing. The service rejects a cursor mismatch, per-entity version gaps, malformed changes and record IDs that differ from the hash of their path. Sync can resume by querying the last committed cursor. A dropped push response leaves the same operation available for retry. A matching ordered pulled change acknowledges it.

A local edit contains `field: {path,value}`, `time`, `deleted`, `seed` and `op_id`. Submit `sync_pending` results as the existing Worker `operations` array. SHA-256 path identity, tombstone precedence, counter maxima and ordinary tie resolution are shared. A compatible staging command, `sync_reconcile`, accepts already validated change cells from Flutter and returns ordered apply, keep or counter decisions. Flutter continues to project the result into the current account model, verify credential envelopes using its vault, and commit the existing settings journal. The independent store persists only the supplied portable data. Plaintext secrets, passphrases and OS vault material belong to the respective credential adapter. Ciphertext envelope shape checks do not replace authenticated decryption.

### Events and isolation

Each app has a bounded history of 512 events. A subscription starts at the current position. Poll up to 64 events per call. Each event has a monotonic `sequence`, `generation`, `service` and `change`. The queue emits count/selection changes and the replica emits affected IDs and a cursor. A Library event identifies an updated repository and change count so the host can reread its affected views. If the subscriber falls behind or an account switch drops history, the poll reports `reset` plus the current state and sequence. Subscribe, query state and handle resets off the UI dispatcher when requested state requires I/O.

### Production storage and downgrade

Flutter opens `application-v1.sqlite3` in the existing app support directory. Rust creates new Unix database files with mode `0600`. The existing process lock protects startup, and SQLite commits shared preferences, the queue, source registrations and sync checkpoints. The app can still open from its compatibility files if the database is unavailable.

Flutter continues to maintain `settings.json`, account backups, OS-protected vaults, offline files and the existing Rust Library cache format. During startup it calls `adopt_preferences {legacy,mirror}`. A compatibility file written by this release carries a hash of its normalized shared preferences. When its values match that hash and Rust has durable preferences, Flutter reads the Rust values. This recovers a native write that completed before the compatibility file was updated. A file written by an older app has no marker, so Flutter imports the preferences it actually read. The compatibility file still carries the fields older releases expect. Restoration of a user-selected backup remains a separate operation.

Rust handles Music queue selection, insertion and moves. Flutter projects the order and selection in its existing player model. The legacy portable queue remains the source of Track display data, shuffle restoration and paused-resume metadata at restart. Production keeps device preferences and the Music queue on the installation scope when Telegram changes. An independent host may use `switch_account` to change its primary application account and load that namespace’s queue and preferences.

### Telegram generations and on-demand Library reads

Query `telegram_session` after binding the primary and Telegram account to read the persisted resume intent and foreground recovery decision. The intent survives process restarts and contains no TDLib credentials. Authorization state remains transient. `telegram_resume` can clear the saved intent before sign-out and `telegram_authorization` updates the intent when TDLib reports its state.

Standalone hosts can query `telegram_session` before binding to read `saved_account`, the last explicitly bound Telegram scope for the primary account. Bind it with `recover_telegram_account`, use the returned generation, and query the resume intent for the bound account. Older cores support explicit binding with `set_telegram_account`. Supply the same scope to `restore_windows_vault` or `restore_platform_vault` (with bytes already unsealed by the platform adapter) before opening the saved TDLib session. Clearing the account clears the saved selection. The stored value is an opaque scope and carries no vault contents. An installation originally written by an older core records this value on its next explicit account bind.

Flutter passes only an opaque Telegram scope digest derived from the existing session namespace. It calls `set_telegram_account` before opening the TDLib client and clears the scope on sign-out. A changed scope increments the application generation, drops queued work, invalidates pending TDLib correlation handles and clears the room projection. Flutter's event subscribers revoke previous loopback URLs and retire the old Listen Together room. Late callbacks must belong to the generation that initiated their work.

Library snapshots committed through the existing Rust media cache are published with `register_media_source {scope,path,legacy_stamp,updated?}`. The same registry is used when opening an older cache. A host can query `media_sources` and open a packed reader with just `{generation,scope}`. Explicit paths remain supported for existing ABI callers. Registrations are grouped by primary application and Telegram scope, and read leases are discarded on generation changes. These handles keep the app's ordinary packed window and fallback-reader behavior. Production Music and Video still have callers that build merged presentation collections from multiple sources. The separate normalized Library repository continues to expose keyset queries and incremental redirect mutations for independent use.

### Production I/O scheduling

Production uses a single Rust scheduler for foreground stream range requests, preloading, offline saves, Telegram Library scans, background storage sweeps, metadata, artwork, lyrics and translation. Flutter submits an `adapter` request such as `{"kind":"adapter","service":"stream"}`. The scheduler assigns a unique ID, admits work in priority order and reserves capacity for streaming and Telegram requests. The Flutter bridge runs the callback and completes its lease. This callback owns the actual TDLib or HTTP request, its timeout, byte handling and any existing file-release rules. It can check whether its work is still current. Reused IDs from a previous account cannot publish new output. An already issued network request may continue until its adapter times out or closes it.

Each adapter job has one attempt because provider-specific retries, batching, cooldowns, fallbacks and credential checks already live in the associated production adapter. The existing typed jobs for native hosts retain their retry and provider selection rules. Host callbacks and credentials never enter the job queue. The scheduler has no media codec or audio-device responsibility.

### Production Worker sync checkpoints

Flutter calls `sync_checkpoint {checkpoint}` after it commits its compatibility settings file. A checkpoint carries the derived account ID, device ID, expected revision, cursor, clock and changed record rows. The first import sends the existing journal's records, versions, pending operations and tombstones. Later checkpoints update changed rows in one SQLite transaction and reject stale revisions or a lower cursor. The account and device must match when reading via `sync_checkpoint_page`.

Before projecting a Worker pull, `sync_preview` reads and reconciles the stored cells. It validates the cursor, version and pending operation for each touched cell. If a local save or a credential prompt changed the host projection while work was in flight, Flutter continues from its validated compatibility journal. A pull preview does not acknowledge an edit or alter the stored cursor. The checkpoint only advances after validated application state and the compatibility payload commit. An interrupted checkpoint can be replayed from the existing settings file. Worker operations with prior receipt IDs continue to use the original JSON representation, including nested field order. The Worker uses that order when fingerprinting some payloads, so changing their serialization in transit would risk rejecting a retry. Credential decryption, projection into the existing UI model and authenticated HTTP transport remain in the host.

## Native host operations

The [host bindings](../native/bindings/README.md) use the existing ABI 1 command, query and event envelopes. Optional operations return `invalid_input` on earlier cores. Calling a query against a fixture is a capability probe with no write effects.

| Operation | Fields and behavior |
| --- | --- |
| `prepare_telegram_sign_in` command | Pass `request` with the decoded legacy `existing` document, optional `api_id` and `api_hash`, optional `default_api_id` and `default_api_hash`, and `restore_only` or `prefer_saved_identity`. When no database key exists, pass 32 bytes from the platform cryptographic RNG encoded as standard base64 in `database_key`. The result either has `configure: false` or supplies `credentials` and `resume`. Store through the platform vault before authorizing TDLib. This one response contains secrets. It emits no event and stores no plaintext. |
| `store_windows_telegram_vault` command | Pass an absolute app-private DPAPI vault `path` and a UTF-8 JSON `credentials` string from the prepared document. Replacing a readable existing vault requires the same TDLib database key. Mobile and macOS hosts use their compatible platform write adapters. |
| `stream_range` query | Pass nullable `header`, signed 64-bit `size`, and optional `head`. The result includes HTTP status, length, optional inclusive bounds and range header, and whether to send the body. The host owns the loopback capability and connection. |
| `download_poll` query | Pass `input` with `previous` (null initially, then the returned `state`), monotonic `now_ms`, `streaming`, `downloaded` and `expected`. Run the returned `action` of `request`, `wait` or `stalled`. Verify complete file contents and retain original media before publishing to the offline index. |
| `lyrics_source_order` query | Pass nullable `first` and `fallback` using `lrclib`, `lyrics_ovh` or `japanese_catalogs`. The response lists distinct sources in lookup order. |
| `translation_batches` query | Pass `provider` (`deep_l`, `google` or `my_memory`) and up to 500 provider-encoded `lengths`. Measure the JSON string payload, URL-encoded text or UTF-8 text respectively. Returned `batches` contain indexes into the input. Oversized entries are left available for a fallback provider. |
| Room commands | `room_begin` returns a lease. Pass it as `lease` to snapshot, sample, disconnect and leave operations to reject a completion from a previous room session, including a rejoin with the same room ID. The account generation still applies. |
| `sync_adopt_checkpoint` command | After stopping the legacy writer, open the app with the authenticated 43-character sync scope as its account. Read `sync_checkpoint_page` for the same scope and device to obtain its revision. Pass that `revision` and `device` to install the checkpoint atomically into an empty independent replica. The operation copies tombstones, pending receipts, clock and cursor without reserializing stored rows. It leaves the legacy journal available to the old app. Use the server to reconcile edits made after the handover. |

## Verification commands

From the repository root on Linux, with the pinned Rust toolchain and an installed Flutter SDK.

```sh
(cd native/core && cargo fmt --check && cargo clippy --locked --all-targets -- -D warnings)
(cd native/core && cargo test --locked && cargo build --locked --release)
tool/test_application_host.sh
tool/test_native_bindings.sh
python3 tool/benchmark_application_host.py native/core/target/release/libauralis_core.so
AURALIS_CORE_PATH="$PWD/native/core/target/release/libauralis_core.so" flutter test --no-pub
(cd cloud/worker && npm ci && npm run typecheck && npm test)
```

The C host includes invalid ABI input and stale-handle probes, cross-transport request isolation, a partially invalid sync page that must roll back, threaded durable queue writes, subscriber overrun, account switches and persistence after restarting. Dart tests exercise the compatibility-file settings write, queue edit binding, SQLite paging and replay parity. Neither fixture requires a live Telegram or Worker account.

## Remaining production migration

Fully independent native clients still need shared production parity for merged Library and Video catalogue reconciliation, shuffle and resume projection, provider selection and cooldowns, TDLib authorization and discovery, room membership and delivery, and sync projection with credential adapters. The Rust checkpoint uses legacy-first commit ordering and cannot independently restore the entire Flutter sync model. The packaged Flutter application continues to exercise these workflows through the existing paths. Kotlin, C# and Swift can use the ABI and its bounded repository and job workflows today. End-to-end parity of these independent applications has not been established.

## Linux verification

Release verification is recorded in [RUST_CORE.md](RUST_CORE.md#v01456-production-integration). Reproduce benchmarks with `python3 tool/benchmark_application_host.py native/core/target/release/libauralis_core.so --production`. Queue and checkpoint timings include local SQLite commits and ABI marshalling. The job benchmark measures the host claim/completion cycle and excludes network or media decode time.
