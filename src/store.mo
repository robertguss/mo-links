module Store
expose StoreError(..),
Collection(..),
Bookmark(..),
BookmarkView(..),
SaveOutcome(..),
LibraryCounts(..),
open_database,
open_private_database,
init_schema,
list_collections,
create_collection,
upsert_collection_from_raindrop,
save_unsorted,
upsert_link_from_raindrop,
get_link,
list_links_by_view,
list_pending_link_ids,
list_rearchive_candidate_ids,
count_library,
move_to_collection,
update_link_archive,
update_link_cover,
trash_link,
restore_link,
delete_link_permanently,
search_fts,
build_fts_query
use Command
use LinkUrl
use Migrations
use Session

enum StoreError
  Database(SqliteError)
  Decode(Sqlite.SqliteDecodeError)
  Migration(Migrations.MigrationError)
  InvalidUrl(LinkUrl.UrlError)
  InvalidInput(reason: Text)
  DuplicateCollection(name: Text)
  Missing(entity: Text)
  PermissionsFailed(reason: Text)
end

struct Collection
  id: Int
  raindrop_id: Option(Int)
  name: Text
  sort_order: Int
  created_at: Text
end

struct Bookmark
  id: Int
  raindrop_id: Option(Int)
  url: Text
  canonical_url: Text
  domain: Text
  title: Text
  excerpt: Text
  cover_url: Text
  collection_id: Option(Int)
  status: Text
  http_status: Option(Int)
  archived_text: Text
  archived_at: Option(Text)
  trashed_at: Option(Text)
  created_at: Text
  updated_at: Text
end

enum BookmarkView
  All
  Unsorted
  Broken
  Trash
  InCollection(collection_id: Int)
end

enum SaveOutcome
  Created(link: Bookmark)
  Duplicate(link: Bookmark)
end

struct LibraryCounts
  all_count: Int
  unsorted_count: Int
  broken_count: Int
  trash_count: Int
end

struct CountRow
  total: Int
end

struct IdRow
  id: Int
end

link_columns = "id, raindrop_id, url, canonical_url, domain, title, excerpt, cover_url, collection_id, status, http_status, archived_text, archived_at, trashed_at, created_at, updated_at"

link_columns_prefixed = "l.id, l.raindrop_id, l.url, l.canonical_url, l.domain, l.title, l.excerpt, l.cover_url, l.collection_id, l.status, l.http_status, l.archived_text, l.archived_at, l.trashed_at, l.created_at, l.updated_at"

fn format_utc_iso(t: Time) : Text
  raw = t.to_text
  base = raw.drop_suffix("Z") or raw
  parts = base.split(".")
  return "#{base}.000000Z" if parts.size == 1
  whole = parts.first or base
  frac = parts.get(1) or ""
  zeros = if frac.byte_count < 6: "0".repeat(6 - frac.byte_count) else: ""
  "#{whole}.#{frac}#{zeros}Z"
end

fn schema_migrations() : List(Migrations.Migration)
  [
    Migrations.Migration(
      version: 1,
      name: "core_collections_links_fts5",
      sql: """
        CREATE TABLE IF NOT EXISTS collections (
          id INTEGER PRIMARY KEY,
          raindrop_id INTEGER UNIQUE,
          name TEXT NOT NULL UNIQUE,
          sort_order INTEGER NOT NULL DEFAULT 0,
          created_at TEXT NOT NULL
        ) STRICT;

        CREATE TABLE IF NOT EXISTS links (
          id INTEGER PRIMARY KEY,
          raindrop_id INTEGER UNIQUE,
          url TEXT NOT NULL,
          canonical_url TEXT NOT NULL UNIQUE,
          domain TEXT NOT NULL,
          title TEXT NOT NULL,
          excerpt TEXT NOT NULL,
          cover_url TEXT NOT NULL,
          collection_id INTEGER REFERENCES collections(id) ON DELETE SET NULL,
          status TEXT NOT NULL DEFAULT 'pending',
          http_status INTEGER,
          archived_text TEXT NOT NULL DEFAULT '',
          archived_at TEXT,
          trashed_at TEXT,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        ) STRICT;

        CREATE INDEX IF NOT EXISTS links_by_collection ON links (collection_id, trashed_at, created_at DESC);
        CREATE INDEX IF NOT EXISTS links_by_status ON links (status, trashed_at, created_at DESC);
        CREATE INDEX IF NOT EXISTS links_by_trashed ON links (trashed_at, created_at DESC);

        CREATE VIRTUAL TABLE IF NOT EXISTS links_fts USING fts5(
          title,
          domain,
          url,
          excerpt,
          archived_text,
          content='links',
          content_rowid='id',
          tokenize='unicode61 remove_diacritics 2'
        );

        CREATE TRIGGER IF NOT EXISTS links_fts_ai AFTER INSERT ON links
        BEGIN
          INSERT INTO links_fts(rowid, title, domain, url, excerpt, archived_text)
          VALUES (new.id, new.title, new.domain, new.url, new.excerpt, new.archived_text);
        END;

        CREATE TRIGGER IF NOT EXISTS links_fts_ad AFTER DELETE ON links
        BEGIN
          INSERT INTO links_fts(links_fts, rowid, title, domain, url, excerpt, archived_text)
          VALUES ('delete', old.id, old.title, old.domain, old.url, old.excerpt, old.archived_text);
        END;

        CREATE TRIGGER IF NOT EXISTS links_fts_au AFTER UPDATE ON links
        BEGIN
          INSERT INTO links_fts(links_fts, rowid, title, domain, url, excerpt, archived_text)
          VALUES ('delete', old.id, old.title, old.domain, old.url, old.excerpt, old.archived_text);
          INSERT INTO links_fts(rowid, title, domain, url, excerpt, archived_text)
          VALUES (new.id, new.title, new.domain, new.url, new.excerpt, new.archived_text);
        END;
        """
    )
  ]
