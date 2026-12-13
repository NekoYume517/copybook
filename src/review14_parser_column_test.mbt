// 第十四轮评审（parser 域）P7：三处解析期错误的列号硬写成 1（report-lies）。
//
// 缩进的 copybook 里，字段真正的起点在第 5 列，而诊断报 `2:1` —— 指针落在
// 行首空格上，一百个字段的文件里无从定位。三处：
//
//   1) `parse_program`：level-01 / level-77 上写 OCCURS（IGYDS1063-E）；
//   2) `build_children`：基本项（带 PIC）却挂了子项；
//   3) `build_children`：无 PIC 的 COMP / COMP-3 叶子（零宽度项）。
//
// 行号本来都是对的，只有列号被写死。修法：取该条目的**级别号 token 列**
// （`RawEntry.col` / `start.column`）。

///|
fn r14p_col_err(cb : String) -> String {
  try {
    let _ = compile_layout(parse_copybook(cb))
    "<无错误>"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "<无错误>"
  }
}

///|
test "P7-1: level-01 上的 OCCURS 报在级别号所在的列，不是第 1 列" {
  // `01` 前有两个空格 → 级别号在第 3 列
  let msg = r14p_col_err("  01 R OCCURS 2 TIMES.\n    05 A PIC X(2).\n")
  assert_true(msg.contains("OCCURS"))
  assert_true(msg.has_prefix("1:3:"))
}

///|
test "P7-1: level-77 上的 OCCURS 同样报在级别号所在的列" {
  let msg = r14p_col_err("    77 W OCCURS 2 TIMES PIC X(1).\n")
  assert_true(msg.contains("OCCURS"))
  assert_true(msg.has_prefix("1:5:"))
}

///|
test "P7-2: 基本项带下级项的报错取该基本项的级别号列" {
  // `05 A` 在第 2 行第 5 列
  let msg = r14p_col_err("01 R.\n    05 A PIC X(2).\n      10 B PIC X(1).\n")
  assert_true(msg.contains("不能有下级项"))
  assert_true(msg.has_prefix("2:5:"))
}

///|
test "P7-3: 无 PIC 的 COMP-3 叶子的报错取该项的级别号列" {
  let msg = r14p_col_err("01 R.\n    05 A PIC X(1).\n    05 B COMP-3.\n")
  assert_true(msg.contains("COMP-3"))
  assert_true(msg.has_prefix("3:5:"))
}

///|
test "P7-3: 无 PIC 的 COMP 叶子的报错同样取级别号列" {
  let msg = r14p_col_err("01 R.\n    05 A PIC X(1).\n       05 B USAGE COMP.\n")
  assert_true(msg.contains("COMP"))
  assert_true(msg.has_prefix("3:8:"))
}
