// review17 N2: 超过 38 位但 scale 对齐后可丢弃全零低位的字面量必须被接受，
// number 与 string 两入口给出相同结论与文案。

///|
fn r17n2_encode_text_or_num(
  layout : RecordLayout,
  path : String,
  value : String,
  quoted : Bool,
) -> Result[Bytes, String] {
  let line = if quoted {
    "{\"" + path + "\":\"" + value + "\"}"
  } else {
    "{\"" + path + "\":" + value + "}"
  }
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
test "review17 N2: trailing zero literals above 38 digits encode like 1" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC 9(31) COMP-3.\n"),
  )
  let one = r17n2_encode_text_or_num(layout, "R.A", "1", false).unwrap()
  let lit38 = "1." + "0".repeat(37)
  let lit39 = "1." + "0".repeat(38)
  for lit in [lit38, lit39] {
    for quoted in [false, true] {
      match r17n2_encode_text_or_num(layout, "R.A", lit, quoted) {
        Ok(b) => assert_eq(b, one)
        Err(e) =>
          fail(
            "literal with \{lit.length()} chars (quoted=\{quoted}) must encode like 1: \{e}",
          )
      }
    }
  }
}

///|
test "review17 N2: scaled COMP-3 accepts both 38 and 39 raw digits the same way" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC 9(20)V9(11) COMP-3.\n"),
  )
  let lit38 = "1." + "0".repeat(37)
  let lit39 = "1." + "0".repeat(38)
  let num38 = r17n2_encode_text_or_num(layout, "R.A", lit38, false)
  let str38 = r17n2_encode_text_or_num(layout, "R.A", lit38, true)
  let num39 = r17n2_encode_text_or_num(layout, "R.A", lit39, false)
  let str39 = r17n2_encode_text_or_num(layout, "R.A", lit39, true)
  match (num38, str38, num39, str39) {
    (Ok(a), Ok(b), Ok(c), Ok(d)) => {
      assert_eq(a, b)
      assert_eq(a, c)
      assert_eq(a, d)
    }
    (Err(e), _, _, _) => fail("38-digit number form refused: \{e}")
    (_, Err(e), _, _) => fail("38-digit string form refused: \{e}")
    (_, _, Err(e), _) => fail("39-digit number form refused: \{e}")
    (_, _, _, Err(e)) => fail("39-digit string form refused: \{e}")
  }
}

///|
test "review17 N2: literals whose aligned coefficient exceeds 38 digits are refused identically" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(31) COMP-3.\n"),
  )
  let lit = "1" + "2".repeat(38) // 39 significant digits, scale 0
  let num = r17n2_encode_text_or_num(layout, "R.A", lit, false)
  let str = r17n2_encode_text_or_num(layout, "R.A", lit, true)
  match (num, str) {
    (Err(a), Err(b)) => {
      assert_eq(a, b)
      assert_true(a.contains("after scale alignment"))
      assert_true(a.contains("38"))
    }
    (Ok(_), _) => fail("39 significant digits must be refused (number form)")
    (_, Ok(_)) => fail("39 significant digits must be refused (string form)")
  }
}
