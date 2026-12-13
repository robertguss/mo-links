# Mo Dogfood Friction & Bug Log

Append-only log of every friction point, missing stdlib capability, confusing diagnostic, tooling papercut, or runtime bug discovered while building and operating `mo-links` **outside** `robertguss/mo`.

Every entry feeds directly into `robertguss/mo` Phase 7 prioritization.

| ID | Date | Area | Severity | Summary | Status |
| --- | --- | --- | --- | --- | --- |
| `DF-001` | 2026-12-09 | Install / Tooling | `P2` | `~/.local/bin/mo` on dev host was stale (`mo 0.6.0` from Nov 29) with no built-in `mo upgrade` / self-update check or mismatch warning when working outside the `mo` repo. | Worked around (`0.9.5` installed from `643731cc`) |
| `DF-002` | 2026-12-09 | Stdlib / Security | `P1` | `Sqlite.open` creates world-readable `0o644` database files and neither `Sqlite` nor `Files` offers a file-mode / `chmod` primitive, forcing apps to request `Command` capability just to enforce `0o600`. | Worked around (`Command.allow_programs(["chmod"])`) |
| `DF-003` | 2026-12-09 | Language / Prelude | `P1` | Unqualified `EntryKind` (`Link`, `File`, `Folder`, `Other`) and `FileError` (`NotFound`, `Failed`, ...) pollute the global prelude (`E0043`/`E0045`), blocking ordinary domain types like `struct Link` and `NotFound`. | Worked around (`Bookmark` / `Missing`) |
| `DF-004` | 2026-12-09 | Testing / Stdlib Perf | `P2` | Pure `Url` promise hits 2.0s VM `E1404` monotonic deadline on 200 unbounded `Text` trials (~17 ms/trial) and `mo test` omits timed-out promises from summary totals. | Worked around (bounded generated segments) |
| `DF-005` | 2026-12-09 | Type Checker | `P2` | Non-tail `if cond; return a; else; return b; end` triggers spurious `E0054: no use decides this expression's type` instead of typing diverging statement branches as `Unit`. | Worked around (`res = if ... else ... end; return res`) |
| `DF-006` | 2026-12-09 | CLI / Kits / Manifest | `P2` | `mo kit add` rejects multiple kit names and warns about `arvo-auth` even when installed; `mo.toml` rejects `src = "src"` and `mo check`/`mo test` require explicit file paths; `mo format` lacks `--check`. | Worked around (sequential kit add + explicit file paths + `--stdin` diff) |
| `DF-007` | 2026-12-09 | Docs / CLI | `P2` | `mo doc <Module>` silently truncates at 12 symbols, `mo doc --help` has copy-pasted `mo test --list` text, built-in primitives like `HttpServer.open_fake` omit parameter names, and Reference §10.3 omits newer reserved modules (`Url`, etc.). | Worked around (`mo doc --list \| grep`, empirical probe, `LinkUrl`) |
| `DF-008` | 2026-12-09 | Testing Ergonomics | `P3` | `E0098` forbids reusable test-fixture helper functions from constructing fake capabilities, and `mo test --only` rejects short function names without suggesting qualified IDs. | Worked around (construct fakes in each `test` block) |
| `DF-009` | 2026-12-09 | Runtime / `mo serve` | `P1` | `mo serve --data DIR` roots `Sqlite` inside `DIR` but roots `Files` and `Command` in the entry `.mo` file's source folder, contradicting `--help` and breaking file access between `Sqlite` and `Files`/`Command`. | Worked around (guard `chmod` on `files.exists?` + `umask 077`) |
| `DF-010` | 2026-12-09 | Runtime / JIT Perf | `P2` | `mo serve --engine jit` takes ~4.8s cold-start load-time Cranelift compilation on a 21-module app (~4.5k LOC), vs <0.5s on `--engine vm`. | Logged |
| `DF-011` | 2026-12-09 | Stdlib / Docs | `P2` | `HttpServer.SseStream.write_event` omits parameter names in `mo doc`, `Web.pubsub_stop` (`Bool`) vs `Web.job_pool_stop` (`Unit`) disagree on return type, and `Actor.restart` bug text still names legacy `Simulation.restart`. | Worked around |
| `DF-012` | 2026-12-09 | Compiler / Actors | `P3` | `E0101` rejects read-only actor `calls` handlers whose return type equals `state` (requiring a duplicate projection struct), and `mo serve --data DIR` fails if `DIR` doesn't exist yet instead of offering creation. | Worked around (`SyncStatus` struct) |
| `DF-013` | 2026-12-09 | Live Upgrades | `P2` | Schema migrations require `use UpgradeOld`, which fails standalone `mo check`/`mo test` (`E0034`), forcing a two-step `mo push` (push transient migration candidate, then push clean v2 bundle). | Worked around (2-step push) |
| `DF-014` | 2026-12-09 | Stdlib / Live Upgrades | `P1` | Stdlib `Web.pubsub_start` and `Web.job_pool_start` processes do not handle `Process.CodeSwap` / `Process.swap`, so every second consecutive `mo push` fails with `E1415: old generation still pinned by process(es)` unless `--force-purge` kills them. | Worked around (`--force-purge` + clean restart) |
| `DF-015` | 2026-12-12 | SQLite | `P2` | `Sqlite.ExecResult.changes` counts trigger writes. An exclusive update of one link can return more than one change. | Use `UPDATE ... RETURNING` for the claim. |
| `DF-016` | 2026-12-13 | Upgrade replay | `P1` | The new Web shutdown result prevents replay of recorded callers with unused results. | Re-record compatible callers on the old runtime before the upgrade. |
| `DF-017` | 2026-12-13 | Distribution | `P2` | The Linux binary selected by the development VM's mise shim requires an unavailable GLIBC_2.43. | Verified with a local release build. |

