// 第十轮评审 F2（CLI/使用面）：`decode --format table` 把字段里的控制字符
// 原样写进终端。
//
// ## 缺陷形态（修复前）
//
//    01  R.
//        05  NAME  PIC N(3).
//        05  TAG   PIC X(2).
//
// 记录 1 的 `NAME` 是 `U+000A` + "AB"、记录 2 是 `U+001B` + "CD"，表格输出：
//
//     NAME  TAG
//     ----  ---
//     \n 撕成两行 → 后续列全部错位
//     U+001B 原样进终端 → ANSI 序列注入
//
// 同一份数据的 JSONL 侧输出的是 `\n` / `\u001b`。本仓为**错误消息**做过一整轮
// 终端注入治理（CB-19-3），唯独「给人看的表格正文」漏了。

///|
fn r10_table_cell(v : CellValue) -> String raise ParseError {
  let layout = compile_layout(parse_copybook("01 R.\n  05 NAME PIC N(6).\n"))
  let row : Map[String, CellValue] = Map([])
  row["R.NAME"] = v
  render_table(layout, [row])
}

///|
test "review10: 表格单元格里的控制字符转成 \\xHH（与错误消息同一约定）" {
  inspect(escape_cell_controls("A\nB"), content="A\\x0aB")
  inspect(escape_cell_controls("A\tB"), content="A\\x09B")
  inspect(escape_cell_controls("A\u{001B}[2JB"), content="A\\x1b[2JB")
  inspect(escape_cell_controls("A\u{007F}B"), content="A\\x7fB")
  // 可打印字符（含 CJK）原样保留
  inspect(escape_cell_controls("中A"), content="中A")
  inspect(escape_cell_controls(""), content="")
}

///|
test "review10: LF 不再把一行表格撕成两行" {
  let text = r10_table_cell(Text("A\nB"))
  // 表头 + 分隔线 + 1 条数据 = 3 行；修复前是 4 行（被 LF 撕开）
  let mut lines = 0
  for ch in text {
    if ch == '\n' {
      lines = lines + 1
    }
  }
  inspect(lines, content="3")
  assert_true(text.contains("A\\x0aB"))
}

///|
test "review10: ESC 不再原样进终端（终端注入）" {
  let text = r10_table_cell(Text("A\u{001B}[2JB"))
  assert_true(!text.contains("\u{001B}"))
  assert_true(text.contains("A\\x1b[2JB"))
}

///|
test "review10: 转义后列宽按转义文本算，列对齐不被破坏" {
  // 两行数据：一行含 LF（转义成 3 字符），一行是普通文本 —— 表头分隔线长度
  // 必须与最宽的那一列一致，且每行都是等宽字段
  let layout = compile_layout(parse_copybook("01 R.\n  05 NAME PIC N(6).\n"))
  let r1 : Map[String, CellValue] = Map([])
  r1["R.NAME"] = Text("A\nB")
  let r2 : Map[String, CellValue] = Map([])
  r2["R.NAME"] = Text("ABCDEF")
  let text = render_table(layout, [r1, r2])
  let lines = text.split("\n").collect()
  // 表头 "NAME  " / 分隔线 6 个 '-' / 两条数据各 6 列
  inspect(lines[0].length(), content="6")
  inspect(lines[1].length(), content="6")
  inspect(lines[2].length(), content="6")
  inspect(lines[3].length(), content="6")
}
