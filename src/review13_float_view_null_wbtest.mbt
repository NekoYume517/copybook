// 第十二轮评审 E2：`__float_hex` 把 **null / 缺键 / 空串的重定义视图**
// 物化成 FloatRaw，静默覆盖主视图刚写出的字节（exit 0）。
//
// 形状：`05 M PIC X(8).` 与 `05 V REDEFINES M. 10 F PIC S9(9) COMP-2.` 共享
// 同一段 8 字节。decode 因 F 的尾数低 3 位非零写出 `__float_hex`。用户把 M
// 编辑成 "ZZZZZZZZ"、把视图 F 置 null（或删键/空串）后再 encode：旧实现
// 在 `value_text is None` 分支无条件 `out[field.path] = FloatRaw(...)`，
// 于是旧字节 C1..41 覆盖 M 的 E9×8，M 的编辑与视图的 null 一起被丢弃。
//
// 与 `__nibbles` 的 null 守卫（jsonl.mbt 的 `if !field.is_redefining`）同一规则：
// 视图没有值 = 这一段不写，字节由主视图决定。

///|
fn r13_e2_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n  05 M PIC X(8).\n  05 V REDEFINES M.\n    10 F PIC S9(9) COMP-2.\n",
    ),
  )
}

///|
fn r13_e2_hex(b : Bytes) -> String {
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
test "review13 E2: 视图 null/缺键/空串时 __float_hex 不得覆盖主视图" {
  let layout = r13_e2_layout()
  let record : Bytes = b"\xC1\xC2\xC3\xC4\xC5\xC6\xC7\x41"
  // 先确认 decode 确实为这个视图产出 FloatRaw 旁路。
  let decoded = decode_record(layout, record).unwrap()
  let rendered = render_jsonl(layout, [decoded]).trim_end().to_owned()
  assert_true(rendered.contains("__float_hex"))
  let zzzz : Array[Byte] = [
    b'\xE9', b'\xE9', b'\xE9', b'\xE9', b'\xE9', b'\xE9', b'\xE9', b'\xE9',
  ]
  let cases : Array[String] = [
    "{\"R.M\":\"ZZZZZZZZ\",\"R.V.F\":null,\"__float_hex\":{\"R.V.F\":\"c1c2c3c4c5c6c741\"}}",
    "{\"R.M\":\"ZZZZZZZZ\",\"__float_hex\":{\"R.V.F\":\"c1c2c3c4c5c6c741\"}}", "{\"R.M\":\"ZZZZZZZZ\",\"R.V.F\":\"\",\"__float_hex\":{\"R.V.F\":\"c1c2c3c4c5c6c741\"}}",
  ]
  for line in cases {
    let row = parse_jsonl_row(layout, line).unwrap()
    let out = match encode_record(layout, row) {
      Ok(b) => b
      Err(e) =>
        fail(
          "view null/absent/empty must leave the main view in charge: \{e.to_display()}",
        )
    }
    assert_eq(r13_e2_hex(out), r13_e2_hex(Bytes::from_array(zzzz)))
  }
}
