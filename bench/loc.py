"""Consistent line accounting for the DELETED report.

Counts, for both the pristine HEAD worktree and this checkout, with the SAME
file classification applied to both sides:

  src non-test   src/*.mbt           minus *_test.mbt
  src test       src/*_test.mbt
  cmd non-test   cmd/**/*.mbt        minus *_wbtest.mbt
  cmd test       cmd/**/*_wbtest.mbt
  md             **/*.md (tracked docs only; bench/ excluded)

The Lead's published baseline (src 10688 + cmd 3921 = CODE 14609) does not
reproduce under this split: cmd/copybook's two non-test files are 1276 lines,
and 3921 is what you get only if the *_wbtest.mbt files are counted as
non-test. Both numbers are reported so the discrepancy is visible instead of
silently reconciled.
"""

import os
from pathlib import Path

ROOT = Path(r"D:\code\moonbit\copybook")
BASE = Path(r"D:\code\moonbit\_copybook_baseline")


def classify(p: Path, root: Path):
    rel = p.relative_to(root)
    name = p.name
    is_test = name.endswith("_test.mbt") or name.endswith("_wbtest.mbt")
    if rel.parts[0] == "src":
        return ("src test" if is_test else "src non-test")
    if rel.parts[0] == "cmd":
        return ("cmd test" if is_test else "cmd non-test")
    return None


def count(root: Path):
    out = {}
    for top in ("src", "cmd"):
        d = root / top
        if not d.exists():
            continue
        for p in sorted(d.rglob("*.mbt")):
            k = classify(p, root)
            if k is None:
                continue
            n = len(p.read_text(encoding="utf-8", errors="replace").splitlines())
            out[k] = out.get(k, 0) + n
    md = 0
    for p in sorted(root.rglob("*.md")):
        if "bench" in p.parts or "_build" in p.parts or ".mooncakes" in p.parts:
            continue
        md += len(p.read_text(encoding="utf-8", errors="replace").splitlines())
    out["md"] = md
    out["CODE"] = out.get("src non-test", 0) + out.get("cmd non-test", 0)
    return out


def main() -> None:
    b = count(BASE)
    a = count(ROOT)
    keys = ["src non-test", "src test", "cmd non-test", "cmd test", "CODE", "md"]
    print(f"{'':14} {'HEAD':>8} {'now':>8} {'delta':>8}")
    for k in keys:
        vb, va = b.get(k, 0), a.get(k, 0)
        print(f"{k:14} {vb:8} {va:8} {va - vb:+8}")
    print()
    print("Lead's published baseline: src non-test 10688, src test 16412,")
    print("cmd non-test 3921, cmd test 0, md 1622, CODE 14609.")
    print("cmd/copybook has exactly two non-test files (main.mbt, utf8_input.mbt),")
    print("so 3921 only reproduces if *_wbtest.mbt is counted as non-test.")


if __name__ == "__main__":
    main()