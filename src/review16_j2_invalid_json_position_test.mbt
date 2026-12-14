// 本轮（J2，cosmetic）：坏 JSON 的位置信息被丢掉。
//
// ## 缺陷形态（修复前）
//
// `parse_jsonl_row_indexed` 的 catch 写成 `_ => return Err("invalid JSON")`，
// 于是三种完全不同的坏 JSON 输出逐字相同：
//
//   缺逗号   {"R.A":"AB" "N":1}
//   未闭合   {"R.A":"AB"
//   前导零   {"R.A":"AB","N":012}
//
// 三条都是 `invalid JSON`，用户既不知道错在哪、也不知道错法不同。底层
// `@json.parse` 抛的 `ParseError` **带位置**（`Invalid character '…' at line
// 1, column 7` / `Unexpected end of file` / `Invalid number 012 at line 1,
// column 17`）—— 信息本来就有，被 catch 扔了。
//
// ## 修法
//
// 把底层消息拼进返回串：`invalid JSON: {e.to_string()}`。CLI 的前缀仍是
// `encode: line N:`（`cmd/copybook/main.mbt` 负责，逐行报错未改动）。

///|
fn review16_j2_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook("01 R.\n    05 A PIC X(4).\n    05 N PIC S9(3).\n"),
  )
}

///|
fn review16_j2_msg(layout : RecordLayout, line : String) -> String {
  match parse_jsonl_row(layout, line) {
    Ok(_) => "ok"
    Err(e) => e.to_display()
  }
}

///|
test "review16(J2): 缺逗号的坏 JSON 报出底层行列位置" {
  let layout = review16_j2_layout()
  let msg = review16_j2_msg(layout, "{\"R.A\":\"AB\" \"N\":1}")
  assert_true(msg.contains("invalid JSON"))
  // 修复前这里没有任何位置信息
  assert_true(msg.contains("column"))
  assert_true(msg.contains("line 1"))
}

///|
test "review16(J2): 三种坏 JSON 不再给出逐字相同的消息" {
  let layout = review16_j2_layout()
  let missing_comma = review16_j2_msg(layout, "{\"R.A\":\"AB\" \"N\":1}")
  let unterminated = review16_j2_msg(layout, "{\"R.A\":\"AB\"")
  let leading_zero = review16_j2_msg(layout, "{\"R.A\":\"AB\",\"N\":012}")
  // 三条都必须报错（坏输入不许被放过）
  assert_true(missing_comma != "ok")
  assert_true(unterminated != "ok")
  assert_true(leading_zero != "ok")
  // 修复前三条逐字相同，全部是 "invalid JSONL row: invalid JSON"
  assert_true(missing_comma != unterminated)
  assert_true(missing_comma != leading_zero)
  assert_true(unterminated != leading_zero)
  // 前导零是数值语法错，底层也带位置
  assert_true(leading_zero.contains("column"))
}

///|
test "review16(J2): 合法行与坏行的裁决不变" {
  let layout = review16_j2_layout()
  assert_eq(review16_j2_msg(layout, "{\"R.A\":\"AB\",\"N\":1}"), "ok")
  // 顶层不是对象时既有错误路径优先（不许被 JSON 语法错误顶掉）
  let flat = review16_j2_msg(layout, "42")
  assert_true(flat.contains("must be an object"))
}
