param(
    [Parameter(Mandatory)][pscustomobject] $Config,
    [Parameter(Mandatory)][string] $Deployment,
    [Parameter(Mandatory)][Security.Principal.WindowsIdentity] $Identity
)

$sourceRoot = Split-Path -Parent $PSScriptRoot
$windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function ConvertTo-WinGetTime {
    param([string] $Time)
    [TimeSpan]::ParseExact($Time, 'hh\:mm', [Globalization.CultureInfo]::InvariantCulture)
}

if (-not (Get-AppxPackage -Name 'Microsoft.DesktopAppInstaller')) {
    throw 'Install Microsoft App Installer before deploying the WinGet tasks.'
}
$startTime = if ($config.WinGet.StartTime) { ConvertTo-WinGetTime $config.WinGet.StartTime }
    elseif ($config.WinGet.UserTime) { ConvertTo-WinGetTime $config.WinGet.UserTime }
    elseif ($config.WinGetTime) { ConvertTo-WinGetTime $config.WinGetTime }
    else { [TimeSpan]::FromHours(12) }
$userEnabled = $config.WinGet.UserEnabled -ne $false
$machineEnabled = $config.WinGet.MachineEnabled -ne $false
$machineTaskName = 'Windows-Tracking-WinGet-machine'
$machineTime = if (-not $userEnabled -and $config.WinGet.MachineTime) {
    ConvertTo-WinGetTime $config.WinGet.MachineTime
}
else { $startTime }
$machineTrigger = New-ScheduledTaskTrigger -Daily -At ([datetime]::Today.Add($machineTime))
if ($userEnabled -and $machineEnabled) {
    $schedulerLog = 'Microsoft-Windows-TaskScheduler/Operational'
    if (-not (Get-WinEvent -ListLog $schedulerLog).IsEnabled) {
        & (Join-Path $env:SystemRoot 'System32\wevtutil.exe') sl $schedulerLog /e:true
        if ($LASTEXITCODE -ne 0) { throw 'Could not enable the Task Scheduler operational log.' }
    }
    $triggerClass = Get-CimClass -Namespace 'Root/Microsoft/Windows/TaskScheduler' -ClassName MSFT_TaskEventTrigger
    $userTrigger = New-CimInstance -CimClass $triggerClass -ClientOnly
    $userTrigger.Enabled = $true
    $userTrigger.Subscription = @"
<QueryList>
  <Query Id="0" Path="$schedulerLog">
    <Select Path="$schedulerLog">*[System[EventID=102] and EventData[Data[@Name='TaskName']='\$machineTaskName']]</Select>
  </Query>
</QueryList>
"@
}
else {
    $userTrigger = New-ScheduledTaskTrigger -Daily -At ([datetime]::Today.Add($startTime))
}

New-Item -ItemType Directory -Path $deployment -Force | Out-Null
$upgradePath = Join-Path $deployment 'winget-upgrade.ps1'
Copy-Item -LiteralPath (Join-Path $sourceRoot 'scripts\msstore-upgrade.ps1') -Destination $deployment -Force
Copy-Item -LiteralPath (Join-Path $sourceRoot 'scripts\winget-upgrade.ps1') -Destination $upgradePath -Force
foreach ($scope in 'user', 'machine') {
    if ($scope -eq 'user') {
        $runLevel = 'Limited'
        $trigger = $userTrigger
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
