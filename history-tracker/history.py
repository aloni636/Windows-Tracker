"""Store and compare snapshots in local SQLite history."""

import json
import logging
import sqlite3
import subprocess
from collections.abc import Iterator
from contextlib import closing
from datetime import UTC, datetime
from pathlib import Path
from typing import Any, Literal

type Records = dict[str, Any]
type Collection = tuple[str, str, Records | Exception]


SCHEMA = """
CREATE TABLE IF NOT EXISTS runs (
    id INTEGER PRIMARY KEY,
    started_at TEXT NOT NULL,
    finished_at TEXT,
    status TEXT CHECK (status IN ('success', 'partial', 'failed'))
);
CREATE TABLE IF NOT EXISTS collector_results (
    run_id INTEGER NOT NULL REFERENCES runs(id),
    source TEXT NOT NULL,
    scope TEXT NOT NULL,
    item_count INTEGER,
    error TEXT,
    PRIMARY KEY (run_id, source, scope)
);
CREATE TABLE IF NOT EXISTS current_items (
    source TEXT NOT NULL,
    scope TEXT NOT NULL,
    item_id TEXT NOT NULL,
    value TEXT NOT NULL,
    PRIMARY KEY (source, scope, item_id)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS changes (
    run_id INTEGER NOT NULL REFERENCES runs(id),
    source TEXT NOT NULL,
    scope TEXT NOT NULL,
    item_id TEXT NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('added', 'updated', 'removed')),
    before_value TEXT,
    after_value TEXT,
    PRIMARY KEY (run_id, source, scope, item_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS item_history ON changes (source, scope, item_id, run_id);
"""


def timestamp() -> str:
    return datetime.now(UTC).isoformat(timespec="milliseconds")


def record_scope(
    db: sqlite3.Connection, run_id: int, source: str, scope: str, records: Records,
    *, baseline: Literal["current_items", "imported_items"] = "current_items",
) -> None:
    db.execute("DELETE FROM incoming")
    db.executemany(
        "INSERT INTO incoming VALUES (?, ?)",
        ((key, json.dumps(value, sort_keys=True, separators=(",", ":")))
         for key, value in records.items()),
    )
    db.execute(f"""
        INSERT INTO changes
        SELECT :run_id, :source, :scope, incoming.item_id,
               CASE WHEN old.item_id IS NULL THEN 'added' ELSE 'updated' END,
               old.value, incoming.value
        FROM incoming
        LEFT JOIN {baseline} AS old
            ON old.source = :source AND old.scope = :scope AND old.item_id = incoming.item_id
        WHERE old.item_id IS NULL OR old.value <> incoming.value
        UNION ALL
        SELECT :run_id, :source, :scope, old.item_id, 'removed', old.value, NULL
        FROM {baseline} AS old
        WHERE old.source = :source AND old.scope = :scope
          AND NOT EXISTS (SELECT 1 FROM incoming WHERE incoming.item_id = old.item_id)
    """, {"run_id": run_id, "source": source, "scope": scope})
    db.execute(f"""
        DELETE FROM {baseline}
        WHERE source = ? AND scope = ?
          AND NOT EXISTS (SELECT 1 FROM incoming WHERE incoming.item_id = {baseline}.item_id)
    """, (source, scope))
    db.execute(f"""
        INSERT INTO {baseline}
        SELECT ?, ?, item_id, value FROM incoming WHERE true
        ON CONFLICT (source, scope, item_id) DO UPDATE SET value = excluded.value
        WHERE {baseline}.value <> excluded.value
    """, (source, scope))


def error_summary(error: Exception) -> str:
    if isinstance(error, subprocess.CalledProcessError):
        lines = [line.strip() for line in error.stderr.splitlines() if line.strip()]
        detail = f": {lines[0]}" if lines else ""
        return f"{Path(error.cmd[0]).name} returned {error.returncode}{detail}"[:500]
    if isinstance(error, subprocess.TimeoutExpired):
        return f"{Path(error.cmd[0]).name} timed out after {error.timeout} seconds"
    return f"{type(error).__name__}: {error}"[:500]


def record_run(db_path: Path, observations: Iterator[Collection]) -> tuple[int, str]:
    db_path.parent.mkdir(parents=True, exist_ok=True)
    with closing(sqlite3.connect(db_path, timeout=5)) as db:
        db.execute("PRAGMA foreign_keys = ON")
        db.execute("PRAGMA journal_mode = WAL")
        db.executescript(SCHEMA)
        db.execute("CREATE TEMP TABLE incoming (item_id TEXT PRIMARY KEY, value TEXT NOT NULL)")
        with db:
            # Serialize collection as well as writes so older scans cannot overwrite newer ones.
            db.execute("BEGIN IMMEDIATE")
            run_id = db.execute("INSERT INTO runs (started_at) VALUES (?)", (timestamp(),)).lastrowid
            successes = 0
            failures = 0
            for source, scope, result in observations:
                if isinstance(result, Exception):
                    message = error_summary(result)
                    logging.warning("%s/%s: %s", source, scope, message)
                    db.execute("INSERT INTO collector_results VALUES (?, ?, ?, NULL, ?)",
                               (run_id, source, scope, message))
                    if (source, scope) != ("settings", "voicemeeter"):
                        failures += 1
                    continue
                record_scope(db, run_id, source, scope, result)
                db.execute("INSERT INTO collector_results VALUES (?, ?, ?, ?, NULL)",
                           (run_id, source, scope, len(result)))
                successes += 1
            status = "failed" if not successes else "partial" if failures else "success"
            db.execute("UPDATE runs SET finished_at = ?, status = ? WHERE id = ?",
                       (timestamp(), status, run_id))
    return run_id, status