end

fn open_database(sqlite: Sqlite, path: Text) : Result(Sqlite.Database, StoreError)
  db = try sqlite.open(path).map_error(fn(e) Database(e) end)
  _wal = try db.query("PRAGMA journal_mode = WAL", []).map_error(fn(e) Database(e) end)
  _busy = try db.query("PRAGMA busy_timeout = 5000", []).map_error(fn(e) Database(e) end)
  Ok(db)
end

fn chmod_private(command: Command, target: Text) : Result(Unit, StoreError)
  confined = command.allow_programs(["chmod"])
  out = try confined.run("chmod", ["600", target], 5.seconds).map_error(
    fn(e) PermissionsFailed(reason: e.to_text) end
  )
  return Error(PermissionsFailed(reason: out.stderr.trim)) if not out.ok?
  Ok(Unit)
end

fn open_private_database(sqlite: Sqlite, files: Files, command: Command, path: Text) : Result(
  Sqlite.Database,
  StoreError
)
  db = try open_database(sqlite, path)
  return Ok(db) if path == ":memory:"
  if files.exists?(path)
    try chmod_private(command, path)
  end
  for suffix in ["-wal", "-shm", "-journal"]
    sidecar = "#{path}#{suffix}"
    if files.exists?(sidecar)
      try chmod_private(command, sidecar)
    end
  end
  Ok(db)
end

fn init_schema(db: Sqlite.Database, clock: Clock) : Result(Unit, StoreError)
  _applied = try Migrations.run(db, clock, schema_migrations()).map_error(fn(e) Migration(e) end)
  try Session.init_schema(db).map_error(fn(e) Database(e) end)
  Ok(Unit)
end

fn list_collections(db: Sqlite.Database) : Result(List(Collection), StoreError)
  rows = try db.query(
    "SELECT id, raindrop_id, name, sort_order, created_at FROM collections ORDER BY sort_order ASC, name ASC, id ASC",
    []
  ).map_error(fn(e) Database(e) end)
  Sqlite.decode[Collection](rows).map_error(fn(e) Decode(e) end)
end

fn find_collection_by_id(db: Sqlite.Database, id: Int) : Result(Option(Collection), StoreError)
  rows = try db.query(
    "SELECT id, raindrop_id, name, sort_order, created_at FROM collections WHERE id = ?",
    [Sqlite.Integer(id)]
  ).map_error(fn(e) Database(e) end)
  Sqlite.decode_optional[Collection](rows).map_error(fn(e) Decode(e) end)
end

fn find_collection_by_name(db: Sqlite.Database, name: Text) : Result(Option(Collection), StoreError)
  rows = try db.query(
    "SELECT id, raindrop_id, name, sort_order, created_at FROM collections WHERE name = ?",
    [Sqlite.String(name)]
  ).map_error(fn(e) Database(e) end)
  Sqlite.decode_optional[Collection](rows).map_error(fn(e) Decode(e) end)
end

fn find_collection_by_raindrop_id(db: Sqlite.Database, raindrop_id: Int) : Result(
  Option(Collection),
  StoreError
)
  rows = try db.query(
    "SELECT id, raindrop_id, name, sort_order, created_at FROM collections WHERE raindrop_id = ?",
    [Sqlite.Integer(raindrop_id)]
  ).map_error(fn(e) Database(e) end)
  Sqlite.decode_optional[Collection](rows).map_error(fn(e) Decode(e) end)
end

