"""Apply a precise textual edit, printing the exact anchor match count."""

import sys


def apply(path: str, old: str, new: str, expect: int = 1) -> None:
    with open(path, encoding="utf-8") as f:
        s = f.read()
    n = s.count(old)
    if n != expect:
        raise SystemExit(f"{path}: anchor matched {n} times, expected {expect}\n{old[:200]!r}")
    s = s.replace(old, new)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(s)
    print(f"patched {path} ({len(new) - len(old):+d} chars)")


if __name__ == "__main__":
    import json

    spec = json.load(open(sys.argv[1], encoding="utf-8"))
    for e in spec:
        apply(e["path"], e["old"], e["new"], e.get("expect", 1))
