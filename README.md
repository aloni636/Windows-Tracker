# Windows Tracker

Windows Tracker snapshots browser bookmarks, installed software, and selected user settings into a separate Git repository.

## Deploy or update

1. Copy `config.example.psd1` to `config.psd1` if you do not have one. Point `TrackingRepo` to your existing snapshot repository. Relative paths resolve from this checkout.
2. From an elevated Windows PowerShell window under your own account, run `.\deploy.ps1`. Git, SQLite, and WinGet must already be on PATH. The Voicemeeter module is optional.

Deployment copies scripts to `%ProgramFiles%\Windows Tracker`, registers the tasks for your account, and starts a tracking run. Use the same command after pulling changes. The old `Deployment` config key is no longer used. `setup.ps1` handles optional PowerShell profile linking and Voicemeeter setup.

## Schedule and logs

| Task | Schedule while signed in | Log |
| --- | --- | --- |
| `Windows-Tracking` | At sign-in and every four hours from midnight | `%LOCALAPPDATA%\Windows Tracker\track.log` |
| `Windows-Tracking-WinGet-user` | Daily at `WinGetTime` (noon by default) | `%LOCALAPPDATA%\Windows Tracker\winget-user.log` |
| `Windows-Tracking-WinGet-machine` | Daily one hour later, with elevation | `%ProgramFiles%\Windows Tracker\winget-machine.log` |

The WinGet tasks run silent bulk upgrades for their respective scopes. The machine task uses Task Scheduler elevation so it can run unattended. Each WinGet log contains the latest run. The scheduled tracker commits locally. Set `PushSnapshots = $true` in `config.psd1` and redeploy to enable pushes to your configured `origin/main`.

Inspect results or start another tracking run from an elevated Windows PowerShell session.

```powershell
Get-ScheduledTask -TaskName 'Windows-Tracking*' | Get-ScheduledTaskInfo
Start-ScheduledTask -TaskName 'Windows-Tracking'
```

To try the tracker without changing the snapshot repository or pushing anything, run `.\track.ps1 -DisableGit -RepoDir .\TestRepo`.
