param(
    [Parameter(Mandatory)]
    [ValidateSet('user', 'machine')]
    [string]$Scope
)

$logDirectory = if ($Scope -eq 'machine') { $PSScriptRoot } else { Join-Path $env:LOCALAPPDATA 'Windows Tracker' }
New-Item -ItemType Directory -Path $logDirectory -Force -ErrorAction Stop | Out-Null
$logPath = Join-Path $logDirectory "winget-$Scope.log"
$exitCode = 1
Start-Transcript -Path $logPath -Force -ErrorAction Stop | Out-Null
try {
    $winget = Get-Command winget.exe -CommandType Application -ErrorAction Stop
    & $winget.Source upgrade --all --scope $Scope --accept-package-agreements --accept-source-agreements --silent --disable-interactivity
    $exitCode = $LASTEXITCODE
    Write-Host "WinGet exit code: $exitCode"
    # 0x8A15002B means no applicable update.
    if ($exitCode -eq -1978335189) { $exitCode = 0 }
}
catch {
    Write-Warning $_.Exception.Message
}
finally {
    Stop-Transcript | Out-Null
}
exit $exitCode
