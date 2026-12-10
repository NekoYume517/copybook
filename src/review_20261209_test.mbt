// 2026-12-09 复审回归：一批「静默改字节 / 主工作流自相矛盾」的缺陷。
//
// 这些缺陷的共同形态：`verify`（内存路径）报 byte-identical，但
// `decode --format jsonl | encode`（真实文件路径）要么改了字节 exit 0、
// 要么直接拒收。本文件全部走 **render_jsonl → parse_jsonl_row → encode_record**
// 的真实往返，不碰内存捷径 —— 内存路径恰恰是历史上一再掩盖问题的那条。

///|
/// 走真实 JSONL 文本往返：decode → render_jsonl → parse_jsonl_row → encode。
fn rb_roundtrip(cb : String, data : Array[Int32]) -> Bytes raise ParseError {
  let layout = compile_layout(parse_copybook(cb))
  let rec = Bytes::from_array(data.map(fn(v) { v.to_byte() }))
  let row = decode_record(layout, rec[:]).unwrap()
  let jl = render_jsonl(layout, [row])
  let lines : Array[StringView] = jl.split("\n").collect()
  let parsed = parse_jsonl_row(layout, lines[0].to_string()).unwrap()
  encode_record(layout, parsed).unwrap()
}

///|
fn rb_hex(b : Bytes) -> String {
  let hexchars : Array[Char] = [
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
  ]
  let out : Array[Char] = []
  let mut i = 0
  while i < b.length() {
    let v = b[i].to_int()
    out.push(hexchars[v / 16])
    out.push(hexchars[v % 16])
    i = i + 1
  }
  String::from_array(out)
}

///|
test "复审: 无符号 DISPLAY 的 A 正号半字节逐字节保真（F1 F2 A3）" {
  // 旧实现把无符号整数里非 C 的正号（A/E）折叠成 Int，丢 sign_nibble，
  // encode 默认写 F → 静默改成 F1 F2 F3，exit 0。
  assert_eq(
    rb_hex(rb_roundtrip("01 R.\n  05 A PIC 9(3).\n", [0xF1, 0xF2, 0xA3])),
    "f1f2a3",
  )
}

///|
test "复审: 无符号 DISPLAY 的 E 正号半字节逐字节保真（F1 F2 E3）" {
  assert_eq(
    rb_hex(rb_roundtrip("01 R.\n  05 A PIC 9(3).\n", [0xF1, 0xF2, 0xE3])),
    "f1f2e3",
  )
}

///|
test "复审: 无符号 DISPLAY 的标准 F 区号仍折成 Int（普通形态不变）" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC 9(3).\n"))
  let row = decode_record(layout, b"\xF1\xF2\xF3"[:]).unwrap()
  match row.get("R.A") {
    Some(Int(n)) => assert_eq(n, 123L)
    Some(other) => fail("expected Int, got \{other.to_display()}")
    None => fail("missing R.A")
  }
}

///|
test "复审: 有符号 DISPLAY 的 A 正号经 JSONL 往返（不再被 encode 拒收）" {
  // 旧 JSONL 白名单只放 C/D/F，decode 产出 sign=10(A) → encode exit 1。
  assert_eq(
    rb_hex(rb_roundtrip("01 R.\n  05 A PIC S9(3).\n", [0xF1, 0xF2, 0xA3])),
    "f1f2a3",
  )
}

///|
test "复审: 有符号 COMP-3 的 B 负号经 JSONL 往返" {
  assert_eq(
    rb_hex(rb_roundtrip("01 R.\n  05 N PIC S9(3) COMP-3.\n", [0x12, 0x3B])),
    "123b",
  )
}

///|
test "复审: ODO count=1 的元素不被静默写成 0（真实 JSONL 路径）" {
  // 旧实现 count==1 的 ODO 叶子拿裸路径 R.T.A，而静态索引存的是 R.T.A(1)，
  // encode 查不到 → 按 Null 写 0，记录变成 F1 F0 F0 F0，exit 0。
  assert_eq(
    rb_hex(
      rb_roundtrip(
        "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 1 TO 5 TIMES DEPENDING ON CNT.\n    10 A PIC 9(3).\n  05 TAIL PIC X(1).\n",
        [0xF1, 0xF1, 0xF2, 0xF3, 0xE9],
      ),
    ),
    "f1f1f2f3e9",
  )
}

///|
test "复审: ODO count=2 的既有多元素路径不受影响" {
  assert_eq(
    rb_hex(
      rb_roundtrip(
        "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 1 TO 5 TIMES DEPENDING ON CNT.\n    10 A PIC 9(3).\n  05 TAIL PIC X(1).\n",
        [0xF2, 0xF1, 0xF2, 0xF3, 0xF4, 0xF5, 0xF6, 0xE9],
      ),
    ),
    "f2f1f2f3f4f5f6e9",
  )
}

///|
test "复审: COMP-5 8 字节下界 -2^63 经 JSONL 往返" {
  // parse_decimal_text 旧实现装不下幅值 2^63 → encode 报错；verify 却 OK。
  assert_eq(
    rb_hex(
      rb_roundtrip("01 R.\n  05 A PIC S9(18) COMP-5.\n", [
        0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      ]),
    ),
    "8000000000000000",
  )
}

///|
test "复审: __nibbles 条目里的未知子键必须报错而非静默丢符号" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 N PIC S9(2) COMP-3.\n"),
  )
  match
    parse_jsonl_row(
      layout, "{\"R.N\":12,\"__nibbles\":{\"R.N\":{\"sgin\":15}}}",
    ) {
    Err(e) => assert_true(e.to_display().contains("unknown key"))
    Ok(_) => fail("misspelled subkey must be rejected")
  }
}

///|
test "复审: PIC A/X/9 组合按 alphanumeric 处理（IBM 规则）" {
  // 旧实现把 X9 / A9 / X(3)9(2) 当「混用占位符」在解析期拒收。
  // X9 = 2，A(2)9(2) = 4，X(3)9(2) = 5。
  let l = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X9.\n  05 B PIC A(2)9(2).\n  05 C PIC X(3)9(2).\n",
    ),
  )
  assert_eq(l.byte_length, 11)
}
