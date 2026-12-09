# Mo Dogfood Friction & Bug Log

Append-only log of every friction point, missing stdlib capability, confusing diagnostic, tooling papercut, or runtime bug discovered while building and operating `mo-links` **outside** `robertguss/mo`.

Every entry feeds directly into `robertguss/mo` Phase 7 prioritization.

| ID | Date | Area | Severity | Summary | Status |
| --- | --- | --- | --- | --- | --- |
| `DF-001` | 2026-12-09 | Install / Tooling | `P2` | `~/.local/bin/mo` on dev host was stale (`mo 0.6.0` from Nov 29) with no built-in `mo upgrade` / self-update check or mismatch warning when working outside the `mo` repo. | Logged |

---

## Detailed Entries

### `DF-001` — Stale installed `mo` binary (`0.6.0`) with no toolchain version hint in project manifests
- **Observed:** Starting a fresh external project outside `robertguss/mo`, `which mo` resolved to `/home/exedev/.local/bin/mo` (`mo 0.6.0`), predating Phases 2–6 (`Processes`, `HttpServer`, `mo kit`, Cranelift JIT).
- **Impact:** External projects lack a `mo = ">=0.9.5"` minimum-version check in `mo.toml`, so running an old installed binary produces cryptic parse/missing-command errors instead of a clear toolchain-version mismatch error.
- **Proposed upstream Phase 7 fix:** Support an optional `mo = ">=..."` toolchain constraint in `mo.toml` checked upfront by `mo check` / `mo run` / `mo test`, plus document/automate refreshing `~/.local/bin/mo` cleanly.
