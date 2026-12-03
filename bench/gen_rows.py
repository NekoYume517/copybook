"""Generate JSONL rows for the bench copybooks (deterministic).

The rows are hand-built to match bench/wide.cpy and bench/deep.cpy field paths.
They are then fed through the tool's own `encode` to make the .dat fixture, so
the data file is by construction a decode-able, round-trip-able input.
"""

import json
import random
import sys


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
        p = f"BENCH-RECORD.AMTS.AMT-TYPE({k})"
        r[p] = "AB"
        r[f"BENCH-RECORD.AMTS.AMT-VAL({k})"] = f"{rnd.randint(0, 999999999) / 100:.2f}"
        r[f"BENCH-RECORD.AMTS.AMT-QTY({k})"] = rnd.randint(0, 9999)
        r[f"BENCH-RECORD.AMTS.AMT-DESC({k})"] = f"DESC{k:02d}X{i % 100:02d}"
    # NATIONAL-NAME is UTF-16; keep it ASCII so both ends agree.
    r["BENCH-RECORD.NATIONAL-NAME"] = f"NAME{i % 10000:04d}"
    r["BENCH-RECORD.EDITED-AMT"] = f"{rnd.randint(0, 9999999) / 100:.2f}"
    # ALT-KEY REDEFINES REC-KEY: give the raw view so it round-trips.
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


def main() -> None:
    which = sys.argv[1]
    count = int(sys.argv[2])
    out = sys.argv[3]
    rnd = random.Random(20261203)
    maker = wide_row if which == "wide" else deep_row
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        for i in range(count):
            f.write(json.dumps(maker(i, rnd), ensure_ascii=False, sort_keys=False))
            f.write("\n")
    print(f"wrote {out}: {count} rows")


if __name__ == "__main__":
    main()
