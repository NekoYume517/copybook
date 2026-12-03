"""Regenerate every bench fixture used by the SPEED numbers, deterministically.

Run from the repo root:  python bench/gen_fixtures.py

Everything it writes is derived: copybooks, the JSONL rows, and (via the CLI's
own `encode`) the fixed-length .dat files. So a clean checkout plus this script
plus `encode` reproduces the measurements exactly — no opaque binaries in the
tree.

The `.dat` files are produced by the tool itself because a fixture the tool
cannot decode is not a fixture. A note on the shapes:

  wide     70 leaves, 422 B/record — COMP-3, COMP, zoned, OCCURS 10, REDEFINES,
           NATIONAL, EDITED. The "normal" record.
  deep     700 B/record, OCCURS 3 x 4 x 5 nested — 361 leaves.
  holes    40 FILLER holes of 50 B each, 2004 B/record — exercises the
           __filler_hex / __filler_gap carrier.
  biggap   300 fields + 300 FILLER holes of 100 B — many intervals.
  maxgap   300 fields + 300 FILLER holes of 400 B — many large intervals.
  n2000    2000 fields + 2000 FILLER holes of 24 B — the hole-count stress.
  chain    a REDEFINES chain V1->V0, V2->V1, ... (the quadratic shape).
"""

import json
import os
import random
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BENCH = os.path.join(ROOT, "bench")
CLI = os.path.join(
    ROOT, "_build", "wasm", "release", "build", "cmd", "copybook", "copybook.wasm"
)


def write(name: str, text: str) -> str:
    p = os.path.join(BENCH, name)
    with open(p, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    return p


def write_jsonl(name: str, rows) -> str:
    p = os.path.join(BENCH, name)
    with open(p, "w", encoding="utf-8", newline="\n") as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False))
            f.write("\n")
    return p


# --------------------------------------------------------------------------
# wide.cpy / deep.cpy live in the tree already (hand-written): keep them.
# --------------------------------------------------------------------------

WIDE_CPY = """01  BENCH-RECORD.
    05  REC-KEY.
        10  BRANCH          PIC 9(5).
        10  ACCT            PIC 9(9).
        10  SEQ-NO          PIC S9(6) COMP.
    05  CUST-NAME           PIC X(30).
    05  ADDR.
        10  LINE1           PIC X(40).
        10  CITY            PIC X(20).
        10  STATE-CD        PIC X(2).
        10  ZIP             PIC 9(9).
    05  BALANCE             PIC S9(9)V99 COMP-3.
    05  CREDIT-LIMIT        PIC S9(7)V99 COMP-3.
    05  RATE                PIC S9(3)V9(6) COMP-3.
    05  OPEN-DT             PIC 9(8).
    05  STATUS-CD           PIC X(1).
    05  FLAGS.
        10  FL-ACTIVE       PIC X(1).
        10  FL-VIP          PIC X(1).
        10  FL-DELQ         PIC X(1).
        10  FL-FRAUD        PIC X(1).
        10  FL-PAPER        PIC X(1).
        10  FL-EMAIL        PIC X(1).
        10  FL-SMS          PIC X(1).
        10  FL-RESERVED     PIC X(1).
    05  COUNTERS.
        10  CNT-TXNS        PIC S9(9) COMP.
        10  CNT-DISPUTES    PIC S9(4) COMP.
        10  CNT-CALLS       PIC S9(9) COMP.
    05  AMTS OCCURS 10 TIMES.
        10  AMT-TYPE        PIC X(2).
        10  AMT-VAL         PIC S9(7)V99 COMP-3.
        10  AMT-QTY         PIC S9(4) COMP.
        10  AMT-DESC        PIC X(12).
    05  NATIONAL-NAME       PIC N(10).
    05  EDITED-AMT          PIC ZZ,ZZ9.99.
    05  ALT-KEY REDEFINES REC-KEY.
        10  ALT-RAW         PIC X(18).
    05  TRAILER.
        10  TL-COUNT        PIC S9(5) COMP.
        10  TL-HASH         PIC X(8).
        10  TL-ZONED        PIC S9(7)V99.
"""

DEEP_CPY = """01  DEEP-RECORD.
    05  HEAD.
        10  REC-ID          PIC 9(10).
        10  REC-LEN         PIC S9(4) COMP.
    05  L1 OCCURS 3 TIMES.
        10  L1-CD           PIC X(2).
        10  L1-AMT          PIC S9(7)V99 COMP-3.
        10  L2 OCCURS 4 TIMES.
            15  L2-CD       PIC X(3).
            15  L2-QTY      PIC S9(4) COMP.
            15  L3 OCCURS 5 TIMES.
                20  L3-TXT  PIC X(6).
                20  L3-NUM  PIC S9(5)V99 COMP-3.
    05  FOOT.
        10  FT-TOTAL        PIC S9(9)V99 COMP-3.
        10  FT-FLAG         PIC X(1).
"""


