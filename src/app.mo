module App
expose AppContext(..), SaveResponse(..), build_router
use Archiver
use Auth
use Events
use Form
use HttpServer
use Inertia
use Json
use LinkUrl
use OwnerAuth
use Process
use Raindrop
use Session
use Store
use SyncCoord
use Web
use WebTest

struct AppContext
  sqlite: Sqlite
  db_path: Text
  network: Network
  env: Env
  clock: Clock
  rng: SecureRandom
  processes: Processes
  events: Option(Pid(Web.PubSubCmd(Events.LinkEvent)))
  archiver: Option(Web.JobPool(Int))
  coordinator: Option(SyncCoord.SyncCoordinator)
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

struct SaveRequest
  url: Text
  title: Option(Text)
  excerpt: Option(Text)
  cover_url: Option(Text)
end

struct SaveResponse
  created: Bool
  duplicate: Bool
  link: Store.Bookmark
end

struct ImportRequest
  token: Option(Text)
  include_trash: Option(Bool)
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

fn sse_auth_gate(
  ctx: AppContext,
  wctx: Web.Context,
  next: fn(AppContext, Web.Context) : HttpServer.Response
) : HttpServer.Response
  if wctx.request.path == "/events"
    if not OwnerAuth.verify_bearer_token(ctx.auth, wctx.request)
      case load_session_for_request(ctx, wctx.request)
        Ok((_, Some(_))): Unit
        Ok((_, None)): return HttpServer.json_status(401, ErrorPayload(error: "unauthorized"))
        Error(res): return res
      end
    end
  end
  next(ctx, wctx)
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
  "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>mo-links</title></head><body><main><h1>mo-links</h1><p>Collections: #{collection_count} | Unsorted: #{unsorted_count}</p><nav><a href=\"/settings\">Settings &amp; Savers</a></nav><form method=\"post\" action=\"/logout\"><input type=\"hidden\" name=\"_csrf\" value=\"#{escaped_csrf}\"><button type=\"submit\">Sign out</button></form></main></body></html>"
end

fn save_page_html(url: Text, title: Text, csrf_token: Text, notice: Option(Text)) : Text
  banner = case notice
    Some(msg): "<p role=\"status\">#{Inertia.escape_html(msg)}</p>"
    None: ""
  end
  "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>Save link — mo-links</title></head><body><main><h1>Save to Unsorted</h1>#{banner}<form method=\"post\" action=\"/save\"><input type=\"hidden\" name=\"_csrf\" value=\"#{Inertia
    .escape_html(csrf_token)}\"><label for=\"url\">URL</label><input id=\"url\" name=\"url\" type=\"url\" value=\"#{Inertia
    .escape_html(url)}\" required><label for=\"title\">Title</label><input id=\"title\" name=\"title\" type=\"text\" value=\"#{Inertia
    .escape_html(title)}\"><button type=\"submit\">Save</button></form><p><a href=\"/\">Back to library</a></p></main></body></html>"
end

fn request_origin(req: HttpServer.Request, secure?: Bool) : Text
  scheme = case req.header("X-Forwarded-Proto")
    Some(proto):
      p = proto.trim.ascii_lowercase
      if p == "http" or p == "https": p else: if secure?: "https" else: "http"
    None: if secure?: "https" else: "http"
  end
  host = (req.header("Host") or "127.0.0.1:8080").trim
  "#{scheme}://#{host}"
end

fn bookmarklet_href(origin: Text) : Text
  "javascript:void(window.open('#{origin}/save?url='+encodeURIComponent(location.href)+'&title='+encodeURIComponent(document.title),'mo_links_save','width=480,height=420'))"
end

