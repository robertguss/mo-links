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
- **Observed:** A pure property helper `roundtrip_http_url(https?: Bool, slug: Text, keep_val: Text, track_val: Text)` calling `Url.encode_query` and `canonicalize` (`Url.parse` + `Url.query_params` + `Url.encode_query`) ran 20 trials in `0.339s` (~17 ms/trial in the VM) and hit `error E1404: promise trial interrupted before its outcome was known: the promise's monotonic deadline expired` at `2.101s` under default 200 trials. In a multi-check run, the timed-out promise was excluded from the final `51 passed, 2 failed, 0 stopped` totals; under `--only`, no totals line was printed at all.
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
