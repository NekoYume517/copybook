"""Show the inclusive/self breakdown of the subtree under a named function."""

import json
import sys
from collections import defaultdict


def main() -> None:
    path = sys.argv[1]
    target = sys.argv[2]
    with open(path, encoding="utf-8") as f:
        prof = json.load(f)

    nodes = {n["id"]: n for n in prof["nodes"]}
    children = {n["id"]: n.get("children", []) for n in prof["nodes"]}

    def name_of(nid):
        cf = nodes[nid]["callFrame"]
        return cf.get("functionName") or "(anon)"

    self_us = defaultdict(int)
    total = 0
    for sample, delta in zip(prof["samples"], prof["timeDeltas"]):
        self_us[sample] += delta
        total += delta

    # find the target node(s)
    roots = [nid for nid in nodes if target in name_of(nid)]
    if not roots:
        print(f"no node matching {target!r}")
        return

    # inclusive time per subtree root
    def subtree_self(root):
        acc = 0
        stack = [root]
        seen = set()
        while stack:
            cur = stack.pop()
            if cur in seen:
                continue
            seen.add(cur)
            acc += self_us.get(cur, 0)
            stack.extend(children.get(cur, []))
        return acc

    root = max(roots, key=subtree_self)
    print(f"target {name_of(root)}: inclusive {subtree_self(root)/1000:.1f} ms of {total/1000:.1f} ms")

    # children breakdown (one level, aggregating same-name children)
    agg = defaultdict(lambda: [0, 0])  # name -> [inclusive, self]
    for c in children.get(root, []):
        agg[name_of(c)][0] += subtree_self(c)
        agg[name_of(c)][1] += self_us.get(c, 0)
    print(f"{'inclusive':>12} {'self':>10}  name")
    for name, (inc, slf) in sorted(agg.items(), key=lambda kv: -kv[1][0]):
        print(f"{inc/1000:12.1f} {slf/1000:10.1f}  {name}")
    print(f"{self_us.get(root,0)/1000:12.1f}  <- self of {name_of(root)}")


if __name__ == "__main__":
    main()
