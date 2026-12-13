// 第十四轮评审 · layout 域 L7 的白盒部分。
//
// 黑盒测试（`review14_layout_test.mbt`）逐字符锁住了表格文本；这里再直接锁
// 宽度表本身：`char_display_width` 漏了非 BMP 的宽字符区间，于是
// `PIC N(2)` 里的 U+1F680 被算成 1 列，表格数据行比表头/分隔线多 1 列。
//
// 需要白盒的两个理由：
//   1. `char_display_width` / `display_width` 是包内函数，黑盒测试看不见；
//   2. 「三行终端列数相等」这条判据本身就要拿宽度函数去量 —— 用码点数
//      （`String::length()`）量，非 BMP 字符恰好是 2 个 UTF-16 码元，会把
//      **修复前的错**算成对的，测试就永远绿。

///|
fn r14w_lines(text : String) -> Array[String] {
  let out : Array[String] = []
  for line in text.split("\n") {
    if line.length() > 0 {
      out.push(line.to_owned())
    }
  }
  out
}

///|
fn r14w_widths(text : String) -> Array[Int32] {
  let out : Array[Int32] = []
  for line in r14w_lines(text) {
    out.push(display_width(line))
  }
  out
}

///|
/// 直接给单元格文本做一张表（不经过解码器，专测排版）。
fn r14w_table_of(cpy : String, rows : Array[Array[String]]) -> String raise {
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
/// 非 BMP 宽字符的显示宽度必须是 2。
///
/// 区间表此前只到 `1F300–1F64F` / `1F900–1F9FF`：火箭（1F680）、
/// 交通类（1F6xx）、区域指示符（1F1E6–1F1FF）、1FA70–1FAFF 全落空 → 算成 1。
test "review14(L7): 非 BMP 宽字符 = 2 列（补齐 1F680/1F6xx/1FAxx/1F1Exx）" {
  inspect(char_display_width('\u{1F680}'), content="2") // 🚀 rocket
  inspect(char_display_width('\u{1F6B2}'), content="2") // 🚲 bicycle
  inspect(char_display_width('\u{1F5A5}'), content="2") // 🖥 desktop
  inspect(char_display_width('\u{1FA80}'), content="2") // 🪀 yo-yo
  inspect(char_display_width('\u{1F1E6}'), content="2") // 🇦 regional indicator A
  inspect(char_display_width('\u{1F1F8}'), content="2") // 🇸 regional indicator S
  inspect(char_display_width('\u{1F004}'), content="2") // 🀄 mahjong red dragon
  inspect(char_display_width('\u{1F0CF}'), content="2") // 🃏 joker
  // 非宽的非 BMP 字符仍是 1（不许为了修上面把整片 SMP 都判宽）。
  inspect(char_display_width('\u{1D400}'), content="1") // 𝐀 mathematical bold A (N)
  inspect(char_display_width('\u{1F650}'), content="1") // 🙐 ornamental dingbat (N)
}

///|
/// 代理对必须按**一个码点**算宽度：`display_width("🚀") == 2`，不是 1（拆开后
/// 两个代理各自 1）也不是 4。MoonBit 的 `for ch in s` 已按码点迭代（实测
/// `Char::to_int()` 得到 0x1F680），这里把这件事锁住，防止将来有人改成逐码元。
test "review14(L7): 非 BMP 字符按一个码点算宽度（display_width 不是逐码元）" {
  inspect("\u{1F680}".length(), content="2") // UTF-16 码元数 = 2
  inspect(display_width("\u{1F680}"), content="2") // 显示列数 = 2，不是 4
  inspect(display_width("A\u{1F680}B"), content="4")
}

///|
/// L7 的回归判据：`PIC N(2)` 里放非 BMP 宽字符时，表格**三行终端列数相等**。
///
/// 修复前：表头 4 列（`A  B`）、分隔线 4 列（`-  -`）、数据行 5 列（`🚀  Z`）。
/// 列宽 = max(表头 "A"=1, "🚀"=2) = 2，三行都应是 5 列。
test "review14(L7): 非 BMP 宽字符表格三行终端列数相等" {
  let cpy = "01  R.\n    05  A   PIC N(2).\n    05  B   PIC X(1).\n"
  let ws = r14w_widths(r14w_table_of(cpy, [["\u{1F680}", "Z"]]))
  inspect(ws.length(), content="3")
  let mut i = 1
  while i < ws.length() {
    inspect(ws[i], content=ws[0].to_string())
    i = i + 1
  }
  // 2 + 2 + 1
  inspect(ws[0], content="5")
}

///|
/// 同一条回归的对照：BMP 宽字符（中）本来就对，修法不许把它改坏。
test "review14(L7): BMP 宽字符表格三行终端列数相等（对照，修法不许改坏）" {
  let cpy = "01  R.\n    05  A   PIC N(2).\n    05  B   PIC X(1).\n"
  let ws = r14w_widths(r14w_table_of(cpy, [["\u{4E2D}", "Z"]]))
  inspect(ws.length(), content="3")
  inspect(ws[0], content="5")
  inspect(ws[1], content="5")
  inspect(ws[2], content="5")
}

///|
/// 端到端：走真实字节 `decode → render_table`（与 CLI `decode --format table`
/// 同一条路），`PIC N(2)` 的两个字节对是 U+1F680 的 UTF-16BE 代理对。
///
/// `D8 3D DE 80` 是 🚀 的代理对：只要解码器按码点组装、宽度表按码点算，
/// 表格就与 BMP 宽字符逐字符同形。这条同时守住「代理对不许被拆成两个码元
/// 各算 1 列」。
test "review14(L7): 真实 decode → table 路径（UTF-16BE 代理对）逐字符对齐" {
  let layout = compile_layout(
    parse_copybook("01  R.\n    05  A   PIC N(2).\n    05  B   PIC X(1).\n"),
  )
  let rows = decode_records(layout, b"\xD8\x3D\xDE\x80\xE9", layout.byte_length).unwrap()
  inspect(render_table(layout, rows), content="A   B\n--  -\n\u{1F680}  Z\n")
}
