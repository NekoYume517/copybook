// 第九轮评审（2026-12-12）：`layout` 报告的标题行在长记录名下粘连。
//
// ## 缺陷形态
//
// `render_layout` 的标题行是「`RECORD: ` + 名字 + 补空格到第 49 列 + `LENGTH: `」，
// 补空格用 `for i = name_end; i < 49`。记录名一到 49 列，循环一次都不跑，
// 于是两个字段直接粘在一起：
//
//   RECORD: A-VERY-LONG-RECORD-NAME-THAT-EXCEEDS-FORTY-COLUMNSLENGTH: 4 bytes
//
// 输出不再是「`RECORD:` 与 `LENGTH:` 两个字段」的形状：按 `LENGTH: ` 分割、
// 或用眼睛看，都读不出来。真实的 COBOL copybook 里 41 字符以上的 01 级名字
// 很常见（`RPT-CUSTOMER-MONTHLY-BALANCE-EXTRACT-RECORD` 就 43 字符）。
//
// 修法只影响 name_end ≥ 48 的那一段：短名那一行**逐字符不变**，`API.md`
// 的样例输出不受影响（下面有一条专门锁这个）。
//
// 反证：把 `output.mbt` 的 `length_col` 改回常量 49，第一条立刻红。

///|
test "review9: 长记录名的标题行不粘连" {
  let layout = compile_layout(
    parse_copybook(
      "01  A-VERY-LONG-RECORD-NAME-THAT-EXCEEDS-FORTY-COLUMNS.\n    05  F PIC X(4).\n",
    ),
  )
  let out = render_layout(layout)
  let head = out.split("\n").collect()[0].to_owned()
  assert_true(head.contains("COLUMNS LENGTH: 4 bytes"))
  assert_false(head.contains("COLUMNSLENGTH"))
}

///|
test "review9: 短记录名的标题行与 API.md 样例逐字符一致" {
  let layout = compile_layout(
    parse_copybook("01  CUSTOMER-RECORD.\n    05  CUST-ID PIC 9(8).\n"),
  )
  let head = render_layout(layout).split("\n").collect()[0].to_owned()
  // 名字 15 字符，从第 8 列起 → 补到第 49 列
  inspect(
    head,
    content="RECORD: CUSTOMER-RECORD                          LENGTH: 8 bytes",
  )
}