fn create_collection(db: Sqlite.Database, clock: Clock, raw_name: Text, sort_order: Int) : Result(
  Collection,
  StoreError
)
  name = raw_name.trim
  return Error(InvalidInput(reason: "collection name must not be empty")) if name.empty?
  now_iso = format_utc_iso(clock.now)
  Sqlite.transaction(
    db,
    fn(tx)
      existing = try find_collection_by_name(tx, name)
      return Error(DuplicateCollection(name: name)) if existing != None
      exec = try tx.execute(
        "INSERT INTO collections (raindrop_id, name, sort_order, created_at) VALUES (NULL, ?, ?, ?)",
        [Sqlite.String(name), Sqlite.Integer(sort_order), Sqlite.String(now_iso)]
      ).map_error(fn(e) Database(e) end)
      found = try find_collection_by_id(tx, exec.last_insert_rowid)
      case found
        Some(col): Ok(col)
        None: Error(Missing(entity: "collection"))
      end
    end,
    fn(e) Database(e) end
  )
end

fn upsert_collection_from_raindrop(
  db: Sqlite.Database,
  clock: Clock,
  raindrop_id: Int,
  raw_name: Text,
  sort_order: Int
) : Result(Collection, StoreError)
  name = raw_name.trim
  return Error(InvalidInput(reason: "collection name must not be empty")) if name.empty?
  now_iso = format_utc_iso(clock.now)
  Sqlite.transaction(
    db,
    fn(tx)
      by_rd = try find_collection_by_raindrop_id(tx, raindrop_id)
      case by_rd
        Some(col):
          _upd = try tx.execute(
            "UPDATE collections SET name = ?, sort_order = ? WHERE id = ?",
            [Sqlite.String(name), Sqlite.Integer(sort_order), Sqlite.Integer(col.id)]
          ).map_error(fn(e) Database(e) end)
          refreshed = try find_collection_by_id(tx, col.id)
          case refreshed
            Some(c): Ok(c)
            None: Error(Missing(entity: "collection"))
          end
        None:
          by_name = try find_collection_by_name(tx, name)
          case by_name
            Some(existing):
              _upd = try tx.execute(
                "UPDATE collections SET raindrop_id = ?, sort_order = ? WHERE id = ?",
                [
                  Sqlite.Integer(raindrop_id),
                  Sqlite.Integer(sort_order),
                  Sqlite.Integer(existing.id)
                ]
              ).map_error(fn(e) Database(e) end)
              refreshed = try find_collection_by_id(tx, existing.id)
              case refreshed
                Some(c): Ok(c)
                None: Error(Missing(entity: "collection"))
              end
            None:
              exec = try tx.execute(
                "INSERT INTO collections (raindrop_id, name, sort_order, created_at) VALUES (?, ?, ?, ?)",
                [
                  Sqlite.Integer(raindrop_id),
                  Sqlite.String(name),
                  Sqlite.Integer(sort_order),
                  Sqlite.String(now_iso)
                ]
              ).map_error(fn(e) Database(e) end)
              found = try find_collection_by_id(tx, exec.last_insert_rowid)
              case found
                Some(c): Ok(c)
                None: Error(Missing(entity: "collection"))
              end
          end
      end
    end,
    fn(e) Database(e) end
  )
end

fn get_link(db: Sqlite.Database, id: Int) : Result(Option(Bookmark), StoreError)
  rows = try db.query("SELECT #{link_columns} FROM links WHERE id = ?", [Sqlite.Integer(id)])
    .map_error(fn(e) Database(e) end)
  Sqlite.decode_optional[Bookmark](rows).map_error(fn(e) Decode(e) end)
end

fn find_link_by_canonical_url(db: Sqlite.Database, canonical_url: Text) : Result(
  Option(Bookmark),
  StoreError
)
  rows = try db.query(
    "SELECT #{link_columns} FROM links WHERE canonical_url = ?",
    [Sqlite.String(canonical_url)]
  ).map_error(fn(e) Database(e) end)
  Sqlite.decode_optional[Bookmark](rows).map_error(fn(e) Decode(e) end)
end

