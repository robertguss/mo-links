module App
expose AppContext(..), SaveResponse(..), build_router
use Archiver
use Auth
use Events
use Form
use HttpServer
use Json
use LinkUrl
use Mcp
use McpTools
use OwnerAuth
use Process
use Raindrop
use Session
use Store
use SyncCoord
use Ui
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

struct RearchiveResponse
  queued: Int
  rearchive_runs: Int
end

fn wants_json?(req: HttpServer.Request) : Bool
  accept = (req.header("Accept") or "").ascii_lowercase
  ct = (req.header("Content-Type") or "").ascii_lowercase
  accept.contains?("application/json") or ct.starts_with?("application/json")
end

fn safe_redirect_target(raw: Option(Text), fallback: Text) : Text
  examples
    safe_redirect_target(Some("/?view=unsorted"), "/") == "/?view=unsorted"
    safe_redirect_target(Some("https://evil.example.com"), "/") == "/"
    safe_redirect_target(Some("//evil.example.com"), "/") == "/"
    safe_redirect_target(None, "/") == "/"
  end

  candidate = (raw or "").trim
  return fallback if candidate.empty?
  return fallback if not candidate.starts_with?("/")
  return fallback if candidate.starts_with?("//")
  return fallback if candidate.contains?("\r") or candidate.contains?("\n")
  candidate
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
      HealthPayload(status: "ok", service: "mo-links", version: "0.2.0")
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

fn require_session_with_csrf(ctx: AppContext, req: HttpServer.Request) : Result(
  (Sqlite.Database, Session.Session),
  HttpServer.Response
)
  (db, maybe_sess) = try load_session_for_request(ctx, req)
  sess = case maybe_sess
    Some(s): s
    None: return Error(HttpServer.json_status(401, ErrorPayload(error: "unauthorized")))
  end
  form_csrf = extract_form_csrf(req)
  if not OwnerAuth.verify_csrf_request(req, form_csrf, sess)
    return Error(HttpServer.json_status(403, ErrorPayload(error: "invalid csrf token")))
  end
  Ok((db, sess))
end

