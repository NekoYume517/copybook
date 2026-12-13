// 第十五轮评审（parser 域）PA6：`OCCURS ... DEPENDING ON` 的目标必须
// **可解析且不可变址**。
//
// IBM《OCCURS DEPENDING ON clause》原文：object（identifier-1）不能变址 ——
// 它不能是含 `OCCURS DEPENDING ON` 的项的下属，也不能在声明序上跟在任何
// 长度可变的项之后。两条被实测证明会**写出 decode 读不回的字节**、或让
// decode 报假错的形态：
//
// ## 形态一：目标跟在含 ODO 的项之后
//
//     05  CNT1 PIC 9(1).
//     05  T1 OCCURS 0 TO 5 TIMES DEPENDING ON CNT1.
//         10  A PIC X(1).
//     05  CNT2 PIC 9(1).
//     05  T2 OCCURS 0 TO 5 TIMES DEPENDING ON CNT2.
//
// CNT2 自己的偏移随 T1 的实际长度浮动。修复前 `encode` 写出 6 字节 exit 0，
// 而 `verify` / `decode` 报 `field 'CNT2' out of bounds` —— 同一份 copybook
// 上「写得进」与「读不出」并存。
//
// ## 形态二：目标位于任何 `OCCURS n`（n>1）组之内
//
// 外层 OCCURS 里再放一张 ODO 表，计数器在**外层组内**：每个外层元素都有一份
// 自己的计数器，而 decode 只有一条记录级的 counts 表。
//
// 修法：与既有「目标必须存在」同一条链（`validate_odo_targets`，扫描后、
// 建树前）解析期校验 —— 目标上溯路径里没有 OCCURS n>1 的祖先、声明序上
// 不位于任何含 ODO 的项之后；报错点名对象与原因。
//
// **并且**：把目标名解析成唯一的完整路径写回 `FieldSpec.occurs_depending_on`
// （公开类型字段不变）。同名对象无法唯一解析时，解析期报歧义并要求调用方
// 写限定名 —— 这条是给 decode 侧用的（decode 曾用「ODO 项的父前缀 + 对象名」
// 拼路径，同名计数项会拼到错误的那一个）。

///|
fn r15pa6_err(cb : String) -> String {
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
test "PA6: ODO 目标跟在含 ODO 的项之后必须报错（encode 写得出、decode 读不回）" {
  let msg = r15pa6_err(
    "01 R.\n  05 CNT1 PIC 9(1).\n  05 T1 OCCURS 0 TO 5 TIMES DEPENDING ON CNT1.\n    10 A PIC X(1).\n  05 CNT2 PIC 9(1).\n  05 T2 OCCURS 0 TO 5 TIMES DEPENDING ON CNT2.\n    10 B PIC X(1).\n",
  )
  assert_true(msg != "<无错误>")
  // 点名被违反的对象与原因
  assert_true(msg.contains("CNT2"))
  assert_true(msg.contains("变址") || msg.contains("OCCURS DEPENDING ON"))
  // 位置指向声明该 ODO 的那一项（第 6 行）
  assert_true(msg.has_prefix("6:"))
}

///|
test "PA6: ODO 目标位于 OCCURS n>1 的组之内必须报错" {
  let msg = r15pa6_err(
    "01 R.\n  05 G OCCURS 2 TIMES.\n    10 CNT PIC 9(1).\n    10 T OCCURS 0 TO 5 TIMES DEPENDING ON CNT.\n      15 A PIC X(1).\n",
  )
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("CNT"))
  assert_true(msg.contains("OCCURS"))
  assert_true(msg.has_prefix("4:"))
}

///|
test "PA6: ODO 目标位于 `0 TO n` 组之内同样报错（下界 0 也是变长）" {
  let msg = r15pa6_err(
    "01 R.\n  05 G OCCURS 0 TO 2 TIMES.\n    10 CNT PIC 9(1).\n    10 T OCCURS 0 TO 5 TIMES DEPENDING ON CNT.\n      15 A PIC X(1).\n",
  )
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("CNT"))
}

