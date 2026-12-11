# Cross tests of tigr-websocket against Go gorilla/websocket, Rust tungstenite and Rust yawc, in both directions,
# with and without permessage-deflate, on Windows x64 (native) and Linux x64 (cross-built, run in WSL).
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests/interop.ps1 [-Daomai PATH] [-Target windows|linux|both] [-NoRust] [-Work DIR]
#
# Needs: go on PATH; for -Target linux also WSL; Rust (cargo) for the tungstenite and yawc oracles, with
# RUSTUP_HOME / CARGO_HOME set (see the README) and, for the Linux oracle, the x86_64-unknown-linux-musl target.
# Installs tigr-net 0.1.1, tigr-http 0.2.0, tigr-deflate 0.2.0 and tigr-bytesutil 0.1.5 with `daomai install`
# into a temporary project and builds the Tigr programs against them and this checkout.
# Prints one line per case ("OK" or "FAIL" with the counts of the oracle's PASS/FAIL lines) and exits 1 on any failure.
param(
    [string]$Daomai = $(if ($env:DAOMAI) { $env:DAOMAI } else { 'daomai' }),
    [ValidateSet('windows', 'linux', 'both')][string]$Target = 'both',
    [switch]$NoRust,
    [string]$Work = ''
)
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
if (-not $Work) { $Work = Join-Path ([IO.Path]::GetTempPath()) 'tigr-ws-interop' }
New-Item -ItemType Directory -Force $Work | Out-Null
$bin = Join-Path $Work 'bin'; New-Item -ItemType Directory -Force $bin | Out-Null
$prj = Join-Path $Work 'project'

function Fail-Build([string]$what) { Write-Host "BUILD FAILED: $what"; exit 1 }

# ---- Tigr programs
if (Test-Path $prj) { Remove-Item $prj -Recurse -Force }
New-Item -ItemType Directory $prj | Out-Null
Push-Location $prj
foreach ($m in 'tigr-net-0.1.1', 'tigr-http-0.2.0', 'tigr-deflate-0.2.0', 'tigr-bytesutil-0.1.5') {
    & $Daomai install $m | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail-Build "daomai install $m" }
}
foreach ($f in 'interop_server.tg', 'interop_client.tg', 'interop_common.tg') { Copy-Item (Join-Path $root "tests\$f") $prj }
$linuxSys = Join-Path $Work 'linux_sys'; New-Item -ItemType Directory -Force $linuxSys | Out-Null
Set-Content (Join-Path $linuxSys 'tigr_net_sys.tg') "from tigr_net.linux.sys import *`n"
$doWin = $Target -ne 'linux'
$doLinux = ($Target -ne 'windows') -and [bool](Get-Command wsl -ErrorAction SilentlyContinue)
foreach ($p in 'interop_server', 'interop_client') {
    if ($doWin) { & $Daomai build "$p.tg" --path $root --release -o (Join-Path $bin "$p.exe") | Out-Null; if ($LASTEXITCODE -ne 0) { Fail-Build "$p windows" } }
    if ($doLinux) { & $Daomai build "$p.tg" --target=linux --path $linuxSys --path $root --release -o (Join-Path $bin "$p-linux") | Out-Null; if ($LASTEXITCODE -ne 0) { Fail-Build "$p linux" } }
}
Pop-Location

# ---- Go oracle (gorilla/websocket 1.5.3)
Push-Location (Join-Path $root 'tests\oracle\go')
$env:GOFLAGS = '-mod=mod'
if ($doWin) { go build -o (Join-Path $bin 'oracle-go.exe') .; if ($LASTEXITCODE -ne 0) { Fail-Build 'go windows' } }
if ($doLinux) {
    $env:GOOS = 'linux'; $env:GOARCH = 'amd64'; $env:CGO_ENABLED = '0'
    go build -o (Join-Path $bin 'oracle-go-linux') .
    $rc = $LASTEXITCODE
    Remove-Item Env:GOOS, Env:GOARCH, Env:CGO_ENABLED
    if ($rc -ne 0) { Fail-Build 'go linux' }
}
Pop-Location

