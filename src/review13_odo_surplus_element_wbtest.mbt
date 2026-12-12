// 第十二轮评审 E4：ODO 行里**超出运行期 count 的元素值**被 encode 静默丢弃
// （exit 0，零提示，verify 还报 byte-identical）。
//
// 复现：`05 CNT PIC 9(1). 05 ITEMS OCCURS 1 TO 5 TIMES DEPENDING ON CNT
// PIC X(2). 05 TAIL PIC X(2).`，行里 CNT=2 却给了 ITEMS(1..3)：
// 旧实现按实际布局只写 ITEMS(1..2)，ITEMS(3) 从头到尾没人读，exit 0、
// `encoded 1 record(s), 7 bytes`，"EF" 消失。把 ITEMS(3) 改成 ITEMS(6)
// （超声明上界）反而 exit 1 —— 越界键被 parse_jsonl_row 拒，越运行期 count
// 的键却静默丢，两条判据不一致。
//
// 锁的是：静态布局里有、实际布局里没有的普通键必须显式报错并点名；
// 镜像方向（count 调大、缺元素补空格）是已文档化行为，不得改。

///|
fn r13_e4_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n  05 CNT PIC 9(1).\n  05 ITEMS OCCURS 1 TO 5 TIMES DEPENDING ON CNT PIC X(2).\n  05 TAIL PIC X(2).\n",
    ),
  )
}

///|
test "review13 E4: 超出运行期 count 的显式元素必须报错并点名" {
  let layout = r13_e4_layout()
  let line = "{\"R.CNT\":2,\"R.ITEMS(1)\":\"AB\",\"R.ITEMS(2)\":\"CD\",\"R.ITEMS(3)\":\"EF\",\"R.TAIL\":\"XY\"}"
  let row = parse_jsonl_row(layout, line).unwrap()
  match encode_record(layout, row) {
    Ok(b) =>
      fail(
        "ITEMS(3) is outside runtime count 2 and must be refused, got \{b.length()} bytes (value silently dropped)",
      )
    Err(e) => {
      let msg = e.to_display()
      assert_true(msg.contains("R.ITEMS(3)"))
      assert_true(msg.contains("count 2"))
    }
  }
  match encode_records(layout, [row]) {
    Ok(_) => fail("encode_records must reject the same surplus ODO element")
    Err(e) => {
      let msg = e.to_display()
      assert_true(msg.contains("R.ITEMS(3)"))
      assert_true(msg.contains("count 2"))
    }
  }
  // 反向对照 1：超声明上界的键（ITEMS(6)）由解析层拒绝。
  let beyond = "{\"R.CNT\":2,\"R.ITEMS(6)\":\"EF\"}"
  match parse_jsonl_row(layout, beyond) {
    Ok(_) =>
      fail(
        "R.ITEMS(6) is beyond the declared 1 TO 5 bound and must be rejected",
      )
    Err(e) => assert_true(e.to_display().contains("R.ITEMS(6)"))
  }
  // 反向对照 2：count 调大、缺元素仍按未赋值存储写空格（已文档化的镜像方向）。
  let short = "{\"R.CNT\":3,\"R.ITEMS(1)\":\"AB\",\"R.ITEMS(2)\":\"CD\",\"R.TAIL\":\"XY\"}"
  let short_row = parse_jsonl_row(layout, short).unwrap()
  let out = match encode_record(layout, short_row) {
    Ok(b) => b
    Err(e) =>
      fail(
        "missing elements for a larger count are documented unassigned storage: \{e.to_display()}",
      )
  }
  // CNT(1) + ITEMS(1..3)(6) + TAIL(2) = 9；ITEMS(3) 在 5..7，两字节都是 0x40。
  assert_eq(out.length(), 9)
  assert_eq(out[5].to_int(), 0x40)
  assert_eq(out[6].to_int(), 0x40)
}
