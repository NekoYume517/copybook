// ============================================================================
// standard_compat — IBM ARITH(EXTEND) DISPLAY 19..31 & OCCURS INDEXED BY
// ============================================================================

///|
fn sc32_err(src : String) -> String {
  try {
    let _ = parse_copybook(src)
    ""
  } catch {
    e => e.to_display()
  } noraise {
    _ => ""
  }
}

///|
test "standard: DISPLAY PIC 9(19..31) is accepted and round-trips the 31-digit max" {
  let l19 = compile_layout(parse_copybook("01 R.\n  05 A PIC 9(19).\n"))
  assert_eq(l19.byte_length, 19)
  let l31 = compile_layout(parse_copybook("01 R.\n  05 A PIC 9(31).\n"))
  assert_eq(l31.byte_length, 31)
  let value = "9999999999999999999999999999999"
  let row = parse_jsonl_row(l31, "{\"R.A\":\"" + value + "\"}").unwrap()
  let b = encode_record(l31, row).unwrap()
  assert_eq(b.length(), 31)
  let back = decode_record(l31, b).unwrap()
  let line = render_jsonl(l31, [back])
  assert_true(line.contains(value))
  assert_eq(encode_record(l31, back).unwrap(), b)
}

///|
test "standard: signed DISPLAY with 31 total digits and scale 21 round-trips" {
  let l = compile_layout(parse_copybook("01 R.\n  05 A PIC S9(10)V9(21).\n"))
  assert_eq(l.byte_length, 31)
  let value = "-1234567890.123456789012345678901"
  let row = parse_jsonl_row(l, "{\"R.A\":\"" + value + "\"}").unwrap()
  let b = encode_record(l, row).unwrap()
  assert_eq(b.length(), 31)
  let back = decode_record(l, b).unwrap()
  assert_true(render_jsonl(l, [back]).contains(value))
  assert_eq(encode_record(l, back).unwrap(), b)
  let lsep = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(31) SIGN IS TRAILING SEPARATE.\n"),
  )
  assert_eq(lsep.byte_length, 32)
}

///|
test "standard: DISPLAY 32 digits is rejected; binary COMP 19 stays at 18" {
  let e32 = sc32_err("01 R.\n  05 A PIC 9(32).\n")
  assert_true(e32.contains("31"))
  let ec = sc32_err("01 R.\n  05 A PIC 9(19) COMP.\n")
  assert_true(ec.contains("18"))
}

///|
test "standard: OCCURS INDEXED BY / ASCENDING KEY / DESCENDING KEY are parsed layout-neutrally" {
  let cpy = "01 R.\n  05 T OCCURS 3 TIMES ASCENDING KEY IS K DESCENDING KEY IS K2 INDEXED BY I1 I2.\n    10 K PIC X(2).\n    10 K2 PIC X(2).\n"
  let l = compile_layout(parse_copybook(cpy))
  assert_eq(l.byte_length, 12)
  // Layout of the same table without table-processing clauses is identical.
  let cpy_plain = "01 R.\n  05 T OCCURS 3 TIMES.\n    10 K PIC X(2).\n    10 K2 PIC X(2).\n"
  let lp = compile_layout(parse_copybook(cpy_plain))
  assert_eq(l.byte_length, lp.byte_length)
  assert_eq(l.fields.length(), lp.fields.length())
  // ODO can carry the same clauses.
  let odo = compile_layout(
    parse_copybook(
      "01 R.\n  05 N PIC 9(1).\n  05 T OCCURS 1 TO 4 TIMES DEPENDING ON N INDEXED BY IX.\n    10 K PIC X(1).\n",
    ),
  )
  assert_eq(odo.byte_length, 5)
}

///|
test "standard: malformed table-processing clauses are rejected" {
  let e1 = sc32_err("01 R.\n  05 T PIC X(1) INDEXED BY I.\n")
  assert_true(e1.contains("OCCURS"))
  let e2 = sc32_err("01 R.\n  05 T OCCURS 3 TIMES INDEXED BY.\n")
  assert_true(e2.contains("index-name"))
  let e3 = sc32_err("01 R.\n  05 T OCCURS 3 TIMES INDEXED I.\n")
  assert_true(e3.contains("BY"))
  let e4 = sc32_err("01 R.\n  05 T OCCURS 3 TIMES ASCENDING KEY IS.\n")
  assert_true(e4.contains("data-name"))
  let e5 = sc32_err(
    "01 R.\n  05 T OCCURS 3 TIMES ASCENDING KEY IS K ASCENDING KEY IS K.\n    10 K PIC X(1).\n",
  )
  assert_true(e5.contains("重复"))
}
