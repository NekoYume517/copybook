// review16 L4（layout 域）：ODO 计数越界消息把**表项**的行号挂在对象名后面。
//
// ## 缺陷形态
//
// layout.mbt 的计数区间检查用 `spec.line` —— `spec` 是**含 ODO 的表项**，
// 而消息打印的是**对象名**：
//
//     OCCURS DEPENDING ON 'R.G.T' has runtime count 9, outside the declared
//     range 0 TO 3 (object 'CNT', line 4)
//
// 对象 `R.CNT` 在第 2 行、表项在第 4 行时，用户按 "line 4" 回 copybook 只会
// 看到 `10 T OCCURS ... DEPENDING ON CNT.` —— 那行没有对象，只有引用。
//
// ## 修法
//
// 在 compile 期按名字/路径在 `specs` 扁平表里找到对象那条 `FieldSpec.line`；
// 找不到时退回表项的行号，但把措辞改成 `table item on line N` —— 报告不再
// 声称那是对象的行。

///|
fn l4_src() -> String {
  "01  R.\n    05  CNT  PIC 9(1).\n    05  G.\n        10  T  OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n            15  V  PIC X(1).\n"
}

///|
fn l4_compile(
  specs : Array[FieldSpec],
  count : Int32,
) -> Result[RecordLayout, ParseError] {
  Ok(compile_layout_with_counts_mode(specs, Map([("r.g.t", count)]), Hfp)) catch {
    e => Err(e)
  }
}

///|
test "review16 L4: the out-of-range message names the object's own line" {
  let specs = parse_copybook(l4_src())
  // 前提自检：对象在第 2 行、表项在第 4 行（相隔 2 行，两个数字不会撞车）
  inspect(specs[0].children[0].line, content="2")
  inspect(specs[0].children[1].children[0].line, content="4")
  match l4_compile(specs, 9) {
    Err(e) => {
      let msg = e.to_display()
      // 消息里的行号必须是对象的行（2），不是表项的（4）
      assert_true(msg.contains("line 2"))
      assert_false(msg.contains("line 4"))
      // 其余契约不变：点名对象（parser 归一成完整路径）、区间、实际计数
      assert_true(msg.contains("'R.CNT'"))
      assert_true(msg.contains("0 TO 3"))
      assert_true(msg.contains("runtime count 9"))
    }
    Ok(_) => fail("count 9 is outside 0 TO 3 and must be rejected")
  }
}

///|
test "review16 L4: an object that is not in the specs falls back to the table item" {
  // 手建 spec 可以写出「DEPENDING ON 一个不存在的对象」：此时行号只能是表项
  // 自己的，但措辞必须说明那是表项，不能假装是对象的行。
  let specs = parse_copybook(l4_src())
  let hdr = specs[0].children[0]
  let g = specs[0].children[1]
  let t = g.children[0]
  let retargeted = { ..t, occurs_depending_on: Some("NOPE"), }
  let root = { ..specs[0], children: [hdr, { ..g, children: [retargeted], }], }
  match l4_compile([root], 9) {
    Err(e) => {
      let msg = e.to_display()
      // 措辞必须说明那是**表项**的行，不能冒充对象的行
      assert_true(msg.contains("table item on line 4"))
      assert_true(msg.contains("'NOPE'"))
    }
    Ok(_) => fail("count 9 is outside 0 TO 3 and must be rejected")
  }
}

///|
test "review16 L4: in-range counts still compile without touching the message" {
  // 反向锁：合法计数一个错都不许报（消息改动不能把闸门挪到热路径上）
  let specs = parse_copybook(l4_src())
  match l4_compile(specs, 2) {
    Ok(layout) => assert_eq(layout.byte_length, 3)
    Err(e) => fail("count 2 is in range: \{e.to_display()}")
  }
}
