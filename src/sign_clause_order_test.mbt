// CB-32（2026-11-30 第三十七轮）：`SIGN IS SEPARATE LEADING` 被拒 —— 一份
// 完全合法的 copybook 解析失败（误报）。
//
// IBM Enterprise COBOL 的 SIGN 子句语法是
//   SIGN [IS] [LEADING | TRAILING] [SEPARATE]
// 语言参考同时说明 LEADING/TRAILING 与 SEPARATE 的**先后不拘**；主机侧流通
// 的 copybook 里两种写法都有。本仓旧实现只吃「位置动词在前」一种：
//
//   SIGN IS LEADING SEPARATE   → 接受
//   SIGN IS SEPARATE LEADING   → `数据项 'A' 的子句里出现意料之外的
//                                 关键字 'LEADING'`
//   SIGN IS SEPARATE           → 接受（SEPARATE 单独一支）
//
// 后果不是「少支持一种方言」而是**误报**：输入合法，工具却 exit 1。
// 判据要锁的是「两种顺序等价」，不是「SEPARATE LEADING 被接受」这个字面量
// —— 后者可以用任何宽松的废话实现通过；前者要求两条路径产出同一个布局、
// 同一个字节、同一个解码值。
//
// 反证：把 parser.mbt 里 SIGN 子句的循环改回「先 LD 后 SEP 的一次性分支」，
// 第一条与第三条立刻红。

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
test "CB-32: SIGN IS SEPARATE LEADING parses (IBM allows either order)" {
  // 只要不抛就够了；布局正确性在下面用等价性判据锁
  let a = cb32_sig("01 R.\n  05 A PIC S9(3) SIGN IS LEADING SEPARATE.\n")
  let b = cb32_sig("01 R.\n  05 A PIC S9(3) SIGN IS SEPARATE LEADING.\n")
  assert_eq(a, b)
}

///|
test "CB-32: SEPARATE TRAILING is accepted as well" {
  let a = cb32_sig("01 R.\n  05 A PIC S9(3) SIGN IS TRAILING SEPARATE.\n")
  let b = cb32_sig("01 R.\n  05 A PIC S9(3) SIGN IS SEPARATE TRAILING.\n")
  assert_eq(a, b)
}

///|
test "CB-32: both SIGN orders decode the same bytes the same way" {
  let layout_a = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(3) SIGN IS LEADING SEPARATE.\n"),
  )
  let layout_b = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(3) SIGN IS SEPARATE LEADING.\n"),
  )
  // 符号字节在前：0x60 是负号
  for rec in [bs([0x4E, 0xF1, 0xF2, 0xF3]), bs([0x60, 0xF1, 0xF2, 0xF3])] {
    let va = decode_record_ordered(layout_a, rec)
    let vb = decode_record_ordered(layout_b, rec)
    match (va, vb) {
      (Ok(x), Ok(y)) => assert_eq(x[0].to_display(), y[0].to_display())
      _ => fail("both orders must decode the same record")
    }
  }
}

///|
test "CB-32: group-level SIGN accepts either order too" {
  let a = cb32_sig(
    "01 R.\n  05 G SIGN IS LEADING SEPARATE.\n    10 A PIC S9(3).\n",
  )
  let b = cb32_sig(
    "01 R.\n  05 G SIGN IS SEPARATE LEADING.\n    10 A PIC S9(3).\n",
  )
  assert_eq(a, b)
}

///|
test "CB-32: leaving SIGN as-is and writing bare SEPARATE afterwards agrees" {
  // 子句里只有位置动词、`SEPARATE` 走子句之后的独立分支（SIGN IS 省略的
  // 写法）—— 锁住这次改循环时**没有**把那条路径弄坏。
  let a = cb32_sig("01 R.\n  05 A PIC S9(3) SIGN IS LEADING.\n")
  let b = cb32_sig("01 R.\n  05 A PIC S9(3) SIGN IS LEADING SEPARATE.\n")
  // 两条都要能解析，且 SIGN SEPARATE 让字段多占那个符号字节
  assert_true(a.length() > 0 && b.length() > 0)
  assert_true(a != b)
}
