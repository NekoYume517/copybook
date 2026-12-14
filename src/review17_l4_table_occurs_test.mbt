///|
/// 手建 occurs>1 的数值布局：render_table 必须按元素展开列（与 decode 的键集一致）。
fn r17l4_occurs_layout() -> RecordLayout raise ParseError {
  let compiled = compile_layout(parse_copybook("01 R.\n  05 A PIC S9(1).\n"))
  let field = { ..compiled.fields[0], occurs: 3, total_length: 3, }
  { ..compiled, byte_length: 3, fields: [field], all_fields: [field], }
}

///|
test "review17 L4: hand-built occurs=3 render_table prints every element" {
  let layout = r17l4_occurs_layout()
  let row = match decode_record(layout, b"\xF1\xF2\xD3") {
    Ok(r) => r
    Err(e) => abort("decode failed: " + e.to_display())
  }
  // decode 的键集：R.A(1..3)
  assert_eq(row.length(), 3)
  assert_true(row.get("R.A(1)") is Some(_))
  assert_true(row.get("R.A(3)") is Some(_))
  let table = render_table(layout, [row])
  assert_false(table.contains("<null>"))
  // 三列，列头带下标
  let lines = table.split("\n").collect()
  let header = lines[0].to_owned()
  assert_true(header.contains("R.A(1)"))
  assert_true(header.contains("R.A(2)"))
  assert_true(header.contains("R.A(3)"))
  // 值 1 / 2 / -3 都出现
  let data = lines[2].to_owned()
  assert_true(data.contains("1"))
  assert_true(data.contains("2"))
  assert_true(data.contains("-3"))
}
