# measure.ps1 — stable per-path wall clock for the CLI, best-of-N.
#
# One path per line: backend / command / fixture / best ms / median ms.
# "best" is the number to compare across changes: it is the least
# interference-contaminated sample on a shared machine.
param(
  [string[]]$Backends = @("wasm"),
  [string[]]$Commands = @("layout", "decode", "encode", "verify"),
  [int]$Reps = 5,
  [string]$Out = ""
)

$ErrorActionPreference = "Stop"
$env:MOON_HOME = "D:\code\moonbit\audit\toolchain\1.0.0-rc1"
$env:Path = "$env:MOON_HOME\bin;" + $env:Path
Set-Location (Split-Path -Parent $PSScriptRoot)

$fixtures = @(
  @{ n = "wide"; cpy = "bench/wide.cpy"; dat = "bench/wide_5k.dat"; json = "bench/wide_5k.jsonl" },
  @{ n = "deep"; cpy = "bench/deep.cpy"; dat = "bench/deep_2k.dat"; json = "bench/deep_2k.jsonl" },
  @{ n = "holes"; cpy = "bench/p_many.cpy"; dat = ""; json = "bench/many_500.jsonl" }
)

$rows = @()
foreach ($b in $Backends) {
  switch ($b) {
    "wasm"    { $exe = "moonrun"; $art = "_build\wasm\release\build\cmd\copybook\copybook.wasm" }
    "wasm-gc" { $exe = "moonrun"; $art = "_build\wasm-gc\release\build\cmd\copybook\copybook.wasm" }
    "js"      { $exe = "node";    $art = "_build\js\release\build\cmd\copybook\copybook.js" }
    default   { throw "unknown backend $b" }
  }
  # startup cost (pure process boot + module load)
  $st = @()
  for ($i = 0; $i -lt $Reps; $i++) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    & $exe $art help 2>&1 | Out-Null
    $sw.Stop(); $st += $sw.Elapsed.TotalMilliseconds
  }
  $stS = $st | Sort-Object
  $rows += [pscustomobject]@{ backend = $b; cmd = "startup"; fx = "-"; best = [math]::Round($stS[0], 1); med = [math]::Round($stS[[int]($stS.Count / 2)], 1) }

  foreach ($fx in $fixtures) {
    if (-not (Test-Path $fx.cpy)) { continue }
    foreach ($cmd in $Commands) {
      $a = switch ($cmd) {
        "layout" { @("layout", "--copybook", $fx.cpy) }
        "decode" { if ($fx.dat) { @("decode", "--copybook", $fx.cpy, "--data", $fx.dat) } else { $null } }
        "encode" { if ($fx.json) { @("encode", "--copybook", $fx.cpy, "--json", $fx.json, "--out", "bench/_m.dat") } else { $null } }
        "verify" { if ($fx.dat) { @("verify", "--copybook", $fx.cpy, "--data", $fx.dat) } else { $null } }
      }
      if ($null -eq $a) { continue }
      $ts = @()
      for ($i = 0; $i -lt $Reps; $i++) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        & $exe $art @a 2>&1 | Out-Null
        $sw.Stop(); $ts += $sw.Elapsed.TotalMilliseconds
      }
      $s = $ts | Sort-Object
      $best = [math]::Round($s[0], 1)
      $med = [math]::Round($s[[int]($s.Count / 2)], 1)
      $rows += [pscustomobject]@{ backend = $b; cmd = $cmd; fx = $fx.n; best = $best; med = $med }
      Write-Host ("{0,-8} {1,-8} {2,-6} best {3,9:N1} ms  med {4,9:N1} ms" -f $b, $cmd, $fx.n, $best, $med)
    }
  }
}
if ($Out) {
  $rows | ConvertTo-Json -Depth 4 | Set-Content -Path $Out -Encoding utf8
  Write-Host "`nwrote $Out"
}
$rows | Format-Table -AutoSize | Out-String | Write-Host
