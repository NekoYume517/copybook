// SYNC / SYNCHRONIZED 的显式声明回归（2026-11-04 对抗性审计 NEW-4）。
//
// ## 缺陷形态（修复前）
//
// `parser.mbt` 对 `SYNC` / `SYNCHRONIZED` 子句的处理是「advance 之后丢弃」，
// 布局按无填充计算。而 IBM 上 SYNC 是**对齐要求**：
//
// ```cobol
// 01  R.
//     05  A  PIC X(1).
//     05  B  PIC S9(4) COMP SYNC.
//     05  C  PIC X(1).
// ```
//
// IBM 布局：A@0、`B@2`（对齐到偶偏移，A 后补 1 字节 slack）、C@4 → **5 字节**。
// 修复前本实现给出：A@0、B@1、C@3 → **4 字节**，exit 0，无任何提示。
//
// 危害：拿这份布局去解码真实主机数据，`B` 会从错误的偏移读 2 字节，
// 每个 COMP 数值都是错位的错误值。而 `verify` **抓不到**——布局自洽，
// decode→encode 当然逐字节一致。这是「看起来成功、内容是错的」那一类。
//
// ## 本轮修复的范围（诚实说明）
//
// NEW-4（2026-11-04）当时**只让缺陷可见**：把 `SYNC` 记录进
// `FieldLayout.is_synced`、逐行标注、写进 README 的「已声明的简化」。
// 那个决定之后被验收否掉了（2026-12-04：「COMP SYNC 字段对齐计算错误，
// 导致标准定长记录的字段偏移和记录长度错误，无法解码」）。
//
// **对齐现在已实现**，本文件因此从「缺陷可见性」回归升格为**结果正确性**回归：
// 它锁的是「A@0、slack@1、B@2、C@4、记录 5 字节」这组 IBM 口径的值。
// 更完整的家族级判据（边界表 / 位数的两种口径 / 组级 OCCURS 尾部 slack /
// REDEFINES 不对齐 / 无 SYNC 布局逐字节不变 / IBM 与 Fujitsu 两道例题）
// 在 `src/sync_alignment_class_test.mbt`。
//
// 方法教训（重要，别再犯）：本文件从没人怀疑过，是因为它的注释把缺陷
// 写成了「有意的限制」—— 之后任何「代码与自身文档是否一致」的审计都会
// 答 YES。判据必须来自外部规范。详见 `INVARIANTS.md` C-7。

///|
fn sync_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01  R.\n    05  A  PIC X(1).\n    05  B  PIC S9(4) COMP SYNC.\n    05  C  PIC X(1).\n",
    ),
  )
}

///|
fn sync_layout_abbrev() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01  R.\n    05  A  PIC X(1).\n    05  B  PIC S9(4) COMP SYNCHRONIZED.\n    05  C  PIC X(1).\n",
    ),
  )
}

///|
test "NEW-4: SYNC 被记录到 FieldLayout.is_synced，不再静默丢弃" {
  let layout = sync_layout()
  let b = layout.find("R.B").unwrap()
  assert_true(b.is_synced)
  let a = layout.find("R.A").unwrap()
  assert_false(a.is_synced)
  let c = layout.find("R.C").unwrap()
  assert_false(c.is_synced)
  // SYNCHRONIZED 与 SYNC 是同一子句的两种拼写
  let layout2 = sync_layout_abbrev()
  assert_true(layout2.find("R.B").unwrap().is_synced)
}

///|
test "NEW-4: layout 输出逐行标注 SYNC 并给出汇总警告" {
  let layout = sync_layout()
  let text = render_layout(layout)
  // 逐行标注：B 那行带标记
  assert_true(
    text.contains(
      "[SYNC: aligned to 2-byte boundary (slack bytes precede this item)]",
    ),
  )
  // 汇总警告
  assert_true(text.contains("NOTE:"))
  assert_true(text.contains("SYNC/SYNCHRONIZED"))
  // **IBM 口径：5 字节**（2026-12-04 验收修复兑现了这里的预告）。
  //
  // 这条断言原本写的是 4 字节，并注明「若将来实现对齐，这条断言会红，
  // 届时同步更新为 IBM 的 5 字节」—— 预言是准确的，只是没人去实现。
  // A@0、slack@1、B@2..3（S9(4) COMP，m=2）、C@4。
  inspect(layout.byte_length, content="5")
  inspect(layout.find("R.A").unwrap().offset, content="0")
  inspect(layout.find("R.B").unwrap().offset, content="2")
  inspect(layout.find("R.C").unwrap().offset, content="4")
}

///|
test "NEW-4: 没有 SYNC 的 copybook 输出保持不变（不加任何警告）" {
  let layout = compile_layout(
    parse_copybook("01  R.\n    05  A  PIC X(4).\n    05  B  PIC 9(3).\n"),
  )
  let text = render_layout(layout)
  assert_false(text.contains("SYNC"))
  assert_false(text.contains("WARNING"))
}
