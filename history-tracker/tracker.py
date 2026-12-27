"""Collect Windows inventory and settings as comparable objects."""

import json
import os
import shutil
import sqlite3
import subprocess
import tempfile
import time
import winreg
from collections.abc import Iterator
from pathlib import Path
from typing import Any

type Records = dict[str, Any]
type Collection = tuple[str, str, Records | Exception]


def object_id(*parts: str) -> str:
    return json.dumps(parts, ensure_ascii=False, separators=(",", ":"))


def command(arguments: list[str], timeout: int = 60) -> str:
    result = subprocess.run(
        arguments, capture_output=True, check=True, timeout=timeout,
        encoding="utf-8", errors="replace", creationflags=subprocess.CREATE_NO_WINDOW,
    )
    return result.stdout


def powershell(script: str, timeout: int = 60) -> str:
    executable = Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe"
    return command([
        str(executable), "-NoProfile", "-NonInteractive", "-Command",
        "$ErrorActionPreference = 'Stop'; "
        "[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); " + script,
    ], timeout)


def sqlite_rows(path: Path, query: str) -> list[dict]:
    deadline = time.monotonic() + 20

    def check_deadline(status: int, remaining: int, total: int) -> None:
        if time.monotonic() >= deadline:
            raise TimeoutError(f"Could not copy browser database {path.name}")

    # Read through SQLite so the snapshot includes committed WAL data.
    from contextlib import closing

    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=2)) as source:
        with closing(sqlite3.connect(":memory:")) as copy:
            source.backup(copy, pages=128, progress=check_deadline)
            copy.row_factory = sqlite3.Row
            return [dict(row) for row in copy.execute(query)]


def firefox_bookmarks(root: Path) -> Records:
    records = {}
    for database in sorted(root.glob("*/places.sqlite")):
        rows = sqlite_rows(database, """
            SELECT b.guid, parent.guid AS parent, b.type, b.position, b.title,
                   p.url, b.dateAdded AS date_added, k.keyword
            FROM moz_bookmarks b
            LEFT JOIN moz_bookmarks parent ON parent.id = b.parent
            LEFT JOIN moz_places p ON p.id = b.fk
            LEFT JOIN moz_keywords k ON k.place_id = p.id
            WHERE b.type IN (1, 2)
        """)
        for row in rows:
            # A URL can have more than one associated keyword.
            key = object_id(database.parent.name, row["guid"])
            keyword = row.pop("keyword")
            if key not in records:
                records[key] = dict(row, profile=database.parent.name, keywords=[])
            if keyword is not None:
                records[key]["keywords"].append(keyword)
    for row in records.values():
        row["keywords"].sort()
    return records


def chromium_bookmarks(profile: Path) -> Records:
    path = profile / "Bookmarks"
    if not path.is_file():
        return {}

    records = {}

    def visit(node: dict, parent: str | None, position: int) -> None:
        identifier = node.get("guid") or node["id"]
        key = object_id(profile.name, identifier)
        if key in records:
            raise ValueError(f"Duplicate bookmark ID in {profile.name}")
        fields = ("name", "type", "url", "date_added")
        records[key] = {
            **{field: node[field] for field in fields if field in node},
            "profile": profile.name, "id": identifier, "parent": parent, "position": position,
        }
        for index, child in enumerate(node.get("children", [])):
            visit(child, identifier, index)

    roots = json.loads(path.read_text(encoding="utf-8-sig"))["roots"]
    for index, (_, node) in enumerate(sorted(roots.items())):
        visit(node, None, index)
    return records


def chromium_search_engines(profile: Path) -> Records:
    path = profile / "Web Data"
    if not path.is_file():
        return {}
    rows = sqlite_rows(path, """
        SELECT id, short_name, keyword, url, is_active, date_created FROM keywords
    """)
    return {object_id(profile.name, str(row["id"])): dict(row, profile=profile.name) for row in rows}


def chromium_profiles(root: Path, collect) -> Records:
    records = {}
    if root.is_dir():
        for profile in sorted(root.iterdir()):
            if profile.is_dir() and (profile.name == "Default" or profile.name.startswith("Profile ")):
                records.update(collect(profile))
    return records


def registry_programs(hive: int, view: int) -> Records:
    records = {}
    try:
        uninstall = winreg.OpenKey(
            hive, r"Software\Microsoft\Windows\CurrentVersion\Uninstall", 0, winreg.KEY_READ | view,
        )
    except FileNotFoundError:
        return records
    with uninstall:
        for index in range(winreg.QueryInfoKey(uninstall)[0]):
            name = winreg.EnumKey(uninstall, index)
            with winreg.OpenKey(uninstall, name) as entry:
                fields = {}
                for field in ("DisplayName", "DisplayVersion", "Publisher", "InstallDate"):
                    try:
                        fields[field] = winreg.QueryValueEx(entry, field)[0]
                    except FileNotFoundError:
                        continue
                if fields.get("DisplayName"):
                    records[name.casefold()] = fields
    return records


