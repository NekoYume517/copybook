// 2026-11-17 审计 C2 / 2026-12-16 第三十四轮评审：SIGN 子句的 USAGE 边界。
//
// IBM《SIGN clause》：SIGN 只能指定给
//   1) PIC 含 S 的 DISPLAY/NATIONAL 数值基本项；或
//   2) 至少含一个上述基本项的组项。
// 内部表示自带符号的 COMP / COMP-3 / COMP-5 / COMP-1 / COMP-2 不得写 SIGN。
// 旧实现把 COMP 族上的 SIGN「照 IBM 忽略」（不加字节）—— 但标准说的是**不允许
// 写**，不是「写了不生效」；照收会让调用方以为 SIGN IS SEPARATE 生效。现在
// 这些形态一律解析期拒绝；zoned 上 SIGN ... SEPARATE 仍正常加一个符号字节。

///|
fn c2_parse_err(copybook : String) -> String {
  try {
    let _ = parse_copybook(copybook)
    ""
  } catch {
    e => e.to_display()
  }
}

///|
test "C2: COMP 上的 SIGN 子句解析期拒绝（无符号与有符号）" {
  for pic in ["PIC 9(2) COMP", "PIC S9(2) COMP"] {
    for sign in ["SIGN IS TRAILING", "SIGN IS TRAILING SEPARATE"] {
      let msg = c2_parse_err("01 R.\n  05 A \{pic} \{sign}.\n")
      assert_true(msg.contains("SIGN"))
      assert_true(msg.contains("COMP"))
    }
  }
}

///|
test "C2: COMP-3 / COMP-5 上的 SIGN 子句解析期拒绝" {
  for usage in ["COMP-3", "COMP-5"] {
    let msg = c2_parse_err(
      "01 R.\n  05 A PIC S9(3) \{usage} SIGN IS TRAILING SEPARATE.\n",
    )
    assert_true(msg.contains("SIGN"))
    assert_true(msg.contains(usage))
  }
}

///|
test "C2: COMP-1 / COMP-2 上的 SIGN 子句解析期拒绝" {
  for usage in ["COMP-1", "COMP-2"] {
    let msg = c2_parse_err(
      "01 R.\n  05 A \{usage} SIGN IS TRAILING SEPARATE.\n",
    )
    assert_true(msg.contains("SIGN"))
    assert_true(msg.contains(usage))
  }
}

///|
test "C2: 组项 SIGN 没有带 S 的 DISPLAY 数值叶子时解析期拒绝" {
  let msg = c2_parse_err(
    "01 R.\n  05 G SIGN IS LEADING.\n    10 A PIC S9(3) COMP-3.\n",
  )
  assert_true(msg.contains("SIGN"))
  assert_true(msg.contains("G"))
}

///|
test "C2: zoned SIGN SEPARATE keeps making a SIGNED field signed" {
  // zoned（DISPLAY 数值）上 SIGN SEPARATE 是**真的**让字段带符号：符号独占
  // 一个字节，`F0 F0 F0 60` 是 -0。
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(3) SIGN IS TRAILING SEPARATE.\n"),
  )
  inspect(layout.fields[0].byte_length, content="4")
  assert_true(layout.fields[0].pic.signed)
  match decode_record(layout, bs([0xF0, 0xF0, 0xF0, 0x60])) {
    Ok(m) =>
      match m.get("R.A") {
        Some(Decimal(d)) => {
          assert_eq(d.coefficient, 0L)
          assert_true(d.negative)
        }
        _ => fail("zoned SEPARATE must decode -0")
      }
    Err(e) => fail("zoned SEPARATE must decode: \{e.to_display()}")
  }
}
