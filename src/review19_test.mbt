// ============================================================================
// review19 — 第十九轮评审回归
// ============================================================================

///|
fn r19_layout_err(cpy : String) -> String {
  try {
    let _ = compile_layout(parse_copybook(cpy))
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
}

///|
fn r19_parse_err(cpy : String) -> String {
  try {
    let _ = parse_copybook(cpy)
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
}

///|
fn r19_encode_json(
  layout : RecordLayout,
  line : String,
) -> Result[Bytes, String] {
  match parse_jsonl_row(layout, line) {
    Err(e) => Err(e.to_display())
    Ok(row) =>
      match encode_record(layout, row) {
        Err(e) => Err(e.to_display())
        Ok(b) => Ok(b)
      }
  }
}

///|
test "review19 A1: ODO runtime counts are budgeted by actual count, not declared upper bound" {
  let specs = parse_copybook(
    "01 R.\n  05 N PIC 9(1).\n  05 T OCCURS 0 TO 3000000 TIMES DEPENDING ON N.\n    10 A PIC X(1).\n",
  )
  let counts2 : Map[String, Int32] = Map([])
  counts2["r.t"] = 2
  let l2 = compile_layout_with_counts(specs, counts2)
  assert_eq(l2.byte_length, 3)
  assert_eq(l2.fields.length(), 3)
  let counts0 : Map[String, Int32] = Map([])
  counts0["r.t"] = 0
  let l0 = compile_layout_with_counts(specs, counts0)
  assert_eq(l0.byte_length, 1)
  assert_eq(l0.fields.length(), 1)
}

///|
test "review19 A3: ODO object overlapping the table storage across 01 records is rejected" {
  let e1 = r19_layout_err(
    "01 R.\n  05 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n    10 A PIC X(2).\n  05 Z PIC X(1).\n01 R2.\n  05 PAD PIC X(2).\n  05 CNT PIC 9(1).\n",
  )
  assert_true(e1.contains("occupies storage"))
  let e2 = r19_layout_err(
    "01 R1.\n  05 CNT PIC 9(1).\n01 R2.\n  05 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n    10 A PIC X(1).\n",
  )
  assert_true(e2.contains("occupies storage"))
}

///|
test "review19 P3: nested FILLER OCCURS exceed the total budget before outer materialization" {
  let err = r19_layout_err(
    "01 R.\n  05 G OCCURS 1001 TIMES.\n    10 FILLER PIC X(1) OCCURS 2000 TIMES.\n",
  )
  assert_true(err.contains("including FILLER"))
  assert_true(err.contains("flattening limit"))
  assert_true(err.contains("group 'G'"))
}

///|
test "review19 P1: fixed-format D debug lines are comments by default" {
  let layout = compile_layout(
    parse_copybook(
      "000100 01 R.\n000200    05 A PIC X(4).\n000300D   05 DBG PIC X(100).\n000400    05 B PIC X(2).\n",
    ),
  )
  assert_eq(layout.byte_length, 6)
  assert_eq(layout.fields.length(), 2)
  assert_true(layout.find("R.DBG") is None)
}

///|
test "review19 P4: free-format six-digit literal followed by COMP-3 is not fixed format" {
  let specs = parse_copybook("01 R.\n  05 A PIC 9(6) VALUE\n123456 COMP-3.\n")
  let layout = compile_layout(specs)
  assert_eq(layout.byte_length, 4)
  assert_eq(specs[0].children[0].value_literal.unwrap(), "123456")
}

///|
test "review19 P5: separator comma and semicolon are accepted as spaces" {
  let (_, conds, _) = parse_copybook_with_extras(
    "01 R.\n  05 F PIC X(3).\n  88 F-Y VALUES ARE 'Y', 'N'; THRU 'Z'.\n",
  )
  assert_true(conds[0].values.length() >= 2)
  let l = compile_layout(
    parse_copybook("01 R.\n  05 A;\n    PIC X(1).\n  05 B, PIC X(1).\n"),
  )
  assert_eq(l.byte_length, 2)
}

///|
test "review19 P6: numeric-edited digit positions exclude 0 and include P" {
  let l = compile_layout(parse_copybook("01 R.\n  05 A PIC 9(31)0.\n"))
  assert_eq(l.byte_length, 32)
  let err = r19_parse_err("01 R.\n  05 A PIC Z(31)P.\n")
  assert_true(err.contains("32"))
  assert_true(err.contains("数字位"))
}

///|
test "review19 P4b: duplicate level-01 names are rejected" {
  let err = r19_layout_err("01 R.\n  05 A PIC X(1).\n01 R.\n  05 B PIC X(1).\n")
  assert_true(err.contains("duplicate level-01"))
}

///|
test "review19 C1: HFP COMP-2 JSONL roundtrip keeps 56-bit bytes via conditional __float_hex" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 F PIC S9(3) COMP-2.\n"),
  )
  let rec : Bytes = b"\x01\x80\x00\x00\x00\x00\x00\x00"
  let rows = decode_records(layout, rec, layout.byte_length).unwrap()
  let line = render_jsonl(layout, rows)
  assert_true(line.contains("__float_hex"))
  let parsed = parse_jsonl_row(layout, line.trim_end().to_string()).unwrap()
  assert_eq(encode_record(layout, parsed).unwrap(), rec)
}

