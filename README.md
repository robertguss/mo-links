# mo-links

A self-hosted, agent-native bookmark manager written in **Mo** — one binary, one SQLite database, zero Docker/Postgres/Node.

Built to replace [Raindrop.io](https://raindrop.io) for daily personal link saving on iPhone and desktop browsers, while doubling as an honest, external real-world dogfood testbed for the Mo language, stdlib, kits, runtime, and live upgrades (`mo push`).

## What it does (`v0.1`)

- **1-tap saving everywhere:** Native iPhone Share Sheet via a 3-step Apple Shortcut, plus a tiny unpacked Chromium MV3 extension (Chrome/Arc/Brave) and a universal Safari bookmarklet.
- **One-click Raindrop.io API import:** Pulls your existing collections, bookmarks, titles, excerpts, cover URLs, and dates directly from Raindrop's REST API (`https://api.raindrop.io/rest/v1`) into SQLite.
- **Permanent page archive & full-text search:** Background Mo `Processes` workers fetch saved URLs over HTTPS, extract readable text, index everything in SQLite FTS5, deduplicate URLs, and detect broken links.
- **Calm, iPhone-first editorial web UI:** Browse `All`, `Unsorted`, and flat collections, instant full-text search, archived reader view, and 1-tap triage/move/delete with live SSE updates.
- **Built-in `/mcp` server:** Lets AI coding agents search archived articles, read full text, save research links, and auto-triage `Unsorted` links into existing collections on demand.
- **Living upgrades (`mo push`):** Evolve handlers and schemas live on an `exe.dev` VM without restarting or losing bookmarks.

## Documents

- [DESIGN.md](DESIGN.md) — Locked architecture, schema, security boundaries, and explicit non-goals.
- [docs/roadmap.md](docs/roadmap.md) — Phased implementation milestones (`M1`–`M6`).
- [DOGFOOD_LOG.md](DOGFOOD_LOG.md) — Append-only Mo language, stdlib, kit, and runtime friction & bug log feeding back into `robertguss/mo` Phase 7.

## Archive operations

Startup resumes pending work automatically. Allow 75 seconds for a fetch interrupted by a
process stop to become eligible again. Check the archive totals before requesting a retry.
The status endpoint counts current untrashed links, so a broken link is a completed attempt.

The optional systemd units in `deploy/` run `check_archives.py` every 15 minutes using the
service's fnox configuration. They require Python 3 and SQLite 3.30 or later. The check
compares the authenticated status endpoint to SQLite and logs aggregate counts. It fails
if they disagree after three samples or the lowest pending link ID persists for 30 minutes.
The check never queues work or restarts the app. Failures appear in the system journal.

```sh
systemctl list-timers mo-links-archive-check.timer
journalctl -u mo-links-archive-check.service -n 20 --no-pager
python3 -B -m unittest deploy.test_check_archives
```
