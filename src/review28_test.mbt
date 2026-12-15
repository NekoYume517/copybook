// ============================================================================
// review28 — 第二十八轮评审回归
// ============================================================================

///|
fn r28_occurs3(cpy : String) -> RecordLayout raise ParseError {
  let compiled = compile_layout(parse_copybook(cpy))
  let f0 = compiled.fields[0]
  let f1 = { ..f0, occurs: 2, total_length: f0.byte_length * 2, }
  {
    ..compiled,
    byte_length: f0.byte_length * 2,
    fields: [f1],
    all_fields: [f1],
  }
}

///|
test "review28: manual occurs>1 bare name nibbles/float_hex still apply" {
  let base = compile_layout(parse_copybook("01 A PIC S9(3).\n"))
  let f0 = base.fields[0]
  let f1 = { ..f0, occurs: 2, total_length: f0.byte_length * 2, }
  let lay = { ..base, byte_length: 6, fields: [f1], all_fields: [f1], }
  let row = parse_jsonl_row(
    lay, "{\"A\":\"123\",\"__nibbles\":{\"A\":{\"sign\":10}}}",
  ).unwrap()
  assert_eq(encode_record(lay, row).unwrap().to_array(), [
    b'\xF1', b'\xF2', b'\xA3', b'\xF0', b'\xF0', b'\xC0',
  ])
  let base2 = compile_layout(parse_copybook("01 F COMP-2.\n"))
  let g0 = base2.fields[0]
  let g1 = { ..g0, occurs: 2, total_length: g0.byte_length * 2, }
  let lay2 = { ..base2, byte_length: 16, fields: [g1], all_fields: [g1], }
  let row2 = parse_jsonl_row(
    lay2, "{\"F(1)\":\"8\",\"__float_hex\":{\"F\":\"4180000000000001\"}}",
  ).unwrap()
  let b2 = encode_record(lay2, row2).unwrap().to_array()
  assert_true(b2.length() >= 8)
  assert_eq(b2[0], b'\x41')
  assert_eq(b2[1], b'\x80')
  assert_eq(b2[2], b'\x00')
  assert_eq(b2[3], b'\x00')
  assert_eq(b2[4], b'\x00')
  assert_eq(b2[5], b'\x00')
  assert_eq(b2[6], b'\x00')
  assert_eq(b2[7], b'\x01')
}

///|
test "review28: manual occurs>1 bare path does not leak into another field's bare name" {
  let base = compile_layout(
    parse_copybook("01 A PIC X(2).\n01 B.\n  05 A PIC X(3).\n"),
  )
  let a3 = { ..base.fields[0], occurs: 3, total_length: 6, }
  let lay = {
    ..base,
    byte_length: 6,
    fields: [a3, base.fields[1]],
    all_fields: [a3, base.fields[1]],
  }
  let parsed = parse_jsonl_row(
    lay, "{\"A\":\"AB\",\"A(1)\":\"CD\",\"A(2)\":\"EF\"}",
  ).unwrap()
  let b_parsed = encode_record(lay, parsed).unwrap()
  let row : Map[String, CellValue] = Map([])
  row["A"] = Text("AB")
  row["A(1)"] = Text("CD")
  row["A(2)"] = Text("EF")
  let b_mem = encode_record(lay, row).unwrap()
  assert_eq(b_mem, b_parsed)
  assert_eq(b_mem.to_array(), [
    b'\xC3', b'\xC4', b'\xC5', b'\xC6', b'\x40', b'\x40',
  ])
  let line = render_jsonl(lay, [row])
  assert_false(line.contains("\"B.A\":\"AB\""))
  assert_true(line.contains("\"A(1)\":\"CD\""))
}

///|
test "review28: manual occurs>1 bare path still renders first element" {
  let compiled = compile_layout(parse_copybook("01 R.\n  05 A PIC 9(1).\n"))
  let field = { ..compiled.fields[0], occurs: 3, total_length: 3, }
  let layout = {
    ..compiled,
    byte_length: 3,
    fields: [field],
    all_fields: [field],
  }
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Int(9L)
  let line = render_jsonl(layout, [row])
  assert_true(line.contains("\"R.A(1)\":9"))
  assert_false(line.contains("\"R.A(1)\":null"))
}
