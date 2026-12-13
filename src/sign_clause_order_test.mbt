// CB-32（2026-11-30 第三十七轮）当年把「SIGN 的两种词序等价」锁成契约：
//
//   SIGN IS LEADING SEPARATE   → 接受
//   SIGN IS SEPARATE LEADING   → 接受（本轮之前为「意料之外的关键字」）
//   SIGN IS SEPARATE           → 接受（SEPARATE 单独一支）
//
// **2026-12-13 第十五轮评审（R3）推翻了这套判据**：IBM「SIGN clause」的语法是
//
//     SIGN [IS] {LEADING | TRAILING} [SEPARATE [CHARACTER]]
//
// `LEADING`/`TRAILING` 是**必需词**。`SEPARATE` 只说明符号独占一个字节，不
// 说明它在哪一头 —— 于是
//
//   - `SIGN IS SEPARATE` / `SIGN SEPARATE` 没有定义符号位置（旧实现悄悄按
//     TRAILING 处理并 +1 字节）⇒ 解析期拒绝，报「缺 LEADING/TRAILING」；
//   - `SIGN IS SEPARATE LEADING` 是**词序错误**（不是方言差异）⇒ 解析期
//     拒绝，报正确写法；
//   - 四种规范写法（`LEADING` / `TRAILING` / `LEADING SEPARATE` /
//     `TRAILING SEPARATE [CHARACTER]`）与组级继承一个字都不动。
//
// 本文件因此从「两种顺序等价」改锁**新契约**：错序/缺位置一律拒，
// 规范写法之间仍然等价（`SIGN IS` 省略与否、`LEADING SEPARATE` 的
// IS 形态），并且组级继承照旧。行为级回归在
// `src/review15_r3_sign_separate_test.mbt`。

///|
fn cb32_sig(src : String) -> String raise ParseError {
  let layout = compile_layout(parse_copybook(src))
  let sb = StringBuilder()
  for f in layout.fields {
    sb.write_string("\{f.path}:\{f.offset}+/\{f.byte_length};")
  }
  sb.write_string("|len=\{layout.byte_length}")
  sb.to_string()
}

///|
fn cb32_err(src : String) -> String {
  try {
    let _ = cb32_sig(src)
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
}

///|
test "CB-32(R3): SIGN IS SEPARATE LEADING 现在按词序错误拒绝" {
  let msg = cb32_err("01 R.\n  05 A PIC S9(3) SIGN IS SEPARATE LEADING.\n")
  assert_true(msg != "ok")
  assert_true(msg.contains("SIGN IS LEADING SEPARATE"))
}

///|
test "CB-32(R3): SIGN IS SEPARATE TRAILING 同样按词序错误拒绝" {
  let msg = cb32_err("01 R.\n  05 A PIC S9(3) SIGN IS SEPARATE TRAILING.\n")
  assert_true(msg != "ok")
  assert_true(msg.contains("SIGN IS TRAILING SEPARATE"))
}

///|
test "CB-32(R3): SIGN IS SEPARATE（缺位置词）被拒绝，裸 SEPARATE 同罪" {
  assert_true(cb32_err("01 R.\n  05 A PIC S9(3) SIGN IS SEPARATE.\n") != "ok")
  assert_true(cb32_err("01 R.\n  05 A PIC S9(3) SEPARATE.\n") != "ok")
}

///|
test "CB-32(R3): 组级 SIGN 也不再接受错序/缺位置" {
  assert_true(
    cb32_err("01 R.\n  05 G SIGN IS SEPARATE LEADING.\n    10 A PIC S9(3).\n") !=
    "ok",
  )
  assert_true(
    cb32_err("01 R.\n  05 G SIGN IS SEPARATE.\n    10 A PIC S9(3).\n") != "ok",
  )
}

///|
test "CB-32(R3): 规范写法之间仍然等价（SIGN IS 省略与否）" {
  // 两条都是规范形态，布局与宽度必须逐字符相同：4 字节、符号在前。
  let a = cb32_sig("01 R.\n  05 A PIC S9(3) SIGN IS LEADING SEPARATE.\n")
  let b = cb32_sig("01 R.\n  05 A PIC S9(3) SIGN LEADING SEPARATE.\n")
  assert_eq(a, b)
  // 字节级：同一条记录两种写法解出同一个值
  let layout_a = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(3) SIGN IS LEADING SEPARATE.\n"),
  )
  let layout_b = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(3) SIGN LEADING SEPARATE.\n"),
  )
  for rec in [bs([0x4E, 0xF1, 0xF2, 0xF3]), bs([0x60, 0xF1, 0xF2, 0xF3])] {
    let va = decode_record_ordered(layout_a, rec)
    let vb = decode_record_ordered(layout_b, rec)
    match (va, vb) {
      (Ok(x), Ok(y)) => assert_eq(x[0].to_display(), y[0].to_display())
      _ => fail("both spellings must decode the same record")
    }
  }
}
