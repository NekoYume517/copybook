// 2026-11-16：公开 PicClause / RecordLayout 可由调用方手工构造，
// parser 的位数上限不替代解码器的系数表示能力。
//
// 2026-12-11 复审修订：这里原来锁的是「19 位就报 Int64 溢出」。那条限制是
// **实现能力**，不是 IBM 语义 —— PACKED-DECIMAL 在 ARITH(EXTEND) 下到 31 位，
// 手工布局更没有 18 位的理由。现在系数走任意精度十进制（窄 Int64 / 宽数字串），
// 19 位必须**精确解出并往返**，而不是报错。测试随之改成锁新契约：
// 值不出错、不静默回绕成负数、字节往返恒等。

///|
fn mno_single(pic : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook("01 R.\n  05 A PIC \{pic}.\n"))
}

///|
test "manual 19-digit zoned layout decodes exactly (no Int64 wrap)" {
  let base = mno_single("9(18)")
  let pic = { ..base.fields[0].pic, digits: 19, storage_digits: 19, }
  let field = { ..base.fields[0], byte_length: 19, total_length: 19, pic, }
  let layout = {
    ..base,
    byte_length: 19,
    fields: [field],
    all_fields: [field],
  }
  let record = bs([
    0xF9, 0xF9, 0xF9, 0xF9, 0xF9, 0xF9, 0xF9, 0xF9, 0xF9, 0xF9, 0xF9, 0xF9, 0xF9,
    0xF9, 0xF9, 0xF9, 0xF9, 0xF9, 0xF9,
  ])
  let expected = "9999999999999999999"
  match decode_record(layout, record) {
    Ok(m) =>
      match m.get("R.A") {
        Some(Decimal(d)) => {
          // 19 位放不进 Int64，必须是宽表示，且值精确。
          assert_true(d.is_wide())
          assert_eq(d.to_string(), expected)
          assert_eq(d.as_int64(), None)
        }
        Some(other) => fail("expected Decimal, got \{other.to_display()}")
        None => fail("missing R.A")
      }
    Err(e) => fail("19 zoned nines must decode exactly: \{e.to_display()}")
  }
  // 字节往返：19 位 zoned 的宽度、符号半字节都要原样写回。
  let row = decode_record(layout, record).unwrap()
  assert_eq(encode_record(layout, row).unwrap(), record)
}

///|
test "manual 19-digit packed layout decodes exactly (no Int64 wrap)" {
  let base = mno_single("9(18) COMP-3")
  let pic = { ..base.fields[0].pic, digits: 19, storage_digits: 19, }
  let field = { ..base.fields[0], pic, }
  let layout = { ..base, fields: [field], all_fields: [field], }
  let record = bs([0x99, 0x99, 0x99, 0x99, 0x99, 0x99, 0x99, 0x99, 0x99, 0x9F])
  let expected = "9999999999999999999"
  match decode_record(layout, record) {
    Ok(m) =>
      match m.get("R.A") {
        Some(Decimal(d)) => {
          assert_true(d.is_wide())
          assert_eq(d.to_string(), expected)
        }
        Some(other) => fail("expected Decimal, got \{other.to_display()}")
        None => fail("missing R.A")
      }
    Err(e) => fail("19 packed nines must decode exactly: \{e.to_display()}")
  }
  let row = decode_record(layout, record).unwrap()
  assert_eq(encode_record(layout, row).unwrap(), record)
}
