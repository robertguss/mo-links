# DESIGN.md — `mo-links`

## 1. User Need & Real Input Profile

`mo-links` is built for one primary user (Robert) replacing his daily Raindrop.io workflow across iPhone, desktop browsers (Chrome/Arc/Brave and Safari), and AI agents over MCP.

Direct read-only inspection of his live Raindrop.io account grounded every scope decision:

- **1,875 bookmarks total:** `294` Unsorted, `33` Trash, `1,548` sorted across **21 flat top-level collections** (`0` nested child collections, `0` tags, `0` highlights, `0` notes, `0` uploaded files, Free plan).
- **Real saving habit:** Nearly every recent save goes straight into `Unsorted` from phone or browser, relying on auto-fetched titles, excerpts, and cover thumbnails.
- **Unmet needs on Raindrop Free:** Permanent readable page archives, full-text search inside saved articles, duplicate/broken-link hygiene, and agent/MCP access to search and triage the library.

## 2. Locked `v0.1` Scope vs. Explicit Non-Goals

### In `v0.1`
1. **Frictionless 1-Tap Saving:**
   - `POST /api/save` (authenticated via bearer API token) persists the URL into `Unsorted` immediately (`< 50 ms`), detects exact/canonical URL duplicates cleanly, and enqueues asynchronous metadata + archive enrichment.
   - **iPhone:** Documented 3-action Apple Shortcut bound to the native iOS Share Sheet (works from Safari, X, Reddit, YouTube, any iOS app).
   - **Desktop browsers:** Minimal unpacked Chromium MV3 extension (`extension/`, ~40 lines JS, 1-click toolbar button + keyboard shortcut) plus a universal Safari bookmarklet served from the settings page.
2. **One-Click Raindrop.io API Importer (in Mo):**
   - Authenticated Mo workflow reading `https://api.raindrop.io/rest/v1/{collections,raindrops/0}` via `Http` / `Network`, importing all 21 flat collections and all 1,875 bookmarks idempotently (keyed by Raindrop ID / canonical URL) with titles, excerpts, cover URLs, and original timestamps.
3. **Background Fetcher, Archiver & Hygiene Workers (Mo `Processes` + `durable actor`):**
   - Bounded worker pool (`Processes`) fetches each saved URL over real HTTPS with strict timeout, redirect, and byte limits; extracts title, description, cover image URL, canonical URL, and clean plain-text article body; stores the archived copy in SQLite and indexes it in FTS5.
   - Tracks HTTP status (`ok`, `broken`, `pending`) and duplicate URLs; emits live SSE progress events to open browser tabs.
   - A `durable actor` coordinates import/crawl cursors, scheduler settings, and background job health so `mo push` preserves operational state across live upgrades.
4. **Calm, iPhone-First Editorial Web UI (`Web.Router` + `arvo-auth` + `arvo-web` + SSE):**
   - Responsive mobile-first layout: `All`, `Unsorted`, `Broken`, `Trash`, and the 21 flat collections.
   - Instant full-text search (title, domain, URL, excerpt, archived article body).
   - Clean link cards (cover thumbnail, domain, title, excerpt, date), built-in readable archive view, quick paste-to-save bar, and 1-tap move-to-collection or archive/trash actions.
5. **Built-In Authenticated `/mcp` Server:**
   - Exposes `search_links`, `get_link` (including archived body text), `list_collections`, `save_link`, `move_link`, and `list_unsorted` so Antigravity / Claude / Codex can search, read, save, and auto-triage `Unsorted` links into existing collections on demand.
6. **External Dogfood Feedback Loop (`DOGFOOD_LOG.md`):**
   - Every Mo language, stdlib, kit, LSP, formatter, build, or runtime papercut encountered outside `robertguss/mo` is logged with a minimal reproduction for Mo Phase 7.

### Intentionally Left Out of `v0.1`
- Nested sub-collections (all 21 collections are flat).
- Tags UI, highlights, and inline annotations.
- Uploaded PDFs, EPUBs, images, or YouTube transcript ingestion.
- Public shared collections or multi-tenant collaboration.
- Native App Store iOS app or Chrome Web Store packaging.

## 3. Architecture & Storage

