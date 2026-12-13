// 第十五轮评审（parser 域）PA9：`pic_storage_len` 的 docstring 对编辑型撒谎。
//
// docstring 原写「布局层对编辑型可用」，但实现返回的是**展开后的字符数**
// （`ZZ9V99` → 6、`ZZ9PP` → 5），而布局层给 5 与 3 —— 编辑型的真实存储宽度
// 由 `edited_storage_len`（去掉 `V` / `P` / `S`）算。docs/implementation.md
// 甚至专门记录过「早期实现拿它当宽度导致偏移错位」。
//
// 修法：只改注释（说明只对数值 / 字符类成立，编辑型以布局层
// `edited_storage_len` 为准），行为一个字不动 —— 本文件锁的就是「行为不变、
// 两者分工与注释一致」这件事，免得下一轮把 docstring 的谎话兑现成代码。

///|
test "PA9: pic_storage_len 对数字 / 字符类等于展开后字符数（语义不变）" {
  assert_eq(pic_storage_len("X(30)"), 30)
  assert_eq(pic_storage_len("9(5)CR"), 7) // 数字型：CR 是两位符号，占 2 位
  assert_eq(pic_storage_len("S9(7)V99"), 11) // S + 7 个 9 + V + 2 个 9
}

///|
test "PA9: 编辑型的 pic_storage_len 是模式串字符数，不等于存储宽度" {
  // 这条差异是**契约**：布局层不能拿它当宽度（PA9 的 docstring 已改成这么说）
  assert_eq(pic_storage_len("ZZ9V99"), 6)
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC ZZ9V99.\n"))
  assert_eq(layout.find("R.A").unwrap().byte_length, 5)
  // ZZ9PP：P 不占存储，布局层给 3
  assert_eq(pic_storage_len("ZZ9PP"), 5)
  let layout2 = compile_layout(parse_copybook("01 R.\n  05 A PIC ZZ9PP.\n"))
  assert_eq(layout2.find("R.A").unwrap().byte_length, 3)
}

///|
test "PA9: 编辑型字段的宽度由布局层的 edited_storage_len 决定（后续字段不错位）" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC ZZ9V99.\n  05 B PIC X(2).\n"),
  )
  assert_eq(layout.find("R.A").unwrap().offset, 0)
  assert_eq(layout.find("R.B").unwrap().offset, 5)
  assert_eq(layout.byte_length, 7)
}
