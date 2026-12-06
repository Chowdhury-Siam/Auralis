# Auralis Sync Worker

Auralis 0.1.382 introduces the self-hosted deployment flow and the first server-side sync API. The Worker authenticates accounts and stores versioned operations in a dedicated Turso database. A per-user Cloudflare Durable Object sends WebSocket notifications after committed changes. Media, library preferences, and playback activity stay on each device in this release.

## Set up the first owner

1. Create an empty Turso database for Auralis and a read/write database token. In Cloudflare, set up your account's `workers.dev` subdomain and create an account-scoped Workers editing token.
2. Open **Settings → Data & sync → Account & sync → Deploy Database** in Auralis. Enter the Worker name, Cloudflare account ID and token, and Turso database URL and token.
3. Keep the deployment page open through the health check. If upload or route setup times out, retry with the same values on that page. The app retains the generated signing secret and owner setup code in memory during the attempt.
4. On a successful deployment, select **Continue**. Auralis carries the one-time owner setup code into the account form. Set a username and password, then select **Create owner account**. The deployment form can also copy the setup code if you need to complete registration manually after navigating away.

The Worker requires the setup code for first-owner registration. Developer and integration endpoints for login, session refresh, owner-created accounts and favorites are available on the Worker. The app-side SQLite outbox, automatic updates, credential recovery, sign-in and library synchronization are planned separately. This flow provisions a new deployment. The app checks an existing Worker at its HTTPS URL and only resumes an unfinished deployment when the Cloudflare and database markers match the attempt.

## Development

Run from this directory with Node.js 24.

```sh
npm ci
npm run typecheck
npm test
npm run bundle:app
```

The bundle command uses a Wrangler dry run and ships an Auralis version manifest, Worker module and schema in the Flutter assets. CI rebuilds the Worker for both supported platforms. Cloudflare management requests use the script upload API. Turso setup uses a conditional Hrana batch so a failed statement cannot commit a partially initialized schema.

The integration tests use local SQLite via libSQL. They cover readiness, bootstrap registration, refresh rotation, account isolation, idempotent receipts, conflicts and tombstones. The tests require no cloud credentials.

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

For `favorites`, an upsert payload has `mediaId` and `favorite: true`. Entity IDs use Telegram chat/message pairs or `media:` followed by a SHA-256 fingerprint. Deletions are explicit and carry a null payload. Old push responses can be retried by repeating the original operation ID and payload. The Worker returns the original sequence and version for a replay.
