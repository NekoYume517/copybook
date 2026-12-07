// 2026-12-04 验收修复（D8）：`COMP-5` / `COMPUTATIONAL-5` 是**独立 Usage**，
// 不再按 `COMP` 处理。IBM「Computational items」：COMP-5 的取值上限是容器
// 满量程（2/4/8 字节），不是 PIC 声明的十进制位数。
//
//   `PIC S9(4) COMP-5` 是 2 字节有符号 → -32768..32767 全合法；
//   `PIC 9(4)  COMP-5` 是 2 字节无符号 → 0..65535 全合法。
//
// 旧实现把 COMP-5 合并进 Comp，decode/encode 两侧都按「PIC 位数」拒收
// 32767 / 65535 —— 这是**合法主机数据**被判成数据错。本文件原来锁的就是那条
// 限制，本轮同步改成锁正确行为。
//
// 已知边界（2026-12-07 复审）：`Decimal.coefficient` 是 Int64，所以
// `PIC 9(18) COMP-5` 的 8 字节无符号容器上半段（> 2^63-1）装不下。实现按
// 「显式拒绝」处理（错误消息点名 Int64 magnitude），不回绕成负数；2/4 字节
// 满量程与 8 字节 ≤ Int64 都完整支持。

///|
fn comp5_layout(pic : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook("01 R.\n  05 A PIC \{pic}.\n"))
}

///|
fn comp5_decode(layout : RecordLayout, bytes : Array[Int32]) -> String {
  let bs : Array[Byte] = []
  for v in bytes {
    bs.push(v.to_byte())
  }
  match decode_record(layout, Bytes::from_array(bs)) {
    Ok(m) =>
      match m.get("R.A") {
        Some(v) => "OK \{v.to_display()}"
        None => "OK (no key)"
      }
    Err(e) => "ERR " + e.to_display()
  }
}

///|
test "COMP-5: values inside the PIC digit capacity behave exactly like COMP" {
  let signed = comp5_layout("S9(4) COMP-5")
  assert_eq(comp5_decode(signed, [0x27, 0x0F]), "OK 9999")
  assert_eq(comp5_decode(signed, [0xD8, 0xF1]), "OK -9999")
  let unsigned = comp5_layout("9(4) COMP-5")
  assert_eq(comp5_decode(unsigned, [0x27, 0x0F]), "OK 9999")
}

///|
test "COMP-5: full native container range is accepted (IBM, 2026-12-04)" {
  // IBM 上这四个值都合法（COMP-5 用容器满量程）；修复后必须解出。
  let signed = comp5_layout("S9(4) COMP-5")
  assert_eq(comp5_decode(signed, [0x7F, 0xFF]), "OK 32767")
  assert_eq(comp5_decode(signed, [0x80, 0x00]), "OK -32768")
  let unsigned = comp5_layout("9(4) COMP-5")
  assert_eq(comp5_decode(unsigned, [0xFF, 0xFF]), "OK 65535")
  // 逐字节往返：decode → encode 不能把 -32768 / 65535 改写成别的字节。
  let rec : Bytes = b"\x80\x00"
  let row = decode_record(signed, rec).unwrap()
  assert_eq(encode_record(signed, row).unwrap(), rec)
  let urec : Bytes = b"\xFF\xFF"
  let urow = decode_record(unsigned, urec).unwrap()
  assert_eq(encode_record(unsigned, urow).unwrap(), urec)
}

///|
test "COMP-5: 8-byte unsigned values above Int64 magnitude are rejected explicitly" {
  // COMP-5 的容器满量程对 8 字节无符号是 0..2^64-1；`Decimal.coefficient`
  // 是 Int64，上半段装不下。必须显式拒绝，不能回绕成负数。
  let layout = comp5_layout("9(18) COMP-5")
  let msg = comp5_decode(layout, [
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
  ])
  assert_true(msg.contains("exceeds supported Int64 magnitude"))
  // 仍在 Int64 范围内的 8 字节值必须可解并逐字节往返。
  let max = [0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
  assert_eq(comp5_decode(layout, max), "OK 9223372036854775807")
  let rec : Bytes = b"\x7F\xFF\xFF\xFF\xFF\xFF\xFF\xFF"
  let row = decode_record(layout, rec).unwrap()
  assert_eq(encode_record(layout, row).unwrap(), rec)
}
