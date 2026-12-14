// review16 L2（layout 域）：多个 `01` 的隐式重定义没有登记为视图。
//
// ## 缺陷形态
//
// IBM「REDEFINES clause」：When more than one level-01 entry is written
// subordinate to an FD entry, a condition known as implicit redefinition
// occurs —— 第二个 01 隐含重定义第一个 01 的存储。布局层确实做到了「每个 01
// 都从偏移 0 开始、记录长度取 max」（D4，2026-12-04），但**没有把它登记成
// 视图**：`cursor = 0` 而已，既不分配共享 `redefine_group`，也不置
// `is_redefining` / `declares_redefines`。
//
// 后果（全部静默，exit 0）：
//
//     01 R1. / 05 A PIC X(2).
//     01 R2. / 05 N PIC 9(2).
//
//   · `encode_record(lay, {"R1.A":"AB"})` 把 R2.N 当普通字段写默认值，
//     **覆盖主视图字节**：C1 C2 → F0 F0；
//   · `decode_record` 把解不出的视图当主视图失败，整条报错（显式 REDEFINES
//     的同形态是置 Null）。
//
// ## 修法
//
// 把第 2 个及以后的顶层项登记进与 REDEFINES 同一张表（共享 `redefine_group`，
// 并对它们的整个子树置 `is_redefining = true`、自身 `declares_redefines = true`）。
// decode/encode 的「视图失败置 Null / 视图缺值跳过」逻辑因此自动覆盖它们，
// **不需要改 decode/encode**。

///|
fn l2_two() -> String {
  "01 R1.\n  05 A PIC X(2).\n01 R2.\n  05 N PIC 9(2).\n"
}

///|
fn l2_three() -> String {
  "01 R1.\n  05 A PIC X(2).\n01 R2.\n  05 N PIC 9(2).\n01 R3.\n  05 M PIC 9(2).\n"
}

///|
test "review16 L2: the second 01 is registered as a view of the first" {
  let layout = compile_layout(parse_copybook(l2_two()))
  let a = layout.find("R1.A").unwrap()
  let n = layout.find("R2.N").unwrap()
  // 主视图（第一个 01 的子项）：字节的原主
  assert_false(a.is_redefining)
  assert_false(a.declares_redefines)
  // 隐式重定义视图（第二个 01 的整棵子树）：与显式 REDEFINES 同形态
  assert_true(n.is_redefining)
  // 「自身声明了视图」落在那个 01 组项上（子树只是视图的成员，继承 is_redefining）
  assert_true(layout.find("R2").unwrap().declares_redefines)
  assert_false(n.declares_redefines)
  // 共享同一个重定义组 id，且非零
  assert_true(a.redefine_group != 0)
  assert_eq(n.redefine_group, a.redefine_group)
  // 两个 01 都从 0 开始，记录长度取 max（D4 的既有契约不变）
  assert_eq(a.offset, 0)
  assert_eq(n.offset, 0)
  assert_eq(layout.byte_length, 2)
}

///|
test "review16 L2: encode skips the implicit view instead of overwriting the primary" {
  let layout = compile_layout(parse_copybook(l2_two()))
  let bytes = encode_record(layout, Map([("R1.A", Text("AB"))])).unwrap()
  // 旧实现把 R2.N 写默认值（F0 F0），覆盖掉 C1 C2
  assert_eq(bytes, bs([0xC1, 0xC2]))
}

