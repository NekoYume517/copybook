// 2026-12-10 评审（第 2 条）：**level-77 不参与记录长度**。
//
// ## 缺陷（修复前实测）
//
// ```
// 01 R.
//   05 A PIC X(4).
// 77 WS-FLAG PIC X(200).
// ```
// `layout` → `RECORD: R  LENGTH: 200 bytes`，而真实记录是 4 字节：
//
//   $ decode → decode: record too short: expected 200 bytes, got 4   (exit 1)
//
// 只要 copybook 里带一个比记录长的 77 常量，这份 copybook 就读不了任何真实
// 数据——77 的字节根本不属于这条记录。另一处同源缺陷：`record_name` 取
// `specs[0].name` 不看层级号，77 写在 01 之前时报告标题变成 77 的名字。
//
// ## 判据
//
// IBM：level-77 是 **stand-alone item**，分配在 WORKING-STORAGE，从不属于
// 文件记录。它之所以出现在本实现的布局里，是为了支持「只写 77 的 copybook」
// （`77 WS-FLAG PIC X(1).` 当作单字段布局），所以：
//   - 存在 level-01 时，记录长度**只由 01 决定**，77 只作为可查看的独立项；
//   - 没有任何 01 时（全 77 copybook），各 77 是彼此独立的 Working-Storage
//     项，按声明顺序连续分配（3 + 5 = 8 字节），不是互相覆盖后取最大值；
//   - 报告标题取**第一个 level-01** 的名字，没有 01 时退回第一个顶层项。
//
// 77 与 01 都从存储起点 0 开始这条不变（与「多个 01 = 隐式重定义」同一手法）。

///|
fn l77rl_compile(src : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(src))
}

///|
test "77 比 01 长时不撑大记录长度，4 字节记录能正常解码" {
  let layout = l77rl_compile(
    "01 R.\n  05 A PIC X(4).\n77 WS-FLAG PIC X(200).\n",
  )
  assert_eq(layout.byte_length, 4)
  // 77 自己仍然可查（布局报告/程序化查询都能看到它）
  assert_eq(layout.find("WS-FLAG").unwrap().byte_length, 200)
  assert_eq(layout.find("WS-FLAG").unwrap().offset, 0)
  // 真实 4 字节记录（'ABCD'）必须解得出来
  let row = match decode_record(layout, b"\xC1\xC2\xC3\xC4") {
    Ok(m) => m
    Err(e) => fail("4 字节记录被 77 的长度拒绝了: " + e.to_display())
  }
  assert_eq(row.get("R.A").unwrap().to_display(), "ABCD")
}

///|
test "77 写在 01 之前时报告名仍是 01 的名字" {
  let layout = l77rl_compile("77 W PIC X(200).\n01 R.\n  05 A PIC X(4).\n")
  inspect(layout.name, content="R")
  assert_eq(layout.byte_length, 4)
}

///|
test "纯 77 copybook：各独立项顺序分配，偏移与长度不重叠" {
  let layout = l77rl_compile("77 A PIC X(3).\n77 B PIC X(5).\n")
  inspect(layout.name, content="A")
  assert_eq(layout.byte_length, 8)
  assert_eq(layout.find("A").unwrap().offset, 0)
  assert_eq(layout.find("B").unwrap().offset, 3)
}

///|
test "layout 报告不再把 77 的长度写进 RECORD LENGTH" {
  let layout = l77rl_compile(
    "01 R.\n  05 A PIC X(4).\n77 WS-FLAG PIC X(200).\n",
  )
  let text = render_layout(layout)
  assert_true(text.contains("LENGTH: 4 bytes"))
  assert_true(!text.contains("LENGTH: 200"))
}
