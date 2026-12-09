# AGENTS.md

Guidance for coding agents working in `mo-links`.

## Purpose

`mo-links` is a standalone external Mo application (NOT inside `robertguss/mo`) serving two equal goals:

1. Be a genuinely fast, reliable daily-driver Raindrop.io replacement deployed on `exe.dev` for Mac, iPhone, and MCP agents.
2. Brutally dogfood Mo (`0.9.5+`) as an external consumer and log every language, compiler, stdlib, kit, tooling, or runtime papercut in `DOGFOOD_LOG.md` to drive upstream `robertguss/mo` Phase 7 improvements.

## Non-Negotiable Rules

1. **Never silently work around Mo friction:** Whenever you hit a confusing compiler error, missing stdlib helper, clunky `Web.Router`/`Sqlite`/`Http`/`mo kit` API, LSP/formatter glitch, or runtime bug, log it immediately in `DOGFOOD_LOG.md` with exact reproduction steps, severity (`P0`–`P3`), and whether it was worked around or fixed upstream in `robertguss/mo`.
2. **Never commit secrets or personal data:** No Raindrop tokens, API keys, session secrets, `.env` files, or SQLite databases containing personal bookmarks ever enter git. Inject runtime secrets via `fnox` / environment variables and enforce `0o600` on local SQLite state.
3. **Mo code hygiene:**
   - Zero code comments in `.mo` source files (capture intent in `DESIGN.md`, `examples`, `promise`s, `test`s, and commit messages).
   - Keep `mo format` clean and `mo check` + `mo test` green on every commit.
   - Keep files and functions tight; test real behavior via zero-socket fakes (`HttpServer.fake`, `Sqlite.fake`, `Network.fake`) plus loopback integration checks.
4. **KISS & YAGNI:** Stick to the locked `v0.1` scope in `DESIGN.md`. Do not add nested collections, tag trees, highlights, PDF hosting, or extra UI chrome unless explicitly approved.
5. **Pre-1.0 discipline:** Keep `mo-links` pre-1.0 (`0.1.x`) and never assume Mo's `0.9.x` APIs are frozen.
