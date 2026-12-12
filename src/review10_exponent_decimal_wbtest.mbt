// 第十轮评审 F1（codec 面）：指数记法的定点数值被 `Double` 中转 → 静默改值。
//
// ## 缺陷形态（修复前）
//
//    01  R.
//        05  A  PIC S9(31) COMP-3.
//
//    {"R.A":1.234567890123456789e20}  → 落盘 123456789012345680000（原文 …678900）
//    {"R.A":123456789012345678900}    → 落盘 123456789012345678900（精确）
//
// 同一个数、同一个字段：写指数记法被改成 17 位有效数字，写完整十进制精确，
// exit 0、零提示。`FIDELITY.md` §5.6 与 README 的「定点数的系数是任意精度
// 十进制，两条路径都不经过 Double」由此被证伪。
//
// 同一入口两端还各自任意：`1e21` / `1e-7` 报 `cannot parse`（而它们的完整
// 十进制写法正常），`1e20` / `1e-6` 正常 —— 判据没有可解释的边界。
//
// 修法只做**字符串搬移**：符号 + 尾数 + 指数拆开后挪小数点，不做浮点运算。

///|
fn r10_exp_ok(r : Result[Bytes, DecodeError]) -> Bool {
  match r {
    Ok(_) => true
    Err(_) => false
  }
}

///|
test "review10: 指数记法展开后与完整十进制逐字节相同" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(31) COMP-3.\n"),
  )
  let from_exp = parse_jsonl_row(layout, "{\"R.A\":1.234567890123456789e20}").unwrap()
  let from_plain = parse_jsonl_row(layout, "{\"R.A\":123456789012345678900}").unwrap()
  // 字段值在 JSONL 路径上是「十进制原文」（无损），两侧必须字面一致
  inspect(
    from_exp.get("R.A").unwrap().to_display(),
    content="123456789012345678900",
  )
  inspect(
    from_plain.get("R.A").unwrap().to_display(),
    content="123456789012345678900",
  )
  let b1 = encode_record(layout, from_exp).unwrap()
  let b2 = encode_record(layout, from_plain).unwrap()
  assert_true(b1 == b2)
}

///|
test "review10: 展开器本身（纯字符串搬移，逐形态）" {
  // 正指数：尾数后补零
  inspect(expand_exponent_decimal("1.5E+2"), content="Some(150)")
  // 负指数：左侧补 0 与小数点
  inspect(expand_exponent_decimal("1e-7"), content="Some(0.0000001)")
  // 符号保留
  inspect(expand_exponent_decimal("-2.5e1"), content="Some(-25)")
  inspect(expand_exponent_decimal("+3e0"), content="Some(3)")
  // 小数点落在尾数中间
  inspect(expand_exponent_decimal("12.34e-1"), content="Some(1.234)")
  // 19 位有效数字：一位都不能丢
  inspect(
    expand_exponent_decimal("1.234567890123456789e20"),
    content="Some(123456789012345678900)",
  )
  // 不是指数形态 → 不归它管
  inspect(expand_exponent_decimal("123"), content="None")
  inspect(expand_exponent_decimal("1.5"), content="None")
  // 形态不合法 → None（调用方回落，不改变既有能力）
  inspect(expand_exponent_decimal("1e"), content="None")
  inspect(expand_exponent_decimal("e5"), content="None")
  inspect(expand_exponent_decimal("1e2x"), content="None")
  inspect(expand_exponent_decimal(".5e1"), content="None")
  // 病态指数：不展开（否则一份手写 JSONL 能把内存吃光）
  inspect(expand_exponent_decimal("1e999999"), content="None")
}

///|
test "review10: 指数两端不再一边拒收一边接受" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(31) COMP-3.\n"),
  )
  // 修复前：`cannot parse '1e+21'`
  let large = parse_jsonl_row(layout, "{\"R.A\":1e21}").unwrap()
  inspect(
    large.get("R.A").unwrap().to_display(),
    content="1000000000000000000000",
  )
  assert_true(r10_exp_ok(encode_record(layout, large)))
  // 修复前：`cannot parse '1e-7'`；小数字段同样要能进
  let small = compile_layout(parse_copybook("01 R.\n  05 A PIC S9(3)V9(7).\n"))
  let row = parse_jsonl_row(small, "{\"R.A\":1e-7}").unwrap()
  inspect(row.get("R.A").unwrap().to_display(), content="0.0000001")
  assert_true(r10_exp_ok(encode_record(small, row)))
}
