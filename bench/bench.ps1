# bench.ps1 — measure copybook CLI hot paths on all three backends.
#
# Reports, per (command, fixture, backend): wall clock of N repetitions, the
# minimum (best case) and the median. "cold" = a fresh process for every run
# (that is what the CLI actually is); "warm" = same process, but this CLI is a
# one-shot process by design, so the only warm measurement that means anything
# is the in-process loop the library tests do. We therefore report:
#
#   cold  = spawn the CLI once per iteration (process start included)
#   warm  = the same, minus the smallest observed spawn cost, i.e. the
#           `help` command on the same backend (pure startup, no work)
#
# Both numbers are wall clock on the same machine, same input. The "work" time
# is what a 100x claim has to be about; the spawn cost is measured separately
# and never folded into a speedup claim.
param(
  [string[]]$Backends = @("wasm", "wasm-gc", "js"),
  [string[]]$Commands = @("layout", "decode", "encode", "verify"),
  [string[]]$Fixtures = @("wide", "deep"),
  [int]$Reps = 5,
  [string]$Out = "bench/results-baseline.json"
)

$ErrorActionPreference = "Stop"
$env:MOON_HOME = "D:\code\moonbit\audit\toolchain\1.0.0-rc1"
$env:Path = "$env:MOON_HOME\bin;" + $env:Path
Set-Location (Split-Path -Parent $PSScriptRoot)

function Get-Runner([string]$backend) {
  switch ($backend) {
    "wasm"    { return @{ exe = "moonrun"; arg = "_build\wasm\release\build\cmd\copybook\copybook.wasm" } }
    "wasm-gc" { return @{ exe = "moonrun"; arg = "_build\wasm-gc\release\build\cmd\copybook\copybook.wasm" } }
    "js"      { return @{ exe = "node";    arg = "_build\js\release\build\cmd\copybook\copybook.js" } }
  }
  throw "unknown backend $backend"
}

function Invoke-Timed([scriptblock]$block, [int]$reps) {
  $times = @()
  for ($i = 0; $i -lt $reps; $i++) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    & $block | Out-Null
    $sw.Stop()
    $times += $sw.Elapsed.TotalMilliseconds
  }
  $sorted = $times | Sort-Object
  return @{
    min    = [math]::Round($sorted[0], 2)
    median = [math]::Round($sorted[[int]($sorted.Count / 2)], 2)
    all    = $times | ForEach-Object { [math]::Round($_, 2) }
  }
}

$results = @{}
foreach ($b in $Backends) {
  $run = Get-Runner $b
  $exe = $run.exe
  $arg = $run.arg
  if (-not (Test-Path $arg)) { Write-Warning "missing artifact for $b ($arg) — skipped"; continue }

  # startup cost: `help` does no file IO and no layout work
  $startup = Invoke-Timed { & $exe $arg help 2>&1 } $Reps
  $results["$b/startup"] = $startup
  Write-Host ("[{0}] startup      min {1,9:N2} ms  median {2,9:N2} ms" -f $b, $startup.min, $startup.median)

  foreach ($fx in $Fixtures) {
    $cpy = "bench\$fx.cpy"
    $dat = "bench\${fx}_5k.dat"
    if ($fx -eq "deep") { $dat = "bench\deep_2k.dat" }
    $json = "bench\${fx}_5k.jsonl"
    if ($fx -eq "deep") { $json = "bench\deep_2k.jsonl" }
    $outDat = "bench\_out_${b}_${fx}.dat"

    foreach ($cmd in $Commands) {
      $block = switch ($cmd) {
        "layout" { { & $exe $arg layout --copybook $cpy 2>&1 } }
        "decode" { { & $exe $arg decode --copybook $cpy --data $dat 2>&1 } }
        "encode" { { & $exe $arg encode --copybook $cpy --json $json --out $outDat 2>&1 } }
        "verify" { { & $exe $arg verify --copybook $cpy --data $dat 2>&1 } }
      }
      $t = Invoke-Timed $block $Reps
      $key = "$b/$cmd/$fx"
      $results[$key] = $t
      Write-Host ("[{0}] {1,-8} {2,-5} min {3,9:N2} ms  median {4,9:N2} ms  work {5,9:N2} ms" -f `
          $b, $cmd, $fx, $t.min, $t.median, ($t.median - $startup.median))
    }
  }
  if (Test-Path $outDat) { Remove-Item $outDat -Force }
}

$results | ConvertTo-Json -Depth 5 | Set-Content -Path $Out -Encoding utf8
Write-Host "`nwrote $Out"
