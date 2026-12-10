// 2026-12-10 评审（第 1 条 b）：**字符项配数值 USAGE 的错误要能定位到字段**。
//
// ## 缺陷（修复前实测）
//
// ```
// 01 R.
//   05 A PIC X(2) COMP.
// ```
// `layout error: PIC X/A cannot use numeric USAGE (COMP/COMP-3/COMP-1/COMP-2)`，exit 1
//
// 消息里**没有字段名、没有行号、没有列号**。一百个字段的 copybook 里只能靠
// 二分去找；组级继承的形态（`05 G USAGE COMP-3.` + `10 A PIC X(2).`）连 PIC
// 文本都看不出来。对照：同一层的位数上限错误有 `3:13: PIC '9(32)' ...`。
//
// 同一轮还修了列号恒为 1 的问题：`check_pic_digit_limit` 只拿到 line，列号
// 是硬写的常量 1，而 `parse_entry_clauses` 手里其实有 `text_tok.column`。
//
// ## 判据
//
// 错误信息必须能定位到「哪一个字段的哪一条声明」。解析期（`build_children`）
// 是唯一同时握有字段名、行号、列号、以及合并后最终 USAGE 的地方，所以校验
// 上移到那里；`pic_byte_length` 的守卫保留，作为手建 `PicClause`（公开 API）
// 的兜底——那条路径没有源码位置可报。

///|
fn pud_err(cb : String) -> String {
  try {
    let _ = parse_copybook(cb)
    ""
  } catch {
    e => e.to_display()
  }
}

///|
test "字符项配数值 USAGE：解析期报错，带字段名与行列" {
  let msg = pud_err("01 R.\n  05 ALPHA-X PIC X(2) COMP.\n")
  assert_true(msg.contains("ALPHA-X"))
  assert_true(msg.contains("COMP"))
  assert_true(msg.contains("X(2)"))
  assert_true(msg.has_prefix("2:"))
}

///|
test "组级 USAGE 继承到字符项：同样带字段名" {
  let msg = pud_err("01 R.\n  05 G USAGE COMP-3.\n    10 ALPHA-X PIC X(2).\n")
  assert_true(msg.contains("ALPHA-X"))
  assert_true(msg.contains("COMP-3"))
}

///|
test "NATIONAL 上配数值 USAGE 也被拒（旧实现静默丢弃 USAGE）" {
  let msg = pud_err("01 R.\n  05 NAT-X PIC N(2) COMP.\n")
  assert_true(msg.contains("NAT-X"))
}

///|
test "位数上限错误的列号不是硬写的 1" {
  // PIC 在第 2 行第 31 列起（6 空格 + "05 " + 20 字符名 + 空格）
  let msg = pud_err("01 R.\n      05 SOME-LONG-FIELD-NAME PIC 9(40).99.\n")
  assert_true(msg.contains("9(40).99"))
  assert_true(msg.has_prefix("2:"))
  assert_true(!msg.has_prefix("2:1:"))
}

///|
test "手建 PicClause 仍由布局层兜底（没有源码位置可报）" {
  let specs = parse_copybook("01 R.\n  05 A PIC X(2).\n")
  let leaf = specs[0].children[0]
  let pic = { ..leaf.pic.unwrap(), usage: Comp3, }
  let root = { ..specs[0], children: [{ ..leaf, pic: Some(pic), }], }
  let msg = try {
    let _ = compile_layout([root])
    ""
  } catch {
    e => e.to_display()
  }
  assert_true(msg.contains("numeric USAGE"))
}
