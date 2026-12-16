#ifndef AURALIS_CORE_H
#define AURALIS_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

uint32_t auralis_core_abi(void);

typedef struct auralis_search auralis_search;
/* ends contains cumulative UTF-8 byte lengths, including the last row. */
auralis_search *auralis_search_create(const uint8_t *text, size_t length,
                                      const uint32_t *ends, size_t rows);
/* Concurrent queries can share an immutable index with separate output buffers.
 * Output has room for one uint32_t per row. Returns count or -1. */
ptrdiff_t auralis_search_filter(const auralis_search *, const uint8_t *query,
                                size_t length, uint32_t *output, size_t capacity);
void auralis_search_destroy(auralis_search *);

/* See docs/RUST_CORE.md for the version 1 library JSON schemas.
 * Serialize operations on each mutable index; output contains caller-assigned slots. */
typedef struct auralis_library auralis_library;
auralis_library *auralis_library_create(void);
int32_t auralis_library_apply(auralis_library *, const uint8_t *json, size_t length);
ptrdiff_t auralis_library_select(auralis_library *, const uint8_t *json, size_t length,
                                 uint32_t *output, size_t capacity);
void auralis_library_destroy(auralis_library *);
uint8_t *auralis_media_identify(const uint8_t *json, size_t length, size_t *output_length);
uint8_t *auralis_media_identify_v2(const uint8_t *json, size_t length, size_t *output_length);
uint8_t *auralis_collection_destinations(const uint8_t *json, size_t length, size_t *output_length);
uint8_t *auralis_franchise_resolve(const uint8_t *json, size_t length, size_t *output_length);

/* Thread-confined cursor across a committed snapshot. The host frees each packed
 * page with auralis_bytes_destroy and must close the cursor when done. */
typedef struct auralis_media_cursor auralis_media_cursor;
auralis_media_cursor *auralis_media_cursor_open(const char *path_utf8, const char *scope_utf8,
                                                 int64_t legacy_stamp);
uint8_t *auralis_media_cursor_next(auralis_media_cursor *, size_t *length);
/* A packed window in this snapshot, independent of the next() position.
 * Limit 0 returns the header. Limit <= 512, offset <= 250000. A window
 * can stop at its byte budget. Resume with the returned offset + count. */
uint8_t *auralis_media_cursor_read_at(auralis_media_cursor *, size_t offset,
    size_t limit, size_t *length);
/* A packed one-row window at the first matching ordinal. A missing ID
 * returns NULL. ID is a UTF-8 C string of at most 512 bytes. */
uint8_t *auralis_media_cursor_find(auralis_media_cursor *, const char *media_id,
    size_t *length);
void auralis_media_cursor_close(auralis_media_cursor *);

/* Version 1 snapshot JSON. New writes update indexed rows and the rollback mirror. */
int32_t auralis_media_write(const char *path_utf8, const char *scope_utf8,
                            int64_t legacy_stamp, const uint8_t *json, size_t length);
int32_t auralis_media_write_bounded(const char *path_utf8, const char *scope_utf8,
                                    int64_t legacy_stamp, const uint8_t *json, size_t length,
                                    uint64_t budget);
/* Indexed window in stable snapshot order. The caller frees the returned buffer. */
uint8_t *auralis_media_read(const char *path_utf8, const char *scope_utf8,
                            int64_t legacy_stamp, size_t offset, size_t limit,
                            size_t *output_length);

/* Durable reconstructible cache writes. Budget/limit are bytes. Audit paths are
 * namespaced by the host. Trim kinds 0, 1 and 2 are provider images, metadata,
 * and Telegram artwork. The trim payload is a JSON array of recent basenames. */
int32_t auralis_cache_write(const char *path_utf8, const uint8_t *bytes, size_t length);
uint8_t *auralis_cache_read(const char *path_utf8, size_t limit, size_t *length);
int32_t auralis_cache_trim(const char *path_utf8, uint32_t kind, uint64_t budget,
                           const uint8_t *json, size_t length);
