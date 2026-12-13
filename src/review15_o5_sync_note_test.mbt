// review15 O5：SYNC 汇总 NOTE 与逐行标注必须说同一件事。
//
//     01 R.
//        05 X PIC S9(4) COMP.        X@0..2
//        05 T OCCURS 3 TIMES.
//           10 Y PIC X(2).           Y@2..4 / 6..8 / 10..12
//           10 B PIC S9(4) COMP SYNC. B@4..6 / 8..10 / 12..14（都**本来就在**
//                                    半字边界上，一个 slack 字节都没插）
//
// 三行标注全是 `already aligned`、报告没有 HOLES 行，而 NOTE 仍说
// `slack bytes are inserted immediately before each such item …` —— 每份报告
// 都印的这句对「零 slack」的布局是假话。
//
// 修法：`SyncSummary.inserted_slack` 数「真的插了 slack 的基本项」（判据与
// 逐行标注同源），NOTE 按它分两种措辞。

///|
fn r15o5_aligned_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n  05 X PIC S9(4) COMP.\n  05 T OCCURS 3 TIMES.\n    10 Y PIC X(2).\n    10 B PIC S9(4) COMP SYNC.\n",
    ),
  )
}

///|
test "review15 O5: the NOTE does not claim insertion when nothing was inserted" {
  let layout = r15o5_aligned_layout()
  let out = render_layout(layout)
  // 这份布局零 HOLES，三行标注全是 already aligned
  assert_false(out.contains("HOLES:"))
  assert_true(out.contains("already aligned at offset 4"))
  assert_true(out.contains("already aligned at offset 8"))
  assert_true(out.contains("already aligned at offset 12"))
  // 汇总 NOTE 不许再说 slack 被插入（三种措辞都算）
  assert_false(out.contains("are inserted"))
  assert_false(out.contains("slack bytes are inserted"))
  assert_false(out.contains("Pin them with __filler_hex"))
  // 受影响的基本项数与「真的插了 slack」的项数分离
  let summary = layout.sync_summary()
  assert_eq(summary.affected_leaves, 3)
  assert_eq(summary.inserted_slack, 0)
}

///|
test "review15 O5: a layout with real slack still reports insertion" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(1).\n  05 B PIC S9(4) COMP SYNC.\n"),
  )
  let out = render_layout(layout)
  assert_true(out.contains("slack bytes are inserted immediately before"))
  assert_true(out.contains("HOLES: 1 segment(s), 1 byte(s)"))
  let summary = layout.sync_summary()
  assert_eq(summary.affected_leaves, 1)
  assert_eq(summary.inserted_slack, 1)
}

///|
test "review15 O5: the legacy count-only wording still describes insertion" {
  // 旧入口（CLI 的 stderr 走它）语义不变：只知道「有 N 个受影响项」时按插入说
  assert_eq(layout_sync_warning(0), "")
  assert_true(layout_sync_warning(2).contains("slack bytes are inserted"))
  // 新入口按 SyncSummary 分流
  let aligned = r15o5_aligned_layout().sync_summary()
  assert_false(layout_sync_warning_for(aligned).contains("are inserted"))
  assert_true(
    layout_sync_warning_for(aligned).contains(
      "already on the boundary IBM alignment requires",
    ),
  )
}
