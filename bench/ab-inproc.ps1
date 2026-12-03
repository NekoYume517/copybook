# ab-inproc.ps1 — in-process A/B: same bench binary source compiled against the
# baseline library and against the current library.
#
# This removes process spawn + file read + stdout write from the comparison, so
# the ratio is the library's own work and nothing else. `bench/main.mbt` is
# copied verbatim into the baseline worktree, so the harness is identical.
param(
  [string]$Fixture = "wide",
  [string]$Cpy = "bench/wide.cpy",
  [string]$Dat = "bench/wide_5k.dat",
  [string]$Json = "bench/wide_5k.jsonl",
  [int]$Reps = 3
)

$ErrorActionPreference = "Stop"
$env:MOON_HOME = "D:\code\moonbit\audit\toolchain\1.0.0-rc1"
$env:Path = "$env:MOON_HOME\bin;" + $env:Path
$ROOT = "D:\code\moonbit\copybook"
$BASE = "D:\code\moonbit\_copybook_baseline"

$baseBench = "$BASE\_build\wasm\release\build\bench\bench.wasm"
$curBench = "$ROOT\_build\wasm\release\build\bench\bench.wasm"

Write-Host "=== baseline ($Fixture) ==="
Set-Location $BASE
& moonrun $baseBench "$BASE/$Cpy" "$BASE/$Dat" "$BASE/$Json" $Reps
Write-Host "=== current ($Fixture) ==="
Set-Location $ROOT
& moonrun $curBench "$ROOT/$Cpy" "$ROOT/$Dat" "$ROOT/$Json" $Reps