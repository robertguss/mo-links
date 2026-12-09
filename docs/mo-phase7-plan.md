# Mo Phase 7 Upstream Action Plan (From `mo-links` External Dogfooding)

Synthesized from building, testing, deploying, and live-upgrading `mo-links` (`v0.1.0 → v0.2.0`, 21 Mo modules, 158 checks, live `exe.dev` VM) as an **external consumer** of Mo `0.9.5` (`643731cc`). Every item below maps to an exact reproduction in [DOGFOOD_LOG.md](../DOGFOOD_LOG.md).

## What Already Felt Exceptional in Mo `0.9.5`
- **Zero-socket testability:** `Sqlite.fake()`, `HttpServer.fake()`, `Network.fake()`, `Processes.simulated()`, `Command.fake()`, and `Actor.start_at` delivered 89.5% coverage and VOPR `--sim` verification without touching a single socket or disk file.
- **First-party kits & stdlib:** `arvo-auth`, `arvo-web`, `Web.Router`, `Mcp.server`, `Migrations`, and bundled SQLite FTS5 worked on the first pass (`8–23 ms` live `/api/save` latency).
- **Live schema migration (`mo diff` → `mo rehearse` → `mo push`):** Upgraded `SyncCoordinator`'s state schema live on `mo-links.exe.xyz` in 13s on the **exact same PID (`519`)** with zero downtime and zero lost state.

---

## Priority 1 — Must-Fix Runtime, Security & Language Blockers

1. **Unify capability root directories under `mo serve --data DIR` (`DF-009`):**
   - Today `mo serve FILE --data DIR` roots `Sqlite` in `DIR` but roots `Files` and `Command` in `FILE`'s source folder, contradicting `--help` and breaking file interop.
   - **Fix:** Confine `Files`, `ReadFiles`, `Command`, and `Sqlite` uniformly to `--data DIR` (or expose explicit `--root` vs `--data`), with an integration test verifying `sqlite.open("x.db")` is visible to `files.exists?("x.db")`.
2. **Make stdlib `Web.PubSub`, `Web.JobPool`, and `Supervisor` hot-swap safe (`DF-014`):**
   - `lib/web.mo` (`pubsub_start`, `job_pool_start`) and `lib/supervisor.mo` never handle `Process.CodeSwap` / `Process.swap`, so every **second consecutive** `mo push` fails with `E1415: old generation still pinned` unless `--force-purge` kills the broker and workers.
   - **Fix:** Switch stdlib server/broker/worker receive loops to `receive_signal` and call `Process.swap` on `CodeSwap`; add a two-consecutive-`mo push` regression test for `Web.PubSub` + `Web.JobPool` + `HttpServer`.
3. **Provide atomic `0o600` file creation for `Sqlite.open` / `Files` permissions (`DF-002`):**
   - `Sqlite.open` creates world-readable `0o644` files under default umask, forcing privacy-sensitive apps to widen authority to `Command` (`chmod 600`) with a TOCTOU window.
   - **Fix:** Create new SQLite files with mode `0o600` (or add `Sqlite.open_private(path)`) and add `Files.set_permissions(path, mode)`.
4. **Stop polluting the global prelude with unqualified `EntryKind` & `FileError` variants (`DF-003`):**
   - Unqualified `Link`, `File`, `Folder`, `Other`, `NotFound`, `Failed` block ordinary domain names (`struct Link`, `enum Err { NotFound }`) everywhere via `E0043`/`E0045`.
   - **Fix:** Qualify `FileError.*` and `EntryKind.*` behind their module/type prefixes, matching `Network.*` and `Sqlite.*`.

---

## Priority 2 — Developer Experience, Performance, Docs & Live-Upgrade Workflow

5. **Single-step schema migration workflow without breaking standalone `mo check` (`DF-013`):**
   - `use UpgradeOld` causes `E0034` outside `--upgrade-from`/`--migrate`, forcing a two-step `mo push` (transient migration push + clean push).
   - **Fix:** Support `--migrate-file path/to/migrate.mo` (separate from the main module graph) or `migration fn` blocks checked only during upgrade/diff/rehearse.
6. **Speed up cold-start Cranelift JIT & pure-Mo `Url` performance (`DF-004`, `DF-010`):**
   - 21-module `mo serve --engine jit` takes ~4.8s cold start; pure-Mo `Url.encode_query` + `Url.parse` runs ~17 ms/trial in the VM and trips the 2.0s `E1404` promise deadline on 200 unbounded `Text` trials (while `mo test` silently drops `E1404` from summary totals!).
   - **Fix:** Cache/parallelize Cranelift JIT compilation (or tiered VM→JIT), rewrite hot `Url` loops on `BytesBuilder`, and always include `E1404` timeouts in `mo test` pass/fail/stopped totals.
7. **Fix `mo doc`, `mo kit`, `mo format`, and `mo.toml` external-project ergonomics (`DF-001`, `DF-006`, `DF-007`, `DF-011`):**
   - `mo.toml`: support `[package] entry = "src/main.mo"` (for zero-arg `mo check`/`mo test`) and optional `mo = ">=0.9.5"` toolchain check.
   - `mo format`: add `--check` flag for CI.
   - `mo kit add`: accept multiple kit names (`mo kit add arvo-auth arvo-web`) and suppress dependency notes when already present.
   - `mo doc`: fix copy-pasted `--list` help text, stop silently truncating module listings at 12 items, include parameter names on built-in primitives (`HttpServer.open_fake`, `SseStream.write_event`), auto-generate Reference §10.3's reserved-module list (`Url`, `Uuid`, `Regex`, etc.), align `Web.pubsub_stop` (`Bool`) vs `Web.job_pool_stop` (`Unit`), and rename `Simulation.restart` panic text to `Actor.restart`.
8. **Type-check diverging `if`/`else` statements cleanly (`DF-005`):**
   - Default unconstrained never-typed `if cond; return a; else; return b; end` in statement position to `Unit` instead of raising spurious `E0054`.

---

## Priority 3 — Polish & Testing Ergonomics

9. **Reusable test fixture helpers & friendlier `--only` (`DF-008`):**
   - Consider `test fn` helpers allowed to construct fake capabilities (preserving production isolation while cutting test boilerplate) and substring/suggestion matching in `mo test --only`.
10. **Read-only actor `calls` & `--data` onboarding (`DF-012`):**
    - Distinguish actor timers strictly by the `every` clause rather than forbidding read-only `calls` whose return type matches `state` (`E0101`), and add a helpful hint or `--create-data` option when `mo serve --data DIR` does not yet exist.
