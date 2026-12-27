param(
    [Parameter(Mandatory)]
    [ValidateSet('Tracker', 'WinGet')]
    [string] $Automation,

    [switch] $RunNow
)

$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Open Windows PowerShell as administrator under your own account and rerun deploy.ps1.'
}
if ($RunNow -and $Automation -ne 'Tracker') {
    throw '-RunNow applies to Tracker only.'
}

$configPath = Join-Path $PSScriptRoot 'config.psd1'
$config = if (Test-Path -LiteralPath $configPath) {
    Import-PowerShellDataFile -LiteralPath $configPath
}
else { @{} }

$deployment = Join-Path $env:ProgramFiles "Windows Automations\$Automation"
$windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

if ($Automation -eq 'Tracker') {
    $enabled = $config.Tracker.Enabled -ne $false
    $interval = if ($null -ne $config.Tracker.IntervalHours) { [int]$config.Tracker.IntervalHours } else { 4 }
    if ($interval -lt 1 -or $interval -gt 23) {
        throw 'Tracker.IntervalHours must be between 1 and 23.'
    }
    if ($RunNow -and -not $enabled) {
        throw 'Set Tracker.Enabled before deploying with -RunNow.'
    }

    $uv = Get-Command uv.exe -CommandType Application
    $python = & $uv.Source python find --no-project --no-python-downloads '>=3.12'
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $python -PathType Leaf)) {
        throw 'An installed Python 3.12 or later must be available through uv. Install it with uv python install 3.12.'
    }
    & $python -c 'import sqlite3; assert sqlite3.sqlite_version_info >= (3, 38)'
    if ($LASTEXITCODE -ne 0) { throw 'The selected Python runtime requires SQLite 3.38 or later.' }

    New-Item -ItemType Directory -Path $deployment -Force | Out-Null
    $trackerSource = Join-Path $PSScriptRoot 'history-tracker'
    foreach ($file in 'collectors.py', 'history.py', 'tracker.py') {
        Copy-Item -LiteralPath (Join-Path $trackerSource $file) -Destination $deployment -Force
    }
    $trackerPath = Join-Path $deployment 'tracker.py'
    $launcher = Join-Path $deployment 'launch_hidden.vbs'
    $toastArgument = if ($config.Tracker.ShowToast -eq $true) { ' --toast' } else { '' }
    @"
Set shell = CreateObject("WScript.Shell")
WScript.Quit shell.Run("""$python"" -B ""$trackerPath""$toastArgument", 0, True)
"@ | Set-Content -LiteralPath $launcher -Encoding Unicode

    $action = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\wscript.exe') -Argument ('//B "{0}"' -f $launcher) -WorkingDirectory $deployment
    $periodic = New-ScheduledTaskTrigger -Daily -At ([datetime]::Today)
    $periodic.Repetition = (New-ScheduledTaskTrigger -Once -At ([datetime]::Today) -RepetitionInterval (New-TimeSpan -Hours $interval) -RepetitionDuration (New-TimeSpan -Days 1)).Repetition
    $triggers = @($periodic)
    if ($config.Tracker.AtLogon -ne $false) {
        $triggers += New-ScheduledTaskTrigger -AtLogOn -User $identity.Name
    }
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 15) -Disable:(-not $enabled)
    $standardUser = New-ScheduledTaskPrincipal -UserId $identity.User.Value -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName 'Windows-Tracking' -Action $action -Trigger $triggers -Principal $standardUser -Settings $settings -Force | Out-Null
    if ($RunNow) { Start-ScheduledTask -TaskName 'Windows-Tracking' }
}
else {
    function ConvertTo-WinGetTime {
        param([string] $Time)
        [TimeSpan]::ParseExact($Time, 'hh\:mm', [Globalization.CultureInfo]::InvariantCulture)
    }

    if (-not (Get-AppxPackage -Name 'Microsoft.DesktopAppInstaller')) {
        throw 'Install Microsoft App Installer before deploying the WinGet tasks.'
    }
    $userTime = if ($config.WinGet.UserTime) { ConvertTo-WinGetTime $config.WinGet.UserTime }
        elseif ($config.WinGetTime) { ConvertTo-WinGetTime $config.WinGetTime }
        else { [TimeSpan]::FromHours(12) }
    $userEnabled = $config.WinGet.UserEnabled -ne $false
    $machineEnabled = $config.WinGet.MachineEnabled -ne $false
    $userTaskName = 'Windows-Tracking-WinGet-user'
    $machineTrigger = $null
    if ($userEnabled -and $machineEnabled) {
        $schedulerLog = 'Microsoft-Windows-TaskScheduler/Operational'
        if (-not (Get-WinEvent -ListLog $schedulerLog).IsEnabled) {
            & (Join-Path $env:SystemRoot 'System32\wevtutil.exe') sl $schedulerLog /e:true
            if ($LASTEXITCODE -ne 0) { throw 'Could not enable the Task Scheduler operational log.' }
        }
        $triggerClass = Get-CimClass -Namespace 'Root/Microsoft/Windows/TaskScheduler' -ClassName MSFT_TaskEventTrigger
        $machineTrigger = New-CimInstance -CimClass $triggerClass -ClientOnly
        $machineTrigger.Enabled = $true
        $machineTrigger.Subscription = @"
<QueryList>
  <Query Id="0" Path="$schedulerLog">
    <Select Path="$schedulerLog">*[System[EventID=102] and EventData[Data[@Name='TaskName']='\$userTaskName']]</Select>
  </Query>
</QueryList>
"@
    }
    else {
        $machineTime = if ($config.WinGet.MachineTime) { ConvertTo-WinGetTime $config.WinGet.MachineTime }
            else { $userTime }
        $machineTrigger = New-ScheduledTaskTrigger -Daily -At ([datetime]::Today.Add($machineTime))
    }

    New-Item -ItemType Directory -Path $deployment -Force | Out-Null
    $upgradePath = Join-Path $deployment 'winget-upgrade.ps1'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'scripts\winget-upgrade.ps1') -Destination $upgradePath -Force
    foreach ($scope in 'machine', 'user') {
        if ($scope -eq 'user') {
            $runLevel = 'Limited'
            $trigger = New-ScheduledTaskTrigger -Daily -At ([datetime]::Today.Add($userTime))
            $enabled = $userEnabled
        }
        else {
            $runLevel = 'Highest'
            $trigger = $machineTrigger
            $enabled = $machineEnabled
        }
        $taskPrincipal = New-ScheduledTaskPrincipal -UserId $identity.User.Value -LogonType Interactive -RunLevel $runLevel
        $arguments = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Scope {1}' -f $upgradePath, $scope
        $action = New-ScheduledTaskAction -Execute $windowsPowerShell -Argument $arguments -WorkingDirectory $deployment
        $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 3) -Disable:(-not $enabled)
        Register-ScheduledTask -TaskName "Windows-Tracking-WinGet-$scope" -Action $action -Trigger $trigger -Principal $taskPrincipal -Settings $settings -Force | Out-Null
    }
}

Write-Host "Deployed $Automation to $deployment."
