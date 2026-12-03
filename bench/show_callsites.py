"""Print the callsite table for src/ declarations (sorted by prod refs)."""

import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
rows = json.loads((ROOT / "bench" / "callsites.json").read_text(encoding="utf-8"))
for r in rows:
    if not r["file"].startswith("src"):
        continue
    mbti = "MBTI" if r["in_mbti"] else "    "
    print(
        f"{r['prod_refs']:4} {r['test_refs']:4} {r['bench_refs']:3} {mbti} "
        f"{r['file']}:{r['line']:<5} {r['kind']:6} {r['name']}"
    )
