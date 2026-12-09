// 2026-12-10 第三轮复审回归：5 个低优先项。
//
// 1. VALUE ±1：带符号数值 VALUE 字面量（`VALUE -1` / `VALUE +1` / `-0.01`）
//    在词法层被判「无法识别的字符 '-'」。
// 2. numeric-edited 位数上限：`PIC 9(40).99`（42 位数字位）被静默接受。
// 3. ODO + 静态空洞：verify（内存路径）用**静态布局**算空洞、实际记录更短，
//    误报 `__record_bytes does not cover every remaining hole byte`。
// 4. SYNC 文案：`affected_leaves` 把 DISPLAY/COMP-3 上「无效果」的 SYNC 也算
//    进去，于是 NOTE 谎称「slack bytes are inserted」。
// 5. CLI `--`：见 cmd/copybook/review3_cli_wbtest.mbt。
//
// 每条都是「修复前会红」的断言。

///|
fn r3_err(cb : String) -> String {
  try {
    let _ = compile_layout(parse_copybook(cb))
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
}

// ---- 1. VALUE ±1 ----

///|
test "复审3: VALUE -1 带符号整数字面量可解析" {
  let l = compile_layout(parse_copybook("01 R.\n  05 A PIC S9(3) VALUE -1.\n"))
  match l.source_specs[0].children[0].value_literal {
    Some(s) => assert_eq(s, "-1")
    None => fail("VALUE -1 must be recorded")
  }
}

///|
test "复审3: VALUE +1 / -0.01 带符号字面量可解析" {
  let l = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC S9(3) VALUE +1.\n  05 B PIC S9(3)V99 VALUE -0.01.\n",
    ),
  )
  match l.source_specs[0].children[0].value_literal {
    Some(s) => assert_eq(s, "+1")
    None => fail("VALUE +1 must be recorded")
  }
  match l.source_specs[0].children[1].value_literal {
    Some(s) => assert_eq(s, "-0.01")
    None => fail("VALUE -0.01 must be recorded")
  }
}

// ---- 2. numeric-edited 位数上限 ----

///|
test "复审3: numeric-edited 超过 31 位数字位被拒绝（PIC 9(40).99）" {
  let msg = r3_err("01 R.\n  05 A PIC 9(40).99.\n")
  assert_true(msg != "ok")
  assert_true(msg.contains("numeric-edited") || msg.contains("31"))
}

///|
test "复审3: numeric-edited 合法位数不受影响（PIC 9(10).99 = 12 位）" {
  let l = compile_layout(parse_copybook("01 R.\n  05 A PIC 9(10).99.\n"))
  // 12 个数字位 + 小数点 1 个存储位 = 13 字节
  assert_eq(l.fields[0].byte_length, 13)
}

// ---- 3. ODO + 静态空洞 ----

///|
test "复审3: ODO 实际记录短于静态上界且带空洞时 verify 不再误报" {
  // 静态 8 字节（CNT1 + 5*X(1) + FILLER X(2)），运行时 count=1 → 实际 4 字节，
  // 尾部 2 字节是 FILLER 空洞。旧实现用静态 8 字节布局算空洞 → 误报
  // "__record_bytes does not cover every remaining hole byte"。
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 CNT PIC 9(1).\n  05 TBL OCCURS 1 TO 5 TIMES DEPENDING ON CNT.\n    10 A PIC X(1).\n  05 FILLER PIC X(2).\n",
    ),
  )
  match roundtrip_check(layout, b"\xF1\xC1\xFF\xFF"[:]) {
    Ok(None) => ()
    Ok(Some(pos)) => fail("expected byte-identical, mismatch at \{pos}")
    Err(e) => fail("verify must not fail: \{e.to_display()}")
  }
}

// ---- 4. SYNC 文案 ----

///|
test "复审3: SYNC 汇总只数真正被对齐的叶子（DISPLAY 上的 SYNC 不算）" {
  // A 是 DISPLAY（SYNC 无效果），B 是 COMP（真正对齐）。旧实现 affected=2，
  // NOTE 谎称两个都插了 slack。
  let l = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC 9(5) SYNC.\n  05 B PIC S9(9) COMP SYNC.\n",
    ),
  )
  assert_eq(l.sync_summary().affected_leaves, 1)
  let rep = render_layout(l)
  assert_true(rep.contains("1 field(s) declare SYNC"))
  assert_false(rep.contains("2 field(s) declare SYNC"))
}

///|
test "复审3: 只有 DISPLAY 上的 SYNC 时不谎报插入 slack" {
  let l = compile_layout(parse_copybook("01 R.\n  05 A PIC 9(5) SYNC.\n"))
  assert_eq(l.sync_summary().affected_leaves, 0)
  assert_false(render_layout(l).contains("slack bytes are inserted"))
}
