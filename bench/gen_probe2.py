"""More probe shapes: redefine chains, SYNC-heavy, FILLER gaps."""

import sys


def redefine_chain(n: int) -> str:
    lines = ["01  CHAIN-REC.", "    05  V00000 PIC X(8)."]
    for i in range(1, n + 1):
        lines.append(f"    05  V{i:05d} REDEFINES V{i-1:05d} PIC X(8).")
    return "\n".join(lines) + "\n"


def sync_fields(n: int) -> str:
    lines = ["01  SYNC-REC."]
    for i in range(n):
        lines.append(f"    05  S{i:05d} PIC S9(4) COMP SYNC.")
    return "\n".join(lines) + "\n"


def sync_groups(n: int) -> str:
    """Every group declares SYNC but contains no basic item -> the O(A*F) path."""
    lines = ["01  SYNCG-REC."]
    for i in range(n):
        lines.append(f"    05  G{i:05d} SYNC.")
        lines.append(f"        10  G{i:05d}A PIC X(2).")
    return "\n".join(lines) + "\n"


def filler_gap(n: int) -> str:
    return f"""01  GAP-REC.
    05  A PIC X(2).
    05  FILLER PIC X({n}).
    05  B PIC X(2).
"""


def main() -> None:
    kind = sys.argv[1]
    n = int(sys.argv[2])
    if kind == "chain":
        sys.stdout.write(redefine_chain(n))
    elif kind == "sync":
        sys.stdout.write(sync_fields(n))
    elif kind == "syncgroup":
        sys.stdout.write(sync_groups(n))
    elif kind == "gap":
        sys.stdout.write(filler_gap(n))
    else:
        raise SystemExit(f"unknown kind {kind}")


if __name__ == "__main__":
    main()