def winget_packages() -> Records:
    with tempfile.TemporaryDirectory() as temp:
        output = Path(temp) / "winget.json"
        command([
            "winget.exe", "export", "--output", str(output), "--include-versions",
            "--accept-source-agreements", "--disable-interactivity",
        ], timeout=180)
        document = json.loads(output.read_text(encoding="utf-8-sig"))

    records = {}
    for source in document["Sources"]:
        details = source["SourceDetails"]
        source_id = details["Identifier"]
        for package in source["Packages"]:
            name = package["PackageIdentifier"]
            records[object_id(source_id, name.casefold())] = dict(package, source=source_id)
    return records


def pipx_packages() -> Records:
    if shutil.which("pipx.exe") is None:
        return {}
    document = json.loads(command(["pipx.exe", "list", "--json"]))
    return {name: item["metadata"] for name, item in document["venvs"].items()}


def powershell_inventory(query: str, fields: tuple[str, ...]) -> Records:
    properties = ",".join(fields)
    rows = json.loads(powershell(
        f"$items = @({query} | Select-Object {properties}); ConvertTo-Json -InputObject $items -Compress"
    ))
    return {object_id(*(str(row[field]).casefold() for field in fields[:2])): row for row in rows}


def user_settings(home: Path, local: Path) -> Records:
    paths = [
        home / ".gitconfig", home / ".gource-config", home / ".wslconfig",
        *sorted((local / "Packages").glob("Microsoft.WindowsTerminal_*/LocalState/settings.json")),
    ]
    profile = powershell("$PROFILE.CurrentUserAllHosts")
    if profile.strip():
        paths.append(Path(profile.strip()))
    records = {}
    for path in paths:
        try:
            content = path.read_bytes()
        except FileNotFoundError:
            continue
        encoding = "utf-16" if content.startswith((b"\xff\xfe", b"\xfe\xff")) else "utf-8-sig"
        text = content.decode(encoding, errors="surrogateescape")
        records[str(path.relative_to(home)) if path.is_relative_to(home) else str(path)] = text
    return records


def voicemeeter_profile() -> Records:
    with tempfile.TemporaryDirectory() as temp:
        path = Path(temp) / "profile.xml"
        quoted_path = str(path).replace("'", "''")
        powershell(
            "Import-Module Voicemeeter; $vm = Get-RemotePotato; "
            f"try {{ $vm.command.Save('{quoted_path}') }} finally {{ $vm.Logout() }}"
        )
        return {"profile": path.read_text(encoding="utf-8-sig")}


def collect() -> Iterator[Collection]:
    home = Path.home()
    local = Path(os.environ["LOCALAPPDATA"])
    roaming = Path(os.environ["APPDATA"])
    collectors = [
        ("bookmarks", "firefox", lambda: firefox_bookmarks(roaming / "Mozilla/Firefox/Profiles")),
        ("programs", "machine-64", lambda: registry_programs(winreg.HKEY_LOCAL_MACHINE, winreg.KEY_WOW64_64KEY)),
        ("programs", "machine-32", lambda: registry_programs(winreg.HKEY_LOCAL_MACHINE, winreg.KEY_WOW64_32KEY)),
        ("programs", "user", lambda: registry_programs(winreg.HKEY_CURRENT_USER, 0)),
        ("packages", "winget", winget_packages),
        ("packages", "pipx", pipx_packages),
        ("packages", "powershell", lambda: powershell_inventory(
            "Get-InstalledModule", ("Name", "Repository", "Version"),
        )),
        ("packages", "store", lambda: powershell_inventory(
            "Get-AppxPackage", ("PackageFamilyName", "Architecture", "Name", "Version", "Publisher",
                               "IsDevelopmentMode", "NonRemovable"),
        )),
        ("settings", "home", lambda: user_settings(home, local)),
        ("settings", "voicemeeter", voicemeeter_profile),
    ]
    for browser, root in (
        ("chrome", local / "Google/Chrome/User Data"),
        ("edge", local / "Microsoft/Edge/User Data"),
    ):
        collectors.extend([
            ("bookmarks", browser, lambda root=root: chromium_profiles(root, chromium_bookmarks)),
            ("search_engines", browser, lambda root=root: chromium_profiles(root, chromium_search_engines)),
        ])
    for source, scope, read in collectors:
        try:
            records = read()
        except Exception as error:
            yield source, scope, error
        else:
            yield source, scope, records
