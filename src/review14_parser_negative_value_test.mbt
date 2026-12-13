// 第十四轮评审（parser 域）P3：自由格式行首的负数 VALUE 字面量被当成续行符
// 拒收（reject-valid）。
//
// ## 缺陷形态（修复前实测）
//
//     01 R.
//         05 A PIC S9(3) VALUE
//             -5.
//
// 第二行的第一个非空白字符是 `-`，`collect_code_lines` 的**自由格式**分支
// 直接报 `续行符 '-' 只在固定格式的列 7 有效（本文件按自由格式解析）`。
// 而 `VALUE` 的负数/正数字面量是合法 COBOL（`VALUE -5`、`VALUE -0.01`），
// 断行只是排版 —— 一份完全合法的 copybook 读不了。
//
// ## 修法（收窄，不是删掉）
//
// 只有「`-` 后面紧跟数字」才交回字面量词法；`- `（后面是空格或行尾）仍按
// 续行标记报错 —— 自由格式里行首孤立的 `-` 没有任何合法含义，静默跳过
// 会让内容凭空消失。既有 continuation_test / format_detect_guard_test
// 锁定的行为不变。

///|
fn r14p_lex_err(cb : String) -> String {
  try {
    let _ = parse_copybook(cb)
    "<无错误>"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "<无错误>"
  }
}

///|
test "P3: 自由格式行首的负数 VALUE 字面量必须被接受（-5）" {
  let specs = parse_copybook("01 R.\n    05 A PIC S9(3) VALUE\n        -5.\n")
  assert_eq(specs[0].children[0].value_literal, Some("-5"))
}

///|
test "P3: 负小数同样被接受（-0.01）" {
  let specs = parse_copybook(
    "01 R.\n    05 A PIC S9(3)V99 VALUE\n        -0.01.\n",
  )
  assert_eq(specs[0].children[0].value_literal, Some("-0.01"))
}

///|
test "P3: 带正号的行首字面量同样被接受（+5）" {
  let specs = parse_copybook("01 R.\n    05 A PIC S9(3) VALUE\n        +5.\n")
  assert_eq(specs[0].children[0].value_literal, Some("+5"))
}

///|
test "P3 边界：行首孤立的 '-'（后面是空格）仍按续行标记报错" {
  let msg = r14p_lex_err("01 R.\n  05 A PIC X(2).\n- oops\n")
  assert_true(msg.contains("续行符"))
}

///|
test "P3 边界：行首 '-' 且行尾即结束（后面什么都没有）仍然报错" {
  let msg = r14p_lex_err("01 R.\n  05 A PIC X(2).\n-\n")
  assert_true(msg.contains("续行符"))
}

///|
test "P3 回归：同一行内的负数 VALUE 与字段名里的连字符都不受影响" {
  let specs = parse_copybook("01 R.\n  05 CUST-ID PIC S9(3) VALUE -5.\n")
  assert_eq(specs[0].children[0].name, "CUST-ID")
  assert_eq(specs[0].children[0].value_literal, Some("-5"))
}
