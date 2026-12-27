import json
import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

from collectors import chromium_bookmarks, copy_browser_database
from history import record_run


class HistoryTests(unittest.TestCase):
    def setUp(self):
        directory = self.enterContext(tempfile.TemporaryDirectory())
        self.root = Path(directory)
        self.database = self.root / "history.sqlite3"

    def record(self, source, scope, result):
        return record_run(self.database, iter([(source, scope, result)]))

    def query(self, sql, values=()):
        with closing(sqlite3.connect(self.database)) as connection:
            return connection.execute(sql, values).fetchall()

    def test_versions_and_reordered_records(self):
        self.record("packages", "winget", {"a": {"name": "A", "version": 1}, "b": {"name": "B"}})
        unchanged, _ = self.record(
            "packages", "winget", {"b": {"name": "B"}, "a": {"version": 1, "name": "A"}},
        )
        self.assertEqual(self.query("SELECT kind FROM changes WHERE run_id = ?", (unchanged,)), [])
        changed, _ = self.record(
            "packages", "winget", {"a": {"name": "A", "version": 2}, "b": {"name": "B"}},
        )
        self.assertEqual(self.query("""
            SELECT kind, item_id, json_extract(before_value, '$.version'),
                   json_extract(after_value, '$.version')
            FROM changes WHERE run_id = ?
        """, (changed,)), [("updated", "a", 1, 2)])

    def test_bookmark_metadata_and_removal(self):
        file = self.root / "Bookmarks"
        folder = {"guid": "folder", "type": "folder", "children": [
            {"guid": "a", "type": "url", "url": "https://example.com", "visit_count": 0},
        ]}
        for visits in (0, 2):
            folder["children"][0]["visit_count"] = visits
            file.write_text(json.dumps({"roots": {"bookmark_bar": folder}}), encoding="utf-8")
            run_id, _ = self.record("bookmarks", "edge", chromium_bookmarks(self.root))
        self.assertEqual(self.query("SELECT kind FROM changes WHERE run_id = ?", (run_id,)), [])
        folder["children"].clear()
        file.write_text(json.dumps({"roots": {"bookmark_bar": folder}}), encoding="utf-8")
        run_id, _ = self.record("bookmarks", "edge", chromium_bookmarks(self.root))
        self.assertEqual(self.query("SELECT kind FROM changes WHERE run_id = ?", (run_id,)), [("removed",)])

    def test_failed_scope_preserves_state(self):
        self.record("programs", "machine-64", {"app": {"name": "App"}})
        with self.assertLogs(level="WARNING"):
            run_id, status = record_run(self.database, iter([
                ("programs", "machine-64", OSError("unavailable")),
                ("programs", "user", {"tool": {"name": "Tool"}}),
            ]))
        self.assertEqual(status, "partial")
        self.assertEqual(self.query("SELECT kind, item_id FROM changes WHERE run_id = ?", (run_id,)),
                         [("added", "tool")])
        self.assertEqual(self.query("SELECT item_id FROM current_items ORDER BY item_id"), [("app",), ("tool",)])

    def test_failed_transaction_preserves_state(self):
        self.record("packages", "winget", {"app": {"version": 1}})
        with self.assertRaises(TypeError):
            record_run(self.database, iter([
                ("packages", "winget", {"app": {"version": 2}}),
                ("packages", "pipx", {"invalid": object()}),
            ]))
        self.assertEqual(self.query("SELECT count(*) FROM runs"), [(1,)])
        self.assertEqual(self.query("SELECT json_extract(value, '$.version') FROM current_items"), [(1,)])

    def test_software_activity_distinguishes_inventory_from_versions(self):
        self.record("programs", "user", {
            "app": {"DisplayVersion": "1", "InstallDate": "20260101"},
        })
        self.record("programs", "user", {
            "app": {"DisplayVersion": "1", "InstallDate": "20260102"},
        })
        self.record("programs", "user", {
            "app": {"DisplayVersion": "2", "InstallDate": "20260103"},
        })
        self.record("programs", "user", {})
        self.record("programs", "machine-64", {})
        self.record("programs", "machine-64", {"app": {"DisplayVersion": "2"}})
        self.assertEqual(self.query("""
            SELECT event, version_before, version_after FROM activity ORDER BY run_id
        """), [
            ("baseline", None, "1"),
            ("metadata_changed", "1", "1"),
            ("version_changed", "1", "2"),
            ("observed_removed", "2", None),
            ("observed_added", None, "2"),
        ])

    def test_bookmark_activity_separates_edits_from_position_changes(self):
        bookmark = {"name": "Example", "parent": "toolbar", "position": 1, "date_added": "1"}
        for update in ({}, {"position": 2}, {"date_added": "2"}, {"parent": "folder"}, {"name": "Renamed"}):
            bookmark.update(update)
            self.record("bookmarks", "edge", {"bookmark": bookmark})
        self.assertEqual(self.query("SELECT event FROM activity ORDER BY run_id"), [
            ("baseline",), ("position_changed",), ("metadata_changed",), ("moved",), ("edited",),
        ])

    def test_browser_file_copy_includes_committed_wal(self):
        browser_db = self.root / "Web Data"
        with closing(sqlite3.connect(browser_db)) as browser:
            browser.execute("PRAGMA journal_mode = WAL")
            browser.execute("CREATE TABLE keywords (keyword TEXT)")
            browser.execute("INSERT INTO keywords VALUES ('example')")
            browser.commit()
            self.assertEqual(copy_browser_database(browser_db, "SELECT keyword FROM keywords"),
                             [{"keyword": "example"}])


if __name__ == "__main__":
    unittest.main()
