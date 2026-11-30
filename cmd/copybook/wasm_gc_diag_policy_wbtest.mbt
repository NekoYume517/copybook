// Wasm GC stdout contract (2026-12-01).
//
// `decode` 的正文是 JSONL，默认 `--format jsonl`。core 的 `console.mbt` 明写
// `eprintln` 在 wasm-gc 上 “will fallback to standard output”，所以空洞警告
// 会和记录混在同一条流里：`copybook decode > out.jsonl` 之后，自家 `encode`
// 读回第一行就报 invalid JSON（退出码仍是 0，错在**输出契约**，不在数据）。
//
// 修法不是起子进程，而是一条可判定的策略：后端没有独立 stderr、且这条命令
// 正在写机读正文时，诊断压下去。这里把策略与它的输入（命令行形状）都钉住。

///|
test "wasm-gc: 没有独立 stderr 时，机读正文的命令必须压掉诊断" {
  // 有独立 stderr：无论正文形态，诊断都该出去。
  assert_true(should_emit_diag(true, true))
  assert_true(should_emit_diag(true, false))
  // 没有独立 stderr：写机读正文时压掉，写报告时照旧（报告本身就要求人读，
  // 混一行警告不会让任何解析器失败）。
  assert_false(should_emit_diag(false, true))
  assert_true(should_emit_diag(false, false))
}

///|
test "wasm-gc: 命令行形状决定这条命令是不是在写机读正文" {
  // decode 默认 jsonl —— 不给 --format 也是机读。
  assert_true(machine_output_from_args(["copybook", "decode"]))
  assert_true(
    machine_output_from_args(["copybook", "decode", "--format", "jsonl"]),
  )
  assert_true(
    machine_output_from_args(["copybook", "decode", "--format=jsonl"]),
  )
  assert_true(
    machine_output_from_args(["copybook", "decode", "--format", "csv"]),
  )
  // table 是给人看的报告。
  assert_false(
    machine_output_from_args(["copybook", "decode", "--format", "table"]),
  )
  // 其余子命令的正文是报告/结论，不该丢诊断。
  assert_false(machine_output_from_args(["copybook", "layout"]))
  assert_false(
    machine_output_from_args(["copybook", "verify", "--copybook", "a.cpy"]),
  )
  // 子命令之前的全局参数不能让它把 decode 认错。
  assert_true(
    machine_output_from_args(["copybook", "--format", "jsonl", "decode"]),
  )
}

///|
test "wasm-gc: 闸关掉时 decode 的 stdout 只剩 JSONL 记录" {
  let path = "_wg_policy.cpy"
  let data_path = "_wg_policy.dat"
  @fs.write_string_to_file(
    path, "01 R.\n  05 A PIC X(2).\n  05 FILLER PIC X(2).\n  05 B PIC X(2).\n",
  ) catch {
    _ => fail("write copybook")
  }
  @fs.write_bytes_to_file(data_path, b"\xC1\xC2\x40\x40\xC5\xC6") catch {
    _ => fail("write data")
  }
  // 直接走生产出口（sink = None），只把闸关掉：这正是 wasm-gc 上的路径。
  let prev_gate = diag_enabled.val
  let prev_sink = diag_sink.val
  diag_sink.val = None
  diag_enabled.val = false
  let stdout : Array[String] = []
  let code = run_cli(
    ["copybook", "decode", "--copybook", path, "--data", data_path],
    line => stdout.push(line),
    diag,
  )
  diag_enabled.val = prev_gate
  diag_sink.val = prev_sink
  @fs.remove_file(path) catch {
    _ => ()
  }
  @fs.remove_file(data_path) catch {
    _ => ()
  }
  assert_eq(code, 0)
  assert_eq(stdout.length(), 1)
  assert_true(stdout[0].has_prefix("{"))
  assert_true(stdout[0].contains("\"__filler_hex\":\"4040\""))
  // 这条是缺陷本体的断言：JSONL 里不许出现 warning 行。
  assert_false(stdout.any(line => line.has_prefix("warning:")))
}
