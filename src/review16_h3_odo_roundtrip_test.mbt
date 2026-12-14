// 第十六轮评审（hfp 域）H3：
//
// **`roundtrip_check` 对 ODO 记录返回 `Ok(Some(9))` —— 一个越界偏移。**
//
// ## 缺陷形态（修复前实测）
//
//    01 R.
//       05 CNT PIC 9(1).
//       05 T OCCURS 1 TO 4 TIMES DEPENDING ON CNT.
//          10 X PIC X(1).
//       05 Z PIC 9(4).
//
// 静态布局按上界展开 → `byte_length` = 1 + 4 + 4 = 9；记录里 `CNT=1` 时
// **实际布局只有 6 字节**（1 + 1 + 4）。给一条 9 字节记录（尾 3 字节在
// 实际布局之外，C13 语义下「布局之外不参与往返比较」），`roundtrip_check`
// 返回 `Ok(Some(9))`：
//
//   - `Some` 的契约是「**第一个不同字节的偏移**」，而这条记录只有 0..8，
//     偏移 9 根本不存在 —— 调用方按这个下标去定位坏字节会再越界一次；
//   - 真实原因不是「字节不同」，而是 `reencoded.length()`（6，encode 写的是
//     **实际**布局长度）与 `check`（9，静态 `layout.byte_length`）不等。
//
// CLI 侧（`main.mbt`）第十五轮 C2 已经改成按 `record_length_for_data` 的实际
// 长度夹取，所以命令行看不出问题，只有库层调用方踩。库里现在同源跟随：
// cover 用 `RecordLayout::record_length_for_data`（= `layout_with_odo_counts_from_bytes`
// 的实际布局长度），与 encode 写出的字节数、与 C13 的「布局之外不比较」
// 三者口径一致。

///|
fn h3_odo_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 1 TO 4 TIMES DEPENDING ON CNT.\n    10 X PIC X(1).\n  05 Z PIC 9(4).\n",
    ),
  )
}

///|
fn h3_concat(a : Bytes, b : Bytes) -> Bytes {
  let out : Array[Byte] = []
  for i = 0; i < a.length(); i = i + 1 {
    out.push(a[i])
  }
  for i = 0; i < b.length(); i = i + 1 {
    out.push(b[i])
  }
  Bytes::from_array(out)
}

///|
test "review16 H3: roundtrip_check covers the actual ODO layout, not the static upper bound" {
  let layout = h3_odo_layout()
  // 静态布局按上界展开：1 + 4 + 4。
  assert_eq(layout.byte_length, 9)
  let row : Map[String, CellValue] = Map([])
  row["R.CNT"] = Int(1L)
  row["R.T(1).X"] = Text("A")
  row["R.Z"] = Int(1234L)
  let six = encode_record(layout, row).unwrap()
  // 实际布局 = 6 字节；`layout` 自己也算得出来（同一份 ODO 重编译逻辑）。
  assert_eq(six.length(), 6)
  // 9 字节记录：前 6 字节是实际记录，尾 3 字节落在实际布局之外。
  let record = h3_concat(six, b"\x40\x40\x40")
  assert_eq(record.length(), 9)
  // roundtrip_check 必须完全一致：布局之外的字节不参与比较（C13），
  // 而 cover 必须用**实际**长度，否则会报出偏移 9。
  assert_eq(roundtrip_check(layout, record).unwrap(), None)
}

///|
test "review16 H3: when the object value is at the declared maximum the cover equals the static bound" {
  // 上界形态（`CNT=4`）：实际布局 = 1 + 4 + 4 = 9 = 静态 `byte_length`，
  // 修复前后都不该有差别 —— 这条保证 cover 的改动没有把上界形态搞坏。
  let layout = h3_odo_layout()
  let row : Map[String, CellValue] = Map([])
  row["R.CNT"] = Int(4L)
  for k = 1; k <= 4; k = k + 1 {
    row["R.T(\{k}).X"] = Text("A")
  }
  row["R.Z"] = Int(1234L)
  let nine = encode_record(layout, row).unwrap()
  assert_eq(nine.length(), 9)
  assert_eq(layout.record_length_for_data(nine).unwrap(), 9)
  assert_eq(roundtrip_check(layout, nine).unwrap(), None)
}

///|
test "review16 H3: a record shorter than the actual layout is still rejected, not mis-offset" {
  // 5 字节 < 实际 6 字节：decode 就该拒（RecordTooShort），而不是让
  // roundtrip 用一个越界偏移去描述它。
  let layout = h3_odo_layout()
  match roundtrip_check(layout, b"\xF1\x40\xF1\xF2\xF3") {
    Ok(v) =>
      fail("a 5-byte record cannot cover a 6-byte actual layout: " + "\{v}")
    Err(_) => ()
  }
}

///|
test "review16 H3: non-ODO layout keeps the old behaviour" {
  // 对照：没有 ODO 的布局，cover 仍是 `byte_length`，尾部多余字节不参与。
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(2).\n  05 B PIC 9(2).\n"),
  )
  assert_eq(layout.byte_length, 4)
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Text("AB")
  row["R.B"] = Int(12L)
  let four = encode_record(layout, row).unwrap()
  assert_eq(four.length(), 4)
  assert_eq(roundtrip_check(layout, four).unwrap(), None)
  let longer = h3_concat(four, b"\x40\x40")
  assert_eq(roundtrip_check(layout, longer).unwrap(), None)
}