uint8_t *auralis_listening_summary(const uint8_t *json, size_t length, size_t *output_length);
ptrdiff_t auralis_metadata_scores(const uint8_t *json, size_t length,
                                  double *output, size_t capacity);

uint8_t *auralis_snapshot_read(const char *path_utf8, const char *name_utf8,
                               int64_t legacy_stamp, size_t *length);
int32_t auralis_snapshot_write(const char *path_utf8, const char *name_utf8,
                               int64_t legacy_stamp, const uint8_t *data, size_t length);
void auralis_bytes_destroy(uint8_t *, size_t length);

typedef struct auralis_lyric_cue {
    uint32_t milliseconds, start, end;
} auralis_lyric_cue;
/* Scan plain LRC. Provide room for 2000 cues. A -1 result requests the full
 * parser. Cue offsets refer to input UTF-16 code units before trimming. */
ptrdiff_t auralis_lrc_scan(const uint16_t *data, size_t length,
                           auralis_lyric_cue *output, size_t capacity);
/* format 0 = enhanced LRC, 1 = decoded QRC text. Returns owned little-endian
 * uint32 rows: clockCount, pieceCount, clocks[], then pieces as four words:
 * sourceStart, sourceEnd, startMs, endMs. UINT32_MAX marks an absent clock.
 * Offsets refer to UTF-16 units. Release with auralis_bytes_destroy. */
uint8_t *auralis_lyric_timing(const uint16_t *data, size_t length,
    int32_t format, size_t *output_length);

typedef struct auralis_td auralis_td;
/* Pass td_json_client_{create,send,receive,destroy} from one loaded TDLib module.
 * Serialize operations on each handle and keep TDLib loaded until destruction. */
auralis_td *auralis_td_create(void *(*create)(void),
                              void (*send)(void *, const char *),
                              const char *(*receive)(void *, double),
                              void (*destroy)(void *));
/* Create a client from a trusted packaged TDLib module. Pass an absolute
 * UTF-8 path, or libtdjson.so from Android's application library directory.
 * The transport owns the module through auralis_td_destroy. Returns null
 * when the library, a required symbol or client initialization fails. */
auralis_td *auralis_td_open_library(const char *path);
void auralis_td_send(const auralis_td *, const char *json);
/* Borrowed UTF-8 JSON array, valid until the next poll or destruction. */
const char *auralis_td_poll(auralis_td *, size_t *length);
/* Ordered frames with little-endian header and payload lengths (uint32_t).
 * UINT32_MAX payload means a full JSON event. Otherwise the header is @extra
 * and raw bytes follow. Opt in with @extra="auralis-media:<decimal id>".
 * The returned storage lasts until the next poll on this client. */
const void *auralis_td_poll_media(auralis_td *, size_t *length);
/* Queue a managed request on this serialized client. Use framed polling to
 * drive dispatch and receive correlated replies. @extra must be a strictly
 * increasing positive decimal ID, optionally prefixed with "auralis-media:".
 * Return 1 for admission and 0 for rejection. Rust reports expired requests
 * as auralisRequestTimeout JSON frames. A NULL key cancels all managed work.
 * Cancellation suppresses replies to work TDLib already accepted. */
