// 第十二轮评审 E3：>38 位有效数字的 JSON 十进制字面量，在
// `parse_decimal_text` 因超域返回 None 后回落到 `format_json_number(Double)`，
// 静默舍入后落盘（exit 0）。
//
// 复现：`05 A PIC S9(13)V9(18) COMP-3.`（31 位、scale 18）喂
// `1.234567890123456789012345678901234567890`（40 位）——落盘 `…1234567890123456700C`，
// decode 回 `1.234567890123456700`：尾部 678901 静默变成 670000。
// FIDELITY 明写定点数值两条路径都不经过 Double。
//
// 锁的是：超域十进制字面量必须显式报错，且错误里给出需要的位数与 38 上限；
// 38 位的边界值仍然可用。

///|
fn r13_e3_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(13)V9(18) COMP-3.\n  05 B PIC X(2).\n"),
  )
}

///|
test "review13 E3: 40 位十进制字面量必须报错，不得经 Double 舍入" {
  let layout = r13_e3_layout()
  let literals : Array[String] = [
    "1.234567890123456789012345678901234567890", "-3.14159265358979323846264338327950288419",
  ]
  for lit in literals {
    let line = "{\"R.A\":\{lit},\"R.B\":\"OK\"}"
    match parse_jsonl_row(layout, line) {
      Err(InvalidJson(detail)) => {
        assert_true(detail.contains("38"))
        assert_true(detail.contains("digits"))
      }
      Ok(row) =>
        match encode_record(layout, row) {
          Ok(b) =>
            fail(
              "literal \{lit} was silently rounded into \{b.length()} bytes; it must be refused with the 38-digit limit",
            )
          Err(e) => assert_true(e.to_display().contains("38"))
        }
      Err(e) => fail("expected InvalidJson, got: \{e.to_display()}")
    }
  }
  // 边界不误伤：1 + 37 位小数 = 38 位有效数字仍然可解析。
  let wide = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(31) COMP-3.\n"),
  )
  let lit = "1.2345678901234567890123456789012345678"
  match parse_jsonl_row(wide, "{\"R.A\":\{lit}}") {
    Ok(_) => ()
    Err(e) =>
      fail("38 significant digits must stay parseable: \{e.to_display()}")
  }
}
