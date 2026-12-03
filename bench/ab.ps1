# ab.ps1 — honest per-path before/after wall clock, same input, same machine.
#
# BASELINE is a separate worktree built from HEAD (untouched source).
# CURRENT is this checkout. Both are release wasm artifacts driven by moonrun,
# so the only difference is the source under test.
#
# Reported per path: best-of-N milliseconds for each side, the ratio, and the
# absolute delta. "best" is used because it is the least contaminated sample on
# a machine that also runs the editor, the browser and the other agent.
param(
  [int]$Reps = 5,
  [string]$Out = "bench/results-ab.json"
)

$ErrorActionPreference = "Stop"
$env:MOON_HOME = "D:\code\moonbit\audit\toolchain\1.0.0-rc1"
$env:Path = "$env:MOON_HOME\bin;" + $env:Path
$ROOT = "D:\code\moonbit\copybook"
$BASE = "D:\code\moonbit\_copybook_baseline"
Set-Location $ROOT

$baseWasm = "$BASE\_build\wasm\release\build\cmd\copybook\copybook.wasm"
$curWasm = "$ROOT\_build\wasm\release\build\cmd\copybook\copybook.wasm"
if (-not (Test-Path $baseWasm)) { throw "baseline binary missing: $baseWasm" }
if (-not (Test-Path $curWasm)) { throw "current binary missing: $curWasm" }

# path table: name / argv (paths are absolute so both sides read the same bytes)
$R = $ROOT
$paths = @(
  @{ n = "layout-examples-customer"; a = @("layout", "--copybook", "$R/examples/customer.cpy") },
  @{ n = "layout-wide";             a = @("layout", "--copybook", "$R/bench/wide.cpy") },
  @{ n = "layout-deep";             a = @("layout", "--copybook", "$R/bench/deep.cpy") },
  @{ n = "decode-customer";         a = @("decode", "--copybook", "$R/examples/customer.cpy", "--data", "$R/examples/customer.dat") },
  @{ n = "decode-redefines";        a = @("decode", "--copybook", "$R/examples/redefines.cpy", "--data", "$R/examples/redefines.dat") },
  @{ n = "decode-wide-5k";          a = @("decode", "--copybook", "$R/bench/wide.cpy", "--data", "$R/bench/wide_5k.dat") },
  @{ n = "decode-deep-2k";          a = @("decode", "--copybook", "$R/bench/deep.cpy", "--data", "$R/bench/deep_2k.dat") },
  @{ n = "table-wide-5k";           a = @("decode", "--copybook", "$R/bench/wide.cpy", "--data", "$R/bench/wide_5k.dat", "--format", "table") },
  @{ n = "encode-wide-5k";          a = @("encode", "--copybook", "$R/bench/wide.cpy", "--json", "$R/bench/wide_5k.jsonl", "--out", "$R/bench/_ab.dat") },
  @{ n = "encode-deep-2k";          a = @("encode", "--copybook", "$R/bench/deep.cpy", "--json", "$R/bench/deep_2k.jsonl", "--out", "$R/bench/_ab.dat") },
  @{ n = "verify-wide-5k";          a = @("verify", "--copybook", "$R/bench/wide.cpy", "--data", "$R/bench/wide_5k.dat") },
  @{ n = "verify-deep-2k";          a = @("verify", "--copybook", "$R/bench/deep.cpy", "--data", "$R/bench/deep_2k.dat") },
  @{ n = "encode-holes-40x500";     a = @("encode", "--copybook", "$R/bench/p_many.cpy", "--json", "$R/bench/many_500.jsonl", "--out", "$R/bench/_ab.dat") },
  @{ n = "encode-biggap-20";        a = @("encode", "--copybook", "$R/bench/biggap.cpy", "--json", "$R/bench/biggap_20.jsonl", "--out", "$R/bench/_ab.dat") },
  @{ n = "layout-redefchain-4000";  a = @("layout", "--copybook", "$R/bench/p_chain4k.cpy") },
  @{ n = "layout-redefchain-16000"; a = @("layout", "--copybook", "$R/bench/p_chain16k.cpy") }
)

function Best-Ms([string]$art, [string[]]$argv, [int]$reps) {
  $times = @()
  for ($i = 0; $i -lt $reps; $i++) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    & moonrun $art @argv 2>&1 | Out-Null
    $sw.Stop()
    $times += $sw.Elapsed.TotalMilliseconds
  }
  ($times | Sort-Object)[0]
}

$rows = @()
foreach ($p in $paths) {
  if ($p.a -contains "$R/bench/p_chain4k.cpy" -and -not (Test-Path "$R/bench/p_chain4k.cpy")) { continue }
  if ($p.a -contains "$R/bench/p_chain16k.cpy" -and -not (Test-Path "$R/bench/p_chain16k.cpy")) { continue }
  $b = Best-Ms $baseWasm $p.a $Reps
  $c = Best-Ms $curWasm $p.a $Reps
  $ratio = if ($c -gt 0) { $b / $c } else { 0 }
  $rows += [pscustomobject]@{
    path   = $p.n
    before = [math]::Round($b, 1)
    after  = [math]::Round($c, 1)
    ratio  = [math]::Round($ratio, 2)
    delta  = [math]::Round($b - $c, 1)
  }
  Write-Host ("{0,-26} before {1,9:N1}  after {2,9:N1}  x{3,6:N2}" -f $p.n, $b, $c, $ratio)
}

$rows | ConvertTo-Json -Depth 4 | Set-Content -Path $Out -Encoding utf8
Write-Host "`nwrote $Out"
$rows | Format-Table -AutoSize | Out-String | Write-Host
