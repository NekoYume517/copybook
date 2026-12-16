// 第十四轮评审（parser 域）：子句级的 accept-invalid / report-lies。
//
// 本文件锁定 P1 / P4 / P5 / P6 四条，全部是「解析期接受了 COBOL 不承认的
// 写法，落盘字节因此和声明不一致」的形态。修法统一取**解析期点名拒绝**
// （与既有 duplicate_clause_test / CB-B12 / CB-19-2 同一口径）：
//
//   P1  `JUSTIFIED RIGHT JUSTIFIED LEFT` 后者静默覆盖前者，B 落成左对齐，
//       与完全不写子句逐字节相同（accept-invalid，写错字节）。
//   P4  `BLANK` / `BLANK WHEN` 被当成完整的 `BLANK WHEN ZERO`，zeros 落盘
//       变全空格（accept-invalid，改变落盘字节）。
//   P5  `PIC Z(3) COMP-3` 的数值 USAGE 被静默忽略，报告还印 `EDITED(3) COMP-3`、
//       宽度 3（文本），一个打包字节都没有（accept-invalid + report-lies）。
//   P6  `PIC A(2)P(3)` / `PIC X(3)V` / `PIC SX(2)` 里的 S/V/P 被静默丢弃，
//       字段宽度比声明窄，后续字段整体前移（accept-invalid，错几何）。

///|
/// 解析 + 布局，返回错误文本（`<无错误>` 表示被接受）。
fn r14p_clause_err(cb : String) -> String {
  try {
    let _ = compile_layout(parse_copybook(cb))
    "<无错误>"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "<无错误>"
  }
}

// ============================================================================
// P1：重复 JUSTIFIED / BLANK WHEN ZERO
// ============================================================================

///|
test "P1: 重复 JUSTIFIED 子句必须报错（修复前后者静默覆盖前者）" {
  // 修复前：`JUSTIFIED RIGHT JUSTIFIED LEFT` 被接受，B 落成**左对齐**，
  // 与完全不写子句逐字节相同 —— 第一份声明凭空消失，exit 0、零提示。
  let msg = r14p_clause_err(
    "01 R.\n  05 B PIC X(5) JUSTIFIED RIGHT JUSTIFIED LEFT.\n",
  )
  assert_true(msg.contains("重复的 JUSTIFIED"))
  assert_true(msg.contains("B"))
  // 位置必须指到第二份 JUSTIFIED 所在的第 2 行，且不是硬写的 1 列
  assert_true(msg.has_prefix("2:"))
  assert_true(!msg.has_prefix("2:1:"))
}

///|
test "P1: JUST / JUSTIFIED 缩写混写的重复同样报错" {
  let msg = r14p_clause_err(
    "01 R.\n  05 B PIC X(5) JUST RIGHT JUSTIFIED LEFT.\n",
  )
  assert_true(msg.contains("重复的 JUSTIFIED"))
}

///|
test "P1: 重复 BLANK WHEN ZERO 子句必须报错" {
  let msg = r14p_clause_err(
    "01 R.\n  05 B PIC 9(3) BLANK WHEN ZERO BLANK WHEN ZERO.\n",
  )
  assert_true(msg.contains("重复的"))
  assert_true(msg.contains("BLANK"))
  assert_true(msg.has_prefix("2:"))
}

///|
test "P1 回归：单个 JUSTIFIED RIGHT / BLANK WHEN ZERO 照常生效" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(5) JUSTIFIED RIGHT.\n  05 B PIC 9(3) BLANK WHEN ZERO.\n",
    ),
  )
  assert_true(layout.find("R.A").unwrap().pic.justified_right)
  assert_true(layout.find("R.B").unwrap().pic.blank_when_zero)
}

// ============================================================================
// P4：残缺的 BLANK 子句
// ============================================================================

///|
test "P4: 只写 BLANK 必须报错，不能当成 BLANK WHEN ZERO" {
  // 修复前：`05 B PIC 9(3) BLANK.` 与 `BLANK WHEN ZERO` 同效（零写全空格）。
  let msg = r14p_clause_err("01 R.\n  05 B PIC 9(3) BLANK.\n")
  assert_true(msg.contains("BLANK 子句不完整"))
  assert_true(msg.has_prefix("2:"))
  assert_true(!msg.has_prefix("2:1:"))
}

///|
test "P4: BLANK WHEN（缺 ZERO）必须报错" {
  let msg = r14p_clause_err("01 R.\n  05 B PIC 9(3) BLANK WHEN.\n")
  assert_true(msg.contains("BLANK 子句不完整"))
  assert_true(msg.has_prefix("2:"))
}

