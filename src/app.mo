module App
expose AppContext(..), build_router
use Auth
use Form
use HttpServer
use Inertia
use Json
use OwnerAuth
use Session
use Store
use Web
use WebTest

struct AppContext
  sqlite: Sqlite
  db_path: Text
  clock: Clock
  rng: SecureRandom
  auth: OwnerAuth.OwnerConfig
end

struct HealthPayload
  status: Text
  service: Text
  version: Text
end

struct ErrorPayload
  error: Text
end

struct LoginPayload
  password: Text
end

fn wants_json?(req: HttpServer.Request) : Bool
  accept = (req.header("Accept") or "").ascii_lowercase
  ct = (req.header("Content-Type") or "").ascii_lowercase
  accept.contains?("application/json") or ct.starts_with?("application/json")
end

fn security_headers(
  ctx: AppContext,
  wctx: Web.Context,
  next: fn(AppContext, Web.Context) : HttpServer.Response
) : HttpServer.Response
  next(ctx, wctx).with_header("X-Content-Type-Options", "nosniff").with_header(
    "X-Frame-Options",
    "DENY"
  ).with_header("Referrer-Policy", "same-origin").with_header("Cache-Control", "no-store")
end

fn login_page_html(error_message: Option(Text)) : Text
  err_block = case error_message
    Some(msg): "<p role=\"alert\">#{Inertia.escape_html(msg)}</p>"
    None: ""
  end
  "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>Sign in — mo-links</title></head><body><main><h1>mo-links</h1>#{err_block}<form method=\"post\" action=\"/login\"><label for=\"password\">Password</label><input id=\"password\" name=\"password\" type=\"password\" autocomplete=\"current-password\" required><button type=\"submit\">Sign in</button></form></main></body></html>"
end

fn home_page_html(collection_count: Int, unsorted_count: Int, csrf_token: Text) : Text
  escaped_csrf = Inertia.escape_html(csrf_token)
  "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>mo-links</title></head><body><main><h1>mo-links</h1><p>Collections: #{collection_count} | Unsorted: #{unsorted_count}</p><form method=\"post\" action=\"/logout\"><input type=\"hidden\" name=\"_csrf\" value=\"#{escaped_csrf}\"><button type=\"submit\">Sign out</button></form></main></body></html>"
end

fn unauthorized_response(req: HttpServer.Request) : HttpServer.Response
  if wants_json?(req)
    HttpServer.json_status(401, ErrorPayload(error: "unauthorized"))
  else
    HttpServer.redirect_see_other("/login")
  end
end

fn extract_login_password(req: HttpServer.Request) : Option(Text)
  ct = (req.header("Content-Type") or "").ascii_lowercase
  if ct.starts_with?("application/json")
    case Json.decode[LoginPayload](req.body)
      Ok(payload): Some(payload.password)
      Error(_): None
    end
  else
    case Form.parse_urlencoded(req)
      Ok(fields): Form.field(fields, "password")
      Error(_): None
    end
  end
end

fn extract_form_csrf(req: HttpServer.Request) : Option(Text)
  case Form.parse_urlencoded(req)
    Ok(fields): Form.field(fields, "_csrf")
    Error(_): None
  end
end

fn handle_health(ctx: AppContext, _wctx: Web.Context) : HttpServer.Response
  db = case Store.open_database(ctx.sqlite, ctx.db_path)
    Ok(d): d
    Error(_): return HttpServer.json_status(503, ErrorPayload(error: "database unavailable"))
  end
  case db.query("SELECT 1", [])
    Ok(_): HttpServer.json_status(
      200,
      HealthPayload(status: "ok", service: "mo-links", version: "0.1.0")
    )
    Error(_): HttpServer.json_status(503, ErrorPayload(error: "database unavailable"))
  end
end

fn load_session_for_request(ctx: AppContext, req: HttpServer.Request) : Result(
  (Sqlite.Database, Option(Session.Session)),
  HttpServer.Response
)
  db = case Store.open_database(ctx.sqlite, ctx.db_path)
    Ok(d): d
    Error(_): return Error(HttpServer.json_status(503, ErrorPayload(error: "database unavailable")))
  end
  sess = case OwnerAuth.load_owner_session(req, db, ctx.clock, ctx.auth)
    Ok(s): s
    Error(_): return Error(HttpServer.json_status(500, ErrorPayload(error: "session error")))
  end
  Ok((db, sess))
