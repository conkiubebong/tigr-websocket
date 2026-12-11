# Runs every test of tigr-websocket from a clean checkout (run from any directory).
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests/run_tests.ps1 [-Daomai PATH] [-NoLinux] [-Interop] [-NoRust] [-TigrTask PATH]
#
# 1. Interpreter: test_conn (sans-IO codec), test_golden (tungstenite and gorilla vectors), test_pmd
#    (permessage-deflate: negotiation, codec, errors, limits, gorilla and yawc vectors), websocket_probe (v0.1 API).
# 2. Native Windows builds: websocket_native_probe (v0.1 loopback) and test_net (socket adapter, client and
#    server over real loopback sockets, with and without permessage-deflate).
# 3. Linux x64: the same programs cross-built (--target=linux) and run in WSL; skipped with -NoLinux or without WSL.
# 4. -Interop adds tests/interop.ps1 (gorilla/websocket, tungstenite and yawc in both directions; needs go and
#    cargo, see that file).
# 5. -TigrTask PATH: also build and run test_task_io (tigr-task integration) with tigr-task from PATH.
#    tigr-task is not yet released; pass the local repo root, e.g. -TigrTask e:\github\tigr-task.
# tigr-net 0.1.1, tigr-http 0.2.0, tigr-deflate 0.2.0 and tigr-bytesutil 0.1.5 are installed with `daomai install`
# into a temporary project first (network access to GitHub is needed once).
param([string]$Daomai = $(if ($env:DAOMAI) { $env:DAOMAI } else { 'daomai' }), [switch]$NoLinux, [switch]$Interop, [switch]$NoRust, [string]$TigrTask = '')
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('tigr-ws-tests-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force $tmp | Out-Null
$prj = Join-Path $tmp 'project'; New-Item -ItemType Directory $prj | Out-Null
Push-Location $prj
foreach ($m in 'tigr-net-0.1.1', 'tigr-http-0.2.0', 'tigr-deflate-0.2.0', 'tigr-bytesutil-0.1.5') {
    & $Daomai install $m | Out-Null
    if ($LASTEXITCODE -ne 0) { Write-Host "FAILED: daomai install $m"; exit 1 }
}
Pop-Location
$mods = Join-Path $prj 'modules'
$deps = @('--path', "$mods\tigr-net", '--path', "$mods\tigr-http", '--path', "$mods\tigr-deflate", '--path', "$mods\tigr-bytesutil", '--path', "$mods\tigr-bytesutil\bytes_utils\exports")
$linuxSys = Join-Path $tmp 'linux_sys'; New-Item -ItemType Directory $linuxSys | Out-Null
Set-Content (Join-Path $linuxSys 'tigr_net_sys.tg') "from tigr_net.linux.sys import *`n"
Set-Location $root
$failed = 0
function Step([string]$name, [scriptblock]$body) {
    Write-Host "== $name"
    & $body
    if ($LASTEXITCODE -ne 0) { Write-Host "FAILED: $name (exit $LASTEXITCODE)"; $script:failed++ }
}

Write-Host '--- interpreter'
foreach ($t in 'tests/test_conn.tg', 'tests/test_golden.tg', 'tests/test_pmd.tg', 'tests/websocket_probe.tg') {
    Step $t { & $Daomai run --path . @deps $t }
}

Write-Host '--- windows-x64 native'
Step 'websocket_native_probe' {
    & $Daomai build --release --path . tests/websocket_native_probe.tg -o "$tmp\probe.exe"
    if ($LASTEXITCODE -eq 0) { & "$tmp\probe.exe" }
}
Step 'test_net (socket adapter)' {
    & $Daomai build --release --path . @deps tests/test_net.tg -o "$tmp\test_net.exe"
    if ($LASTEXITCODE -eq 0) { & "$tmp\test_net.exe" }
}

if (-not $NoLinux -and (Get-Command wsl -ErrorAction SilentlyContinue)) {
    Write-Host '--- linux-x64 (cross-built, run in WSL)'
    function To-Wsl([string]$p) { $d = $p.Substring(0, 1).ToLower(); return "/mnt/$d" + $p.Substring(2).Replace('\', '/') }
    $sh = "cd " + (To-Wsl $root) + "`n"
    foreach ($t in 'test_conn', 'test_golden', 'test_pmd', 'test_net') {
        Step "build $t (linux)" { & $Daomai build --release --target=linux --path $linuxSys --path . @deps "tests/$t.tg" -o "$tmp\${t}_linux" }
        $sh += "echo '== $t (linux)'; timeout 600 " + (To-Wsl "$tmp\${t}_linux") + " || echo 'FAILED: $t'`n"
    }
    [IO.File]::WriteAllText("$tmp\run_linux.sh", $sh.Replace("`r`n", "`n"), (New-Object Text.UTF8Encoding $false))
    $out = wsl -- bash (To-Wsl "$tmp\run_linux.sh") 2>&1 | Out-String
    Write-Host $out
    if ($out -match 'FAILED:') { $failed++ }
}

if ($TigrTask -ne '') {
    Step 'test_task_io (tigr-task integration)' {
        $taskDeps = $deps + @('--path', $TigrTask)
        & $Daomai build --release --path . @taskDeps tests/test_task_io.tg -o "$tmp\test_task_io.exe"
        if ($LASTEXITCODE -eq 0) { & "$tmp\test_task_io.exe" }
    }
}

if ($Interop) {
    Step 'interop (gorilla, tungstenite, yawc)' {
        $extra = @(); if ($NoRust) { $extra += '-NoRust' }; if ($NoLinux) { $extra += @('-Target', 'windows') }
        powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'tests\interop.ps1') -Daomai $Daomai @extra
    }
}

Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
if ($failed -gt 0) { Write-Host "FAILED: $failed step(s)"; exit 1 }
Write-Host 'ALL PASSED'
exit 0
