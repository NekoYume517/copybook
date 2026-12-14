// 2026-11-19 对抗性回归：Decimal 的值定义为 coefficient × 10^(-scale)。
// 转 COMP-1/COMP-2 时负 scale 必须乘 10 的正幂，不能和正 scale 一样走除法。
// Decimal 的值域不等于 PicClause 的 [-18,18] 域；极端 scale 也必须保持数学
// 语义，只是不能通过线性循环计算。

///|
test "Decimal with negative scale keeps its magnitude in every float mode and width" {
  let value = Decimal::from_parts(123L, -2, false)
  assert_eq(value.to_string(), "12300")
  for mode in [FloatMode::Hfp, FloatMode::Ieee754] {
    for usage in ["COMP-1", "COMP-2"] {
      let layout = compile_layout_with_float_mode(
        parse_copybook("01 R.\n  05 A USAGE \{usage}.\n"),
        mode,
      )
      let row : Map[String, CellValue] = Map([])
      row["R.A"] = Decimal(value)
      let encoded = encode_record(layout, row).unwrap()
      match decode_record(layout, encoded).unwrap().get("R.A") {
        Some(Float(actual)) => assert_eq(actual, 12300.0)
        _ => fail("Decimal 12300 must decode back as Float 12300")
      }
    }
  }
}

///|
test "COMP-2 preserves a legitimate Decimal scale of 19" {
  let layout = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 A USAGE COMP-2.\n"),
    FloatMode::Ieee754,
  )
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Decimal(Decimal::from_parts(1L, 19, false))
  let encoded = encode_record(layout, row).unwrap()
  match decode_record(layout, encoded).unwrap().get("R.A") {
    Some(Float(actual)) => assert_eq(actual, 0.0000000000000000001)
    _ => fail("Decimal scale 19 must decode as Float")
  }
}

///|
test "COMP-2 retains finite values on both sides of the pow10 boundary" {
  // 1e±308 按正确舍入的十进制转换取值（与 Python struct.pack 一致）；
  // 旧断言用的是循环乘 10.0 得到的近似 boundary，现已随正确舍入路径更新。
  let layout = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 A USAGE COMP-2.\n"),
    FloatMode::Ieee754,
  )
  // (scale, expected Float bit pattern as Int64)
  for
    (scale, expected_bits) in [
      (308, 2024022533073106L),
      (-308, 9214871658872686752L),
    ] {
    let row : Map[String, CellValue] = Map([])
    row["R.A"] = Decimal(Decimal::from_parts(1L, scale, false))
    let encoded = encode_record(layout, row).unwrap()
    match decode_record(layout, encoded).unwrap().get("R.A") {
      Some(Float(actual)) =>
        assert_eq(actual.reinterpret_as_int64(), expected_bits)
      _ => fail("finite boundary value must decode as Float")
    }
  }
}

///|
test "COMP-2 keeps a tiny Decimal scale as a denormal instead of collapsing to +0" {
  let layout = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 A USAGE COMP-2.\n"),
    FloatMode::Ieee754,
  )
  // 10^-309 在 IEEE binary64 里**是可表示的** denormal（最小 denormal 约
  // 4.94e-324）。旧实现按 `scale > 308 → 0.0` 短路，把值换成 +0 —— 与输入
  // 不是同一个数（第十四轮评审，C1 第二半）。改成按 300 一档分块除之后，
  // 309 这一档落成真 denormal。
  //
  // 旧断言（`actual == +0.0`）锁的正是那个错值，本轮按 FIDELITY §5.3
  // 「更小则下溢，报错（不静默截断）」的口径改成「必须非零且量级正确」。
  for negative in [false, true] {
    let row : Map[String, CellValue] = Map([])
    row["R.A"] = Decimal(Decimal::from_parts(1L, 309, negative))
    let encoded = encode_record(layout, row).unwrap()
    match decode_record(layout, encoded).unwrap().get("R.A") {
      Some(Float(actual)) => {
        assert_true(actual != 0.0)
        if negative {
          assert_true(actual < 0.0)
        } else {
          assert_true(actual > 0.0)
        }
        assert_true(actual.abs() < 1.0e-308)
      }
      _ => fail("Decimal 10^-309 must decode as a nonzero Float")
    }
  }
}

///|
test "COMP-2 Decimal scales outside binary64 are refused, not written as 0 / Inf" {
  let layout = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 A USAGE COMP-2.\n"),
    FloatMode::Ieee754,
  )
  // 真超出 binary64 值域的两端（10^-2e9 与 10^309 以上）以前分别静默写成
  // +0 / +Inf；同一个「非零值塌成 0 / ±Inf」判据现在也覆盖 `Decimal`，
  // 因此这两端一律报错。零系数的极端 scale 不受影响（见下一条测试）。
  for
    (scale, negative) in [
      (2000000000, false),
      (2000000000, true),
      (-309, false),
      (-309, true),
      (-2147483648, false),
      (-2147483648, true),
    ] {
    let row : Map[String, CellValue] = Map([])
    row["R.A"] = Decimal(Decimal::from_parts(1L, scale, negative))
    match encode_record(layout, row) {
      Err(_) => ()
      Ok(_) =>
        fail("Decimal 10^-\{scale} (negative=\{negative}) must be refused")
    }
  }
}

///|
test "COMP-2 extreme zero scales never turn zero into NaN" {
  let layout = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 A USAGE COMP-2.\n"),
    FloatMode::Ieee754,
  )
  for scale in [-2147483648, -309, 309, 2000000000] {
    for negative in [false, true] {
      let row : Map[String, CellValue] = Map([])
      row["R.A"] = Decimal(Decimal::from_parts(0L, scale, negative))
      let encoded = encode_record(layout, row).unwrap()
      match decode_record(layout, encoded).unwrap().get("R.A") {
        Some(Float(actual)) => {
          let expected = if negative { -9223372036854775808L } else { 0L }
          assert_eq(actual.reinterpret_as_int64(), expected)
        }
        _ => fail("extreme zero must decode as Float")
      }
    }
  }
}