end

fn handle_login_get(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  case load_session_for_request(ctx, wctx.request)
    Error(res): res
    Ok((_, Some(_))): HttpServer.redirect_see_other("/")
    Ok((_, None)): HttpServer.html(200, login_page_html(None))
  end
end

fn handle_login_post(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  password = extract_login_password(wctx.request) or ""
  if not OwnerAuth.verify_owner_password(ctx.auth, password)
    res = if wants_json?(wctx.request)
      HttpServer.json_status(401, ErrorPayload(error: "invalid credentials"))
    else
      HttpServer.html(401, login_page_html(Some("Invalid password.")))
    end
    return res
  end

  db = case Store.open_database(ctx.sqlite, ctx.db_path)
    Ok(d): d
    Error(_): return HttpServer.json_status(503, ErrorPayload(error: "database unavailable"))
  end
  case OwnerAuth.create_owner_session(db, ctx.rng, ctx.clock, ctx.auth)
    Ok((sess, cookie_val)): OwnerAuth.login_redirect("/", sess, cookie_val, ctx.auth)
    Error(_): HttpServer.json_status(500, ErrorPayload(error: "session creation failed"))
  end
end

fn handle_logout_post(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  (db, maybe_sess) = case load_session_for_request(ctx, wctx.request)
    Ok(v): v
    Error(res): return res
  end
  sess = case maybe_sess
    Some(s): s
    None: return HttpServer.json_status(401, ErrorPayload(error: "unauthorized"))
  end
  form_csrf = extract_form_csrf(wctx.request)
  if not OwnerAuth.verify_csrf_request(wctx.request, form_csrf, sess)
    return HttpServer.json_status(403, ErrorPayload(error: "invalid csrf token"))
  end
  case OwnerAuth.revoke_owner_session(db, sess)
    Ok(_): OwnerAuth.logout_redirect("/login", ctx.auth)
    Error(_): HttpServer.json_status(500, ErrorPayload(error: "logout failed"))
  end
end

fn handle_home(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  (db, maybe_sess) = case load_session_for_request(ctx, wctx.request)
    Ok(v): v
    Error(res): return res
  end
  sess = case maybe_sess
    Some(s): s
    None: return unauthorized_response(wctx.request)
  end
  cols = case Store.list_collections(db)
    Ok(c): c
    Error(_): return HttpServer.json_status(500, ErrorPayload(error: "storage error"))
  end
  unsorted = case Store.list_links_by_view(db, Store.Unsorted, 200, 0)
    Ok(u): u
    Error(_): return HttpServer.json_status(500, ErrorPayload(error: "storage error"))
  end
  HttpServer.html(200, home_page_html(cols.size, unsorted.size, sess.csrf_token))
end

fn build_router() : Web.Router(AppContext)
  Web.new[AppContext]().wrap(security_headers).get("/health", handle_health).get(
    "/login",
    handle_login_get
  ).post("/login", handle_login_post).post("/logout", handle_logout_post).get("/", handle_home)
end

fn must_ok_app(res: Result(A, B)) : A
  case res
    Ok(v): v
    Error(_): stop "unexpected app test error"
  end
end

fn make_test_context(sql: Sqlite, clock: Clock, rng: SecureRandom, env: Env, db_path: Text) : AppContext
  db = must_ok_app(Store.open_database(sql, db_path))
  _init = must_ok_app(Store.init_schema(db, clock))
  cfg = must_ok_app(OwnerAuth.config_from_env(env))
  AppContext(sqlite: sql, db_path: db_path, clock: clock, rng: rng, auth: cfg)
end

fn header_values(headers: List((Text, Text)), name: Text) : List(Text)
  target = name.ascii_lowercase
  headers.filter(fn(h) h.0.ascii_lowercase == target end).map(fn(h) h.1 end)
end

fn extract_cookie_pair(set_cookie_lines: List(Text), name: Text) : Option(Text)
  prefix = "#{name}="
  for line in set_cookie_lines
    first = (line.split(";").first or "").trim
    if first.starts_with?(prefix)
      return first.drop_prefix(prefix)
    end
  end
  None
end

test "auth routes enforce unauthenticated redirect/401, login cookies, CSRF refusal, and logout revocation"
  t0 = Time.parse("2026-12-09T14:00:00Z") or stop "t0"
  rng = SecureRandom.seeded(41)
  pw_hash = must_ok_app(Auth.hash_password(rng, "test-owner-passphrase"))
  env = Env.of({
    "MO_LINKS_OWNER_PASSWORD_HASH": pw_hash,
    "MO_LINKS_SESSION_SECRET": "test-session-secret-at-least-32-bytes-long",
    "MO_LINKS_API_TOKEN": "test_api_bearer_token"
  })
  ctx = make_test_context(Sqlite.fake(), Clock.fixed(t0), rng, env, "app-routes.sqlite")
  router = build_router()

  health = Web.handle(router, ctx, HttpServer.get("/health"))
  assert health.status == 200
  assert (health.body_text or "").contains?("\"status\":\"ok\"")
  assert health.header("X-Content-Type-Options") == Some("nosniff")
  assert health.header("X-Frame-Options") == Some("DENY")
  assert health.header("Cache-Control") == Some("no-store")

  unauth_browser = Web.handle(router, ctx, HttpServer.get("/"))
  assert unauth_browser.status == 303
  assert WebTest.redirect_location(unauth_browser) == Some("/login")

  unauth_json = Web.handle(
    router,
    ctx,
    HttpServer.get("/").with_header("Accept", "application/json")
  )
  assert unauth_json.status == 401

  login_form = Web.handle(router, ctx, HttpServer.get("/login"))
  assert login_form.status == 200
  assert (login_form.body_text or "").contains?("action=\"/login\"")

  bad_login = Web.handle(
    router,
    ctx,
    HttpServer.post("/login").with_bytes(
      "password=wrong-pass".bytes,
      "application/x-www-form-urlencoded"
    )
  )
  assert bad_login.status == 401
  assert bad_login.headers_named("Set-Cookie") == []

  bad_json_login = Web.handle(
    router,
    ctx,
    HttpServer.post("/login").with_bytes("{\"password\":\"nope\"}".bytes, "application/json")
  )
  assert bad_json_login.status == 401
  assert bad_json_login.headers_named("Set-Cookie") == []

  good_login = Web.handle(
    router,
    ctx,
    HttpServer.post("/login").with_bytes(
      "password=test-owner-passphrase".bytes,
      "application/x-www-form-urlencoded"
    )
  )
  assert good_login.status == 303
  assert WebTest.redirect_location(good_login) == Some("/")
  set_cookies = good_login.headers_named("Set-Cookie")
  assert set_cookies.size == 2
  assert (set_cookies.get(0) or "").starts_with?("mo_links_session=")
  assert (set_cookies.get(0) or "").contains?("HttpOnly")
  assert (set_cookies.get(0) or "").contains?("SameSite=Lax")
  assert (set_cookies.get(0) or "").contains?("Secure")
  assert (set_cookies.get(1) or "").starts_with?("XSRF-TOKEN=")

  client = WebTest.absorb(WebTest.new(), good_login)
  assert WebTest.cookie(client, "mo_links_session") != None
  assert WebTest.cookie(client, "XSRF-TOKEN") != None

  home = Web.handle(router, ctx, WebTest.prepare(client, HttpServer.get("/")))
  assert home.status == 200
  assert (home.body_text or "").contains?("Collections: 0 | Unsorted: 0")

  already_logged_in = Web.handle(router, ctx, WebTest.prepare(client, HttpServer.get("/login")))
  assert already_logged_in.status == 303
  assert WebTest.redirect_location(already_logged_in) == Some("/")

  logout_no_csrf = Web.handle(
    router,
    ctx,
    WebTest.prepare_without_csrf(client, HttpServer.post("/logout"))
  )
  assert logout_no_csrf.status == 403

  logout_bad_csrf = Web.handle(
    router,
    ctx,
    WebTest.prepare_without_csrf(
      client,
      HttpServer.post("/logout").with_header("X-XSRF-TOKEN", "forged-token")
    )
  )
  assert logout_bad_csrf.status == 403

  still_authed = Web.handle(router, ctx, WebTest.prepare(client, HttpServer.get("/")))
  assert still_authed.status == 200

  unauth_logout = Web.handle(router, ctx, HttpServer.post("/logout"))
  assert unauth_logout.status == 401

  logout_ok = Web.handle(router, ctx, WebTest.prepare(client, HttpServer.post("/logout")))
  assert logout_ok.status == 303
  assert WebTest.redirect_location(logout_ok) == Some("/login")
  logged_out_client = WebTest.absorb(client, logout_ok)
  assert WebTest.cookie(logged_out_client, "mo_links_session") == None

  replay_old_cookie = Web.handle(router, ctx, WebTest.prepare(client, HttpServer.get("/")))
  assert replay_old_cookie.status == 303
  assert WebTest.redirect_location(replay_old_cookie) == Some("/login")
end

test "logout accepts valid form _csrf field and HttpServer.fake runs full transport flow"
  t0 = Time.parse("2026-12-09T14:00:00Z") or stop "t0"
  rng = SecureRandom.seeded(73)
  pw_hash = must_ok_app(Auth.hash_password(rng, "test-owner-passphrase"))
  env = Env.of({
    "MO_LINKS_OWNER_PASSWORD_HASH": pw_hash,
    "MO_LINKS_SESSION_SECRET": "test-session-secret-at-least-32-bytes-long",
    "MO_LINKS_API_TOKEN": "test_api_bearer_token"
  })
  ctx = make_test_context(Sqlite.fake(), Clock.fixed(t0), rng, env, "app-transport.sqlite")
  router = build_router()
  http = HttpServer.fake()
  procs = Processes.simulated(7)

  (port, srv) = must_ok_app(Web.start(router, ctx, http, procs, HttpServer.config("127.0.0.1", 0)))

  (st_health, _, r_health) = must_ok_app(
    http.open_fake(port, "GET", "/health", [], [], Bytes.empty, 5.seconds)
  )
  body_health = must_ok_app(HttpServer.read_all_chunks(r_health, 5.seconds)).decode_utf8 or ""
  assert st_health == 200
  assert body_health.contains?("\"service\":\"mo-links\"")

  (st_login, hdrs_login, r_login) = must_ok_app(
    http.open_fake(
      port,
      "POST",
      "/login",
      [],
      [("Content-Type", "application/json")],
      "{\"password\":\"test-owner-passphrase\"}".bytes,
      5.seconds
    )
  )
  _ = must_ok_app(HttpServer.read_all_chunks(r_login, 5.seconds))
  assert st_login == 303
  set_cookies = header_values(hdrs_login, "Set-Cookie")
  sess_val = extract_cookie_pair(set_cookies, "mo_links_session") or stop "missing session cookie"
  xsrf_val = extract_cookie_pair(set_cookies, "XSRF-TOKEN") or stop "missing xsrf cookie"
  cookie_hdr = "mo_links_session=#{sess_val}; XSRF-TOKEN=#{xsrf_val}"

  (st_home, _, r_home) = must_ok_app(
    http.open_fake(port, "GET", "/", [], [("Cookie", cookie_hdr)], Bytes.empty, 5.seconds)
  )
  body_home = must_ok_app(HttpServer.read_all_chunks(r_home, 5.seconds)).decode_utf8 or ""
  assert st_home == 200
  assert body_home.contains?("name=\"_csrf\"")

  (st_logout_csrf_fail, _, r_fail) = must_ok_app(
    http.open_fake(
      port,
      "POST",
      "/logout",
      [],
      [("Cookie", cookie_hdr), ("Content-Type", "application/x-www-form-urlencoded")],
      "_csrf=wrong".bytes,
      5.seconds
    )
  )
  _ = must_ok_app(HttpServer.read_all_chunks(r_fail, 5.seconds))
  assert st_logout_csrf_fail == 403

  (st_logout_ok, _, r_logout) = must_ok_app(
    http.open_fake(
      port,
      "POST",
      "/logout",
      [],
      [("Cookie", cookie_hdr), ("Content-Type", "application/x-www-form-urlencoded")],
      "_csrf=#{xsrf_val}".bytes,
      5.seconds
    )
  )
  _ = must_ok_app(HttpServer.read_all_chunks(r_logout, 5.seconds))
  assert st_logout_ok == 303

  (st_after, _, r_after) = must_ok_app(
    http.open_fake(
      port,
      "GET",
      "/",
      [],
      [("Cookie", cookie_hdr), ("Accept", "application/json")],
      Bytes.empty,
      5.seconds
    )
  )
  _ = must_ok_app(HttpServer.read_all_chunks(r_after, 5.seconds))
  assert st_after == 401

  assert HttpServer.shutdown(procs, srv, 5.seconds)
end
