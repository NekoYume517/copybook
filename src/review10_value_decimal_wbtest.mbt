// 第十轮评审 F1（parser/lexer 面）：**无符号小数 VALUE 字面量被词法层拆坏**。
//
// ## 缺陷形态（修复前）
//
// COBOL 的语句终止符 `.` 后面必须是空白或行尾，所以 `1.01` 在词法上只有
// 一个合法读法。旧实现的无符号数字分支只吃连续数字，不认小数点：
//
//    01  R.
//        05  AMT PIC S9(7)V99 COMP-3 VALUE 0.00.
//        → copybook parse error: 2:38: 期望级别号，得到数字 '0'   （exit 1）
//
//    01  R.
//        05  A PIC 9(3) VALUE 1.01.
//        05  B PIC X(4).
//        → RECORD: R   LENGTH: 4 bytes          （正确是 7）
//             0       3   9(3) DISPLAY   R.A
//             0       4   X(4) DISPLAY   FILLER.B     ← B 被塞进另一个 01
//
// 第二种是**静默错布局**：没有报错、没有提示，而 `layout` 正是 README 里
// 「最容易出错、先看这个」的输出。带符号分支（`VALUE -1.5`）早就吃了
// 小数点，漏的只有无符号这一支（2026-12-10 的修法只覆盖了带符号形态）。

///|
fn r10_layout(src : String) -> RecordLayout raise ParseError {
  let specs = parse_copybook(src)
  compile_layout(specs)
}

///|
test "review10: VALUE 0.00（无符号小数）不再被拆成「整数 + 语句终止 + 级别号」" {
  // 修复前：`期望级别号，得到数字 '0'`（整份 copybook 读不了）
  let layout = r10_layout(
    "01  R.\n    05  AMT PIC S9(7)V99 COMP-3 VALUE 0.00.\n",
  )
  inspect(layout.byte_length, content="5")
  inspect(layout.fields.length(), content="1")
  inspect(layout.fields[0].path, content="R.AMT")
  inspect(layout.fields[0].pic.pic_text, content="S9(7)V99")
  inspect(layout.fields[0].pic.scale, content="2")
}

///|
test "review10: VALUE 1.01 不再把后续字段塞进另一个 01 的隐式重定义" {
  // 修复前：LENGTH 4、`B` 变成 `FILLER.B@0`（覆盖 A），exit 0 零提示
  // PIC 带 2 位小数，VALUE 1.01 与声明相容（0.1.43 起 VALUE 容量按 PIC 校验）。
  let layout = r10_layout(
    "01 R.\n  05 A PIC 9(3)V99 VALUE 1.01.\n  05 B PIC X(4).\n",
  )
  inspect(layout.byte_length, content="9")
  inspect(layout.fields.length(), content="2")
  inspect(layout.fields[1].path, content="R.B")
  inspect(layout.fields[1].offset, content="5")
  // 等价写法（整数）必须得到同一份布局 —— 判据是「小数位不改变字节布局」
  let same = r10_layout(
    "01 R.\n  05 A PIC 9(3)V99 VALUE 101.00.\n  05 B PIC X(4).\n",
  )
  inspect(same.byte_length, content=layout.byte_length.to_string())
  inspect(same.fields[1].offset, content=layout.fields[1].offset.to_string())
}

///|
test "review10: 小数 VALUE 的原文不被数值化（精度不在词法层丢）" {
  // `1.5` / `1.05` 修复前会被吞成 `1` + 一个新语句（`05` / `5` 当级别号）
  let a = parse_copybook("01 R.\n  05 A PIC 9V9 VALUE 1.5.\n")
  inspect(a[0].children[0].value_literal, content="Some(1.5)")
  let b = parse_copybook("01 R.\n  05 A PIC 9V99 VALUE 1.05.\n")
  inspect(b[0].children[0].value_literal, content="Some(1.05)")
  // 4 位小数与 2 位整数一起：`12.50` 修复前报「期望级别号，得到数字 '50'」
  let c = parse_copybook("01 R.\n  05 A PIC 9(2)V99 VALUE 12.50.\n")
  inspect(c[0].children[0].value_literal, content="Some(12.50)")
}

///|
test "review10: 88 条件名的 decimal VALUE 走同一条路（不再吃掉后续 05 项）" {
  // 修复前：`88 T1 VALUE 1.01.` 之后的 `05 B` 变成 `FILLER.B@0`，长度 3
  let layout = r10_layout(
    "01 R.\n  05 A PIC 9(3)V99 VALUE 1.01.\n     88 T1 VALUE 1.01.\n  05 B PIC X(4).\n",
  )
  inspect(layout.byte_length, content="9")
  inspect(layout.find("R.B").unwrap().offset, content="5")
}

///|
test "review10: 整数 VALUE 后面的语句终止符仍然是 Dot（不误吞）" {
  // 反向判据：只有「`.` 后紧跟数字」才是小数点。`VALUE 5.` 的句点后是行尾，
  // 必须照旧收尾 —— 否则 `01 R.` 之后的所有语句会被拼成一条。
  let specs = parse_copybook(
    "01 R.\n  05 A PIC 9(3) VALUE 5.\n  05 B PIC X(2).\n",
  )
  inspect(specs.length(), content="1")
  inspect(specs[0].children.length(), content="2")
  inspect(specs[0].children[0].value_literal, content="Some(5)")
}
