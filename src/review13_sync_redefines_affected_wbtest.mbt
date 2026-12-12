// 第十二轮评审 O2：`sync_summary` 把带 SYNC 的 REDEFINES 视图算成「受影响」，
// 同一份报告自相矛盾。
//
// ## 缺陷形态（修复前）
//
// ```
// 01  R.
//     05  A   PIC X(4).
//     05  B   REDEFINES A PIC S9(4) COMP SYNC.
//     05  C   PIC X(1).
// ```
//
// 实测（`copybook layout`）：
//
// ```
//      0       2       1  S9(4) COMP        R.B   [SYNC: REDEFINES view, no slack inserted (source must align it)]
//
// NOTE: 1 field(s) declare SYNC/SYNCHRONIZED. ... slack bytes are inserted immediately
//       before each such item ...
// ```
//
// 两句话互相否证：逐行标注说「没插 slack」，汇总 NOTE 说「插了 slack、偏移与
// 真实 z/OS 一致」。而这份布局 5 字节、**零个 HOLES** —— 一个字节都没动。
//
// 根因：`sync_summary` 数受影响基本项时只判
// `is_synced && !is_group && sync_alignment_boundary(pic) > 0`，漏了布局层
// 真正用的那一条判据 `spec.redefines is None`（视图自身 sync_m = 0，不参与
// 对齐）。逐行标注用 `declares_redefines` 判对了，汇总没跟上 —— 同一个结论
// 两个判据。
//
// ## 顺带（同一条 NOTE 的另一半）
//
// `(slack bytes precede this item)` 对**本来就落在 m 的倍数上**的项也是假话：
// `05 A PIC X(2). 05 B PIC S9(4) COMP SYNC.` 里 B 自然落在 offset 2，布局层
// 一字节 slack 都没插（没有 HOLES），标注却说「slack 在本项之前」。判据必须看
// **真实 offset**：本项起点与前一个已占用字节区的末端之间**有没有空隙**。
// 只看 `offset % m == 0` 是不够的 —— 插过 slack 的项同样落在 m 的倍数上
// （`A X(1)` + `B S9(4) SYNC` 的 B@2 就带着 1 字节 slack），那样会把最常见
// 的真 slack 情形误判成「本来就在边界上」，与 `sync_clause_test.mbt` 锁住的
// 文案方向相反。

///|
fn r13_o2_layout(src : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(src))
}

///|
/// 取 `render_layout` 里包含某字段路径的那一行。
fn r13_o2_line_of(report : String, needle : String) -> String {
  for line in report.split("\n") {
    if line.contains(needle) {
      return line.to_owned()
    }
  }
  ""
}

///|
test "review13(O2): REDEFINES 视图不参与对齐 —— affected_leaves 必须是 0" {
  // 锁：视图自身带 SYNC 时不计入受影响基本项；逐行注解照旧说「视图不插 slack」，
  // 汇总 NOTE 不许再谎称「slack bytes are inserted」。
  let layout = r13_o2_layout(
    "01  R.\n    05  A   PIC X(4).\n    05  B   REDEFINES A PIC S9(4) COMP SYNC.\n    05  C   PIC X(1).\n",
  )
  // 前提：布局一个字节都没动（没有 slack、也没有洞）。
  inspect(layout.byte_length, content="5")
  let sync = layout.sync_summary()
  inspect(sync.affected_leaves, content="0")
  let rendered = render_layout(layout)
  // 逐行标注必须照旧（不是把注解一起关掉）。
  assert_true(
    r13_o2_line_of(rendered, "R.B").contains(
      "[SYNC: REDEFINES view, no slack inserted (source must align it)]",
    ),
  )
  // 汇总 NOTE 与逐行标注必须同一结论。
  assert_false(rendered.contains("slack bytes are inserted"))
  assert_false(rendered.contains("HOLES:"))
}

///|
test "review13(O2): 同一布局里的普通 SYNC 基本项照数（别把整份汇总关掉）" {
  // 锁：排除视图**不等于**排除所有 SYNC —— 同一份布局里 E 是真被对齐的叶子
  // （offset 5 起、插 1 字节 slack 落到 6），affected_leaves 必须是 1。
  let layout = r13_o2_layout(
    "01  R.\n    05  A   PIC X(4).\n    05  B   REDEFINES A PIC S9(4) COMP SYNC.\n    05  D   PIC X(1).\n    05  E   PIC S9(4) COMP SYNC.\n",
  )
  inspect(layout.find("R.B").unwrap().offset, content="0")
  inspect(layout.find("R.D").unwrap().offset, content="4")
  inspect(layout.find("R.E").unwrap().offset, content="6")
  let sync = layout.sync_summary()
  inspect(sync.affected_leaves, content="1")
  let rendered = render_layout(layout)
  assert_true(rendered.contains("NOTE: 1 field(s) declare SYNC/SYNCHRONIZED"))
  assert_true(rendered.contains("slack bytes are inserted"))
}

///|
test "review13(O2): 组内只有视图受 SYNC 时，空声明警告必须出现" {
  // 锁：inert（「无效果」）判据同样要排除视图。组级 SYNC 只落到一个 REDEFINES
  // 视图上 = 一个基本项都没被对齐 —— 必须报「空声明」，而不是沉默。
  let layout = r13_o2_layout(
    "01  R.\n    05  G   SYNC.\n        10  A   PIC X(4).\n        10  B   REDEFINES A PIC S9(4) COMP.\n",
  )
  let sync = layout.sync_summary()
  inspect(sync.affected_leaves, content="0")
  assert_eq(sync.inert_groups, ["R.G"])
  let rendered = render_layout(layout)
  assert_true(rendered.contains(layout_sync_inert_warning(sync.inert_groups)))
}

///|
test "review13(O2): 本来就落在边界上的项不许说「slack 在本项之前」" {
  // 锁：A 占 [0,2)，B 自然落在 offset 2（2 的倍数），布局层没插任何 slack
  // （无 HOLES）—— 文案必须说「本来就在边界上」。
  let layout = r13_o2_layout(
    "01  R.\n    05  A   PIC X(2).\n    05  B   PIC S9(4) COMP SYNC.\n",
  )
  inspect(layout.find("R.B").unwrap().offset, content="2")
  let rendered = render_layout(layout)
  assert_false(rendered.contains("HOLES:"))
  let line = r13_o2_line_of(rendered, "R.B")
  assert_true(line.contains("aligned to 2-byte boundary"))
  assert_true(line.contains("already aligned at offset 2"))
  assert_false(line.contains("slack bytes precede this item"))
}

///|
test "review13(O2): 真插了 slack 的项仍说「slack 在本项之前」（反向）" {
  // 锁：上一条的修法不许把最常见的情形改坏 —— `A X(1)` 的 B 落在奇数位，
  // 布局层插 1 字节 slack 到 offset 2，文案必须保持原样（`sync_clause_test.mbt`
  // 与本条的对照）。
  let layout = r13_o2_layout(
    "01  R.\n    05  A   PIC X(1).\n    05  B   PIC S9(4) COMP SYNC.\n",
  )
  inspect(layout.find("R.B").unwrap().offset, content="2")
  let line = r13_o2_line_of(render_layout(layout), "R.B")
  assert_true(
    line.contains(
      "[SYNC: aligned to 2-byte boundary (slack bytes precede this item)]",
    ),
  )
  assert_false(line.contains("already aligned"))
}