def wide_row(i: int, rnd: random.Random) -> dict:
    r = {}
    r["BENCH-RECORD.REC-KEY.BRANCH"] = f"{i % 100000:05d}"
    r["BENCH-RECORD.REC-KEY.ACCT"] = f"{(i * 7919) % 1000000000:09d}"
    r["BENCH-RECORD.REC-KEY.SEQ-NO"] = rnd.randint(-999999, 999999)
    r["BENCH-RECORD.CUST-NAME"] = f"CUSTOMER {i:08d} OF {i * 3 % 997:03d}"
    r["BENCH-RECORD.ADDR.LINE1"] = f"{i} ELM STREET APT {i % 40}"
    r["BENCH-RECORD.ADDR.CITY"] = f"CITY{i % 500:03d}"
    r["BENCH-RECORD.ADDR.STATE-CD"] = "NY"
    r["BENCH-RECORD.ADDR.ZIP"] = f"{(i * 31) % 1000000000:09d}"
    r["BENCH-RECORD.BALANCE"] = f"{rnd.randint(-99999999999, 99999999999) / 100:.2f}"
    r["BENCH-RECORD.CREDIT-LIMIT"] = f"{rnd.randint(0, 999999999) / 100:.2f}"
    r["BENCH-RECORD.RATE"] = f"{rnd.randint(0, 999999999) / 1000000:.6f}"
    r["BENCH-RECORD.OPEN-DT"] = f"{(i * 13) % 100000000:08d}"
    r["BENCH-RECORD.STATUS-CD"] = "ABCDEFGH"[i % 8]
    r["BENCH-RECORD.FLAGS.FL-ACTIVE"] = "Y"
    r["BENCH-RECORD.FLAGS.FL-VIP"] = "N"
    r["BENCH-RECORD.FLAGS.FL-DELQ"] = "Y" if i % 7 == 0 else "N"
    r["BENCH-RECORD.FLAGS.FL-FRAUD"] = "N"
    r["BENCH-RECORD.FLAGS.FL-PAPER"] = "Y"
    r["BENCH-RECORD.FLAGS.FL-EMAIL"] = "Y"
    r["BENCH-RECORD.FLAGS.FL-SMS"] = "N"
    r["BENCH-RECORD.FLAGS.FL-RESERVED"] = " "
    r["BENCH-RECORD.COUNTERS.CNT-TXNS"] = rnd.randint(0, 999999999)
    r["BENCH-RECORD.COUNTERS.CNT-DISPUTES"] = rnd.randint(0, 9999)
    r["BENCH-RECORD.COUNTERS.CNT-CALLS"] = rnd.randint(0, 999999999)
    for k in range(1, 11):
        r[f"BENCH-RECORD.AMTS.AMT-TYPE({k})"] = "AB"
        r[f"BENCH-RECORD.AMTS.AMT-VAL({k})"] = f"{rnd.randint(0, 999999999) / 100:.2f}"
        r[f"BENCH-RECORD.AMTS.AMT-QTY({k})"] = rnd.randint(0, 9999)
        r[f"BENCH-RECORD.AMTS.AMT-DESC({k})"] = f"DESC{k:02d}X{i % 100:02d}"
    r["BENCH-RECORD.NATIONAL-NAME"] = f"NAME{i % 10000:04d}"
    r["BENCH-RECORD.EDITED-AMT"] = f"{rnd.randint(0, 9999999) / 100:.2f}"
    r["BENCH-RECORD.ALT-KEY.ALT-RAW"] = None
    r["BENCH-RECORD.TRAILER.TL-COUNT"] = rnd.randint(0, 99999)
    r["BENCH-RECORD.TRAILER.TL-HASH"] = f"H{i % 10000000:07d}"
    r["BENCH-RECORD.TRAILER.TL-ZONED"] = f"{rnd.randint(-99999999, 99999999) / 100:.2f}"
    return r


def deep_row(i: int, rnd: random.Random) -> dict:
    r = {}
    r["DEEP-RECORD.HEAD.REC-ID"] = f"{i:010d}"
    r["DEEP-RECORD.HEAD.REC-LEN"] = 700
    for a in range(1, 4):
        r[f"DEEP-RECORD.L1.L1-CD({a})"] = f"{a:02d}"
        r[f"DEEP-RECORD.L1.L1-AMT({a})"] = f"{rnd.randint(0, 999999999) / 100:.2f}"
        for b in range(1, 5):
            r[f"DEEP-RECORD.L1.L2.L2-CD({a})({b})"] = f"{b:03d}"
            r[f"DEEP-RECORD.L1.L2.L2-QTY({a})({b})"] = rnd.randint(0, 9999)
            for c in range(1, 6):
                r[f"DEEP-RECORD.L1.L2.L3.L3-TXT({a})({b})({c})"] = f"T{c:01d}{i % 1000:03d}"
                r[f"DEEP-RECORD.L1.L2.L3.L3-NUM({a})({b})({c})"] = (
                    f"{rnd.randint(0, 9999999) / 100:.2f}"
                )
    r["DEEP-RECORD.FOOT.FT-TOTAL"] = f"{rnd.randint(0, 99999999999) / 100:.2f}"
    r["DEEP-RECORD.FOOT.FT-FLAG"] = "Z"
    return r


