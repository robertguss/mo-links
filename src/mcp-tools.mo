module McpTools
expose McpContext(..), LinkSummary(..), build_server
use Archiver
use Events
use LinkUrl
use Mcp
use Store
use Web

struct McpContext
  sqlite: Sqlite
  db_path: Text
  clock: Clock
  events: Option(Pid(Web.PubSubCmd(Events.LinkEvent)))
  archiver: Option(Web.JobPool(Int))
end

struct LinkSummary
  id: Int
  url: Text
  canonical_url: Text
  domain: Text
  title: Text
  excerpt: Text
  collection_id: Option(Int)
  status: Text
  has_archive: Bool
  created_at: Text
end

struct SearchLinksInput
  query: Text
  include_trash: Option(Bool)
  limit: Option(Int)
end

struct GetLinkInput
  id: Int
end

struct SaveLinkInput
  url: Text
  title: Option(Text)
  excerpt: Option(Text)
end

struct MoveLinkInput
  link_id: Int
  collection_id: Option(Int)
end

struct ListUnsortedInput
  limit: Option(Int)
  offset: Option(Int)
end

struct LinkListOutput
  links: List(LinkSummary)
end

struct CollectionsOutput
  collections: List(Store.Collection)
end

struct SaveLinkOutput
  created: Bool
  duplicate: Bool
  link: LinkSummary
end

struct LinkDetailOutput
  link: Store.Bookmark
end

fn summarize(b: Store.Bookmark) : LinkSummary
  LinkSummary(
    id: b.id,
    url: b.url,
    canonical_url: b.canonical_url,
    domain: b.domain,
    title: b.title,
    excerpt: b.excerpt,
    collection_id: b.collection_id,
    status: b.status,
    has_archive: not b.archived_text.trim.empty?,
    created_at: b.created_at
  )
end

fn store_error_message(err: Store.StoreError) : Text
  case err
    Store.Database(_): "database error"
    Store.Decode(_): "database decode error"
    Store.Migration(_): "migration error"
    Store.InvalidUrl(u):
      case u
        LinkUrl.EmptyUrl: "url must not be empty"
        LinkUrl.MalformedUrl: "url is malformed"
        LinkUrl.UnsupportedScheme(scheme: s): "unsupported url scheme: #{s}"
        LinkUrl.CredentialsNotAllowed: "credentials in url are not allowed"
        LinkUrl.MalformedHost(host: _): "url host is malformed"
        LinkUrl.InvalidPort: "url port is invalid"
        LinkUrl.PrivateOrLocalHost(host: _): "private or local host is not allowed"
      end
    Store.InvalidInput(reason: r): r
    Store.DuplicateCollection(name: n): "collection already exists: #{n}"
    Store.Missing(entity: e): "#{e} not found"
    Store.PermissionsFailed(reason: r): r
  end
end

fn tool_search_links(ctx: McpContext, input: SearchLinksInput) : Result(LinkListOutput, Text)
  db = try Store.open_database(ctx.sqlite, ctx.db_path).map_error(store_error_message)
  rows = try Store.search_fts(db, input.query, input.include_trash or false, input.limit or 25)
    .map_error(store_error_message)
  Ok(LinkListOutput(links: rows.map(summarize)))
end

fn tool_get_link(ctx: McpContext, input: GetLinkInput) : Result(LinkDetailOutput, Text)
  db = try Store.open_database(ctx.sqlite, ctx.db_path).map_error(store_error_message)
  found = try Store.get_link(db, input.id).map_error(store_error_message)
  case found
    Some(link): Ok(LinkDetailOutput(link: link))
    None: Error("link not found")
  end
end

fn tool_list_collections(ctx: McpContext) : Result(CollectionsOutput, Text)
  db = try Store.open_database(ctx.sqlite, ctx.db_path).map_error(store_error_message)
  cols = try Store.list_collections(db).map_error(store_error_message)
  Ok(CollectionsOutput(collections: cols))
end

fn tool_save_link(ctx: McpContext, input: SaveLinkInput) : Result(SaveLinkOutput, Text)
  db = try Store.open_database(ctx.sqlite, ctx.db_path).map_error(store_error_message)
  outcome = try Store.save_unsorted(
    db,
    ctx.clock,
    input.url,
    input.title or "",
    input.excerpt or "",
    ""
  ).map_error(store_error_message)
  case outcome
    Store.Created(link: saved):
      Events.publish(ctx.events, Events.from_bookmark("link_saved", saved))
      Archiver.enqueue_link(ctx.archiver, saved.id)
      Ok(SaveLinkOutput(created: true, duplicate: false, link: summarize(saved)))
    Store.Duplicate(link: existing): Ok(
      SaveLinkOutput(created: false, duplicate: true, link: summarize(existing))
    )
  end
end

fn tool_move_link(ctx: McpContext, input: MoveLinkInput) : Result(LinkSummary, Text)
  db = try Store.open_database(ctx.sqlite, ctx.db_path).map_error(store_error_message)
  moved = try Store.move_to_collection(db, ctx.clock, input.link_id, input.collection_id).map_error(
    store_error_message
  )
  Events.publish(ctx.events, Events.from_bookmark("link_updated", moved))
  Ok(summarize(moved))
end

fn tool_list_unsorted(ctx: McpContext, input: ListUnsortedInput) : Result(LinkListOutput, Text)
  db = try Store.open_database(ctx.sqlite, ctx.db_path).map_error(store_error_message)
  rows = try Store.list_links_by_view(db, Store.Unsorted, input.limit or 50, input.offset or 0)
    .map_error(store_error_message)
  Ok(LinkListOutput(links: rows.map(summarize)))