///|
test "PA6: 目标名解析成唯一完整路径写回 occurs_depending_on" {
  let specs = parse_copybook(
    "01 R.\n  05 G.\n    10 CNT PIC 9(1).\n  05 T PIC X(2) OCCURS 1 TO 3 TIMES DEPENDING ON CNT.\n",
  )
  assert_eq(specs[0].children[1].occurs_depending_on, Some("R.G.CNT"))
}

///|
test "PA6: 简单名目标写回带记录名的完整路径" {
  let specs = parse_copybook(
    "01 R.\n  05 CNT PIC 9(1).\n  05 T PIC X(2) OCCURS 1 TO 3 TIMES DEPENDING ON CNT.\n",
  )
  assert_eq(specs[0].children[1].occurs_depending_on, Some("R.CNT"))
}

///|
test "PA6: 两个同名计数项无法唯一解析时必须报歧义并要限定名" {
  let msg = r15pa6_err(
    "01 R.\n  05 G1.\n    10 CNT PIC 9(1).\n  05 G2.\n    10 CNT PIC 9(1).\n  05 T PIC X(2) OCCURS 1 TO 3 TIMES DEPENDING ON CNT.\n",
  )
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("CNT"))
  assert_true(msg.contains("限定名"))
  assert_true(msg.has_prefix("6:"))
}

///|
test "PA6: 同名计数项写限定名即可消除歧义" {
  let specs = parse_copybook(
    "01 R.\n  05 G1.\n    10 CNT PIC 9(1).\n  05 G2.\n    10 CNT PIC 9(1).\n  05 T PIC X(2) OCCURS 1 TO 3 TIMES DEPENDING ON G2.CNT.\n",
  )
  assert_eq(specs[0].children[2].occurs_depending_on, Some("R.G2.CNT"))
}

///|
test "PA6 回归：合法的 ODO 照常解析与布局（对象在表之前、非变址）" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 1 TO 3 TIMES DEPENDING ON CNT.\n    10 A PIC X(2).\n  05 TAIL PIC X(1).\n",
    ),
  )
  // 静态布局按上界 3 展开：1 + 3*2 + 1 = 8
  assert_eq(layout.byte_length, 8)
}

///|
test "PA6 回归：两个 ODO 表的计数器都在所有表之前时照常接受" {
  let cb = "01 R.\n  05 CNT1 PIC 9(1).\n  05 CNT2 PIC 9(1).\n  05 T1 OCCURS 0 TO 2 TIMES DEPENDING ON CNT1.\n    10 A PIC X(1).\n  05 T2 OCCURS 0 TO 2 TIMES DEPENDING ON CNT2.\n    10 B PIC X(1).\n"
  let specs = parse_copybook(cb)
  assert_eq(specs[0].children[2].occurs_depending_on, Some("R.CNT1"))
  assert_eq(specs[0].children[3].occurs_depending_on, Some("R.CNT2"))
}

///|
test "PA6 回归：多记录 copybook 里各记录自己的计数项按最近作用域解析（不是假歧义）" {
  // 真实世界最常见的形态：两条 01 各自一张 ODO 表 + 一个同名的 CNT。
  // 简单名必须解析到**本记录**的那个，不能因为全局有两个 CNT 就报歧义；
  // 也不能因为 R1 的表在前就把 R2 的计数项判成「跟在 ODO 之后」。
  let cb = "01 R1.\n  05 CNT PIC 9(1).\n  05 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n    10 A PIC X(1).\n01 R2.\n  05 CNT PIC 9(1).\n  05 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n    10 B PIC X(1).\n"
  let roots = parse_copybook(cb)
  assert_eq(roots.length(), 2)
  assert_eq(roots[0].children[1].occurs_depending_on, Some("R1.CNT"))
  assert_eq(roots[1].children[1].occurs_depending_on, Some("R2.CNT"))
}

///|
test "PA6 回归：同一父项下两个同名组里的 CNT 仍要求限定名（真歧义）" {
  let msg = r15pa6_err(
    "01 R.\n  05 G1.\n    10 CNT PIC 9(1).\n  05 G2.\n    10 CNT PIC 9(1).\n  05 T PIC X(2) OCCURS 1 TO 3 TIMES DEPENDING ON CNT.\n",
  )
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("限定名"))
}
