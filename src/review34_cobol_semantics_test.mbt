// ============================================================================
// review34 — COBOL 数据描述语义回归
//
// 本轮修正四处「声明与存储语义分离」的缺陷：
//   1. PIC 与 COMP-1/COMP-2 的组合被接受（IBM 规定内部浮点基本项不得写 PIC）；
//   2. 组级 USAGE COMP-1/2 被当成浮动基本项，合法子项继承反而报错；
//   3. 无 PIC 的叶子继承 COMP/COMP-3 时被静默当零宽度空组丢弃。
// 以及纯 77 copybook 多个独立项被错误地叠在偏移 0。
// （同轮第五处 SIGN 适用面修正见 sign_separate_non_display_test 等。）
// ============================================================================

///|
fn r34_parse_err(src : String) -> String {
  try {
    let _ = parse_copybook(src)
    ""
  } catch {
    e => e.to_display()
  }
}

///|
test "review34: PIC 与 COMP-1/COMP-2 组合按 IBM 规则拒绝" {
  for
    src in [
      "01 R.\n  05 A PIC 9(3) COMP-1.\n", "01 R.\n  05 A PIC S9(5) COMP-2.\n",
    ] {
    let msg = r34_parse_err(src)
    assert_true(msg.contains("PIC"))
    assert_true(msg.contains("COMP-1") || msg.contains("COMP-2"))
  }
}

///|
test "review34: 组级 COMP-1/COMP-2 的 USAGE 正常继承到无 PIC 子项" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 G USAGE COMP-1.\n    10 A.\n    10 B.\n  05 H COMP-2.\n    10 C.\n",
    ),
  )
  inspect(layout.byte_length, content="16")
  let a = layout.find("R.G.A").unwrap()
  let b = layout.find("R.G.B").unwrap()
  let c = layout.find("R.H.C").unwrap()
  inspect(a.offset, content="0")
  inspect(a.byte_length, content="4")
  inspect(b.offset, content="4")
  inspect(c.offset, content="8")
  inspect(c.byte_length, content="8")
  assert_true(
    match a.pic.usage {
      Comp1 => true
      _ => false
    },
  )
  assert_true(
    match c.pic.usage {
      Comp2 => true
      _ => false
    },
  )
}

///|
test "review34: 无 PIC 叶子继承 COMP/COMP-3 不再静默丢弃" {
  for u in ["COMP", "COMP-3"] {
    let msg = r34_parse_err(
      "01 R.\n  05 G USAGE \{u}.\n    10 A.\n    10 B PIC 9(2).\n",
    )
    assert_true(msg.contains("A"))
    assert_true(msg.contains(u))
    assert_true(msg.contains("PIC"))
  }
}

///|
test "review34: 组级 COMP-1/2 上的 VALUE/ JUSTIFIED 仍按组项专属子句拒绝" {
  let v = r34_parse_err("01 R.\n  05 G COMP-1 VALUE 1.5.\n    10 A.\n")
  assert_true(v.contains("VALUE"))
  let j = r34_parse_err("01 R.\n  05 G COMP-1 JUSTIFIED RIGHT.\n    10 A.\n")
  assert_true(j.contains("JUSTIFIED"))
}

///|
test "review34: 手建 PicClause 把 COMP-1/2 配上数字位也在布局层拒绝" {
  // parser 已经拒绝源文本里的 PIC + COMP-1/2；手建 FieldSpec 走 compile_layout
  // 时不能再悄悄忽略 digits/scale。用既有测试辅助构造一棵最小的树。
  let specs = [group(1, "R", [leaf(5, "A", pic_numeric(4, 0, true, Comp1))])]
  let msg = try {
    let _ = compile_layout(specs)
    ""
  } catch {
    e => e.to_display()
  }
  assert_true(msg.contains("COMP-1"))
  assert_true(msg.contains("PICTURE"))
}

///|
test "review34: 纯 77 copybook 按声明顺序存储，不再相互覆盖" {
  let layout = compile_layout(
    parse_copybook("77 A PIC X(3).\n77 B PIC 9(5).\n"),
  )
  inspect(layout.byte_length, content="8")
  inspect(layout.find("A").unwrap().offset, content="0")
  inspect(layout.find("B").unwrap().offset, content="3")
  let row = decode_record(layout, b"\xC1\xC2\xC3\xF1\xF2\xF3\xF4\xF5").unwrap()
  inspect(row.get("A").unwrap().to_display(), content="ABC")
  inspect(row.get("B").unwrap().to_display(), content="12345")
  let bytes = encode_record(layout, row).unwrap()
  assert_eq(bytes, b"\xC1\xC2\xC3\xF1\xF2\xF3\xF4\xF5")
}