fn save_unsorted(
  db: Sqlite.Database,
  clock: Clock,
  raw_url: Text,
  raw_title: Text,
  raw_excerpt: Text,
  raw_cover_url: Text
) : Result(SaveOutcome, StoreError)
  canonical = try LinkUrl.canonicalize(raw_url).map_error(fn(e) InvalidUrl(e) end)
  domain = try LinkUrl.extract_domain(raw_url).map_error(fn(e) InvalidUrl(e) end)
  clean_url = raw_url.trim
  trimmed_title = raw_title.trim
  title = if trimmed_title.empty?: domain else: trimmed_title
  excerpt = raw_excerpt.trim
  cover_url = raw_cover_url.trim
  now_iso = format_utc_iso(clock.now)

  Sqlite.transaction(
    db,
    fn(tx)
      existing = try find_link_by_canonical_url(tx, canonical)
      case existing
        Some(found): return Ok(Duplicate(link: found))
        None: Unit
      end
      exec = try tx.execute(
        "INSERT INTO links (raindrop_id, url, canonical_url, domain, title, excerpt, cover_url, collection_id, status, http_status, archived_text, archived_at, trashed_at, created_at, updated_at) VALUES (NULL, ?, ?, ?, ?, ?, ?, NULL, 'pending', NULL, '', NULL, NULL, ?, ?)",
        [
          Sqlite.String(clean_url),
          Sqlite.String(canonical),
          Sqlite.String(domain),
          Sqlite.String(title),
          Sqlite.String(excerpt),
          Sqlite.String(cover_url),
          Sqlite.String(now_iso),
          Sqlite.String(now_iso)
        ]
      ).map_error(fn(e) Database(e) end)
      inserted = try get_link(tx, exec.last_insert_rowid)
      case inserted
        Some(link): Ok(Created(link: link))
        None: Error(Missing(entity: "link"))
      end
    end,
    fn(e) Database(e) end
  )
end

fn find_link_by_raindrop_id(db: Sqlite.Database, raindrop_id: Int) : Result(
  Option(Bookmark),
  StoreError
)
  rows = try db.query(
    "SELECT #{link_columns} FROM links WHERE raindrop_id = ?",
    [Sqlite.Integer(raindrop_id)]
  ).map_error(fn(e) Database(e) end)
  Sqlite.decode_optional[Bookmark](rows).map_error(fn(e) Decode(e) end)
end

fn upsert_link_from_raindrop(
  db: Sqlite.Database,
  clock: Clock,
  raindrop_id: Int,
  raw_url: Text,
  raw_title: Text,
  raw_excerpt: Text,
  raw_cover_url: Text,
  collection_id: Option(Int),
  raw_created_at: Text,
  trashed?: Bool
) : Result(Bookmark, StoreError)
  canonical = try LinkUrl.canonicalize(raw_url).map_error(fn(e) InvalidUrl(e) end)
  domain = try LinkUrl.extract_domain(raw_url).map_error(fn(e) InvalidUrl(e) end)
  clean_url = raw_url.trim
  trimmed_title = raw_title.trim
  title = if trimmed_title.empty?: domain else: trimmed_title
  excerpt = raw_excerpt.trim
  cover_url = raw_cover_url.trim
  now_iso = format_utc_iso(clock.now)
  created_iso = if raw_created_at.trim.empty?: now_iso else: raw_created_at.trim
  col_val = case collection_id
    Some(cid): Sqlite.Integer(cid)
    None: Sqlite.Null
  end
  trashed_val = if trashed?: Sqlite.String(now_iso) else: Sqlite.Null

  Sqlite.transaction(
    db,
    fn(tx)
      existing = case try find_link_by_raindrop_id(tx, raindrop_id)
        Some(found): Some(found)
        None: try find_link_by_canonical_url(tx, canonical)
      end
      case existing
        Some(found):
          next_title = if trimmed_title.empty?: found.title else: trimmed_title
          next_excerpt = if excerpt.empty?: found.excerpt else: excerpt
          next_cover = if cover_url.empty?: found.cover_url else: cover_url
          _upd = try tx.execute(
            "UPDATE links SET raindrop_id = ?, title = ?, excerpt = ?, cover_url = ?, collection_id = ?, trashed_at = ?, updated_at = ? WHERE id = ?",
            [
              Sqlite.Integer(raindrop_id),
              Sqlite.String(next_title),
              Sqlite.String(next_excerpt),
              Sqlite.String(next_cover),
              col_val,
              trashed_val,
              Sqlite.String(now_iso),
              Sqlite.Integer(found.id)
            ]
          ).map_error(fn(e) Database(e) end)
          refreshed = try get_link(tx, found.id)
          case refreshed
            Some(link): Ok(link)
            None: Error(Missing(entity: "link"))
          end
        None:
          exec = try tx.execute(
            "INSERT INTO links (raindrop_id, url, canonical_url, domain, title, excerpt, cover_url, collection_id, status, http_status, archived_text, archived_at, trashed_at, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'pending', NULL, '', NULL, ?, ?, ?)",
            [
              Sqlite.Integer(raindrop_id),
              Sqlite.String(clean_url),
              Sqlite.String(canonical),
              Sqlite.String(domain),
              Sqlite.String(title),
              Sqlite.String(excerpt),
              Sqlite.String(cover_url),
              col_val,
              trashed_val,
              Sqlite.String(created_iso),
              Sqlite.String(now_iso)
            ]
          ).map_error(fn(e) Database(e) end)
          inserted = try get_link(tx, exec.last_insert_rowid)
          case inserted
            Some(link): Ok(link)
            None: Error(Missing(entity: "link"))
          end
      end
    end,
    fn(e) Database(e) end
  )