fn settings_page_html(origin: Text, csrf_token: Text) : Text
  href = Inertia.escape_html(bookmarklet_href(origin))
  api_endpoint = Inertia.escape_html("#{origin}/api/save")
  escaped_csrf = Inertia.escape_html(csrf_token)
  "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>Settings — mo-links</title></head><body><main><h1>Savers &amp; Settings</h1><section><h2>Safari Bookmarklet</h2><p>Drag this button to your bookmarks bar (uses your signed-in session; no API token embedded):</p><p><a href=\"#{href}\">Save to mo-links</a></p></section><section><h2>iPhone Share Sheet Shortcut</h2><ol><li>Create a Shortcut accepting URLs from the Share Sheet.</li><li>Add Get Contents of URL: POST <code>#{api_endpoint}</code> with header <code>Authorization: Bearer &lt;MO_LINKS_API_TOKEN&gt;</code> and JSON body <code>{\"url\": Shortcut Input}</code>.</li><li>Add Show Notification displaying <code>Saved to mo-links</code>.</li></ol></section><section><h2>Chromium Extension</h2><p>Load unpacked folder <code>extension/</code> in Chrome, Arc, or Brave, open Extension Options, set server URL <code>#{Inertia
    .escape_html(origin)}</code> and your bearer token, then press Alt+Shift+S or click the toolbar icon.</p></section><form method=\"post\" action=\"/logout\"><input type=\"hidden\" name=\"_csrf\" value=\"#{escaped_csrf}\"><button type=\"submit\">Sign out</button></form><p><a href=\"/\">Back to library</a></p></main></body></html>"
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

fn parse_save_request(req: HttpServer.Request) : Result(SaveRequest, Text)
  ct = (req.header("Content-Type") or "").ascii_lowercase
  if ct.starts_with?("application/json")
    case Json.decode[SaveRequest](req.body)
      Ok(payload): Ok(payload)
      Error(_): Error("invalid json body; expected {\"url\": \"https://...\"}")
    end
  else
    case Form.parse_urlencoded(req)
      Ok(fields):
        raw_url = try Form.field(fields, "url").or_fail("missing url field")
        Ok(
          SaveRequest(
            url: raw_url,
            title: Form.field(fields, "title"),
            excerpt: Form.field(fields, "excerpt"),
            cover_url: Form.field(fields, "cover_url")
          )
        )
      Error(_): Error("unsupported content type; use application/json or form-urlencoded")
    end
  end
end

fn url_error_text(err: LinkUrl.UrlError) : Text
  case err
    LinkUrl.EmptyUrl: "url must not be empty"
    LinkUrl.MalformedUrl: "url is malformed"
    LinkUrl.UnsupportedScheme(scheme: s): "unsupported url scheme: #{s}"
    LinkUrl.CredentialsNotAllowed: "credentials in url are not allowed"
    LinkUrl.MalformedHost(host: _): "url host is malformed"
    LinkUrl.InvalidPort: "url port is invalid"
    LinkUrl.PrivateOrLocalHost(host: _): "private or local host is not allowed"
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

