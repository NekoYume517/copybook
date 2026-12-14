// 第五轮评审：手建 `occurs > 1` 布局的 JSONL 往返补齐。
//
// 0.1.19 让 `parse_jsonl_row` 接受了 `R.A(1..n)` 逐元素键（J1），但导出侧
// 与旁路键没跟上：
//   · `render_jsonl` 只查 `field.path`（`R.A`）→ 写出 `{"R.A":null}`，
//     再喂回 encode 写出一堆空格（`C1 C2 C3` → `40 40 40`）；旁路 nibble
//     也同样只按 `field.path` 挂；
//   · `{"__nibbles":{"R.A(1)":{…}}}` 报 `does not match any field`。
// 现在 `render_jsonl` 按 `PATH(i)` 逐元素写出、旁路键的查找与对账也按展开
// 后的元素键走。

///|
fn r17_occurs_layout() -> RecordLayout raise ParseError {
  let base = compile_layout(parse_copybook("01 R.\n  05 A PIC S9(3).\n"))
  let f = base.fields[0]
  let f3 : FieldLayout = { ..f, occurs: 3, total_length: f.byte_length * 3, }
  {
    ..base,
    byte_length: f.byte_length * 3,
    fields: [f3],
    all_fields: [f3],
    index: base.index,
  }
}

///|
test "review17: 手建 occurs>1 的 JSONL 往返逐字节恒等（含 __nibbles）" {
  let lay = r17_occurs_layout()
  let rec : Bytes = b"\xF0\xF0\xD0\xF1\xF2\xC3\xF4\xF5\xC6"
  let row = decode_record(lay, rec).unwrap()
  let out = render_jsonl(lay, [row])
  assert_true(out.contains("\"R.A(1)\""))
  assert_true(out.contains("\"R.A(2)\""))
  assert_true(out.contains("\"R.A(3)\""))
  assert_true(out.contains("__nibbles"))
  // 逐元素旁路键
  assert_true(out.contains("\"R.A(1)\""))
  let row2 = parse_jsonl_row(lay, out.trim_end().to_string()).unwrap()
  match encode_record(lay, row2) {
    Ok(b) => assert_eq(b, rec)
    Err(e) => fail("re-exported occurs row must encode: \{e.to_display()}")
  }
}

///|
test "review17: 手写逐元素 __nibbles 被接受（不再报 does not match any field）" {
  let lay = r17_occurs_layout()
  let hand = "{\"R.A(1)\":-1,\"R.A(2)\":2,\"R.A(3)\":3,\"__nibbles\":{\"R.A(1)\":{\"sign\":13}}}"
  let row = parse_jsonl_row(lay, hand).unwrap()
  match encode_record(lay, row) {
    Ok(b) => {
      // 第一项带 D 负号、其余默认 C；至少最后一字节是 D0
      assert_eq(b.length(), 9)
      assert_eq(b[2].to_int(), 0xD1)
    }
    Err(e) => fail("hand-written element nibble must encode: \{e.to_display()}")
  }
}
