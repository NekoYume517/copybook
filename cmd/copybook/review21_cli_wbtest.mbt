// ============================================================================
// review21 — CLI big-ODO 模板 table / usage 换行
// ============================================================================

///|
fn r21_opts(cpy : String, dat : String, format : String) -> Options {
  {
    copybook: Some(cpy),
    data: Some(dat),
    json: None,
    out: None,
    format,
    record_length: None,
    float_mode: @lib.Hfp,
    given: [],
  }
}

///|
test "review21 CLI: decode --format table includes runtime ODO columns" {
  let cpy = "_r21_table.cpy"
  let dat = "_r21_table.dat"
  @fs.write_string_to_file(
    cpy, "01 R.\n  05 N PIC 9(3).\n  05 T OCCURS 0 TO 3000000 TIMES DEPENDING ON N.\n    10 A PIC X(2).\n  05 TAIL PIC X(1).\n",
  ) catch {
    _ => ()
  }
  @fs.write_bytes_to_file(dat, b"\xF0\xF0\xF2\xC1\xC2\xC3\xC4\xE3") catch {
    _ => ()
  }
  let outs : Array[String] = []
  let code = cmd_decode(r21_opts(cpy, dat, "table"), fn(s) { outs.push(s) })
  let text = if outs.length() > 0 { outs[0] } else { "" }
  @fs.remove_file(cpy) catch {
    _ => ()
  }
  @fs.remove_file(dat) catch {
    _ => ()
  }
  assert_eq(code, 0)
  assert_true(text.contains("AB"))
  assert_true(text.contains("CD"))
  assert_true(text.contains("T"))
}

///|
test "review21 CLI: usage error keeps real newlines in stderr" {
  let prev = diag_capture_begin()
  let code = run_cli(["copybook"], test_out, diag)
  let lines = diag_capture_end(prev)
  assert_eq(code, 2)
  let mut all = ""
  for l in lines {
    all = all + l
  }
  assert_true(all.contains("\n用法:\n"))
  assert_false(all.contains("\\x0a"))
}
