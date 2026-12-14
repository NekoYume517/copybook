// D4（contradiction）：表格不区分 `Null` 与 `Text("")`，而两者字节结果相反。
//
// `to_display(Null) = ""`、`to_display(Text("")) = ""`，表格里两格一模一样。
// 但在 encode 侧两者的结论**相反**：
//
//     {"R.N":null} / 缺键   → 写默认零（exit 0）
//     {"R.N":""}            → numeric 字段上「本行没有给值」→ 数据错误（exit 1）
//
// 表格是给人看的输出，人在表格上看到两个完全相同的空格，却对应「exit 0」
// 与「exit 1」两种结局 —— 无法从表格判断这一行能不能编码。
//
// 修法：**只在 `render_table` 里**对 `Null` 印显式记号（`<null>`），
// `to_display` 不动（JSONL 的 `null`、`Show` 都依赖它给空串/纯值）。

///|
fn r16d4_layout() -> RecordLayout raise ParseError {
  compile_layout(parse_copybook("01 R.\n  05 N PIC S9(3).\n"))
}

///|
test "review16 D4: a Null cell and an empty-string cell are distinguishable in the table" {
  let layout = r16d4_layout()
  let null_row : Map[String, CellValue] = Map([])
  let empty_row : Map[String, CellValue] = Map([])
  empty_row["R.N"] = Text("")
  let table = render_table(layout, [null_row, empty_row])
  let lines = table.split("\n").collect()
  // 表头 / 分隔线 / 两行数据 / 尾部空串
  let first = lines[2]
  let second = lines[3]
  assert_true(first.contains("<null>"))
  assert_false(second.contains("<null>"))
  assert_true(first != second)
}

///|
test "review16 D4: to_display keeps returning an empty string for Null" {
  // 反向锁：`to_display` 有别的消费者（`Show`、JSONL 的 null 分支、
  // `field_value` 的回退），记号只属于表格。
  assert_eq(CellValue::Null.to_display(), "")
  assert_eq(CellValue::Text("").to_display(), "")
  assert_eq("\{CellValue::Null}", "")
}

///|
test "review16 D4: the two rows really encode to opposite outcomes" {
  // 表格上必须能区分的那两格，在 encode 上一个是 Ok、一个是 Err。
  let layout = r16d4_layout()
  let null_row : Map[String, CellValue] = Map([])
  let empty_row : Map[String, CellValue] = Map([])
  empty_row["R.N"] = Text("")
  assert_true(encode_record(layout, null_row) is Ok(_))
  assert_true(encode_record(layout, empty_row) is Err(_))
  // 而表格输出（修好后）能看出差别
  let table = render_table(layout, [null_row, empty_row])
  let lines = table.split("\n").collect()
  assert_true(lines[2] != lines[3])
}
