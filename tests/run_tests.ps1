# Runs every test of tigr-websocket with the DaoMai interpreter (run from any directory).
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests/run_tests.ps1 [-Daomai path\to\daomai.exe]
param([string]$Daomai = 'daomai')
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$failed = 0
foreach ($t in 'tests/test_conn.tg', 'tests/test_golden.tg', 'tests/websocket_probe.tg') {
    Write-Host "== $t"
    & $Daomai run --path . $t
    if ($LASTEXITCODE -ne 0) { Write-Host "FAILED: $t (exit $LASTEXITCODE)"; $failed++ }
}
# The loopback session helpers need a native build.
$exe = Join-Path ([IO.Path]::GetTempPath()) 'ws_native_probe.exe'
& $Daomai build --release --path . tests/websocket_native_probe.tg -o $exe
if ($LASTEXITCODE -eq 0) { & $exe; if ($LASTEXITCODE -ne 0) { $failed++ } } else { $failed++ }
exit $failed
