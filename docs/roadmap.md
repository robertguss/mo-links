# Roadmap — `mo-links`

Track A external dogfooding roadmap for `mo-links` (`v0.1.x`). Every milestone logs all Mo friction and bugs into [DOGFOOD_LOG.md](../DOGFOOD_LOG.md).

- [x] **M1 — External Toolchain Bootstrap, Kits, Auth & SQLite Schema**
  - Install fresh `mo 0.9.5` from `robertguss/mo` `main` (`643731cc`) into `~/.local/bin/mo` and verify external project setup (`mo.toml`, `mo kit add arvo-auth arvo-web`).
  - Implement SQLite schema (`collections`, `links`, `links_fts` FTS5) + URL canonicalization + SSRF guard + `arvo-auth` single-owner login.
  - **Exit Gate:** `mo check` and `mo test` pass with zero-socket `Sqlite.fake` + `HttpServer.fake` tests; initial bootstrap friction logged in `DOGFOOD_LOG.md`.

- [x] **M2 — 1-Tap Save API, iPhone Shortcut & Desktop Browser Savers**
  - Implement bearer-authenticated `POST /api/save` (`< 50 ms` immediate save to `Unsorted`, duplicate detection, SSE broadcast).
  - Build the unpacked Chromium MV3 extension (`extension/`) for Chrome/Arc/Brave, universal Safari bookmarklet, and documented 3-step iOS Share Sheet Apple Shortcut setup guide.
  - **Exit Gate:** End-to-end tests prove duplicate handling, bearer auth refusal on bad tokens, and `< 50 ms` save response; extension loads cleanly in Chromium.

- [x] **M3 — Raindrop.io API Importer & Background FTS5 Archiver**
  - Implement idempotent Raindrop.io REST API importer in Mo (all flat collections + paginated raindrops).
  - Build bounded `Processes` background fetch pool + `durable actor` crawl coordinator: real HTTPS fetch, HTML metadata & readable-text extraction, FTS5 indexing, and broken-link classification.
  - **Exit Gate:** Fake-network tests cover redirects, malformed HTML, timeouts, SSRF refusals, idempotent re-imports, and full-text search recall.

- [x] **M4 — Calm, iPhone-First Editorial Web UI & Archive Reader**
  - Build responsive web UI (`All`, `Unsorted`, `Broken`, `Trash`, 21 flat collections), instant FTS5 search, clean bookmark cards, archived-article reader view, quick-save bar, 1-tap collection move/trash, and live SSE card hydration.
  - **Exit Gate:** Verified on desktop and iPhone viewport widths; zero console errors; auth/CSRF negative tests pass.

- [x] **M5 — Built-In Authenticated `/mcp` Server & Agent Triage**
  - Expose `/mcp` tools (`search_links`, `get_link`, `list_collections`, `save_link`, `move_link`, `list_unsorted`) with bearer auth and schema validation.
  - **Exit Gate:** Integration tests exercise every MCP tool including agent-driven triage of `Unsorted` items into existing collections.

- [ ] **M6 — Live `exe.dev` Deployment, Real 1,875-Link Import & `mo push` Evolution** *(3/4 sub-gates done; awaiting owner password + Raindrop token for live import)*
  - [x] Deploy `mo-links` to a dedicated `exe.dev` VM (`mo-links.exe.xyz`, `systemd`, HTTPS proxy, `fnox` age secrets, `0o600` SQLite).
  - [ ] Run live import of Robert's 1,875 Raindrop.io bookmarks and let background workers archive + FTS-index the library.
  - [x] Ship a real `v0.2` feature/schema evolution live via `mo diff` → `mo rehearse` → `mo push` without downtime or lost bookmarks.
  - [x] Synthesize `DOGFOOD_LOG.md` into an actionable **Mo Phase 7** upstream roadmap & bug-fix plan (`docs/mo-phase7-plan.md`).
