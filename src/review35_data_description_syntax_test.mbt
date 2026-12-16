// ============================================================================
// review35 — 解析 / 布局层的非法组合与静默忽略
//
// 本轮按 IBM《REDEFINES clause》《JUSTIFIED clause》《EXTERNAL clause》
// 《GLOBAL clause》校验此前被照收的语法：
//   1. REDEFINES 必须是名字后的第一个子句；
//   2. REDEFINES 项必须紧邻被重定义存储（中间不得插入定义新存储的兄弟）；
//   3. 被重定义项自身不得写 OCCURS；
//   4. 重定义项及其从属项不得写 VALUE；
//   5. JUSTIFIED LEFT 不是 IBM 语法（只有 JUSTIFIED [RIGHT]）；
//   6. EXTERNAL / GLOBAL 只能用于 level-01，且不得重复。
// ============================================================================

///|
fn r35_parse_err(src : String) -> String {
  try {
    let _ = parse_copybook(src)
    ""
  } catch {
    e => e.to_display()
  }
}

///|
fn r35_layout_err(src : String) -> String {
  try {
    let _ = compile_layout(parse_copybook(src))
    ""
  } catch {
    e => e.to_display()
  }
}

///|
test "review35: REDEFINES 必须是名字后的第一个子句" {
  let msg = r35_parse_err(
    "01 R.\n  05 A PIC X(2).\n  05 B PIC X(2) REDEFINES A.\n",
  )
  assert_true(msg.contains("REDEFINES"))
  assert_true(msg.contains("第一个子句"))
  let ok = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(2).\n  05 B REDEFINES A PIC X(2).\n"),
  )
  inspect(ok.byte_length, content="2")
}

///|
test "review35: REDEFINES 必须紧邻被重定义存储，多个连续视图与链式写法仍合法" {
  let msg = r35_layout_err(
    "01 R.\n  05 A PIC X(2).\n  05 B PIC X(2).\n  05 C REDEFINES A PIC X(4).\n",
  )
  assert_true(msg.contains("immediately follow") || msg.contains("紧邻"))
  // 多个视图连续重定义同一目标：A、B、C 必须在同一 block。
  let multi = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(2).\n  05 B REDEFINES A PIC X(2).\n  05 C REDEFINES A PIC X(2).\n",
    ),
  )
  inspect(multi.byte_length, content="2")
  // 链式：C REDEFINES B，B REDEFINES A。
  let chain = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(2).\n  05 B REDEFINES A PIC X(2).\n  05 C REDEFINES B PIC X(2).\n",
    ),
  )
  inspect(chain.byte_length, content="2")
}

///|
test "review35: 被重定义项自身不得含 OCCURS；带 OCCURS 子项的组可以重定义" {
  let msg = r35_layout_err(
    "01 R.\n  05 M PIC X(1) OCCURS 2 TIMES.\n  05 V REDEFINES M PIC X(2).\n",
  )
  assert_true(msg.contains("REDEFINES"))
  assert_true(msg.contains("OCCURS"))
  let ok = compile_layout(
    parse_copybook(
      "01 R.\n  05 G.\n    10 M PIC X(1) OCCURS 2 TIMES.\n  05 V REDEFINES G OCCURS 2 TIMES PIC X(1).\n",
    ),
  )
  inspect(ok.byte_length, content="2")
  inspect(ok.find("R.V(1)").unwrap().offset, content="0")
}

///|
test "review35: 重定义项及其从属项不得包含 VALUE" {
  let direct = r35_parse_err(
    "01 R.\n  05 A PIC X(2).\n  05 B REDEFINES A PIC X(2) VALUE \"AB\".\n",
  )
  assert_true(direct.contains("REDEFINES"))
  assert_true(direct.contains("VALUE"))
  let nested = r35_parse_err(
    "01 R.\n  05 A PIC X(2).\n  05 B REDEFINES A.\n    10 X PIC X(1) VALUE \"A\".\n    10 Y PIC X(1).\n",
  )
  assert_true(nested.contains("REDEFINES"))
  assert_true(nested.contains("VALUE"))
}

///|
test "review35: JUSTIFIED LEFT 解析期拒绝；省略为左对齐、RIGHT 仍右对齐" {
  for pic in ["X(5)", "A(5)", "N(5)"] {
    let msg = r35_parse_err("01 R.\n  05 A PIC \{pic} JUSTIFIED LEFT.\n")
    assert_true(msg.contains("JUSTIFIED"))
    assert_true(msg.contains("LEFT"))
  }
  let left = compile_layout(parse_copybook("01 R.\n  05 A PIC X(5).\n"))
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Text("AB")
  match encode_record(left, row) {
    Ok(bs) => assert_eq(bs, b"\xC1\xC2\x40\x40\x40")
    Err(e) => fail("default left alignment must encode: \{e.to_display()}")
  }
  let right = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(5) JUSTIFIED RIGHT.\n"),
  )
  match encode_record(right, row) {
    Ok(bs) => assert_eq(bs, b"\x40\x40\x40\xC1\xC2")
    Err(e) => fail("JUSTIFIED RIGHT must encode: \{e.to_display()}")
  }
}

///|
test "review35: EXTERNAL / GLOBAL 仅限 level-01、可重复检测、布局透明" {
  for clause in ["EXTERNAL", "GLOBAL"] {
    let ok = compile_layout(
      parse_copybook("01 R \{clause}.\n  05 A PIC X(2).\n"),
    )
    inspect(ok.byte_length, content="2")
    let nested = r35_parse_err("01 R.\n  05 A PIC X(2) \{clause}.\n")
    assert_true(nested.contains(clause))
    assert_true(nested.contains("level-01"))
    let dup = r35_parse_err("01 R \{clause} \{clause}.\n  05 A PIC X(2).\n")
    assert_true(dup.contains("重复的 \{clause} 子句"))
  }
}
