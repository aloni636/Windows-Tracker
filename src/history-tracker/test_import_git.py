import json
import sqlite3
import subprocess
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

from import_git import import_history


class ImportTests(unittest.TestCase):
    def test_import_is_idempotent_and_keeps_live_inventory_separate(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        repo = root / "snapshots"
        repo.mkdir()
        database = root / "history.sqlite3"

        def git(*args):
            subprocess.run(
                ["git", "-C", str(repo), "-c", "user.name=Fixture",
                 "-c", "user.email=fixture@example.invalid", *args],
                check=True, capture_output=True,
            )

        def commit(message, version, date):
            packages = [] if version is None else [{"PackageIdentifier": "Example.App", "Version": version}]
            (repo / "winget_export.json").write_text(json.dumps({
                "CreationDate": date,
                "Sources": [{"SourceDetails": {"Identifier": "winget"}, "Packages": packages}],
            }), encoding="utf-8")
            git("add", "winget_export.json")
            git("commit", "-m", message)

        git("init", "-b", "main")
        commit("Initial", "1", "2026-01-01")
        commit("Metadata only", "1", "2026-01-02")
        self.assertEqual(import_history(repo, database, "HEAD"), 2)
        self.assertEqual(import_history(repo, database, "HEAD"), 0)
        commit("Upgrade", "2", "2026-01-03")
        commit("Remove", None, "2026-01-04")
        self.assertEqual(import_history(repo, database, "HEAD"), 2)
        with closing(sqlite3.connect(database)) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM imported_commits").fetchone(), (4,))
            self.assertEqual(db.execute("SELECT count(*) FROM current_items").fetchone(), (0,))
            self.assertEqual(db.execute("""
                SELECT kind, json_extract(before_value, '$.Version'), json_extract(after_value, '$.Version')
                FROM changes ORDER BY run_id
            """).fetchall(), [("added", None, "1"), ("updated", "1", "2"), ("removed", "2", None)])


if __name__ == "__main__":
    unittest.main()