end

fn list_pending_link_ids(db: Sqlite.Database, limit: Int) : Result(List(Int), StoreError)
  lim = clamp_limit(limit)
  rows = try db.query(
    "SELECT id FROM links WHERE trashed_at IS NULL AND status = 'pending' ORDER BY created_at DESC, id DESC LIMIT ?",
    [Sqlite.Integer(lim)]
  ).map_error(fn(e) Database(e) end)
  decoded = try Sqlite.decode[IdRow](rows).map_error(fn(e) Decode(e) end)
  Ok(decoded.map(fn(r) r.id end))
end

fn list_rearchive_candidate_ids(db: Sqlite.Database, include_broken?: Bool, limit: Int) : Result(
  List(Int),
  StoreError
)
  lim = clamp_limit(limit)
  sql = if include_broken?
    "SELECT id FROM links WHERE trashed_at IS NULL AND (status = 'pending' OR status = 'broken') ORDER BY created_at DESC, id DESC LIMIT ?"
  else
    "SELECT id FROM links WHERE trashed_at IS NULL AND status = 'pending' ORDER BY created_at DESC, id DESC LIMIT ?"
  end
  rows = try db.query(sql, [Sqlite.Integer(lim)]).map_error(fn(e) Database(e) end)
  decoded = try Sqlite.decode[IdRow](rows).map_error(fn(e) Decode(e) end)
  Ok(decoded.map(fn(r) r.id end))
end

fn query_count(db: Sqlite.Database, sql: Text) : Result(Int, StoreError)
  rows = try db.query(sql, []).map_error(fn(e) Database(e) end)
  row = try Sqlite.decode_one[CountRow](rows).map_error(fn(e) Decode(e) end)
  Ok(row.total)
end

fn count_library(db: Sqlite.Database) : Result(LibraryCounts, StoreError)
  all_c = try query_count(db, "SELECT COUNT(*) AS total FROM links WHERE trashed_at IS NULL")
  unsorted_c = try query_count(
    db,
    "SELECT COUNT(*) AS total FROM links WHERE trashed_at IS NULL AND collection_id IS NULL"
  )
  broken_c = try query_count(
    db,
    "SELECT COUNT(*) AS total FROM links WHERE trashed_at IS NULL AND status = 'broken'"
  )
  trash_c = try query_count(db, "SELECT COUNT(*) AS total FROM links WHERE trashed_at IS NOT NULL")
  Ok(
    LibraryCounts(
      all_count: all_c,
      unsorted_count: unsorted_c,
      broken_count: broken_c,
      trash_count: trash_c
    )
  )
end

fn clamp_limit(limit: Int) : Int
  return 50 if limit <= 0
  return 200 if limit > 200
  limit
end

fn clamp_offset(offset: Int) : Int
  if offset < 0: 0 else: offset
end

fn list_links_by_view(db: Sqlite.Database, view: BookmarkView, limit: Int, offset: Int) : Result(
  List(Bookmark),
  StoreError
)
  lim = clamp_limit(limit)
  off = clamp_offset(offset)
  rows = case view
    All: try db.query(
      "SELECT #{link_columns} FROM links WHERE trashed_at IS NULL ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?",
      [Sqlite.Integer(lim), Sqlite.Integer(off)]
    ).map_error(fn(e) Database(e) end)
    Unsorted: try db.query(
      "SELECT #{link_columns} FROM links WHERE trashed_at IS NULL AND collection_id IS NULL ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?",
      [Sqlite.Integer(lim), Sqlite.Integer(off)]
    ).map_error(fn(e) Database(e) end)
    Broken: try db.query(
      "SELECT #{link_columns} FROM links WHERE trashed_at IS NULL AND status = 'broken' ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?",
      [Sqlite.Integer(lim), Sqlite.Integer(off)]
    ).map_error(fn(e) Database(e) end)
    Trash: try db.query(
      "SELECT #{link_columns} FROM links WHERE trashed_at IS NOT NULL ORDER BY trashed_at DESC, id DESC LIMIT ? OFFSET ?",
      [Sqlite.Integer(lim), Sqlite.Integer(off)]
    ).map_error(fn(e) Database(e) end)
    InCollection(collection_id: cid): try db.query(
      "SELECT #{link_columns} FROM links WHERE trashed_at IS NULL AND collection_id = ? ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?",
      [Sqlite.Integer(cid), Sqlite.Integer(lim), Sqlite.Integer(off)]
    ).map_error(fn(e) Database(e) end)
  end
  Sqlite.decode[Bookmark](rows).map_error(fn(e) Decode(e) end)
