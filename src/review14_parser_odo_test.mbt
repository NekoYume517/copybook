// 第十四轮评审（parser 域）P2：`OCCURS ... DEPENDING ON` 的目标名不存在时
// 解析期就必须拒绝（contradiction）。
//
// ## 缺陷形态（修复前实测）
//
//     01 R.
//        05 CNT PIC 9(1).
//        05 ITEMS PIC X(2) OCCURS 1 TO 5 TIMES DEPENDING ON CNTT.
//        05 TAIL PIC X(1).
//
// `CNTT` 是 `CNT` 的拼写错误。修复前：
//   - `layout` exit 0，按**上界** 5 展开，报告里只印 CNT 与 ITEMS(1..5)；
//   - `decode` / `encode` 却走到 `layout_with_odo_counts_from_bytes`，报
//     `invalid numeric at offset 0: OCCURS DEPENDING ON object 'R.CNTT' for
//     'R.ITEMS' is not present in the layout`。
//
// 报错的偏移 0 还是**合法字段 CNT 的偏移** —— 一条自相矛盾的诊断：同一份
// copybook 上 layout 说成功、decode 说目标不存在。根因是解析期根本没校验
// DEPENDING ON 的目标名（`expect_ident` 只保证「有名字」，不保证「名字存在」）。
//
// ## 判据
//
// IBM「OCCURS clause / variable-length tables」：DEPENDING ON 的 identifier-1
// 必须是**本 copybook 里已声明的数据项**（简单名，或足以唯一确定它的限定名）。
// 找不到就是语法错误，在解析期报行列 + 缺失的名字 + 最接近的可用名字。
//
// layout / decode 侧的同族兜底消息保留：手建 `FieldSpec`（公开 API）不走
// parser，仍会从那里报出来。

///|
fn r14p_odo_err(cb : String) -> String {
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
test "P2: DEPENDING ON 的目标名拼错必须报语法错误（不再是 layout 成功 / decode 报错）" {
  let msg = r14p_odo_err(
    "01 R.\n  05 CNT PIC 9(1).\n  05 ITEMS PIC X(2) OCCURS 1 TO 5 TIMES DEPENDING ON CNTT.\n  05 TAIL PIC X(1).\n",
  )
  assert_true(msg != "<无错误>")
  // 缺失的名字与「不存在」的判断都要说出来
  assert_true(msg.contains("CNTT"))
  assert_true(msg.contains("不存在"))
  // 最接近的可用名字里必须有 CNT（正确答案）
  assert_true(msg.contains("最接近的可用名字：CNT"))
  // 位置指向 ODO 那一项的级别号（第 3 行），不是 0:0
  assert_true(msg.has_prefix("3:"))
}

///|
test "P2: 错误在解析期就报出来（不是运行期那条自相矛盾的 InvalidNumeric）" {
  let msg = r14p_odo_err(
    "01 R.\n  05 CNT PIC 9(1).\n  05 ITEMS PIC X(2) OCCURS 1 TO 5 TIMES DEPENDING ON CNTT.\n",
  )
  // 运行期那条消息（decode / encode 才有）不能再出现
  assert_true(!msg.contains("is not present in the layout"))
  // 解析期的诊断带 行:列 — 指向出错项，而不是某个偏移上的字节
  assert_true(msg.has_prefix("3:"))
  assert_true(msg.contains("'ITEMS'"))
  assert_true(msg.contains("DEPENDING ON"))
}

///|
test "P2 回归：合法的简单名目标照常解析" {
  let specs = parse_copybook(
    "01 R.\n  05 CNT PIC 9(1).\n  05 ITEMS PIC X(2) OCCURS 1 TO 5 TIMES DEPENDING ON CNT.\n",
  )
  // PA6（第十五轮评审）：目标名解析成唯一完整路径写回（原为裸名 "CNT"）
  assert_eq(specs[0].children[1].occurs_depending_on, Some("R.CNT"))
}

///|
test "P2 回归：目标在另一层组里（名字仍存在）照常解析" {
  let specs = parse_copybook(
    "01 R.\n  05 HDR.\n    10 CNT PIC 9(1).\n  05 ITEMS PIC X(2) OCCURS 1 TO 5 TIMES DEPENDING ON CNT.\n",
  )
  // PA6：跨组的计数项同样写回完整路径
  assert_eq(specs[0].children[1].occurs_depending_on, Some("R.HDR.CNT"))
}

///|
test "P2 回归：无 OCCURS DEPENDING ON 的 copybook 完全不受影响" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(2) OCCURS 3 TIMES.\n  05 B PIC 9(1).\n"),
  )
  assert_eq(layout.byte_length, 7)
}
