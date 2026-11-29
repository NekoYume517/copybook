// CB-31（2026-11-30 第三十七轮）：尾随 P 的零值被渲染成 `00` —— 既不是
// 合法 JSON 数字，数值上也不是 0。
//
// 现象：`PIC 9(3)P(2)` 存 `F0 F0 F0`（就是 0），`decode --format jsonl`
// 输出 `{"R.A":00,...}`。`Decimal::to_string` 的负 scale 分支无条件补零，
// 于是 `0 × 10^2` 变成字符串 "00"。
//
// 两条下游后果都被实测过：
//   1. `line 1: invalid JSON` —— encode 吃不下 decode 的输出，
//      「decode → JSONL → encode」这条 L1 往返链在零值上直接断掉；
//   2. 即使有别的 JSON 解析器宽容地接受 `00`，读到的数值也不是 0 的
//      十进制表示，下游按 `0` 之外的值处理就会出错。
//
// 而 `verify` 仍然报 `byte-identical roundtrip`（它走的是内存里的
// Decimal，不经过文本），所以这一条完全不在任何既有判据的射程内。
//
// 判据写的是**性质**而不是某个字面量：零值必须能解成 JSON 数字 0。
// 反证：把 `Decimal::to_string` 里系数为零的短路删掉，第一、二条立刻红。

///|
fn cb31_trailing_p_zero(
  pic : String,
  stored : BytesView,
) -> String raise ParseError {
  // parse/compile 都会 raise：helper 自己带上错误类型，测试体是 `test`
  // 块（同样可 raise），这样失败会以异常暴露而不是被 catch 成假绿。
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC \{pic}.\n"))
  match decode_record_ordered(layout, stored) {
    Ok(values) =>
      match values[0] {
        Decimal(d) => d.to_string()
        other => "not a Decimal: \{other.to_display()}"
      }
    Err(e) => "decode error: \{e.to_display()}"
  }
}

///|
/// 一个十进制文本是不是**合法 JSON number**。手写而不是借 `@json`：
/// 要判的正是「`00` 这种前导零」，标准解析器会直接拒，等于判据和被测
/// 对象用同一套规则，读不出具体哪个字符违规。
fn cb31_is_json_number(s : String) -> Bool {
  let cs = s.to_array()
  if cs.length() == 0 {
    return false
  }
  let mut i = 0
  if cs[0] == '-' || cs[0] == '+' {
    // JSON 不允许前导 '+'
    if cs[0] == '+' {
      return false
    }
    i = 1
  }
  if i >= cs.length() {
    return false
  }
  let mut int_digits = 0
  let mut first_digit = ' '
  while i < cs.length() && cs[i] >= '0' && cs[i] <= '9' {
    if int_digits == 0 {
      first_digit = cs[i]
    }
    int_digits = int_digits + 1
    i = i + 1
  }
  if int_digits == 0 {
    return false
  }
  // 前导零规则：整数部分要么就是 "0"，要么不以 '0' 开头
  if int_digits > 1 && first_digit == '0' {
    return false
  }
  if i < cs.length() && cs[i] == '.' {
    i = i + 1
    let mut frac = 0
    while i < cs.length() && cs[i] >= '0' && cs[i] <= '9' {
      frac = frac + 1
      i = i + 1
    }
    if frac == 0 {
      return false
    }
  }
  return i == cs.length()
}

///|
test "CB-31: trailing-P zero must render as a legal JSON number 0" {
  // `PIC 9(3)P(2)` = 3 位存储 + 2 个隐式缩放位；存 F0 F0 F0 就是 0
  let s = cb31_trailing_p_zero("9(3)P(2)", bs([0xF0, 0xF0, 0xF0]))
  assert_true(cb31_is_json_number(s))
  assert_eq(s, "0")
}

///|
test "CB-31: trailing-P zero is 0 for every P count and every usage" {
  for
    pair in [
      ("9(1)P(1)", bs([0xF0])),
      ("9(2)P(3)", bs([0xF0, 0xF0])),
      ("9(3)P(1) COMP-3", bs([0x00, 0x0F])),
      ("9(3)P(2) COMP", bs([0x00, 0x00, 0x00, 0x00])),
    ] {
    let (pic, stored) = pair
    let s = cb31_trailing_p_zero(pic, stored)
    assert_eq(s, "0")
  }
}

///|
test "CB-31: negative trailing-P zero keeps its sign, still legal JSON" {
  // `PIC S9(3)P(2)` 存 F0 F0 D0：系数 0、符号为负 → "-0"
  let s = cb31_trailing_p_zero("S9(3)P(2)", bs([0xF0, 0xF0, 0xD0]))
  assert_eq(s, "-0")
  assert_true(cb31_is_json_number(s))
}

///|
test "CB-31: non-zero trailing-P values are unchanged" {
  // 123 × 10^2 = 12300；不能因为修零值把非零路径一起改掉
  let s = cb31_trailing_p_zero("9(3)P(2)", bs([0xF1, 0xF2, 0xF3]))
  assert_eq(s, "12300")
}

///|
test "CB-31: leading P zero still renders exactly one integer 0" {
  // 前导 P 走正 scale 分支，零值原本就正常（不是 CB-31 的射程）。
  // `PP9(1)` 按 IBM 是 `9 P P 9`：scale = int_digits(1) + leading_p(2) = 3，
  // 所以 0 渲染成 "0.000" —— 这条锁住「修 CB-31 时不要顺手改掉前导 P」。
  assert_eq(cb31_trailing_p_zero("PP9(1)", bs([0xF0])), "0.000")
}
