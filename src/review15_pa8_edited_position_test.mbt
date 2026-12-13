// 第十五轮评审（parser 域）PA8：**编辑型 PIC 缺位置校验**。
//
// ## 缺陷形态（修复前实测，全部 exit 0）
//
//     PIC Z9P9        P 夹在数字位之间（纯数值分支为同一类问题立了判据）
//     PIC $$          0 个数字位、2 字节，报告里出现 EDITED(0)
//     PIC .           1 字节、0 个数字位
//     PIC 9.99,99     逗号在小数点**右侧**（编辑型的逗号只能在小数点左边）
//     PIC P9Z         前导 P 与浮动插入 Z 混用
//
// 数值分支早就为同一族问题立了判据（`99P9` 被拒、`里没有任何数字位 9`、
// `P 不能夹在数字位之间`），编辑型分支只校验了 CR / DB。
//
// 修法（最小必要的位置判据）：
//   1) P 必须是**数字位最左或最右的连续一段**（`9P9` / `Z9P9` / `P9Z` 拒）；
//   2) 数字位（`9` / `Z` / `*` / `0`）至少 1 个（`$$` / `PIC .` / `PIC B` 拒）；
//   3) 小数点至多一个，逗号只能在小数点左侧；
//   4) `CR` / `DB` 各至多一次且在最右端（已有，不动）；
//   5) `+` / `-` 只能是一段、且必须在模式串最左或最右端。
//
// **不能误伤浮动插入串**：`$$$9.99` / `***9` / `+++9` / `---9` / `ZZZ-` /
// `9(3)PP` / `ZZ,ZZ9.99` 这些合法形态必须继续通过（下面的回归测试逐条锁住）。

///|
fn r15pa8_err(cb : String) -> String {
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
fn r15pa8_width(pic : String) -> Int32 raise {
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC \{pic}.\n"))
  layout.find("R.A").unwrap().byte_length
}

// ============================================================================
// 1) P 的位置
// ============================================================================

///|
test "PA8: PIC Z9P9 的 P 夹在数字位之间必须报错" {
  let msg = r15pa8_err("01 R.\n  05 A PIC Z9P9.\n")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("P"))
  assert_true(msg.has_prefix("2:"))
}

///|
test "PA8: PIC P9Z 的前导 P 与浮动插入混用必须报错" {
  let msg = r15pa8_err("01 R.\n  05 A PIC P9Z.\n")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("P"))
}

///|
test "PA8 回归：9(3)PP 的尾随 P 仍合法（宽度 3，P 不占存储）" {
  assert_eq(r15pa8_width("9(3)PP"), 3)
}

// ============================================================================
// 2) 至少一个数字位
// ============================================================================

///|
test "PA8: PIC $$ 没有任何数字位必须报错（修复前 2 字节 EDITED(0)）" {
  let msg = r15pa8_err("01 R.\n  05 A PIC $$.\n")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("数字位"))
}

///|
test "PA8: PIC .（只有小数点）必须被拒绝，不能算成 1 字节 0 数字位" {
  let msg = r15pa8_err("01 R.\n  05 A PIC .\n")
  assert_true(msg != "<无错误>")
  // 实测这条更早就被词法层拦下（`PIC` 后面没有模式串：末尾的点被当成语句
  // 终止句点弹掉，剩下的模式串为空）；`PIC V.` 这类能进到解析层的形态则由
  // 「没有任何数字位」那条判据拒。两种口径都必须是**硬拒**，不许出现
  // 宽度 1、数字位 0 的字段。
  assert_true(msg.contains("模式串") || msg.contains("数字位"))
}

///|
test "PA8: PIC V.（只有隐含小数点）没有任何数字位必须报错" {
  let msg = r15pa8_err("01 R.\n  05 A PIC V.\n")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("数字位"))
}

///|
test "PA8: PIC B（只有插入空格）没有任何数字位必须报错" {
  let msg = r15pa8_err("01 R.\n  05 A PIC B.\n")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("数字位"))
}

// ============================================================================
// 3) 逗号只能在小数点左侧
// ============================================================================

///|
test "PA8: PIC 9.99,99 的逗号在小数点右侧必须报错" {
  let msg = r15pa8_err("01 R.\n  05 A PIC 9.99,99.\n")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("逗号"))
}

///|
test "PA8: V 之后的逗号同样必须报错（V 也是小数点）" {
  let msg = r15pa8_err("01 R.\n  05 A PIC 9V99,9.\n")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("逗号"))
}

///|
test "PA8 回归：逗号在小数点左侧照常合法（99,999.99 宽度 9）" {
  assert_eq(r15pa8_width("99,999.99"), 9)
}

// ============================================================================
// 5) + / - 的位置
// ============================================================================

///|
test "PA8: PIC 9-9 的符号夹在数字位之间必须报错" {
  let msg = r15pa8_err("01 R.\n  05 A PIC 9-9.\n")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("符号") || msg.contains("+") || msg.contains("-"))
}

///|
test "PA8: PIC -9- 两端各一个符号必须报错（符号只能占一端）" {
  let msg = r15pa8_err("01 R.\n  05 A PIC -9-.\n")
  assert_true(msg != "<无错误>")
}

///|
test "PA8 回归：浮动插入串照常合法且宽度不变" {
  // 逐条锁住合法形态：宽度 = 模式串展开后字符数（V / P 不占）
  assert_eq(r15pa8_width("$$$9.99"), 7)
  assert_eq(r15pa8_width("***9"), 4)
  assert_eq(r15pa8_width("+++9"), 4)
  assert_eq(r15pa8_width("---9"), 4)
  assert_eq(r15pa8_width("ZZZ-"), 4)
  assert_eq(r15pa8_width("ZZ,ZZ9.99"), 9)
  assert_eq(r15pa8_width("ZZ9V99"), 5)
  assert_eq(r15pa8_width("9(5)CR"), 7)
  assert_eq(r15pa8_width("9(5)DB"), 7)
  assert_eq(r15pa8_width("999+"), 4)
}