fn handle_login_get(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  case load_session_for_request(ctx, wctx.request)
    Error(res): res
    Ok((_, Some(_))): HttpServer.redirect_see_other("/")
    Ok((_, None)): HttpServer.html(200, Ui.render_login_page(None))
  end
end

fn handle_login_post(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  password = extract_login_password(wctx.request) or ""
  if not OwnerAuth.verify_owner_password(ctx.auth, password)
    res = if wants_json?(wctx.request)
      HttpServer.json_status(401, ErrorPayload(error: "invalid credentials"))
    else
      HttpServer.html(401, Ui.render_login_page(Some("Invalid password.")))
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
  (db, sess) = case require_session_with_csrf(ctx, wctx.request)
    Ok(v): v
    Error(res): return res
  end
  case OwnerAuth.revoke_owner_session(db, sess)
    Ok(_): OwnerAuth.logout_redirect("/login", ctx.auth)
    Error(_): HttpServer.json_status(500, ErrorPayload(error: "logout failed"))
  end
end

fn resolve_view(req: HttpServer.Request, collections: List(Store.Collection)) : (
  Store.BookmarkView,
  Ui.ViewDescriptor,
  Text
)
  case req.query_param("collection")
    Some(raw_cid):
      case raw_cid.trim.to_int
        Some(cid):
          found = collections.find(fn(c) c.id == cid end)
          label = case found
            Some(c): c.name
            None: "Collection"
          end
          return (
            Store.InCollection(collection_id: cid),
            Ui.ViewDescriptor(key: "collection", label: label, active_collection_id: Some(cid)),
            "/?collection=#{cid}"
          )
        None: Unit
      end
    None: Unit
  end

  v = (req.query_param("view") or "all").trim.ascii_lowercase
  if v == "unsorted"
    (
      Store.Unsorted,
      Ui.ViewDescriptor(key: "unsorted", label: "Unsorted", active_collection_id: None),
      "/?view=unsorted"
    )
  else if v == "broken"
    (
      Store.Broken,
      Ui.ViewDescriptor(key: "broken", label: "Broken links", active_collection_id: None),
      "/?view=broken"
    )
  else if v == "trash"
    (
      Store.Trash,
      Ui.ViewDescriptor(key: "trash", label: "Trash", active_collection_id: None),
      "/?view=trash"
    )
  else
    (
      Store.All,
      Ui.ViewDescriptor(key: "all", label: "All bookmarks", active_collection_id: None),
      "/?view=all"
    )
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
  counts = case Store.count_library(db)
    Ok(c): c
    Error(_): return HttpServer.json_status(500, ErrorPayload(error: "storage error"))
  end
  query = (wctx.request.query_param("q") or "").trim
  (view, desc, return_to) = resolve_view(wctx.request, cols)
  links = if not query.empty?
    case Store.search_fts(db, query, false, 100)
      Ok(hits): hits
      Error(_): return HttpServer.json_status(500, ErrorPayload(error: "search error"))
    end
  else
    case Store.list_links_by_view(db, view, 100, 0)
      Ok(rows): rows
      Error(_): return HttpServer.json_status(500, ErrorPayload(error: "storage error"))
    end
  end
  HttpServer.html(
    200,
    Ui.render_library_page(desc, counts, cols, links, query, sess.csrf_token, return_to)
  )
end

fn handle_link_reader(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  (db, maybe_sess) = case load_session_for_request(ctx, wctx.request)
    Ok(v): v
    Error(res): return res
  end
  sess = case maybe_sess
    Some(s): s
    None: return unauthorized_response(wctx.request)
  end
  id = case Web.path_int(wctx, "id")
    Ok(n): n
    Error(e): return Web.param_error_response(e)
  end
  link = case Store.get_link(db, id)
    Ok(Some(l)): l
    Ok(None): return HttpServer.text(404, "Link not found")
    Error(_): return HttpServer.json_status(500, ErrorPayload(error: "storage error"))
  end
  cols = case Store.list_collections(db)
    Ok(c): c
    Error(_): return HttpServer.json_status(500, ErrorPayload(error: "storage error"))
  end
  HttpServer.html(200, Ui.render_reader_page(link, cols, sess.csrf_token))
end

fn handle_link_move(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  (db, _sess) = case require_session_with_csrf(ctx, wctx.request)
    Ok(v): v
    Error(res): return res
  end
  id = case Web.path_int(wctx, "id")
    Ok(n): n
    Error(e): return Web.param_error_response(e)
  end
  fields = case Form.parse_urlencoded(wctx.request)
    Ok(f): f
    Error(_): return HttpServer.json_status(400, ErrorPayload(error: "invalid form body"))
  end
  raw_col = (Form.field(fields, "collection_id") or "").trim
  target_col = if raw_col.empty?
    None
  else
    case raw_col.to_int
      Some(cid): Some(cid)
      None: return HttpServer.json_status(400, ErrorPayload(error: "invalid collection_id"))
    end
  end
  next_url = safe_redirect_target(Form.field(fields, "next"), "/")
  case Store.move_to_collection(db, ctx.clock, id, target_col)
    Ok(updated):
      Events.publish(ctx.events, Events.from_bookmark("link_updated", updated))
      HttpServer.redirect_see_other(next_url)
    Error(Store.Missing(entity: e)): HttpServer.json_status(
      404,
      ErrorPayload(error: "#{e} not found")
    )
    Error(_): HttpServer.json_status(500, ErrorPayload(error: "move failed"))
  end
end

fn handle_link_trash(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  (db, _sess) = case require_session_with_csrf(ctx, wctx.request)
    Ok(v): v
    Error(res): return res
  end
  id = case Web.path_int(wctx, "id")
    Ok(n): n
    Error(e): return Web.param_error_response(e)
  end
  next_url = case Form.parse_urlencoded(wctx.request)
    Ok(fields): safe_redirect_target(Form.field(fields, "next"), "/")
    Error(_): "/"
  end
  case Store.trash_link(db, ctx.clock, id)
    Ok(trashed):
      Events.publish(ctx.events, Events.from_bookmark("link_deleted", trashed))
      HttpServer.redirect_see_other(next_url)
    Error(Store.Missing(entity: e)): HttpServer.json_status(
      404,
      ErrorPayload(error: "#{e} not found")
    )
    Error(_): HttpServer.json_status(500, ErrorPayload(error: "trash failed"))
  end
end

fn handle_link_restore(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  (db, _sess) = case require_session_with_csrf(ctx, wctx.request)
    Ok(v): v
    Error(res): return res
  end
  id = case Web.path_int(wctx, "id")
    Ok(n): n
    Error(e): return Web.param_error_response(e)
  end
  next_url = case Form.parse_urlencoded(wctx.request)
    Ok(fields): safe_redirect_target(Form.field(fields, "next"), "/?view=trash")
    Error(_): "/?view=trash"
  end
  case Store.restore_link(db, ctx.clock, id)
    Ok(restored):
      if restored.status == "pending"
        Archiver.enqueue_link(ctx.archiver, restored.id)
      end
      Events.publish(ctx.events, Events.from_bookmark("link_updated", restored))
      HttpServer.redirect_see_other(next_url)
    Error(Store.Missing(entity: e)): HttpServer.json_status(
      404,
      ErrorPayload(error: "#{e} not found")
    )
    Error(_): HttpServer.json_status(500, ErrorPayload(error: "restore failed"))
  end
end

fn handle_collections_create(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  (db, _sess) = case require_session_with_csrf(ctx, wctx.request)
    Ok(v): v
    Error(res): return res
  end
  fields = case Form.parse_urlencoded(wctx.request)
    Ok(f): f
    Error(_): return HttpServer.json_status(400, ErrorPayload(error: "invalid form body"))
  end
  name = (Form.field(fields, "name") or "").trim
  case Store.create_collection(db, ctx.clock, name, 0)
    Ok(_): HttpServer.redirect_see_other("/settings")
    Error(Store.DuplicateCollection(name: _)): HttpServer.json_status(
      409,
      ErrorPayload(error: "collection already exists")
    )
    Error(Store.InvalidInput(reason: r)): HttpServer.json_status(400, ErrorPayload(error: r))
    Error(_): HttpServer.json_status(500, ErrorPayload(error: "collection create failed"))
  end
end

fn handle_settings_get(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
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
  origin = request_origin(wctx.request, ctx.auth.session_config.secure?)
  HttpServer.html(200, Ui.render_settings_page(origin, sess.csrf_token, cols))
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
  HttpServer.html(200, Ui.render_save_page(prefill_url, prefill_title, sess.csrf_token, None))
end

fn handle_save_post(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  (db, sess) = case require_session_with_csrf(ctx, wctx.request)
    Ok(v): v
    Error(res): return res
  end
  payload = case parse_save_request(wctx.request)
    Ok(p): p
    Error(msg): return HttpServer.html(400, Ui.render_save_page("", "", sess.csrf_token, Some(msg)))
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
      Ui.render_save_page(
        existing.url,
        existing.title,
        sess.csrf_token,
        Some("Already saved in your library.")
      )
    )
    Error(Store.InvalidUrl(e)): HttpServer.html(
      400,
      Ui.render_save_page(
        payload.url,
        payload.title or "",
        sess.csrf_token,
        Some(url_error_text(e))
      )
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
    (sess_db, _sess) = case require_session_with_csrf(ctx, wctx.request)
      Ok(v): v
      Error(res): return res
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
    (sess_db, _sess) = case require_session_with_csrf(ctx, wctx.request)
      Ok(v): v
      Error(res): return res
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

fn handle_rearchive(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  db = if OwnerAuth.verify_bearer_token(ctx.auth, wctx.request)
    case Store.open_database(ctx.sqlite, ctx.db_path)
      Ok(d): d
      Error(_): return HttpServer.json_status(503, ErrorPayload(error: "database unavailable"))
    end
  else
    (sess_db, _sess) = case require_session_with_csrf(ctx, wctx.request)
      Ok(v): v
      Error(res): return res
    end
    sess_db
  end

  include_broken? = (wctx.request.query_param("include_broken") or "true").trim.ascii_lowercase !=
    "false"
  ids = case Store.prepare_rearchive(db, include_broken?, 200)
    Ok(found): found
    Error(_): return HttpServer.json_status(500, ErrorPayload(error: "storage error"))
  end
  for id in ids
    Archiver.enqueue_link(ctx.archiver, id)
  end
  runs = case ctx.coordinator
    Some(coord): coord.record_rearchive_run.rearchive_runs
    None: 0
  end
  if wants_json?(wctx.request)
    HttpServer.json_status(200, RearchiveResponse(queued: ids.size, rearchive_runs: runs))
  else
    HttpServer.redirect_see_other("/settings")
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
    Some(coord):
      db = case Store.open_database(ctx.sqlite, ctx.db_path)
        Ok(d): d
        Error(_): return HttpServer.json_status(503, ErrorPayload(error: "database unavailable"))
      end
      counts = case Store.archive_counts(db)
        Ok(c): c
        Error(_): return HttpServer.json_status(
          503,
          ErrorPayload(error: "archive counts unavailable")
        )
      end
      snapshot = coord.status with {
        archived_ok: counts.archived_ok,
        archived_broken: counts.archived_broken
      }
      HttpServer.json_status(200, snapshot)
    None: HttpServer.json_status(404, ErrorPayload(error: "coordinator not attached"))
  end
end

fn handle_mcp(ctx: AppContext, wctx: Web.Context) : HttpServer.Response
  if not OwnerAuth.verify_bearer_token(ctx.auth, wctx.request)
    return HttpServer.json_status(401, ErrorPayload(error: "unauthorized"))
  end
  mctx = McpTools.McpContext(
    sqlite: ctx.sqlite,
    db_path: ctx.db_path,
    clock: ctx.clock,
    events: ctx.events,
    archiver: ctx.archiver
  )
  handler = Mcp.http_handler(McpTools.build_server())
  handler(mctx, wctx)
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
    .post("/import/raindrop", handle_raindrop_import).post("/api/rearchive", handle_rearchive).get(
      "/api/sync-status",
      handle_sync_status
    ).get("/links/:id", handle_link_reader).post("/links/:id/move", handle_link_move).post(
      "/links/:id/trash",
      handle_link_trash
    ).post("/links/:id/restore", handle_link_restore).post(
      "/collections",
      handle_collections_create
    ).post("/mcp", handle_mcp).sse("/events", handle_events_sse).get("/", handle_home)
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

test "auth routes, editorial library UI, reader, search, move, trash/restore, and CSRF guards"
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
  client = WebTest.absorb(WebTest.new(), good_login)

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

  col_no_csrf = Web.handle(
    router,
    ctx,
    WebTest.prepare_without_csrf(
      client,
      HttpServer.post("/collections").with_bytes(
        "name=Systems".bytes,
        "application/x-www-form-urlencoded"
      )
    )
  )
  assert col_no_csrf.status == 403

  col_ok = Web.handle(
    router,
    ctx,
    WebTest.prepare(
      client,
      HttpServer.post("/collections").with_bytes(
        "name=Systems".bytes,
        "application/x-www-form-urlencoded"
      )
    )
  )
  assert col_ok.status == 303

  save_post_ok = Web.handle(
    router,
    ctx,
    WebTest.prepare(
      client,
      HttpServer.post("/save").with_bytes(
        "url=https%3A%2F%2Fmo-lang.org%2F&title=Mo+Language".bytes,
        "application/x-www-form-urlencoded"
      )
    )
  )
  assert save_post_ok.status == 303

  home_unsorted = Web.handle(
    router,
    ctx,
    WebTest.prepare(client, HttpServer.get("/").with_query("view", "unsorted"))
  )
  assert home_unsorted.status == 200
  assert (home_unsorted.body_text or "").contains?("Mo Language")
  assert (home_unsorted.body_text or "").contains?("Systems")

  search_res = Web.handle(
    router,
    ctx,
    WebTest.prepare(client, HttpServer.get("/").with_query("q", "Language"))
  )
  assert search_res.status == 200
  assert (search_res.body_text or "").contains?("Mo Language")

  reader_res = Web.handle(router, ctx, WebTest.prepare(client, HttpServer.get("/links/1")))
  assert reader_res.status == 200
  assert (reader_res.body_text or "").contains?("Open original")

  move_no_csrf = Web.handle(
    router,
    ctx,
    WebTest.prepare_without_csrf(
      client,
      HttpServer.post("/links/1/move").with_bytes(
        "collection_id=1".bytes,
        "application/x-www-form-urlencoded"
      )
    )
  )
  assert move_no_csrf.status == 403

  move_ok = Web.handle(
    router,
    ctx,
    WebTest.prepare(
      client,
      HttpServer.post("/links/1/move").with_bytes(
        "collection_id=1&next=https%3A%2F%2Fevil.example.com".bytes,
        "application/x-www-form-urlencoded"
      )
    )
  )
  assert move_ok.status == 303
  assert WebTest.redirect_location(move_ok) == Some("/")

  col_view = Web.handle(
    router,
    ctx,
    WebTest.prepare(client, HttpServer.get("/").with_query("collection", "1"))
  )
  assert col_view.status == 200
  assert (col_view.body_text or "").contains?("Mo Language")

  trash_ok = Web.handle(router, ctx, WebTest.prepare(client, HttpServer.post("/links/1/trash")))
  assert trash_ok.status == 303
  trash_view = Web.handle(
    router,
    ctx,
    WebTest.prepare(client, HttpServer.get("/").with_query("view", "trash"))
  )
  assert (trash_view.body_text or "").contains?("Restore")

  restore_ok = Web.handle(router, ctx, WebTest.prepare(client, HttpServer.post("/links/1/restore")))
  assert restore_ok.status == 303

  logout_no_csrf = Web.handle(
    router,
    ctx,
    WebTest.prepare_without_csrf(client, HttpServer.post("/logout"))
  )
  assert logout_no_csrf.status == 403

  logout_ok = Web.handle(router, ctx, WebTest.prepare(client, HttpServer.post("/logout")))
  assert logout_ok.status == 303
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

test "HttpServer.fake runs full transport, SSE auth, and form CSRF logout flow"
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

test "POST /mcp enforces bearer auth and runs MCP tools over HTTP"
  t0 = Time.parse("2026-12-09T19:30:00Z") or stop "t0"
  rng = SecureRandom.seeded(91)
  procs = Processes.simulated(91)
  pw_hash = must_ok_app(Auth.hash_password(rng, "test-owner-passphrase"))
  env = Env.of({
    "MO_LINKS_OWNER_PASSWORD_HASH": pw_hash,
    "MO_LINKS_SESSION_SECRET": "test-session-secret-at-least-32-bytes-long",
    "MO_LINKS_API_TOKEN": "mcp_secret_token_456"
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
    "app-mcp.sqlite"
  )
  router = build_router()

  unauth = Web.handle(
    router,
    ctx,
    HttpServer.post("/mcp").with_bytes(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{}}".bytes,
      "application/json"
    )
  )
  assert unauth.status == 401

  bad_tok = Web.handle(
    router,
    ctx,
    HttpServer.post("/mcp").with_bearer("wrong").with_bytes(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{}}".bytes,
      "application/json"
    )
  )
  assert bad_tok.status == 401

  ok_list = Web.handle(
    router,
    ctx,
    HttpServer.post("/mcp").with_bearer("mcp_secret_token_456").with_bytes(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{}}".bytes,
      "application/json"
    )
  )
  assert ok_list.status == 200
  assert (ok_list.body_text or "").contains?("\"search_links\"")
  assert (ok_list.body_text or "").contains?("\"move_link\"")

  ok_save = Web.handle(
    router,
    ctx,
    HttpServer.post("/mcp").with_bearer("mcp_secret_token_456").with_bytes(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"save_link\",\"arguments\":{\"url\":\"https://example.com/mcp-saved\",\"title\":\"MCP Link\"}}}"
        .bytes,
      "application/json"
    )
  )
  assert ok_save.status == 200
  assert (ok_save.body_text or "").contains?("\"created\":true")

  coord = Actor.start_at(SyncCoord.SyncCoordinator, t0)
  ctx_with_coord = ctx with { coordinator: Some(coord) }
  _recorded = coord.record_archive_result(true)
  status_res = Web.handle(
    router,
    ctx_with_coord,
    HttpServer.get("/api/sync-status").with_bearer("mcp_secret_token_456")
  )
  assert status_res.status == 200
  assert (status_res.body_text or "").contains?("\"archived_ok\":0")
  assert coord.status.archived_ok == 1
  rearch_unauth = Web.handle(router, ctx_with_coord, HttpServer.post("/api/rearchive"))
  assert rearch_unauth.status == 401

  rearch_ok = Web.handle(
    router,
    ctx_with_coord,
    HttpServer.post("/api/rearchive").with_bearer("mcp_secret_token_456").with_header(
      "Accept",
      "application/json"
    )
  )
  assert rearch_ok.status == 200
  assert (rearch_ok.body_text or "").contains?("\"queued\":1")
  assert (rearch_ok.body_text or "").contains?("\"rearchive_runs\":1")
end