///|
test "review19 C2: render_jsonl preserves exact COMP-2 decimal text precision" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 F PIC S9(3) COMP-2.\n"),
  )
  let line = "{\"R.F\":\"8.0000000000000002220446049250313080847263336181640625\"}"
  let row = parse_jsonl_row(layout, line).unwrap()
  let direct = encode_record(layout, row).unwrap()
  assert_eq(direct[7].to_int(), 1)
  let rendered = render_jsonl(layout, [row])
  let row2 = parse_jsonl_row(layout, rendered.trim_end().to_string()).unwrap()
  let again = encode_record(layout, row2).unwrap()
  assert_eq(again, direct)
}

///|
test "review19 C3: unsigned COMP-3 negative-zero Decimal is normalized to decodable bytes" {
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
  let b = encode_record(layout, row).unwrap()
  assert_eq(b.length(), 2)
  assert_eq(b[1].to_int(), 0x0F)
  assert_true(decode_record(layout, b) is Ok(_))
}

///|
test "review19 C4: NaN text produces canonical IEEE bit patterns" {
  let l1 = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 F PIC 9(3) COMP-1.\n"),
    Ieee754,
  )
  let b1 = r19_encode_json(l1, "{\"R.F\":\"NaN\"}").unwrap()
  assert_eq(b1.to_array(), [b'\x7F', b'\xC0', b'\x00', b'\x00'])
  let l2 = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 F PIC 9(3) COMP-2.\n"),
    Ieee754,
  )
  let b2 = r19_encode_json(l2, "{\"R.F\":\"NaN\"}").unwrap()
  assert_eq(b2.to_array(), [
    b'\x7F', b'\xF8', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00',
  ])
}

///|
test "review19 F2: render_jsonl only emits bypass keys accepted by the field type" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC S9(4) COMP.\n"))
  let d : Decimal = {
    coefficient: 123L,
    scale: 0,
    negative: false,
    sign_nibble: Some(12),
    pad_nibble: None,
    wide_digits: None,
  }
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Decimal(d)
  let line = render_jsonl(layout, [row])
  assert_false(line.contains("__nibbles"))
  let parsed = parse_jsonl_row(layout, line.trim_end().to_string()).unwrap()
  assert_eq(
    encode_record(layout, parsed).unwrap(),
    encode_record(layout, row).unwrap(),
  )
}

///|
test "review19 F3: hand-built occurs>1 layout rejects synthetic F(2) bypass keys" {
  let base = compile_layout(parse_copybook("01 R.\n  05 F COMP-1.\n"))
  let f = base.fields[0]
  let f2 : FieldLayout = { ..f, occurs: 2, total_length: 8, }
  let lay : RecordLayout = {
    ..base,
    byte_length: 8,
    fields: [f2],
    all_fields: [f2],
  }
  let direct = match
    parse_jsonl_row(
      lay, "{\"R.F(1)\":1.5,\"R.F(2)\":2.5,\"__float_hex\":{\"F(2)\":\"41180000\"}}",
    ) {
    Err(e) => e.to_display()
    Ok(_) => "ok"
  }
  assert_true(direct.contains("does not match any COMP-1/COMP-2 field"))
}

///|
test "review19 F4: remaining reserved-key error messages escape control chars" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 F PIC X(3).\n"))
  let e1 = match
    parse_jsonl_row(
      layout, "{\"__nibbles\":{\"R.F\\u001b[31m\":{\"sign\":99}}}",
    ) {
    Err(e) => e.to_display()
    Ok(_) => "ok"
  }
  assert_true(e1.contains("\\x1b"))
  assert_false(e1.contains("\u{001b}"))
  let e2 = match
    parse_jsonl_row(layout, "{\"__float_hex\":{\"R.F\\u001b[31m\":1}}") {
    Err(e) => e.to_display()
    Ok(_) => "ok"
  }
  assert_true(e2.contains("\\x1b"))
  assert_false(e2.contains("\u{001b}"))
}