# ---- Rust oracles (tungstenite 0.30.0, yawc 0.5.0)
$haveRust = $false
$cargo = if ($env:CARGO) { $env:CARGO } else { (Get-Command cargo -ErrorAction SilentlyContinue).Source }
if (-not $NoRust -and $cargo) {
    $env:CARGO_TARGET_DIR = Join-Path $Work 'rust-target'
    Push-Location (Join-Path $root 'tests\oracle\rust')
    if ($doWin) {
        & $cargo build --release -q 2>$null
        if ($LASTEXITCODE -eq 0) { Copy-Item (Join-Path $env:CARGO_TARGET_DIR 'release\ws-oracle-rust.exe') (Join-Path $bin 'oracle-rs.exe') -Force; $haveRust = $true } else { Write-Host 'SKIP rust windows oracle: cargo build failed' }
    }
    if ($doLinux) {
        $env:CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER = 'rust-lld'
        & $cargo build --release --target x86_64-unknown-linux-musl -q 2>$null
        if ($LASTEXITCODE -eq 0) { Copy-Item (Join-Path $env:CARGO_TARGET_DIR 'x86_64-unknown-linux-musl\release\ws-oracle-rust') (Join-Path $bin 'oracle-rs-linux') -Force } else { Write-Host 'SKIP rust linux oracle: cargo build failed' }
    }
    Pop-Location
}
$rustWin = Test-Path (Join-Path $bin 'oracle-rs.exe')
$rustLinux = Test-Path (Join-Path $bin 'oracle-rs-linux')

# ---- cases: tool keys are tigr-server, tigr-client, go, rs. Ports are assigned per case.
function C([string]$name, [string]$srv, [string]$srvArgs, [string]$cli, [string]$cliArgs) {
    [pscustomobject]@{ Name = $name; Srv = $srv; SrvArgs = $srvArgs; Cli = $cli; CliArgs = $cliArgs }
}
# {P} is replaced by the port, {A} by 127.0.0.1:port
$cases = @(
    # Tigr server, plain
    (C 'tigr server | gorilla client'                  'tigr-server' '--port {P}'                          'go' 'client -url ws://{A}/echo -expect-compressed false'),
    (C 'tigr server | tungstenite client'              'tigr-server' '--port {P}'                          'rs' 'tung-client ws://{A}/echo all'),
    (C 'tigr server | yawc client'                     'tigr-server' '--port {P}'                          'rs' 'yawc-client ws://{A}/echo plain takeover false all'),
    # Tigr server, permessage-deflate
    (C 'tigr server pmd | gorilla client pmd'         'tigr-server' '--port {P} --compress'               'go' 'client -url ws://{A}/echo -compress -expect-compressed true'),
    (C 'tigr server pmd | yawc client pmd (takeover)'  'tigr-server' '--port {P} --compress'               'rs' 'yawc-client ws://{A}/echo compress takeover true all'),
    (C 'tigr server pmd | yawc client pmd (no takeover)' 'tigr-server' '--port {P} --compress --no-takeover' 'rs' 'yawc-client ws://{A}/echo compress none true all'),
    (C 'tigr server pmd level 9 | gorilla client pmd'  'tigr-server' '--port {P} --compress --level 9'    'go' 'client -url ws://{A}/echo -compress -expect-compressed true'),
    (C 'tigr server pmd | gorilla client without pmd'  'tigr-server' '--port {P} --compress'               'go' 'client -url ws://{A}/echo -expect-compressed false'),
    (C 'tigr server plain | gorilla client pmd offer'  'tigr-server' '--port {P}'                          'go' 'client -url ws://{A}/echo -compress -expect-compressed false'),
    # Tigr server sends in small frames
    (C 'tigr server frames of 1000 | gorilla client'   'tigr-server' '--port {P} --fragment 1000'          'go' 'client -url ws://{A}/echo -expect-compressed false'),
    (C 'tigr server pmd frames of 1000 | gorilla pmd'  'tigr-server' '--port {P} --compress --fragment 1000' 'go' 'client -url ws://{A}/echo -compress -expect-compressed true'),
    (C 'tigr server pmd frames of 1000 | yawc pmd'     'tigr-server' '--port {P} --compress --fragment 1000' 'rs' 'yawc-client ws://{A}/echo compress takeover true all'),
    # limits on the Tigr server
    (C 'tigr server limit | gorilla client'            'tigr-server' '--port {P} --max-message 500000'     'go' 'client -url ws://{A}/echo -group limit -limit 500000'),
    (C 'tigr server limit | tungstenite client'        'tigr-server' '--port {P} --max-message 500000'     'rs' 'tung-client ws://{A}/echo limit 500000'),
    (C 'tigr server limit | yawc client'               'tigr-server' '--port {P} --max-message 500000'     'rs' 'yawc-client ws://{A}/echo plain takeover false limit 500000'),
    # Tigr client
    (C 'gorilla server | tigr client'                  'go' 'server -addr {A}'                             'tigr-client' '--url ws://{A}/echo --expect false'),
    (C 'tungstenite server | tigr client'              'rs' 'tung-server {A}'                              'tigr-client' '--url ws://{A}/echo'),
    (C 'yawc server | tigr client'                     'rs' 'yawc-server {A} plain takeover'               'tigr-client' '--url ws://{A}/echo'),
    (C 'gorilla server pmd | tigr client pmd'          'go' 'server -addr {A} -compress'                   'tigr-client' '--url ws://{A}/echo --compress --expect true'),
    (C 'gorilla server pmd | tigr client pmd level 6'  'go' 'server -addr {A} -compress'                   'tigr-client' '--url ws://{A}/echo --compress --level 6 --expect true'),
    (C 'yawc server pmd | tigr client pmd (takeover)'  'rs' 'yawc-server {A} compress takeover'            'tigr-client' '--url ws://{A}/echo --compress --expect true'),
    (C 'yawc server pmd | tigr client pmd (no takeover)' 'rs' 'yawc-server {A} compress none'              'tigr-client' '--url ws://{A}/echo --compress --expect true'),
    (C 'yawc server pmd | tigr client asks no takeover' 'rs' 'yawc-server {A} compress takeover'           'tigr-client' '--url ws://{A}/echo --compress --no-takeover --expect true'),
    (C 'gorilla server pmd | tigr client without pmd'  'go' 'server -addr {A} -compress'                   'tigr-client' '--url ws://{A}/echo --expect false'),
    (C 'gorilla server limit | tigr client'            'go' 'server -addr {A} -limit 500000'               'tigr-client' '--url ws://{A}/echo --group limit --limit 500000 --allow-reset'),
    (C 'tungstenite server limit | tigr client'        'rs' 'tung-server {A} 500000'                       'tigr-client' '--url ws://{A}/echo --group limit --limit 500000'),
    (C 'yawc server limit | tigr client'               'rs' 'yawc-server {A} plain takeover 500000'        'tigr-client' '--url ws://{A}/echo --group limit --limit 500000')
)
$needRust = @('rs')

