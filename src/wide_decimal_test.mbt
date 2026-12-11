// 任意精度十进制系数回归（2026-12-11 复审修订）
//
// 复审意见 2：「已声明支持的 COMP-3 字段仍会拒绝超过 Int64 容量的合法数值」。
//
// IBM 的 PACKED-DECIMAL 在 `ARITH(EXTEND)`（Enterprise COBOL 默认）下允许
// 1..31 位数字：`PIC S9(31) COMP-3` 占 16 字节，合法值可以到 10^31 - 1。
// 旧实现把系数收在 `Int64`（约 9.2e18，19 位），于是 20..31 位的值被
// "packed decimal exceeds supported Int64 magnitude" 拒收 —— 声明支持 31 位、
// 实际只支持 19 位。
//
// 本文件锁的是新契约：
//   1. 31 位 packed 值**精确**解出（宽表示），符号、JSONL 往返、字节往返都对；
//   2. 19 位边界两侧：装得进 Int64 的仍然窄表示，装不进的自动转宽；
//   3. 带小数点的 31 位字段（21 位整数 + 10 位小数）也精确；
//   4. 字段容量仍然是权威：32 位值进 31 位字段必须报错，不截断；
//   5. COMP-5 8 字节容器的满量程（2^64-1）与 2^63 边界两侧都精确。

///|
fn wd_layout(copybook : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(copybook))
}

///|
fn wd_decimal(
  layout : RecordLayout,
  bytes : Bytes,
  key : String,
) -> Decimal raise {
  match decode_record(layout, bytes) {
    Ok(m) =>
      match m.get(key) {
        Some(Decimal(d)) => d
        Some(other) => fail("expected Decimal, got \{other.to_display()}")
        None => fail("missing \{key}")
      }
    Err(e) => fail("decode must succeed: \{e.to_display()}")
  }
}

///|
test "wide decimal: 31-digit COMP-3 magnitude decodes exactly (both signs)" {
  let layout = wd_layout("01 R.\n  05 A PIC S9(31) COMP-3.\n")
  // 31 位是奇数 → 没有前导填充半字节：15 字节 0x99 + 末字节 0x9C/0x9D。
  let nines = "9999999999999999999999999999999"
  let pos : Bytes = b"\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x9C"
  let neg : Bytes = b"\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x9D"
  let dp = wd_decimal(layout, pos, "R.A")
  assert_true(dp.is_wide())
  assert_false(dp.negative)
  assert_eq(dp.to_string(), nines)
  let dn = wd_decimal(layout, neg, "R.A")
  assert_true(dn.is_wide())
  assert_true(dn.negative)
  assert_eq(dn.to_string(), "-" + nines)
  // 字节往返：符号半字节与 16 字节宽度都必须原样写回。
  for rec in [pos, neg] {
    let row = decode_record(layout, rec).unwrap()
    assert_eq(encode_record(layout, row).unwrap(), rec)
    match roundtrip_check(layout, rec.exact_view()) {
      Ok(mismatch) =>
        match mismatch {
          None => ()
          Some(off) => fail("byte mismatch at \{off}")
        }
      Err(e) => fail("roundtrip must succeed: \{e.to_display()}")
    }
  }
}

///|
test "wide decimal: 31-digit value survives the JSONL path byte-identically" {
  let layout = wd_layout("01 R.\n  05 A PIC S9(31) COMP-3.\n")
  let rec : Bytes = b"\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x9D"
  let row = decode_record(layout, rec).unwrap()
  let text = render_jsonl(layout, [row])
  // JSONL 里的数字必须是精确原文（31 位），不是 double 的近似写法。
  assert_true(text.contains("9999999999999999999999999999999"))
  let round = parse_jsonl_row(layout, text).unwrap()
  assert_eq(encode_record(layout, round).unwrap(), rec)
}

///|
test "wide decimal: 19-digit boundary picks narrow or wide by magnitude" {
  // 19 位仍可能装进 Int64：9223372036854775807 = Int64::MAX。
  let layout = wd_layout("01 R.\n  05 A PIC S9(19) COMP-3.\n")
  // 位数 19、无填充：9 字节 0x99 + 末字节把最后一位与符号挤在一起。
  let all_nines = wd_decimal(
    layout, b"\x99\x99\x99\x99\x99\x99\x99\x99\x99\x9C", "R.A",
  )
  assert_true(all_nines.is_wide())
  assert_eq(all_nines.to_string(), "9999999999999999999")
  // 恰好 Int64::MAX 的 19 位串：仍走窄表示，`as_int64` 给出精确值。
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Text("9223372036854775807")
  let encoded = encode_record(layout, row).unwrap()
  let narrow = wd_decimal(layout, encoded, "R.A")
  assert_false(narrow.is_wide())
  assert_eq(narrow.as_int64(), Some(9223372036854775807L))
  assert_eq(narrow.to_string(), "9223372036854775807")
  // 再加一：幅值 2^63 装不进 Int64::MAX，必须转宽表示而不是回绕成负数。
  let row2 : Map[String, CellValue] = Map([])
  row2["R.A"] = Text("9223372036854775808")
  let encoded2 = encode_record(layout, row2).unwrap()
  let wide = wd_decimal(layout, encoded2, "R.A")
  assert_true(wide.is_wide())
  assert_eq(wide.as_int64(), None)
  assert_eq(wide.to_string(), "9223372036854775808")
  assert_eq(
    encode_record(layout, decode_record(layout, encoded2).unwrap()).unwrap(),
    encoded2,
  )
}

