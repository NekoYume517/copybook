// CB-B11（2026-11-10 审计）→ 2026-12-10 第二轮语义修正：level-77 的归属。
//
// ## 历史
//
// 更早的实现只按 `level > parent_level` 判子树，`01 R. 05 G. 77 C` 里 77
// 自然成了 `05 G` 的子项，布局出现 COBOL 里不存在的路径 `R.G.C`。
// 2026-11-10 的修复选择「报错」而不是「当作兄弟」，理由是「意图无法判定」。
//
// ## 现在的判据（IBM 规范优先）
//
// IBM Enterprise COBOL：level-77 是**独立项**（stand-alone item），不参与
// 层级号建树、不从属于任何前驱组。`01` 之后出现 `77` 是**合法**的独立项
// 声明，不是「组内项」，因此不应报错。
//
// 本实现的布局模型：每个 `01` / `77` 顶层项都从**同一存储起点 0** 开始
// （与「多个 01 = 隐式重定义」同一手法），记录长度取各顶层项最大值。
// 因此 77 无论写在 01 之前还是之后，都落在 offset 0，且**不撑大** 01 记录
// （除非它本身更长）。这样 77 的布局与书写顺序无关。
//
// 顶层单独的 77（`77 WS-FLAG PIC X(1).`）行为不变。

///|
fn l77_err(cb : String) -> String {
  try {
    let _ = compile_layout(parse_copybook(cb))
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
}

///|
fn l77_paths(l : RecordLayout) -> String {
  let parts : Array[String] = []
  for f in l.all_fields {
    parts.push(f.path)
  }
  parts.join(",")
}

///|
test "CB-B11: 组内出现的 77 被当作独立顶层项（不再报错）" {
  let l = compile_layout(
    parse_copybook("01 R.\n    05 G.\n    77 C PIC X(1).\n"),
  )
  // 顶层独立项路径是 `C`，不是 COBOL 里不存在的 `R.G.C`
  assert_true(l77_paths(l).contains("C"))
  assert_true(!l77_paths(l).contains("R.G.C"))
}

///|
test "CB-B11: 77 直接跟在 01 之后同样合法" {
  let l = compile_layout(parse_copybook("01 R.\n    77 A PIC X(1).\n"))
  assert_true(l77_paths(l).contains("A"))
  assert_true(!l77_paths(l).contains("R.A"))
}

///|
test "CB-B11: 77 的偏移与书写顺序无关（01 前 / 后都在 0）" {
  let before = compile_layout(
    parse_copybook("77 B PIC X(2).\n01 R.\n    05 A PIC X(3).\n"),
  )
  let after = compile_layout(
    parse_copybook("01 R.\n    05 A PIC X(3).\n77 B PIC X(2).\n"),
  )
  let b_off = before.find("B").unwrap().offset
  let a_off = after.find("B").unwrap().offset
  assert_eq(b_off, 0)
  assert_eq(a_off, 0)
  // 01 记录长度仍是 3；77 的 2 字节不撑大它。
  assert_eq(before.byte_length, 3)
  assert_eq(after.byte_length, 3)
}

///|
test "CB-B11: 单独一个 77（真正独立项）行为不变" {
  let only = compile_layout(parse_copybook("77 WS-FLAG PIC X(1).\n"))
  inspect(only.byte_length, content="1")
  inspect(only.name, content="WS-FLAG")
}
