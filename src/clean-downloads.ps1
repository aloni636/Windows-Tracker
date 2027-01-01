
param(
    [string]$Path = "$HOME\Downloads",
    [switch]$AutoApprove
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName Microsoft.VisualBasic

$duplicates = @(
    Get-ChildItem -LiteralPath $Path -File |
        Group-Object { ($_.BaseName -replace ' \(\d+\)$', '') + $_.Extension } |
        Where-Object Count -GT 1 |
        ForEach-Object {
            $_.Group | Group-Object Length | Where-Object Count -GT 1 |
                ForEach-Object {
                    $_.Group |
                        ForEach-Object {
                            [pscustomobject]@{
                                File = $_
                                Hash = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
                            }
                        } |
                        Group-Object Hash | Where-Object Count -GT 1 |
                        ForEach-Object {
                            $files = @($_.Group | Sort-Object {
                                $_.File.BaseName -match ' \(\d+\)$'
                            }, { $_.File.CreationTime })
                            $keep = $files[0].File
                            $files | Select-Object -Skip 1 | ForEach-Object {
                                [pscustomobject]@{ Keep = $keep; Delete = $_.File }
                            }
                        }
                }
        }
)

if (-not $duplicates) {
    Write-Host "No duplicates found."
    return
}
$esc = [char]27

function Format-File {
    param($File, [int]$Width, [string]$Color)

    $name = $File.Name
    $uri = $File.FullName

    "$esc[${Color}m$esc]8;;$uri$esc\$name$esc]8;;$esc\$esc[0m" +
        $name.PadRight($Width).Substring($name.Length)
}

$keepWidth = [Math]::Max(4, ($duplicates.Keep.Name | Measure-Object -Maximum -Property Length).Maximum) + 2
$deleteWidth = [Math]::Max(6, ($duplicates.Delete.Name | Measure-Object -Maximum -Property Length).Maximum) + 2

Write-Host ("{0,-$keepWidth}{1,-$deleteWidth}{2,10}  {3}" -f "Keep", "Delete", "Size (MB)", "SHA-256")
Write-Host ("-" * ($keepWidth + $deleteWidth + 90))

foreach ($item in $duplicates) {
    $keep = Format-File $item.Keep $keepWidth "32"
    $delete = Format-File $item.Delete $deleteWidth "31"
    $size = "{0,10:N2}" -f ($item.Delete.Length / 1MB)
    $hash = (Get-FileHash -LiteralPath $item.Delete.FullName -Algorithm SHA256).Hash

    Write-Host "$keep$delete$size  $hash"
}

$size = ($duplicates | ForEach-Object { $_.Delete.Length } | Measure-Object -Sum).Sum
Write-Host "$($duplicates.Count) duplicates ($([math]::Round($size / 1MB, 2)) MB)"

if (-not $AutoApprove -and (Read-Host "Recycle ALL? [y/N]") -notmatch '^(?i:y|yes)$') {
    return
}

$recycled = 0
$skipped = 0
$recycledBytes = 0

foreach ($item in $duplicates) {
    try {
        $a = (Get-FileHash -LiteralPath $item.Keep.FullName -Algorithm SHA256).Hash
        $b = (Get-FileHash -LiteralPath $item.Delete.FullName -Algorithm SHA256).Hash

        if ($a -ne $b) {
            $skipped++
            Write-Warning "Hash mismatch: $($item.Delete.Name)"
            continue
        }

        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(
            $item.Delete.FullName,
            'OnlyErrorDialogs',
            'SendToRecycleBin'
        )

        $recycled++
        $recycledBytes += $item.Delete.Length
        Write-Host "Recycled: $($item.Delete.Name)" -ForegroundColor Green
    }
    catch {
        $skipped++
        Write-Warning "Failed: $($item.Delete.Name): $_"
    }
}

Write-Host "`n--- Summary ---" -ForegroundColor Cyan
Write-Host "Recycled: $recycled / $($duplicates.Count)"
Write-Host "Skipped:  $skipped"
Write-Host "Size:     $([math]::Round($recycledBytes / 1MB, 2)) MB"
