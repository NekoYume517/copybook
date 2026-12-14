// ============================================================================
// review18 — verify 混合长度 ODO 结论 / CLI 诊断控制字符转义
// ============================================================================

///|
test "review18 F3: verify conclusion reports the mixed ODO cover span" {
  let msg = verify_conclusion(2, 6, 8, 2)
  assert_true(msg.contains("first 2 to 6"))
  assert_true(msg.contains("trailing 2 to 6"))
  // 等长时保留原句
  assert_eq(
    verify_conclusion(4, 4, 8, 2),
    "verify: 2 record(s) OK, first 4 byte(s) of each record roundtrip byte-identical; the trailing 4 byte(s) per record are outside the copybook and are NOT part of the roundtrip",
  )
  assert_eq(
    verify_conclusion(4, 4, 4, 2),
    "verify: 2 record(s) OK, byte-identical roundtrip",
  )
  // 最大长度恰好等于 rec_len、但存在更短记录：仍属部分覆盖
  let edge = verify_conclusion(2, 8, 8, 2)
  assert_false(edge.contains("byte-identical roundtrip"))
  assert_true(edge.contains("first 2 to 8"))
  assert_true(edge.contains("trailing 0 to 6"))
}

///|
test "review18 F2: CLI diagnostic escaping neutralizes ESC and newline" {
  let s = escape_diag_controls("a\u{001b}[2J\u{000a}encode: line 99")
  assert_true(s.contains("\\x1b"))
  assert_true(s.contains("\\x0a"))
  assert_false(s.contains("\u{001b}"))
  assert_false(s.contains("\n"))
}

///|
test "review18 F3 integration: mixed ODO lengths do not claim all tail bytes are outside" {
  let cpy = "_r18_odo.cpy"
  let dat = "_r18_odo.dat"
  @fs.write_string_to_file(
    cpy, "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 1 TO 5 TIMES DEPENDING ON CNT.\n    10 V PIC X(1).\n",
  ) catch {
    _ => ()
  }
  // rec0: CNT=1,V=A + 6 spaces (actual layout 2, 6 outside)
  // rec1: CNT=5,V=ABCDE + 2 spaces (actual layout 6, 2 outside)
  @fs.write_bytes_to_file(
    dat, b"\xF1\xC1\x40\x40\x40\x40\x40\x40\xF5\xC2\xC3\xC4\xC5\xC6\x40\x40",
  ) catch {
    _ => ()
  }
  let opts : Options = {
    copybook: Some(cpy),
    data: Some(dat),
    json: None,
    out: None,
    format: "jsonl",
    record_length: Some(8),
    float_mode: @lib.Hfp,
    given: ["--record-length"],
  }
  let prev = diag_capture_begin()
  let code = cmd_verify(opts, test_out)
  let lines = diag_capture_end(prev)
  @fs.remove_file(cpy) catch {
    _ => ()
  }
  @fs.remove_file(dat) catch {
    _ => ()
  }
  assert_eq(code, 0)
  let mut conclusion = ""
  for l in lines {
    if l.contains("first ") {
      conclusion = l
    }
  }
  assert_true(conclusion.contains("first 2 to 6"))
  assert_true(conclusion.contains("trailing 2 to 6"))
}
