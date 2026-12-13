"""Compare the local service's archive totals against the active library."""
import contextlib
import http.client
import json
import os
from pathlib import Path
import sqlite3
import time


def status():
    conn = http.client.HTTPConnection("127.0.0.1", 8080, timeout=5)
    try:
        token = os.environ["MO_LINKS_API_TOKEN"]
        conn.request("GET", "/api/sync-status", headers={"Authorization": f"Bearer {token}"})
        response = conn.getresponse()
        if response.status != 200:
            raise RuntimeError(f"sync status returned HTTP {response.status}")
        data = json.loads(response.read())
        return data["archived_ok"], data["archived_broken"]
    finally:
        conn.close()


def sample(db):
    return db.execute("""
        SELECT count(*), count(*) FILTER (WHERE status = 'ok'),
               count(*) FILTER (WHERE status = 'broken'),
               count(*) FILTER (WHERE status = 'pending'),
               count(*) FILTER (WHERE status = 'pending' AND archive_until <= ?),
               min(id) FILTER (WHERE status = 'pending')
        FROM links WHERE trashed_at IS NULL
    """, (time.time_ns() // 1000,)).fetchone()


def check(db, state):
    for attempt in range(3):
        before = sample(db)
        reported = status()
        after = sample(db)
        if before == after and reported == after[1:3]:
            break
        if attempt < 2:
            time.sleep(1)
    else:
        raise RuntimeError("no matching archive totals after three samples")
    active, ok, broken, pending, expired, first = after
    print(f"active={active} ok={ok} broken={broken} pending={pending} expired={expired} totals=match")
    if active != ok + broken + pending:
        raise RuntimeError("unknown archive status")
    if not pending:
        state.unlink(missing_ok=True)
        return
    now = int(time.time())
    if state.exists():
        oldest, since = json.loads(state.read_text())
        if first == oldest and since <= now:
            if now - since >= 1800:
                raise RuntimeError("oldest pending link has not cleared in 30 minutes")
            return
    tmp = state.with_suffix(".tmp")
    tmp.write_text(json.dumps([first, now]))
    tmp.replace(state)


if __name__ == "__main__":
    with contextlib.closing(sqlite3.connect(
        "file:/var/lib/mo-links/mo-links.sqlite?mode=ro", uri=True
    )) as db:
        check(db, Path(os.environ["STATE_DIRECTORY"]) / "pending.json")
