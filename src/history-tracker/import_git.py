"""Import historical snapshots from a local Windows-Tracking Git repository."""

import argparse
import csv
import io
import json
import re
import sqlite3
import subprocess
from contextlib import closing
from datetime import UTC, datetime
from pathlib import Path

from collectors import chromium_bookmark_records, object_id, winget_package_records
from history import SCHEMA, Records, record_scope

IMPORT_SCHEMA = """
CREATE TABLE IF NOT EXISTS imported_commits (
    commit_sha TEXT PRIMARY KEY,
    run_id INTEGER NOT NULL UNIQUE REFERENCES runs(id)
);
CREATE TABLE IF NOT EXISTS imported_items (
    source TEXT NOT NULL,
    scope TEXT NOT NULL,
    item_id TEXT NOT NULL,
    value TEXT NOT NULL,
    PRIMARY KEY (source, scope, item_id)
) WITHOUT ROWID;
"""

BROWSER_FILE = re.compile(r"(chrome|edge|firefox)_(.+)_(bookmarks|search_engines)\.(csv|json)")
CSV_INVENTORY = {
    "installed_programs.csv": ("programs", ("DisplayName", "Publisher")),
    "ps_gallery_modules.csv": ("packages", ("Name", "Repository")),
    "microsoft_store_apps.csv": ("packages", ("Name", "Publisher")),
}


def git(repo: Path, *args: str) -> bytes:
    return subprocess.check_output(["git", "-C", str(repo), *args], timeout=60)


def snapshot_tree(repo: Path, commit: str) -> dict[tuple[str, str], tuple[str, bytes]]:
    snapshots = {}
    for entry in git(repo, "ls-tree", "-rz", commit).split(b"\0"):
        if not entry:
            continue
        metadata, raw_path = entry.split(b"\t", 1)
        _, kind, blob = metadata.split()
        if kind != b"blob":
            continue
        path = raw_path.decode("utf-8", errors="surrogateescape")
        source, scope = location(path)
        if (source, scope) in snapshots:
            raise ValueError(f"Two files map to {source}/{scope} at {commit[:12]}")
        snapshots[source, scope] = path, blob
    return snapshots


def location(path: str) -> tuple[str, str]:
    browser = BROWSER_FILE.fullmatch(path)
    if browser:
        family, profile, source, _ = browser.groups()
        return source, f"git:{family}/{profile}"
    if path in CSV_INVENTORY:
        source, _ = CSV_INVENTORY[path]
        return source, f"git:{Path(path).stem}"
    if path == "winget_export.json":
        return "packages", "git:winget"
    if path == "pipx_list.txt":
        return "packages", "git:pipx"
    if path == "VoicemeeterProfile.xml":
        return "settings", "git:voicemeeter"
    return "settings", f"git:{path}"


def read_blob(process: subprocess.Popen, blob: bytes) -> bytes:
    process.stdin.write(blob + b"\n")
    process.stdin.flush()
    header = process.stdout.readline().split()
    if len(header) != 3 or header[:2] != [blob, b"blob"]:
        raise ValueError(f"Cannot read Git blob {blob.decode('ascii')}")
    size = int(header[2])
    data = process.stdout.read(size)
    if len(data) != size or process.stdout.read(1) != b"\n":
        raise ValueError("Git returned an incomplete snapshot blob")
    return data


def csv_records(text: str, fields: tuple[str, ...], ignored: tuple[str, ...] = ()) -> Records:
    records = {}
    counts = {}
    rows = list(csv.DictReader(io.StringIO(text, newline="")))
    rows.sort(key=lambda row: json.dumps(row, sort_keys=True))
    for row in rows:
        base = tuple((row.get(field) or "").casefold() for field in fields)
        number = counts.get(base, 0)
        counts[base] = number + 1
        key = object_id(*base) if number == 0 else object_id(*base, str(number))
        records[key] = {field: value for field, value in row.items() if field not in ignored}
    return records


