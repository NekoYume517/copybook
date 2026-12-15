// ============================================================================
// review29 — 第二十九轮评审回归
// ============================================================================

///|
test "review29: render_table blocks another field's bare-name leak for manual occurs" {
  let base = compile_layout(
    parse_copybook("01 A PIC X(2).\n01 B.\n  05 A PIC X(3).\n"),
  )
  let a3 = { ..base.fields[0], occurs: 3, total_length: 6, }
  let b3 = { ..base.fields[1], offset: 6, is_redefining: false, }
  let lay = { ..base, byte_length: 9, fields: [a3, b3], all_fields: [a3, b3], }
  let row : Map[String, CellValue] = Map([])
  row["A"] = Text("ZZ")
  row["A(1)"] = Text("CD")
  row["A(2)"] = Text("EF")
  let table = render_table(lay, [row])
  assert_true(table.contains("CD"))
  assert_true(table.contains("EF"))
  assert_false(table.contains("ZZ"))
  let line = render_jsonl(lay, [row])
  assert_false(line.contains("\"B.A\":\"ZZ\""))
  let b = encode_record(lay, row).unwrap()
  assert_eq(b.to_array()[0], b'\xC3')
}
