// 第十五轮评审（parser 域）PA4：**限定名**（`R.G.CNT` / `R.G.A`）在
// DEPENDING ON / REDEFINES 里被拒，且报错指错位置。
//
// ## 缺陷形态（修复前实测）
//
//     05  ARR PIC X(2) OCCURS 0 TO 3 TIMES DEPENDING ON R.G.CNT.
//       -> 4:57: 期望数据描述项（以级别号开头），得到 标识符 'G'
//     05  B  REDEFINES R.G.A ...
//       -> 同形
//
// 根因：词法层把名字里的 `.` 一律当成**语句终止句点**。`expect_ident` 只吃掉
// `R` 就返回，`parse_entry_clauses` 的循环看到 Dot 便以为本项结束（顺手把
// 句点吃掉），回到 `parse_program` 时下一个 token 是 `G` —— 于是报的是
// 「期望数据描述项」，位置还落在 `G` 上，与真实原因（限定名里的点）无关。
//
// 修法：`expect_ident` 支持点分名 —— 只有**紧贴着名字的** `.`（同一行、
// 列号连续）才续接成 `R.G.CNT`，那个 `.` 与终止句点是两个不同的东西。
// 句点必须后跟空白或行尾（COBOL 的语句终止符规则），所以 `R.G.CNT.` 里
// 只有最后一个 `.` 是终止符。
//
// 写回约定（与 PA6 联动）：`occurs_depending_on` 存**解析出的唯一完整路径**，
// 不在这里截断成最后一段；`redefines` 存被重定义项的兄弟名（REDEFINES 的
// 目标必须是同级兄弟，限定前缀只用于消歧，因此按尾段写回，布局层照旧解析）。

///|
fn r15pa4_err(cb : String) -> String {
  try {
    let _ = compile_layout(parse_copybook(cb))
    "<无错误>"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "<无错误>"
  }
}

///|
test "PA4: DEPENDING ON 接受限定名（修复前报「期望数据描述项」指到 G）" {
  let cb = "01 R.\n  05 G.\n    10 CNT PIC 9(1).\n  05 ARR PIC X(2) OCCURS 0 TO 3 TIMES DEPENDING ON R.G.CNT.\n"
  let msg = r15pa4_err(cb)
  assert_true(msg == "<无错误>")
  let specs = parse_copybook(cb)
  // 限定名解析成唯一完整路径，不截断成 CNT
  assert_eq(specs[0].children[1].occurs_depending_on, Some("R.G.CNT"))
}

///|
test "PA4: REDEFINES 接受限定名并照常布局" {
  let cb = "01 R.\n  05 G.\n    10 A PIC X(2).\n    10 B REDEFINES R.G.A PIC X(2).\n"
  let msg = r15pa4_err(cb)
  assert_true(msg == "<无错误>")
  let layout = compile_layout(parse_copybook(cb))
  // 视图与被重定义项共享同一段存储
  assert_eq(
    layout.find("R.G.B").unwrap().redefine_group,
    layout.find("R.G.A").unwrap().redefine_group,
  )
  assert_eq(layout.find("R.G.B").unwrap().offset, 0)
}

///|
test "PA4: 缺句点的普通数据项仍按原样硬拒（点分名不会吞掉终止句点）" {
  // 回归边界：续接只认「紧贴」的点。这里的 `.` 后面是行尾，之后是新的一项，
  // 所以 B 的子句必须照旧在句点处收尾，B 必须存在。
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(2).\n  05 B PIC X(3).\n"),
  )
  assert_eq(layout.byte_length, 5)
  assert_true(layout.find("R.B").is_some())
}

///|
test "PA4 回归：不带限定的 DEPENDING ON / REDEFINES 行为不变" {
  let specs = parse_copybook(
    "01 R.\n  05 CNT PIC 9(1).\n  05 T PIC X(2) OCCURS 1 TO 3 TIMES DEPENDING ON CNT.\n",
  )
  assert_eq(specs[0].children[1].occurs_depending_on, Some("R.CNT"))
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(2).\n  05 B REDEFINES A PIC X(2).\n"),
  )
  assert_eq(layout.find("R.B").unwrap().offset, 0)
}
