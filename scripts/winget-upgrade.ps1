param(
    [Parameter(Mandatory)]
    [ValidateSet('user', 'machine')]
    [string]$Scope
)

$logDirectory = if ($Scope -eq 'machine') { $PSScriptRoot } else { Join-Path $env:LOCALAPPDATA 'Windows Tracker' }
New-Item -ItemType Directory -Path $logDirectory -Force -ErrorAction Stop | Out-Null
$logPath = Join-Path $logDirectory "winget-$Scope.log"
$exitCode = 1
Start-Transcript -LiteralPath $logPath -Force -ErrorAction Stop | Out-Null
try {
    $appInstaller = Get-AppxPackage -Name 'Microsoft.DesktopAppInstaller' -ErrorAction Stop |
        Where-Object PackageFamilyName -EQ 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe' |
        Sort-Object Version -Descending | Select-Object -First 1
    if (-not $appInstaller.InstallLocation) { throw 'Microsoft App Installer is unavailable.' }
    $winget = Join-Path $appInstaller.InstallLocation 'winget.exe'
    & $winget upgrade --all --scope $Scope --accept-package-agreements --accept-source-agreements --silent --disable-interactivity
    $exitCode = $LASTEXITCODE
    Write-Host "WinGet exit code: $exitCode"
    # 0x8A15002B means no applicable update.
    if ($exitCode -eq -1978335189) { $exitCode = 0 }
}
catch {
    Write-Warning $_.Exception.Message
}
finally {
    if ($Scope -eq 'user') {
        $storeExitCode = 1
        try {
            & (Join-Path $PSScriptRoot 'msstore-upgrade.ps1')
            $storeExitCode = $LASTEXITCODE
        }
        catch {
            Write-Warning "Microsoft Store updates failed: $($_.Exception.Message)"
        }
        if ($exitCode -eq 0) { $exitCode = $storeExitCode }
    }
    Stop-Transcript | Out-Null
}
exit $exitCode
