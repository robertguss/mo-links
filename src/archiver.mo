module Archiver
expose FetchError(..),
WorkerContext(..),
resume_pending,
max_redirects,
max_body_bytes,
default_worker_concurrency,
build_fetch_request,
fetch_url,
archive_link,
start_pool,
enqueue_link
use Events
use HtmlExtract
use Http
use LinkUrl
use Process
use Store
use SyncCoord
use Url
use Web

max_redirects = 5
max_body_bytes = 2097152
default_worker_concurrency = 4

enum FetchError
  BlockedUrl(LinkUrl.UrlError)
  TooManyRedirects
  MissingRedirectLocation
  HttpFailed(Http.HttpError)
  NonHtmlContent(content_type: Text)
  HttpStatusError(status: Int)
end

struct WorkerContext
  sqlite: Sqlite
  db_path: Text
  network: Network
  clock: Clock
  events: Option(Pid(Web.PubSubCmd(Events.LinkEvent)))
  coordinator: Option(SyncCoord.SyncCoordinator)
end

fn build_fetch_request(url: Text) : Http.Request
  Http.get(url).header("User-Agent", "mo-links/0.1").header(
    "Accept",
    "text/html,application/xhtml+xml,text/plain;q=0.8,*/*;q=0.1"
  ).within(10.seconds).max_body(max_body_bytes)
end

fn redirect_status?(status: Int) : Bool
  status == 301 or status == 302 or status == 303 or status == 307 or status == 308
end

fn text_content_type?(raw_ct: Option(Text)) : Bool
  ct = case raw_ct
    None: return true
    Some(v): (v.split(";").first or "").trim.ascii_lowercase
  end
  ct.empty? or ct == "text/html" or ct == "application/xhtml+xml" or ct == "text/plain"
end

fn resolve_redirect(base_url: Text, location: Text) : Result(Text, FetchError)
  trimmed = location.trim
  return Error(MissingRedirectLocation) if trimmed.empty?
  case Url.parse(base_url)
    Some(base):
      case Url.resolve(base, trimmed)
        Some(resolved): Ok(resolved.to_text)
        None: Ok(trimmed)
      end
    None: Ok(trimmed)
  end
end

fn fetch_url(network: Network, raw_url: Text) : Result((Text, Int, Text), FetchError)
  var current = raw_url
  var hops = 0
  while true
    checked = try LinkUrl.check_fetch_url(current).map_error(fn(e) BlockedUrl(e) end)
    req = build_fetch_request(checked.canonical_url)
    res = try req.send(network).map_error(fn(e) HttpFailed(e) end)

    if redirect_status?(res.status)
      return Error(TooManyRedirects) if hops >= max_redirects
      loc = try res.header("Location").or_fail(MissingRedirectLocation)
      current = try resolve_redirect(checked.canonical_url, loc)
      hops += 1
      continue
    end

    if not res.ok?
      return Error(HttpStatusError(status: res.status))
    end

    ct = res.header("Content-Type")
    if not text_content_type?(ct)
      return Error(NonHtmlContent(content_type: ct or ""))
    end

    body = res.text or ""
    return Ok((checked.canonical_url, res.status, body))
  end
  Error(TooManyRedirects)
end

fn choose_title(existing_title: Text, domain: Text, extracted_title: Text) : Text
  clean_ext = extracted_title.trim
  return existing_title if clean_ext.empty?
  if existing_title.trim.empty? or existing_title.trim == domain
    clean_ext
  else
    existing_title
  end
end

fn archive_link(
  sqlite: Sqlite,
  db_path: Text,
  network: Network,
  clock: Clock,
  events: Option(Pid(Web.PubSubCmd(Events.LinkEvent))),
  coordinator: Option(SyncCoord.SyncCoordinator),
  link_id: Int
) : Result(Unit, Store.StoreError)
  db = try Store.open_database(sqlite, db_path)
  link = case try Store.claim_archive(db, clock.now, link_id)
    Some(value): value
    None: return Ok(Unit)
  end
  case fetch_url(network, link.url)
    Ok((final_url, status_code, body)):
      meta = HtmlExtract.extract(body, final_url)
      next_title = choose_title(link.title, link.domain, meta.title)
      next_excerpt = if link.excerpt.trim.empty?: meta.excerpt else: link.excerpt
      updated = try Store.update_link_archive(
        db,
        clock,
        link,
        next_title,
        next_excerpt,
        meta.readable_text,
        "ok",
        Some(status_code),
        meta.cover_url
      )
      Events.publish(events, Events.from_bookmark("link_updated", updated))
      case coordinator
        Some(c): _st = c.record_archive_result(true)
        None: Unit
      end
      Ok(Unit)
    Error(err):
      code = case err
        HttpStatusError(status: s): Some(s)
        BlockedUrl(_): None
        TooManyRedirects: None
        MissingRedirectLocation: None
        HttpFailed(_): None
        NonHtmlContent(content_type: _): None
      end
      updated = try Store.update_link_archive(
        db,
        clock,
        link,
        link.title,
        link.excerpt,
        link.archived_text,
        "broken",
        code,
        ""
      )
      Events.publish(events, Events.from_bookmark("link_updated", updated))
      case coordinator
        Some(c): _st = c.record_archive_result(false)
        None: Unit
      end
      Ok(Unit)
  end
