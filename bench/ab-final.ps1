# ab-final.ps1 — the SPEED table's numbers.
#
# Two sides, built from the same source tree at two points:
#   BEFORE = pristine HEAD (ae18180), built in D:\code\moonbit\_copybook_baseline
#   AFTER  = this checkout
# Both drive the *same* bench harness (bench/main.mbt, copied verbatim into the
# baseline worktree) with the *same* fixture files, in-process. Process spawn,
# file reading and stdout writing are therefore outside the measurement: the
# ratio is library work only.
#
# `best` of N is reported because the machine is shared; the minimum is the
# sample least contaminated by other work.
param([int]$Reps = 3, [string]$Out = "bench/results-final.json")

$ErrorActionPreference = "Stop"
$env:MOON_HOME = "D:\code\moonbit\audit\toolchain\1.0.0-rc1"
$env:Path = "$env:MOON_HOME\bin;" + $env:Path
$ROOT = "D:\code\moonbit\copybook"
$BASE = "D:\code\moonbit\_copybook_baseline"
Set-Location $ROOT

$baseBench = "$BASE\_build\wasm\release\build\bench\bench.wasm"
$curBench = "$ROOT\_build\wasm\release\build\bench\bench.wasm"
foreach ($p in @($baseBench, $curBench)) {
  if (-not (Test-Path $p)) { throw "missing bench artifact: $p" }
}

# fixture table: label / cpy / dat / jsonl
$fx = @(
  @{ n = "wide-5k"; cpy = "bench/wide.cpy"; dat = "bench/wide_5k.dat"; json = "bench/wide_5k.jsonl" },
  @{ n = "deep-2k"; cpy = "bench/deep.cpy"; dat = "bench/deep_2k.dat"; json = "bench/deep_2k.jsonl" },
  @{ n = "maxgap"; cpy = "bench/maxgap.cpy"; dat = "bench/maxgap.dat"; json = "bench/maxgap_20.jsonl" },
  @{ n = "n2000"; cpy = "bench/n2000.cpy"; dat = "bench/n2000.dat"; json = "bench/n2000_10.jsonl" }
)

function Run-Bench([string]$art, [hashtable]$f) {
  $cliArgs = @("$ROOT/$($f.cpy)", "$ROOT/$($f.dat)", "$ROOT/$($f.json)", "$Reps")
  $raw = & moonrun $art @cliArgs 2>&1
  $map = @{}
  foreach ($line in $raw) {
    if ($line -match '^([a-z+_ ()]+): best ([0-9.]+) ms') {
      $map[$Matches[1].Trim()] = [double]$Matches[2]
    }
  }
  $map
}

$rows = @()
foreach ($f in $fx) {
  Write-Host "--- $($f.n) ---"
  Set-Location $ROOT
  $before = Run-Bench $baseBench $f
  $after = Run-Bench $curBench $f
  foreach ($k in ($before.Keys | Sort-Object)) {
    if (-not $after.ContainsKey($k)) { continue }
    $b = $before[$k]; $a = $after[$k]
    $ratio = if ($a -gt 0) { $b / $a } else { 0 }
    $rows += [pscustomobject]@{
      fixture = $f.n; path = $k
      before_ms = [math]::Round($b, 3); after_ms = [math]::Round($a, 3)
      ratio = [math]::Round($ratio, 2)
    }
    Write-Host ("  {0,-18} {1,10:N3} -> {2,10:N3}  x{3,7:N2}" -f $k, $b, $a, $ratio)
  }
}

$rows | ConvertTo-Json -Depth 4 | Set-Content -Path "$ROOT/$Out" -Encoding utf8
Write-Host "`nwrote $Out"
$rows | Format-Table -AutoSize | Out-String | Write-Host