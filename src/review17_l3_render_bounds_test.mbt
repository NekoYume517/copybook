///|
/// 手建 `FieldLayout` occurs=0：五条 codec 入口都报越界，render 不能还输出值。
test "review17 L3: render_jsonl / render_table skip an occurs=0 field" {
  let compiled = compile_layout(parse_copybook("01 R.\n  05 A PIC X(2).\n"))
  let zf : FieldLayout = { ..compiled.fields[0], occurs: 0, total_length: 0, }
  let layout = { ..compiled, byte_length: 0, fields: [zf], all_fields: [zf], }
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Text("AB")
  // 先确认 codec 结论：拒绝
  assert_true(decode_record(layout, b"") is Err(_))
  assert_true(encode_record(layout, row) is Err(_))
  // render 无错误通道：这个越界字段必须被跳过，不产出它的键/列
  let jsonl = render_jsonl(layout, [row])
  assert_false(jsonl.contains("R.A"))
  assert_false(jsonl.contains("AB"))
  let table = render_table(layout, [row])
  assert_false(table.contains("R.A"))
  assert_false(table.contains("AB"))
}

///|
/// 正常布局的 render 输出不变：不越界的字段全部照旧。
test "review17 L3: normal layout render output is unchanged" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(2).\n  05 B PIC 9(2).\n"),
  )
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Text("AB")
  row["R.B"] = Int(7L)
  assert_eq(render_jsonl(layout, [row]), "{\"R.A\":\"AB\",\"R.B\":7}\n")
  assert_eq(render_table(layout, [row]), "A   B\n--  -\nAB  7\n")
}