function Resolve-Tool([string]$key, [string]$os) {
    $sfx = if ($os -eq 'windows') { '.exe' } else { '-linux' }
    switch ($key) {
        'tigr-server' { return Join-Path $bin ("interop_server" + $sfx) }
        'tigr-client' { return Join-Path $bin ("interop_client" + $sfx) }
        'go' { return Join-Path $bin ("oracle-go" + $sfx) }
        'rs' { return Join-Path $bin ("oracle-rs" + $sfx) }
    }
}

function Wait-Port([int]$port) {
    for ($i = 0; $i -lt 100; $i++) {
        try { $c = New-Object Net.Sockets.TcpClient; $c.Connect('127.0.0.1', $port); $c.Close(); return $true } catch { Start-Sleep -Milliseconds 100 }
    }
    return $false
}

$totalFail = 0; $ran = 0; $skipped = 0
$summary = @()

if ($doWin) {
    $port = 19100
    foreach ($case in $cases) {
        if ((($case.Srv -in $needRust) -or ($case.Cli -in $needRust)) -and -not $rustWin) { $skipped++; continue }
        $port++
        $a = "127.0.0.1:$port"
        $sArgs = $case.SrvArgs.Replace('{P}', "$port").Replace('{A}', $a)
        $cArgs = $case.CliArgs.Replace('{P}', "$port").Replace('{A}', $a)
        $log = Join-Path $Work 'server.log'
        $srv = Start-Process -FilePath (Resolve-Tool $case.Srv 'windows') -ArgumentList $sArgs -PassThru -WindowStyle Hidden -RedirectStandardOutput $log
        $out = ''
        if (Wait-Port $port) {
            $out = (& (Resolve-Tool $case.Cli 'windows') @($cArgs -split ' ') 2>&1 | Out-String)
        } else { $out = 'FAIL server did not start' }
        if (-not $srv.HasExited) { $srv | Stop-Process -Force }
        $ran++
        $p = ([regex]::Matches($out, '(?m)^PASS ')).Count
        $f = ([regex]::Matches($out, '(?m)^FAIL ')).Count
        $done = $out -match 'DONE passed='
        $ok = $done -and $f -eq 0 -and $p -gt 0
        if (-not $ok) { $totalFail++; Write-Host ("FAIL  windows  {0}  (pass {1}, fail {2}, done {3})" -f $case.Name, $p, $f, $done); ($out -split "`n" | Where-Object { $_ -match '^FAIL|ERROR|panic' } | Select-Object -First 6) | ForEach-Object { Write-Host "      $_" } }
        else { Write-Host ("OK    windows  {0}  ({1} checks)" -f $case.Name, $p) }
        $summary += [pscustomobject]@{ Os = 'windows'; Case = $case.Name; Pass = $p; Fail = $f; Ok = $ok }
    }
}