---

## Detailed Entries

### `DF-001` — Stale installed `mo` binary (`0.6.0`) with no toolchain version hint in project manifests
- **Observed:** Starting a fresh external project outside `robertguss/mo`, `which mo` resolved to `/home/exedev/.local/bin/mo` (`mo 0.6.0`), predating Phases 2–6 (`Processes`, `HttpServer`, `mo kit`, Cranelift JIT).
- **Impact:** External projects lack a `mo = ">=0.9.5"` minimum-version check in `mo.toml`, so running an old installed binary produces cryptic parse/missing-command errors instead of a clear toolchain-version mismatch error.
- **Workaround:** Built `mo 0.9.5` (`643731cc`, `--release`) from a clean detached worktree of `/home/exedev/code/mo` and installed it into `~/.local/bin/mo`.
- **Proposed upstream Phase 7 fix:** Support an optional `mo = ">=..."` toolchain constraint in `mo.toml` checked upfront by `mo check` / `mo run` / `mo test`, plus document/automate refreshing `~/.local/bin/mo` cleanly.

### `DF-002` — `Sqlite.open` creates `0o644` files and `Files` lacks a permissions API
- **Observed:** Calling `sqlite.open("test.sqlite")` via `mo run --root /tmp/mo-probe` created `/tmp/mo-probe/test.sqlite` with mode `0644` (`-rw-r--r--`). Neither `Sqlite.open` nor `Files` exposes any permission/mode option (unlike `mo serve`'s internal `service.sqlite`, which is created `0600`).
- **Reproduction:**
  ```mo
  module Probe
  fn main(sqlite: Sqlite)
    case sqlite.open("test.sqlite")
      Ok(_): Unit
      Error(_): Unit
    end
  end
  ```
  Run `mo run --root /tmp/p /tmp/p/probe.mo && stat -c '%a' /tmp/p/test.sqlite` → prints `644`.
- **Impact:** Any app storing private user data or session tokens in SQLite must widen its capability set to include `Command` just to invoke `chmod 600` — and still has a brief TOCTOU race window between file creation and `chmod`.
- **Workaround:** `Store.open_private_database` narrows `command.allow_programs(["chmod"])` and executes `chmod 600` on the DB file and any existing `-wal`/`-shm`/`-journal` sidecars.
- **Proposed upstream Phase 7 fix:** Add `Sqlite.open_private(path)` (or create new SQLite databases with atomic `0o600` mode by default) and expose `Files.set_permissions(path, mode)`.

### `DF-003` — Global prelude pollution from unqualified `EntryKind` and `FileError` variants (`E0043` / `E0045`)
- **Observed:** Declaring `struct Link` and `enum StoreError` with `NotFound(entity: Text)` in `src/store.mo` failed with:
  - `error E0043: a choice case clashes with another name` (`NotFound`)
  - `error E0045: a name clashes with a name always in scope` (`Link`)
  Even though `Store` never uses `EntryKind` or `FileError`, `EntryKind.Link` (`File`, `Folder`, `Link`, `Other`) and `FileError.NotFound` are unqualified in the global prelude.
- **Reproduction:** Any module declaring `struct Link` or `enum E { NotFound }` fails `mo check` with `E0045` / `E0043`.
- **Impact:** Common domain names (`Link`, `File`, `Folder`, `Other`, `NotFound`, `Failed`) are unusable in every Mo program. `NetworkError` and `SqliteError` already avoided this by requiring `Network.` / `Sqlite.` qualification.
- **Workaround:** Renamed domain types/variants in `src/store.mo` to `Bookmark`, `BookmarkView`, and `Missing(entity: Text)`.
- **Proposed upstream Phase 7 fix:** Qualify `FileError.*` and `EntryKind.*` cases behind their module/type prefixes (matching `Network.*` and `Sqlite.*`).

### `DF-004` — Pure `Url` promise trips 2.0s VM `E1404` deadline and vanishes from `mo test` totals
- **Observed:** A pure property helper `roundtrip_http_url(https?: Bool, slug: Text, keep_val: Text, track_val: Text)` calling `Url.encode_query` and `canonicalize` (`Url.parse` + `Url.query_params` + `Url.encode_query`) ran 20 trials in `0.339s` (~17 ms/trial in the VM) and hit `error E1404: promise trial interrupted before its outcome was known: the promise's monotonic deadline expired` at `2.101s` under default 200 trials. In addition, running `mo test --coverage` across 21 modules in parallel caused the 2.0s wall-clock deadline to flake even on first-party `arvo-auth` `Cookie.set`/`Cookie.clear` promises (`--seconds 10` resolves it). In multi-check runs, timed-out promises were omitted from `passed/failed/stopped` totals (even though the receipt printed `verdict: FAIL`), and under `--only`, no totals line was printed at all.
- **Reproduction:** Run `mo test` on a `promise` that calls `Url.encode_query` + `Url.parse` + `Url.query_params` twice on unbounded generated `Text` arguments.
- **Impact:** Linear-time pure code calling stdlib `Url` can unexpectedly trip the 2-second promise deadline (including during `mo push`, where `--calls`/`--seconds` cannot be tuned), and CI parsers reading summary counts can miss `E1404` timeouts if they don't check exit code.
- **Workaround:** Filtered and bounded generated URL segments (`take(16)` / `take(12)`) inside `roundtrip_http_url`, bringing all 54 `LinkUrl` checks down to `0.67s`.
- **Proposed upstream Phase 7 fix:** Speed up pure-Mo `Url` parsing/encoding (e.g., `BytesBuilder` / avoiding repeated char-list allocations) and count `E1404` promise timeouts explicitly in `mo test` summary totals.

### `DF-005` — Diverging `if ... return ... else ... return ... end` in statement position triggers `E0054`
- **Observed:** Inside `handle_login_post` (`src/app.mo`), an early-return guard containing:
  ```mo
  if not OwnerAuth.verify_owner_password(ctx.auth, password)
    if wants_json?(wctx.request)
      return HttpServer.json_status(401, ErrorPayload(error: "invalid credentials"))
    else
      return HttpServer.html(401, login_page_html(Some("Invalid password.")))
    end
  end
  ```
  failed `mo check` with `error E0054: no use decides this expression's type` pointing at line 137 (`return HttpServer.json_status(...)`).
- **Impact:** Confusing type error on an idiomatic early-return `if`/`else` block.
- **Workaround:** Assigned the response to `res = if ... else ... end` and followed with `return res`.
- **Proposed upstream Phase 7 fix:** Default unconstrained never-typed `if`/`case` expressions in statement position to `Unit`.

### `DF-006` — External project CLI & manifest ergonomics (`mo kit add`, `mo.toml`, `mo format`)
- **Observed:**
  1. `mo kit add arvo-auth arvo-web --dir src` fails with `kit takes a subcommand and at most one kit name: "arvo-web"`. Installing `arvo-web` after `arvo-auth` still prints `note: kit 'arvo-web' uses modules from: arvo-auth` without checking whether those files already exist in `--dir`.
  2. Adding `src = "src"` under `[package]` in `mo.toml` fails with `error E1110: unknown key under [package] in mo.toml`. Running `mo check` or `mo test` from the project root without a file argument fails with `command needs a file: "check"`.
  3. `mo format` only supports in-place formatting or `--stdin`; there is no `--check` flag for CI pipelines.
- **Impact:** Small paper-cuts add up for every external repo setup and CI script.
- **Workaround:** Installed kits in two commands, passed `src/main.mo` explicitly to `mo check`/`mo test`, and checked formatting via `diff -u "$f" <(mo format --stdin < "$f")`.
- **Proposed upstream Phase 7 fix:** Support multiple kit names in `mo kit add` (auto-skipping already-installed dependency notes), allow `[package] entry = "src/main.mo"` for zero-argument `mo check`/`mo test`, and add `mo format --check`.

### `DF-007` — `mo doc` silent 12-item truncation, wrong `--list` help, unnamed primitive params, and stale Reference §10.3 reserved list
- **Observed:**
  1. `mo doc --help` documents `--list` as `list selected tests, promises, and examples without running them` (copy-pasted from `mo test --help`).
  2. `mo doc Sqlite`, `mo doc Url`, `mo doc Files`, and `mo doc Crypto` silently truncate output after 12 items with no indicator that more exports exist (hiding `Sqlite.transaction`, `Url.to_text`, `Files.stat`, `Crypto.verify_password`).
  3. `mo doc HttpServer.open_fake` prints `fn(HttpServer, Int, Text, Text, List((Text, Text)), List((Text, Text)), Bytes, Duration)` with zero parameter names, and `mo guide --reference` never documents whether the first `List((Text, Text))` is query params or headers.
  4. Declaring `module Url` in `url.mo` fails with `error E0037: a program can't declare a library module's name`, even though `mo guide --reference` §10.3's explicit list of reserved names omits `Url` (and `Uuid`, `Regex`, `Toml`, `Csv`, `Base64`, `Cli`, `Compress`, `Env`, `Ndjson`, `Path`, `Tz`).
- **Impact:** External consumers and agents lose time discovering hidden stdlib functions and probing unnamed parameter orders empirically.
- **Workaround:** Used `mo doc --list | grep ^Module\.` for full listings, probed `HttpServer.open_fake` empirically (`port, method, path, query, headers, body, timeout`), and named our URL module `LinkUrl` (`src/link-url.mo`).
- **Proposed upstream Phase 7 fix:** Fix `mo doc --help`, stop silently truncating `mo doc <Module>` at 12 lines (or print `... (N more)`), attach parameter names to built-in primitive docs, and generate §10.3's reserved-module list from the compiler's actual table.

### `DF-008` — No test-only helper functions for fake fixtures (`E0098`) and exact-match `--only`
- **Observed:** Extracting shared fake setup (`Sqlite.fake()`, `Clock.fixed(...)`, `Env.of(...)`) into a private helper `fn make_test_context(...)` in `src/app.mo` failed with `E0098: a fake capability is made only in a test, example or promise`. Additionally, `mo test --only roundtrip_http_url src/link-url.mo` failed with `--only does not name an example, promise, test or recovery check` unless given the full `LinkUrl.roundtrip_http_url.promise.1` ID.
- **Impact:** Minor test boilerplate across multi-test files and extra `--list` lookups when filtering tests.
- **Workaround:** Constructed fakes directly inside each `test` block and passed them as capability arguments into `make_test_context`.
- **Proposed upstream Phase 7 fix:** Add a `test fn` helper form (callable only from `test`/`examples`/`promise` blocks, preserving fake isolation) and allow substring matching or "did you mean ...?" hints in `mo test --only`.

### `DF-009` — `mo serve --data DIR` roots `Sqlite` in `DIR` but roots `Files` and `Command` in the source directory
- **Observed:** Running `mo serve /tmp/p/probe.mo --data /tmp/p/data --port 0` showed `sqlite.open("db.sqlite")` creating `/tmp/p/data/db.sqlite`, while `files.exists?("db.sqlite")` returned `false` and `command.run("pwd", [], 5.seconds)` printed `/tmp/p` — contradicting `mo serve --help` (`--data DIR: data/root directory for server files, state, and SQLite`).
- **Impact:** Under `mo serve`, `Files` and `Command` cannot see SQLite databases created inside `--data DIR` and inadvertently resolve relative paths against the application source directory.
- **Workaround:** Guarded `chmod 600` in `Store.open_private_database` with `if files.exists?(path)` and run `mo serve` with `umask 077` (`UMask=0077` in systemd) so SQLite files are born `0600` atomically.
- **Proposed upstream Phase 7 fix:** Confine `Files`, `ReadFiles`, `Command`, and `Sqlite` uniformly to `--data DIR` (or expose `--root` vs `--data` explicitly) in `mo serve`.

### `DF-010` — Slow cold-start load-time Cranelift JIT (~4.8s) on a 21-module app
- **Observed:** Starting `mo serve --engine jit src/main.mo --data ...` (21 modules, ~4.5k lines including `arvo-auth` + `arvo-web`) took `4819 ms` before `/health` responded, whereas `--engine vm` entered `main` in `< 500 ms`.
- **Impact:** Sluggish cold restarts during development loops and short container/systemd healthcheck windows.
- **Proposed upstream Phase 7 fix:** Parallelize per-function Cranelift compilation across cores, cache compiled objects by bytecode digest, or support tiered VM→JIT promotion for cold startup.

### `DF-011` — Minor stdlib doc & API inconsistencies (`SseStream.write_event`, `Web.*_stop`, `Simulation.restart`)
- **Observed:**
  1. `mo doc HttpServer.SseStream.write_event` prints `fn(HttpServer.SseStream, Option(Text), Option(Text), Text)` without parameter names; empirical probing showed the order is `(event_name, event_id, data)`.
  2. `Web.pubsub_stop` returns `Bool`, while `Web.job_pool_stop` returns `Unit` (even though `Web.job_pool_drain` returns `Bool`).
  3. Calling `Actor.restart(coord)` on a live actor raises `bug: Simulation.restart needs a crashed or stopped service`, referencing the old `Simulation` module name instead of `Actor`.
- **Proposed upstream Phase 7 fix:** Emit parameter names in `mo doc` for all `HttpServer.*` primitives, align `Web.*_stop` return types, and update the runtime panic text to `Actor.restart`.

### `DF-012` — `E0101` blocks read-only actor `calls` returning `State`, and `mo serve --data` requires pre-created `DIR`
- **Observed:** A read-only actor call `fn snapshot(state: SyncState, _now: Time) : SyncState` failed with `E0101: a service tool returns only its state` (treating it as an accidental timer signature), requiring a separate identical `SyncStatus` projection struct. Separately, `mo serve --data /nonexistent` errors with `E1409: No such file or directory`.
- **Workaround:** Defined `SyncStatus` as a distinct read-only projection struct in `src/sync-coord.mo` and pre-created `--data` directory.
- **Proposed upstream Phase 7 fix:** Allow an explicit read-only annotation (or distinguish timers purely by the `every` clause rather than return type equality) and consider a clearer hint or `--create-data` option for `mo serve --data`.

### `DF-013` — `use UpgradeOld` forces a two-step `mo push` to keep the repo `mo check`-clean
- **Observed:** Migrating `SyncCoordinator`'s `SyncState` from `v0.1` to `v0.2` via `mo diff` → `mo rehearse` → `mo push --migrate SyncCoord.migrate_v1_to_v2` worked cleanly (`activated ordinal 1 at sequence 1`), but any module containing `use UpgradeOld` fails standalone `mo check` / `mo test` with `E0034: .../upgrade-old.mo can't be read`.
- **Impact:** Teams cannot commit a migration function in their repo and keep CI green; they must construct a transient migration directory, push it, and then immediately perform a second `mo push` with the clean `UpgradeOld`-free source tree.
- **Workaround:** Staged a transient `~/mo-links-v02-mig` directory for Push #1 (`--migrate`), then pushed clean `~/mo-links-v02` as Push #2.
- **Proposed upstream Phase 7 fix:** Support an optional separate migration file flag (`--migrate-file migrations/v1_to_v2.mo --migrate Migrate.v1_to_v2`) or conditional `migration fn` blocks ignored outside `--upgrade-from`/`--migrate` so the main repo always stays `mo check`/`mo test`-clean in a single push.

### `DF-014` — Stdlib `Web.pubsub_start` and `Web.job_pool_start` pin the `old` generation across `mo push` (`E1415`)
- **Observed:** After Push #1 (`v0.1 → v0.2-mig`) activated ordinal 1 cleanly on `mo-links.exe.xyz`, running Push #2 (`v0.2-mig → clean v0.2`) failed after the 5-second drain with:
  `error E1415: old generation still pinned by process(es) p2, p3, p4, p5, p6, p7, p8; pass --force-purge to terminate them`.
  Those 7 processes are the long-lived `Web.PubSub` broker and `Web.JobPool` supervisor + workers started in `src/main.mo`.
- **Impact:** Every Mo web service using stdlib `Web.pubsub_start` or `Web.job_pool_start` can live-upgrade once, then blocks all subsequent `mo push` calls with `E1415` until `--force-purge` kills its broker and worker pool!
- **Workaround:** Passed `--force-purge` for Push #2, then restarted `mo-links.service` so fresh `v0.2.0` PubSub and JobPool processes spawned cleanly.
- **Proposed upstream Phase 7 fix:** Update `lib/web.mo` (`pubsub_start`, `job_pool_start`) and `lib/supervisor.mo` receive loops to use `receive_signal` and call `Process.swap` on `Process.CodeSwap`, and add a multi-push (`push #1` → `push #2`) integration test in `robertguss/mo` covering `Web.PubSub` + `Web.JobPool` + `HttpServer`.

### `DF-015` — Row counts include trigger writes

With Mo 0.9.5, run the following test in `src/store.mo` using `mo test --only Store src/main.mo`.

```mo
test "a single link update also writes the FTS index"
  db = must_ok_store(open_database(Sqlite.fake(), "changes.sqlite"))
  clock = Clock.fixed(Time.parse("2026-12-09T10:00:00Z") or stop "now")
  assert init_schema(db, clock) == Ok(Unit)
  _saved = must_ok_store(save_unsorted(db, clock, "https://example.com/item", "", "", ""))
  changed = must_ok_store(db.execute("UPDATE links SET title = 'new' WHERE id = 1", []))
  assert changed.changes > 1
end
```

The full-text index trigger contributes to the connection's total change count. Testing
`changes == 1` caused workers to skip a successful claim. The archive query now uses
`UPDATE ... RETURNING` to retrieve the claimed row.

### `DF-016` — Upgrade replay fails before the candidate can fix old callers

On a disposable copy of a populated 0.2.0 data folder with an unreplayed log tail from Mo
0.9.5 before the Boolean Web shutdown change, run the new runtime with
`mo serve src/main.mo --data COPY --upgrade`. The corrected candidate passes `mo check`,
but startup returns E1429. Checking the recorded source with the new runtime reports E0053
and E0056 at the two test calls to `Web.job_pool_stop`.

On a fresh copy with no pending work and networking disabled, keep the old runtime and
change both recorded test calls to `_stopped = Web.job_pool_stop(procs, pool)`. Run
`mo serve src/main.mo --data COPY --upgrade` with this intermediate source and stop cleanly.
Repeat with the new runtime and final source containing both assertions. Restart without
`--upgrade`. Verify the coordinator fields and compare archive counts against SQLite.

### `DF-017` — Linux binary from mise fails before startup

On the development VM, run `mise which mo` and `mo --version`. The executable under
`mise/installs/github-robertguss-mo/latest` reports that `libm.so.6` lacks
`GLIBC_2.43`. Build the matching Mo checkout with `cargo build --release --bin mo`
and run its `target/release/mo` directly. The same executable ran on the application VM.
