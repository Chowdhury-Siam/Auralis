# Auralis Sync Worker

Auralis synchronizes through an append-only change feed and a durable local queue. The app runs the same merge at sign-in, on a background interval, and when you select **Sync now**. A stalled connection, incomplete response, or older cloud cursor leaves local data and queued edits available.

### Existing Auralis 0.1.382 deployments

Update the existing Cloudflare Worker to the release's code using the same Worker name and account. The Turso schema and Durable Object migration tag are unchanged. The Wrangler configuration in this folder deploys the new code with `npx wrangler deploy --name YOUR_EXISTING_WORKER --keep-vars` and preserves the existing secret bindings. The health endpoint advertises `mergeProtocol: 1` when the new code is serving.

[Cloudflare Wrangler deploy documentation](https://developers.cloudflare.com/workers/wrangler/commands/workers/)

### What merges

- Preferences merge by setting. Music playlists have stable IDs and sync their members individually. Favorites, channel selections, watched status, and removable history records use explicit deletions.
- Listening counts recorded after linking are independent per device. Watching Stats use stable counter origins. Replaying an operation or importing the same counter twice cannot count it twice.
- Pre-sync Listening Stats are aggregates with no original playback event IDs. The app retains the imported contributions and displays the highest existing baseline per track or day, then adds new device contributions. Partially overlapping historical totals cannot be reconstructed exactly from those aggregates.
- Portable lyrics, metadata and supported positions sync by ID. Chunked content becomes visible only once its complete payload passes the existing digest check. Music queue entries, shuffle and resume selection, hidden channels, video display preferences, and playlist artwork merge through the same feed.
- Offline selections sync across devices. Use **Restore synced downloads** under **Account & sync** to download the selected songs or videos from Telegram on that device. Existing offline copies stay available locally.
- A connected Telegram account shares an encrypted profile containing the account ID, phone number, and Telegram API details. On a new device, sign into Auralis with the same sync encryption passphrase, then choose **Use synced Telegram account** in the Telegram connection screen. Telegram verifies each device separately.
- DeepL API keys merge individually. Enter the same separate sync encryption passphrase on every device. The app encrypts keys on the device and sends ciphertext through the Worker. Keep the passphrase available for a new device.
- The first account that completes sign-in links the local library. Signing out keeps its records and offline queue. Signing in again with that account resumes the merge.

Operating-system permissions, device files and caches, TDLib sessions, Cloudflare deployment credentials, and native mpv command/configuration files stay on the device. The new records use the existing Worker protocol and require no Turso migration. Install the updated app on each device that should use the expanded coverage.

## Set up the first owner

1. Create an empty Turso database for Auralis and a read/write database token. In Cloudflare, set up your account's `workers.dev` subdomain and create an account-scoped Workers editing token.
2. Open **Settings → Data & sync → Account & sync → Deploy Database** in Auralis. Enter the Worker name, Cloudflare account ID and token, and Turso database URL and token.
3. Keep the deployment page open through the health check. If upload or route setup times out, retry with the same values on that page. The app retains the generated signing secret and owner setup code in memory during the attempt.
4. On a successful deployment, select **Continue**. Auralis carries the one-time owner setup code into the account form. Set a username and password, then select **Create owner account**. The deployment form can also copy the setup code if you need to complete registration manually after navigating away.

The Worker requires the setup code for first-owner registration. Developer and integration endpoints for login, session refresh, owner-created accounts and favorites are available on the Worker. This flow provisions a new deployment. The app checks an existing Worker at its HTTPS URL and only resumes an unfinished deployment when the Cloudflare and database markers match the attempt.

## Development

Run from this directory with Node.js 24.

```sh
npm ci
npm run typecheck
npm test
npm run bundle:app
```

The bundle command uses a Wrangler dry run and ships an Auralis version manifest, Worker module and schema in the Flutter assets. CI rebuilds the Worker for both supported platforms. Cloudflare management requests use the script upload API. Turso setup uses a conditional Hrana batch so a failed statement cannot commit a partially initialized schema.

The integration tests run the Worker schema and SQL using Node 24’s built-in in-memory SQLite. They cover readiness, bootstrap registration, refresh rotation, account isolation, idempotent receipts, conflicts and tombstones. The tests require no cloud credentials.

## API available in this release

| Method and path | Purpose |
| --- | --- |
| `GET /health` | Service identity, version and readiness |
| `POST /v1/auth/register` | First owner with `bootstrapCode` |
| `POST /v1/auth/login` | Login with username, password and device details |
| `POST /v1/auth/refresh` | Rotate a refresh token for a device |
| `POST /v1/auth/logout` | Revoke the current bearer session |
| `POST /v1/admin/accounts` | Create a regular account as the owner |
| `POST /v1/sync/push` | Apply up to 25 versioned operations for the current user |
| `GET /v1/sync/pull` | Pull up to 100 changes after a cursor |
| `GET /v1/sync/status` | Read the current user's cloud cursor |
| `GET /v1/sync/live` | Subscribe to that user's change notifications over WebSocket |

A `merge` operation carries one typed record path, edit timestamp and optional value. The Worker verifies that the ID matches the path, applies a version check, and publishes the committed change. The legacy favorite operation remains compatible. For `favorites`, an upsert payload has `mediaId` and `favorite: true`. Entity IDs use Telegram chat/message pairs or `media:` followed by a SHA-256 fingerprint. Deletions are explicit and carry a null payload. Old push responses can be retried by repeating the original operation ID and payload. The Worker returns the original sequence and version for a replay.

## Listen Together

On an existing 0.1.383 or newer deployment, sign in on the deployment device and open **Settings → Data & sync → Account & sync → Update Worker**. Select the existing Worker with its Cloudflare account ID, name and Workers API token. The in-app update preserves Turso, Worker secrets and the SQLite Durable Object namespace. The device can keep the Cloudflare token in its encrypted vault and apply subsequent app-bundled Worker updates at startup.

A signed-in user creates a room from **Music Home → Listen Together** in the header. Use **Invite friends** to copy a Worker-qualified code or link, or save the invitation as a QR image. From **Join a room**, use **Scan QR code** on Android, **Open QR image**, or **Paste invite**. Everyone joins with an Auralis account on the room’s Worker.

The Worker keeps the authoritative queue, playback timestamp and permissions in a separate room instance of the existing SQLite Durable Object class. It sends room snapshots through hibernating WebSockets. Clients estimate server time from heartbeat round trips and correct playback drift. A host can grant play, pause, seek, skip and queue access individually. Removing a participant revokes that session and rotates the invitation.

Both the host and listeners connect Telegram before entering a room. When joining, they can allow temporary Telegram channel membership and bot delivery for that room. Listeners first use their own channel access. Auralis can join public channels or use a room-scoped invitation created by a contributor with the required Telegram administrator rights. Temporary memberships are recorded locally so cleanup can retry after reconnecting. Existing memberships are preserved.

In **Settings → Listen Together**, configure a dedicated BotFather bot to deliver forwardable songs when channel access is unavailable. The contributor’s device verifies and stores the token in Android Keystore-backed storage or Windows DPAPI and reads the bot’s updates during delivery. Auralis starts the bot with the consenting listener’s Telegram account. Existing webhooks or another application consuming the same bot’s updates can prevent delivery. Protected posts can play through Telegram for participants who have channel access.

The Worker keeps Telegram post references, room invitations, and private delivery requests between the listener and the contributor. Audio, Telegram account credentials, bot tokens, and bot file IDs stay outside the Worker. Rooms support 24 participants and 40 queue entries, and expire after six hours. Deploying this version closes any older room that still uses Worker-hosted audio and deletes its stored media.

### Room endpoints

| Method and path | Purpose |
| --- | --- |
| `POST /v1/rooms` | Create a room using a registered Auralis account |
| `POST /v1/rooms/{code}/join` | Join by invite with a display name and a valid account session |
| `GET /v1/rooms/{code}/live` | Subscribe to snapshots and exchange clock heartbeats |
| `POST /v1/rooms/{code}/command` | Change playback, manage participants, queue a Telegram post, or request bot delivery |
| `DELETE /v1/rooms/{code}/member` | Leave the room or end it as host |
