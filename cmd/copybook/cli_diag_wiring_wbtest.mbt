// CB-28（2026-11-29 第三十五轮）：把「退出码 + 文案」这一层变成**行为级**判据。
//
// ## 为什么单独一条
//
// §34.7-3 记的遗留：`diag()` 只覆盖警告类诊断，用法错误 / 数据错误仍然走裸
// `eprintln`，于是「进程退出码 + 错误文案」只能靠源码子串断言 —— 而源码子串
// 正是 CB-20-1 证明过会全绿放过的那种判据（把文案改错、把出口改回 `eprintln`
// 都测不出来）。
//
// 本轮先算收益再动手：`main.mbt` 里裸 `eprintln` 共 **47** 处（用法错误 18、
// 数据错误 25、提示/成功结论 4）。把这 47 处换成 `diag(` 的成本是**同一个
// 文件里的 47 处一行替换**，换来的判据是：`verify` 的结论行与数据错误行、
// `decode` 的用法错误行都进了可捕获的出口。下面三条就是那批判据里最值钱的
// 三条 —— 它们在改造前**全部红**（收集器里是空数组）。
//
// ## 判据为什么是这几条
//
//   - 结论行 `verify: N record(s) OK, byte-identical roundtrip` 被 README、
//     DEMO 与 `docs/DEMO.md` 的十步流程直接引用，是脚本拿来做门禁的字符串；
//   - `not a multiple of record length` 是数据错误里最常被脚本匹配的一条；
//   - `unknown --format` 是用法错误里唯一有「可选值清单」的一条（改错就是
//     误导用户）。

///|
/// 4 字节布局：`A PIC X(4)`。EBCDIC 数据用 `@fs.write_bytes_to_file` 写，
/// copybook 用 `write_string_to_file`（1.0 的 `String::to_bytes()` 是
/// UTF-16LE，写出去 `load_layout` 直接 Err —— 见 `hole_warning_wiring_wbtest`
/// 里记的那个坑）。
fn cb28_write(cpy : String, data : Bytes) -> Unit {
  @fs.write_string_to_file(cpy, "01 R.\n  05 A PIC X(4).\n") catch {
    _ => ()
  }
  @fs.write_bytes_to_file(cb28_data_path(cpy), data) catch {
    _ => ()
  }
}

///|
fn cb28_data_path(cpy : String) -> String {
  cpy + ".dat"
}

///|
fn cb28_opts(cpy : String, format : String) -> Options {
  {
    copybook: Some(cpy),
    data: Some(cb28_data_path(cpy)),
    json: None,
    out: None,
    format,
    record_length: None,
    float_mode: @lib.Hfp,
    given: [],
  }
}

///|
/// 跑一个子命令，返回 (退出码, 捕获到的诊断行)。
fn cb28_run(
  f : (Options, (String) -> Unit) -> Int32,
  opts : Options,
  cpy : String,
) -> (Int32, Array[String]) {
  let prev = diag_capture_begin()
  let code = f(opts, test_out)
  let lines = diag_capture_end(prev)
  @fs.remove_file(cpy) catch {
    _ => ()
  }
  @fs.remove_file(cb28_data_path(cpy)) catch {
    _ => ()
  }
  (code, lines)
}

///|
fn cb28_has(lines : Array[String], needle : String) -> Bool {
  lines.any(fn(l) { l.contains(needle) })
}

///|
test "CB-28 行为级：verify 的成功结论行走 diag()，文案就是文档引用的那一句" {
  let cpy = "_cb28_ok.cpy"
  // 一条合法记录：A PIC X(4) = "A  B"（EBCDIC：0xC1 0x40 0x40 0xC2）
  cb28_write(cpy, b"\xC1\x40\x40\xC2")
  let (code, lines) = cb28_run(cmd_verify, cb28_opts(cpy, "jsonl"), cpy)
  inspect(code, content="0")
  // 改造前三处都是红的：结论直接 `eprintln`，收集器里永远是空数组。
  assert_true(
    cb28_has(lines, "verify: 1 record(s) OK, byte-identical roundtrip"),
  )
}

///|
test "CB-28 行为级：数据错误文案走 diag()，且退出码必须是 1" {
  let cpy = "_cb28_badlen.cpy"
  // 6 字节，不是 4 的整数倍
  cb28_write(cpy, b"\xC1\x40\x40\xC2\xC1\x40")
  let (code, lines) = cb28_run(cmd_verify, cb28_opts(cpy, "jsonl"), cpy)
  inspect(code, content="1")
  assert_true(
    cb28_has(
      lines, "verify: data length 6 is not a multiple of record length 4",
    ),
  )
}

///|
test "CB-28 行为级：用法错误文案走 diag()，且退出码必须是 2" {
  let cpy = "_cb28_fmt.cpy"
  cb28_write(cpy, b"\xC1\x40\x40\xC2")
  let (code, lines) = cb28_run(cmd_decode, cb28_opts(cpy, "csv"), cpy)
  inspect(code, content="2")
  // 文案里必须点名可选值，否则用户不知道能用什么（改错就是误导）
  assert_true(
    cb28_has(lines, "decode: unknown --format 'csv' (expected jsonl or table)"),
  )
}
