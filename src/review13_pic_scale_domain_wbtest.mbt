// 第十二轮评审 E5：`|scale| <= 18` 的守卫按「所有类别」一刀切，拒绝 parser
// 可达的 31 位 COMP-3（scale 19..30）与 numeric-edited，并把 parser 读出的
// 东西误称为「hand-built PicClause」。
//
// 复现：`05 A PIC S9(10)V9(21) COMP-3.`（31 位、scale 21）layout exit 0 并给
// WARNING，decode exit 1：`PIC scale 21 is outside the supported range [-18, 18]
// … a hand-built PicClause …`。`PIC Z(1)V9(19)`（20 数字位）同型 —— 但编辑型
// 走纯文本路径，scale 根本不参与 Decimal。
//
// 锁的是：数值类的 scale 上界按类别/存储位数推导（COMP-3 到 31 位），
// 编辑型完全跳过该守卫；手建 PicClause 的病态 scale 仍要拒，且错误文案
// 不得再把 parser 的合法声明诬称为手建。

///|
test "review13 E5: S9(10)V9(21) COMP-3（31 位、scale 21）必须能往返" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(10)V9(21) COMP-3.\n  05 B PIC X(1).\n"),
  )
  // 31 位 packed = 16 字节；15 个 0x00 + 0x0C = 31 个 0 数字、正号 C。
  let record : Bytes = b"\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x0C\xC1"
  let row = match decode_record(layout, record) {
    Ok(r) => r
    Err(e) =>
      fail("31-digit COMP-3 with scale 21 must decode: \{e.to_display()}")
  }
  let direct = match encode_record(layout, row) {
    Ok(b) => b
    Err(e) =>
      fail("a parser-reachable 31-digit COMP-3 must encode: \{e.to_display()}")
  }
  assert_eq(direct.to_array(), record.to_array())
  // JSONL 路径同样要过（decode 的 __nibbles 承载符号半字节）。
  let jsonl = render_jsonl(layout, [row]).trim_end().to_owned()
  let back = parse_jsonl_row(layout, jsonl).unwrap()
  let via_json = match encode_record(layout, back) {
    Ok(b) => b
    Err(e) =>
      fail("JSONL roundtrip of the same COMP-3 must work: \{e.to_display()}")
  }
  assert_eq(via_json.to_array(), record.to_array())
}

///|
test "review13 E5: numeric-edited 的 scale 不参与 Decimal，必须跳过守卫" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC Z(1)V9(19).\n  05 B PIC X(1).\n"),
  )
  // Z(1)V9(19) = 20 个数字位：'1' + 19 个 '2'，再加 B 的 'A'。
  let record_bytes : Array[Byte] = [b'\xF1']
  for _ in 0..<19 {
    record_bytes.push(b'\xF2')
  }
  record_bytes.push(b'\xC1')
  let record : Bytes = Bytes::from_array(record_bytes)
  let row = match decode_record(layout, record) {
    Ok(r) => r
    Err(e) =>
      fail("numeric-edited PIC Z(1)V9(19) must decode: \{e.to_display()}")
  }
  let out = match encode_record(layout, row) {
    Ok(b) => b
    Err(e) =>
      fail(
        "numeric-edited PIC Z(1)V9(19) is text-only and must decode: \{e.to_display()}",
      )
  }
  assert_eq(out.to_array(), record.to_array())
  // 同一个块里锁反向：手建 PicClause 的病态 scale 仍然要拒，文案不再诬称手建。
  let base = compile_layout(parse_copybook("01 R.\n  05 A PIC 9(3).\n"))
  let f = base.fields[0]
  let bad : RecordLayout = {
    ..base,
    fields: [{ ..f, pic: { ..f.pic, scale: 2000000000, storage_digits: 3, }, }],
  }
  match decode_record(bad, b"\xF1\xF2\xF3") {
    Ok(_) => fail("a hand-built scale of 2e9 must still be rejected")
    Err(e) => {
      let msg = e.to_display()
      assert_true(msg.contains("scale"))
      assert_true(!msg.contains("hand-built PicClause"))
    }
  }
}
