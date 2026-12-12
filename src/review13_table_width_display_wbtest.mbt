// 第十二轮评审 O1：`render_table` 的列宽「判据用显示宽度、赋值用码点数」——
// CJK 列仍然错位，分隔线比表头短。
//
// ## 缺陷形态（修复前）
//
// ```
// 01  R.
//     05  NAME1  PIC N(3).
//     05  C2     PIC X(2).
// ```
//
// 两条 8 字节记录 `4E2D 6587 4E2D C2C2` / `0061 0062 0063 C4C4`，
// `decode --format table` 实测：
//
// ```
// NAME1  C2
// ---  --
// 中文中  BB
// abc  DD
// ```
//
// 三行三种相位（表头 5+2、分隔线 3+2、CJK 行 6+2、ASCII 行 3+2）。
//
// 根因是 `render_table` 的列宽循环：
//
//     if display_width(t) > widths[i] { widths[i] = t.length() }
//
// **判据是显示宽度、赋值是码点数**：`中文中` 显示 6 列、码点 3 个，于是该列
// 宽度被写成 3 —— 比表头 `NAME1`(5) 还窄。之后表头/分隔线/数据行各按各的
// 尺子补空格（`pad_right` 按显示宽度、分隔线按 widths 个数）。
//
// 这是第十一轮「表格改按显示宽度」的漏改一处：`pad_left` / `pad_right` 已经
// 按 `display_width` 补空格，只有这个赋值还留着 `String::length()`。

///|
/// 用真实字节走一遍 decode → table（与 CLI `decode --format table` 同一条路）。
fn r13_o1_table(cpy : String, data : Bytes) -> String raise ParseError {
  let layout = compile_layout(parse_copybook(cpy))
  let rows = decode_records(layout, data, layout.byte_length).unwrap()
  render_table(layout, rows)
}

///|
/// 直接给单元格文本（纯 ASCII 对照用，不经过解码器）。
fn r13_o1_table_of(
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
fn r13_o1_widths(text : String) -> Array[Int32] {
  let out : Array[Int32] = []
  for line in text.split("\n") {
    if line.length() > 0 {
      out.push(display_width(line))
    }
  }
  out
}

///|
test "review13(O1): CJK 表格四行逐字符锁定（列宽 = max(5,6,3) = 6）" {
  // 锁：`NAME1 / C2` + `中文中 BB` / `abc DD` 两条 8 字节记录的整张表，
  // 逐字符比对。修复前是 `NAME1  C2` / `---  --` / `中文中  BB` / `abc  DD`。
  let cpy = "01  R.\n    05  NAME1  PIC N(3).\n    05  C2     PIC X(2).\n"
  let data = b"\x4E\x2D\x65\x87\x4E\x2D\xC2\xC2\x00\x61\x00\x62\x00\x63\xC4\xC4"
  inspect(
    r13_o1_table(cpy, data),
    content="NAME1   C2\n------  --\n中文中  BB\nabc     DD\n",
  )
}

///|
test "review13(O1): CJK 表每行显示宽度一致（不许三行三种相位）" {
  // 锁：不依赖具体字节的判据 —— 表头、分隔线、每条数据行的终端列数必须相等。
  // 修复前 5+2、3+2、6+2、3+2 四种宽度并存。
  let cpy = "01  R.\n    05  NAME1  PIC N(3).\n    05  C2     PIC X(2).\n"
  let data = b"\x4E\x2D\x65\x87\x4E\x2D\xC2\xC2\x00\x61\x00\x62\x00\x63\xC4\xC4"
  let ws = r13_o1_widths(r13_o1_table(cpy, data))
  inspect(ws.length(), content="4")
  let mut i = 1
  while i < ws.length() {
    inspect(ws[i], content=ws[0].to_string())
    i = i + 1
  }
  // 列宽 = max(表头 "NAME1"=5, "中文中"=6, "abc"=3) + 2 + max("C2"=2, "BB"=2)
  inspect(ws[0], content="10")
}

///|
test "review13(O1): 纯 ASCII 表格逐字节不变（不让修法改到老输出）" {
  // 锁：纯 ASCII 的排版与 review11 那条对照测试逐字节相同 —— 修法只能把
  // 赋值换成 display_width，不许顺手改列宽来源、对数/文本对齐等其它口径。
  let cpy = "01  R.\n    05  NAME  PIC X(4).\n    05  N  PIC 9(3).\n"
  inspect(
    r13_o1_table_of(cpy, [["AB", "5"], ["ABCD", "123"]]),
    content="NAME  N  \n----  ---\nAB      5\nABCD  123\n",
  )
}
