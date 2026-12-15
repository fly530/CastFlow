# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

CastFlow is a self-hosted automated radio station: Liquidsoap mixes audio, Icecast serves an MP3 stream, Liquidsoap also writes HLS segments, a Node.js server does all the scheduling, and an Nginx gateway serves a single React SPA (listener player + admin console). Code comments, commit messages and UI strings are mostly Traditional Chinese; README/project-context exist in both English and zh-TW and should be kept in sync when edited.

## Commands

Backend (`server/`, Node 26, ESM, Express 5):
```bash
cd server && npm ci
npm test                                   # node --test test/*.test.js
node --test --test-name-pattern="路徑穿越" test/security.test.js   # single describe/test by name
npm run dev                                # node --watch src/index.js (needs JWT_SECRET ≥32 chars and a reachable Liquidsoap telnet)
npm audit --audit-level=high               # CI gate
```

Frontend (`frontend/`, React 18 + Vite + Tailwind v4):
```bash
cd frontend && npm ci
npm run dev      # Vite on :3000, proxies /api and /ws to localhost:3001 (override with VITE_API_URL / VITE_WS_URL)
npm run build    # CI gate; there is no linter or frontend test suite
```

Full stack: create `.env` (see README — `JWT_SECRET`, `ICECAST_SOURCE_PASSWORD`, `ICECAST_ADMIN_PASSWORD`) then `docker compose up -d`. Note `docker-compose.yml` **pulls** `ghcr.io/fly530/castflow-server` / `castflow-gateway` images rather than building local source; to test local server/gateway changes in compose you must build those images yourself. `compose.komodo.yaml` is the Traefik/Komodo production variant.

CI (`.github/workflows/release.yml`): npm audit (server, frontend prod deps) → `npm test` in server → frontend build → build/push both images to GHCR on `main`/tags.

## Architecture

**Scheduling lives entirely in Node, not Liquidsoap.** `liquidsoap/radio.liq` only has two `request.queue`s — `priority_queue` (fixed-time/hourly inserts and manual triggers) and `dynamic_queue` (regular rotation) — in a track-sensitive `fallback([priority_queue, dynamic_queue, fallback_stream])` where `fallback_stream` shuffles `/music/fallback_stream` (a dedicated folder that belongs to no playlist; put 20–30 tracks there), crossfade + limiter, and the two outputs (Icecast MP3, HLS to a tmpfs shared with the gateway). It has no time-of-day logic. `server/src/scheduler.js` runs a 5 s AutoDJ loop (`checkAndFeedQueue`) that keeps ~3 tracks in `dynamic_queue` by pushing file paths over Telnet (`server/src/telnet.js`, port 1234). The loop starts on Telnet `connect` and stops on `disconnect` (`index.js`). Consequence: if the server is down, the station silently degrades to shuffling that folder (silence if it is empty). Schedule edits take effect without reloading Liquidsoap.