///|
test "wide decimal: 31-digit scaled COMP-3 field keeps its scale exactly" {
  // 21 位整数 + 10 位小数 = 31 位，scale = 10。
  let layout = wd_layout("01 R.\n  05 A PIC S9(21)V9(10) COMP-3.\n")
  assert_eq(layout.byte_length, 16)
  let text = "123456789012345678901.2345678901"
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Text(text)
  let encoded = encode_record(layout, row).unwrap()
  let d = wd_decimal(layout, encoded, "R.A")
  assert_true(d.is_wide())
  assert_eq(d.scale, 10)
  assert_eq(d.to_string(), text)
  // JSONL 往返：原文进、原文出，再编码回同一串字节。
  let row2 = decode_record(layout, encoded).unwrap()
  let jsonl = render_jsonl(layout, [row2])
  assert_true(jsonl.contains(text))
  assert_eq(
    encode_record(layout, parse_jsonl_row(layout, jsonl).unwrap()).unwrap(),
    encoded,
  )
}

///|
test "wide decimal: scale alignment fills zeros into the wide coefficient" {
  // 值 1 写进 scale=10 的字段 → 系数 10000000000（11 位，窄）；
  // 再把 31 位宽值写进同一字段，对齐不得把宽值压回 Int64。
  let layout = wd_layout("01 R.\n  05 A PIC S9(21)V9(10) COMP-3.\n")
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Text("1")
  let encoded = encode_record(layout, row).unwrap()
  assert_eq(wd_decimal(layout, encoded, "R.A").to_string(), "1.0000000000")
  // 已经 31 位的值：scale 相同，恒等通过。
  let big = "999999999999999999999.9999999999"
  let row2 : Map[String, CellValue] = Map([])
  row2["R.A"] = Text(big)
  let encoded2 = encode_record(layout, row2).unwrap()
  assert_eq(wd_decimal(layout, encoded2, "R.A").to_string(), big)
}

///|
test "wide decimal: 32 digits into a 31-digit field is refused, not truncated" {
  // 声明的位数是权威：多一位就必须报错（与 zoned/packed 同一口径）。
  let layout = wd_layout("01 R.\n  05 A PIC S9(31) COMP-3.\n")
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Text("99999999999999999999999999999999")
  match encode_record(layout, row) {
    Ok(_) => fail("32 digits must not fit a 31-digit field")
    Err(InvalidNumeric(_, msg)) => {
      assert_true(msg.contains("field holds 31"))
      // 不截断：错误里给出的是完整的 32 位原文。
      assert_true(msg.contains("99999999999999999999999999999999"))
    }
    Err(e) => fail("expected InvalidNumeric, got \{e.to_display()}")
  }
}

///|
test "wide decimal: 19-digit value into an 18-digit zoned field is refused" {
  let layout = wd_layout("01 R.\n  05 A PIC S9(18).\n")
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Text("9999999999999999999")
  match encode_record(layout, row) {
    Ok(_) => fail("19 digits must not fit an 18-digit zoned field")
    Err(InvalidNumeric(_, msg)) => assert_true(msg.contains("field holds 18"))
    Err(e) => fail("expected InvalidNumeric, got \{e.to_display()}")
  }
}

///|
test "wide decimal: COMP-5 8-byte signed and unsigned boundaries are exact" {
  let signed = wd_layout("01 R.\n  05 A PIC S9(18) COMP-5.\n")
  // -2^63 是 8 字节补码的最小值：幅值 2^63 用 Int64::MIN 表示（窄）。
  let min_bytes : Bytes = b"\x80\x00\x00\x00\x00\x00\x00\x00"
  let dmin = wd_decimal(signed, min_bytes, "R.A")
  assert_true(dmin.negative)
  assert_eq(dmin.to_string(), "-9223372036854775808")
  assert_eq(
    encode_record(signed, decode_record(signed, min_bytes).unwrap()).unwrap(),
    min_bytes,
  )
  let unsigned = wd_layout("01 R2.\n  05 A PIC 9(18) COMP-5.\n")
  // 2^64-1 = 18446744073709551615（20 位）必须精确解出并写回。
  let max_bytes : Bytes = b"\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF"
  let dmax = wd_decimal(unsigned, max_bytes, "R2.A")
  assert_true(dmax.is_wide())
  assert_eq(dmax.to_string(), "18446744073709551615")
  assert_eq(
    encode_record(unsigned, decode_record(unsigned, max_bytes).unwrap()).unwrap(),
    max_bytes,
  )
  // 非 COMP-5 的 COMP 仍按声明的 18 位十进制容量拒绝同一份字节。
  let comp = wd_layout("01 R3.\n  05 A PIC 9(18) COMP.\n")
  assert_true(decode_record(comp, max_bytes) is Err(_))
}
