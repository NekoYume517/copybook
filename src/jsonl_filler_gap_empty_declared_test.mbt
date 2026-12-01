// CB-20-3（2026-11-28）：空几何 `[]` 是**显式未赋值**，缺键才是**数据缺失**。
//
// API.md §6 的判据表把这两种写法列为同一条契约：
//
//   | `"__tail_gap":[]`（+ `"__tail_hex":""`）或
//     `"__filler_gap":[]`（+ `"__filler_hex":""`） | 正常编码，那几字节写成
//     未赋值存储 `0x40` | 显式未赋值 |
//
// 但 FILLER 一侧的 `filler_snapshot_complete` 把「一个静态 FILLER 洞都不覆盖」
// 一律当成**被截断的几何**，于是这条唯一能表达「未赋值 0x40」的写法在 FILLER
// 洞上被拒（`__tail_gap:[]` 却放行）。两份输入在 API.md 里是同一条契约，代码
// 却给出相反的结论 —— 这里的断言就是那条契约本身。
//
// 注意与非空截断形态的区别：`jsonl_filler_gap_complete_test.mbt` 锁定
// 「非空几何漏掉另一个静态洞必须报错」，本文件的空数组是**声明**，不是漏。
// 两者必须同时成立，否则「显式未赋值」没有任何写法能表达。

///|
fn cb20c_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(2).\n  05 FILLER PIC X(2).\n  05 B PIC X(2).\n",
    ),
  )
}

///|
test "CB-20-3: 空 __filler_gap + 空 __filler_hex 按未赋值 0x40 编码" {
  let layout = cb20c_layout()
  let row = parse_jsonl_row(
    layout, "{\"R.A\":\"AB\",\"R.B\":\"EF\",\"__filler_gap\":[],\"__filler_hex\":\"\"}",
  ).unwrap()
  match encode_record(layout, row) {
    Err(e) =>
      fail(
        "空 __filler_gap 是显式未赋值（API.md §6），必须能编码: \{e.to_display()}",
      )
    Ok(b) => assert_eq(b, b"\xC1\xC2\x40\x40\xC5\xC6")
  }
}

///|
test "CB-20-3: 全 FILLER 布局的空几何同样按 0x40 编码" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 FILLER PIC X(4).\n"))
  let row = parse_jsonl_row(
    layout, "{\"__filler_gap\":[],\"__filler_hex\":\"\"}",
  ).unwrap()
  match encode_record(layout, row) {
    Err(e) =>
      fail(
        "全 FILLER 布局的空几何是显式未赋值，必须能编码: \{e.to_display()}",
      )
    Ok(b) => assert_eq(b, b"\x40\x40\x40\x40")
  }
}

///|
test "CB-20-3: 非空几何仍不许漏掉静态 FILLER 洞（不因空几何放宽而失守）" {
  let layout = cb20c_layout()
  // 只声明后半段 [a part]，漏掉 [2,4) 的静态洞 → 仍是截断，必须报错。
  let row = parse_jsonl_row(
    layout, "{\"R.A\":\"AB\",\"R.B\":\"EF\",\"__filler_gap\":[[3,4]],\"__filler_hex\":\"c3\"}",
  ).unwrap()
  match encode_record(layout, row) {
    Ok(_) => fail("非空几何漏掉静态 FILLER 洞时不得静默补 0x40")
    Err(e) => assert_true(e.to_display().contains("__filler_gap"))
  }
}
