// CB-16 回归：REDEFINES 视图独占的**中部**区间必须保真，且空洞判定必须
// **值感知** —— 视图解出非 Null 时它确实写了那段字节，不能被原始字节回填覆盖。
//
// 第一部分（缺陷本身，修复前红）：
// 视图比主视图长、超出部分落在记录中部时，filler_gaps 把视图字段算作
// "已覆盖" -> 不发任何旁路键 -> encode_field 对 Null 视图直接 return 不写
// -> 该段字节保持 Writer 初始的 0x40。decode/encode 双双 exit 0，verify 却报
// byte mismatch。复现（min2.cpy，11 字节）：
//   A X(4) | B S9(4) COMP-3 | V REDEFINES B (V1 X(2), V2 9(2)) | C X(3)
//   数据 C1C2C3C4 01234C EE E7E8E9，offset 7 只被 V2 覆盖且解不出
//   -> 回写 C1C2C3C4 01234C 40 E7E8E9
//
// 第二部分（防止修复"判宽"引入反向缺陷）：
// 若只是把视图从覆盖集合剔除，视图解出非 Null 时它写好的字节会被回填
// 覆盖 —— decode -> 编辑视图 -> encode 的编辑被静默丢弃。

///|
fn viewgap_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01  R.\n    05  A   PIC X(4).\n    05  B   PIC S9(4) COMP-3.\n    05  V   REDEFINES B.\n        10  V1  PIC X(2).\n        10  V2  PIC 9(2).\n    05  C   PIC X(3).\n",
    ),
  )
}

///|
test "D3: a longer view does not push the following field (record 10, C@7)" {
  let layout = viewgap_layout()
  // A X(4)@0；B S9(4) COMP-3@4 宽 3；V REDEFINES B 宽 4 但不推进游标；
  // C 从 B 末端 @7 开始；记录 = max(7+3, 4+4) = 10。
  assert_eq(layout.byte_length, 10)
  inspect(layout.find("R.B").unwrap().offset, content="4")
  inspect(layout.find("R.V").unwrap().offset, content="4")
  inspect(layout.find("R.C").unwrap().offset, content="7")
  let record = bs([0xC1, 0xC2, 0xC3, 0xC4, 0x01, 0x23, 0x4C, 0xC7, 0xC8, 0xC9])
  let row = decode_record(layout, record).unwrap()
  match row.get("R.B") {
    Some(Decimal(d)) => inspect(d.to_string(), content="1234")
    _ => fail("R.B must decode")
  }
  assert_true(row.get("R.V.V2") is Some(Null))
  match row.get("R.C") {
    Some(Text(s)) => assert_eq(s, "GHI")
    _ => fail("R.C must decode")
  }
  // 两条路径都必须逐字节还原
  assert_eq(
    encode_record(
      layout,
      parse_jsonl_row(layout, render_jsonl(layout, [row])).unwrap(),
    ).unwrap(),
    record,
  )
  match roundtrip_check(layout, record) {
    Ok(None) => ()
    Ok(Some(off)) => fail("roundtrip diff at \{off}")
    Err(_) => fail("roundtrip must not error")
  }
}

///|
test "D3: a view-only span is covered by the following field (record 3)" {
  // M 9(2)@0 宽 2；V REDEFINES M X(3)@0 宽 3；Z 从 M 末端 @2 开始，记录 3。
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 M PIC 9(2).\n  05 V REDEFINES M PIC X(3).\n  05 Z PIC X(1).\n",
    ),
  )
  assert_eq(layout.byte_length, 3)
  inspect(layout.find("R.Z").unwrap().offset, content="2")
  let record = bs([0xF1, 0xF2, 0xC1])
  let row = decode_record(layout, record).unwrap()
  match row.get("R.V") {
    Some(Text(s)) => assert_eq(s, "12A")
    _ => fail("R.V must decode")
  }
  match row.get("R.Z") {
    Some(Text(s)) => assert_eq(s, "A")
    _ => fail("R.Z must decode")
  }
  let text = render_jsonl(layout, [row])
  assert_eq(
    encode_record(layout, parse_jsonl_row(layout, text).unwrap()).unwrap(),
    record,
  )
}

///|
test "editing a Null view over a hole must win over the bypass bytes (CB-16)" {
  // 视图解不出（FF FE 不可打印）-> 尾部空洞由 __tail_hex 携带
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 M PIC X(2).\n  05 V REDEFINES M PIC X(4).\n"),
  )
  inspect(layout.byte_length, content="4")
  let record = bs([0xC3, 0xC4, 0xFF, 0xFE])
  let text = render_jsonl(layout, [decode_record(layout, record).unwrap()])
  assert_true(text.contains("\"__tail_hex\":\"fffe\""))
  // 原样往返逐字节一致
  assert_eq(
    encode_record(layout, parse_jsonl_row(layout, text).unwrap()).unwrap(),
    record,
  )
  // 把视图编辑成可打印的 WXYZ：0..4 全部由视图写入 -> 空洞消失，
  // 回填不得把 FF FE 写回来覆盖编辑结果
  let enc = encode_record(
    layout,
    parse_jsonl_row(layout, "{\"R.M\":\"CD\",\"R.V\":\"WXYZ\"}").unwrap(),
  ).unwrap()
  assert_eq(enc, bs([0xE6, 0xE7, 0xE8, 0xE9]))
}

///|
test "D3: overlapping view and following field encode in storage order (record 4)" {
  // M X(2)@0；V REDEFINES M X(4)@0 宽 4；Z 从 M 末端 @2 开始，记录 4。
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 M PIC X(2).\n  05 V REDEFINES M PIC X(3).\n  05 Z PIC X(2).\n",
    ),
  )
  assert_eq(layout.byte_length, 4)
  let record = bs([0xC3, 0xC4, 0xC5, 0xC6])
  let text = render_jsonl(layout, [decode_record(layout, record).unwrap()])
  assert_eq(
    encode_record(layout, parse_jsonl_row(layout, text).unwrap()).unwrap(),
    record,
  )
  // 编辑视图：V@0 宽3、Z@2 宽2；按存储顺序后写的 Z 覆盖视图的尾部。
  let enc = encode_record(
    layout,
    parse_jsonl_row(layout, "{\"R.M\":\"CD\",\"R.V\":\"XYZ\",\"R.Z\":\"HI\"}").unwrap(),
  ).unwrap()
  assert_eq(enc, bs([0xE7, 0xE8, 0xC8, 0xC9]))
}
