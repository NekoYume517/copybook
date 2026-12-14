// review17 N1: Decimal -> COMP-2 必须与正确舍入的文本入口逐位一致。

///|
fn r17n1_layout(usage : String) -> RecordLayout raise ParseError {
  compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 A USAGE \{usage}.\n"),
    FloatMode::Ieee754,
  )
}

///|
fn r17n1_decimal_hex(
  layout : RecordLayout,
  coef : Int64,
  scale : Int32,
  neg : Bool,
) -> String {
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Decimal(Decimal::from_parts(coef, scale, neg))
  let b = encode_record(layout, row).unwrap()
  let sb = StringBuilder()
  for i = 0; i < b.length(); i = i + 1 {
    let v = b[i].to_int()
    let hi = if v >> 4 < 10 { 0x30 + (v >> 4) } else { 0x57 + (v >> 4) }
    let lo = if (v & 0xF) < 10 { 0x30 + (v & 0xF) } else { 0x57 + (v & 0xF) }
    sb.write_char(hi.unsafe_to_char())
    sb.write_char(lo.unsafe_to_char())
  }
  sb.to_string()
}

///|
fn r17n1_text_hex(layout : RecordLayout, line : String) -> String {
  let row = parse_jsonl_row(layout, line).unwrap()
  let b = encode_record(layout, row).unwrap()
  let sb = StringBuilder()
  for i = 0; i < b.length(); i = i + 1 {
    let v = b[i].to_int()
    let hi = if v >> 4 < 10 { 0x30 + (v >> 4) } else { 0x57 + (v >> 4) }
    let lo = if (v & 0xF) < 10 { 0x30 + (v & 0xF) } else { 0x57 + (v & 0xF) }
    sb.write_char(hi.unsafe_to_char())
    sb.write_char(lo.unsafe_to_char())
  }
  sb.to_string()
}

///|
test "review17 N1: Decimal scale 23/300/308 and negative scales round like Python" {
  let layout = r17n1_layout("COMP-2")
  let cases : Array[(Int64, Int32, Bool, String)] = [
    (1L, 23, false, "3b282db34012b251"),
    (7L, 23, false, "3b5527fcd8105c07"),
    (1L, 308, false, "000730d67819e8d2"),
    (1L, -308, false, "7fe1ccf385ebc8a0"),
    (1L, 300, false, "01a56e1fc2f8f359"),
    (1L, -300, false, "7e37e43c8800759c"),
  ]
  for (coef, scale, neg, want) in cases {
    let got = r17n1_decimal_hex(layout, coef, scale, neg)
    assert_eq(got, want)
  }
}

///|
test "review17 N1: Decimal and JSONL text paths produce identical COMP-2 bytes" {
  let layout = r17n1_layout("COMP-2")
  assert_eq(
    r17n1_decimal_hex(layout, 1L, 23, false),
    r17n1_text_hex(layout, "{\"R.A\":1e-23}"),
  )
  assert_eq(
    r17n1_decimal_hex(layout, 1L, -308, false),
    r17n1_text_hex(layout, "{\"R.A\":1e308}"),
  )
  assert_eq(
    r17n1_decimal_hex(layout, 1L, 23, true),
    r17n1_text_hex(layout, "{\"R.A\":\"-1e-23\"}"),
  )
}

///|
test "review17 N1: Decimal zero and denormal scales keep their signs and values" {
  let layout = r17n1_layout("COMP-2")
  assert_eq(r17n1_decimal_hex(layout, 0L, 0, false), "0000000000000000")
  assert_eq(r17n1_decimal_hex(layout, 0L, 0, true), "8000000000000000")
  assert_eq(r17n1_decimal_hex(layout, 0L, 309, true), "8000000000000000")
  // 10^-309 是 binary64 的非零 denormal；按正确舍入的文本路径。
  assert_eq(r17n1_decimal_hex(layout, 1L, 309, false), "0000b8157268fdaf")
  assert_eq(r17n1_decimal_hex(layout, 1L, 309, true), "8000b8157268fdaf")
}
