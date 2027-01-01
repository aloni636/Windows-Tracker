param(
    [Parameter(Mandatory)][pscustomobject] $Config,
    [Parameter(Mandatory)][string] $Deployment,
    [Parameter(Mandatory)][Security.Principal.WindowsIdentity] $Identity,
    [switch] $RunNow
)

$sourceRoot = Join-Path $PSScriptRoot '..\..\src'
$enabled = $config.Tracker.Enabled -ne $false
$interval = if ($null -ne $config.Tracker.IntervalHours) { [int]$config.Tracker.IntervalHours } else { 4 }
if ($interval -lt 1 -or $interval -gt 24) {
    throw 'Tracker.IntervalHours must be between 1 and 24.'
}
if ($RunNow -and -not $enabled) {
    throw 'Set Tracker.Enabled before deploying with -RunNow.'
}

$trackedFiles = $null
if ($config.Tracker -and $config.Tracker.PSObject.Properties['TrackedFiles']) {
    $trackedFiles = $config.Tracker.TrackedFiles
    if ($trackedFiles -isnot [array]) {
        throw 'Tracker.TrackedFiles must be an array of paths.'
    }
    foreach ($path in $trackedFiles) {
        if ($path -isnot [string] -or [string]::IsNullOrWhiteSpace($path)) {
            throw 'Each Tracker.TrackedFiles entry must be a nonempty string.'
        }
    }
}

$uv = Get-Command uv.exe -CommandType Application
$python = & $uv.Source python find --no-project --no-python-downloads '>=3.12'
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $python -PathType Leaf)) {
    throw 'An installed Python 3.12 or later must be available through uv. Install it with uv python install 3.12.'
}
& $python -c 'import sqlite3; assert sqlite3.sqlite_version_info >= (3, 38)'
if ($LASTEXITCODE -ne 0) { throw 'The selected Python runtime requires SQLite 3.38 or later.' }

New-Item -ItemType Directory -Path $deployment -Force | Out-Null
$trackerSource = Join-Path $sourceRoot 'history-tracker'
foreach ($file in 'collectors.py', 'history.py', 'tracker.py') {
    Copy-Item -LiteralPath (Join-Path $trackerSource $file) -Destination $deployment -Force
}
$trackerPath = Join-Path $deployment 'tracker.py'
$settingsPath = Join-Path $deployment 'tracked-files.json'
$settingsJson = ConvertTo-Json -InputObject @{ TrackedFiles = $trackedFiles }
Set-Content -LiteralPath $settingsPath -Value $settingsJson -Encoding UTF8
$launcher = Join-Path $deployment 'launch_hidden.vbs'
$toastArgument = if ($config.Tracker.ShowToast -eq $true) { ' --toast' } else { '' }
@"
Set shell = CreateObject("WScript.Shell")
WScript.Quit shell.Run("""$python"" -B ""$trackerPath""$toastArgument", 0, True)
"@ | Set-Content -LiteralPath $launcher -Encoding Unicode

$action = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\wscript.exe') -Argument ('//B "{0}"' -f $launcher) -WorkingDirectory $deployment
if ($interval -eq 24) {
    $periodic = New-ScheduledTaskTrigger -Daily -At ([datetime]::Today.AddDays(1))
}
else {
    $periodic = New-ScheduledTaskTrigger -Daily -At ([datetime]::Today)
    $periodic.Repetition = (New-ScheduledTaskTrigger -Once -At ([datetime]::Today) -RepetitionInterval (New-TimeSpan -Hours $interval) -RepetitionDuration (New-TimeSpan -Days 1)).Repetition
}
$triggers = @($periodic)
if ($config.Tracker.AtLogon -ne $false) {
    $triggers += New-ScheduledTaskTrigger -AtLogOn -User $identity.Name
}
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 15) -Disable:(-not $enabled)
$standardUser = New-ScheduledTaskPrincipal -UserId $identity.User.Value -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName 'Windows-Tracking' -Action $action -Trigger $triggers -Principal $standardUser -Settings $settings -Force | Out-Null
if ($RunNow) { Start-ScheduledTask -TaskName 'Windows-Tracking' }