end

fn build_server() : Mcp.Server(McpContext)
  Mcp.server[McpContext]("mo-links", "0.1.0").tool[
    McpContext,
    SearchLinksInput,
    LinkListOutput,
    Text
  ](
    "search_links",
    "Full-text search across saved titles, domains, URLs, excerpts, and archived articles.",
    tool_search_links
  ).tool[McpContext, GetLinkInput, LinkDetailOutput, Text](
    "get_link",
    "Fetch a single bookmark by ID including its archived plain-text article body.",
    tool_get_link
  ).tool_no_args[McpContext, CollectionsOutput, Text](
    "list_collections",
    "List all flat top-level bookmark collections.",
    tool_list_collections
  ).tool[McpContext, SaveLinkInput, SaveLinkOutput, Text](
    "save_link",
    "Save a URL into Unsorted with canonical URL duplicate detection.",
    tool_save_link
  ).tool[McpContext, MoveLinkInput, LinkSummary, Text](
    "move_link",
    "Move a bookmark into an existing collection ID, or omit collection_id to return it to Unsorted.",
    tool_move_link
  ).tool[McpContext, ListUnsortedInput, LinkListOutput, Text](
    "list_unsorted",
    "List bookmarks currently waiting in the Unsorted inbox for triage.",
    tool_list_unsorted
  )
end

fn must_ok_mcp(res: Result(A, B)) : A
  case res
    Ok(v): v
    Error(_): stop "unexpected mcp test error"
  end
end

test "MCP server exposes all 6 tools and executes end-to-end agent triage workflow"
  sql = Sqlite.fake()
  t0 = Time.parse("2026-12-09T19:00:00Z") or stop "t0"
  clock = Clock.fixed(t0)
  db = must_ok_mcp(Store.open_database(sql, "mcp.sqlite"))
  _init = must_ok_mcp(Store.init_schema(db, clock))
  col = must_ok_mcp(Store.create_collection(db, clock, "Rust & Compilers", 1))

  ctx = McpContext(sqlite: sql, db_path: "mcp.sqlite", clock: clock, events: None, archiver: None)
  srv = build_server()

  (st_init, body_init) = Mcp.handle_json(
    srv,
    ctx,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"test\",\"version\":\"1\"}}}"
  )
  assert st_init == 200
  assert body_init.contains?("\"mo-links\"")

  (st_list, body_list) = Mcp.handle_json(
    srv,
    ctx,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{}}"
  )
  assert st_list == 200
  for tool_name in [
    "search_links",
    "get_link",
    "list_collections",
    "save_link",
    "move_link",
    "list_unsorted"
  ]
    assert body_list.contains?("\"#{tool_name}\"")
  end

  (st_save, body_save) = Mcp.handle_json(
    srv,
    ctx,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"save_link\",\"arguments\":{\"url\":\"https://example.com/cranelift/?utm_source=agent\",\"title\":\"Cranelift Notes\"}}}"
  )
  assert st_save == 200
  assert body_save.contains?("\"created\":true")
  assert body_save.contains?("https://example.com/cranelift")

  _arch = must_ok_mcp(
    Store.update_link_archive(
      db,
      clock,
      must_ok_mcp(Store.claim_archive(db, clock.now, 1)) or stop "claim",
      "Cranelift Notes",
      "JIT compiler walkthrough",
      "Register allocation with regalloc2 and e-graphs.",
      "ok",
      Some(200),
      ""
    )
  )

  (st_unsorted1, body_unsorted1) = Mcp.handle_json(
    srv,
    ctx,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"list_unsorted\",\"arguments\":{}}}"
  )
  assert st_unsorted1 == 200
  assert body_unsorted1.contains?("Cranelift Notes")

  (st_cols, body_cols) = Mcp.handle_json(
    srv,
    ctx,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"list_collections\",\"arguments\":{}}}"
  )
  assert st_cols == 200
  assert body_cols.contains?("Rust & Compilers")

  (st_move, body_move) = Mcp.handle_json(
    srv,
    ctx,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"tools/call\",\"params\":{\"name\":\"move_link\",\"arguments\":{\"link_id\":1,\"collection_id\":#{col
      .id}}}}"
  )
  assert st_move == 200
  assert body_move.contains?("\"collection_id\":#{col.id}")

  (st_unsorted2, body_unsorted2) = Mcp.handle_json(
    srv,
    ctx,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"tools/call\",\"params\":{\"name\":\"list_unsorted\",\"arguments\":{}}}"
  )
  assert st_unsorted2 == 200
  assert not body_unsorted2.contains?("Cranelift Notes")

  (st_search, body_search) = Mcp.handle_json(
    srv,
    ctx,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"tools/call\",\"params\":{\"name\":\"search_links\",\"arguments\":{\"query\":\"regalloc2\"}}}"
  )
  assert st_search == 200
  assert body_search.contains?("Cranelift Notes")

  (st_get, body_get) = Mcp.handle_json(
    srv,
    ctx,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"get_link\",\"arguments\":{\"id\":1}}}"
  )
  assert st_get == 200
  assert body_get.contains?("Register allocation with regalloc2 and e-graphs.")

  (st_missing, body_missing) = Mcp.handle_json(
    srv,
    ctx,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/call\",\"params\":{\"name\":\"get_link\",\"arguments\":{\"id\":9999}}}"
  )
  assert st_missing == 200
  assert body_missing.contains?("\"isError\":true")
end
