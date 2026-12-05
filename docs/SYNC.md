# Account & sync

Auralis supports username/password accounts on a self-hosted Cloudflare
Worker with a Turso database. Open Settings → Data & sync → Account & sync to validate a Worker,
deploy the service, and sign in or create an account. Other devices need the same
Worker URL, username and password.

## Deploy Database

1. Copy your Cloudflare Account ID. Create a token with Workers Scripts Edit
   permission and configure your workers.dev subdomain.
2. Create or select a dedicated Turso database and copy its database URL and
   read/write authentication token.
3. Enter those values and a Worker name in Deploy Database. Generate a JWT secret
   for a new service. Preserve it for all future updates.
4. Deploy Worker. Auralis prepares tables, uploads three modules, verifies the
   service and saves encrypted recovery values.
5. Return to Account & sync, validate the URL and create the owner account.
   Deployment proof is supplied automatically on the deploying device. On another
   device, enter the same setup secret. Knowing the public URL cannot claim ownership.
6. Save the recovery code shown after registration somewhere private.

Database URLs may use the short `libsql://database-organization.turso.io` form or include regional labels, such as `libsql://music-example.aws-ap-south-1.turso.io`. Both the app and bundled Worker accept these hostnames and normalize supported schemes to HTTPS. Endpoint checks reject unrelated hosts, user information, explicit ports, query strings and non-root paths. The Worker base URL and `/health` return public service status. If validation opens **Create owner account**, use the existing setup secret to complete setup on that Worker. See [Turso’s regional URL example](https://turso.tech/blog/we-rewrote-large-parts-of-our-api-in-go).

The first account is the administrator. Later registrations get separate libraries.
The same ROOM Durable Object binding handles account records and private rooms;
no new Durable Object class or namespace migration is introduced.

## Updating a Worker that returns HTTP 503

In Auralis 0.1.115 or later, open **Account & sync → Deploy Database → Deploy Worker**
as the administrator. Reuse the saved Worker name, Turso database and JWT secret.
Then select **Sync now** on each device. The Worker’s public `/health` endpoint
shows its deployed version. If a sync still returns HTTP 503, look for
`Auralis Turso sync failed` in the Cloudflare logs to see the operation stage and,
when available, Turso’s HTTP status.

## Existing private-key Workers

Redeploy the **same Worker name and Turso database**, using the **existing sync key
as the JWT secret**. Create the owner account on the deploying device, or enter the
old key as setup proof. That owner inherits the original private-library space;
other accounts get separate rooms and table namespaces. Once the owner exists,
legacy shared-key data access stops. Update other devices and sign in to the owner
account to merge their pending local edits.

Do not rotate the secret, change databases, rename the Worker or replace its
Durable Object namespace as part of an update. Deployment refuses an unrelated
Worker or a changed database. The registry holds accounts, revocable sessions and
the encrypted deployment recovery vault; Turso holds library records. DO-only
services also support isolated accounts when manually deployed without Turso.

## Accounts and local data

The first sign-in can merge an unassigned local library. Switching accounts loads
that account's saved snapshot and outbox or an empty library. It never uploads the
previous user's favorites or statistics to the next user. Settings and pending
operations are journaled in protected local storage before committing a switch;
startup can recover an interrupted settings write. Device volume, physical
media files and Telegram session keys remain local. Telegram account linking
uses Telegram's native device sign-in.

Switch account lists remembered users and Workers. Expired sign-ins require a
password again. Forgetting a saved account is blocked while it has unsynced edits.
Sign out offers Keep local or Clear local; its saved snapshot and cloud library
remain available after signing in again. Offline sign-out removes the local token;
a server session that could not be revoked expires normally.

**Merge cloud copy** fetches the full cloud library and combines it with this device’s data and pending changes. **Sync now** sends queued changes and pulls updates from the same account. Both use the same rules for conflicts and deliberate removals.

Account deletion requires a password and removes only that user's
records and sessions. Deleting the owner also removes its recovery vault, without
promoting a new administrator or deleting other users.

## Recovery and automatic Worker updates

Sign in as owner after reinstalling to recover deployment values from the Worker
and protect them in this device's credential vault. Other accounts cannot read
them; they remain locked locally after owner sign-out. Values are encrypted with
AES-GCM. Passwords use salted, peppered PBKDF2 SHA-256 hashes. Signed tokens expire
after 30 days and every HTTP request checks the revocable session registry.
Logout and recovery close the affected live sockets; expiry closes notifications.

Automatic Worker updates redeploy only when the installed app bundles a newer
Worker. Checks run at startup, after sign-in and on resume. They preserve the
secret, name, database and namespace. Manual deployment and automatic updates
share an operation lock. Values and the automatic-update preference are stored
per Worker. Failures keep the local library and credentials for retry. Forget
saved deployment credentials removes the local values and, for a signed-in owner,
the remote recovery copy.

Use Recover with recovery code in the app or open `<Worker URL>/profile`.
A recovery code works once, rotates to a new code and revokes earlier sessions.
The owner can also sign in on `/profile` to reset another user's password. Losing
both the owner password and its recovery code has no application bypass.

## What syncs

| Category | Shared data |
| --- | --- |
| Preferences | Default mode, navigation, updates, translation and lyrics providers, Telegram channel choices and visibility, Music and Video sort, repeat, Spectrum and Visualizer choices, and portable video player controls and behavior |
| Music | Favorites, playlists, playlist photos, recent Telegram tracks, listening totals and calendar buckets, Telegram resume queue and per-track positions |
| Video | Telegram history and watched markers, exact resume positions, per-channel track choices, bookmarks, orientations, skip segments, manual channel metadata associations, and Watching Stats |
| Lyrics | Imported and edited lyrics, added translations, and completed or saved partial Telegram translation results |
| Offline | Downloaded-item records by device. Use **Download here** to save a separate physical copy |
| Credentials | Linked Telegram identity and device authorization, plus up to 10 linked DeepL Free keys, selected key and recorded usage across linked devices |

**Upgrade both devices and redeploy the existing Worker** with the same name,
database, namespace and setup secret. The first connection reads the cloud
records before sending initial values. Subsequent sync requests send changed
records and receive pages from the last recorded revision. Changes made offline
are kept in a local outbox. WebSocket notifications trigger pulls while
connected, with polling as a fallback. The app resumes sync when it returns to
the foreground. Last successful sync, pending operations, and active sessions
are visible in **Settings → Data & sync → Account & sync**.

**DeepL keys and usage** sync automatically after Auralis sign-in with an
updated Worker. The app stores keys in the Windows DPAPI or Android
Keystore-protected vault. DeepL records are encrypted in the sync database. Your
Worker encrypts the account’s encryption key with its own secret and releases it
over HTTPS to authenticated devices in that account. The Worker operator must
be trusted with the key. If you used a sync code in an earlier version, open
the updated app once on a previously linked device to migrate that key. DeepL’s
quota comes directly from DeepL. Usage totals combine requests recorded by your
Auralis devices.

**Revoke a device** from Connected devices. Revocation invalidates its Auralis
session and closes its live connection. It takes effect for future cloud access.
A copy of data that was already downloaded stays on that device. Use Telegram's
own Devices settings to revoke a separately authorized Telegram session.

### Device-specific data and migration limits

- Historical device-file playback data from earlier versions can still be read
  for compatibility. Current playback sources are Telegram messages and saved
  copies managed by Auralis.
- Local file paths, cache and download directories, OS permissions, volume,
  output hardware, window state, visualizer rotation state, hardware rendering
  features, native configuration files, and arbitrary native player commands
  stay local. Native configuration can depend on drivers and external files.
- Telegram auth keys, TDLib databases and phone verification credentials
  stay with each Telegram session. Media bytes, search results and regenerable
  artwork caches are device-local. Telegram message edits and embedded tags are
  read from the underlying media or Telegram message.
- Older Watching Stats saved cumulative totals without activity dates. Those
  totals remain available under **All time**. New activity also contributes to
  day, week, month and year views. Legacy pre-sync listening aggregates cannot
  identify overlapping individual plays exactly and are merged conservatively.
  Synced per-device counters use maxima on retry so duplicate transfers never
  increase totals.
- Music queue sync stores up to 70 Telegram entries with the selected track.
  The queue is offered from Music Home when the device can resolve Telegram
  media. Remote changes preserve playback already in progress.
- Saved lyrics, imports, edits, and translations sync in the background. Edits
  take precedence over cached online lyrics. Existing saved lyrics and manual
  channel metadata join sync when opened. Compressed portable content is
  limited to 2 MiB per item before compression. Replaced content chunks can
  remain in the private sync room for devices processing earlier revisions.
- Per-account user data transfers through HTTPS. General library data is held by
  the user's private Worker and database. DeepL key payloads are encrypted at
  rest. The Telegram linking service encrypts its profile and app
  credentials with the Worker key. Encrypted backup and restore use their
  existing format independently of sync.

The Worker has no hosted default cloud. It supports up to 100 accounts, 32
saved sessions per account, 32 live sockets per room and 50,000 records per
account, including content chunks and deletion records.

## Include Telegram account

Account & sync now includes an **Include Telegram account** switch and a Telegram
status card. Sign in to Telegram on a trusted device while signed in to Auralis;
the first linked identity is included automatically. Its user ID, display name
and application API details are encrypted with an account-bound AES-GCM context
inside your private Worker. No Telegram auth key, TDLib database, login code,
two-step password or music is uploaded.

With the updated Worker, sign in with your password on the new device and keep
Auralis open on a device already connected to the same Auralis and Telegram
accounts. Auralis starts Telegram's device sign-in and the connected device
confirms it automatically in the background. Each device gets its own Telegram
session. If Telegram requests its two-step password, enter it on the new device.
That password goes directly to Telegram.

The Worker issues a ten-minute authorization for automatic linking after a
password sign-in. It applies only to that Auralis account session and is kept in
the device’s protected vault so linking can resume after an app restart. Each
encrypted Telegram login link expires after two
minutes, can be claimed once, and is erased after completion. Unlinking, sign-out,
password recovery, and account deletion clear pending links. Auralis password
resets require re-linking Telegram from a connected device before password
sign-ins can authorize automatic linking again.

Update both apps and the Worker before signing in on a new device. Older
Workers and sessions created without automatic authorization support six-digit
approval. If the authorization expires before Telegram connects, sign in to
Auralis again to renew it.

If no connected device is available, select **Use phone sign-in instead** on the
new device, then use normal Telegram sign-in in the Telegram tab. This cancels
only that device's unapproved login. Existing sessions keep their original API
identity; syncing never silently replaces a healthy local account.

Switching Auralis accounts does not automatically link the previous user's
Telegram. If this device is signed in to another Telegram identity, the card asks
you to sign out locally before connecting the linked identity. To intentionally
associate the current Telegram account with another Auralis account, use **Link
this Telegram account**. Turn Include Telegram account off before replacing an
existing link with a different Telegram identity.

Turning the switch off removes the cloud link and pending requests while keeping
local Telegram sign-ins. Other devices observe that disabled state and cannot
silently recreate the link. Auralis account deletion also clears its linked
Telegram data. Independently authorized Telegram devices remain signed in; manage
or revoke those sessions through Telegram's Devices settings.

Telegram documents that copying one authorization into parallel main connections
can invalidate the authorization with AUTH_KEY_DUPLICATED. This flow uses fresh
per-device authorization instead:
https://core.telegram.org/api/errors
https://core.telegram.org/tdlib/docs/classtd_1_1td__api_1_1request_qr_code_authentication.html

## Deployment and validation

**Deploy Auralis sync service** runs automatically when changes to `pubspec.yaml`,
`cloud/worker/`, or its workflow reach `main`. Each run tests the current Worker
code, updates the existing Cloudflare Worker, and checks `/health` for the app
version from `pubspec.yaml`. Use **Run workflow** for an initial deployment or a
manual retry.

In the GitHub repository, set the following Actions secrets with the existing
deployment values. Keep the same database and private sync key when updating.

| Repository secret | Value |
| --- | --- |
| `CLOUDFLARE_API_TOKEN` | Cloudflare token with Workers Scripts Edit access |
| `CLOUDFLARE_ACCOUNT_ID` | Cloudflare account that owns the Worker |
| `TURSO_DATABASE_URL` | URL of the Worker's existing Turso database |
| `TURSO_AUTH_TOKEN` | Read/write token for that database |
| `AURALIS_SYNC_KEY` | Existing private sync key, also used as `JWT_SECRET` |

Set the repository Actions variable `CLOUDFLARE_WORKER_NAME` when your Cloudflare
Worker uses a different name from the repository default. `Chowdhury-Siam/Auralis`
defaults to `auralis`. Other repositories default to `auralis-sync`. Automatic
runs require an existing Auralis Worker with the configured database and key.

The workflow uploads `worker.mjs`, `turso.mjs` and `accounts.mjs` together with
their bindings. Automatic updates preserve the owner’s saved deployment settings.
Manual deployments save recovery credentials after verification.

Run `node --test cloud/worker/*.test.mjs` for handler, migration, isolation,
recovery, revocation and deployment checks. Flutter tests cover switching, offline
edits, rollback, restart recovery, owner credential access and responsive forms.
These checks use fakes and SQLite; live Cloudflare deployment and real-device
multi-account timing require your deployment credentials.

The Telegram-link tests cover password-bound automatic linking, manual code
verification, expiry, one-use tokens, per-account and per-session isolation,
password recovery, unlinking, phone fallback, and local-only Telegram passwords.
Live Telegram approval and device builds require a connected device.

## Listen Together

Update the Worker to 0.1.359 or newer. Open Listen Together from Music Home and
use Create room or enter an invite code. Participants sign in to the same
Worker and access the shared songs through their own Telegram account. The
host controls playback and the queue. Invite codes give signed-in listeners
access to the room. The Worker receives Telegram message identifiers, playback
position, and play state. Media bytes and local audio files stay on the device.

The app checks the room once per second and corrects position differences on
followers. If host updates stop, followers pause while waiting for the host.
The host can end a room. Idle rooms expire after 30 minutes.

Artist merges and the AutoMix preference sync with the updated Worker.
An artist merge changes grouping in Music Library and leaves track identities
and original artist metadata intact.
