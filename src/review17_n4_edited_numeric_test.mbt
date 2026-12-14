// review17 N4: numeric-edited 是纯文本路径；数值单元格必须显式拒绝，
// 不得被当普通字符串左对齐补齐。

///|
fn r17n4_layout(pic : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook("01 R.\n  05 A PIC \{pic}.\n"))
}

///|
fn r17n4_rows(
  pic : String,
  v : CellValue,
) -> Result[Bytes, String] raise ParseError {
  let layout = r17n4_layout(pic)
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = v
  match encode_record(layout, row) {
    Ok(b) => Ok(b)
    Err(e) => Err(e.to_display())
  }
}

///|
test "review17 N4: numeric cells into edited fields are rejected as TextNotEncodable" {
  let cases : Array[(String, CellValue)] = [
    ("ZZZ9", Int(123L)),
    ("ZZZ9", Decimal(Decimal::from_parts(123L, 0, false))),
    ("ZZZ9", Float(123.0)),
    ("ZZZ9", Bool(true)),
    ("+9(3)", Int(123L)),
    ("9(3)CR", Int(-123L)),
    ("9(3)-", Int(-123L)),
  ]
  for (pic, value) in cases {
    let layout = r17n4_layout(pic)
    let row : Map[String, CellValue] = Map([])
    row["R.A"] = value
    match encode_record(layout, row) {
      Ok(b) =>
        fail(
          "PIC \{pic} must reject a non-text cell, wrote \{b.length()} bytes",
        )
      Err(TextNotEncodable(_, detail)) => {
        assert_true(detail.contains("R.A"))
        assert_true(detail.contains("text"))
      }
      Err(e) =>
        fail("PIC \{pic} must report TextNotEncodable, got \{e.to_display()}")
    }
  }
}

///|
test "review17 N4: edited fields still encode explicit display text" {
  match r17n4_rows("ZZZ9", Text(" 123")) {
    Ok(b) => assert_eq(b.to_array(), [b'\x40', b'\xF1', b'\xF2', b'\xF3'])
    Err(e) => fail("explicit display text must encode: \{e}")
  }
  match r17n4_rows("9(3)CR", Text("123CR")) {
    Ok(b) =>
      assert_eq(b.to_array(), [b'\xF1', b'\xF2', b'\xF3', b'\xC3', b'\xD9'])
    Err(e) => fail("explicit CR text must encode: \{e}")
  }
}

///|
test "review17 N4: JSONL numeric literal into edited field is rejected, string works" {
  let layout = r17n4_layout("ZZZ9")
  match parse_jsonl_row(layout, "{\"R.A\":123}") {
    Err(e) => assert_true(e.to_display().contains("text"))
    Ok(row) =>
      match encode_record(layout, row) {
        Ok(_) => fail("JSONL number 123 into PIC ZZZ9 must not silently encode")
        Err(TextNotEncodable(_, detail)) => assert_true(detail.contains("text"))
        Err(e) => fail("expected TextNotEncodable, got \{e.to_display()}")
      }
  }
  let row = parse_jsonl_row(layout, "{\"R.A\":\" 123\"}").unwrap()
  let b = encode_record(layout, row).unwrap()
  assert_eq(b.to_array(), [b'\x40', b'\xF1', b'\xF2', b'\xF3'])
}
