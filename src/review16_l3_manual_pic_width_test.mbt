// review16 L3（layout 域）：手建 `PicClause` 的宽度只读 `storage_digits`，
// `digits` 完全不参与；A/X/编辑型还绕过了宽度域检查。
//
// ## 缺陷形态（全部 `pub(all)` 公开结构体，手建是项目承认的用法）
//
//   1. `{category: Numeric, digits: 5, storage_digits: 0, usage: Display}`
//      → 接受，`byte_length = 0`，报告印 `9(5) DISPLAY` 却占 0 字节；
//      `usage: Comp3` → 1 字节（按 5 位应是 3）。
//      `digits` 只是**整数位**，`storage_digits` 才是存储宽度 —— 但两者必须
//      自洽，否则「PIC 说 5 位、布局说 0 字节」就是一份自相矛盾的布局。
//   2. `{category: Alphanumeric, digits: -1}` → 接受，`byte_length = -1`；
//      同一个函数里 Numeric 的负宽度却报 `InvalidLayout`。
//
// ## 修法
//
//   (a) Numeric 分支补自洽判据：`storage_digits` 必须等于「按 digits/scale
//       推导的存储位数」（有 V 小数位时 = digits + scale；前导/尾随 P 走
//       上下界），不自洽就 `InvalidLayout` 并点名期望值（消息里给
//       digits/scale/storage_digits 三个数）。
//   (b) Alphanumeric / Alphabetic / Edited / National 一律走 `checked_pic_width`
//       （负宽度与 Int32 溢出必须拒）。
//
// **parser 路径恒自洽**（`parser.mbt` 按同一套规则算这三个数），所以这里只锁
// 手建 `PicClause` 的入口行为，合法手建布局照旧。

///|
fn l3_pic(
  category : PicCategory,
  digits : Int32,
  scale : Int32,
  storage_digits : Int32,
  usage : Usage,
) -> PicClause {
  {
    category,
    digits,
    scale,
    storage_digits,
    signed: false,
    usage,
    sign_separate: false,
    sign_leading: false,
    justified_right: false,
    blank_when_zero: false,
    pic_text: "",
  }
}

///|
fn l3_compile(
  pic : PicClause,
) -> Result[RecordLayout, ParseError] raise ParseError {
  let specs = parse_copybook("01 R.\n  05 A PIC X(2).\n")
  let leaf = specs[0].children[0]
  let root = { ..specs[0], children: [{ ..leaf, pic: Some(pic), }], }
  Ok(compile_layout([root])) catch {
    e => Err(e)
  }
}

///|
test "review16 L3: Numeric PIC with zero storage digits is rejected (Display)" {
  let pic = l3_pic(Numeric, 5, 0, 0, Display)
  match l3_compile(pic) {
    Err(e) => {
      let msg = e.to_display()
      // 三个数都要在消息里：digits / scale / storage_digits
      assert_true(msg.contains("digits 5"))
      assert_true(msg.contains("scale 0"))
      assert_true(msg.contains("storage_digits 0"))
      // 期望值必须点名：5 位数字 → 5 字节 zoned
      assert_true(msg.contains("expected 5"))
    }
    Ok(layout) =>
      fail("0-byte numeric must be rejected, got \{layout.byte_length}")
  }
}

///|
test "review16 L3: Numeric PIC with zero storage digits is rejected (COMP-3)" {
  // 同一份畸形 pic 换成 COMP-3 也不能只算 1 字节
  let pic = l3_pic(Numeric, 5, 0, 0, Comp3)
  match l3_compile(pic) {
    Err(e) => {
      let msg = e.to_display()
      assert_true(msg.contains("storage_digits 0"))
      assert_true(msg.contains("expected 5"))
    }
    Ok(layout) =>
      fail(
        "COMP-3 with 0 storage digits must be rejected, got \{layout.byte_length}",
      )
  }
}

