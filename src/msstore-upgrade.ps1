try {
    $store = (Get-Command store.exe -CommandType Application -ErrorAction Stop).Source
    & $store updates --apply --format jsonl
    $exitCode = $LASTEXITCODE
    Write-Host "Microsoft Store exit code: $exitCode"
    exit $exitCode
}
catch {
    Write-Warning "Microsoft Store updates failed: $($_.Exception.Message)"
    exit 1
}
