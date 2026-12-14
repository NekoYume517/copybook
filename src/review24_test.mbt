// ============================================================================
// review24 — 第二十四轮评审回归
// ============================================================================

///|
test "review24: template table alias surplus uses explicit indexed value" {
  let specs = parse_copybook(
    "01 R.\n  05 N PIC 9(3).\n  05 T OCCURS 0 TO 5 TIMES DEPENDING ON N.\n    10 A PIC X(2).\n  05 TAIL PIC X(1).\n",
  )
  let counts : Map[String, Int32] = Map([])
  counts["r.t"] = 0
  let tmpl = compile_layout_with_counts(specs, counts)
  let row : Map[String, CellValue] = Map([])
  row["R.N"] = Text("0")
  row["A"] = Text("AA")
  row["R.T.A(1)"] = Text("EX")
  row["R.TAIL"] = Text("T")
  let table = render_table(tmpl, [row])
  assert_true(table.contains("EX"))
  assert_false(table.contains("AA"))
  let line = render_jsonl(tmpl, [row])
  assert_true(line.contains("\"R.T.A(1)\":\"EX\""))
}

///|
test "review24: normal non-ODO layout still accepts bare name keys" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 F0 PIC X(1).\n  05 F1 PIC X(1).\n"),
  )
  let row = parse_jsonl_row(layout, "{\"F0\":\"A\",\"F1\":\"B\"}").unwrap()
  let b = encode_record(layout, row).unwrap()
  assert_eq(b.to_array(), [b'\xC1', b'\xC2'])
}
