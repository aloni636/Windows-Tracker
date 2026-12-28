param(
    [Parameter(Mandatory)][pscustomobject] $Config,
    [Parameter(Mandatory)][string] $Deployment,
    [Parameter(Mandatory)][Security.Principal.WindowsIdentity] $Identity
)

$enabled = $Config.Downloads.Enabled -ne $false
$startTime = $Config.Downloads.StartTime
if ($null -eq $startTime) { $startTime = '18:00' }
$start = [datetime]::MinValue
if ($startTime -isnot [string] -or -not [datetime]::TryParseExact(
    $startTime, 'HH:mm', [Globalization.CultureInfo]::InvariantCulture,
    [Globalization.DateTimeStyles]::None, [ref]$start
)) {
    throw 'Downloads.StartTime must be a time in HH:mm format.'
}

New-Item -ItemType Directory -Path $Deployment -Force | Out-Null
$sourceRoot = Split-Path -Parent $PSScriptRoot
$scriptPath = Join-Path $Deployment 'clean-downloads.ps1'
Copy-Item -LiteralPath (Join-Path $sourceRoot 'scripts\clean-downloads.ps1') -Destination $scriptPath -Force

$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$launcher = Join-Path $Deployment 'launch_hidden.vbs'
@"
Set shell = CreateObject("WScript.Shell")
WScript.Quit shell.Run("""$powershell"" -NoProfile -NonInteractive -File ""$scriptPath"" -AutoApprove", 0, True)
"@ | Set-Content -LiteralPath $launcher -Encoding Unicode

$action = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\wscript.exe') -Argument ('//B "{0}"' -f $launcher) -WorkingDirectory $Deployment
$trigger = New-ScheduledTaskTrigger -Daily -At ([datetime]::Today.Add($start.TimeOfDay))
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -Disable:(-not $enabled)
$standardUser = New-ScheduledTaskPrincipal -UserId $Identity.User.Value -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName 'Windows-Tracking-Downloads' -Action $action -Trigger $trigger -Principal $standardUser -Settings $settings -Force | Out-Null