fn handle_settings_get(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  (_, maybe_sess) = case load_session_for_request(ctx, wctx.request)
    Ok(v): v
    Error(res): return res
  end
  sess = case maybe_sess
    Some(s): s
    None: return unauthorized_response(wctx.request)
  end
  origin = request_origin(wctx.request, ctx.auth.session_config.secure?)
  HttpServer.html(200, settings_page_html(origin, sess.csrf_token))
end

fn handle_save_get(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  (_, maybe_sess) = case load_session_for_request(ctx, wctx.request)
    Ok(v): v
    Error(res): return res
  end
  sess = case maybe_sess
    Some(s): s
    None: return unauthorized_response(wctx.request)
  end
  prefill_url = wctx.request.query_param("url") or ""
  prefill_title = wctx.request.query_param("title") or ""
  HttpServer.html(200, save_page_html(prefill_url, prefill_title, sess.csrf_token, None))
end

fn handle_save_post(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  (db, maybe_sess) = case load_session_for_request(ctx, wctx.request)
    Ok(v): v
    Error(res): return res
  end
  sess = case maybe_sess
    Some(s): s
    None: return unauthorized_response(wctx.request)
  end
  form_csrf = extract_form_csrf(wctx.request)
  if not OwnerAuth.verify_csrf_request(wctx.request, form_csrf, sess)
    return HttpServer.json_status(403, ErrorPayload(error: "invalid csrf token"))
  end
  payload = case parse_save_request(wctx.request)
    Ok(p): p
    Error(msg): return HttpServer.html(400, save_page_html("", "", sess.csrf_token, Some(msg)))
  end
  case Store.save_unsorted(
    db,
    ctx.clock,
    payload.url,
    payload.title or "",
    payload.excerpt or "",
    payload.cover_url or ""
  )
    Ok(Store.Created(link: saved)):
      Events.publish(ctx.events, Events.from_bookmark("link_saved", saved))
      Archiver.enqueue_link(ctx.archiver, saved.id)
      HttpServer.redirect_see_other("/")
    Ok(Store.Duplicate(link: existing)): HttpServer.html(
      200,
      save_page_html(
        existing.url,
        existing.title,
        sess.csrf_token,
        Some("Already saved in your library.")
      )
    )
    Error(Store.InvalidUrl(e)): HttpServer.html(
      400,
      save_page_html(payload.url, payload.title or "", sess.csrf_token, Some(url_error_text(e)))
    )
    Error(_): HttpServer.json_status(500, ErrorPayload(error: "save failed"))
  end
end

fn handle_api_save(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  db = if OwnerAuth.verify_bearer_token(ctx.auth, wctx.request)
    case Store.open_database(ctx.sqlite, ctx.db_path)
      Ok(d): d
      Error(_): return HttpServer.json_status(503, ErrorPayload(error: "database unavailable"))
    end
  else
    (sess_db, maybe_sess) = case load_session_for_request(ctx, wctx.request)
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
    sess_db
  end

  payload = case parse_save_request(wctx.request)
    Ok(p): p
    Error(msg): return HttpServer.json_status(400, ErrorPayload(error: msg))
  end

  case Store.save_unsorted(
    db,
    ctx.clock,
    payload.url,
    payload.title or "",
    payload.excerpt or "",
    payload.cover_url or ""
  )
    Ok(Store.Created(link: saved)):
      Events.publish(ctx.events, Events.from_bookmark("link_saved", saved))
      Archiver.enqueue_link(ctx.archiver, saved.id)
      HttpServer.json_status(201, SaveResponse(created: true, duplicate: false, link: saved))
    Ok(Store.Duplicate(link: existing)): HttpServer.json_status(
      200,
      SaveResponse(created: false, duplicate: true, link: existing)
    )
    Error(Store.InvalidUrl(e)): HttpServer.json_status(400, ErrorPayload(error: url_error_text(e)))
    Error(_): HttpServer.json_status(500, ErrorPayload(error: "save failed"))
  end
end

fn parse_import_request(req: HttpServer.Request, env: Env) : (Text, Bool)
  ct = (req.header("Content-Type") or "").ascii_lowercase
  if ct.starts_with?("application/json")
    case Json.decode[ImportRequest](req.body)
      Ok(payload):
        tok = (payload.token or (env.get("RAINDROP_TOKEN") or "")).trim
        (tok, payload.include_trash or true)
      Error(_): ((env.get("RAINDROP_TOKEN") or "").trim, true)
    end
  else
    case Form.parse_urlencoded(req)
      Ok(fields):
        raw_tok = Form.field(fields, "raindrop_token") or (env.get("RAINDROP_TOKEN") or "")
        inc_trash = (Form.field(fields, "include_trash") or "true").trim.ascii_lowercase != "false"
        (raw_tok.trim, inc_trash)
      Error(_): ((env.get("RAINDROP_TOKEN") or "").trim, true)
    end
  end
end

fn raindrop_error_response(err: Raindrop.RaindropError) : HttpServer.Response
  case err
    Raindrop.MissingToken: HttpServer.json_status(
      400,
      ErrorPayload(error: "missing raindrop token")
    )
    Raindrop.Unauthorized: HttpServer.json_status(
      401,
      ErrorPayload(error: "raindrop rejected token")
    )
    Raindrop.ApiStatus(status: s): HttpServer.json_status(
      502,
      ErrorPayload(error: "raindrop api returned status #{s}")
    )
    Raindrop.NetworkFailed(_): HttpServer.json_status(
      502,
      ErrorPayload(error: "raindrop network request failed")
    )
    Raindrop.DecodeFailed(_): HttpServer.json_status(
      502,
      ErrorPayload(error: "raindrop response decode failed")
    )
    Raindrop.StorageFailed(_): HttpServer.json_status(
      500,
      ErrorPayload(error: "storage error during import")
    )
  end
end

fn handle_raindrop_import(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  db = if OwnerAuth.verify_bearer_token(ctx.auth, wctx.request)
    case Store.open_database(ctx.sqlite, ctx.db_path)
      Ok(d): d
      Error(_): return HttpServer.json_status(503, ErrorPayload(error: "database unavailable"))
    end
  else
    (sess_db, maybe_sess) = case load_session_for_request(ctx, wctx.request)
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
    sess_db
  end

  (token, include_trash?) = parse_import_request(wctx.request, ctx.env)
  return HttpServer.json_status(400, ErrorPayload(error: "missing raindrop token")) if token.empty?

  case ctx.coordinator
    Some(coord):
      case coord.begin_import
        Ok(_): Unit
        Error(reason): return HttpServer.json_status(409, ErrorPayload(error: reason))
      end
    None: Unit
  end

  case Raindrop.import_all(ctx.network, db, ctx.clock, token, include_trash?)
    Ok(summary):
      case ctx.coordinator
        Some(coord):
          _p = coord.record_import_page(
            summary.pages_fetched,
            summary.collections_synced,
            summary.links_synced
          )
          _done = coord.finish_import
        None: Unit
      end
      case Store.list_pending_link_ids(db, 200)
        Ok(ids):
          for id in ids
            Archiver.enqueue_link(ctx.archiver, id)
          end
        Error(_): Unit
      end
      if wants_json?(wctx.request)
        HttpServer.json_status(200, summary)
      else
        HttpServer.redirect_see_other("/")
      end
    Error(err):
      case ctx.coordinator
        Some(coord): _f = coord.fail_import("raindrop import failed")
        None: Unit
      end
      raindrop_error_response(err)
  end
end

fn handle_sync_status(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  if not OwnerAuth.verify_bearer_token(ctx.auth, wctx.request)
    case load_session_for_request(ctx, wctx.request)
      Ok((_, Some(_))): Unit
      Ok((_, None)): return HttpServer.json_status(401, ErrorPayload(error: "unauthorized"))
      Error(res): return res
    end
  end
  case ctx.coordinator
    Some(coord): HttpServer.json_status(200, coord.status)
    None: HttpServer.json_status(404, ErrorPayload(error: "coordinator not attached"))
  end
end

fn handle_events_sse(ctx: AppContext, _wctx: Web.Context, stream: HttpServer.SseStream) : Unit
  case ctx.events
    Some(broker): Events.stream_events(ctx.processes, broker, stream, None, 15.seconds)
    None:
      _ = case stream.write_event(Some("connected"), None, "{\"status\":\"ok\"}")
        Ok(_): Unit
        Error(_): Unit
      end
      stream.close
  end
end

fn build_router() : Web.Router(AppContext)
  Web.new[AppContext]().wrap(security_headers).wrap(sse_auth_gate).get("/health", handle_health).get(
    "/login",
    handle_login_get
  ).post("/login", handle_login_post).post("/logout", handle_logout_post).get(
    "/settings",
    handle_settings_get
  ).get("/save", handle_save_get).post("/save", handle_save_post).post("/api/save", handle_api_save)
    .post("/import/raindrop", handle_raindrop_import).get("/api/sync-status", handle_sync_status)
    .sse("/events", handle_events_sse).get("/", handle_home)
end

fn must_ok_app(res: Result(A, B)) : A
  case res
    Ok(v): v
    Error(_): stop "unexpected app test error"
  end
end

fn make_test_context(
  sql: Sqlite,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  procs: Processes,
  events: Option(Pid(Web.PubSubCmd(Events.LinkEvent))),
  archiver: Option(Web.JobPool(Int)),
  coord: Option(SyncCoord.SyncCoordinator),
  env: Env,
  db_path: Text
) : AppContext
  db = must_ok_app(Store.open_database(sql, db_path))
  _init = must_ok_app(Store.init_schema(db, clock))
  cfg = must_ok_app(OwnerAuth.config_from_env(env))
  AppContext(
    sqlite: sql,
    db_path: db_path,
    network: net,
    env: env,
    clock: clock,
    rng: rng,
    processes: procs,
    events: events,
    archiver: archiver,
    coordinator: coord,
    auth: cfg
  )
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
  procs = Processes.simulated(41)
  pw_hash = must_ok_app(Auth.hash_password(rng, "test-owner-passphrase"))
  env = Env.of({
    "MO_LINKS_OWNER_PASSWORD_HASH": pw_hash,
    "MO_LINKS_SESSION_SECRET": "test-session-secret-at-least-32-bytes-long",
    "MO_LINKS_API_TOKEN": "test_api_bearer_token"
  })
  ctx = make_test_context(
    Sqlite.fake(),
    Network.fake({}),
    Clock.fixed(t0),
    rng,
    procs,
    None,
    None,
    None,
    env,
    "app-routes.sqlite"
  )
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

  settings = Web.handle(
    router,
    ctx,
    WebTest.prepare(client, HttpServer.get("/settings").with_header("Host", "links.example.com"))
  )
  assert settings.status == 200
  settings_html = settings.body_text or ""
  assert settings_html.contains?("https://links.example.com/save?url=")
  assert settings_html.contains?("https://links.example.com/api/save")
  assert not settings_html.contains?("test_api_bearer_token")

  save_get = Web.handle(
    router,
    ctx,
    WebTest.prepare(
      client,
      HttpServer.get("/save").with_query("url", "https://mo-lang.org/").with_query("title", "Mo")
    )
  )
  assert save_get.status == 200
  assert (save_get.body_text or "").contains?("https://mo-lang.org/")

  save_post_no_csrf = Web.handle(
    router,
    ctx,
    WebTest.prepare_without_csrf(
      client,
      HttpServer.post("/save").with_bytes(
        "url=https%3A%2F%2Fmo-lang.org%2F&title=Mo".bytes,
        "application/x-www-form-urlencoded"
      )
    )
  )
  assert save_post_no_csrf.status == 403

  save_post_ok = Web.handle(
    router,
    ctx,
    WebTest.prepare(
      client,
      HttpServer.post("/save").with_bytes(
        "url=https%3A%2F%2Fmo-lang.org%2F&title=Mo".bytes,
        "application/x-www-form-urlencoded"
      )
    )
  )
  assert save_post_ok.status == 303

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

test "POST /api/save enforces bearer auth, detects canonical duplicates, rejects bad URLs, and broadcasts SSE events"
  t0 = Time.parse("2026-12-09T14:30:00Z") or stop "t0"
  rng = SecureRandom.seeded(83)
  procs = Processes.simulated(83)
  broker = must_ok_app(Events.start_broker(procs))
  pw_hash = must_ok_app(Auth.hash_password(rng, "test-owner-passphrase"))
  env = Env.of({
    "MO_LINKS_OWNER_PASSWORD_HASH": pw_hash,
    "MO_LINKS_SESSION_SECRET": "test-session-secret-at-least-32-bytes-long",
    "MO_LINKS_API_TOKEN": "tok_api_secret_98765"
  })
  ctx = make_test_context(
    Sqlite.fake(),
    Network.fake({}),
    Clock.fixed(t0),
    rng,
    procs,
    Some(broker),
    None,
    None,
    env,
    "api-save.sqlite"
  )
  router = build_router()

  no_auth = Web.handle(
    router,
    ctx,
    HttpServer.post("/api/save").with_bytes(
      "{\"url\":\"https://example.com/a\"}".bytes,
      "application/json"
    )
  )
  assert no_auth.status == 401

  wrong_token = Web.handle(
    router,
    ctx,
    HttpServer.post("/api/save").with_bearer("tok_wrong").with_bytes(
      "{\"url\":\"https://example.com/a\"}".bytes,
      "application/json"
    )
  )
  assert wrong_token.status == 401

  bad_scheme = Web.handle(
    router,
    ctx,
    HttpServer.post("/api/save").with_bearer("tok_api_secret_98765").with_bytes(
      "{\"url\":\"file:///etc/passwd\"}".bytes,
      "application/json"
    )
  )
  assert bad_scheme.status == 400

  received_ev = must_ok_app(
    Process.with_mailbox[Events.LinkEvent, Option(Events.LinkEvent)](
      procs,
      8,
      fn(pid, mb)
        _sub = must_ok_app(Web.pubsub_subscribe(procs, broker, Events.links_topic, pid))
        created = Web.handle(
          router,
          ctx,
          HttpServer.post("/api/save").with_bearer("tok_api_secret_98765").with_bytes(
            "{\"url\":\"HTTPS://Example.COM:443/article/?utm_source=ios#top\",\"title\":\"Great Read\"}"
              .bytes,
            "application/json"
          )
        )
        assert created.status == 201
        parsed = must_ok_app(Json.decode[SaveResponse](created.body))
        assert parsed.created and not parsed.duplicate
        assert parsed.link.canonical_url == "https://example.com/article"
        assert parsed.link.collection_id == None

        dup = Web.handle(
          router,
          ctx,
          HttpServer.post("/api/save").with_bearer("tok_api_secret_98765").with_bytes(
            "{\"url\":\"https://example.com/article?fbclid=abc\"}".bytes,
            "application/json"
          )
        )
        assert dup.status == 200
        dup_parsed = must_ok_app(Json.decode[SaveResponse](dup.body))
        assert not dup_parsed.created and dup_parsed.duplicate
        assert dup_parsed.link.id == parsed.link.id

        got = case mb.receive(1.second)
          Ok(ev): Some(ev)
          Error(_): None
        end
        _unsub = case Web.pubsub_unsubscribe(broker, Events.links_topic, pid)
          Ok(_): Unit
          Error(_): Unit
        end
        got
      end
    )
  )
  case received_ev
    Some(ev):
      assert ev.kind == "link_saved"
      assert ev.canonical_url == "https://example.com/article"
      assert ev.title == "Great Read"
    None: assert false
  end
  assert Web.pubsub_stop(procs, broker)
end

test "logout accepts valid form _csrf field and HttpServer.fake runs full transport and SSE auth flow"
  t0 = Time.parse("2026-12-09T14:00:00Z") or stop "t0"
  rng = SecureRandom.seeded(73)
  procs = Processes.simulated(7)
  pw_hash = must_ok_app(Auth.hash_password(rng, "test-owner-passphrase"))
  env = Env.of({
    "MO_LINKS_OWNER_PASSWORD_HASH": pw_hash,
    "MO_LINKS_SESSION_SECRET": "test-session-secret-at-least-32-bytes-long",
    "MO_LINKS_API_TOKEN": "test_api_bearer_token"
  })
  ctx = make_test_context(
    Sqlite.fake(),
    Network.fake({}),
    Clock.fixed(t0),
    rng,
    procs,
    None,
    None,
    None,
    env,
    "app-transport.sqlite"
  )
  router = build_router()
  http = HttpServer.fake()

  (port, srv) = must_ok_app(Web.start(router, ctx, http, procs, HttpServer.config("127.0.0.1", 0)))

  (st_health, _, r_health) = must_ok_app(
    http.open_fake(port, "GET", "/health", [], [], Bytes.empty, 5.seconds)
  )
  body_health = must_ok_app(HttpServer.read_all_chunks(r_health, 5.seconds)).decode_utf8 or ""
  assert st_health == 200
  assert body_health.contains?("\"service\":\"mo-links\"")

  (st_sse_unauth, _, r_sse_unauth) = must_ok_app(
    http.open_fake(port, "GET", "/events", [], [], Bytes.empty, 5.seconds)
  )
  _ = must_ok_app(HttpServer.read_all_chunks(r_sse_unauth, 5.seconds))
  assert st_sse_unauth == 401

  (st_sse_ok, _, r_sse_ok) = must_ok_app(
    http.open_fake(
      port,
      "GET",
      "/events",
      [],
      [("Authorization", "Bearer test_api_bearer_token")],
      Bytes.empty,
      5.seconds
    )
  )
  sse_body = must_ok_app(HttpServer.read_all_chunks(r_sse_ok, 5.seconds)).decode_utf8 or ""
  assert st_sse_ok == 200
  assert sse_body.contains?("event: connected")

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
