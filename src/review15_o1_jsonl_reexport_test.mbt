// review15 O1：`render_jsonl` 必须能**从自己上一次的输出**再渲染一次。
//
// 缺陷：`layout_filler_gap_bytes` / `layout_tail_gap_bytes` 只从
// `__record_bytes` 派生字节，而 `parse_jsonl_row` 只还原
// `__filler_hex` / `__tail_hex`（不存在 `__record_bytes`）。于是
//
//     render(decode(x))  ==  {"R.A":"AB","R.B":"CD","__filler_hex":"f1f2f3",…}
//     render(parse(上面的行))  ==  {"R.A":"AB","R.B":"CD"}      ← 旁路键整块消失
//
// 同一份数据两次导出不再逐字节相同（`render_jsonl` 的 docstring 与 API §6
// 都承诺了这件事），而且第二次的输出喂回 `encode` 会被 CB-20-3 直接拒绝。

///|
fn r15o1_filler_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(2).\n  05 FILLER PIC X(3).\n  05 B PIC X(2).\n",
    ),
  )
}

///|
fn r15o1_record() -> Bytes {
  bs([0xC1, 0xC2, 0xF1, 0xF2, 0xF3, 0xC3, 0xC4])
}

///|
test "review15 O1: FILLER hole survives a second export" {
  let layout = r15o1_filler_layout()
  let rec = r15o1_record()
  let r1 = render_jsonl(layout, [decode_record(layout, rec).unwrap()])
  assert_true(r1.contains("\"__filler_hex\":\"f1f2f3\""))
  assert_true(r1.contains("\"__filler_gap\":[[2,5]]"))
  let row2 = parse_jsonl_row(layout, r1.trim_end().to_string()).unwrap()
  let r2 = render_jsonl(layout, [row2])
  assert_eq(r2, r1)
  // 第二次的输出仍然可编码，且字节与原始记录一致
  match encode_record(layout, row2) {
    Ok(b) => assert_eq(b, rec)
    Err(e) => fail("the re-exported row must encode: \{e.to_display()}")
  }
}

///|
test "review15 O1: SYNC slack survives a second export" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(1).\n  05 B PIC S9(4) COMP SYNC.\n"),
  )
  // A@0、slack@1、B@2..4
  let rec = bs([0xC1, 0x00, 0x00, 0x01])
  let r1 = render_jsonl(layout, [decode_record(layout, rec).unwrap()])
  assert_true(r1.contains("\"__filler_hex\":\"00\""))
  assert_true(r1.contains("\"__filler_gap\":[[1,2]]"))
  let row2 = parse_jsonl_row(layout, r1.trim_end().to_string()).unwrap()
  assert_eq(render_jsonl(layout, [row2]), r1)
  match encode_record(layout, row2) {
    Ok(b) => assert_eq(b, rec)
    Err(e) => fail("the re-exported row must encode: \{e.to_display()}")
  }
}

///|
test "review15 O1: tail hole survives a second export" {
  // REDEFINES 视图比主视图长 → 尾部洞；视图内容解不出可打印文本 → null
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(2).\n  05 V REDEFINES A PIC X(4).\n"),
  )
  let rec = bs([0xC1, 0xC2, 0xFF, 0xEE])
  let r1 = render_jsonl(layout, [decode_record(layout, rec).unwrap()])
  assert_true(r1.contains("\"__tail_hex\":\"ffee\""))
  assert_true(r1.contains("\"__tail_gap\":[[2,4]]"))
  let row2 = parse_jsonl_row(layout, r1.trim_end().to_string()).unwrap()
  assert_eq(render_jsonl(layout, [row2]), r1)
}

///|
test "review15 O1: two exports of the same bytes are byte-identical" {
  let layout = r15o1_filler_layout()
  let rec = r15o1_record()
  let once = render_jsonl(layout, [decode_record(layout, rec).unwrap()])
  let twice = render_jsonl(layout, [
    parse_jsonl_row(layout, once.trim_end().to_string()).unwrap(),
  ])
  let thrice = render_jsonl(layout, [
    parse_jsonl_row(layout, twice.trim_end().to_string()).unwrap(),
  ])
  assert_eq(once, twice)
  assert_eq(twice, thrice)
}
