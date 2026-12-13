// 第十二轮评审 P2：`OCCURS ... DEPENDING ON` 缺目标名时整条 ODO 声明
// 被静默丢弃，退化成定长 OCCURS。
//
// ## 缺陷形态（修复前）
//
//     01  R.
//         05  CNT PIC 9(1).
//         05  A PIC X(3) OCCURS 5 TIMES DEPENDING ON.
//
// 旧实现 `match p.ident_here() { Some(s) => ... None => () }` 直接放过，
// exit 0、stderr 空、按定长展开 5 个元素，连 ODO NOTE 都不印 ——
// 用户写了一个变长表，编译器却当成定长表静默接受。补上 `CNT` 才会印
// NOTE。期望在解析期报 SyntaxError（带行列），与 REDEFINES 缺目标名、
// OCCURS 缺次数同一口径。

///|
fn r13_odo_error(src : String) -> String {
  try {
    let _ = parse_copybook(src)
    "<无错误>"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "<无错误>"
  }
}

///|
test "review13 P2: DEPENDING ON 缺目标名必须报语法错误（带行列）" {
  // 锁：DEPENDING ON 缺目标名必须报带行列的 SyntaxError。
  let msg = r13_odo_error(
    "01  R.\n    05  CNT PIC 9(1).\n    05  A PIC X(3) OCCURS 5 TIMES DEPENDING ON.\n",
  )
  inspect(msg.contains("<无错误>"), content="false")
  inspect(msg.contains("DEPENDING ON"), content="true")
  inspect(msg.contains("缺少目标字段名"), content="true")
  // 位置必须指向第 3 行（不是 0:0）
  inspect(msg.has_prefix("3:"), content="true")
}

///|
test "review13 P2: DEPENDING ON 带目标名仍然正常记录（回归）" {
  // 锁：带 CNT 的合法 ODO 仍记录目标名与上界。
  let specs = parse_copybook(
    "01  R.\n    05  CNT PIC 9(1).\n    05  A PIC X(3) OCCURS 5 TIMES DEPENDING ON CNT.\n",
  )
  // PA6（第十五轮评审）：目标名解析成唯一完整路径写回（原为裸名 `CNT`）
  inspect(specs[0].children[1].occurs_depending_on, content="Some(R.CNT)")
  inspect(specs[0].children[1].occurs, content="5")
}
