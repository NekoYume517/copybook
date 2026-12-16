// 2026-12-10 评审（第 1 条 a）：**同一数据项上的重复子句必须报错，不是后者覆盖前者**。
//
// ## 缺陷（修复前实测，exit 0、stderr 零字节）
//
// ```
// 01 R.
//   05 A PIC 9(3) PIC X(5).
//   05 B PIC X(1).
// ```
// `layout` → LENGTH 6、`R.A` 是 X(5)、`R.B@5`：第一个 `PIC 9(3)` **凭空消失**，
// 其后每个字段的偏移整体后移 2。同族：
//   - `05 A PIC X(2) OCCURS 2 TIMES OCCURS 3 TIMES.` → 只展开 3 份
//   - `05 A PIC S9(3) SIGN IS LEADING SIGN IS TRAILING.` → 后者生效，前一份无痕
//   - `05 A PIC 9(3) USAGE COMP USAGE COMP-3.` / `PIC 9(3) COMP COMP-3.` → 后一个 USAGE 生效
//
// 这是「静默吞掉声明」的教科书形态：没有任何诊断说哪一份被丢弃，而错的是
// **字节布局**（下游按错偏移读整条记录）。
//
// ## 判据
//
// COBOL 的句法里同一个数据描述项上每个子句至多出现一次（重复是语法错误）。
// 本项目第一原则是「绝不静默修正」，所以取显式拒绝，并在消息里指出**首次
// 声明所在行**，让人能一眼定位。裸 `COMP` 族与 `USAGE COMP` 是同义写法，
// 混写同样算重复（`PIC X COMP COMP-3` 这种前后矛盾的声明尤其要拦）。

///|
fn dupc_err(cb : String) -> String {
  try {
    let _ = parse_copybook(cb)
    ""
  } catch {
    e => e.to_display()
  }
}

///|
test "重复 PIC 子句报错，并指出首次声明的行" {
  let msg = dupc_err("01 R.\n  05 A PIC 9(3) PIC X(5).\n")
  assert_true(msg.contains("重复的 PIC 子句"))
  assert_true(msg.contains("A"))
  // 首次 PIC 在第 2 行；消息必须说清是哪一份被保留的前提
  assert_true(msg.contains("第 2 行"))
}

///|
test "重复 OCCURS 子句报错" {
  let msg = dupc_err("01 R.\n  05 A PIC X(2) OCCURS 2 TIMES OCCURS 3 TIMES.\n")
  assert_true(msg.contains("重复的 OCCURS 子句"))
  assert_true(msg.contains("A"))
}

///|
test "重复 SIGN 子句报错" {
  let msg = dupc_err(
    "01 R.\n  05 A PIC S9(3) SIGN IS LEADING SIGN IS TRAILING.\n",
  )
  assert_true(msg.contains("重复的 SIGN 子句"))
}

///|
test "重复 USAGE 子句（含裸 COMP 族混写）报错" {
  let a = dupc_err("01 R.\n  05 A PIC 9(3) USAGE COMP USAGE COMP-3.\n")
  assert_true(a.contains("重复的 USAGE 子句"))
  let b = dupc_err("01 R.\n  05 A PIC 9(3) COMP COMP-3.\n")
  assert_true(b.contains("重复的 USAGE 子句"))
  // `USAGE COMP` 与裸 `COMP` 也是同义重复
  let c = dupc_err("01 R.\n  05 A PIC 9(3) USAGE COMP COMP.\n")
  assert_true(c.contains("重复的 USAGE 子句"))
}

///|
test "重复 REDEFINES 与非首位 REDEFINES 均报错；VALUE 重复报错" {
  let a = dupc_err(
    "01 R.\n  05 A PIC X(2).\n  05 B REDEFINES A PIC X(2) REDEFINES A.\n",
  )
  // 第二个 REDEFINES 既重复、又不在名字后的首位；解析器在更早的位置按
  // 「REDEFINES 必须是第一个子句」拒绝，信息仍须点出 REDEFINES。
  assert_true(a.contains("REDEFINES"))
  assert_true(
    a.contains("第一个子句") || a.contains("重复的 REDEFINES"),
  )
  let b = dupc_err("01 R.\n  05 A PIC X(2) VALUE \"AB\" VALUE \"CD\".\n")
  assert_true(b.contains("重复的 VALUE 子句"))
}

///|
test "合法写法不被误伤：单个 USAGE / SIGN / OCCURS / VALUE 照常解析" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(3) USAGE DISPLAY.\n  05 B PIC S9(3) SIGN IS LEADING SEPARATE CHARACTER.\n  05 C PIC 9(2) COMP-3.\n  05 D PIC X(2) OCCURS 2 TIMES.\n  05 E PIC X(1) VALUE \"Z\".\n",
    ),
  )
  assert_eq(layout.find("R.A").unwrap().byte_length, 3)
  assert_eq(layout.find("R.B").unwrap().byte_length, 4)
  assert_eq(layout.find("R.C").unwrap().byte_length, 2)
  assert_eq(layout.find("R.D(2)").unwrap().byte_length, 2)
}

///|
test "重复子句的报错本身带行列（不是 1:1）" {
  let msg = dupc_err("01 R.\n  05 A PIC 9(3) PIC X(5).\n")
  // 第二个 PIC 在第 2 行、列 > 1
  assert_true(msg.has_prefix("2:"))
  assert_true(!msg.has_prefix("2:1:"))
}
