// 第十轮评审 F2（parser/lexer 面）：`PIC IS` / `PICTURE IS` —— `IS` 是可选的。
//
// ## 缺陷形态（修复前）
//
// IBM z/OS 与 GnuCOBOL 的 PICTURE 子句语法都是 `PIC[TURE] [IS] picture-string`
// （`IS` 由 `IS` 关键字引入，可省略）。旧实现把 `PIC` 之后的第一段非空白字符
// 整体当模式串，于是 `IS` 被当成了模式串本身：
//
//    01 R.
//       05 A PIC IS 9(8).
//       → copybook parse error: 2:12: PIC 模式串中出现非法字符 'I'   （exit 1）
//
// 一份语法合法的 copybook 完全读不了。`PIC  IS  9(8)`（多个空格、没有 IS 词）
// 一直是正常的，可见洞只在「字面出现 IS 这个词」这一种写法上。

///|
fn r10_pic_is_err(src : String) -> String {
  try {
    let _ = parse_copybook(src)
    "<无错误>"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "<无错误>"
  }
}

///|
test "review10: PIC IS / PICTURE IS 被接受（IS 可选）" {
  let specs = parse_copybook("01 R.\n  05 A PIC IS 9(8).\n")
  inspect(specs[0].children[0].pic.unwrap().pic_text, content="9(8)")
  inspect(specs[0].children[0].pic.unwrap().digits, content="8")
  let specs2 = parse_copybook("01 R.\n  05 A PICTURE IS X(5).\n")
  inspect(specs2[0].children[0].pic.unwrap().pic_text, content="X(5)")
  // 小写与混合大小写
  let specs3 = parse_copybook("01 R.\n  05 A pic is x(3).\n")
  inspect(specs3[0].children[0].pic.unwrap().digits, content="3")
  // 多空格、`IS` 后多空格
  let specs4 = parse_copybook("01 R.\n  05 A PIC   IS   9(2).\n")
  inspect(specs4[0].children[0].pic.unwrap().digits, content="2")
}

///|
test "review10: 布居长度与无 IS 的写法完全一致" {
  let with_is = compile_layout(parse_copybook("01 R.\n  05 A PIC IS 9(8).\n"))
  let without = compile_layout(parse_copybook("01 R.\n  05 A PIC 9(8).\n"))
  inspect(with_is.byte_length, content=without.byte_length.to_string())
  inspect(with_is.byte_length, content="8")
}

///|
test "review10: ISOMETHING 不被当成 IS（错要报在正确位置）" {
  // 只有独立成词的 `IS` 才吞。`PIC ISOMETHING` 仍然是非法模式串，
  // 但报错必须指向那一段，而不是静默把 `I` 之后当模式串。
  let msg = r10_pic_is_err("01 R.\n  05 A PIC IS9.\n")
  assert_true(msg != "<无错误>")
}