///|
test "P4 回归：BLANK WHEN ZERO / ZEROS / ZEROES 三种写法都仍生效" {
  for form in ["ZERO", "ZEROS", "ZEROES"] {
    let layout = compile_layout(
      parse_copybook("01 R.\n  05 B PIC 9(3) BLANK WHEN \{form}.\n"),
    )
    assert_true(layout.find("R.B").unwrap().pic.blank_when_zero)
  }
}

///|
test "P4 回归：BLANK WHEN ZERO 的零仍写成全空格（40 40 40）" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 B PIC 9(3) BLANK WHEN ZERO.\n"),
  )
  let m : Map[String, CellValue] = Map([])
  m["R.B"] = Int(0L)
  let bytes = match encode_record(layout, m) {
    Ok(b) => b
    Err(e) => abort("encode failed: \{e.to_display()}")
  }
  assert_eq(bytes.length(), 3)
  for i = 0; i < 3; i = i + 1 {
    assert_eq(bytes[i].to_int(), 0x40)
  }
}

// ============================================================================
// P5：numeric-edited PIC 配数值 USAGE
// ============================================================================

///|
test "P5: `PIC Z(3) COMP-3` 必须报错（修复前静默当文本、报告谎称 COMP-3）" {
  let msg = r14p_clause_err("01 R.\n  05 A PIC Z(3) COMP-3.\n")
  assert_true(msg.contains("不能配 USAGE"))
  assert_true(msg.contains("COMP-3"))
  assert_true(msg.contains("A"))
  assert_true(msg.has_prefix("2:"))
  assert_true(!msg.has_prefix("2:1:"))
}

///|
test "P5: 组级 USAGE 继承到 numeric-edited 叶子同样报错" {
  let msg = r14p_clause_err("01 R.\n  05 G USAGE COMP-3.\n    10 A PIC Z(3).\n")
  assert_true(msg.contains("不能配 USAGE"))
}

///|
test "P5: 其余数值 USAGE 变体（COMP / COMP-5 / COMP-1）一并拒绝" {
  for u in ["COMP", "COMP-5"] {
    let msg = r14p_clause_err("01 R.\n  05 A PIC 9(3)CR \{u}.\n")
    assert_true(msg.contains("不能配 USAGE"))
  }
  // COMP-1/2 的 PIC 组合在更前面就按「内部浮点不得带 PICTURE」拒绝。
  for u in ["COMP-1", "COMP-2"] {
    let msg = r14p_clause_err("01 R.\n  05 A PIC 9(3)CR \{u}.\n")
    assert_true(msg.contains("PIC") && msg.contains(u))
  }
}

///|
test "P5 回归：DISPLAY 的 numeric-edited 照常算宽度（3 字节文本）" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC Z(3).\n"))
  assert_eq(layout.find("R.A").unwrap().byte_length, 3)
}

// ============================================================================
// P6：A/X/N 类 PIC 里的 S / V / P
// ============================================================================

///|
test "P6: `PIC A(2)P(3)` 的 P 必须报错（修复前只占 2 字节）" {
  let msg = r14p_clause_err("01 R.\n  05 A PIC A(2)P(3).\n")
  assert_true(msg.contains("S / V / P"))
  assert_true(msg.contains("A"))
  assert_true(msg.has_prefix("2:"))
  assert_true(!msg.has_prefix("2:1:"))
}

///|
test "P6: `PIC X(3)V` 的 V 必须报错（修复前 V 凭空消失）" {
  let msg = r14p_clause_err("01 R.\n  05 B PIC X(3)V.\n")
  assert_true(msg.contains("S / V / P"))
}

///|
test "P6: `PIC SX(2)` 的 S 必须报错（修复前 S 凭空消失）" {
  let msg = r14p_clause_err("01 R.\n  05 C PIC SX(2).\n")
  assert_true(msg.contains("S / V / P"))
}

///|
test "P6: NATIONAL 项里的 V 同样报错" {
  let msg = r14p_clause_err("01 R.\n  05 D PIC N(2)V.\n")
  assert_true(msg.contains("S / V / P"))
}

///|
test "P6 回归：数值类 PIC 的 S / V / P 照旧生效" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(3)V99.\n  05 B PIC 9(3)P.\n"),
  )
  // S9(3)V99：3 位整数 + 2 位小数 = 5 字节（符号覆盖末位区号）
  assert_eq(layout.find("R.A").unwrap().byte_length, 5)
  // 9(3)P：尾随 P 不占存储
  assert_eq(layout.find("R.B").unwrap().byte_length, 3)
}
