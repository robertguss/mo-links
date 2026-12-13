module Raindrop
expose RaindropError(..), ImportSummary(..), collections_url, raindrops_page_url, import_all
use Http
use Json
use Store

api_base = "https://api.raindrop.io/rest/v1"
page_size = 50
max_pages = 200

enum RaindropError
  MissingToken
  Unauthorized
  ApiStatus(status: Int)
  NetworkFailed(Http.HttpError)
  DecodeFailed(Text)
  StorageFailed(Store.StoreError)
end

struct ImportSummary
  collections_synced: Int
  links_synced: Int
  links_skipped: Int
  pages_fetched: Int
end

struct RaindropCollectionItem
  id: Int as "_id"
  title: Text
  sort: Option(Int)
end

struct CollectionsEnvelope
  items: List(RaindropCollectionItem)
end

struct RaindropCollectionRef
  id: Int as "$id"
end

struct RaindropItem
  id: Int as "_id"
  link: Text
  title: Option(Text)
  excerpt: Option(Text)
  cover: Option(Text)
  created: Option(Text)
  collection: Option(RaindropCollectionRef)
end

struct RaindropsEnvelope
  items: List(RaindropItem)
end

fn collections_url() : Text
  "#{api_base}/collections"
end

fn raindrops_page_url(bucket_id: Int, page: Int) : Text
  "#{api_base}/raindrops/#{bucket_id}?perpage=#{page_size}&page=#{page}"
end

fn build_api_request(url: Text, token: Text) : Http.Request
  Http.get(url).bearer(token).header("Accept", "application/json").header(
    "User-Agent",
    "mo-links/0.1"
  ).within(15.seconds).max_body(8388608)
end

fn fetch_json_body(network: Network, url: Text, token: Text) : Result(Bytes, RaindropError)
  res = try build_api_request(url, token).send(network).map_error(fn(e) NetworkFailed(e) end)
  return Error(Unauthorized) if res.status == 401 or res.status == 403
  return Error(ApiStatus(status: res.status)) if not res.ok?
  Ok(res.body)
end

fn import_bucket(
  network: Network,
  db: Sqlite.Database,
  clock: Clock,
  token: Text,
  col_map: Map(Int, Int),
  bucket_id: Int,
  trashed?: Bool
) : Result((Int, Int, Int), RaindropError)
  var synced = 0
  var skipped = 0
  var pages = 0
  var page = 0
  while page < max_pages
    body = try fetch_json_body(network, raindrops_page_url(bucket_id, page), token)
    env = try Json.decode[RaindropsEnvelope](body).map_error(fn(e) DecodeFailed(e.to_text) end)
    pages += 1
    break if env.items.empty?
    for item in env.items
      target_col = case item.collection
        Some(ref): if ref.id > 0: col_map.get(ref.id) else: None
        None: None
      end
      case Store.upsert_link_from_raindrop(
        db,
        clock,
        item.id,
        item.link,
        item.title or "",
        item.excerpt or "",
        item.cover or "",
        target_col,
        item.created or "",
        trashed?
      )
        Ok(_): synced += 1
        Error(Store.InvalidUrl(_)): skipped += 1
        Error(other): return Error(StorageFailed(other))
      end
    end
    break if env.items.size < page_size
    page += 1
  end
  Ok((synced, skipped, pages))
end

fn import_all(
  network: Network,
  db: Sqlite.Database,
  clock: Clock,
  raw_token: Text,
  include_trash?: Bool
) : Result(ImportSummary, RaindropError)
  token = raw_token.trim
  return Error(MissingToken) if token.empty?

  col_body = try fetch_json_body(network, collections_url(), token)
  col_env = try Json.decode[CollectionsEnvelope](col_body).map_error(
    fn(e) DecodeFailed(e.to_text) end
  )

  var col_map = {}
  var cols_synced = 0
  var idx = 0
  for col in col_env.items
    sort_ord = col.sort or idx
    saved_col = try Store.upsert_collection_from_raindrop(db, clock, col.id, col.title, sort_ord)
      .map_error(fn(e) StorageFailed(e) end)
    col_map = col_map.set(col.id, saved_col.id)
    cols_synced += 1
    idx += 1
  end

  (active_synced, active_skipped, active_pages) = try import_bucket(
    network,
    db,
    clock,
    token,
    col_map,
    0,
    false
  )

  var total_synced = active_synced
  var total_skipped = active_skipped
  var total_pages = active_pages

  if include_trash?
    (tr_synced, tr_skipped, tr_pages) = try import_bucket(
      network,
      db,
      clock,
      token,
      col_map,
      -99,
      true
    )
    total_synced += tr_synced
    total_skipped += tr_skipped
    total_pages += tr_pages
  end

  Ok(
    ImportSummary(
      collections_synced: cols_synced,
      links_synced: total_synced,
      links_skipped: total_skipped,
      pages_fetched: total_pages
    )
  )
