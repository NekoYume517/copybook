// Wasm GC output contract regression: decode stdout must remain pure JSONL.
// Compiler diagnostics on stderr are deliberately kept separate by the runner;
// this test exercises the same run_cli output/diagnostic split without spawning
// a nested `moon run` (which would recursively build the package).

///|
test "decode JSONL stdout contains no warning diagnostics" {
  let path = "_wasm_gc_stdout.cpy"
  let data_path = "_wasm_gc_stdout.dat"
  @fs.write_string_to_file(
    path, "01 R.\n  05 A PIC X(2).\n  05 FILLER PIC X(2).\n  05 B PIC X(2).\n",
  ) catch {
    _ => fail("write copybook")
  }
  @fs.write_bytes_to_file(data_path, b"\xC1\xC2\x40\x40\xC5\xC6") catch {
    _ => fail("write data")
  }
  let stdout : Array[String] = []
  let stderr : Array[String] = []
  let code = run_cli(
    ["copybook", "decode", "--copybook", path, "--data", data_path],
    line => stdout.push(line),
    line => stderr.push(line),
  )
  assert_eq(code, 0)
  assert_eq(stdout.length(), 1)
  assert_true(stdout[0].has_prefix("{"))
  assert_true(stdout[0].contains("\"__filler_hex\":\"4040\""))
  assert_false(stdout.any(line => line.has_prefix("warning:")))
  assert_eq(stderr.length(), 0)
  @fs.remove_file(path) catch {
    _ => ()
  }
  @fs.remove_file(data_path) catch {
    _ => ()
  }
}
