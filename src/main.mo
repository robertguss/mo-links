module Main
use App
use Archiver
use Auth
use Command
use Events
use HttpServer
use OwnerAuth
use Store
use SyncCoord
use Web

struct ServerSettings
  db_path: Text
  host: Text
  port: Int
  workers: Int
end

fn parse_port(raw: Option(Text)) : Result(Int, Text)
  examples
    parse_port(None) == Ok(8080)
    parse_port(Some("3000")) == Ok(3000)
    parse_port(Some("0")) == Error("MO_LINKS_PORT must be between 1 and 65535")
    parse_port(Some("70000")) == Error("MO_LINKS_PORT must be between 1 and 65535")
    parse_port(Some("abc")) == Error("MO_LINKS_PORT must be an integer")
  end

  text = case raw
    None: return Ok(8080)
    Some(v): v.trim
  end
  return Ok(8080) if text.empty?
  port = try text.to_int.or_fail("MO_LINKS_PORT must be an integer")
  return Error("MO_LINKS_PORT must be between 1 and 65535") if port < 1 or port > 65535
  Ok(port)
end

fn parse_workers(raw: Option(Text)) : Int
  text = (raw or "").trim
  return Archiver.default_worker_concurrency if text.empty?
  n = text.to_int or Archiver.default_worker_concurrency
  return 1 if n < 1
  return 16 if n > 16
  n
end

fn settings_from_env(env: Env) : Result(ServerSettings, Text)
  raw_db = (env.get("MO_LINKS_DB_PATH") or "").trim
  db_path = if raw_db.empty?: "mo-links.sqlite" else: raw_db
  raw_host = (env.get("MO_LINKS_HOST") or "").trim
  host = if raw_host.empty?: "127.0.0.1" else: raw_host
  port = try parse_port(env.get("MO_LINKS_PORT"))
  workers = parse_workers(env.get("MO_LINKS_WORKERS"))
  Ok(ServerSettings(db_path: db_path, host: host, port: port, workers: workers))
end

fn auth_error_message(err: OwnerAuth.AuthConfigError) : Text
  case err
    OwnerAuth.MissingEnv(name: n): "missing required environment variable: #{n}"
    OwnerAuth.WeakSessionSecret: "MO_LINKS_SESSION_SECRET must be at least 16 bytes"
    OwnerAuth.KeyDerivationFailed: "failed to derive session encryption key"
  end
end

fn bootstrap(
  env: Env,
  sqlite: Sqlite,
  files: Files,
  command: Command,
  network: Network,
  clock: Clock,
  rng: SecureRandom,
  processes: Processes,
  coordinator: SyncCoord.SyncCoordinator
) : Result((ServerSettings, App.AppContext), Text)
  settings = try settings_from_env(env).map_error(fn(m) "mo-links config error: #{m}" end)
  auth_cfg = try OwnerAuth.config_from_env(env).map_error(
    fn(e) "mo-links auth config error: #{auth_error_message(e)}" end
  )
  db = try Store.open_private_database(sqlite, files, command, settings.db_path).map_error(
    fn(e) "mo-links database open error: #{e.to_text}" end
  )
  try Store.init_schema(db, clock).map_error(fn(e) "mo-links schema init error: #{e.to_text}" end)
  broker = try Events.start_broker(processes).map_error(
    fn(e) "mo-links event broker error: #{e.to_text}" end
  )
  wctx = Archiver.WorkerContext(
    sqlite: sqlite,
    db_path: settings.db_path,
    network: network,
    clock: clock,
    events: Some(broker),
    coordinator: Some(coordinator)
  )
  pool = try Archiver.start_pool(processes, wctx, settings.workers).map_error(
    fn(e) "mo-links archiver pool error: #{e.to_text}" end
  )
  through = try Store.pending_through(db).map_error(
    fn(e) "mo-links recovery query error: #{e.to_text}" end
  )
  try Archiver.resume_pending(processes, wctx, pool, through).map_error(
    fn(e) "mo-links recovery spawn error: #{e.to_text}" end
  )
  ctx = App.AppContext(
    sqlite: sqlite,
    db_path: settings.db_path,
    network: network,
    env: env,
    clock: clock,
    rng: rng,
    processes: processes,
    events: Some(broker),
    archiver: Some(pool),
    coordinator: Some(coordinator),
    auth: auth_cfg
  )
  Ok((settings, ctx))