///|
test "review16 L3: Numeric PIC with a V scale must carry digits + scale" {
  // 9(3)V99 的存储宽度是 5：storage_digits 写错必须被抓
  match l3_compile(l3_pic(Numeric, 3, 2, 3, Display)) {
    Err(e) => assert_true(e.to_display().contains("expected 5"))
    Ok(_) => fail("storage_digits 3 with scale 2 must be rejected")
  }
  match l3_compile(l3_pic(Numeric, 3, 2, 5, Display)) {
    Ok(layout) => assert_eq(layout.byte_length, 5)
    Err(e) => fail("legal 9(3)V99 must compile: \{e.to_display()}")
  }
}

///|
test "review16 L3: leading/trailing P bounds are enforced" {
  // 尾随 P：全部数字位都在系数里 → storage 不得少于 digits
  match l3_compile(l3_pic(Numeric, 3, -2, 1, Display)) {
    Err(e) => assert_true(e.to_display().contains("at least 3"))
    Ok(_) =>
      fail("trailing-P with fewer storage digits than digits must be rejected")
  }
  // 前导 P：digits 为 0，storage 落在 1..scale 之间
  match l3_compile(l3_pic(Numeric, 0, 4, 6, Display)) {
    Err(e) => assert_true(e.to_display().contains("1..4"))
    Ok(_) => fail("leading-P with storage > scale must be rejected")
  }
  // 合法的前导 P（PP9(2)）：digits 0 / scale 4 / storage 2
  match l3_compile(l3_pic(Numeric, 0, 4, 2, Display)) {
    Ok(layout) => assert_eq(layout.byte_length, 2)
    Err(e) => fail("legal PP9(2) must compile: \{e.to_display()}")
  }
}

///|
test "review16 L3: Alphanumeric with a negative width is rejected" {
  match l3_compile(l3_pic(Alphanumeric, -1, 0, -1, Display)) {
    Err(e) => assert_true(e.to_display().contains("width"))
    Ok(layout) =>
      fail(
        "negative character width must be rejected, got \{layout.byte_length}",
      )
  }
  match l3_compile(l3_pic(Alphabetic, -3, 0, -3, Display)) {
    Err(e) => assert_true(e.to_display().contains("width"))
    Ok(layout) =>
      fail(
        "negative alphabetic width must be rejected, got \{layout.byte_length}",
      )
  }
}

///|
test "review16 L3: legal hand-made PICs still compile to the documented widths" {
  // Numeric Display 5 位 → 5 字节
  match l3_compile(l3_pic(Numeric, 5, 0, 5, Display)) {
    Ok(layout) => assert_eq(layout.byte_length, 5)
    Err(e) => fail("legal 9(5) must compile: \{e.to_display()}")
  }
  // Numeric COMP-3 5 位 → ceil((5+1)/2) = 3 字节（正是缺陷报告里"应 3"的那个数）
  match l3_compile(l3_pic(Numeric, 5, 0, 5, Comp3)) {
    Ok(layout) => assert_eq(layout.byte_length, 3)
    Err(e) => fail("legal 9(5) COMP-3 must compile: \{e.to_display()}")
  }
  // 字符类照旧
  match l3_compile(l3_pic(Alphanumeric, 3, 0, 3, Display)) {
    Ok(layout) => assert_eq(layout.byte_length, 3)
    Err(e) => fail("legal X(3) must compile: \{e.to_display()}")
  }
  // NATIONAL 是 2n 字节
  match l3_compile(l3_pic(National, 2, 0, 2, Display)) {
    Ok(layout) => assert_eq(layout.byte_length, 4)
    Err(e) => fail("legal N(2) must compile: \{e.to_display()}")
  }
  // COMP-1 / COMP-2 的 digits/storage 是哨兵（全 0），不得被自洽判据误杀
  match l3_compile(l3_pic(Numeric, 0, 0, 0, Comp1)) {
    Ok(layout) => assert_eq(layout.byte_length, 4)
    Err(e) => fail("COMP-1 sentinel pic must compile: \{e.to_display()}")
  }
  match l3_compile(l3_pic(Numeric, 0, 0, 0, Comp2)) {
    Ok(layout) => assert_eq(layout.byte_length, 8)
    Err(e) => fail("COMP-2 sentinel pic must compile: \{e.to_display()}")
  }
}