end

fn move_to_collection(db: Sqlite.Database, clock: Clock, link_id: Int, collection_id: Option(Int)) : Result(
  Bookmark,
  StoreError
)
  now_iso = format_utc_iso(clock.now)
  Sqlite.transaction(
    db,
    fn(tx)
      col_val = case collection_id
        Some(cid):
          found_col = try find_collection_by_id(tx, cid)
          return Error(Missing(entity: "collection")) if found_col == None
          Sqlite.Integer(cid)
        None: Sqlite.Null
      end
      exec = try tx.execute(
        "UPDATE links SET collection_id = ?, updated_at = ? WHERE id = ?",
        [col_val, Sqlite.String(now_iso), Sqlite.Integer(link_id)]
      ).map_error(fn(e) Database(e) end)
      return Error(Missing(entity: "link")) if exec.changes == 0
      refreshed = try get_link(tx, link_id)
      case refreshed
        Some(link): Ok(link)
        None: Error(Missing(entity: "link"))
      end
    end,
    fn(e) Database(e) end
  )
end

fn update_link_archive(
  db: Sqlite.Database,
  clock: Clock,
  link_id: Int,
  title: Text,
  excerpt: Text,
  archived_text: Text,
  status: Text,
  http_status: Option(Int)
) : Result(Bookmark, StoreError)
  now_iso = format_utc_iso(clock.now)
  http_val = case http_status
    Some(code): Sqlite.Integer(code)
    None: Sqlite.Null
  end
  archived_at_val = if archived_text.trim.empty?: Sqlite.Null else: Sqlite.String(now_iso)
  exec = try db.execute(
    "UPDATE links SET title = ?, excerpt = ?, archived_text = ?, status = ?, http_status = ?, archived_at = ?, updated_at = ? WHERE id = ?",
    [
      Sqlite.String(title.trim),
      Sqlite.String(excerpt.trim),
      Sqlite.String(archived_text),
      Sqlite.String(status.trim),
      http_val,
      archived_at_val,
      Sqlite.String(now_iso),
      Sqlite.Integer(link_id)
    ]
  ).map_error(fn(e) Database(e) end)
  return Error(Missing(entity: "link")) if exec.changes == 0
  refreshed = try get_link(db, link_id)
  case refreshed
    Some(link): Ok(link)
    None: Error(Missing(entity: "link"))
  end
end

fn update_link_cover(db: Sqlite.Database, clock: Clock, link_id: Int, cover_url: Text) : Result(
  Bookmark,
  StoreError
)
  now_iso = format_utc_iso(clock.now)
  exec = try db.execute(
    "UPDATE links SET cover_url = ?, updated_at = ? WHERE id = ?",
    [Sqlite.String(cover_url.trim), Sqlite.String(now_iso), Sqlite.Integer(link_id)]
  ).map_error(fn(e) Database(e) end)
  return Error(Missing(entity: "link")) if exec.changes == 0
  refreshed = try get_link(db, link_id)
  case refreshed
    Some(link): Ok(link)
    None: Error(Missing(entity: "link"))
  end
end

fn trash_link(db: Sqlite.Database, clock: Clock, link_id: Int) : Result(Bookmark, StoreError)
  now_iso = format_utc_iso(clock.now)
  exec = try db.execute(
    "UPDATE links SET trashed_at = ?, updated_at = ? WHERE id = ?",
    [Sqlite.String(now_iso), Sqlite.String(now_iso), Sqlite.Integer(link_id)]
  ).map_error(fn(e) Database(e) end)
  return Error(Missing(entity: "link")) if exec.changes == 0
  refreshed = try get_link(db, link_id)
  case refreshed
    Some(link): Ok(link)
    None: Error(Missing(entity: "link"))
  end
end

fn restore_link(db: Sqlite.Database, clock: Clock, link_id: Int) : Result(Bookmark, StoreError)
  now_iso = format_utc_iso(clock.now)
  exec = try db.execute(
    "UPDATE links SET trashed_at = NULL, updated_at = ? WHERE id = ?",
    [Sqlite.String(now_iso), Sqlite.Integer(link_id)]
  ).map_error(fn(e) Database(e) end)
  return Error(Missing(entity: "link")) if exec.changes == 0
  refreshed = try get_link(db, link_id)
  case refreshed
    Some(link): Ok(link)
    None: Error(Missing(entity: "link"))
  end
end

fn delete_link_permanently(db: Sqlite.Database, link_id: Int) : Result(Bool, StoreError)
  exec = try db.execute("DELETE FROM links WHERE id = ?", [Sqlite.Integer(link_id)]).map_error(
    fn(e) Database(e) end
  )
  Ok(exec.changes > 0)