def holes_copybook(n: int, hole: int, prefix: str) -> str:
    lines = [f"01  {prefix}."]
    for i in range(n):
        lines.append(f"    05  F{i:0{max(3, len(str(n))) }d} PIC X(2).")
        lines.append(f"    05  FILLER PIC X({hole}).")
    lines.append("    05  LAST PIC X(2).")
    return "\n".join(lines) + "\n"


def holes_row(n: int, hole: int, prefix: str) -> dict:
    digits = max(3, len(str(n)))
    row = {f"{prefix}.F{i:0{digits}d}": "AB" for i in range(n)}
    row[f"{prefix}.LAST"] = "ZZ"
    row["__filler_hex"] = "40" * (n * hole)
    gaps = []
    off = 0
    for _ in range(n):
        off += 2
        gaps.append([off, off + hole])
        off += hole
    row["__filler_gap"] = gaps
    return row


def chain_copybook(n: int) -> str:
    lines = ["01  CHAIN-REC.", "    05  V00000 PIC X(8)."]
    for i in range(1, n + 1):
        lines.append(f"    05  V{i:05d} REDEFINES V{i-1:05d} PIC X(8).")
    return "\n".join(lines) + "\n"


def encode_to_dat(cpy: str, jsonl: str, dat: str) -> bool:
    if not os.path.exists(CLI):
        print(f"  ! {CLI} missing — build first: moon build --release --target wasm")
        return False
    r = subprocess.run(
        ["moonrun", CLI, "encode", "--copybook", cpy, "--json", jsonl, "--out", dat],
        capture_output=True,
        text=True,
    )
    if r.returncode != 0:
        print(f"  ! encode failed for {os.path.basename(cpy)}: {r.stderr.strip()[:200]}")
        return False
    return True


def main() -> None:
    os.makedirs(BENCH, exist_ok=True)
    os.environ.setdefault("MOON_HOME", r"D:\code\moonbit\audit\toolchain\1.0.0-rc1")

    write("wide.cpy", WIDE_CPY)
    write("deep.cpy", DEEP_CPY)

    rnd = random.Random(20261203)
    p = write_jsonl("wide_5k.jsonl", (wide_row(i, rnd) for i in range(5000)))
    write_jsonl("wide_500.jsonl", (wide_row(i, random.Random(7)) for i in range(500)))
    rnd = random.Random(20261203)
    write_jsonl("deep_2k.jsonl", (deep_row(i, rnd) for i in range(2000)))
    write_jsonl("deep_200.jsonl", (deep_row(i, random.Random(7)) for i in range(200)))

    specs = [
        ("holes", 40, 50, "HOLES"),
        ("biggap", 300, 100, "BIGGAP"),
        ("maxgap", 300, 400, "MAXGAP"),
        ("n2000", 2000, 24, "MANYH2"),
    ]
    for name, n, hole, prefix in specs:
        cpy = write(f"{name}.cpy", holes_copybook(n, hole, prefix))
        rows = holes_row(n, hole, prefix)
        cnt = 500 if name == "holes" else (20 if name in ("biggap", "maxgap") else 10)
        jsonl = write_jsonl(f"{name}_{cnt}.jsonl", (rows for _ in range(cnt)))
        print(f"  {name}: {n} holes x {hole} B, {cnt} rows")

    write("chain4k.cpy", chain_copybook(4000))
    write("chain16k.cpy", chain_copybook(16000))

    # fixed-length .dat fixtures, produced by the tool itself
    jobs = [
        ("wide.cpy", "wide_5k.jsonl", "wide_5k.dat"),
        ("wide.cpy", "wide_500.jsonl", "wide_500.dat"),
        ("deep.cpy", "deep_2k.jsonl", "deep_2k.dat"),
        ("deep.cpy", "deep_200.jsonl", "deep_200.dat"),
    ]
    for cpy, jsonl, dat in jobs:
        if encode_to_dat(os.path.join(BENCH, cpy), os.path.join(BENCH, jsonl), os.path.join(BENCH, dat)):
            print(f"  {dat}: ok")
    print("done")


if __name__ == "__main__":
    main()