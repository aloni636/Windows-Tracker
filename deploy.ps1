param(
    [Parameter(Mandatory)]
    [ValidateSet('Tracker', 'WinGet', 'Downloads')]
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

$configPath = Join-Path $PSScriptRoot 'config.json'
$legacyConfigPath = Join-Path $PSScriptRoot 'config.psd1'
$config = if (Test-Path -LiteralPath $configPath) {
    $json = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8
    if (-not $json -or -not $json.TrimStart().StartsWith('{')) {
        throw 'config.json must contain a JSON object.'
    }
    ConvertFrom-Json -InputObject $json
}
elseif (Test-Path -LiteralPath $legacyConfigPath) {
    Import-PowerShellDataFile -LiteralPath $legacyConfigPath |
        ConvertTo-Json -Depth 20 | ConvertFrom-Json
}
else {
    [pscustomobject]@{}
}
foreach ($section in 'Tracker', 'WinGet', 'Downloads') {
    if ($null -ne $config.$section -and $config.$section -isnot [pscustomobject]) {
        throw "The $section config section must be an object."
    }
}

$deployment = Join-Path $env:ProgramFiles "Windows Automations\$Automation"

$arguments = @{
    Config = $config
    Deployment = $deployment
    Identity = $identity
}
if ($Automation -eq 'Tracker') {
    & (Join-Path $PSScriptRoot 'scripts\deploy-tracker.ps1') @arguments -RunNow:$RunNow
}
elseif ($Automation -eq 'WinGet') {
    & (Join-Path $PSScriptRoot 'scripts\deploy-winget.ps1') @arguments
}
else {
    & (Join-Path $PSScriptRoot 'scripts\deploy-downloads.ps1') @arguments
}

Write-Host "Deployed $Automation to $deployment."
