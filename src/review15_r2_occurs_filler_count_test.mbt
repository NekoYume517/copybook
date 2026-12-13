// 第十五轮评审 R2（计数口径残留）：组级 `OCCURS` 里的 `FILLER` 在
// `sync_summary().affected_leaves` 里只按**声明**算一次，而记录里它被对齐了
// 多次 —— 汇总数、逐行标注与 `HOLES` 三个数字互相矛盾。
//
// ## 缺陷形态（修复前）
//
// ```
// 01  R.
//     05  T   OCCURS 3 TIMES.
//         10  FILLER PIC S9(4) COMP SYNC.
//         10  A      PIC X(2).
// ```
//
// 实测（`copybook layout`）：
//
//     len=12 affected=1 holes=HOLES: 3 segment(s), 6 byte(s)
//
// 3 个元素各有一个 2 字节的 FILLER 区被对齐 / 成为空洞，`affected_leaves`
// 只说 1。第十四轮评审（L3）把口径统一到「`fields` 的摊平叶子 + `all_fields`
// 里的 FILLER」，但**摊平只重写 `fields`**：`all_fields` 里 FILLER 永远是
// 一条声明一条条目，于是 FILLER 这一半仍是「按声明数」。
//
// ## 修法（口径不变，只补乘数）
//
// FILLER 条目的计数乘上「它所属的最近组级 `OCCURS` 链的展开倍数」。倍数从
// `all_fields` 的**组项**推：组项在 `all_fields` 里保留 `occurs`（组级摊平
// 只改 `fields`）。沿 FILLER 路径的祖先前缀逐层查表相乘，嵌套组级 `OCCURS`
// 因此自然得到乘积。
//
// 契约不变（这里是**计数**口径的修正，不是登记契约的修正）：
//   - FILLER 仍然不进 `fields`；
//   - `all_fields` 里 FILLER 仍是一份条目（不是展开成 N 份）；
//   - 判据其余部分（`is_synced` / `!is_group` / `!declares_redefines` /
//     `sync_alignment_boundary > 0`）一个字都不动。

///|
fn r15r2_layout(src : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(src))
}

///|
/// 按路径在 `all_fields` 里取组项（不用下标，免得依赖排序细节）。
fn r15r2_group(layout : RecordLayout, path : String) -> FieldLayout raise {
  for f in layout.all_fields {
    if f.path == path {
      return f
    }
  }
  fail("no such entry: \{path}")
}

///|
/// 报告里的 `HOLES:` 行（没有就返回空串），用来把两个口径钉在一起。
fn r15r2_holes(report : String) -> String {
  for line in report.split("\n") {
    if line.has_prefix("HOLES:") {
      return line.to_owned()
    }
  }
  ""
}

///|
test "review15(R2): 组级 OCCURS 3 里的 FILLER 按 3 计，与 HOLES 一致" {
  let layout = r15r2_layout(
    "01 R.\n  05 T OCCURS 3 TIMES.\n    10 FILLER PIC S9(4) COMP SYNC.\n    10 A PIC X(2).\n",
  )
  // 前提：记录里确实有 3 个元素（inner=4，total=12）
  inspect(layout.byte_length, content="12")
  let sync = layout.sync_summary()
  // 修复前这里是 1
  inspect(sync.affected_leaves, content="3")
  assert_eq(sync.inert_groups.length(), 0)
  // 与同一份报告的 HOLES 同源
  let holes = r15r2_holes(render_layout(layout))
  assert_true(holes.contains("HOLES: 3 segment(s)"))
  assert_true(holes.contains("6 byte(s)"))
}

///|
test "review15(R2): 嵌套组级 OCCURS 的倍数相乘（2 × 3 = 6）" {
  let layout = r15r2_layout(
    "01 R.\n  05 T OCCURS 2 TIMES.\n    10 U OCCURS 3 TIMES.\n      15 FILLER PIC S9(4) COMP SYNC.\n      15 A PIC X(2).\n  05 Z PIC X(1).\n",
  )
  let sync = layout.sync_summary()
  inspect(sync.affected_leaves, content="6")
  assert_true(
    r15r2_holes(render_layout(layout)).contains("HOLES: 6 segment(s)"),
  )
}

///|
test "review15(R2): 叶子级 FILLER 的 OCCURS 形态不被乘两次（仍是 3）" {
  // 叶子自带 OCCURS 时 `all_fields` 里本来就有 3 条（摊平写进了 all），
  // 祖先链上没有组级 OCCURS —— 乘数必须是 1，不能再乘 3 变成 9。
  let layout = r15r2_layout(
    "01 R.\n  05 FILLER PIC S9(4) COMP SYNC OCCURS 3 TIMES.\n  05 A PIC X(1).\n",
  )
  inspect(layout.sync_summary().affected_leaves, content="3")
}

///|
test "review15(R2): OCCURS 1 与无 OCCURS 的 FILLER 仍各计 1" {
  let one = r15r2_layout(
    "01 R.\n  05 T OCCURS 1 TIMES.\n    10 FILLER PIC S9(4) COMP SYNC.\n    10 A PIC X(2).\n",
  )
  inspect(one.sync_summary().affected_leaves, content="1")
  let plain = r15r2_layout(
    "01 R.\n  05 FILLER PIC S9(4) COMP SYNC.\n  05 A PIC X(2).\n",
  )
  inspect(plain.sync_summary().affected_leaves, content="1")
}

///|
test "review15(R2): 登记契约不变 —— FILLER 不进 fields，all_fields 里仍是一条" {
  let layout = r15r2_layout(
    "01 R.\n  05 T OCCURS 3 TIMES.\n    10 FILLER PIC S9(4) COMP SYNC.\n    10 A PIC X(2).\n",
  )
  // fields 里没有任何 FILLER（契约）
  for f in layout.fields {
    assert_false(f.name == "FILLER")
  }
  // all_fields 里 FILLER 只有一条（不是展开成 3 份）
  let mut fillers = 0
  for f in layout.all_fields {
    if f.name == "FILLER" {
      fillers = fillers + 1
    }
  }
  inspect(fillers, content="1")
  // 组项保留 occurs（倍数就是从它推出来的）
  let g = r15r2_group(layout, "R.T")
  inspect(g.occurs, content="3")
}
