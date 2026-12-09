module SyncCoord
expose SyncCoordinator,
SyncState(..),
SyncStatus(..),
status,
begin_import,
record_import_page,
finish_import,
fail_import,
record_archive_result,
record_rearchive_run,
set_auto_archive

struct SyncStatus
  import_running?: Bool
  last_import_page: Int
  imported_collections: Int
  imported_links: Int
  archived_ok: Int
  archived_broken: Int
  rearchive_runs: Int
  last_error: Option(Text)
  last_import_at: Option(Text)
  last_archive_at: Option(Text)
  auto_archive_enabled?: Bool
end

struct SyncState
  import_running?: Bool
  last_import_page: Int
  imported_collections: Int
  imported_links: Int
  archived_ok: Int
  archived_broken: Int
  rearchive_runs: Int
  last_error: Option(Text)
  last_import_at: Option(Text)
  last_archive_at: Option(Text)
  auto_archive_enabled?: Bool
end

fn initial_state() : SyncState
  SyncState(
    import_running?: false,
    last_import_page: 0,
    imported_collections: 0,
    imported_links: 0,
    archived_ok: 0,
    archived_broken: 0,
    rearchive_runs: 0,
    last_error: None,
    last_import_at: None,
    last_archive_at: None,
    auto_archive_enabled?: true
  )
end

durable actor SyncCoordinator
  state SyncState = initial_state()
  calls status,
  begin_import,
  record_import_page,
  finish_import,
  fail_import,
  record_archive_result,
  record_rearchive_run,
  set_auto_archive

  promise on record_archive_result
    after.archived_ok + after.archived_broken == before.archived_ok + before.archived_broken + 1
  end

  promise on record_import_page
    after.imported_links >= before.imported_links and
      after.last_import_page >= before.last_import_page
  end

  promise on record_rearchive_run
    after.rearchive_runs == before.rearchive_runs + 1
  end
end

fn to_status(state: SyncState) : SyncStatus
  SyncStatus(
    import_running?: state.import_running?,
    last_import_page: state.last_import_page,
    imported_collections: state.imported_collections,
    imported_links: state.imported_links,
    archived_ok: state.archived_ok,
    archived_broken: state.archived_broken,
    rearchive_runs: state.rearchive_runs,
    last_error: state.last_error,
    last_import_at: state.last_import_at,
    last_archive_at: state.last_archive_at,
    auto_archive_enabled?: state.auto_archive_enabled?
  )
end

fn status(state: SyncState, _now: Time) : SyncStatus
  to_status(state)
end

fn begin_import(state: SyncState, now: Time) : Result((SyncState, Bool), Text)
  return Error("import already running") if state.import_running?
  next = state with {
    import_running?: true,
    last_import_page: 0,
    last_error: None,
    last_import_at: Some(now.to_text)
  }
  Ok((next, true))
end

fn record_import_page(
  state: SyncState,
  now: Time,
  page: Int,
  collections_added: Int,
  links_added: Int
) : (SyncState, SyncState)
  safe_page = if page > state.last_import_page: page else: state.last_import_page
  safe_cols = if collections_added > 0: collections_added else: 0
  safe_links = if links_added > 0: links_added else: 0
  next = state with {
    last_import_page: safe_page,
    imported_collections: state.imported_collections + safe_cols,
    imported_links: state.imported_links + safe_links,
    last_import_at: Some(now.to_text)
  }
  (next, next)
end

fn finish_import(state: SyncState, now: Time) : (SyncState, SyncState)
  next = state with { import_running?: false, last_error: None, last_import_at: Some(now.to_text) }
  (next, next)
end

fn fail_import(state: SyncState, now: Time, reason: Text) : (SyncState, SyncState)
  next = state with {
    import_running?: false,
    last_error: Some(reason),
    last_import_at: Some(now.to_text)
  }
  (next, next)
end

fn record_archive_result(state: SyncState, now: Time, ok?: Bool) : (SyncState, SyncState)
  next = if ok?
    state with { archived_ok: state.archived_ok + 1, last_archive_at: Some(now.to_text) }
  else
    state with { archived_broken: state.archived_broken + 1, last_archive_at: Some(now.to_text) }
  end
  (next, next)
end

fn record_rearchive_run(state: SyncState, now: Time) : (SyncState, SyncStatus)
  next = state with { rearchive_runs: state.rearchive_runs + 1, last_archive_at: Some(now.to_text) }
  (next, to_status(next))
end

fn set_auto_archive(state: SyncState, _now: Time, enabled?: Bool) : (SyncState, Bool)
  next = state with { auto_archive_enabled?: enabled? }
  (next, enabled?)
end

test "SyncCoordinator tracks import cursor, archive counters, and preserves state across restart"
  t0 = Time.parse("2026-12-09T16:00:00Z") or stop "t0"
  coord = Actor.start_at(SyncCoordinator, t0)
  assert not coord.status.import_running?
  assert coord.status.auto_archive_enabled?

  assert coord.begin_import == Ok(true)
  assert coord.begin_import == Error("import already running")
  _p1 = coord.record_import_page(1, 21, 50)
  _p2 = coord.record_import_page(2, 0, 50)
  done = coord.finish_import
  assert not done.import_running?
  assert done.imported_collections == 21
  assert done.imported_links == 100
  assert done.last_import_page == 2

  _ok = coord.record_archive_result(true)
  _bad = coord.record_archive_result(false)
  ra = coord.record_rearchive_run
  assert ra.rearchive_runs == 1
  assert coord.set_auto_archive(false) == false

  Actor.crash(coord)
  Actor.restart(coord)
  restored = coord.status
  assert restored.imported_collections == 21
  assert restored.imported_links == 100
  assert restored.archived_ok == 1
  assert restored.archived_broken == 1
  assert restored.rearchive_runs == 1
  assert not restored.auto_archive_enabled?
end