end

fn main(
  env: Env,
  sqlite: Sqlite,
  files: Files,
  command: Command,
  network: Network,
  clock: Clock,
  rng: SecureRandom,
  http: HttpServer,
  processes: Processes,
  coordinator: SyncCoord.SyncCoordinator,
  console: Console
)
  (settings, ctx) = case bootstrap(
    env,
    sqlite,
    files,
    command,
    network,
    clock,
    rng,
    processes,
    coordinator
  )
    Ok(pair): pair
    Error(msg):
      console.error(msg)
      return Unit
  end

  router = App.build_router()
  confined_http = http.allow_bind(settings.host, settings.port)
  cfg = HttpServer.config(settings.host, settings.port)

  listener = case HttpServer.listen(confined_http, cfg)
    Ok(l): l
    Error(e):
      console.error("mo-links listen error: #{e.to_text}")
      return Unit
  end

  console.print("mo-links listening on http://#{settings.host}:#{settings.port}")
  case Web.serve(router, ctx, listener, processes)
    Ok(_): Unit
    Error(e): console.error("mo-links server stopped with error: #{e.to_text}")
  end
end

test "bootstrap validates settings, starts event broker and archiver pool, and connects SyncCoordinator"
  t0 = Time.parse("2026-12-09T15:00:00Z") or stop "t0"
  clock = Clock.fixed(t0)
  rng = SecureRandom.seeded(9)
  procs = Processes.simulated(9)
  coord = Actor.start_at(SyncCoord.SyncCoordinator, t0)
  pw_hash = case Auth.hash_password(rng, "boot-pass")
    Ok(h): h
    Error(_): stop "hash failed"
  end

  bad_port_env = Env.of({"MO_LINKS_PORT": "99999"})
  case bootstrap(
    bad_port_env,
    Sqlite.fake(),
    Files.in_memory({}),
    Command.fake(Command.replies([])),
    Network.fake({}),
    clock,
    rng,
    procs,
    coord
  )
    Error(msg): assert msg == "mo-links config error: MO_LINKS_PORT must be between 1 and 65535"
    Ok(_): assert false
  end

  good_env = Env.of({
    "MO_LINKS_DB_PATH": "links.sqlite",
    "MO_LINKS_HOST": "127.0.0.1",
    "MO_LINKS_PORT": "9090",
    "MO_LINKS_WORKERS": "2",
    "MO_LINKS_OWNER_PASSWORD_HASH": pw_hash,
    "MO_LINKS_SESSION_SECRET": "strong-bootstrap-session-secret-32b",
    "MO_LINKS_API_TOKEN": "boot_api_tok"
  })
  cmd_ok = Command.fake(
    Command.replies([(Command.spec("chmod", ["600", "links.sqlite"]), Command.ok_output(""))])
  )
  case bootstrap(
    good_env,
    Sqlite.fake(),
    Files.in_memory({"links.sqlite": ""}),
    cmd_ok,
    Network.fake({}),
    clock,
    rng,
    procs,
    coord
  )
    Ok((settings, ctx)):
      assert settings.db_path == "links.sqlite"
      assert settings.workers == 2
      router = App.build_router()
      assert Web.handle(router, ctx, HttpServer.get("/health")).status == 200
      sync_res = Web.handle(
        router,
        ctx,
        HttpServer.get("/api/sync-status").with_bearer("boot_api_tok")
      )
      assert sync_res.status == 200
      assert (sync_res.body_text or "").contains?("\"auto_archive_enabled?\":true")
      case ctx.archiver
        Some(pool): assert Web.job_pool_stop(procs, pool)
        None: assert false
      end
      case ctx.events
        Some(broker): assert Web.pubsub_stop(procs, broker)
        None: assert false
      end
    Error(_): stop "expected bootstrap Ok"
  end

  console = Console.fake()
  main(
    Env.of({}),
    Sqlite.fake(),
    Files.in_memory({}),
    Command.fake(Command.replies([])),
    Network.fake({}),
    clock,
    rng,
    HttpServer.fake(),
    procs,
    coord,
    console
  )
  assert console.printed_errors == [
    "mo-links auth config error: missing required environment variable: MO_LINKS_OWNER_PASSWORD_HASH"
  ]
end
