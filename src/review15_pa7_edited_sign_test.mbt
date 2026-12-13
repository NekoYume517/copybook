// 第十五轮评审（parser 域）PA7：**编辑型 PIC 上的 SIGN 子句被静默忽略**
// （与两份文档矛盾）。
//
// ## 缺陷形态（修复前实测）
//
//     05  A PIC 9(3)- SIGN IS TRAILING.
//
// exit 0、宽度 4（= 模式串宽度）、落盘与不写 SIGN **逐字节相同**。而
// SCOPE.md 与 docs/implementation.md 都写「编辑型上写 SIGN 解析期拒绝」——
// 实现只拒了带 `SEPARATE` 的那一种（CB-B12），`LEADING` / `TRAILING` 两种
// 写法照收后原地丢弃：copybook 声明了一个编码器完全不理会、也不告诉调用者
// 的属性，而 `verify` 因两侧用同一份被忽略的布局仍报 byte-identical。
//
// 修法：把判据从 `sign_separate` 扩成「**写了 SIGN 子句**即拒」（含
// LEADING / TRAILING / SEPARATE 全部写法）。文案说明编辑型的符号位置由
// 模式串自身表达（`+` `-` `CR` `DB`），独立 SIGN 无处落地。

///|
fn r15pa7_err(cb : String) -> String {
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
test "PA7: 编辑型 PIC + SIGN IS TRAILING 必须报错（修复前静默忽略）" {
  let msg = r15pa7_err("01 R.\n  05 A PIC 9(3)- SIGN IS TRAILING.\n")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("SIGN"))
  assert_true(msg.contains("编辑"))
  assert_true(msg.has_prefix("2:"))
  assert_true(!msg.has_prefix("2:1:"))
}

///|
test "PA7: 编辑型的 LEADING / TRAILING / SEPARATE 全部写法一并拒绝" {
  for
    cb in [
      "01 R.\n  05 A PIC 9(3)- SIGN IS LEADING.\n", "01 R.\n  05 A PIC ZZ9.99 SIGN IS LEADING.\n",
      "01 R.\n  05 A PIC ZZ9.99 SIGN IS TRAILING.\n", "01 R.\n  05 A PIC ZZ9.99 SIGN IS LEADING SEPARATE.\n",
      "01 R.\n  05 A PIC ZZ9.99 SIGN IS TRAILING SEPARATE.\n", "01 R.\n  05 A PIC 9(3)CR SIGN IS TRAILING.\n",
    ] {
    let msg = r15pa7_err(cb)
    assert_true(msg != "<无错误>")
    assert_true(msg.contains("SIGN"))
  }
}

///|
test "PA7 回归：无 SIGN 的编辑型照常解析、宽度不变" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC 9(3)-.\n"))
  assert_eq(layout.byte_length, 4)
  let plain = compile_layout(parse_copybook("01 R.\n  05 A PIC ZZ9.99.\n"))
  assert_eq(plain.byte_length, 6)
}

///|
test "PA7 回归：数值型的 SIGN 子句不受影响（改判据只针对编辑型）" {
  let trailing = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(3) SIGN IS TRAILING.\n"),
  )
  assert_eq(trailing.byte_length, 3)
  let sep = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(3) SIGN IS TRAILING SEPARATE.\n"),
  )
  assert_eq(sep.byte_length, 4)
}
