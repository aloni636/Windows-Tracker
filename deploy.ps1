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

$arguments = @{
    Config = $config
    Deployment = $deployment
    Identity = $identity
}
if ($Automation -eq 'Tracker') {
    & (Join-Path $PSScriptRoot 'deploy\tracker.ps1') @arguments -RunNow:$RunNow
}
else {
    & (Join-Path $PSScriptRoot 'deploy\winget.ps1') @arguments
}

Write-Host "Deployed $Automation to $deployment."
