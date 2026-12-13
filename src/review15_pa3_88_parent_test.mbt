// 第十五轮评审（parser 域）PA3：level-88 的 `parent` 指向无关字段 —— 跨组、
// 跨 01，甚至空串。
//
// ## 缺陷形态（修复前实测）
//
//     01  R.
//         05  A PIC X(1).
//         05  G.
//             88  GF VALUE 'Y'.
//             10  B PIC X(1).
//
// `parent = ['A']`（应为 `G`，更准确地说是 `R.G`）；把 88 放在 01 之后
// （`01 R. / 88 RF VALUE 'X'. / 05 A ...`）得到**空串**；跨 01 时指到另一条
// 记录里的字段。
//
// 根因：`parse_program` 里只有一个 `last_elementary: String`，而且只在
// `entry.pic is Some(_)`（基本项）时更新 —— 于是
//   - 紧邻前一项是**组项**时，parent 留在上一个基本项上（跨组）；
//   - 组项 / 01 都不重置它（跨 01）；
//   - 第一个 88 之前没有任何基本项时，仍是初始空串。
//
// IBM「level-88」：条件名从属于**紧邻的前一个数据描述项**，那一项可以是组项。
// 修法：parent 改成「紧邻前一项的完整路径」（保留层级栈，组项也登记名字），
// 遇到 01 / 同级项时自然回退，不复用只跟踪基本项的短路径。

///|
test "PA3: 88 紧跟在组项后面时 parent 是组项路径（修复前指到别组的 A）" {
  let conds = parse_copybook_conditions(
    "01 R.\n  05 A PIC X(1).\n  05 G.\n    88 GF VALUE 'Y'.\n    10 B PIC X(1).\n",
  )
  assert_eq(conds.length(), 1)
  assert_eq(conds[0].parent, "R.G")
}

///|
test "PA3: 88 紧跟在 01 组项后面时 parent 是该 01（修复前是空串）" {
  let conds = parse_copybook_conditions(
    "01 R.\n  88 RF VALUE 'X'.\n  05 A PIC X(1).\n",
  )
  assert_eq(conds.length(), 1)
  assert_eq(conds[0].parent, "R")
}

///|
test "PA3: 跨 01 时 parent 不指到另一条记录的字段" {
  let conds = parse_copybook_conditions(
    "01 R1.\n  05 A PIC X(1).\n01 R2.\n  05 B PIC X(1).\n  88 BF VALUE 'Y'.\n",
  )
  assert_eq(conds.length(), 1)
  assert_eq(conds[0].parent, "R2.B")
}

///|
test "PA3: 88 紧跟在基本项后面时 parent 是该基本项的完整路径" {
  let conds = parse_copybook_conditions(
    "01 R.\n  05 G.\n    10 A PIC X(1).\n    88 AF VALUE 'Y'.\n",
  )
  assert_eq(conds[0].parent, "R.G.A")
}

///|
test "PA3: 组结束后兄弟组里的 88 不回退到前一组" {
  let conds = parse_copybook_conditions(
    "01 R.\n  05 G1.\n    10 A PIC X(1).\n  05 G2.\n    88 GF VALUE 'X'.\n    10 B PIC X(1).\n",
  )
  assert_eq(conds[0].parent, "R.G2")
}

///|
test "PA3: 同一字段下多个 88 共享同一个 parent" {
  let conds = parse_copybook_conditions(
    "01 R.\n  05 G.\n    88 P VALUE 'P'.\n    88 Q VALUE 'Q'.\n    10 A PIC X(1).\n",
  )
  assert_eq(conds.length(), 2)
  assert_eq(conds[0].parent, "R.G")
  assert_eq(conds[1].parent, "R.G")
}

///|
test "PA3 回归：88 不改变布局与记录长度（不占存储）" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 G.\n    88 GF VALUE 'Y'.\n    10 B PIC X(2).\n"),
  )
  assert_eq(layout.byte_length, 2)
  assert_true(layout.find("R.G.B").is_some())
}