Each tick, `findDueFixedRule()` checks `fixed_time` / `hourly` rules (by `priority`, one run per scheduled minute, persisted in `schedule_runs`, 2-minute catch-up window) and pushes a hit into `priority_queue` so it plays right after the current track instead of behind the 3 pre-queued ones. Otherwise `decideNextTrack()` fills `dynamic_queue`: pending/due `interval` inserts ("every X regular tracks play Y", per-rule counters of regular tracks only) → weighted random among active `continuous` rules → first active playlist with files. `interrupt_mode: 'immediate_fade'` waits for `radio.priority_ready` then sends `radio.skip` (skips whatever is on air; the dynamic queue is kept). If Liquidsoap still runs an old `radio.liq` without `priority_queue` (compose doesn't restart it when only the server image changes), pushes fall back to `dynamic_queue` with a throttled warning. Scheduler state (shuffle order, `plannedQueue` mirroring both queues, interval counters) is in-memory and resets on restart. All playlist paths go through `resolvePlaylistDir()` in `playlists.js`.

**Data**: SQLite via better-sqlite3 (WAL) at `$DATA_DIR/radio.db` (`server/src/db.js`). `initDatabase()` creates tables and, when empty, seeds playlists A–G with their default schedules and an admin user with a random `cf_…` password printed to the log. Playlists map to folders under `$MUSIC_DIR` (`playlists.js`); tracks are just `.mp3` files on disk (no track table), with ID3 read via `music-metadata` (`metadata.js`). Backups go to `$BACKUP_DIR` (`backup.js`).

**API**: `server/src/app.js` `createApp()` builds the Express app (middleware, `/api` router, error handler) — `index.js` starts it, `test/api.test.js` exercises the same app. `server/src/api.js` is one Express router mounted at `/api`; schedule bodies go through `scheduleValidation.js`; admin routes use the JWT middleware from `auth.js`. Backup downloads go through `POST /backups/:filename/download-link`: a 2-minute, filename-bound token signed with a key *derived* from `JWT_SECRET` (`signDownloadToken` in `auth.js`), so the browser can download via `<a href>` without reading the ZIP into memory, and the token can't be used as a login token or vice versa. `websocket.js` broadcasts `RADIO_STATUS` on `/ws` every second (30 s ping/pong heartbeat drops dead sockets). `getRadioStatus()` in `scheduler.js` is single-flight with a 1 s cache shared by the WS loop, `/api/status` and the cover endpoint; the `/api` router invalidates it after every non-GET request, and post-mutation broadcasts pass `{ maxAgeMs: 0 }`. `/health` is mounted outside `/api`.

Auth: JWTs carry `tv` (the user's `token_version`); `requireAuth` looks the user up and rejects mismatches, and changing the password bumps the version and returns a fresh token. Login is rate-limited per `req.ip` (`rateLimit.js`), which depends on `app.set('trust proxy', …)` from `TRUST_PROXY` (default: private networks). Long-running `zip`/`unzip` use async `execFile` (never block the event loop; never `execSync`), and full-ZIP backup/restore are mutually exclusive (409 when busy).

**Gateway** (`gateway/nginx.conf`, built by `gateway/Dockerfile` with build context = repo root because it compiles `frontend/`): serves the SPA, `/hls/` from the shared tmpfs, proxies `/api/`, `/ws` to `server:3001` and `/stream` to Icecast. Runs as `nginx-unprivileged` on port 8080 (mapped to 80).

**Frontend**: one SPA; `App.jsx` picks `PlayerView` vs `AdminView` from whether the path starts with `/admin`. API helpers and JWT (localStorage key `castflow_jwt`) are in `src/utils/api.js`; use its `readJson(res)` instead of `res.json()` (nginx 413/502 pages are HTML). Both views get live status from `src/hooks/useRadioStatus.js` (WebSocket with exponential-backoff reconnect, HTTP polling only while the socket is down; the admin "即時更新" toggle pauses both). Toasts go through `showToast(message, 'success'|'warning'|'error')` from `App.jsx` — don't use `alert()`. `PlayerView`/`AdminView` are `React.lazy` chunks and hls.js (`hls.js/light`) is loaded on demand via `src/utils/hls.js` — don't import `hls.js` statically. The player only reports WARN/ERROR to `/api/logs/playback` (throttled per event).

## Security invariants (enforced by `server/test/security.test.js`)

These were fixed deliberately; the tests run real code paths, so don't loosen them or duplicate their logic in tests:
- No `execSync` anywhere in `server/src` — use `execFileSync` with an argument array (ZIP upload extraction uses `/usr/bin/unzip` this way).
- Playlist folders are sanitized before DB write (create and backup restore, `normalizeFolderName`) and re-validated in `resolvePlaylistDir`/`getPlaylistDir` so they can never escape `MUSIC_DIR`; unsafe folders fall back to the playlist id. Never build a playlist path from `pl.folder` directly.
- Track delete/move/rename only accept `.mp3` basenames.
- `server/Dockerfile` must set a non-root `USER`; gateway must use `nginx-unprivileged` on a non-privileged port.
- `auth.js` exits at import time if `JWT_SECRET` is missing, shorter than 32 chars, or a known placeholder (tests set env vars *before* importing modules for this reason).

## Gotchas

- Icecast image is `libretime/icecast`: the env var is `ICECAST_SOURCE_PASSWORD` (not `ICECAST_PASSWORD`, which is silently ignored). A mismatch breaks only `/stream` while HLS keeps working.
- Compose injects a UTF-8 `<charset>` into the Icecast config at startup so CJK titles aren't shown as `*` on `/stream`.
- Host bind-mounted dirs must be writable by uid 1000 (server runs as `node`).
