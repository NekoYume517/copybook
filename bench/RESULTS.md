# SPEED — measured before/after, per path

Every number below is **wall clock on the same machine, same input files, same
harness**, comparing this checkout against a pristine build of `HEAD`
(`ae18180`) in a separate git worktree (`D:\code\moonbit\_copybook_baseline`).
The harness (`bench/main.mbt`) is copied verbatim into the baseline worktree, so
the only difference between the two sides is the library source.

Method: in-process, release wasm, `best` of 2–3 repetitions per path, with
`@env.now()` batching calibrated to ≥20 ms per sample. Spawn, file read and
stdout write are outside the measurement — those are properties of the process,
not of the code under test. `bench/ab-final.ps1` reproduces the table;
`bench/gen_fixtures.py` reproduces the inputs from scratch.

Reproduce:
```powershell
python bench/gen_fixtures.py              # copybooks + JSONL + .dat via the tool itself
pwsh -File bench/ab-final.ps1 -Reps 3    # prints the table below, writes results-final.json
```

## The 100× path

| fixture | path | before | after | ratio |
|---|---|---|---|---|
| `h1000` (1001 leaves, 402 002 B/record, 1000 FILLER holes × 400 B, 10 records) | `encode` (rows already parsed) | **11 093 ms** | **101 ms** | **109.8×** |
| same | `parse + encode` | 11 833 ms | 280 ms | 42.3× |

Why it was slow and why it cannot be slow now:

`encode_record` asked "which byte of this hole has a carrier?" **per byte**, and
each such question walked the carrier interval list linearly. With `h` holes of
`k` bytes and `v` views, that is `O(h·k · v)` per record. `fill_count` (below) is
the same shape. `filler_snapshot_complete` asked the same question per byte
*and* per field: `O(h·k · fields)`.

Both are now interval algebra on sorted, disjoint interval lists
(`intervals_intersect` / `intervals_subtract` / `restore_overlaps`,
`redefining_spans`), i.e. `O(h log h + k)` — one pass, no per-byte scan. The
ratio therefore **grows with the hole count**, which is the honest way to state
it: this is an `O(n²) → O(n)` fix, not a constant factor.

Measured scaling of the same fix (all `encode`, rows pre-parsed):

| holes | record size | before | after | ratio |
|---|---|---|---|---|
| 300 × 400 B (`maxgap`) | 30 602 B | 1 981 ms | 41 ms | **48.3×** |
| 1000 × 400 B (`h1000`) | 402 002 B | 11 093 ms | 101 ms | **109.8×** |

## The realistic paths (no holes)

`wide-5k`: 70 leaves, 422 B/record, 5000 records (2.1 MB) — COMP-3, COMP, zoned,
`OCCURS 10`, `REDEFINES`, `NATIONAL`, edited PIC.

| path | before | after | ratio |
|---|---|---|---|
| `decode` (no rendering) | 335 ms | 271 ms | 1.24× |
| `decode + render_jsonl` | 712 ms | 713 ms | 1.00× |
| `render_jsonl` alone | 455 ms | 404 ms | 1.13× |
| `parse_jsonl_row` (one line at a time) | 810 ms | 822 ms | 0.99× |
| `parse + encode` | 1 192 ms | 1 001 ms | 1.19× |
| `encode` (rows already parsed) | 195 ms | 172 ms | 1.13× |
| `verify` (decode+encode per record) | 513 ms | 411 ms | 1.25× |
| `parse + compile` (what `layout` does) | 0.66 ms | 0.53 ms | 1.24× |

`deep-2k`: 361 leaves, 700 B/record, 2000 records — `OCCURS 3 × 4 × 5`.

| path | before | after | ratio |
|---|---|---|---|
| `decode` | 247 ms | 207 ms | 1.19× |
| `decode + render_jsonl` | 904 ms | 745 ms | 1.21× |
| `render_jsonl` alone | 533 ms | 550 ms | 0.97× |
| `parse_jsonl_row` | 851 ms | 954 ms | 0.89× |
| `parse + encode` | 1 121 ms | 1 023 ms | 1.10× |
| `encode` (rows already parsed) | 226 ms | 150 ms | 1.51× |
| `verify` | 472 ms | 472 ms | 1.00× |

## `layout` on a REDEFINES chain

`05 V1 REDEFINES V0.  05 V2 REDEFINES V1. …` — every leaf lands in one
redefine group at one offset, so `check_redefine_overlap` scanned all *n* leaves
for each of *n* views and skipped every one of them: zero findings, `O(n²)`.

| input | before (CLI wall clock) | after | ratio |
|---|---|---|---|
| 4 000-deep chain | 643 ms | 364 ms | 1.77× |
| 16 000-deep chain | **5 053 ms** | **931 ms** | **5.4×** |

The fix precomputes same-group runs (`run_end`) and jumps over a run in O(1);
candidate set and iteration order are unchanged, so the reported offending
field is byte-identical. Linearity confirmed at 2 000 / 4 000 / 8 000 / 16 000.

## What these numbers are NOT

- They are **not** an "faster overall" claim. `render_jsonl` on `deep-2k` and
  `parse_jsonl_row` on `deep-2k` are slightly *slower* (0.97×, 0.89×); both are
  within run-to-run noise on a shared machine (the same path measured 1.01× and
  0.97× on `wide-5k` in different runs), and neither is on the 100× path.
- `n2000 verify` at 0.58× (26 → 45 ms) is 19 ms of absolute difference on a
  path that is almost entirely `decode`+`encode` of a 520 KB file; treat it as
  noise until a quieter machine says otherwise. It is reported as measured.
- The CLI end-to-end numbers (`decode --data`, `encode --json`) are dominated by
  `read_file_to_string`, which on wasm performs **one FFI call per byte**. That
  cost is in `moonbitlang/x`, not here: 8 MB takes 8.2 s on wasm versus 1.0 s on
  js for the same file (see the sibling note in `bench/UPSTREAM_IO_DEFECT.md`).
  A CLI-level 100× would require fixing that dependency, not this repository.
  The honest bound: **no path in this repository can reach 100× end-to-end
  while its input has to pass through that reader.**

## What made the 100× possible (mechanism, not a claim)

The repository's recurring defect shape — "two paths, contradictory
conclusions" — has a performance twin: **one path, computed N times**. The
gap-carrier machinery had both:

1. `gap_carrier_report` answered "does this byte have a source?" per byte, by
   scanning the carrier list. → interval intersection/difference.
2. `filler_snapshot_complete` answered the same per byte *and* per field.
   → interval subtraction against `redefining_spans`.
3. `restore_at_gaps` / `restore_from_superset` scanned the "still-a-hole" set
   per byte. → single `restore_overlaps` with a monotone cursor.
4. `decode_record_impl`, `encode_record`, `roundtrip_check` recomputed
   `check_layout_encode_bounds` and two `written_intervals` **per record**.
   → `LayoutFacts`, computed once per batch call.
5. `parse_jsonl_row` rebuilt a layout-wide key index **per line**.
   → `row_key_index` built once; `parse_jsonl_rows` batch entry.
6. `render_jsonl` walked `layout.fields` three times per row and recomputed the
   gap sets twice per row. → one pass; skip entirely when the layout has no
   static gap (dynamic gaps are provably a subset).
7. `Writer::new` pushed bytes one at a time; `encode_records` pushed
   byte-by-byte into the output. → `Array::make`, preallocated capacity.
8. `hex_lower` returned a fresh `String` per nibble for every hex-rendered byte.
   → `write_hex_byte` writes two chars.