end

fn run_worker_job(wctx: WorkerContext, link_id: Int) : Unit
  _ = case archive_link(
    wctx.sqlite,
    wctx.db_path,
    wctx.network,
    wctx.clock,
    wctx.events,
    wctx.coordinator,
    link_id
  )
    Ok(_): Unit
    Error(_): Unit
  end
end

fn start_pool(processes: Processes, wctx: WorkerContext, concurrency: Int) : Result(
  Web.JobPool(Int),
  Process.SpawnError
)
  workers = if concurrency < 1
    1
  else if concurrency > 16
    16
  else
    concurrency
  end
  Web.job_pool_start[Int, WorkerContext](processes, wctx, workers, run_worker_job)
end

fn enqueue_link(pool: Option(Web.JobPool(Int)), link_id: Int) : Unit
  case pool
    None: Unit
    Some(p): _ = case Web.job_pool_enqueue(p, link_id)
      Ok(_): Unit
      Error(_): Unit
    end
  end
end

fn resume_pending(processes: Processes, wctx: WorkerContext, pool: Web.JobPool(Int), through: Int) : Result(
  Unit,
  Process.SpawnError
)
  return Ok(Unit) if through == 0
  _pid = try Process.spawn[Unit](
    processes,
    fn(inbox) recovery_loop(processes, wctx, pool, through, inbox) end
  )
  Ok(Unit)
end

fn recovery_loop(
  processes: Processes,
  wctx: WorkerContext,
  pool: Web.JobPool(Int),
  through: Int,
  inbox: Mailbox(Unit)
) : Unit
  while not Process.code_upgraded?(processes)
    case recover_pages(processes, wctx, pool, through, inbox)
      Ok(Unit): return Unit
      Error(_): return Unit if not recovery_wait?(inbox)
    end
  end
end

fn recover_pages(
  processes: Processes,
  wctx: WorkerContext,
  pool: Web.JobPool(Int),
  through: Int,
  inbox: Mailbox(Unit)
) : Result(Unit, Store.StoreError)
  db = try Store.open_database(wctx.sqlite, wctx.db_path)
  while not Process.code_upgraded?(processes)
    page = try Store.recovery_page(db, through, wctx.clock.now)
    return Ok(Unit) if page.empty?
    var submitted = false
    for row in page
      if row.ready == 1
        case Web.job_pool_enqueue(pool, row.id)
          Ok(_): submitted = true
          Error(Process.Full): break
          Error(_): return Ok(Unit)
        end
      end
    end
    if submitted
      while not Process.code_upgraded?(processes) and
        not Web.job_pool_drain(processes, pool, 1.second)
        return Ok(Unit) if not recovery_wait?(inbox)
      end
    else
      return Ok(Unit) if not recovery_wait?(inbox)
    end
  end
  Ok(Unit)
end

fn recovery_wait?(inbox: Mailbox(Unit)) : Bool
  case inbox.receive_signal(1.second)
    Error(Process.Closed): false
    else: true
  end
end

fn must_ok_arch(res: Result(A, B)) : A
  case res
    Ok(v): v
    Error(_): stop "unexpected archiver test error"
  end
end

fn html_reply(status: Int, body: Text) : Http.Response
  Http.Response(
    status: status,
    headers: [
      ("Content-Type", "text/html; charset=utf-8"),
      ("Content-Length", "#{body.byte_count}")
    ],
    body: body.bytes
  )
end

fn redirect_reply(status: Int, location: Text) : Http.Response
  Http.Response(
    status: status,
    headers: [("Location", location), ("Content-Length", "0")],
    body: Bytes.empty
  )
end

