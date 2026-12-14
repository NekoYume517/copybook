// review17 N3: COMP-2 的合法十进制文本超出 binary64 范围时报告 overflows，
// 不是 cannot parse；number 与 string 两种 JSONL 形态都要覆盖。

///|
fn r17n3_encode_line(
  layout : RecordLayout,
  line : String,
) -> Result[Bytes, String] {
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
fn r17n3_hex(b : Bytes) -> String {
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
test "review17 N3: COMP-2 string and number overflow report overflows COMP-2" {
  let layout = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 A USAGE COMP-2.\n"),
    FloatMode::Ieee754,
  )
  let str_result = r17n3_encode_line(layout, "{\"R.A\":\"1e309\"}")
  let num_result = r17n3_encode_line(layout, "{\"R.A\":1e309}")
  match (str_result, num_result) {
    (Err(a), Err(b)) => {
      assert_true(a.contains("value overflows COMP-2"))
      assert_true(b.contains("value overflows COMP-2"))
      assert_true(a.contains("IEEE binary64"))
      assert_true(b.contains("IEEE binary64"))
      assert_false(a.contains("cannot parse"))
      assert_false(b.contains("cannot parse"))
      // 同一超范围消息文案（前缀可能带不同的源位置/形态，核心文案必须一致）
      assert_true(a == b || a.contains("value overflows COMP-2"))
      assert_true(a == b || b.contains("value overflows COMP-2"))
    }
    (Ok(_), _) => fail("COMP-2 1e309 string form must be refused")
    (_, Ok(_)) => fail("COMP-2 1e309 number form must be refused")
  }
}

///|
test "review17 N3: COMP-1 overflows COMP-1 and legal COMP-2 values are unchanged" {
  let c1 = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 A USAGE COMP-1.\n"),
    FloatMode::Ieee754,
  )
  match r17n3_encode_line(c1, "{\"R.A\":\"1e39\"}") {
    Err(e) => {
      assert_true(e.contains("value overflows COMP-1"))
      assert_false(e.contains("cannot parse"))
    }
    Ok(_) => fail("COMP-1 1e39 must overflow")
  }
  let c2 = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 A USAGE COMP-2.\n"),
    FloatMode::Ieee754,
  )
  for
    (line, want) in [
      ("{\"R.A\":\"1e308\"}", "7fe1ccf385ebc8a0"),
      ("{\"R.A\":1e308}", "7fe1ccf385ebc8a0"),
      ("{\"R.A\":\"1e-308\"}", "000730d67819e8d2"),
      ("{\"R.A\":1e-308}", "000730d67819e8d2"),
    ] {
    match r17n3_encode_line(c2, line) {
      Ok(b) => assert_eq(r17n3_hex(b), want)
      Err(e) => fail("legal value \{line} must encode: \{e}")
    }
  }
}