int32_t auralis_td_request(auralis_td *, const uint8_t *json, size_t length, uint32_t timeout_ms);
int32_t auralis_td_cancel_request(auralis_td *, const char *key);
/* Observed authorization state on the framed-poll client. */
typedef enum {
    AURALIS_TD_AUTH_UNKNOWN = 0, AURALIS_TD_AUTH_PARAMETERS = 1,
    AURALIS_TD_AUTH_PHONE = 2, AURALIS_TD_AUTH_CODE = 3,
    AURALIS_TD_AUTH_PASSWORD = 4, AURALIS_TD_AUTH_EMAIL = 5,
    AURALIS_TD_AUTH_EMAIL_CODE = 6, AURALIS_TD_AUTH_QR = 7,
    AURALIS_TD_AUTH_READY = 8, AURALIS_TD_AUTH_LOGGING_OUT = 9,
    AURALIS_TD_AUTH_CLOSING = 10, AURALIS_TD_AUTH_CLOSED = 11
} auralis_td_auth_status;
int32_t auralis_td_auth_state(const auralis_td *);
/* Submit a UTF-8 auth command with op and the broker's @extra string.
 * Input is borrowed for the call. Dispatch and completion use framed polling.
 * A new client can use op=restore with the configure object read from its
 * platform vault. Rust checks authorization and configures the client once.
 * The completion keeps the caller's @extra. Subsequent authorization updates
 * report whether Telegram accepted the saved account or needs a new sign-in.
 * On Windows op=restore_windows_vault accepts a vault object with path,
 * account (the scoped SHA-256 account ID), database_directory, files_directory,
 * device_model, system_version and application_version. DPAPI unlocks the
 * packaged app's vault under the current Windows OS account. The vault
 * object can include proxy_path for the separately protected proxy file.
 * On other platforms op=restore_platform_vault accepts the same vault object
 * without path. Pass the UTF-8 JSON unlocked by the host Keystore or Keychain
 * as a credentials string. Optional proxy_credentials contains the JSON from
 * the platform proxy vault. Rust verifies the account before using the key.
 * Returns 1 admitted, 0 broker rejected, -1 invalid input, -2 wrong state,
 * or -3 when the protected vault cannot be used on this host. */
int32_t auralis_td_auth_command(auralis_td *, const uint8_t *json, size_t length, uint32_t timeout_ms);
/* Start, advance or cancel a bounded Music history scan on the TDLib client.
 * Start uses op=start, chat_id, title and @extra. Next uses op=next, scan and @extra.
 * Cancel uses op=cancel and scan. Scan IDs come from auralisMusicScanPage frames.
 * An op=repair request takes @extra, chat_id, title, an absolute repository
 * path and optional video. Rust drives publication repair one page at a time
 * and returns a single completion frame. Cancel its @extra with
 * auralis_td_cancel_request. The existing cursor is reusable after shutdown.
 * Start and next share the increasing @extra sequence with managed requests.
 * Returns 1 admitted, 0 broker rejected, -1 invalid input, -2 unavailable scan. */
int32_t auralis_td_music_scan(auralis_td *, const uint8_t *json, size_t length, uint32_t timeout_ms);
/* Start may carry a repository absolute path in the account's private
 * Library directory. Pages and cursor commit before framed delivery. An
 * interrupted scan resumes by replaying its staged rows before new requests.
 * Admission also returns -3 if the repository could not be opened.
 * Read a published channel with revision=0, after=0. Continue with the
 * returned revision and after. Limit is at most 32, or zero for a header.
 * Release the returned bytes with auralis_bytes_destroy. */
/* Attach the account-private Music repository to the TDLib client. Permanent
 * message changes are committed before auralisMusicChanges framed events.
 * The account session's managed-work reset detaches the repository. */
/* Protocol 2 accepts publish_only and restart on the Music scan start command. */
/* Protocol 3 adds Video history and bounded chat-list discovery to the scanner. */
uint32_t auralis_music_scan_protocol(void);
/* Single-threaded channel reader. Close promptly to release its SQLite read transaction. */
typedef struct auralis_music_reader auralis_music_reader;
/* Music repository service, using the account-private absolute database path.
 * A browse request returns at most 128 tracks or groups. Queue capture uses the
 * exact requested browse revision. Subsequent queue_window reads contain at
 * most 128 tracks and use the durable captured order. Collection mutations and
 * import requests commit before success. Null means stale or invalid request
 * or storage failure. Release returned JSON bytes with auralis_bytes_destroy.
 * See docs/RUST_CORE.md for request and response fields. */
/* Query or refresh the index for the app's absolute offline download directory.
 * Pages contain at most 128 matching rows. Free returned JSON bytes with
 * auralis_bytes_destroy. Null indicates invalid input or a storage error. */
