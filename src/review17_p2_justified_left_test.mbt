// 第十七轮评审 P2：JUSTIFIED LEFT 在数值/编辑型/组项/COMP-1/COMP-2 上被
// 接受且静默忽略（RIGHT 却拒绝）。LEFT 与 RIGHT 同属「写了 JUSTIFIED 子句」，
// 这些类别没有字符填充方向，必须在解析期同一族拒绝；字符类 X/A/N 保持接受。

///|
fn r17_p2_err(src : String) -> String {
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
test "review17 P2: 非字符类上的 JUSTIFIED LEFT 全部解析期拒绝" {
  let cases : Array[String] = [
    "01 R.\n  05 G JUSTIFIED LEFT.\n    10 A PIC X(3).\n", "01 R.\n  05 A PIC 9(3) JUSTIFIED LEFT.\n",
    "01 R.\n  05 A PIC ZZ9.99 JUSTIFIED LEFT.\n", "01 R.\n  05 A PIC 9(3) COMP-3 JUSTIFIED LEFT.\n",
    "01 R.\n  05 A COMP-1 JUSTIFIED LEFT.\n", "01 R.\n  05 A COMP-2 JUSTIFIED LEFT.\n",
  ]
  for src in cases {
    let msg = r17_p2_err(src)
    assert_true(msg != "<无错误>")
    assert_true(msg.contains("JUSTIFIED"))
  }
}

///|
test "review17 P2: 组级 JUSTIFIED RIGHT / LEFT 都拒绝" {
  for kw in ["RIGHT", "LEFT", ""] {
    let src = "01 R.\n  05 G JUSTIFIED \{kw}.\n    10 A PIC X(3).\n"
    let msg = r17_p2_err(src)
    assert_true(msg != "<无错误>")
    assert_true(msg.contains("JUSTIFIED"))
    assert_true(msg.contains("G"))
  }
}

///|
test "review17 P2 / 第三十四轮: 字符类 JUSTIFIED LEFT 也拒绝；RIGHT 与省略均正常" {
  // IBM《JUSTIFIED clause》只有 `JUSTIFIED [RIGHT]`，LEFT 不是可写选项。
  for
    src in [
      "01 R.\n  05 A PIC X(5) JUSTIFIED LEFT.\n", "01 R.\n  05 A PIC A(5) JUSTIFIED LEFT.\n",
      "01 R.\n  05 A PIC N(5) JUSTIFIED LEFT.\n",
    ] {
    let msg = r17_p2_err(src)
    assert_true(msg != "<无错误>" && msg.contains("JUSTIFIED"))
  }
  let right = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(5) JUSTIFIED RIGHT.\n"),
  )
  assert_true(right.find("R.A").unwrap().pic.justified_right)
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Text("AB")
  match encode_record(right, row) {
    Ok(bs) => assert_eq(bs, b"\x40\x40\x40\xC1\xC2")
    Err(e) => fail("encode must succeed: \{e.to_display()}")
  }
  // 省略 JUSTIFIED 就是左对齐。
  let default_left = compile_layout(parse_copybook("01 R.\n  05 A PIC X(5).\n"))
  assert_false(default_left.find("R.A").unwrap().pic.justified_right)
  match encode_record(default_left, row) {
    Ok(bs) => assert_eq(bs, b"\xC1\xC2\x40\x40\x40")
    Err(e) => fail("encode must succeed: \{e.to_display()}")
  }
}
