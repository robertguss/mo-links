import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from deploy import check_archives


class ArchiveChecks(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.state = Path(folder.name) / "pending.json"
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.db.executescript("""
            CREATE TABLE links(id INTEGER PRIMARY KEY, status TEXT, archive_until INTEGER, trashed_at TEXT);
            INSERT INTO links VALUES (1, 'ok', NULL, NULL), (2, 'broken', NULL, NULL),
                (3, 'pending', 1, NULL), (4, 'ok', NULL, 'trashed');
        """)

    @patch.object(check_archives, "status", return_value=(1, 1))
    def test_stalled_work_and_progress(self, status):
        with patch.object(check_archives.time, "time", side_effect=[100, 1899, 1900, 1901]):
            check_archives.check(self.db, self.state)
            check_archives.check(self.db, self.state)
            with self.assertRaisesRegex(RuntimeError, "30 minutes"):
                check_archives.check(self.db, self.state)
            self.db.execute("UPDATE links SET id = 5 WHERE id = 3")
            check_archives.check(self.db, self.state)
        self.db.execute("UPDATE links SET status = 'ok' WHERE id = 5")
        status.return_value = (2, 1)
        check_archives.check(self.db, self.state)
        self.assertFalse(self.state.exists())

    @patch.object(check_archives.time, "sleep")
    @patch.object(check_archives, "status", side_effect=[(0, 1), (1, 1)])
    def test_transient_and_persistent_mismatch(self, status, sleep):
        check_archives.check(self.db, self.state)
        sleep.assert_called_once()
        status.side_effect = None
        status.return_value = (2, 1)
        with self.assertRaisesRegex(RuntimeError, "no matching"):
            check_archives.check(self.db, self.state)