test "fetch_url follows safe redirects, blocks SSRF redirects and loops, and handles timeouts"
  req1 = build_fetch_request("https://example.com/start")
  req2 = build_fetch_request("https://example.com/final")
  req_ssrf = build_fetch_request("https://evil.example.com/bounce")
  req_loop_a = build_fetch_request("https://loop.example.com/a")
  req_loop_b = build_fetch_request("https://loop.example.com/b")

  net = Network.fake(
    Http.replies([
      (req1, redirect_reply(302, "/final")),
      (
        req2,
        html_reply(
          200,
          "<html><head><title>Final Page</title></head><body><p>Hello FTS5!</p></body></html>"
        )
      ),
      (req_ssrf, redirect_reply(302, "http://169.254.169.254/latest/meta-data/")),
      (req_loop_a, redirect_reply(302, "/b")),
      (req_loop_b, redirect_reply(302, "/a"))
    ])
  )

  case fetch_url(net, "https://example.com/start?utm_source=test")
    Ok((final_url, code, body)):
      assert final_url == "https://example.com/final"
      assert code == 200
      assert body.contains?("Hello FTS5!")
    Error(_): assert false
  end

  assert fetch_url(net, "http://127.0.0.1:8080/secret") is Error(BlockedUrl(_))
  assert fetch_url(net, "https://evil.example.com/bounce") is Error(BlockedUrl(_))
  assert fetch_url(net, "https://loop.example.com/a") == Error(TooManyRedirects)
  assert fetch_url(net, "https://unreachable.example.com/timeout") is Error(HttpFailed(_))
end

test "bounded job pool archives saved links into FTS5 and classifies broken links"
  sql = Sqlite.fake()
  t0 = Time.parse("2026-12-09T17:00:00Z") or stop "t0"
  clock = Clock.fixed(t0)
  procs = Processes.simulated(17)
  coord = Actor.start_at(SyncCoord.SyncCoordinator, t0)
  db = must_ok_arch(Store.open_database(sql, "arch.sqlite"))
  _init = must_ok_arch(Store.init_schema(db, clock))

  good_page = "<html><head><title>Pure Mo Guide</title><meta name=\"description\" content=\"Living software handbook\"><meta property=\"og:image\" content=\"/hero.jpg\"></head><body><main><p>Archived body mentioning Cranelift and zero-downtime upgrades.</p></main></body></html>"
  net = Network.fake(
    Http.replies([
      (build_fetch_request("https://mo-lang.org/guide"), html_reply(200, good_page)),
      (build_fetch_request("https://dead.example.com/404"), html_reply(404, "Not Found"))
    ])
  )

  l_good = case must_ok_arch(
    Store.save_unsorted(db, clock, "https://mo-lang.org/guide", "", "", "")
  )
    Store.Created(link: l): l
    Store.Duplicate(link: _): stop "expected Created good"
  end
  l_bad = case must_ok_arch(
    Store.save_unsorted(db, clock, "https://dead.example.com/404", "Dead Link", "", "")
  )
    Store.Created(link: l): l
    Store.Duplicate(link: _): stop "expected Created bad"
  end

  wctx = WorkerContext(
    sqlite: sql,
    db_path: "arch.sqlite",
    network: net,
    clock: clock,
    events: None,
    coordinator: Some(coord)
  )
  pool = must_ok_arch(start_pool(procs, wctx, 2))
  enqueue_link(Some(pool), l_good.id)
  enqueue_link(Some(pool), l_bad.id)
  assert Web.job_pool_drain(procs, pool, 5.seconds)
  assert Web.job_pool_stop(procs, pool)

  refreshed_good = must_ok_arch(Store.get_link(db, l_good.id)) or stop "missing good"
  assert refreshed_good.status == "ok"
  assert refreshed_good.http_status == Some(200)
  assert refreshed_good.title == "Pure Mo Guide"
  assert refreshed_good.excerpt == "Living software handbook"
  assert refreshed_good.cover_url == "https://mo-lang.org/hero.jpg"
  assert refreshed_good.archived_text.contains?("Cranelift")

  fts_hits = must_ok_arch(Store.search_fts(db, "Cranelift zero-downtime", false, 10))
  assert fts_hits.size == 1
  assert (fts_hits.first or stop "hit").id == l_good.id

  refreshed_bad = must_ok_arch(Store.get_link(db, l_bad.id)) or stop "missing bad"
  assert refreshed_bad.status == "broken"
  assert refreshed_bad.http_status == Some(404)

  st = coord.status
  assert st.archived_ok == 1
  assert st.archived_broken == 1
end