def snapshot_records(path: str, data: bytes) -> Records:
    encoding = "utf-16" if data.startswith((b"\xff\xfe", b"\xfe\xff")) else "utf-8-sig"
    text = data.decode(encoding, errors="surrogateescape")
    browser = BROWSER_FILE.fullmatch(path)
    if browser:
        family, profile, kind, extension = browser.groups()
        if extension == "json":
            return chromium_bookmark_records(json.loads(text), profile)
        if family == "firefox" and kind == "bookmarks":
            return csv_records(text, ("guid",), ("last_modified_utc",))
        return csv_records(text, ("keyword",))
    if path in CSV_INVENTORY:
        return csv_records(text, CSV_INVENTORY[path][1])
    if path == "winget_export.json":
        return winget_package_records(json.loads(text))
    if path == "pipx_list.txt":
        return {
            parts[0]: {"PackageIdentifier": parts[0], "Version": parts[1] if len(parts) > 1 else None}
            for line in text.splitlines() if (parts := line.split(maxsplit=1))
        }
    return {"document": text.replace("\r\n", "\n")}


def import_history(repo: Path, db_path: Path, ref: str) -> int:
    top = Path(git(repo, "rev-parse", "--show-toplevel").decode("utf-8").strip())
    if not top.samefile(repo):
        raise ValueError("Pass the root of the Windows-Tracking snapshot repository.")
    tip = git(repo, "rev-parse", "--verify", "--end-of-options", f"{ref}^{{commit}}").decode("ascii").strip()
    commits = [
        tuple(line.split("\t", 1))
        for line in git(repo, "log", "--first-parent", "--reverse", "--format=%H%x09%cI", tip).decode("ascii").splitlines()
    ]

    db_path.parent.mkdir(parents=True, exist_ok=True)
    with closing(sqlite3.connect(db_path, timeout=5)) as db:
        db.execute("PRAGMA foreign_keys = ON")
        db.execute("PRAGMA journal_mode = WAL")
        db.executescript(SCHEMA + IMPORT_SCHEMA)
        db.execute("CREATE TEMP TABLE incoming (item_id TEXT PRIMARY KEY, value TEXT NOT NULL)")
        with db:
            db.execute("BEGIN IMMEDIATE")
            imported = [row[0] for row in db.execute("SELECT commit_sha FROM imported_commits ORDER BY run_id")]
            if imported != [sha for sha, _ in commits[:len(imported)]]:
                raise ValueError("Previously imported commits are not a prefix of the selected history.")
            previous = snapshot_tree(repo, imported[-1]) if imported else {}
            with subprocess.Popen(
                ["git", "-C", str(repo), "cat-file", "--batch"],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            ) as blobs:
                try:
                    for commit, date in commits[len(imported):]:
                        current = snapshot_tree(repo, commit)
                        when = datetime.fromisoformat(date).astimezone(UTC).isoformat(timespec="milliseconds")
                        run_id = db.execute(
                            "INSERT INTO runs (started_at, finished_at, status) VALUES (?, ?, 'success')",
                            (when, when),
                        ).lastrowid
                        db.execute("INSERT INTO imported_commits VALUES (?, ?)", (commit, run_id))
                        for source, scope in sorted(previous.keys() | current.keys()):
                            old = previous.get((source, scope))
                            new = current.get((source, scope))
                            if old == new:
                                continue
                            records = {}
                            if new:
                                path, blob = new
                                try:
                                    records = snapshot_records(path, read_blob(blobs, blob))
                                except (ValueError, KeyError) as error:
                                    raise ValueError(f"Could not parse {path} in {commit[:12]}: {error}") from error
                            record_scope(db, run_id, source, scope, records, baseline="imported_items")
                        previous = current
                finally:
                    blobs.stdin.close()
    return len(commits) - len(imported)


def main() -> None:
    import os

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repo", type=Path, help="Root of the local Windows-Tracking repository")
    parser.add_argument("--db", type=Path, default=Path(os.environ["LOCALAPPDATA"]) / "Windows Tracker/history.sqlite3")
    parser.add_argument("--ref", default="HEAD", help="Local commit or branch to import")
    args = parser.parse_args()
    count = import_history(args.repo.resolve(), args.db, args.ref)
    print(f"Imported {count} commits into {args.db}")


if __name__ == "__main__":
    main()
