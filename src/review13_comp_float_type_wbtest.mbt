// 第十二轮评审 O4：无 PIC 的 COMP-1 / COMP-2 在报告 TYPE 列被渲染成
// `9(0) COMP-1` / `9(0) COMP-2`。
//
// ## 缺陷形态（修复前）
//
// ```
// 01  R.
//     05  F1  COMP-1.
//     05  F2  COMP-2.
// ```
//
// 实测（`copybook layout`）：
//
// ```
//      0       4       1  9(0) COMP-1       R.F1
//      4       8       1  9(0) COMP-2       R.F2
// ```
//
// 源文件里根本没有 PIC：解析层（`parser.mbt` 的 `None => match explicit_usage`）
// 给这种「裸浮点」合成一个占位的 Numeric PIC（digits / scale / storage_digits
// 全 0、pic_text 就是 "COMP-1"/"COMP-2"）。`pic_type_name` 的 Numeric 支路
// 不认识这个占位，照常规展开 `9(digits)` —— 于是 TYPE 列印出一句源里不存在、
// 而且不是合法 COBOL 图画的 `9(0)`。
//
// 修法只在 Numeric 支路加一个前置判断：**digits == 0 且 usage 是 COMP-1 /
// COMP-2** 时不展开 9(n) 前缀，直接给 usage 名。后续评审确认 IBM 规定
// COMP-1/2 基本项不得写 PICTURE，因此 `PIC 9(4) COMP-1` 现在在解析期拒绝。

///|
fn r13_o4_layout(src : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(src))
}

///|
/// 取 `render_layout` 里包含某字段路径的那一行。
fn r13_o4_line_of(report : String, needle : String) -> String {
  for line in report.split("\n") {
    if line.contains(needle) {
      return line.to_owned()
    }
  }
  ""
}

///|
test "review13(O4): 裸 COMP-1 / COMP-2 印 usage 名，不印 9(0)" {
  // 锁：源里没有 PIC 的浮点项，TYPE 列只有 `COMP-1` / `COMP-2`。
  let layout = r13_o4_layout(
    "01  R.\n    05  F1  COMP-1.\n    05  F2  COMP-2.\n",
  )
  let f1 = layout.find("R.F1").unwrap()
  let f2 = layout.find("R.F2").unwrap()
  // 前提：解析层合成的占位 PIC 就是这个形状（digits / scale / storage 全 0）。
  inspect(f1.pic.digits, content="0")
  inspect(f1.pic.scale, content="0")
  inspect(f1.pic.storage_digits, content="0")
  inspect(
    match f1.pic.usage {
      Comp1 => "Comp1"
      _ => "other"
    },
    content="Comp1",
  )
  inspect(
    match f2.pic.usage {
      Comp2 => "Comp2"
      _ => "other"
    },
    content="Comp2",
  )
  inspect(pic_type_name(f1.pic), content="COMP-1")
  inspect(pic_type_name(f2.pic), content="COMP-2")
  let rendered = render_layout(layout)
  inspect(
    r13_o4_line_of(rendered, "R.F1"),
    content="     0       4       1  COMP-1            R.F1",
  )
  inspect(
    r13_o4_line_of(rendered, "R.F2"),
    content="     4       8       1  COMP-2            R.F2",
  )
  assert_false(rendered.contains("9(0)"))
}

///|
/// 解析失败时的诊断文本；成功则返回空串。
fn r13_o4_parse_err(src : String) -> String {
  try {
    let _ = parse_copybook(src)
    ""
  } catch {
    e => e.to_display()
  } noraise {
    _ => ""
  }
}

///|
test "review13(O4): PIC 与 COMP-1 / COMP-2 组合按 IBM 规则拒绝" {
  // IBM《Computational items》：COMP-1/2 基本项不得带 PICTURE。
  // 旧实现接受 `PIC S9(4) COMP-1` 并把位数/SIGN 当摆设；现在解析期拒绝，
  // 裸 COMP-1/2（上面那个用例）仍合法且 TYPE 列只印 usage 名。
  for
    src in [
      "01  R.\n    05  F1  PIC 9(4) COMP-1.\n", "01  R.\n    05  F2  PIC 9(8) COMP-2.\n",
      "01  R.\n    05  F3  PIC S9(4) COMP-1.\n",
    ] {
    let msg = r13_o4_parse_err(src)
    assert_true(msg.contains("PIC"))
    assert_true(msg.contains("COMP-1") || msg.contains("COMP-2"))
  }
}

///|
test "review13(O4): 裸浮点的宽度仍是 4 / 8 字节（修法不碰布局）" {
  // 锁：TYPE 列的文案修正不许连带改动字节数 —— COMP-1 占 4、COMP-2 占 8。
  let layout = r13_o4_layout(
    "01  R.\n    05  F1  COMP-1.\n    05  F2  COMP-2.\n",
  )
  inspect(layout.find("R.F1").unwrap().byte_length, content="4")
  inspect(layout.find("R.F2").unwrap().byte_length, content="8")
  inspect(layout.byte_length, content="12")
}
