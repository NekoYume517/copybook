// ============================================================================
// review20 — 第二十轮评审回归
// ============================================================================

///|
test "review20 A1: HFP COMP-2 exact text edit beats stale __float_hex" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 F PIC S9(3) COMP-2.\n"),
  )
  let plain = r19_encode_json(layout, "{\"R.F\":\"8.0000000000000002\"}").unwrap()
  assert_eq(plain.to_array(), [
    b'\x41', b'\x80', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x01',
  ])
  let stale = r19_encode_json(
    layout, "{\"R.F\":\"8.0000000000000002\",\"__float_hex\":{\"R.F\":\"4180000000000000\"}}",
  ).unwrap()
  assert_eq(stale, plain)
}

///|
test "review20 A2: render_jsonl keeps non-JSON float text as strings (valid JSON)" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 F PIC S9(3) COMP-2.\n"),
  )
  for token in ["inf", "nan", "INFINITY", "+NaN", "1_000", ".5"] {
    let line = "{\"R.F\":\"" + token + "\"}"
    let row = parse_jsonl_row(layout, line).unwrap()
    let rendered = render_jsonl(layout, [row])
    assert_true(rendered.contains("\"" + token + "\""))
    assert_true(
      parse_jsonl_row(layout, rendered.trim_end().to_string()) is Ok(_),
    )
  }
}

///|
test "review20 A3: nested OCCURS table spans are checked in every outer occurrence" {
  let cpy = "01 R1.\n  05 G OCCURS 2 TIMES.\n    10 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n      15 A PIC X(1).\n    10 FILLER PIC X(1).\n  05 Z PIC X(1).\n01 R2.\n  05 PAD PIC X(4).\n  05 CNT PIC 9(1).\n"
  let err = r19_layout_err(cpy)
  assert_true(err.contains("occupies storage"))
}

///|
test "review20 A4: lone six-digit free-format literal and 88 numeric list parse" {
  let l = compile_layout(
    parse_copybook("01 R.\n  05 A PIC 9(6) VALUE\n123456\n.\n"),
  )
  assert_eq(l.byte_length, 6)
  let (_, conds, _) = parse_copybook_with_extras(
    "01 R.\n  05 A PIC 9(6).\n    88 TAG VALUES ARE\n123456 789.\n",
  )
  assert_eq(conds[0].values.length(), 2)
}

///|
test "review20 P1: ODO count=0 group skips inner materialization" {
  let specs = parse_copybook(
    "01 R.\n  05 N PIC 9(1).\n  05 G OCCURS 0 TO 1 TIMES DEPENDING ON N.\n    10 H OCCURS 2000000 TIMES.\n      15 A PIC X(1).\n",
  )
  let counts : Map[String, Int32] = Map([])
  counts["r.g"] = 0
  let l = compile_layout_with_counts(specs, counts)
  assert_eq(l.byte_length, 1)
  assert_eq(l.fields.length(), 1)
}

///|
test "review20 P2: ODO count=1 still produces (1) index keys" {
  let specs = parse_copybook(
    "01 R.\n  05 N PIC 9(1).\n  05 G OCCURS 0 TO 3 TIMES DEPENDING ON N.\n    10 A PIC X(1).\n",
  )
  let counts : Map[String, Int32] = Map([])
  counts["r.g"] = 1
  let l = compile_layout_with_counts(specs, counts)
  assert_true(l.find("R.G.A(1)") is Some(_))
  assert_true(l.fields.any(fn(f) { f.path == "R.G.A(1)" }))
}

///|
test "review20 P3: DEPENDING ON FILLER is rejected" {
  let err = r19_layout_err(
    "01 R.\n  05 FILLER PIC 9(1).\n  05 T OCCURS 0 TO 5 TIMES DEPENDING ON FILLER.\n    10 A PIC X(1).\n",
  )
  assert_true(err.contains("FILLER"))
}

///|
test "review20 C2: decode_record_strict attaches gap carrier and roundtrips" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(2).\n  05 FILLER PIC X(2).\n  05 B PIC X(2).\n",
    ),
  )
  let rec : Bytes = b"\xC2\xC9\x40\x40\xC5\xC2"
  let row = decode_record_strict(layout, rec).unwrap()
  assert_true(row.contains("__record_bytes"))
  assert_eq(encode_record(layout, row).unwrap(), rec)
}

///|
test "review20 C3: render_jsonl accepted for normalized unsigned COMP-3 negative-zero Decimal" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC 9(3) COMP-3.\n"),
  )
  let d : Decimal = {
    coefficient: 0L,
    scale: 0,
    negative: true,
    sign_nibble: Some(13),
    pad_nibble: None,
    wide_digits: None,
  }
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Decimal(d)
  let direct = encode_record(layout, row).unwrap()
  let line = render_jsonl(layout, [row])
  assert_false(line.contains("__nibbles"))
  let parsed = parse_jsonl_row(layout, line.trim_end().to_string()).unwrap()
  assert_eq(encode_record(layout, parsed).unwrap(), direct)
}

///|
test "review20 C4: table and JSONL print the same exact COMP-2 text" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 F PIC S9(3) COMP-2.\n"),
  )
  let text = "8.0000000000000002220446049250313080847263336181640625"
  let row = parse_jsonl_row(layout, "{\"R.F\":\"" + text + "\"}").unwrap()
  assert_true(render_jsonl(layout, [row]).contains(text))
  assert_true(render_table(layout, [row]).contains(text))
}
