# Regenerates the golden vectors (needs cargo and go; see the Origin and Tests sections of the README).
#   $env:RUSTUP_HOME / $env:CARGO_HOME must point at a Rust toolchain, `go` must be on PATH.
# tungstenite.txt and gorilla.txt: frame decisions (tests/golden/go and tests/golden/rust).
# pmd_gorilla.txt, pmd_yawc.txt, pmd_yawc_notakeover.txt: wire bytes of permessage-deflate messages written by
# gorilla/websocket and yawc (tests/oracle/go and tests/oracle/rust).
$here = $PSScriptRoot
powershell -NoProfile -ExecutionPolicy Bypass -File "$here\make_cases.ps1"
Push-Location "$here\rust"; cargo run --release -q -- ..\decode_cases.txt 2>$null | Out-File -Encoding ascii "$here\tungstenite.txt"; Pop-Location
Push-Location "$here\go"; go run . ..\decode_cases.txt 2>$null | Out-File -Encoding ascii "$here\gorilla.txt"; Pop-Location
Push-Location "$here\..\oracle\go"; $env:GOFLAGS = '-mod=mod'; go run . golden-pmd -addr "$here\pmd_gorilla.txt"; Pop-Location
Push-Location "$here\..\oracle\rust"
cargo run --release -q -- yawc-golden "$here\pmd_yawc.txt" takeover
cargo run --release -q -- yawc-golden "$here\pmd_yawc_notakeover.txt" none
Pop-Location
