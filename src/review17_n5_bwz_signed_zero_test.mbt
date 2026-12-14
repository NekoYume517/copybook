// review17 N5: BLANK WHEN ZERO 对带符号字段的 JSON/API 负零也写全空格；
// decode 得到的非空格零形态仍须原样写回。

///|
fn r17n5_layout(cb : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(cb))
}

///|
fn r17n5_roundtrip(cb : String, line : String) -> Bytes raise ParseError {
  let layout = r17n5_layout(cb)
  let row = parse_jsonl_row(layout, line).unwrap()
  encode_record(layout, row).unwrap()
}

///|
test "review17 N5: signed BWZ writes blanks for hand-written negative zero" {
  let cb = "01 R.\n  05 A PIC S9(3) BLANK WHEN ZERO.\n"
  assert_eq(r17n5_roundtrip(cb, "{\"R.A\":-0}").to_array(), [
    b'\x40', b'\x40', b'\x40',
  ])
  assert_eq(r17n5_roundtrip(cb, "{\"R.A\":0}").to_array(), [
    b'\x40', b'\x40', b'\x40',
  ])
  let cb2 = "01 R.\n  05 A PIC S9(3)V99 BLANK WHEN ZERO.\n"
  assert_eq(r17n5_roundtrip(cb2, "{\"R.A\":-0.00}").to_array(), [
    b'\x40', b'\x40', b'\x40', b'\x40', b'\x40',
  ])
  // 无符号字段的负零仍写全空格。
  let cb3 = "01 R.\n  05 A PIC 9(3) BLANK WHEN ZERO.\n"
  let layout = r17n5_layout(cb3)
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Decimal(Decimal::from_parts(0L, 0, true))
  assert_eq(encode_record(layout, row).unwrap().to_array(), [
    b'\x40', b'\x40', b'\x40',
  ])
}

///|
test "review17 N5: decoded signed BWZ negative zero forms still roundtrip" {
  let cases : Array[(String, Array[Byte])] = [
    ("01 R.\n  05 A PIC S9(3) BLANK WHEN ZERO.\n", [b'\xF0', b'\xF0', b'\xD0']),
    (
      "01 R.\n  05 A PIC S9(3) SIGN IS TRAILING SEPARATE BLANK WHEN ZERO.\n",
      [b'\xF0', b'\xF0', b'\xF0', b'\x60'],
    ),
    (
      "01 R.\n  05 A PIC S9(3) SIGN IS LEADING SEPARATE BLANK WHEN ZERO.\n",
      [b'\x60', b'\xF0', b'\xF0', b'\xF0'],
    ),
  ]
  for (cb, want_arr) in cases {
    let layout = r17n5_layout(cb)
    let rec = Bytes::from_array(want_arr)
    let decoded = decode_record(layout, rec).unwrap()
    match encode_record(layout, decoded) {
      Ok(b) => assert_eq(b, rec)
      Err(e) => fail("decoded BWZ zero must re-encode: \{e.to_display()}")
    }
    let text = render_jsonl(layout, [decoded])
    let parsed = parse_jsonl_row(layout, text).unwrap()
    match encode_record(layout, parsed) {
      Ok(b) => assert_eq(b, rec)
      Err(e) => fail("JSONL BWZ zero must re-encode: \{e.to_display()}")
    }
  }
}
