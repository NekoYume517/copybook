// 第十五轮评审（parser 域）PA1：**88 / 66 条目缺句点时静默吞掉下一个数据
// 描述项**。
//
// ## 缺陷形态（修复前实测）
//
//     01  R.
//         05  A PIC X(2).
//         88  FLAG VALUE 'Y'
//         05  B PIC X(2).
//         05  C PIC X(1).
//
// `layout` exit 0、stderr 空、LENGTH **3**（正确 5），字段表里只有 `R.A` 与
// `R.C`：**B 整条消失**，C 的偏移从 4 挪到 2；`encode` 照写 3 字节、exit 0。
// 同样的缺句点写在普通数据项上是硬拒（`数据项 'B' 的子句里出现意料之外的
// 级别号`），只有 66 / 88 这一对走了「整条语句可忽略」的 `skip_to_dot`。
//
// 根因有两层：
//   1. `skip_to_dot` 一路吃到**下一个**句点，把 B 的整条子句当成 88 的残留；
//   2. `parse_condition_values` 把 `Level(_)` 也当成可取的值，于是 B 的级别号
//      5 先被当成 88 的一个取值（`values = [''Y'', "5"]`），连证据都读不出来。
//
// 修法：`skip_to_dot` 遇到下一个数据描述项（级别号）立即停下并报
// 「66/88 条目缺少句点」（点名行号与冲突的级别号）；条件值列表不再接受
// 级别号 token。66 RENAMES 同形一起修。

///|
fn r15pa1_err(cb : String) -> String {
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
test "PA1: 88 缺句点必须报错，不许吞掉下一个数据项" {
  // 修复前：LENGTH 3、B 整条消失、C 的偏移从 4 挪到 2 —— 静默错几何。
  let msg = r15pa1_err(
    "01 R.\n  05 A PIC X(2).\n  88 FLAG VALUE 'Y'\n  05 B PIC X(2).\n  05 C PIC X(1).\n",
  )
  assert_true(msg != "<无错误>")
  // 点名 88 与「缺句点」，并指出冲突的是下一个级别号
  assert_true(msg.contains("88"))
  assert_true(msg.contains("句点"))
  assert_true(msg.contains("5"))
  // 位置指向下一个数据项所在行（第 4 行），且是真列号不是硬写的 1
  assert_true(msg.has_prefix("4:"))
  assert_true(!msg.has_prefix("4:1:"))
}

///|
test "PA1: 66 RENAMES 缺句点同样必须报错" {
  let msg = r15pa1_err(
    "01 R.\n  05 A PIC X(2).\n  05 B PIC X(2).\n  66 AB RENAMES A THRU B\n  05 C PIC X(1).\n",
  )
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("66"))
  assert_true(msg.contains("句点"))
  assert_true(msg.has_prefix("5:"))
}

///|
test "PA1: 连续两个 88 之间缺句点也必须报错" {
  // 修复前：第二节 88 整条被吞进前一节的 skip_to_dot，G 条件名凭空消失。
  let msg = r15pa1_err(
    "01 R.\n  05 A PIC X(2).\n  88 F VALUE 'Y'\n  88 G VALUE 'N'.\n",
  )
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("句点"))
  assert_true(msg.has_prefix("4:"))
}

///|
test "PA1 回归：句点齐全的 copybook 字段表与长度都不变（B 必须还在）" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(2).\n  88 FLAG VALUE 'Y'.\n  05 B PIC X(2).\n  05 C PIC X(1).\n",
    ),
  )
  assert_eq(layout.byte_length, 5)
  assert_true(layout.find("R.A").is_some())
  assert_true(layout.find("R.B").is_some())
  assert_true(layout.find("R.C").is_some())
  assert_eq(layout.find("R.B").unwrap().offset, 2)
  assert_eq(layout.find("R.C").unwrap().offset, 4)
}

///|
test "PA1 回归：88 的取值不会被下一个数据项的级别号污染" {
  // 修复前 `Level(_)` 是条件值列表的合法取值，B 的级别号 5 会变成 88 的值。
  let conds = parse_copybook_conditions(
    "01 R.\n  05 A PIC X(2).\n  88 FLAG VALUE 'Y'.\n  05 B PIC X(2).\n",
  )
  assert_eq(conds.length(), 1)
  assert_eq(conds[0].values.length(), 1)
  assert_eq(conds[0].values[0], "'Y'")
}
