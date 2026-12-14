// 第十七轮评审 P1：公开的 parse_pic_clause 拒绝小写 PIC，而 parse_copybook 接受。
// parse_copybook 的词法层已把 PIC 串转大写；parse_pic_clause 直接交给
// expand_pic，按原样字符分类，于是 "x(3)" / "9(3)v99" 报非法字符。
// 修法：parse_pic_clause 开头做 ASCII 大写（非 ASCII 不动）。

///|
fn r17_p1_err(text : String) -> String {
  try {
    let _ = parse_pic_clause(text, 5, 7)
    "<无错误>"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "<无错误>"
  }
}

///|
test "review17 P1: parse_pic_clause 接受小写 PIC 并与 parse_copybook 一致" {
  let lower = parse_pic_clause("x(3)", 5, 7)
  assert_eq(lower.pic_text, "X(3)")
  assert_eq(lower.category.name(), "ALPHANUMERIC")
  assert_eq(lower.digits, 3)
  let upper = parse_pic_clause("X(3)", 5, 7)
  assert_eq(lower.pic_text, upper.pic_text)
  assert_eq(lower.category.name(), upper.category.name())
  assert_eq(lower.digits, upper.digits)
  assert_eq(lower.scale, upper.scale)
  assert_eq(lower.storage_digits, upper.storage_digits)
  assert_eq(lower.signed, upper.signed)
  let specs = parse_copybook("01 R.\n  05 A pic is x(3).\n")
  let from_cb = specs[0].children[0].pic.unwrap()
  assert_eq(from_cb.pic_text, lower.pic_text)
  assert_eq(from_cb.category.name(), lower.category.name())
  assert_eq(from_cb.digits, lower.digits)
  assert_eq(from_cb.scale, lower.scale)
  assert_eq(from_cb.signed, lower.signed)
}

///|
test "review17 P1: parse_pic_clause(\"9(3)v99\") 与 copybook 同形同结果" {
  let direct = parse_pic_clause("9(3)v99", 5, 7)
  let specs = parse_copybook("01 R.\n  05 A pic is 9(3)v99.\n")
  let from_cb = specs[0].children[0].pic.unwrap()
  assert_eq(direct.pic_text, "9(3)V99")
  assert_eq(direct.pic_text, from_cb.pic_text)
  assert_eq(direct.category.name(), from_cb.category.name())
  assert_eq(direct.digits, from_cb.digits)
  assert_eq(direct.scale, from_cb.scale)
  assert_eq(direct.storage_digits, from_cb.storage_digits)
  assert_eq(direct.signed, from_cb.signed)
  assert_eq(direct.usage.name(), from_cb.usage.name())
}

///|
test "review17 P1: 非 ASCII 字母保持非法字符报错，不被顺手转换" {
  let msg = r17_p1_err("é(3)")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("非法字符"))
  assert_true(msg.contains("é"))
  let msg_upper = r17_p1_err("É(3)")
  assert_true(msg_upper != "<无错误>")
  assert_true(msg_upper.contains("É"))
}

///|
test "review17 P1: parse_pic_clause(\"9(0)\") 仍报重复次数错误" {
  let msg = r17_p1_err("9(0)")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("重复次数"))
  assert_true(msg.contains("5:7"))
}
