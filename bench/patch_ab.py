"""Rename the shadowed $args automatic variable in ab-final.ps1."""

P = "bench/ab-final.ps1"

OLD = """  $args = @("$ROOT/$($f.cpy)", "$ROOT/$($f.dat)", "$ROOT/$($f.json)", "$Reps")
  $raw = & moonrun $art @args 2>&1"""

NEW = """  $cliArgs = @("$ROOT/$($f.cpy)", "$ROOT/$($f.dat)", "$ROOT/$($f.json)", "$Reps")
  $raw = & moonrun $art @cliArgs 2>&1"""

with open(P, encoding="utf-8") as f:
    s = f.read()
assert s.count(OLD) == 1, s.count(OLD)
s = s.replace(OLD, NEW)
with open(P, "w", encoding="utf-8", newline="\n") as f:
    f.write(s)
print("patched", P)