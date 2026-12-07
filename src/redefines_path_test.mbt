// 审计回归（2026-11-11）：REDEFINES 的组 id 按**裸字段名**注册，任何
// 同名但无关的字段都会被错误地算进同一个重定义组，于是
// `check_redefine_overlap` 把它们当成"同一段存储的视图"直接跳过 ——
// 视图吞掉另一个字段的字节也能编译通过。
//
// 形态（修复前 exit 0、布局自洽、verify 报 byte-identical）：
//
//     01 R.
//        05 A PIC X(2).
//        05 G.
//           10 Y PIC X(2).
//        05 Y REDEFINES A PIC X(6).
//
// `collect_redefine_groups` 把名字 "y" 登记为组 1，于是 `R.G.Y`（一个
// 完全无关的字段）也拿到组 1；`R.Y` 的 6 字节覆盖 `R.G.Y` 的 2 字节时，
// 重叠检查看到 `other.redefine_group == view.redefine_group` 就 continue。
// 实际后果：decode 得到两个互相矛盾的视图，encode 后写者覆盖先写者，
// 用户的编辑被静默丢弃。

///|
fn rp_layout_err(src : String) -> String {
  try {
    let _ = compile_layout(parse_copybook(src))
    ""
  } catch {
    e => e.to_display()
  }
}

///|
test "redefines path: a view may extend past its target onto a later sibling (D3)" {
  // D3（2026-12-04 验收修复）：REDEFINES 视图不推进游标，但可以比目标更长
  // （IBM 非 external 无长度约束）。`R.Y` 只重定义 `R.A`，其超出部分物理上
  // 覆盖 `R.G.Y` 是规格允许的；关键判据是 **R.Y 的起点是 A@0**，不是
  // `R.G.Y` 的偏移。旧实现按裸名登记组会让视图指到错误的兄弟，这里验证
  // 路径解析仍是「同父同层」。
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(2).\n  05 G.\n    10 Y PIC X(2).\n  05 Y REDEFINES A PIC X(6).\n",
    ),
  )
  inspect(layout.find("R.Y").unwrap().offset, content="0")
  inspect(layout.find("R.Y").unwrap().total_length, content="6")
  inspect(layout.byte_length, content="6")
}

///|
test "redefines path: two unrelated groups with the same leaf name stay separate" {
  // G1.A / G2.A 是 COBOL 常态；G2.B 只重定义 G2.A，不能因为名字撞上
  // G1.A 就把 G1.A 也拖进同一个组。
  let src = "01 R.\n  05 G1.\n    10 A PIC X(2).\n    10 B REDEFINES A PIC X(4).\n  05 G2.\n    10 A PIC X(2).\n    10 C REDEFINES A PIC X(2).\n"
  let layout = compile_layout(parse_copybook(src))
  let g1a = layout.find("R.G1.A").unwrap()
  let g1b = layout.find("R.G1.B").unwrap()
  let g2a = layout.find("R.G2.A").unwrap()
  let g2c = layout.find("R.G2.C").unwrap()
  assert_eq(g1a.offset, 0)
  assert_eq(g1b.offset, 0)
  // D3（2026-12-04）：G1 的 B 视图不推进组游标，G1 单元素长度 = 2，
  // 所以 G2 从 2 开始；G1.B 的超出字节与 G2 重叠在 IBM 是合法的。
  assert_eq(g2a.offset, 2)
  assert_eq(g2c.offset, 2)
  inspect(g1a.redefine_group, content=g1b.redefine_group.to_string())
  inspect(g2a.redefine_group, content=g2c.redefine_group.to_string())
  assert_true(g1a.redefine_group != g2a.redefine_group)
  assert_eq(layout.byte_length, 4)
}

///|
test "redefines path: target is the sibling, not a nested same-named item" {
  // `B` 里也有一个 `A`。COBOL 的 REDEFINES 目标是**同一父项下的兄弟**，
  // 所以 C 必须落在 R.G.A（offset 0），不是 R.G.B.A（offset 2）。
  let src = "01 R.\n  05 G.\n    10 A PIC X(2).\n    10 B.\n      15 A PIC X(2).\n    10 C REDEFINES A PIC X(2).\n"
  let layout = compile_layout(parse_copybook(src))
  assert_eq(layout.find("R.G.A").unwrap().offset, 0)
  assert_eq(layout.find("R.G.B.A").unwrap().offset, 2)
  assert_eq(layout.find("R.G.C").unwrap().offset, 0)
  assert_eq(layout.byte_length, 4)
}

///|
test "redefines path: top-level target is not a later same-named child" {
  // 顶层 A 在 offset 0；G.A 在 offset 2。B 的裸名查询若命中后者的偏移，
  // 这个完全合法的 copybook 会被布局层自己判成"视图重叠"而拒绝。
  let src = "01 R.\n  05 A PIC X(2).\n  05 G.\n    10 A PIC X(2).\n  05 B REDEFINES A PIC X(2).\n"
  let layout = compile_layout(parse_copybook(src))
  assert_eq(layout.find("R.A").unwrap().offset, 0)
  assert_eq(layout.find("R.B").unwrap().offset, 0)
  assert_eq(layout.find("R.G.A").unwrap().offset, 2)
  assert_eq(layout.byte_length, 4)
}