///|
test "review16 L2: decode nulls the implicit view instead of failing the record" {
  let layout = compile_layout(parse_copybook(l2_two()))
  match decode_record(layout, bs([0xC1, 0xC2])) {
    Ok(row) => {
      match row.get("R1.A") {
        Some(Text(s)) => assert_eq(s, "AB")
        Some(other) => fail("expected Text, got \{other.to_display()}")
        None => fail("missing R1.A")
      }
      // 视图解不出数值（'AB' 不是 zoned 数字）→ 置 Null，与显式 REDEFINES 一致
      assert_true(row.get("R2.N") is Some(Null))
    }
    Err(e) =>
      fail("implicit redefinition must not fail the record: \{e.to_display()}")
  }
  // 反方向：视图自己能解开时照旧给值（视图不是"永远 Null"）
  match decode_record(layout, bs([0xF1, 0xF1])) {
    Ok(row) => {
      match row.get("R2.N") {
        Some(Decimal(_)) | Some(Int(_)) => ()
        Some(other) =>
          fail("expected a numeric cell, got \{other.to_display()}")
        None => fail("missing R2.N")
      }
      // 主视图 '11' 是合法文本，两个视图同时给值
      match row.get("R1.A") {
        Some(Text(s)) => assert_eq(s, "11")
        Some(other) => fail("expected Text, got \{other.to_display()}")
        None => fail("missing R1.A")
      }
      // 逐字节往返
      assert_eq(encode_record(layout, row).unwrap(), bs([0xF1, 0xF1]))
    }
    Err(e) =>
      fail("both views decodable, record must decode: \{e.to_display()}")
  }
}

///|
test "review16 L2: three level-01 entries all share one redefine group" {
  let layout = compile_layout(parse_copybook(l2_three()))
  let a = layout.find("R1.A").unwrap()
  let n = layout.find("R2.N").unwrap()
  let m = layout.find("R3.M").unwrap()
  assert_false(a.is_redefining)
  assert_true(n.is_redefining)
  assert_true(m.is_redefining)
  assert_true(layout.find("R2").unwrap().declares_redefines)
  assert_true(layout.find("R3").unwrap().declares_redefines)
  assert_eq(n.redefine_group, a.redefine_group)
  assert_eq(m.redefine_group, a.redefine_group)
  // 只写主视图：另外两个 01 都不许覆盖
  assert_eq(
    encode_record(layout, Map([("R1.A", Text("AB"))])).unwrap(),
    bs([0xC1, 0xC2]),
  )
  // 两个视图都解不出数值 → 都置 Null
  match decode_record(layout, bs([0xC1, 0xC2])) {
    Ok(row) => {
      assert_true(row.get("R2.N") is Some(Null))
      assert_true(row.get("R3.M") is Some(Null))
    }
    Err(e) => fail("three implicit views must not fail: \{e.to_display()}")
  }
}

///|
test "review16 L2: record length still takes the max over every 01" {
  // 既有契约（D4）：多个 01 共享起点、记录长度取各 01 的最大值，不是相加。
  let layout = compile_layout(
    parse_copybook("01 R1.\n  05 A PIC X(2).\n01 R2.\n  05 B PIC X(4).\n"),
  )
  assert_eq(layout.byte_length, 4)
  assert_eq(layout.find("R1.A").unwrap().offset, 0)
  assert_eq(layout.find("R2.B").unwrap().offset, 0)
  // 长视图单独占满时不能再被短的主视图抹掉尾部
  assert_eq(
    encode_record(layout, Map([("R2.B", Text("ABCD"))])).unwrap(),
    bs([0xC1, 0xC2, 0xC3, 0xC4]),
  )
}

///|
test "review16 L2: an explicit REDEFINES view keeps working next to implicit ones" {
  // 显式视图与隐式视图共存：两者都跳过缺值、都由 is_redefining 判 Null。
  let layout = compile_layout(
    parse_copybook(
      "01 R1.\n  05 A PIC X(2).\n  05 B REDEFINES A PIC X(2).\n01 R2.\n  05 N PIC 9(2).\n",
    ),
  )
  assert_true(layout.find("R1.B").unwrap().is_redefining)
  assert_true(layout.find("R2.N").unwrap().is_redefining)
  assert_eq(
    encode_record(layout, Map([("R1.A", Text("AB"))])).unwrap(),
    bs([0xC1, 0xC2]),
  )
}
