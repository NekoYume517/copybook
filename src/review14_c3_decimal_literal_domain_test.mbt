// 第十四轮评审 C3（codec 面）：「>38 位字面量拒绝」的**域包含了字符字段**。
//
// ## 缺陷形态（修复前，主仓复验）
//
//    01  R.
//        05  T  PIC X(45).
//
//    {"R.T":<41 位数字>}    → exit 1
//        decimal coefficient would need 41 digits, at most 38 are supported:
//        the literal has more significant digits than a Decimal can carry, so it
//        is refused instead of being rounded through Double
//    {"R.T":"<同一串>"}      → exit 0，41 位原样写入
//
// 同一条 41 位数字，加不加引号两个结论。
//
// ## 为什么这是矛盾的
//
// 字符字段的编码路径是 `as_text` + `encode_text`，**从不涉及 Decimal**。
// 「Decimal 装不下」这个理由对 X(45) 是假的；38 位是 Decimal 系数的表示上限
// （`max_decimal_coefficient_digits`），与字符字段的 45 字节容量无关。
// 两条入口（数字字面量 / 字符串）对同一份值结论相反，是「同一类输入两个
// 结论」的典型形态。
//
// ## 修法
//
// 把守卫的域收窄到**走定点十进制编码的字段**（`Numeric` 类与编辑型）；
// 字符类（X / A / N）直接按 repr 原文写入。
// 定点字段 41/40/39 位仍拒、38 位仍通过（E3 的既有结论不变）。

///|
/// 三个字符类字段：ALPHANUMERIC / ALPHABETIC / NATIONAL。
///
///   R.T 0..45   PIC X(45)
///   R.A 45..90  PIC A(45)
///   R.N 90..180 PIC N(45)   （UTF-16BE，每码元 2 字节）
fn r14c3_char_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n  05 T PIC X(45).\n  05 A PIC A(45).\n  05 N PIC N(45).\n",
    ),
  )
}

///|
/// 定点数值字段（PIC 位数上限 31，`S9(31) COMP-3` 即 16 字节）。
fn r14c3_fixed_layout() -> RecordLayout raise ParseError {
  compile_layout(parse_copybook("01 R.\n  05 D PIC S9(31) COMP-3.\n"))
}

///|
/// 41 位有效数字的十进制字面量。
fn r14c3_41digits() -> String {
  "12345678901234567890123456789012345678901"
}

///|
/// n 位有效数字的十进制字面量（首位 1，其余 2）。
fn r14c3_digits(n : Int32) -> String {
  let mut s = "1"
  for i = 1; i < n; i = i + 1 {
    s = s + "2"
  }
  s
}

///|
fn r14c3_encode_char(line : String) -> Result[Bytes, String] raise ParseError {
  let layout = r14c3_char_layout()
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
fn r14c3_hex(b : Bytes) -> String {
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
test "review14 C3: 字符字段的 41 位数字字面量通过，且原样落盘" {
  let lit = r14c3_41digits()
  for (path, off) in [("R.T", 0), ("R.A", 45)] {
    let line = "{\"" + path + "\":" + lit + "}"
    match r14c3_encode_char(line) {
      Err(e) =>
        fail(
          "\{path} is a character field: a 41-digit literal must pass through, got \{e}",
        )
      Ok(b) => {
        // EBCDIC 数字 0xF0..0xF9：首字节是 '1' → 0xF1，第 41 字节是 '1' → 0xF1。
        assert_eq(b[off].to_int(), 0xF1)
        assert_eq(b[off + 1].to_int(), 0xF2)
        assert_eq(b[off + 40].to_int(), 0xF1)
        // 41 位之后的 4 字节是空格（0x40）
        assert_eq(b[off + 41].to_int(), 0x40)
      }
    }
  }
}

///|
test "review14 C3: 加引号的同一串与不加引号结论相同（逐字节）" {
  let lit = r14c3_41digits()
  let num = r14c3_encode_char("{\"R.T\":" + lit + "}")
  let text = r14c3_encode_char("{\"R.T\":\"" + lit + "\"}")
  match (num, text) {
    (Ok(a), Ok(b)) => {
      assert_eq(a.length(), 180)
      assert_eq(r14c3_hex(a), r14c3_hex(b))
    }
    (Err(e), _) => fail("unquoted 41-digit literal on X(45) must encode: \{e}")
    (_, Err(e)) => fail("quoted 41-digit literal on X(45) must encode: \{e}")
  }
}

///|
test "review14 C3: NATIONAL 字段的 41 位数字字面量也通过" {
  let line = "{\"R.N\":" + r14c3_41digits() + "}"
  match r14c3_encode_char(line) {
    Err(e) => fail("NATIONAL is a character field too: \{e}")
    Ok(b) => {
      // UTF-16BE '1' = 00 31，从 R.N 的偏移 90 开始。
      assert_eq(b[90].to_int(), 0x00)
      assert_eq(b[91].to_int(), 0x31)
      // 第 41 个码元的 '1' 在 90 + 40*2
      assert_eq(b[170].to_int(), 0x00)
      assert_eq(b[171].to_int(), 0x31)
    }
  }
}

///|
test "review14 C3: 定点数值字段上 39/40/41 位仍然拒收（E3 结论不变）" {
  let layout = r14c3_fixed_layout()
  for n in [39, 40, 41] {
    let line = "{\"R.D\":" + r14c3_digits(n) + "}"
    match parse_jsonl_row(layout, line) {
      Err(e) => assert_true(e.to_display().contains("38"))
      Ok(row) =>
        match encode_record(layout, row) {
          Ok(_) =>
            fail(
              "\{n}-digit literal on a fixed-point field must be refused, not rounded",
            )
          Err(e) => assert_true(e.to_display().contains("38"))
        }
    }
  }
}

///|
test "review14 C3: 定点数值字段上 38 位仍然通过（守卫边界不变）" {
  // 38 位是 `Decimal` 系数的表示上限，E3 的边界就在这里 —— 它属于
  // 定点字段的守卫域，必须继续解析成功（`review13_decimal_literal_digits_wbtest`
  // 锁定同一件事）。
  let layout = r14c3_fixed_layout()
  let lit = "1" + "2".repeat(37)
  match parse_jsonl_row(layout, "{\"R.D\":" + lit + "}") {
    Ok(_) => ()
    Err(e) =>
      fail(
        "a 38-digit literal must stay parseable on a fixed-point field: \{e.to_display()}",
      )
  }
  // 真正能装进 PIC S9(31) 的 31 位值照常编码。
  match parse_jsonl_row(layout, "{\"R.D\":" + r14c3_digits(31) + "}") {
    Err(e) => fail("31-digit literal must parse: \{e.to_display()}")
    Ok(row) =>
      match encode_record(layout, row) {
        Err(e) => fail("31-digit literal must encode: \{e.to_display()}")
        Ok(b) => assert_eq(b[15].to_int(), 0x2C)
      }
  }
}
