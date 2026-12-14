// ============================================================================
// review18 — 数值一次舍入 / JSONL 特殊字符串 / 旁路裸名 / 错误消息转义
// ============================================================================

///|
fn r18_enc_json(layout : RecordLayout, line : String) -> Result[Bytes, String] {
  match parse_jsonl_row(layout, line) {
    Err(e) => Err(e.to_display())
    Ok(row) =>
      match encode_record(layout, row) {
        Err(e) => Err(e.to_display())
        Ok(b) => Ok(b)
      }
  }
}

///|
fn r18_bytes_eq(b : Bytes, expected : Array[Int32]) -> Bool {
  if b.length() != expected.length() {
    return false
  }
  let mut i = 0
  while i < b.length() {
    if b[i].to_int() != expected[i] {
      return false
    }
    i = i + 1
  }
  true
}

///|
test "review18 C1: decimal -> binary32 / HFP rounds once (no double rounding)" {
  // COMP-1 IEEE：16777217.000000001 严格大于 binary32 中点 → 16777218
  let ieee = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 F COMP-1.\n"),
    Ieee754,
  )
  let b1 = r18_enc_json(ieee, "{\"R.F\":16777217.000000001}").unwrap()
  assert_true(r18_bytes_eq(b1, [0x4b, 0x80, 0x00, 0x01]))
  // COMP-1 HFP：1 + 2^-21 + tiny → 尾数末位进一
  let hfp = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 F COMP-1.\n"),
    Hfp,
  )
  let b2 = r18_enc_json(hfp, "{\"R.F\":1.000000476837158204}").unwrap()
  assert_true(r18_bytes_eq(b2, [0x41, 0x10, 0x00, 0x01]))
  // COMP-2 HFP：8 的规格化尾数有 56 位（F=2^55），ulp=2^-52；
  // 8 + 2^-53 + tiny 严格大于中点 → 8 + 2^-52。
  // （binary64 在 8 处的 ulp 是 2^-49，旧路径会先舍成恰好 8.0。）
  let hfp2 = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 F COMP-2.\n"),
    Hfp,
  )
  let b3 = r18_enc_json(
    hfp2, "{\"R.F\":8.00000000000000011102230246251565404237}",
  ).unwrap()
  assert_true(
    r18_bytes_eq(b3, [0x41, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01]),
  )
  // 同一数值走 Decimal 单元格（公开 API）也必须同字节
  let row : Map[String, CellValue] = Map([])
  row["R.F"] = Decimal(Decimal::from_parts(16777217000000001L, 9, false))
  let b4 = encode_record(ieee, row).unwrap()
  assert_true(r18_bytes_eq(b4, [0x4b, 0x80, 0x00, 0x01]))
  // 恰好在中点：最近偶数 → 16777216（0x4b800000）
  let b5 = r18_enc_json(ieee, "{\"R.F\":16777217}").unwrap()
  assert_true(r18_bytes_eq(b5, [0x4b, 0x80, 0x00, 0x00]))
}

///|
test "review18 C3: float text accepts only decimal syntax (or documented non-finite tokens)" {
  let ieee2 = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 F COMP-2.\n"),
    Ieee754,
  )
  assert_true(r18_enc_json(ieee2, "{\"R.F\":\"1_000\"}") is Err(_))
  assert_true(r18_enc_json(ieee2, "{\"R.F\":\"inf\"}") is Err(_))
  assert_true(r18_enc_json(ieee2, "{\"R.F\":\"nan\"}") is Err(_))
  assert_true(r18_enc_json(ieee2, "{\"R.F\":\"1.5\"}") is Ok(_))
  // 文档化的三个非有限 token 在 IEEE 下仍接受
  assert_true(r18_enc_json(ieee2, "{\"R.F\":\"NaN\"}") is Ok(_))
  assert_true(r18_enc_json(ieee2, "{\"R.F\":\"Infinity\"}") is Ok(_))
  assert_true(r18_enc_json(ieee2, "{\"R.F\":\"-Infinity\"}") is Ok(_))
}

///|
test "review18 C2: numeric-edited text Infinity survives JSONL roundtrip" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC Z(8).\n"))
  let data = ebcdic_encode("Infinity")
  let row = decode_record(layout, data).unwrap()
  let line = render_jsonl(layout, [row])
  let b = r18_enc_json(layout, line).unwrap()
  assert_eq(b, data)
}

///|
test "review18 F1: bare bypass key only feeds the first OCCURS element" {
  // __float_hex：R.F(1) 已显式给出，裸名 F 不能再落到 R.F(2)
  let lf = compile_layout(
    parse_copybook("01 R.\n  05 F OCCURS 2 TIMES COMP-1.\n  05 Z PIC X(1).\n"),
  )
  let bf = r18_enc_json(
    lf, "{\"R.F(1)\":1.5,\"__float_hex\":{\"R.F(1)\":\"41180000\",\"F\":\"40000000\"}}",
  ).unwrap()
  assert_true(
    r18_bytes_eq(bf, [0x41, 0x18, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40]),
  )
  // __nibbles：同形，第二元素的 sign 默认 12（C）而不是裸键的 15
  let ln = compile_layout(
    parse_copybook(
      "01 R.\n  05 N OCCURS 2 TIMES PIC S9(3) COMP-3.\n  05 Z PIC X(1).\n",
    ),
  )
  let bn = r18_enc_json(
    ln, "{\"R.N(1)\":\"12\",\"__nibbles\":{\"R.N(1)\":{\"sign\":12},\"N\":{\"sign\":15}}}",
  ).unwrap()
  assert_true(r18_bytes_eq(bn, [0x01, 0x2c, 0x00, 0x0c, 0x40]))
}

///|
test "review18 F2: JSONL error messages escape control characters from input" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 F PIC X(3).\n"))
  let err = match
    parse_jsonl_row(
      layout, "{\"R.F\":\"ABC\",\"bad\\u001b[2J\\u000aencode: line 99: fake\":1}",
    ) {
    Err(e) => e.to_display()
    Ok(_) => fail("unknown key must be rejected")
  }
  // 转义不能丢掉第一个控制字符之前的原文前缀（review19 自审）
  assert_true(err.contains("bad\\x1b"))
  assert_true(err.contains("\\x1b"))
  assert_true(err.contains("\\x0a"))
  assert_false(err.contains("\u{001b}"))
  assert_false(err.contains("\n"))
  // 数值字段的非法值回显同样转义
  let ln = compile_layout(parse_copybook("01 R.\n  05 N PIC 9(3).\n"))
  let nerr = match parse_jsonl_row(ln, "{\"R.N\":\"12\\u001b[31mZZ\"}") {
    Ok(row) =>
      match encode_record(ln, row) {
        Err(e) => e.to_display()
        Ok(_) => "ok"
      }
    Err(e) => e.to_display()
  }
  assert_true(nerr.contains("\\x1b"))
  assert_false(nerr.contains("\u{001b}"))
}
