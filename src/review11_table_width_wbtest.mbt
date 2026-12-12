// 第十一轮评审 ③：`table` 列宽按码点数算，CJK / 组合字符 / 零宽字符全错位。
//
// ## 缺陷形态（修复前）
//
// ```
// 01  R.
//     05  NAME  PIC N(4).
//     05  TAG   PIC X(3).
// ```
// 记录 1 = `中文` + `XYZ`，记录 2 = `ABCD` + `QQQ`：
//
// ```
// NAME  TAG
// ----  ---
// 中文    XYZ      ← 中文占 4 显示列，代码按 2 码点补 2 空格 → TAG 少两格
// ABCD  QQQ
// ```
//
// 现在 `render_table` 与 `pad_left/pad_right` 一律按 `display_width`（终端列数）
// 计算：宽字符 2、组合/零宽 0、其余 1。JSONL 侧数据本来是对的，只有排版错。

///|
fn r11_table_of(
  cpy : String,
  rows : Array[Array[String]],
) -> String raise ParseError {
  let layout = compile_layout(parse_copybook(cpy))
  let out : Array[Map[String, CellValue]] = []
  for cells in rows {
    let m : Map[String, CellValue] = Map([])
    for i, cell in cells {
      m[layout.fields[i].path] = Text(cell)
    }
    out.push(m)
  }
  render_table(layout, out)
}

///|
/// 报告里每一行的显示宽度（用来断言「列真的对齐了」，而不是只比字节）。
fn r11_widths(text : String) -> Array[Int32] {
  let out : Array[Int32] = []
  for line in text.split("\n") {
    if line.length() > 0 {
      out.push(display_width(line))
    }
  }
  out
}

///|
test "review11: char_display_width —— 宽 2 / 窄 1 / 组合与零宽 0" {
  inspect(char_display_width('A'), content="1")
  inspect(char_display_width('中'), content="2")
  inspect(char_display_width('ア'), content="2")
  inspect(char_display_width('，'), content="2") // U+FF0C 全宽逗号
  inspect(char_display_width('\u{0301}'), content="0") // combining acute
  inspect(char_display_width('\u{200B}'), content="0") // zero width space
  inspect(char_display_width('\u{FE0F}'), content="0") // variation selector
  inspect(display_width("中文"), content="4")
  inspect(display_width("e\u{0301}"), content="1")
  inspect(display_width("ABC"), content="3")
}

///|
test "review11: CJK 表格每行显示宽度相等" {
  let cpy = "01  R.\n    05  NAME  PIC N(4).\n    05  TAG   PIC X(3).\n"
  let text = r11_table_of(cpy, [["中文", "XYZ"], ["ABCD", "QQQ"]])
  let ws = r11_widths(text)
  // 表头 / 分隔线 / 两条数据行：全部同一显示宽度
  let mut i = 1
  while i < ws.length() {
    inspect(ws[i], content=ws[0].to_string())
    i = i + 1
  }
  // 修复前第三条（含中文那行）会比其它行宽 2
  assert_true(ws.length() == 4)
}

///|
test "review11: 组合字符 / 零宽字符行也对齐" {
  let cpy = "01  R.\n    05  ID    PIC X(2).\n    05  NAME  PIC N(4).\n"
  let text = r11_table_of(cpy, [["C3", "e\u{0301}"], ["D4", "\u{200B}ABC"]])
  let ws = r11_widths(text)
  let mut i = 1
  while i < ws.length() {
    inspect(ws[i], content=ws[0].to_string())
    i = i + 1
  }
}

///|
test "review11: 纯 ASCII 表格逐字节不变（不让宽度表改到老输出）" {
  let cpy = "01  R.\n    05  NAME  PIC X(4).\n    05  N  PIC 9(3).\n"
  let text = r11_table_of(cpy, [["AB", "5"], ["ABCD", "123"]])
  // 数值右对齐、文本左对齐，与 0.1.14 逐字节一致
  inspect(text, content="NAME  N  \n----  ---\nAB      5\nABCD  123\n")
}
