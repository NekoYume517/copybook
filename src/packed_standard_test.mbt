///|
test "IBM packed: even precision has a leading zero nibble" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(4) COMP-3.\n"),
  )
  let row = decode_record(layout, b"\x01\x23\x4C").unwrap()
  match row.get("R.A") {
    Some(Decimal(d)) => {
      assert_eq(d.coefficient, 1234L)
      assert_eq(d.pad_nibble, Some(0))
    }
    _ => assert_true(false)
  }
  assert_eq(encode_record(layout, row).unwrap(), b"\x01\x23\x4C")
}

///|
test "IBM packed: encoding even precision does not append a zero digit" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(4) COMP-3.\n"),
  )
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Int(-1234L)
  assert_eq(encode_record(layout, row).unwrap(), b"\x01\x23\x4D")
}

///|
test "IBM packed: nonzero or nondecimal leading padding is rejected" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(4) COMP-3.\n"),
  )
  for bytes in [b"\x11\x23\x4C", b"\xF1\x23\x4C", b"\x12\x34\x0C"] {
    assert_true(decode_record(layout, bytes) is Err(_))
  }
}

///|
test "IBM packed: odd precision ending in zero has no padding" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(3) COMP-3.\n"),
  )
  let row = decode_record(layout, b"\x12\x0C").unwrap()
  match row.get("R.A") {
    Some(Decimal(d)) => assert_eq(d.pad_nibble, None)
    _ => assert_true(false)
  }
}

///|
test "IBM packed: 31-digit ARITH(EXTEND) field decodes values within Int64" {
  // PIC S9(31) COMP-3 是 16 字节；这个值只有 3 位有效数字，其余是前导零。
  // 31 位的**PIC 宽度**与 Int64 系数容量是两件事：宽度支持，值必须装得下。
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(31) COMP-3.\n"),
  )
  assert_eq(layout.byte_length, 16)
  let rec : Bytes = b"\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x12\x3C"
  let row = decode_record(layout, rec).unwrap()
  match row.get("R.A") {
    Some(Decimal(d)) => assert_eq(d.coefficient, 123L)
    Some(Int(v)) => assert_eq(v, 123L)
    _ => fail("R.A must decode")
  }
  assert_eq(encode_record(layout, row).unwrap(), rec)
}

///|
test "IBM packed: 31-digit field above Int64 magnitude is rejected, not wrapped" {
  // 31 个 9 + 符号 C：PIC 宽度合法，但绝对值超过 2^63-1。
  // `Decimal.coefficient` 是 Int64，这里必须**显式拒绝**；静默回绕会给出
  // 一个错误的负数（比任何「不支持」都糟）。
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(31) COMP-3.\n"),
  )
  let rec : Bytes = b"\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x99\x9C"
  match decode_record(layout, rec) {
    Ok(_) => fail("31 digits above Int64 magnitude must be rejected")
    Err(e) =>
      assert_true(e.to_display().contains("exceeds supported Int64 magnitude"))
  }
}
