// 第十四轮评审 C4（codec 面）：`__float_hex` 把**非法标量单元格**当成
// 「这一行没有值」，静默丢掉该值。
//
// ## 缺陷形态（修复前，主仓复验）
//
//    01  R.
//        05  F  PIC S9(9) COMP-2.
//
//    {"R.F":true}                                  → exit 1
//        expected a numeric value, got a non-numeric cell   （正确）
//    {"R.F":true,"__float_hex":{"R.F":"4180000000000001"}} → exit 0，写旁路字节，
//                                                            true 无声消失
//
// 对照：`__nibbles` 分支对同样的 true 保持不动、交给 encode 报错
// （`Some(Text(..))` / `Some(Null) | None` / `_ => ()` 三档），两条旁路键的
// 口径不一致。
//
// ## 根因
//
// `value_text` 的 `_ => None` 把「不是文本/数字/null」的单元格（Bool、
// 以及理论上可能出现的其它变体）归进「这一行没有值」，于是走
// 「没有值 = 没有竞争的编辑」分支，把旁路字节当字节真值写回 —— 而那个
// `true` 本该让 encode 报 InvalidNumeric。
//
// ## 修法
//
// 区分 **None/Null（真的没值）** 与 **其它非文本单元格（保留原单元格，
// 交给 encode 报错，不物化旁路）**。
// `__float_hex` 配 null / 缺键仍按「没值」物化（`jsonl_float_hex_*` 保持绿）。

///|
fn r14c4_layout() -> RecordLayout raise ParseError {
  compile_layout(parse_copybook("01 R.\n  05 F PIC S9(9) COMP-2.\n"))
}

///|
fn r14c4_encode(line : String) -> Result[Bytes, String] raise ParseError {
  let layout = r14c4_layout()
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
test "review14 C4: bool 单元格 + __float_hex 必须报错，不得物化旁路" {
  // 修复前：exit 0，写 41 80 00 00 00 00 00 01，`true` 无声消失。
  for b in ["true", "false"] {
    let line = "{\"R.F\":" +
      b +
      ",\"__float_hex\":{\"R.F\":\"4180000000000001\"}}"
    match r14c4_encode(line) {
      Ok(bytes) =>
        fail(
          "a \{b} cell must not be papered over by __float_hex; wrote \{bytes.length()} byte(s)",
        )
      Err(e) =>
        // 报错必须与「没有旁路键」的那一条同源（同一个 encode 判定）。
        assert_true(e.contains("non-numeric cell"))
    }
  }
}

///|
test "review14 C4: bool 单元格单独出现时仍报错（既有结论不变）" {
  match r14c4_encode("{\"R.F\":true}") {
    Ok(_) => fail("a bool cell must be refused")
    Err(e) => assert_true(e.contains("non-numeric cell"))
  }
}

///|
test "review14 C4: 数组 / 对象单元格 + __float_hex 同样报错" {
  // 这两类在字段层就被拒（"expected a string/number/null"），旁路键不能
  // 把它们变回可编码。
  for bad in ["[1,2]", "{\"x\":1}"] {
    let line = "{\"R.F\":" +
      bad +
      ",\"__float_hex\":{\"R.F\":\"4180000000000001\"}}"
    match r14c4_encode(line) {
      Ok(_) => fail("a \{bad} cell must be refused")
      Err(_) => ()
    }
  }
}

///|
test "review14 C4: null / 缺键配 __float_hex 仍按「没值」物化（不许回退）" {
  // 「真的没值」与「非法单元格」必须分开：这两行是 decode 之外的合法
  // 手写形态（jsonl_float_hex_absent_value_test 锁着），不能因为 C4 一起拒掉。
  for
    line in [
      "{\"R.F\":null,\"__float_hex\":{\"R.F\":\"4180000000000001\"}}", "{\"__float_hex\":{\"R.F\":\"4180000000000001\"}}",
    ] {
    match r14c4_encode(line) {
      Err(e) => fail("absent value + bypass must still materialize: \{e}")
      Ok(b) => {
        let want = [0x41, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01]
        assert_eq(b.length(), 8)
        for i in 0..<8 {
          assert_eq(b[i].to_int(), want[i])
        }
      }
    }
  }
}

///|
test "review14 C4: 非文本单元格与旁路冲突时，报错不能泄漏成「静默写出旁路」" {
  // 反向锁：只要单元格非法，就不能出现「旁路生效」的字节形态。
  match
    r14c4_encode(
      "{\"R.F\":true,\"__float_hex\":{\"R.F\":\"4180000000000001\"}}",
    ) {
    Ok(b) =>
      fail("bypass must not win over an invalid cell, got 0x\{b[7].to_int()}")
    Err(_) => ()
  }
}