end

fn must_ok_rd(res: Result(A, B)) : A
  case res
    Ok(v): v
    Error(_): stop "unexpected raindrop test error"
  end
end

test "Raindrop importer syncs flat collections, maps Unsorted/collection/Trash, skips bad URLs, and re-imports idempotently"
  sql = Sqlite.fake()
  t0 = Time.parse("2026-12-09T18:00:00Z") or stop "t0"
  clock = Clock.fixed(t0)
  db = must_ok_rd(Store.open_database(sql, "rd.sqlite"))
  _init = must_ok_rd(Store.init_schema(db, clock))

  tok = "synthetic_raindrop_test_token"
  cols_json = """
    {"result":true,"items":[
      {"_id":101,"title":"Engineering","sort":1},
      {"_id":102,"title":"Design","sort":2}
    ]}
    """
  active_json = """
    {"result":true,"items":[
      {"_id":9001,"link":"https://example.com/eng?utm_source=rd","title":"Systems Essay","excerpt":"Clean systems","cover":"https://example.com/c.png","created":"2026-01-10T08:00:00Z","collection":{"$id":101}},
      {"_id":9002,"link":"https://example.com/unsorted","title":"Inbox Article","excerpt":"","cover":"","created":"2026-02-11T09:00:00Z","collection":{"$id":-1}},
      {"_id":9003,"link":"javascript://bad","title":"Skip Me","excerpt":"","cover":"","created":"2026-02-12T09:00:00Z","collection":{"$id":-1}}
    ]}
    """
  trash_json = """
    {"result":true,"items":[
      {"_id":9004,"link":"https://example.com/old","title":"Trashed Item","excerpt":"","cover":"","created":"2025-12-01T00:00:00Z","collection":{"$id":-99}}
    ]}
    """

  net = Network.fake(
    Http.replies([
      (build_api_request(collections_url(), tok), Http.reply(200, cols_json)),
      (build_api_request(raindrops_page_url(0, 0), tok), Http.reply(200, active_json)),
      (build_api_request(raindrops_page_url(-99, 0), tok), Http.reply(200, trash_json)),
      (build_api_request(collections_url(), "bad_tok"), Http.reply(401, "{\"error\":\"unauth\"}"))
    ])
  )

  assert import_all(net, db, clock, "   ", false) == Error(MissingToken)
  assert import_all(net, db, clock, "bad_tok", false) == Error(Unauthorized)

  sum1 = must_ok_rd(import_all(net, db, clock, tok, true))
  assert sum1.collections_synced == 2
  assert sum1.links_synced == 3
  assert sum1.links_skipped == 1
  assert sum1.pages_fetched == 2

  counts = must_ok_rd(Store.count_library(db))
  assert counts.all_count == 2
  assert counts.unsorted_count == 1
  assert counts.trash_count == 1

  all_links = must_ok_rd(Store.list_links_by_view(db, Store.All, 50, 0))
  eng_link = all_links.find(fn(l) l.raindrop_id == Some(9001) end) or stop "missing 9001"
  _arch = must_ok_rd(
    Store.update_link_archive(
      db,
      clock,
      must_ok_rd(Store.claim_archive(db, clock.now, eng_link.id)) or stop "claim",
      eng_link.title,
      eng_link.excerpt,
      "Preserved archived article body",
      "ok",
      Some(200),
      ""
    )
  )

  sum2 = must_ok_rd(import_all(net, db, clock, tok, true))
  assert sum2.collections_synced == 2
  assert sum2.links_synced == 3
  assert must_ok_rd(Store.list_collections(db)).size == 2
  assert must_ok_rd(Store.count_library(db)).all_count == 2

  after_reimport = must_ok_rd(Store.get_link(db, eng_link.id)) or stop "missing after reimport"
  assert after_reimport.archived_text == "Preserved archived article body"
  assert after_reimport.status == "ok"
end
