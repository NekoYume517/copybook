// ============================================================================
// review27 — 第二十七轮评审回归
// ============================================================================

///|
test "review27: manual occurs>1 bare path backs the first element in render_jsonl" {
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
  assert_eq(encode_record(layout, row).unwrap().to_array(), [
    b'\xF9', b'\xF0', b'\xF0',
  ])
  let line = render_jsonl(layout, [row])
  assert_true(line.contains("\"R.A(1)\":9"))
  assert_false(line.contains("\"R.A(1)\":null"))
  assert_true(render_table(layout, [row]).contains("9"))
}

///|
test "review27: __nibbles bare name does not consume another field's exact path" {
  let layout = compile_layout(
    parse_copybook("01 B.\n  05 A PIC S9(5).\n01 A PIC S9(3).\n"),
  )
  let row = parse_jsonl_row(
    layout, "{\"B.A\":123,\"A\":123,\"__nibbles\":{\"A\":{\"sign\":15}}}",
  ).unwrap()
  assert_eq(encode_record(layout, row).unwrap().to_array(), [
    b'\xF1', b'\xF2', b'\xF3', b'\xF2', b'\xC3',
  ])
}

///|
test "review27: __float_hex bare name does not consume another field's exact path" {
  let layout = compile_layout(
    parse_copybook("01 B.\n  05 A COMP-2.\n01 A COMP-1.\n"),
  )
  let row = parse_jsonl_row(
    layout, "{\"A\":1.5,\"__float_hex\":{\"A\":\"41180000\"}}",
  ).unwrap()
  let arr = encode_record(layout, row).unwrap().to_array()
  assert_true(arr.length() >= 4)
  assert_eq(arr[0], b'\x41')
  assert_eq(arr[1], b'\x18')
  assert_eq(arr[2], b'\x00')
  assert_eq(arr[3], b'\x00')
}

///|
test "review27: template ODO count is not taken from another field's exact path" {
  let specs = parse_copybook(
    "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 0 TO 3 TIMES DEPENDING ON R.CNT.\n    10 X PIC X(1).\n01 CNT PIC X(3).\n",
  )
  let counts : Map[String, Int32] = Map([])
  counts["r.t"] = 0
  let tmpl = compile_layout_with_counts(specs, counts)
  match parse_jsonl_row(tmpl, "{\"CNT\":\"2\",\"R.T.X(1)\":\"A\"}") {
    Err(e) => assert_true(e.to_display().contains("OCCURS DEPENDING ON"))
    Ok(_) => fail("top-level CNT was used as R.CNT ODO count")
  }
}