end

fn build_fts_query(raw: Text) : Option(Text)
  examples
    build_fts_query("  sqlite fts5  ") == Some("\"sqlite\"* \"fts5\"*")
    build_fts_query("C++ OR \"quoted\" (test)") == Some("\"C++\"* \"OR\"* \"quoted\"* \"(test)\"*")
    build_fts_query("   ") == None
  end

  promise "formatted FTS queries are non-empty and end with prefix wildcard"
    case result
      Some(q): not q.trim.empty? and q.ends_with?("*")
      None: true
    end
  end

  tokens = raw.words
  var terms = []
  for token in tokens
    cleaned = token.replace("\"", "").trim
    if not cleaned.empty?
      terms = terms.append("\"#{cleaned}\"*")
    end
  end
  return None if terms.empty?
  Some(terms.join(" "))
end

fn search_fts(db: Sqlite.Database, raw_query: Text, include_trash?: Bool, limit: Int) : Result(
  List(Bookmark),
  StoreError
)
  fts_expr = case build_fts_query(raw_query)
    Some(q): q
    None: return Ok([])
  end
  lim = clamp_limit(limit)
  sql = if include_trash?
    "SELECT #{link_columns_prefixed} FROM links_fts f JOIN links l ON l.id = f.rowid WHERE links_fts MATCH ? ORDER BY bm25(links_fts), l.created_at DESC, l.id DESC LIMIT ?"
  else
    "SELECT #{link_columns_prefixed} FROM links_fts f JOIN links l ON l.id = f.rowid WHERE links_fts MATCH ? AND l.trashed_at IS NULL ORDER BY bm25(links_fts), l.created_at DESC, l.id DESC LIMIT ?"
  end
  rows = try db.query(sql, [Sqlite.String(fts_expr), Sqlite.Integer(lim)]).map_error(
    fn(e) Database(e) end
  )
  Sqlite.decode[Bookmark](rows).map_error(fn(e) Decode(e) end)
end

fn must_ok_store(res: Result(A, B)) : A
  case res
    Ok(v): v
    Error(_): stop "unexpected store test error"
  end
end

test "schema init, collections CRUD, Raindrop upsert idempotence, and duplicate rejection"
  sql = Sqlite.fake()
  db = must_ok_store(open_database(sql, "links.sqlite"))
  t0 = Time.parse("2026-12-09T10:00:00Z") or stop "t0"
  clock = Clock.fixed(t0)

  assert init_schema(db, clock) == Ok(Unit)
  assert init_schema(db, clock) == Ok(Unit)

  c1 = must_ok_store(create_collection(db, clock, "  Programming  ", 2))
  assert c1.name == "Programming"
  assert c1.sort_order == 2
  assert c1.raindrop_id == None
  assert create_collection(db, clock, "Programming", 1) ==
    Error(DuplicateCollection(name: "Programming"))
  assert create_collection(db, clock, "   ", 0) is Error(InvalidInput(reason: _))

  c2 = must_ok_store(upsert_collection_from_raindrop(db, clock, 4201, "AI & Agents", 1))
  assert c2.raindrop_id == Some(4201)
  c2_again = must_ok_store(upsert_collection_from_raindrop(db, clock, 4201, "AI Research", 0))
  assert c2_again.id == c2.id
  assert c2_again.name == "AI Research"
  assert c2_again.sort_order == 0

  c1_linked = must_ok_store(upsert_collection_from_raindrop(db, clock, 4202, "Programming", 5))
  assert c1_linked.id == c1.id
  assert c1_linked.raindrop_id == Some(4202)

  listed = must_ok_store(list_collections(db))
  assert listed.size == 2
  assert (listed.get(0) or stop "c0").name == "AI Research"
  assert (listed.get(1) or stop "c1").name == "Programming"
end