```
  iPhone Shortcut / Browser Extension / Web UI / AI Agents (MCP)
                             │
                             ▼  HTTPS (exe.dev proxy → localhost)
               ┌─────────────────────────────┐
               │   mo-links (single mo app)  │
               │                             │
               │  Web.Router + arvo-auth/web │──▶ SSE live updates
               │  /api/save  +  /mcp         │
               │  durable actor (SyncCoord)  │──▶ live mo push state
               │  Processes (Fetch Workers)  │──▶ outbound HTTPS (SSRF-guarded)
               └──────────────┬──────────────┘
                              │
                              ▼
               SQLite (WAL, 0o600, FTS5 index)
```

### Core SQLite Tables
- `collections(id INTEGER PRIMARY KEY, raindrop_id INTEGER UNIQUE, name TEXT NOT NULL UNIQUE, sort_order INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL)`
- `links(id INTEGER PRIMARY KEY, raindrop_id INTEGER UNIQUE, url TEXT NOT NULL, canonical_url TEXT NOT NULL UNIQUE, domain TEXT NOT NULL, title TEXT NOT NULL, excerpt TEXT NOT NULL, cover_url TEXT NOT NULL, collection_id INTEGER REFERENCES collections(id), status TEXT NOT NULL DEFAULT 'pending', http_status INTEGER, archived_text TEXT NOT NULL DEFAULT '', archived_at TEXT, archive_until INTEGER, archive_attempt INTEGER NOT NULL DEFAULT 0, trashed_at TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL)`
- `links_fts` (SQLite FTS5 virtual table indexing `title`, `domain`, `url`, `excerpt`, `archived_text`, kept in sync via SQLite triggers or explicit transactional updates).
- `sessions` (via `arvo-auth` kit conventions, HMAC-signed HTTP-only cookies).

### Archive recovery

Startup resumes untrashed pending rows in batches of 200. A worker claims a row for 75 seconds
before fetching it. Only the current, unexpired attempt can commit the archive and cover.
An interrupted fetch can repeat after expiry. Explicit rearchive moves selected broken links
back to pending before dispatch. Ordinary recovery leaves other broken links alone.

`GET /api/sync-status` counts current untrashed `ok` and `broken` links in SQLite. Retrying,
trashing or restoring a link can change those counts. The durable coordinator retains its
history of reported results and supplies the other status fields.

## 4. Security & Privacy Boundaries

- **Authentication:**
  - Web UI protected by single-owner login (password hash from env/`fnox`, signed `HttpOnly` + `SameSite=Lax` + `Secure` session cookies, CSRF protection via `arvo-web`).
  - `/api/save` and `/mcp` protected by constant-time bearer token check (`Crypto.constant_time_eq?`) from `MO_LINKS_API_TOKEN`.
  - Raindrop.io import token is passed at import time via env/`fnox` or authenticated one-shot form — never logged, never stored in git, never echoed back in responses.
- **Outbound Fetch Safety (SSRF & Resource Limits):**
  - Strictly `http://` and `https://` URLs only; reject loopback, RFC1918/private IP ranges, link-local metadata endpoints (`169.254.169.254`), and non-HTTP schemes before dialing.
  - Hard caps on redirect hops (max 5), response body size (max 2 MiB HTML), connect/read timeouts (`10 s`), and concurrent background fetch workers (default 4).
- **Local Data Hygiene:**
  - SQLite database file and durable-actor store directory created with private permissions (`0o600` / `0o700`).

## 5. Verification & Deployment Strategy

- **Unit & Contract Tests (`mo test`):** Zero-socket deterministic tests using `HttpServer.fake`, `Sqlite.fake`, `Network.fake`, and `Processes.simulated` covering URL canonicalization, HTML title/excerpt/text extraction, Raindrop JSON decoding, SSRF blocking, duplicate detection, auth/CSRF, `/api/save`, and `/mcp` tools.
- **Live Deployment (`exe.dev`):** Single dedicated VM (`mo-links.exe.xyz`) managed with `systemd`, HTTPS proxy, and `fnox` secrets; live import of all 1,875 Raindrop bookmarks; followed by a real zero-downtime `mo push` upgrade onto live data to verify Mo's living-software contract end-to-end.
