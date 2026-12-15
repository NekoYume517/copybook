// ============================================================================
// review30 — 第三十轮评审回归
// ============================================================================

///|
test "review30: render_table first occurs column prefers explicit PATH(1) with indexed base" {
  let compiled = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(2) OCCURS 2.\n"),
  )
  let f = { ..compiled.fields[0], occurs: 2, total_length: 4, }
  let layout = { ..compiled, byte_length: 4, fields: [f], all_fields: [f], }
  let row : Map[String, CellValue] = Map([])
  row["R.A(1)"] = Text("CD")
  row["A"] = Text("ZZ")
  let table = render_table(layout, [row])
  assert_true(table.contains("CD"))
  assert_false(table.contains("ZZ"))
  let line = render_jsonl(layout, [row])
  assert_true(line.contains("\"R.A(1)(1)\":\"CD\""))
  assert_eq(encode_record(layout, row).unwrap().to_array(), [
    b'\xC3', b'\xC4', b'\x40', b'\x40',
  ])
}

///|
test "review30: template ODO table columns follow declaration/byte order" {
  let specs = parse_copybook(
    "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 1 TO 3000000 TIMES DEPENDING ON CNT.\n    10 X PIC X(2).\n  05 Z PIC 9(4).\n",
  )
  let counts : Map[String, Int32] = Map([])
  counts["r.t"] = 1
  let tmpl = compile_layout_with_counts(specs, counts)
  let row : Map[String, CellValue] = Map([])
  row["R.CNT"] = Text("2")
  row["R.T.X(1)"] = Text("AB")
  row["R.T.X(2)"] = Text("CD")
  row["R.Z"] = Text("1234")
  let table = render_table(tmpl, [row])
  assert_true(table.contains("AB  CD  1234"))
  assert_false(table.contains("AB  1234  CD"))
}