uint8_t *auralis_offline_index(const char *root, const uint8_t *json, size_t json_length, size_t *length);
uint8_t *auralis_music_query(const char *path, const uint8_t *json, size_t json_length, size_t *length);
auralis_music_reader *auralis_music_reader_open(const char *path, int64_t chat);
uint8_t *auralis_music_reader_next(auralis_music_reader *, size_t limit, size_t *length);
void auralis_music_reader_close(auralis_music_reader *);
/* JSON string digest of the legacy Music mirror. Free with auralis_bytes_destroy. */
uint8_t *auralis_legacy_music_fingerprint(const char *path, size_t *length);
int32_t auralis_td_attach_video_repository(auralis_td *, const char *path);
int32_t auralis_td_attach_music_repository(auralis_td *, const char *path);
uint8_t *auralis_music_repository_page(const char *path, int64_t chat, int64_t revision,
                                     int64_t after, size_t limit, size_t *out_length);
void auralis_td_destroy(auralis_td *);

/* Account-scoped Video collection projections. Pages are JSON arrays
 * at an ordinal, validated against the revision from the header. */
/* power has room for 512 floats. Format 0 is u8 PCM and format 1 is f32le. */
int32_t auralis_spectrum_power(const uint8_t *data, size_t length, uint8_t format,
                               uint32_t rate, uint32_t output_rate, double gain, float *power);
uint8_t *auralis_artist_summary(const uint8_t *json, size_t length, size_t *output_length);
uint8_t *auralis_franchise_aliases(const uint8_t *data, size_t size, size_t *output_length);
int32_t auralis_catalogue_save(const char *path_utf8, int64_t scope,
                              const uint8_t *json, size_t length);
/* The search buffer has one block per group in JSON order. Double NUL
   separates blocks and single NUL separates normalized fragments. */
int32_t auralis_catalogue_save_v2(const char *path_utf8, int64_t scope,
                                 const uint8_t *json, size_t length,
                                 const uint8_t *search, size_t search_length);
int32_t auralis_catalogue_exists(const char *path_utf8, int64_t scope, const char *rules);
uint8_t *auralis_catalogue_header(const char *path_utf8, int64_t scope,
                                  const char *rules, size_t *length);
/* bounds points to two writable int64_t values, written only on success. */
int32_t auralis_parse_range(const uint8_t *header, size_t len, int64_t size, int64_t *bounds);
/* by_id=0 selects IDs with a JSON request. by_id=1 loads one collection by ID. */
uint8_t *auralis_catalogue_query(const char *path_utf8, int64_t scope,
                                 const char *revision, const char *request,
                                 int32_t by_id, size_t *output_length);
/* Returns [total-or-null, ids], with a maximum of 64 IDs per call. */
uint8_t *auralis_catalogue_window(const char *path_utf8, int64_t scope,
                                 const char *revision, const char *request,
                                 int32_t reserved, size_t *output_length);
/* Mode 0 returns a bounded poster window with playback aggregates.
   Mode 1 resolves a media ID or returns a bounded ordered group member page.
   Mode 2 accepts a JSON string media ID and returns [selectedIndex, orderedIds].
   An object with media and repository captures a durable queue. Supply
   publication_revision to check the active media revision. Wrap the fields
   in a selection object with expected_order to verify an edition order.
   expected_order is the lowercase SHA-256 of the concatenated UTF-8 JSON
   media ID strings in playback order. Invalid or stale requests return NULL.
   Mode 3 accepts a JSON string collection ID and returns compact match evidence. */
uint8_t *auralis_catalogue_browse(const char *path_utf8, int64_t scope,
                                 const char *revision, const char *request,
                                 int32_t mode, size_t *output_length);
/* Optional revision-scoped reader. Serialize calls and close on cancellation.
 * Page uses browse mode 0 fields plus activity deltas keyed by media ID.
 * Each value is [fraction, watchedInteger] or null to remove the entry. */
typedef struct auralis_catalogue_reader auralis_catalogue_reader;
auralis_catalogue_reader *auralis_catalogue_reader_open(const char *path_utf8,
    int64_t scope, const char *revision);
