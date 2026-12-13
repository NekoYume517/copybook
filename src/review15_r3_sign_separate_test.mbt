// 第十五轮评审 R3（accept-invalid）：`SIGN` 子句的裸 `SEPARATE` 被接受。
//
// ## 缺陷形态（修复前）
//
// ```
// 01  R.
//     05  A   PIC S9(3) SIGN SEPARATE.
// ```
//
// 实测：接受，`A` 报 4 字节（符号字节白拿一个），`sign_leading = false`
// （隐式 TRAILING）。而 `SIGN SEPARATE LEADING` 当时被拒（「意料之外的
// 关键字 'LEADING'」）—— 同一个子句族的两种写法，一个放松一个收紧，两边
// 都没有依据。
//
// ## IBM 的语法
//
//     SIGN [IS] {LEADING | TRAILING} [SEPARATE [CHARACTER]]
//
// `LEADING` / `TRAILING` 是**必需词**：`SEPARATE` 只说明符号独占一个字节，
// 不说明它在哪一头。所以 `SIGN SEPARATE` 没有定义符号位置（TRAILING 只是
// 本实现的默认值，不是语言的规定），这是**歧义**而不是方言差异 —— 按项目
// 原则应当在解析期点名拒绝，而不是替用户猜一头。
//
// 同一处顺序也一并收窄：`SEPARATE` 写在位置词之前（`SIGN IS SEPARATE
// LEADING`）是词序错误，报错里给正确写法。此前 CB-32 把「两种顺序等价」
// 当成契约锁住（`src/sign_clause_order_test.mbt` 已按本轮结论改写）。
//
// 收窄的合法面只有「没写 LEADING/TRAILING」这一类；四种规范写法一个字都
// 不动，组级继承也不动。

///|
fn r15r3_err(cb : String) -> String {
  try {
    let _ = compile_layout(parse_copybook(cb))
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
}

///|
test "review15(R3): 裸 SIGN SEPARATE 被解析期拒绝，并给出正确写法" {
  for
    cb in [
      "01 R.\n  05 A PIC S9(3) SIGN SEPARATE.\n", "01 R.\n  05 A PIC S9(3) SIGN IS SEPARATE.\n",
      "01 R.\n  05 A PIC S9(3) SIGN SEPARATE CHARACTER.\n",
    ] {
    let msg = r15r3_err(cb)
    // 修复前第一条是 "ok"（接受、+1 字节）
    assert_true(msg != "ok")
    // 说明「LEADING/TRAILING 是必需词」
    assert_true(msg.contains("LEADING"))
    assert_true(msg.contains("TRAILING"))
    // 给出正确写法示例
    assert_true(msg.contains("SIGN IS LEADING SEPARATE"))
    assert_true(msg.contains("SIGN IS TRAILING SEPARATE"))
  }
}

///|
test "review15(R3): SEPARATE 写在位置词之前按词序错误拒绝" {
  for
    cb in [
      "01 R.\n  05 A PIC S9(3) SIGN SEPARATE LEADING.\n", "01 R.\n  05 A PIC S9(3) SIGN IS SEPARATE TRAILING.\n",
      "01 R.\n  05 A PIC S9(3) SIGN IS SEPARATE CHARACTER LEADING.\n",
    ] {
    let msg = r15r3_err(cb)
    assert_true(msg != "ok")
    // 点名顺序，并给出规范写法
    assert_true(msg.contains("SIGN IS LEADING SEPARATE"))
    assert_true(msg.contains("SIGN IS TRAILING SEPARATE"))
  }
}

///|
test "review15(R3): 裸 SEPARATE（连 SIGN 都不写）同样拒绝" {
  // 修复前走的是「单独 SEPARATE」分支，接受并给一个隐式 TRAILING 符号字节。
  let msg = r15r3_err("01 R.\n  05 A PIC S9(3) SEPARATE.\n")
  assert_true(msg != "ok")
  assert_true(msg.contains("SIGN IS LEADING SEPARATE"))
}

///|
test "review15(R3): 四种规范写法照旧（宽度与符号位置都不变）" {
  // 不带 SEPARATE 的两种：宽度不变（符号内嵌末位/首位）
  let lead = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(3) SIGN LEADING.\n"),
  )
  inspect(lead.byte_length, content="3")
  assert_true(lead.find("R.A").unwrap().pic.sign_leading)
  assert_false(lead.find("R.A").unwrap().pic.sign_separate)
  let trail = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(3) SIGN TRAILING.\n"),
  )
  inspect(trail.byte_length, content="3")
  assert_false(trail.find("R.A").unwrap().pic.sign_leading)
  // 带 SEPARATE 的两种：+1 字节，位置词生效
  let lead_sep = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(3) SIGN LEADING SEPARATE.\n"),
  )
  inspect(lead_sep.byte_length, content="4")
  assert_true(lead_sep.find("R.A").unwrap().pic.sign_separate)
  assert_true(lead_sep.find("R.A").unwrap().pic.sign_leading)
  // `SIGN IS TRAILING SEPARATE CHARACTER`：CHARACTER 只是语法后缀
  let trail_sep = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC S9(3) SIGN IS TRAILING SEPARATE CHARACTER.\n",
    ),
  )
  inspect(trail_sep.byte_length, content="4")
  assert_true(trail_sep.find("R.A").unwrap().pic.sign_separate)
  assert_false(trail_sep.find("R.A").unwrap().pic.sign_leading)
}

///|
test "review15(R3): 组级 SIGN 继承仍绿（宽度/偏移/解码都按原样）" {
  // 组上写规范形态，叶子继承：A 4 字节（3 数字 + 1 符号字节），B 从 4 开始。
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 G SIGN IS TRAILING SEPARATE.\n    10 A PIC S9(3).\n    10 B PIC X(1).\n",
    ),
  )
  inspect(layout.find("R.G.A").unwrap().byte_length, content="4")
  inspect(layout.find("R.G.B").unwrap().offset, content="4")
  inspect(layout.byte_length, content="5")
  // 尾部符号字节 0x4E 是 '+'：解出 123
  let row = decode_record(layout, bs([0xF1, 0xF2, 0xF3, 0x4E, 0x40])[:]).unwrap()
  match row.get("R.G.A") {
    Some(Decimal(d)) => assert_eq(d.to_string(), "123")
    Some(v) => fail("expected a decimal, got \{v.to_display()}")
    None => fail("R.G.A must decode")
  }
  // LEADING 形态的组级继承同样 +1 字节
  let lead = compile_layout(
    parse_copybook(
      "01 R.\n  05 G SIGN IS LEADING SEPARATE.\n    10 A PIC S9(3).\n",
    ),
  )
  inspect(lead.byte_length, content="4")
}
