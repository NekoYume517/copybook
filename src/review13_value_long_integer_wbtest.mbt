// 第十二轮评审 P1：VALUE / 88 VALUE 的纯整数字面量超过 9 位被词法层拒收。
//
// ## 缺陷形态（修复前）
//
// COBOL 的数值字面量允许 1..18 位，但词法层的无符号数字分支会把任意
// 连续数字串无条件交给 `parse_digits`；`parse_digits` 是给 OCCURS 计数 /
// 级别号 / PIC 重复次数用的安全上限（9 位），于是合法的 VALUE 字面量
// `1000000000`（10 位）被当成词法错误：
//
//     01  R.
//         05  A PIC 9(10) VALUE 1000000000.
//         05  B PIC X(3).
//     → 2:27: 数字 '1000000000' 超出 Int32 范围（最多 9 位）
//
// 同一数值的其它写法都 OK（`+1000000000`、`1000000000.00`、`'1000000000'`），
// 88 条件名 `VALUE 1234567890` 同样中招。修法：VALUE 上下文里的
// 无符号整数按字面量（StringLiteral）承载，保留原文；9 位上限仍约束
// OCCURS 等真正的计数位置。

///|
fn r13_value_layout(src : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(src))
}

///|
test "review13 P1: VALUE 10 位纯整数可解析且保留原文" {
  // 锁：VALUE 10 位整数可读、原文不丢、后续字段偏移不后移。
  let layout = r13_value_layout(
    "01  R.\n    05  A PIC 9(10) VALUE 1000000000.\n    05  B PIC X(3).\n",
  )
  inspect(layout.byte_length, content="13")
  inspect(layout.fields.length(), content="2")
  let specs = parse_copybook(
    "01  R.\n    05  A PIC 9(10) VALUE 1000000000.\n    05  B PIC X(3).\n",
  )
  inspect(specs[0].children[0].value_literal, content="Some(1000000000)")
}

///|
test "review13 P1: VALUE 18 位纯整数可解析（COBOL 数值字面量上限内）" {
  // 锁：COBOL 数值字面量上限 18 位仍可读。
  let specs = parse_copybook(
    "01 R.\n  05 A PIC 9(18) VALUE 999999999999999999.\n",
  )
  inspect(
    specs[0].children[0].value_literal,
    content="Some(999999999999999999)",
  )
}

///|
test "review13 P1: 88 条件名的 10 位整数 VALUE 可解析" {
  // 锁：88 条件名的 10 位整数 VALUE 走同一字面量路径。
  let conds = parse_copybook_conditions(
    "01 R.\n  05 C PIC 9(10).\n     88 BIG VALUE 1234567890.\n",
  )
  inspect(conds.length(), content="1")
  inspect(conds[0].values[0], content="1234567890")
}

///|
test "review13 P1: 88 多值列表里的每个长整数都按字面量处理" {
  // 锁：88 多值列表里每个长整数都按字面量处理。
  let conds = parse_copybook_conditions(
    "01 R.\n  05 C PIC 9(10).\n     88 BIG VALUES 1 2000000000 3000000000.\n",
  )
  inspect(conds[0].values.length(), content="3")
  inspect(conds[0].values[1], content="2000000000")
  inspect(conds[0].values[2], content="3000000000")
}

///|
test "review13 P1: 同一数值的带符号 / 小数 / 引号 / VALUE IS 写法保持可用" {
  // 锁：带符号 / 小数 / 引号 / VALUE IS 四条既有写法不回归。
  let signed = parse_copybook("01 R.\n  05 A PIC 9(10) VALUE +1000000000.\n")
  inspect(signed[0].children[0].value_literal, content="Some(+1000000000)")
  let decimal = parse_copybook(
    "01 R.\n  05 A PIC 9(10)V99 VALUE 1000000000.00.\n",
  )
  inspect(decimal[0].children[0].value_literal, content="Some(1000000000.00)")
  let quoted = parse_copybook("01 R.\n  05 A PIC X(10) VALUE '1000000000'.\n")
  inspect(quoted[0].children[0].value_literal, content="Some('1000000000')")
  let value_is = parse_copybook(
    "01 R.\n  05 A PIC 9(10) VALUE IS 1000000000.\n",
  )
  inspect(value_is[0].children[0].value_literal, content="Some(1000000000)")
}

///|
test "review13 P1: 非 VALUE 位置的超长数字仍然报 9 位上限（OCCURS）" {
  // 锁：OCCURS 的 9 位上限与报错不被本次修复放宽。
  // 反向判据：9 位上限本身不能放宽。OCCURS 的 11 位计数仍必须是
  // 带行列的 LexError（review_test 的 R7/R8 锁着同一行为）。
  let msg = try {
    let _ = parse_copybook("01 R.\n  05 A OCCURS 99999999999 TIMES.\n")
    "<无错误>"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "<无错误>"
  }
  inspect(msg.contains("超出 Int32"), content="true")
}
