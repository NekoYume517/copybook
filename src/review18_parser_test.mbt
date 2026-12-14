// ============================================================================
// review18 — parser / lexer / clause validation 回归
//
// 每条都对应第十八轮评审复现过的缺陷：旧行为接受非法输入或拒绝合法输入。
// ============================================================================

///|
fn r18_parse_err(cpy : String) -> String {
  try {
    let _ = compile_layout(parse_copybook(cpy))
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
}

///|
test "review18 P2: bare SIGN / SIGN IS is rejected (LEADING/TRAILING required)" {
  assert_true(
    r18_parse_err("01 R.\n  05 A PIC S9(3) SIGN.\n").contains("LEADING"),
  )
  assert_true(
    r18_parse_err("01 R.\n  05 A PIC S9(3) SIGN IS.\n").contains("LEADING"),
  )
  assert_true(
    r18_parse_err("01 R.\n  05 A PIC S9(3) SIGN IS VALUE 1.\n").contains(
      "LEADING",
    ),
  )
  // 合法写法照旧接受
  assert_eq(r18_parse_err("01 R.\n  05 A PIC S9(3) SIGN IS LEADING.\n"), "ok")
  assert_eq(
    r18_parse_err("01 R.\n  05 A PIC S9(3) SIGN IS TRAILING SEPARATE.\n"),
    "ok",
  )
}

///|
test "review18 P3: leading-dot decimal VALUE literals (.5 / -.5) are accepted" {
  let specs = parse_copybook(
    "01 R.\n  05 A PIC 9(3)V9 VALUE .5.\n  05 B PIC S9(3)V9 VALUE -.5.\n",
  )
  let layout = compile_layout(specs)
  assert_eq(layout.byte_length, 8)
  assert_eq(specs[0].children[0].value_literal.unwrap(), ".5")
  assert_eq(specs[0].children[1].value_literal.unwrap(), "-.5")
  // 合法字面量仍可用 `+.5`
  let specs2 = parse_copybook("01 R.\n  05 A PIC 9(3)V9 VALUE +.5.\n")
  assert_eq(compile_layout(specs2).byte_length, 4)
}

///|
test "review18 P4: free-format line starting with 6+ digits is not misdetected as fixed" {
  let cpy = "01 R.\n  05 A PIC 9(12) VALUE\n  123456789012.\n"
  let layout = compile_layout(parse_copybook(cpy))
  assert_eq(layout.byte_length, 12)
  // 真正的定长格式（序号区 + 合法指示符列）仍按定长解析
  let fixed = "000100 01 R.\n000200    05 A PIC X(2).\n"
  assert_eq(compile_layout(parse_copybook(fixed)).byte_length, 2)
}

///|
test "review18 L2: ODO target must be a scalar integer numeric item" {
  // 自引用
  let self_err = r18_parse_err(
    "01 R.\n  05 T PIC 9(1) OCCURS 1 TO 5 TIMES DEPENDING ON T.\n  05 Z PIC X(1).\n",
  )
  assert_true(self_err.contains("自身"))
  // PIC X 计数器
  let text_err = r18_parse_err(
    "01 R.\n  05 CNT PIC X(1).\n  05 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n    10 A PIC X(1).\n",
  )
  assert_true(text_err.contains("整数"))
  // 目标自身是 OCCURS 表项
  let occ_err = r18_parse_err(
    "01 R.\n  05 CNT PIC 9(1) OCCURS 3 TIMES.\n  05 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n    10 A PIC X(1).\n",
  )
  assert_true(occ_err.contains("OCCURS 表项"))
  // 目标在表项内部
  let inner_err = r18_parse_err(
    "01 R.\n  05 G OCCURS 0 TO 3 TIMES.\n    10 CNT PIC 9(1).\n  05 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n    10 A PIC X(1).\n",
  )
  assert_true(inner_err.contains("OCCURS") || inner_err.contains("表项"))
  // 带小数 / 编辑型的计数器
  let frac_err = r18_parse_err(
    "01 R.\n  05 CNT PIC 9(1)V9.\n  05 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n    10 A PIC X(1).\n",
  )
  assert_true(frac_err.contains("整数"))
  // 合法：独立的无小数数值项
  assert_eq(
    r18_parse_err(
      "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n    10 A PIC X(1).\n",
    ),
    "ok",
  )
}

///|
test "review18 P6: unknown token inside 88 VALUE list is a syntax error, not silently swallowed" {
  let err = try {
    let _ = parse_copybook_with_extras(
      "01 R.\n  05 F PIC X(3).\n  88 F-Y VALUE 'Y' THUR 'Z'.\n",
    )
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
  assert_true(err.contains("THUR"))
  // 正确拼写的 THRU 仍然解析成两个条目
  let (_, conds, _) = parse_copybook_with_extras(
    "01 R.\n  05 F PIC X(3).\n  88 F-Y VALUE 'Y' THRU 'Z'.\n",
  )
  assert_eq(conds[0].values.length(), 2)
}

///|
test "review18 L4 / review19: REDEFINES allows different level numbers under the same parent" {
  // IBM Enterprise COBOL：data-name-1 与 data-name-2 必须处于同一层级
  // （同一父项），但**层号数字可以不同**（review19 纠正第十八轮的过窄判据）。
  assert_eq(
    r18_parse_err(
      "01 R.\n  05 G.\n    10 H PIC X(1).\n    08 Y REDEFINES H PIC X(1).\n",
    ),
    "ok",
  )
  // 同层同父的 REDEFINES 仍接受
  assert_eq(
    r18_parse_err(
      "01 R.\n  05 G.\n    10 H PIC X(1).\n    10 Y REDEFINES H PIC X(1).\n",
    ),
    "ok",
  )
  // 跨父项的 REDEFINES 仍拒绝
  let cross = r18_parse_err(
    "01 R.\n  05 G.\n    10 H PIC X(1).\n  05 Y REDEFINES H PIC X(1).\n",
  )
  assert_true(cross.contains("sibling") || cross.contains("same group"))
}
