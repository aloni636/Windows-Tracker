# Run in an elevated Windows PowerShell session as the account to track.
$ErrorActionPreference = 'Stop'

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Open Windows PowerShell as administrator under your own account and rerun deploy.ps1.'
}

$configPath = Join-Path $PSScriptRoot 'config.psd1'
$config = Import-PowerShellDataFile -LiteralPath $configPath
if (-not $config.TrackingRepo) {
    throw "Set TrackingRepo in $configPath."
}
if ([IO.Path]::IsPathRooted($config.TrackingRepo)) {
    $trackingRepo = [IO.Path]::GetFullPath($config.TrackingRepo)
}
else {
    $trackingRepo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot $config.TrackingRepo))
}

$deployment = Join-Path $env:ProgramFiles 'Windows Tracker'
$wingetTime = if ($config.WinGetTime) { [TimeSpan]::Parse($config.WinGetTime) } else { [TimeSpan]::FromHours(12) }
if ($wingetTime -lt [TimeSpan]::Zero -or $wingetTime -ge [TimeSpan]::FromHours(23)) {
    throw 'Set WinGetTime between 00:00 and 22:59 so both daily runs fit on the same day.'
}

foreach ($dependency in 'git.exe', 'sqlite3.exe', 'winget.exe') {
    if (-not (Get-Command $dependency -ErrorAction SilentlyContinue)) {
        throw "Install $dependency and make it available on PATH before deploying."
    }
}

New-Item -ItemType Directory -Path $trackingRepo -Force | Out-Null
if (-not (Test-Path -LiteralPath (Join-Path $trackingRepo '.git'))) {
    git init -b main -- "$trackingRepo"
    if ($LASTEXITCODE -ne 0) { throw 'Could not initialize the snapshot repository.' }
}

New-Item -ItemType Directory -Path $deployment -Force | Out-Null
foreach ($file in 'track.ps1', 'Tracker') {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination $deployment -Recurse -Force
}

$windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$taskAccount = $identity.User.Value
$trackerSettings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 15)
$updateSettings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 3)

$trackerPath = Join-Path $deployment 'track.ps1'
$launcher = Join-Path $deployment 'launch_hidden.vbs'
$pushOption = if ($config.PushSnapshots -eq $true) { '' } else { ' -NoPush' }
@"
Set shell = CreateObject("WScript.Shell")
WScript.Quit shell.Run("""$windowsPowerShell"" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File ""$trackerPath"" -RepoDir ""$trackingRepo""$pushOption", 0, True)
"@ | Set-Content -LiteralPath $launcher -Encoding Unicode

$trackerAction = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\wscript.exe') -Argument ('"{0}"' -f $launcher) -WorkingDirectory $deployment
$periodic = New-ScheduledTaskTrigger -Daily -At ([datetime]::Today)
$repetition = (New-ScheduledTaskTrigger -Once -At ([datetime]::Today) -RepetitionInterval (New-TimeSpan -Hours 4) -RepetitionDuration (New-TimeSpan -Days 1)).Repetition
$periodic.Repetition = $repetition
$logon = New-ScheduledTaskTrigger -AtLogOn -User $identity.Name
$standardUser = New-ScheduledTaskPrincipal -UserId $taskAccount -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName 'Windows-Tracking' -Action $trackerAction -Trigger @($periodic, $logon) -Principal $standardUser -Settings $trackerSettings -Force | Out-Null

$upgradePath = Join-Path $deployment 'upgrade.ps1'
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'scripts\winget-upgrade.ps1') -Destination $upgradePath -Force
foreach ($scope in 'user', 'machine') {
    $runLevel = 'Limited'
    $runTime = [datetime]::Today.Add($wingetTime)
    if ($scope -eq 'machine') {
        $runLevel = 'Highest'
        $runTime = $runTime.AddHours(1)
    }
    $arguments = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Scope {1}' -f $upgradePath, $scope
    $action = New-ScheduledTaskAction -Execute $windowsPowerShell -Argument $arguments -WorkingDirectory $deployment
    $trigger = New-ScheduledTaskTrigger -Daily -At $runTime
    $taskPrincipal = New-ScheduledTaskPrincipal -UserId $taskAccount -LogonType Interactive -RunLevel $runLevel
    Register-ScheduledTask -TaskName "Windows-Tracking-WinGet-$scope" -Action $action -Trigger $trigger -Principal $taskPrincipal -Settings $updateSettings -Force | Out-Null
}

Start-ScheduledTask -TaskName 'Windows-Tracking'
Write-Host "Deployed to $deployment and started the tracker. See README.md for logs and task commands."
