// 第十一轮评审 ①：SYNC 逐行标注对「REDEFINES 视图的下属基本项」说了假话。
//
// ## 缺陷形态（修复前）
//
// ```
// 01  R.
//     05  F   PIC S9(1) COMP-3.
//     05  V   REDEFINES F.
//         10  K   PIC S9(1) COMP-3.
//         10  B   PIC S9(4) COMP SYNC.
// ```
// 实测 `R.V.B` 在 **offset 2**（`K` 占 [1,2)，自然落点 1），即**确实插了 1 字节
// slack**；同一行的 OFFSET 列和末尾 HOLDES 都证明它被对齐了，而括号里写的是
// `no slack inserted`。
//
// 根因：渲染层用继承的 `is_redefining`（视图的下属项也是 true）判「是不是视图」；
// 布局层用的是 `spec.redefines is None`（本项自身）。现在 `FieldLayout` 多一个
// 不继承的 `declares_redefines`，渲染层改用它。

///|
fn r11_sync_layout(src : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(src))
}

///|
/// 取 `render_layout` 里包含某字段路径的那一行。
fn r11_line_of(report : String, needle : String) -> String {
  for line in report.split("\n") {
    if line.contains(needle) {
      return line.to_owned()
    }
  }
  ""
}

///|
test "review11: REDEFINES 组里的 SYNC 基本项 —— 标注必须说「已对齐」" {
  let layout = r11_sync_layout(
    "01  R.\n    05  F   PIC S9(1) COMP-3.\n    05  V   REDEFINES F.\n        10  K   PIC S9(1) COMP-3.\n        10  B   PIC S9(4) COMP SYNC.\n",
  )
  let b = layout.find("R.V.B").unwrap()
  // 事实：确实对齐到 2 字节边界（K 在 [1,2)，B 落到 2）
  inspect(b.offset, content="2")
  let line = r11_line_of(render_layout(layout), "R.V.B")
  assert_true(line.contains("aligned to 2-byte boundary"))
  // 反向：不许再出现「未插 slack」那句话
  assert_true(!line.contains("no slack inserted"))
}

///|
test "review11: 视图自身（叶子视图写了 REDEFINES）—— 标注必须说「不插 slack」" {
  let layout = r11_sync_layout(
    "01  R.\n    05  A   PIC X(4).\n    05  B   REDEFINES A PIC S9(4) COMP SYNC.\n",
  )
  let b = layout.find("R.B").unwrap()
  // 视图起点 = 目标起点，一律 0，没有 slack
  inspect(b.offset, content="0")
  let line = r11_line_of(render_layout(layout), "R.B")
  assert_true(line.contains("REDEFINES view, no slack inserted"))
}

///|
test "review11: 普通 SYNC 基本项照旧说「已对齐」" {
  let layout = r11_sync_layout(
    "01  R.\n    05  A   PIC X(1).\n    05  B   PIC S9(4) COMP SYNC.\n",
  )
  let b = layout.find("R.B").unwrap()
  inspect(b.offset, content="2")
  assert_true(
    r11_line_of(render_layout(layout), "R.B").contains(
      "aligned to 2-byte boundary",
    ),
  )
}

///|
test "review11: DISPLAY 上的 SYNC 说「对此 USAGE 无效」" {
  let layout = r11_sync_layout("01  R.\n    05  A   PIC X(4) SYNC.\n")
  let line = r11_line_of(render_layout(layout), "R.A")
  assert_true(line.contains("no effect for this USAGE"))
}

///|
test "review11: 标注方向与实测 offset 一致（跨四种形态扫一遍）" {
  // 判据不能只比文案：对每个 SYNC 字段，用 offset 反推「是否真的对齐」，
  // 断言文案方向与之一致。m>0 且非视图 → offset 必是 m 的倍数。
  let layout = r11_sync_layout(
    "01  R.\n    05  A   PIC X(1).\n    05  B   PIC S9(4) COMP SYNC.\n    05  F   PIC S9(1) COMP-3.\n    05  V   REDEFINES F.\n        10  K   PIC S9(1) COMP-3.\n        10  D   PIC S9(4) COMP SYNC.\n",
  )
  let report = render_layout(layout)
  for f in layout.fields {
    if f.is_synced {
      let line = r11_line_of(report, f.path)
      if line.contains("aligned to") {
        assert_true(f.offset % 2 == 0)
      }
    }
  }
}