test "link save, canonical duplicate detection, views, moves, trash, and FTS5 sync on insert/update/delete"
  sql = Sqlite.fake()
  db = must_ok_store(open_database(sql, "links-fts.sqlite"))
  t0 = Time.parse("2026-12-09T10:00:00Z") or stop "t0"
  t1 = Time.parse("2026-12-09T10:05:00Z") or stop "t1"
  clock0 = Clock.fixed(t0)
  clock1 = Clock.fixed(t1)
  _init = must_ok_store(init_schema(db, clock0))

  col = must_ok_store(create_collection(db, clock0, "Systems", 1))

  saved1 = must_ok_store(
    save_unsorted(
      db,
      clock0,
      "HTTPS://www.Example.COM:443/articles/mo-vm/?utm_source=hn#intro",
      "Mo Virtual Machine Notes",
      "Deep dive into Cranelift JIT and capability safety",
      "https://example.com/cover.png"
    )
  )
  link1 = case saved1
    Created(link: l): l
    Duplicate(link: _): stop "expected Created"
  end
  assert link1.canonical_url == "https://www.example.com/articles/mo-vm"
  assert link1.domain == "example.com"
  assert link1.collection_id == None
  assert link1.status == "pending"

  dup = must_ok_store(
    save_unsorted(
      db,
      clock1,
      "https://www.example.com/articles/mo-vm?fbclid=xyz999",
      "Duplicate Title Ignored",
      "",
      ""
    )
  )
  case dup
    Duplicate(link: existing): assert existing.id == link1.id
    Created(link: _): stop "expected Duplicate"
  end

  assert save_unsorted(db, clock0, "file:///etc/passwd", "Bad", "", "") is Error(InvalidUrl(_))

  saved2 = must_ok_store(
    save_unsorted(
      db,
      clock1,
      "https://sqlite.org/fts5.html",
      "SQLite FTS5 Extension",
      "Full-text search virtual tables",
      ""
    )
  )
  link2 = case saved2
    Created(link: l): l
    Duplicate(link: _): stop "expected Created link2"
  end

  assert must_ok_store(list_links_by_view(db, All, 50, 0)).size == 2
  assert must_ok_store(list_links_by_view(db, Unsorted, 50, 0)).size == 2
  assert must_ok_store(list_links_by_view(db, Broken, 50, 0)).size == 0

  moved = must_ok_store(move_to_collection(db, clock1, link1.id, Some(col.id)))
  assert moved.collection_id == Some(col.id)
  assert must_ok_store(list_links_by_view(db, Unsorted, 50, 0)).size == 1
  assert must_ok_store(list_links_by_view(db, InCollection(collection_id: col.id), 50, 0)).size == 1
  assert move_to_collection(db, clock1, link1.id, Some(99999)) ==
    Error(Missing(entity: "collection"))

  hits_initial = must_ok_store(search_fts(db, "Cranelift", false, 20))
  assert hits_initial.size == 1
  assert (hits_initial.first or stop "hit").id == link1.id

  _archived = must_ok_store(
    update_link_archive(
      db,
      clock1,
      link1.id,
      "Mo Runtime Architecture",
      "Updated excerpt",
      "Deterministic VOPR chaos testing and zero-socket sqlite fakes.",
      "ok",
      Some(200)
    )
  )
  assert must_ok_store(search_fts(db, "Cranelift", false, 20)).size == 0
  hits_updated = must_ok_store(search_fts(db, "VOPR deterministic", false, 20))
  assert hits_updated.size == 1
  assert (hits_updated.first or stop "updated hit").id == link1.id

  _broken = must_ok_store(
    update_link_archive(db, clock1, link2.id, link2.title, link2.excerpt, "", "broken", Some(404))
  )
  assert must_ok_store(list_links_by_view(db, Broken, 50, 0)).size == 1

  _trashed = must_ok_store(trash_link(db, clock1, link1.id))
  assert must_ok_store(list_links_by_view(db, All, 50, 0)).size == 1
  assert must_ok_store(list_links_by_view(db, Trash, 50, 0)).size == 1
  assert must_ok_store(search_fts(db, "VOPR", false, 20)).size == 0
  assert must_ok_store(search_fts(db, "VOPR", true, 20)).size == 1

  assert must_ok_store(delete_link_permanently(db, link1.id))
  assert must_ok_store(get_link(db, link1.id)) == None
  assert must_ok_store(search_fts(db, "VOPR", true, 20)).size == 0
  assert must_ok_store(search_fts(db, "fts5 OR (non-breaking) \"quotes\"", false, 20)).size == 0
  assert must_ok_store(search_fts(db, "   ", false, 20)).size == 0
end

test "open_private_database enforces 0o600 permissions on db and wal sidecars"
  sql = Sqlite.fake()
  files = Files.in_memory({"mo-links.sqlite": "", "mo-links.sqlite-wal": "wal"})
  cmd = Command.fake(
    Command.replies([
      (Command.spec("chmod", ["600", "mo-links.sqlite"]), Command.ok_output("")),
      (Command.spec("chmod", ["600", "mo-links.sqlite-wal"]), Command.ok_output(""))
    ])
  )
  assert open_private_database(sql, files, cmd, "mo-links.sqlite") is Ok(_)

  bad_cmd = Command.fake(
    Command.replies([
      (
        Command.spec("chmod", ["600", "mo-links.sqlite"]),
        Command.output(1, "", "permission denied")
      )
    ])
  )
  assert open_private_database(
    sql,
    Files.in_memory({"mo-links.sqlite": ""}),
    bad_cmd,
    "mo-links.sqlite"
  ) is
    Error(PermissionsFailed(reason: _))
end
