# Windows Automations

A hub for recurring Windows automation. The history tracker, WinGet updater, and Downloads cleanup have separate deployments and schedules.

## Deploy

Open Windows PowerShell as administrator under your own account. Optionally copy `config.example.json` to `config.json` and edit the schedule or enabled settings for each automation. An existing `config.psd1` is used when `config.json` is absent.

```powershell
.\deploy.ps1 -Automation Tracker -RunNow
.\deploy.ps1 -Automation WinGet
.\deploy.ps1 -Automation Downloads
```

Deploy one target when its code or schedule changes. The scripts are installed under `%ProgramFiles%\Windows Automations`, so the tasks can run after you move the checkout. The tracker requires `uv` and an installed Python 3.12 or later. Install a compatible runtime with `uv python install 3.12` if needed. The WinGet task requires App Installer.

| Task | Default schedule while signed in | Log |
| --- | --- | --- |
| `Windows-Tracking` | At sign-in and every four hours from midnight | `%LOCALAPPDATA%\Windows Tracker\track.log` |
| `Windows-Tracking-WinGet-machine` | Daily at noon, machine scope with elevation | `%ProgramFiles%\Windows Automations\WinGet\winget-machine.log` |
| `Windows-Tracking-WinGet-user` | After the machine task finishes, user scope with standard privileges | `%LOCALAPPDATA%\Windows Tracker\winget-user.log` |

`Windows-Tracking-Downloads` runs daily at 6 p.m. while you are signed in. It checks the top level of your Downloads folder for copies with names such as `report (1).pdf` and matching SHA-256 hashes. It prefers the name without the numbered suffix and sends redundant copies to the Recycle Bin without prompting. Set `Downloads.StartTime` to change the time or `Downloads.Enabled` to `false` to disable the task, then redeploy. Run `.\scripts\clean-downloads.ps1` for an interactive review.

The WinGet tasks keep per-user installations in the standard user context and use elevation for machine-wide installations. Both request silent bulk upgrades. Packages that WinGet lists as requiring explicit targeting need a separate upgrade command, such as `winget upgrade --id Discord.Discord --exact`. Packages whose installed version is unknown are left out of the scheduled bulk upgrades. Each WinGet log contains the latest run.

`WinGet.StartTime` sets the start of the sequence. Existing `UserTime` settings still work as a fallback. When both passes are enabled, the Task Scheduler operational log lets completion of the machine task trigger the user task. A single enabled pass runs at `StartTime`, with `MachineTime` available as an override for a standalone machine pass.

The tracker runs in the background and writes results, including failures, to its log. Set `"ShowToast": true` inside `Tracker` in `config.json` and redeploy the tracker if you want a Windows toast after every run. For a one-off notification from a manual run, pass `--toast`.

For one snapshot per day at midnight, set `"IntervalHours": 24` and `"AtLogon": false` inside `Tracker` in `config.json`, then redeploy the tracker.

To track more settings files, add their paths to `Tracker.TrackedFiles` in `config.json` and redeploy with `.\deploy.ps1 -Automation Tracker`. Use paths relative to your home folder, absolute paths, or environment variables. The example lists the standard PowerShell 7 profile at `Documents/PowerShell/profile.ps1`. If your Documents folder is redirected, use the path returned by `$PROFILE.CurrentUserAllHosts` in PowerShell 7. Windows Terminal settings and the Windows PowerShell 5.1 profile are also discovered automatically. If the 5.1 profile is a symlink to the same file, the tracker keeps the existing history under the 5.1 path.

```powershell
Get-ScheduledTask -TaskName 'Windows-Tracking*' | Get-ScheduledTaskInfo
Start-ScheduledTask -TaskName 'Windows-Tracking'
```

To add another recurring automation, put standalone runtime scripts in `scripts/` or give the project its own directory. Put its deployment script in `deploy/`, then add a target to the root `deploy.ps1` entry point.

## History tracker

The Python project in `history-tracker/` records bookmark, search engine, software inventory, and settings changes in `%LOCALAPPDATA%\Windows Tracker\history.sqlite3`. It compares structured records by stable source-specific IDs. Failed collectors retain the last successfully collected state. View per-run errors in `collector_results`.

Use the `activity` view for software and bookmark history. It labels first observations as baselines, separates known software version changes from metadata changes, and distinguishes bookmark edits and moves from position changes. An observed addition or removal records what an inventory source reported. It does not establish exactly when a user installed, uninstalled, added, or deleted something. Different inventories can report the same app. The `changes` table contains the full before-and-after data.

Run a collection against a separate database or run the regression tests from the repository root.

```powershell
uv run --project history-tracker python history-tracker/tracker.py --db "$env:TEMP\tracker-test.sqlite3" --no-toast
uv run --project history-tracker python -m unittest discover -s history-tracker
```

### Backfill the local Git snapshots

```powershell
uv run --project history-tracker python history-tracker/import_git.py ..\Windows-Tracking
```

The importer replays committed snapshots along the selected branch’s first-parent history and records each commit SHA in `imported_commits`. The default ref is `HEAD`. You can pass `--ref` to select another local ref or `--db` to test with a separate database. Rerunning the same import skips already imported commits. It reads committed files and leaves the Git repository untouched.

Imported records use `git:` scopes in `changes`. Some older exports omit package versions or use browser display names in place of stable profile identifiers. The importer keeps those records queryable without guessing how to match them to live identities. `current_items` contains the live inventory.

### Example queries

```sql
-- Current WinGet inventory.
SELECT json_extract(value, '$.PackageIdentifier') AS package,
       json_extract(value, '$.Version') AS version
FROM current_items WHERE source = 'packages' AND scope = 'winget'
ORDER BY package;

-- Imported and live version history for one WinGet package.
SELECT r.started_at, c.scope,
       json_extract(c.before_value, '$.Version') AS old_version,
       json_extract(c.after_value, '$.Version') AS new_version
FROM changes AS c JOIN runs AS r ON r.id = c.run_id
WHERE c.source = 'packages' AND c.scope IN ('winget', 'git:winget')
  AND lower(coalesce(json_extract(c.after_value, '$.PackageIdentifier'),
                     json_extract(c.before_value, '$.PackageIdentifier'))) = lower('Microsoft.PowerToys')
  AND old_version IS NOT new_version
ORDER BY r.started_at;

-- Recent software and bookmark activity, excluding baselines and metadata noise.
SELECT observed_at, source, scope, item_id, event, version_before, version_after
FROM activity
WHERE event NOT IN ('baseline', 'metadata_changed', 'position_changed')
ORDER BY observed_at DESC LIMIT 25;
```
