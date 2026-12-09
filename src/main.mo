module Main
use App
use Command
use HttpServer
use OwnerAuth
use Store
use Web

struct ServerSettings
  db_path: Text
  host: Text
  port: Int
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

fn settings_from_env(env: Env) : Result(ServerSettings, Text)
  raw_db = (env.get("MO_LINKS_DB_PATH") or "").trim
  db_path = if raw_db.empty?: "mo-links.sqlite" else: raw_db
  raw_host = (env.get("MO_LINKS_HOST") or "").trim
  host = if raw_host.empty?: "127.0.0.1" else: raw_host
  port = try parse_port(env.get("MO_LINKS_PORT"))
  Ok(ServerSettings(db_path: db_path, host: host, port: port))
end

fn auth_error_message(err: OwnerAuth.AuthConfigError) : Text
  case err
    OwnerAuth.MissingEnv(name: n): "missing required environment variable: #{n}"
    OwnerAuth.WeakSessionSecret: "MO_LINKS_SESSION_SECRET must be at least 16 bytes"
    OwnerAuth.KeyDerivationFailed: "failed to derive session encryption key"
  end
end

fn main(
  env: Env,
  sqlite: Sqlite,
  files: Files,
  command: Command,
  clock: Clock,
  rng: SecureRandom,
  http: HttpServer,
  processes: Processes,
  console: Console
)
  settings = case settings_from_env(env)
    Ok(s): s
    Error(msg):
      console.error("mo-links config error: #{msg}")
      return Unit
  end

  auth_cfg = case OwnerAuth.config_from_env(env)
    Ok(c): c
    Error(e):
      console.error("mo-links auth config error: #{auth_error_message(e)}")
      return Unit
  end

  db = case Store.open_private_database(sqlite, files, command, settings.db_path)
    Ok(d): d
    Error(e):
      console.error("mo-links database open error: #{e.to_text}")
      return Unit
  end

  case Store.init_schema(db, clock)
    Ok(_): Unit
    Error(e):
      console.error("mo-links schema init error: #{e.to_text}")
      return Unit
  end

  ctx = App.AppContext(
    sqlite: sqlite,
    db_path: settings.db_path,
    clock: clock,
    rng: rng,
    auth: auth_cfg
  )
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

test "settings_from_env defaults and main reports missing required auth env cleanly"
  defaults = case settings_from_env(Env.of({}))
    Ok(s): s
    Error(_): stop "expected defaults"
  end
  assert defaults.db_path == "mo-links.sqlite"
  assert defaults.host == "127.0.0.1"
  assert defaults.port == 8080

  custom = case settings_from_env(
    Env.of({"MO_LINKS_DB_PATH": "data.sqlite", "MO_LINKS_HOST": "0.0.0.0", "MO_LINKS_PORT": "9090"})
  )
    Ok(s): s
    Error(_): stop "expected custom"
  end
  assert custom.db_path == "data.sqlite"
  assert custom.host == "0.0.0.0"
  assert custom.port == 9090

  console = Console.fake()
  t0 = Time.parse("2026-12-09T15:00:00Z") or stop "t0"
  main(
    Env.of({}),
    Sqlite.fake(),
    Files.in_memory({}),
    Command.fake(Command.replies([])),
    Clock.fixed(t0),
    SecureRandom.seeded(1),
    HttpServer.fake(),
    Processes.simulated(1),
    console
  )
  assert console.printed_errors == [
    "mo-links auth config error: missing required environment variable: MO_LINKS_OWNER_PASSWORD_HASH"
  ]
end
