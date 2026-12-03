# golden.ps1 — capture byte-exact CLI output for every fixture and subcommand.
#
# Any optimisation in this repo must leave these files byte-identical. `-Check`
# re-runs the CLI and diffs against the captured set, so "behaviour unchanged"
# is a hash comparison rather than a claim.
param(
  [switch]$Check,
  [string]$Dir = "bench/golden",
  [string]$Backend = "wasm"
)

$ErrorActionPreference = "Stop"
$env:MOON_HOME = "D:\code\moonbit\audit\toolchain\1.0.0-rc1"
$env:Path = "$env:MOON_HOME\bin;" + $env:Path
Set-Location (Split-Path -Parent $PSScriptRoot)

switch ($Backend) {
  "wasm"    { $exe = "moonrun"; $arg = "_build\wasm\release\build\cmd\copybook\copybook.wasm" }
  "wasm-gc" { $exe = "moonrun"; $arg = "_build\wasm-gc\release\build\cmd\copybook\copybook.wasm" }
  "js"      { $exe = "node";    $arg = "_build\js\release\build\cmd\copybook\copybook.js" }
  default   { throw "unknown backend $Backend" }
}

if (-not $Check) { New-Item -ItemType Directory -Force -Path $Dir | Out-Null }

$cases = @(
  @{ n = "layout-customer";  a = @("layout", "--copybook", "examples/customer.cpy") },
  @{ n = "layout-order";     a = @("layout", "--copybook", "examples/order.cpy") },
  @{ n = "layout-fidelity";  a = @("layout", "--copybook", "examples/fidelity.cpy") },
  @{ n = "layout-redefines"; a = @("layout", "--copybook", "examples/redefines.cpy") },
  @{ n = "layout-wide";      a = @("layout", "--copybook", "bench/wide.cpy") },
  @{ n = "layout-deep";      a = @("layout", "--copybook", "bench/deep.cpy") },
  @{ n = "decode-customer";  a = @("decode", "--copybook", "examples/customer.cpy", "--data", "examples/customer.dat") },
  @{ n = "decode-order";     a = @("decode", "--copybook", "examples/order.cpy", "--data", "examples/order.dat") },
  @{ n = "decode-fidelity";  a = @("decode", "--copybook", "examples/fidelity.cpy", "--data", "examples/fidelity.dat") },
  @{ n = "decode-redefines"; a = @("decode", "--copybook", "examples/redefines.cpy", "--data", "examples/redefines.dat") },
  @{ n = "decode-wide-500";  a = @("decode", "--copybook", "bench/wide.cpy", "--data", "bench/wide_500.dat") },
  @{ n = "decode-deep-200";  a = @("decode", "--copybook", "bench/deep.cpy", "--data", "bench/deep_200.dat") },
  @{ n = "table-customer";   a = @("decode", "--copybook", "examples/customer.cpy", "--data", "examples/customer.dat", "--format", "table") },
  @{ n = "table-wide-500";   a = @("decode", "--copybook", "bench/wide.cpy", "--data", "bench/wide_500.dat", "--format", "table") },
  @{ n = "verify-customer";  a = @("verify", "--copybook", "examples/customer.cpy", "--data", "examples/customer.dat") },
  @{ n = "verify-order";     a = @("verify", "--copybook", "examples/order.cpy", "--data", "examples/order.dat") },
  @{ n = "verify-wide-500";  a = @("verify", "--copybook", "bench/wide.cpy", "--data", "bench/wide_500.dat") },
  @{ n = "verify-deep-200";  a = @("verify", "--copybook", "bench/deep.cpy", "--data", "bench/deep_200.dat") },
  @{ n = "encode-customer";  a = @("encode", "--copybook", "examples/customer.cpy", "--json", "bench/golden/rt-customer.jsonl", "--out", "bench/_g_customer.dat") },
  @{ n = "encode-wide-500";  a = @("encode", "--copybook", "bench/wide.cpy", "--json", "bench/golden/rt-wide-500.jsonl", "--out", "bench/_g_wide.dat") },
  @{ n = "encode-deep-200";  a = @("encode", "--copybook", "bench/deep.cpy", "--json", "bench/golden/rt-deep-200.jsonl", "--out", "bench/_g_deep.dat") }
)

# Round-trip inputs: the pure JSONL stdout of decode, written without the exit
# marker so `encode` can consume it. Captured first, compared like the rest.
$rtInputs = @(
  @{ n = "rt-customer";  cpy = "examples/customer.cpy"; dat = "examples/customer.dat" },
  @{ n = "rt-wide-500";  cpy = "bench/wide.cpy";        dat = "bench/wide_500.dat" },
  @{ n = "rt-deep-200";  cpy = "bench/deep.cpy";        dat = "bench/deep_200.dat" }
)


$fail = 0

# Round-trip inputs first: `encode` cases consume them.
foreach ($r in $rtInputs) {
  $target = Join-Path $Dir ($r.n + ".jsonl")
  $tmp = Join-Path $env:TEMP ("gold_" + $r.n + ".jsonl")
  & $exe $arg decode --copybook $r.cpy --data $r.dat 2>$null | Out-File -FilePath $tmp -Encoding utf8
  if ($Check) {
    if (-not (Test-Path $target)) { Write-Host "MISSING $($r.n)"; $fail++; continue }
    if ((Get-Content $tmp -Raw) -ne (Get-Content $target -Raw)) {
      Write-Host "DIFF    $($r.n) (roundtrip input)"; $fail++
    } else { Write-Host "ok      $($r.n) (roundtrip input)" }
  } else {
    Move-Item -Force $tmp $target
    Write-Host "captured $($r.n) (roundtrip input)"
  }
}

foreach ($c in $cases) {
  $target = Join-Path $Dir ($c.n + ".txt")
  $tmp = Join-Path $env:TEMP ("gold_" + $c.n + ".txt")
  # 2>&1 merged: the CLI's diagnostics (verify conclusion, encode summary) are
  # part of its observable behaviour and must not drift either.
  & $exe $arg @($c.a) 2>&1 | Out-File -FilePath $tmp -Encoding utf8
  $code = $LASTEXITCODE
  Add-Content -Path $tmp -Value "[exit $code]"

  if ($Check) {
    if (-not (Test-Path $target)) { Write-Host "MISSING $($c.n)"; $fail++; continue }
    $a = Get-Content $tmp -Raw
    $b = Get-Content $target -Raw
    if ($a -ne $b) {
      Write-Host "DIFF    $($c.n)"
      $fail++
    } else {
      Write-Host "ok      $($c.n)"
    }
  } else {
    Move-Item -Force $tmp $target
    Write-Host "captured $($c.n)  [exit $code]"
  }
}
# the encode cases write .dat files: hash them too
if (-not $Check) {
  foreach ($f in "bench/_g_customer.dat", "bench/_g_wide.dat", "bench/_g_deep.dat") {
    if (Test-Path $f) {
      $h = (Get-FileHash $f -Algorithm SHA256).Hash
      Set-Content -Path (Join-Path $Dir ((Split-Path -Leaf $f) + ".sha256")) -Value $h
      Write-Host "hash     $f  $h"
    }
  }
}
if ($Check) {
  Write-Host "`nfailures: $fail"
  if ($fail -gt 0) { exit 1 }
}
