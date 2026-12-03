# DELETED — dead code, with the evidence

Method: `bench/callsites.py` scans every top-level declaration in
`src/*.mbt` and `cmd/**/*.mbt`, counts references in **non-test sources**,
in **test sources**, and checks whether the name appears in the published API
surface (`src/pkg.generated.mbti`). Comments and string literals are stripped
before counting, so a doc-comment mention does not count as a call site.
Reproduce with `python bench/callsites.py` and `python bench/show_callsites.py`.

Category (a) = private + unreachable from every real root.
Category (b) = superseded: a second implementation of behaviour whose live
               path uses the other one.
Category (c) = duplicated bookkeeping.

## What was deleted

| file | function | category | lines | why no functionality is lost |
|---|---|---|---|---|
| `src/encode.mbt` | `unaddressed_gap_bytes` | (b) | 26 | Computed "how many hole bytes have no source" by scanning `written_intervals` per byte. The live path reads `GapCarrierReport.missing`, which `gap_carrier_report` derives from the same interval data. 0 refs. |
| `src/encode.mbt` | `filler_snapshot_complete`'s helper `filler_gap_may_be_newly_exposed` | (b) | 15 | Per-position "could this be a view edited to Null?". Replaced by `redefining_spans` + `intervals_subtract`, same predicate, interval form. 0 refs. |
| `src/encode.mbt` | `field_explains_gap_bytes` | (b) | 31 | Third answer to "does this byte have a source" (CB-20-3 era). Superseded by `gap_carrier_report().carried`. 0 refs. |
| `src/encode.mbt` | `gap_has` | (a) | 11 | Linear scan over an interval list. Its only caller was `unaddressed_gap_bytes`; every other site now uses interval algebra. 0 refs after the above. |
| `src/encode.mbt` | `gap_total_of`, `total_of` | (c) | 17 | Two byte-identical copies of `intervals_total`. Three copies of the same loop lived in this file (the third as a local `gap_total` closure inside `encode_record`); all now call `intervals_total`. |
| `src/lexer.mbt` | `detect_fixed_format` | (a) | 6 | One-line wrapper returning `detect_fixed_format_ex(lines).0`. Every live caller (`tokenize`, `tokenize_lines`) calls `detect_fixed_format_ex` directly, because it needs the other two components. 0 refs. |

**Total deleted: 106 lines** (109 from `encode.mbt`, 6 from `lexer.mbt`,
6 of which were the blank separator line the surrounding format removed).

A separate edit in the same round deleted `src/lexer.mbt`'s
`has_unclosed_quote` (21 lines, 0 references anywhere, including tests) — that
one was made by a concurrent agent working the same repository and is listed
here only so the count is not misread as mine.

## Per-file line counts

Measured identically on both sides by `python bench/loc.py`:

| | HEAD `ae18180` | now | delta |
|---|---|---|---|
| `src/` non-test | 10 610 | 10 820 | **+210** |
| `src/` test | 17 882 | 18 090 | +208 |
| `cmd/` non-test | 1 279 | 1 300 | +21 |
| `cmd/` test | 2 827 | 2 827 | 0 |
| CODE (src + cmd non-test) | **11 889** | **12 120** | **+231** |

CODE went **up**, not down, and that is the honest result: 106 lines of dead
code were deleted, and ~346 lines of explanatory comments were added to the
functions that were rewritten for speed. The net is +231.

**The Lead's published baseline does not reproduce under this split.** It
reports `src/` non-test 10 688, `cmd/` non-test 3 921, CODE 14 609. The two
non-test files under `cmd/` are `main.mbt` and `utf8_input.mbt`, which are
1 276 lines together — 3 921 only appears if the `*_wbtest.mbt` white-box tests
are counted as non-test. That misfile is itself 2 645 lines, i.e. the gap
between the two CODE numbers. I am reporting my own reproducible split rather
than reconciling it silently.

## "Half is unreachable" — the honest fraction

**Private dead code = 0.** After the deletions above, `python bench/callsites.py`
reports `dead: 0` for the tuple (0 non-test refs, 0 test refs, absent from the
mbti). There is no private function in this repository that cannot be reached.

What *remains* and why it cannot go: 16 declarations have 0 non-test references
but **are in the published API** (`src/pkg.generated.mbti`). Deleting any of
them is a semver-visible API break, i.e. a contract decision, not a deletion:

`token_at`, `token_kinds_text`, `ebcdic_char_to_unicode`,
`unicode_char_to_ebcdic`, `ebcdic_has_mapping`, `is_ebcdic_space`,
`parse_copybook_conditions`, `parse_copybook_renames`, `decode_record_strict`,
`ebcdic_encode`, `is_ebcdic_digit`, `pic_storage_len`,
`decode_record_ordered`, `hfp_encode_long`, `hfp_encode_short`, `encode_records`.

Each is either documented in `README.md` / `API.md` / `FIDELITY.md`, or is an
undocumented-but-advertised `pub` item that a third-party `moon add` user can
already call. `decode_record_strict` and `decode_record_ordered` are locked by
tests (4 and 26 references respectively) even though no production path uses
them; deleting them would delete tests, which is out of scope.

So: **0 of the deletable lines were private dead code beyond the 106 removed;
16 advertised items are contract decisions; the rest of `src/` is reachable.**
There is no further "half" with evidence behind it, and I am not inventing one.