if ($doLinux) {
    function To-Wsl([string]$path) { $d = $path.Substring(0, 1).ToLower(); return "/mnt/$d" + $path.Substring(2).Replace('\', '/') }
    $sh = New-Object Text.StringBuilder
    [void]$sh.Append("#!/bin/bash`nexport LC_ALL=C`n")
    [void]$sh.Append('wait_port() { for i in $(seq 1 100); do (echo > /dev/tcp/127.0.0.1/$1) 2>/dev/null && return 0; sleep 0.1; done; return 1; }' + "`n")
    [void]$sh.Append('run_case() { name="$1"; port="$2"; srv="$3"; cli="$4"; $srv > /tmp/ws_srv.log 2>&1 & pid=$!; if wait_port $port; then out=$($cli 2>&1); else out="FAIL server did not start"; fi; kill $pid 2>/dev/null; wait $pid 2>/dev/null; echo "=== $name"; echo "$out"; }' + "`n")
    $port = 29100
    $names = @()
    foreach ($case in $cases) {
        if ((($case.Srv -in $needRust) -or ($case.Cli -in $needRust)) -and -not $rustLinux) { $skipped++; continue }
        $port++
        $a = "127.0.0.1:$port"
        $sArgs = $case.SrvArgs.Replace('{P}', "$port").Replace('{A}', $a)
        $cArgs = $case.CliArgs.Replace('{P}', "$port").Replace('{A}', $a)
        $srvCmd = (To-Wsl (Resolve-Tool $case.Srv 'linux')) + ' ' + $sArgs
        $cliCmd = (To-Wsl (Resolve-Tool $case.Cli 'linux')) + ' ' + $cArgs
        [void]$sh.Append("run_case '$($case.Name)' $port '$srvCmd' '$cliCmd'`n")
        $names += $case.Name
    }
    $script = Join-Path $Work 'matrix.sh'
    [IO.File]::WriteAllText($script, $sh.ToString().Replace("`r`n", "`n"), (New-Object Text.UTF8Encoding $false))
    $res = wsl -- bash -c ("chmod +x " + (To-Wsl $bin) + "/* 2>/dev/null; bash " + (To-Wsl $script)) 2>&1 | Out-String
    foreach ($block in ($res -split '(?m)^=== ' | Where-Object { $_.Trim() })) {
        $nl = $block.IndexOf("`n"); $name = $block.Substring(0, $nl).Trim(); $out = $block.Substring($nl)
        $ran++
        $p = ([regex]::Matches($out, '(?m)^PASS ')).Count
        $f = ([regex]::Matches($out, '(?m)^FAIL ')).Count
        $done = $out -match 'DONE passed='
        $ok = $done -and $f -eq 0 -and $p -gt 0
        if (-not $ok) { $totalFail++; Write-Host ("FAIL  linux    {0}  (pass {1}, fail {2}, done {3})" -f $name, $p, $f, $done); ($out -split "`n" | Where-Object { $_ -match '^FAIL|ERROR|panic' } | Select-Object -First 6) | ForEach-Object { Write-Host "      $_" } }
        else { Write-Host ("OK    linux    {0}  ({1} checks)" -f $name, $p) }
        $summary += [pscustomobject]@{ Os = 'linux'; Case = $name; Pass = $p; Fail = $f; Ok = $ok }
    }
}

$checks = ($summary | Measure-Object -Property Pass -Sum).Sum
Write-Host ("interop: {0} cases run, {1} failed, {2} skipped, {3} oracle checks passed" -f $ran, $totalFail, $skipped, $checks)
if ($totalFail -gt 0) { exit 1 }
