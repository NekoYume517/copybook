"""Probe copybooks of growing shape to expose superlinear behaviour."""

import sys


def occurs_group(n: int) -> str:
    return f"""01  OCCURS-REC.
    05  HEAD PIC X(8).
    05  TBL OCCURS {n} TIMES.
        10  T-KEY  PIC X(4).
        10  T-AMT  PIC S9(5)V99 COMP-3.
    05  FOOT PIC X(4).
"""


def many_fields(n: int) -> str:
    lines = ["01  WIDE-REC."]
    for i in range(n):
        lines.append(f"    05  F{i:05d} PIC S9(7)V99 COMP-3.")
    return "\n".join(lines) + "\n"


def many_redefines(n: int) -> str:
    lines = ["01  REDEF-REC.", "    05  BASE-FLD PIC X(8)."]
    for i in range(n):
        lines.append(f"    05  V{i:05d} REDEFINES BASE-FLD PIC X(8).")
    return "\n".join(lines) + "\n"


def nested_occurs(a: int, b: int) -> str:
    return f"""01  NEST-REC.
    05  OUTER OCCURS {a} TIMES.
        10  O-KEY PIC X(3).
        10  INNER OCCURS {b} TIMES.
            15  I-VAL PIC S9(5) COMP.
"""


def main() -> None:
    kind = sys.argv[1]
    n = int(sys.argv[2])
    if kind == "occurs":
        sys.stdout.write(occurs_group(n))
    elif kind == "fields":
        sys.stdout.write(many_fields(n))
    elif kind == "redefines":
        sys.stdout.write(many_redefines(n))
    elif kind == "nested":
        sys.stdout.write(nested_occurs(n, n))
    else:
        raise SystemExit(f"unknown kind {kind}")


if __name__ == "__main__":
    main()