uint8_t *auralis_catalogue_reader_page(auralis_catalogue_reader *reader,
    const char *request, size_t *output_length);
void auralis_catalogue_reader_close(auralis_catalogue_reader *reader);
uint8_t *auralis_catalogue_page(const char *path_utf8, int64_t scope,
                                const char *revision, size_t start, size_t *length);

/* Current IDs are identity slots in 1..count. Zero or absent saved slots
 * are ignored. Output is a permutation of current ordinals,
 * with room for count elements. Buffers must not alias. Max 250000 per input. */
int32_t auralis_queue_restore(const uint32_t *current, size_t count,
    const uint32_t *saved, size_t saved_count, uint32_t *output);
/* Times in milliseconds. Unknown duration uses the 24 hour room limit. */
int64_t auralis_room_position(int64_t position, int64_t updated,
    int64_t now, int64_t duration, uint32_t playing);
/* Positions and remaining time in microseconds. since_ms is milliseconds.
 * Flags 1 changed, 2 buffering, 4 completed. Action 0 none, 1 correction,
 * 2 seek to resume completed playback. */
uint32_t auralis_room_correction(int64_t position, int64_t target,
    int64_t remaining_us, int64_t since_ms, uint32_t flags);
/* Ordinary unacknowledged record conflict. Flags 1 seed, 2 same device,
 * 4 remote deletion, 8 local deletion, 16 local device sorts after actor. */
uint32_t auralis_sync_keep_local(int64_t local_time, int64_t incoming_time,
    uint32_t flags);

/* Optional ABI 1 application services. JSON contracts and limits are in
 * docs/APPLICATION_SERVICES.md. Returned buffers belong to the caller and
 * must be passed to auralis_bytes_destroy. Handles are process-local and
 * nonzero. Calls on one application serialize, including shutdown.
 * Set generation on commands to reject work from a replaced account. */
uint8_t *auralis_app_open(const uint8_t *json, size_t length, size_t *output_length);
uint8_t *auralis_app_command(uint64_t app, const uint8_t *json,
                             size_t length, size_t *output_length);
uint8_t *auralis_app_query(uint64_t app, const uint8_t *json,
                           size_t length, size_t *output_length);
int32_t auralis_app_close(uint64_t app);
uint64_t auralis_app_subscribe(uint64_t app);
uint8_t *auralis_app_poll(uint64_t app, uint64_t subscription,
                          size_t limit, size_t *output_length);
int32_t auralis_app_unsubscribe(uint64_t app, uint64_t subscription);

/* Lease a packed snapshot through the application. Specify generation and
 * scope. Provide path and legacy_stamp for an explicit host-approved source,
 * or omit both to open the registered source in the current Telegram scope.
 * Close the reader before removing its source. A generation change cancels it. */
uint64_t auralis_app_media_open(uint64_t app, const uint8_t *json, size_t length);
uint8_t *auralis_app_media_read(uint64_t app, uint64_t reader, size_t offset,
                                size_t limit, size_t *output_length);
int32_t auralis_app_media_close(uint64_t app, uint64_t reader);

/* TDLib correlation handles. Match the numeric request once with finish.
 * Failed, timed-out or cancelled requests also use finish. TDLib still owns
 * its transport, session storage and byte buffers. */
uint64_t auralis_app_td_open(uint64_t app);
uint64_t auralis_app_td_begin(uint64_t app, uint64_t transport);
int32_t auralis_app_td_finish(uint64_t app, uint64_t transport, uint64_t request);
int32_t auralis_app_td_close(uint64_t app, uint64_t transport);

/* macOS only. Call with the view's OpenGL context current. A zero size
 * releases the renderer and must be sent before disposing of the context. */
typedef void *(*auralis_gl_resolver)(void *context, const char *name);
int32_t auralis_app_mpv_gl(uint64_t app, auralis_gl_resolver resolver, int32_t width, int32_t height);

#ifdef __cplusplus
}
#endif
#endif
