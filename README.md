# Windows Automations

Schedules Windows inventory tracking, WinGet and Microsoft Store updates, and Downloads deduplication.

## Layout

- `src/` contains the code the scheduled tasks run, including the Python project in `src/history-tracker/`.
- `scripts/` contains setup and deployment tooling. Add per-task deployers under `scripts/deploy/` and register new targets in `scripts/deploy.ps1`.
- `config.example.json` is the template for your local `config.json` at the repo root.

## Deploy

From the repo root, open Windows PowerShell as administrator under your own account. Optionally copy `config.example.json` to `config.json` to customize the schedules. Run the command for the target you want to install or refresh.

```powershell
.\scripts\deploy.ps1 -Automation Tracker
.\scripts\deploy.ps1 -Automation WinGet
.\scripts\deploy.ps1 -Automation Downloads
```

Tracker requires `uv` and Python 3.12 or later. WinGet uses App Installer, and its user pass also uses the Microsoft Store CLI.

## Dev loop

1. Edit the automation in `src/` and its deployer in `scripts/deploy/` if needed.
2. For tracker changes, run the tests and try a local snapshot against a test database.

   ```powershell
   uv run --project src/history-tracker python -m unittest discover -s src/history-tracker
   uv run --project src/history-tracker python src/history-tracker/tracker.py --db "$env:TEMP\tracker-test.sqlite3" --no-toast
   ```

3. Redeploy the target to refresh its installed copy. Check the task in Task Scheduler. For Tracker, add `-RunNow` to deploy and run it immediately.
