"""Summarise a V8 .cpuprofile: self time and inclusive time per function.

Inclusive time = self + everything called from it. Computed by building the
call tree from parent->child edges and propagating each node's self time up to
the root.
"""

import json
import sys
from collections import defaultdict


def main() -> None:
    path = sys.argv[1]
    topn = int(sys.argv[2]) if len(sys.argv) > 2 else 30
    with open(path, encoding="utf-8") as f:
        prof = json.load(f)

    nodes = {n["id"]: n for n in prof["nodes"]}
    parent = {}
    for n in prof["nodes"]:
        for c in n.get("children", []):
            parent[c] = n["id"]

    self_us = defaultdict(int)
    total = 0
    for sample, delta in zip(prof["samples"], prof["timeDeltas"]):
        self_us[sample] += delta
        total += delta

    def key_of(nid):
        cf = nodes[nid]["callFrame"]
        name = cf.get("functionName") or "(anon)"
        url = cf.get("url", "")
        short = url.rsplit("/", 1)[-1] if url else ""
        return f"{name} @ {short}:{cf.get('lineNumber', -1)}"

    incl_us = defaultdict(int)
    for nid, us in self_us.items():
        seen = set()
        cur = nid
        while cur is not None:
            k = key_of(cur)
            if k not in seen:
                incl_us[k] += us
                seen.add(k)
            cur = parent.get(cur)

    print(f"total sampled: {total/1000:.1f} ms")
    print("\n--- inclusive ---")
    for k, us in sorted(incl_us.items(), key=lambda kv: -kv[1])[:topn]:
        if us < total * 0.005:
            continue
        print(f"{us/1000:10.2f} ms  {100.0*us/total:5.1f}%  {k}")

    print("\n--- self ---")
    self_key = defaultdict(int)
    for nid, us in self_us.items():
        self_key[key_of(nid)] += us
    for k, us in sorted(self_key.items(), key=lambda kv: -kv[1])[:topn]:
        if us < total * 0.005:
            continue
        print(f"{us/1000:10.2f} ms  {100.0*us/total:5.1f}%  {k}")


if __name__ == "__main__":
    main()
