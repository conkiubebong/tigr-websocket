# Regenerates tungstenite.txt and gorilla.txt (needs cargo and go; see the Origin section of the README).
#   $env:RUSTUP_HOME / $env:CARGO_HOME must point at a Rust toolchain, `go` must be on PATH.
$here = $PSScriptRoot
powershell -NoProfile -ExecutionPolicy Bypass -File "$here\make_cases.ps1"
Push-Location "$here\rust"; cargo run --release -q -- ..\decode_cases.txt 2>$null | Out-File -Encoding ascii "$here\tungstenite.txt"; Pop-Location
Push-Location "$here\go"; go run . ..\decode_cases.txt 2>$null | Out-File -Encoding ascii "$here\gorilla.txt"; Pop-Location
