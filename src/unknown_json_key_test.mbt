// CB-33（2026-11-30 第三十七轮）：`encode` 把**认不出的键**静默丢掉。
//
// 现象：`parse_jsonl_row` 只挡「键名歧义」，认不出的键走宽容分支。而 encode
// 是逐 `layout.fields` 取值的，多余键从头到尾没人读，于是
//
//     {"T.A":"AB","T.NOSUCHFIELD":"XX"}
//
// 里的第二项无声消失、`exit 0`，对应字节落成 `0x40`（EBCDIC 空格）——
// 一个看起来完全合法的值。README 的承诺是「绝不静默修正」。
//
// 这不是虚构的最坏情况，而是本仓自己两套命名约定撞出来的日常事故：
//   * 嵌套 OCCURS 写 `G(1).A`
//   * 组级 OCCURS 写 `G.A(1)`
// 用户按前一种直觉写组级 OCCURS 的键时，整份 JSONL 会以「字段为空」
// 的正常记录落盘。
//
// 判据分两侧：
//   1. 认不出的键 → 报错（且消息点出那个键）；
//   2. 三条**合法**的宽容路径一条都不许误伤 —— 完整路径 / 裸名 / 裸路径
//      （`{"R.A":5}` 只服务第一项）。第 2 组断言是这条修复的护栏：松紧
//      只要偏一点就会红，所以它同时锁住「别改过头」。
//
// 反证：把 `jsonl.mbt` 里那段 `if !field_paths.contains(k) && …` 删掉，
// 第一组三条全部红；把判据放宽成「只认完整路径」，第二组红。

///|
fn cb33_rows(src : String) -> String raise ParseError {
  match
    parse_jsonl_row(
      compile_layout(parse_copybook("01 R.\n  05 A PIC X(2).\n")),
      src,
    ) {
    Err(e) => "ERR: \{e}"
    Ok(_) => "OK"
  }
}

///|
test "CB-33: an unknown field key is rejected, and the message names it" {
  let msg = cb33_rows("{\"R.A\":\"AB\",\"R.NOSUCHFIELD\":\"XX\"}")
  assert_true(msg.has_prefix("ERR:"))
  assert_true(msg.contains("R.NOSUCHFIELD"))
}

///|
test "CB-33: a typo'd OCCURS key is rejected instead of silently dropped" {
  // 组级 OCCURS 展开成 `G.A(1)`；用户若按嵌套 OCCURS 的直觉写 `G(1).A`，
  // 旧实现把它当成不认识的键丢掉，记录里对应字节静默变成 0x40。
  let layout = compile_layout(
    parse_copybook("01 T.\n  05 G OCCURS 2 TIMES.\n    10 A PIC X(2).\n"),
  )
  match parse_jsonl_row(layout, "{\"T.G(1).A\":\"AB\",\"T.G(2).A\":\"CD\"}") {
    Ok(_) => fail("an unrecognised key must not be accepted silently")
    Err(e) => {
      assert_true(e.to_display().contains("T.G(1).A"))
      assert_true(e.to_display().contains("OCCURS"))
    }
  }
}

///|
test "CB-33: the three documented tolerant key forms still work" {
  // 完整路径
  assert_eq(cb33_rows("{\"R.A\":\"AB\"}"), "OK")
  // 裸名
  assert_eq(cb33_rows("{\"A\":\"AB\"}"), "OK")
  // 裸路径（只服务第一项）—— 只有 OCCURS 才谈得上
  let occ = compile_layout(parse_copybook("01 R.\n  05 A PIC 9 OCCURS 3.\n"))
  match parse_jsonl_row(occ, "{\"R.A\":5}") {
    Ok(_) => ()
    Err(e) => fail("bare path must stay accepted, got \{e}")
  }
}

///|
test "CB-33: reserved __ keys are still validated by their own rules" {
  // 这条只锁「新增的普通键判据没有把 __ 键卷进来」（__ 键由白名单单独管）
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC 9.\n"))
  match
    parse_jsonl_row(layout, "{\"R.A\":5,\"__nibbles\":{\"R.A\":{\"sign\":15}}}") {
    Ok(_) => ()
    Err(e) => fail("documented reserved key must stay accepted, got \{e}")
  }
  match parse_jsonl_row(layout, "{\"R.A\":5,\"__nibble\":{}}") {
    Ok(_) => fail("unknown reserved key must still be rejected")
    Err(e) => assert_true(e.to_display().contains("__nibble"))
  }
}

///|
test "CB-33: a bare name that is ambiguous is still reported as ambiguous" {
  // 别把「歧义」这条既有判据吃掉：歧义优先于「认不出」
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 G1.\n    10 A PIC X(1).\n  05 G2.\n    10 A PIC X(1).\n",
    ),
  )
  match parse_jsonl_row(layout, "{\"A\":\"X\"}") {
    Ok(_) => fail("ambiguous bare name must be rejected")
    Err(e) => {
      assert_true(e.to_display().contains("ambiguous"))
      assert_true(e.to_display().contains("R.G1.A"))
    }
  }
}
