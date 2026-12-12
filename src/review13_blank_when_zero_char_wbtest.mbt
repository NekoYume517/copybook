// 第十二轮评审 P4：`BLANK WHEN ZERO` 写在字符项（X/A/N）上被接受且永不生效。
//
// ## 缺陷形态（修复前）
//
//     01 R.
//        05 A PIC X(3) BLANK WHEN ZERO.
//     → exit 0、零提示、LENGTH 3
//
// 标志存进 PicClause.blank_when_zero，但只有 zoned 路径消费它，字符项
// 恒 no-op。同子句写在组项上已经会被拒；期望字符类基本项上也在解析期
// 拒绝（与 SIGN on char、JUSTIFIED on numeric 同口径）。
//
// 注意：编辑型与 COMP 族上的 no-op 是 SCOPE.md 已声明的限制，本测试
// 只锁字符项，不动那两类。

///|
fn r13_bwz_error(src : String) -> String {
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
test "review13 P4: PIC X 上的 BLANK WHEN ZERO 必须被拒" {
  // 锁：PIC X 上的 BLANK WHEN ZERO 解析期拒绝。
  let msg = r13_bwz_error("01 R.\n    05 A PIC X(3) BLANK WHEN ZERO.\n")
  inspect(msg.contains("<无错误>"), content="false")
  inspect(msg.contains("BLANK WHEN ZERO"), content="true")
  inspect(msg.contains("字符项"), content="true")
}

///|
test "review13 P4: PIC A / PIC N 上的 BLANK WHEN ZERO 同样必须被拒" {
  // 锁：PIC A / N 同类拒绝。
  for
    src in [
      "01 R.\n  05 A PIC A(3) BLANK WHEN ZERO.\n", "01 R.\n  05 A PIC N(2) BLANK WHEN ZERO.\n",
    ] {
    let msg = r13_bwz_error(src)
    inspect(msg.contains("<无错误>"), content="false")
    inspect(msg.contains("BLANK WHEN ZERO"), content="true")
  }
}

///|
test "review13 P4: 数值项 / 编辑型的 BWZ 行为不变（回归）" {
  // 锁：数值项的 BWZ 生效、编辑型的声明接受（SCOPE 已声明 no-op）。
  let numeric = parse_copybook("01 R.\n  05 A PIC 9(3) BLANK WHEN ZERO.\n")
  inspect(numeric[0].children[0].pic.unwrap().blank_when_zero, content="true")
  // SCOPE.md §3.2：numeric-edited 上接受但无效果 —— 保持接受。
  let edited = parse_copybook("01 R.\n  05 A PIC ZZ9 BLANK WHEN ZERO.\n")
  inspect(edited[0].children[0].pic.unwrap().category.name(), content="EDITED")
}
