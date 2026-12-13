// 第十五轮评审（parser 域）PA5：**组项上的 VALUE 被接受并静默保留**。
//
// ## 缺陷形态（修复前实测）
//
//     05  G VALUE 'ABC'.
//         10  A PIC X(3).
//
// exit 0，`FieldSpec.value_literal = Some("ABC")` —— 组项（无 PIC）拿到了一个
// 编码/解码路径**完全不读**的 VALUE；用户以为组有了默认值，实际一个字节都
// 不受它影响。同族的 JUSTIFIED / BLANK WHEN ZERO 写在组项上早已在解析期
// 点名拒绝（`JUSTIFIED 只能用于基本字符项...不能用在组项上`），VALUE 是同类
// 子句里漏掉的一条。
//
// IBM「VALUE clause」：VALUE 只能用于基本项（level-88 的条件值走另一条
// 语法路径 —— `parse_condition_values`，不受本判据影响）。
//
// 修法：在「无 PIC 的组项」收尾分支补上与 JUSTIFIED / BLANK WHEN ZERO
// 同样的判据与同风格文案。

///|
fn r15pa5_err(cb : String) -> String {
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
test "PA5: 组项上写 VALUE 必须报错（修复前静默保留 value_literal）" {
  let msg = r15pa5_err("01 R.\n  05 G VALUE 'ABC'.\n    10 A PIC X(3).\n")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("VALUE"))
  assert_true(msg.contains("组项"))
  // 位置指向 VALUE 那一行的真列号
  assert_true(msg.has_prefix("2:"))
  assert_true(!msg.has_prefix("2:1:"))
}

///|
test "PA5: 组项上的 VALUE SPACES 同样报错" {
  let msg = r15pa5_err("01 R.\n  05 G VALUE SPACES.\n    10 A PIC X(3).\n")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("组项"))
}

///|
test "PA5 回归：基本项的 VALUE 照常保留" {
  let specs = parse_copybook("01 R.\n  05 A PIC X(3) VALUE 'ABC'.\n")
  assert_eq(specs[0].children[0].value_literal, Some("'ABC'"))
}

///|
test "PA5 回归：88 的条件值不受组项判据影响" {
  let conds = parse_copybook_conditions(
    "01 R.\n  05 G.\n    88 GF VALUE 'Y'.\n    10 A PIC X(1).\n",
  )
  assert_eq(conds.length(), 1)
  assert_eq(conds[0].values[0], "'Y'")
}
