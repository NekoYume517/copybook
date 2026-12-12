// 第十二轮评审 O3：组级 SYNC 的空声明警告说 `contain no basic item`，但组里
// 确有基本项。
//
// ## 缺陷形态（修复前）
//
// ```
// 01  R.
//     05  G   SYNC.
//         10  TX  PIC X(2).
// ```
//
// 实测（`copybook layout`）：
//
// ```
//      0       2       1  X(2) DISPLAY      R.G.TX   [SYNC: no effect for this USAGE]
//
// WARNING: 1 group item(s) declare SYNC/SYNCHRONIZED but contain no basic item: R.G.
//          No offset changes; the declaration has no effect on this layout.
// ```
//
// 两句都出自本仓自己的输出：逐行标注承认 `R.G.TX` **是**一个基本项（它有 PIC、
// 占 2 字节、被列进字段表），紧接着的警告却断言组里「no basic item」。
// 事实是「组里没有任何基本项**受这条 SYNC 影响**」（DISPLAY 不参与对齐），
// 不是「组里没有基本项」。
//
// 修法只动文案（判据与计数 `sync_summary` 本来就对）：把断言改成「组内没有任何
// 基本项受它影响」，并把两种原因写进括号（DISPLAY / COMP-3 不对齐；REDEFINES
// 视图由源程序对齐）。`inert_groups` 的口径不变。

///|
fn r13_o3_layout(src : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(src))
}

///|
test "review13(O3): 组级 SYNC 的警告不许否认组里有基本项" {
  // 锁：`05 G SYNC. / 10 TX PIC X(2).` 的警告文案 —— 必须说「组内没有基本项
  // 受该 SYNC 影响」，不许说「组里没有基本项」。
  let layout = r13_o3_layout(
    "01  R.\n    05  G   SYNC.\n        10  TX  PIC X(2).\n",
  )
  // 前提：组里**确实**有一个基本项，而且它没被这条 SYNC 点亮。
  inspect(layout.fields.length(), content="1")
  inspect(layout.find("R.G.TX").unwrap().path, content="R.G.TX")
  let sync = layout.sync_summary()
  inspect(sync.affected_leaves, content="0")
  assert_eq(sync.inert_groups, ["R.G"])
  let warning = layout_sync_inert_warning(sync.inert_groups)
  // 锁 1：不许再断言「组里没有基本项」。
  assert_false(warning.contains("contain no basic item"))
  // 锁 2：必须说清「组内没有任何基本项受它影响」。
  assert_true(warning.contains("no basic item inside them is affected"))
  // 锁 3：保留可定位的名字与「无影响」结论（CLI 侧两条测试靠这两段）。
  assert_true(warning.contains("R.G"))
  assert_true(warning.contains("no effect on this layout"))
  // 锁 4：report 必须逐字用同一个实现，不许另写一句。
  assert_true(render_layout(layout).contains(warning))
}

///|
test "review13(O3): 多个空声明组一次点名两个（不丢路径）" {
  // 锁：文案改动不许把 `\{joined}` 那段丢掉 —— 两个空声明组都要出现在同一行。
  let layout = r13_o3_layout(
    "01  R.\n    05  G1  SYNC.\n        10  TX  PIC X(2).\n    05  G2  SYNC.\n        10  TY  PIC X(2).\n",
  )
  let sync = layout.sync_summary()
  inspect(sync.affected_leaves, content="0")
  assert_eq(sync.inert_groups, ["R.G1", "R.G2"])
  let warning = layout_sync_inert_warning(sync.inert_groups)
  assert_true(warning.contains("2 group item(s)"))
  assert_true(warning.contains("R.G1, R.G2"))
}

///|
test "review13(O3): 组级 SYNC 真的对齐了基本项时不许报空声明（反向）" {
  // 锁：上一条的文案改动不许让这条警告变成「总是打」。
  // `05 A PIC X(1).` 让组从奇数位开始，组内的 COMP 基本项确实被插了 1 字节
  // slack（TX 从自然落点 1 移到 2）。
  let layout = r13_o3_layout(
    "01  R.\n    05  A   PIC X(1).\n    05  G   SYNC.\n        10  TX  PIC S9(4) COMP.\n",
  )
  inspect(layout.find("R.G.TX").unwrap().offset, content="2")
  let sync = layout.sync_summary()
  inspect(sync.affected_leaves, content="1")
  inspect(sync.inert_groups.length(), content="0")
  assert_false(render_layout(layout).contains("WARNING:"))
}
