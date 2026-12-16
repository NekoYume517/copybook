// ============================================================================
// review36 — 解析 / 布局层剩余的静默忽略与非法组合
//
// 本轮按 IBM《VALUE clause》《SYNCHRONIZED clause》补齐两条此前被照收的语法：
//   1. VALUE 字面量必须与 PIC 声明相容（容量 / 小数位），不截断、不四舍五入；
//   2. 同一数据项上重复写 SYNC / SYNCHRONIZED 必须拒绝。
// ============================================================================

///|
fn r36_parse_err(src : String) -> String {
  try {
    let _ = parse_copybook(src)
    ""
  } catch {
    e => e.to_display()
  }
}

///|
test "review36: VALUE 数值字面量超过 PIC 整数位解析期拒绝" {
  let msg = r36_parse_err("01 R.\n  05 A PIC 9(3) VALUE 12345.\n")
  assert_true(msg.contains("VALUE"))
  assert_true(msg.contains("3 位整数位"))
  // 恰好装得下（含前导零）仍接受。
  let ok = compile_layout(parse_copybook("01 R.\n  05 A PIC 9(3) VALUE 007.\n"))
  inspect(ok.byte_length, content="3")
}

///|
test "review36: VALUE 小数位超过 PIC 声明解析期拒绝；尾随零不算小数位" {
  let msg = r36_parse_err("01 R.\n  05 A PIC 9(2) VALUE 1.5.\n")
  assert_true(msg.contains("小数"))
  // 尾随零不计入有效小数位：1.50 进 V9 合法，1.05 进 V9 非法。
  let ok = compile_layout(parse_copybook("01 R.\n  05 A PIC 9V9 VALUE 1.50.\n"))
  inspect(ok.byte_length, content="2")
  let bad = r36_parse_err("01 R.\n  05 A PIC 9V9 VALUE 1.05.\n")
  assert_true(bad.contains("小数"))
}

///|
test "review36: VALUE 字符字面量超过 PIC 字符数解析期拒绝" {
  let msg = r36_parse_err("01 R.\n  05 A PIC X(2) VALUE \"ABCDE\".\n")
  assert_true(msg.contains("VALUE"))
  assert_true(msg.contains("字符"))
  let ok = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(5) VALUE \"ABCDE\".\n"),
  )
  inspect(ok.byte_length, content="5")
}

///|
test "review36: VALUE 比喻常量与带符号/小数字面量不受容量判据误伤" {
  for
    src in [
      "01 R.\n  05 A PIC 9(3) VALUE ZERO.\n", "01 R.\n  05 A PIC X(3) VALUE SPACES.\n",
      "01 R.\n  05 A PIC 9(10) VALUE +1000000000.\n", "01 R.\n  05 A PIC 9(10)V99 VALUE 1000000000.00.\n",
      "01 R.\n  05 A PIC X(10) VALUE '1000000000'.\n",
    ] {
    let msg = r36_parse_err(src)
    inspect(msg, content="")
  }
}

///|
test "review36: 同一数据项重复写 SYNC 解析期拒绝" {
  let msg = r36_parse_err(
    "01 R.\n  05 A PIC X(2).\n  05 B PIC X(2) SYNC SYNC.\n",
  )
  assert_true(msg.contains("重复的 SYNC 子句"))
  let msg2 = r36_parse_err(
    "01 R.\n  05 A PIC X(2).\n  05 B PIC X(2) SYNC SYNCHRONIZED.\n",
  )
  assert_true(msg2.contains("重复的 SYNC 子句"))
  // 单个 SYNC / SYNCHRONIZED 仍接受（S9(4) COMP 占 2 字节，offset 0 已对齐）。
  let ok = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(4) COMP SYNC.\n"),
  )
  inspect(ok.byte_length, content="2")
}
