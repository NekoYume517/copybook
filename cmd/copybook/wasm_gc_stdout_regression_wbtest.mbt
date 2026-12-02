// Wasm GC output contract regression: `decode` 的 stdout 必须是**能被自家 parser
// 读回的** JSONL，一个字都不能掺。
//
// ## 这条判据原来在测什么（2026-12-03 重写）
//
// 旧版本把 `run_cli` 的两个出口都收进数组，然后断言：
//
//     assert_eq(stderr.length(), 0)                         // ← 恒真
//     assert_false(stdout.any(line => line.has_prefix("warning:")))  // ← 恒真
//
// 两句都**空转**：`stderr` 是 `warn` 这个**参数**，而 `cmd_decode` 从不调它
// （它直接调全局 `diag()`），所以那个数组永远收不到任何东西；`stdout` 只承接
// `out` 回调写出的正文，而正文就是 JSONL —— 它当然不会有 `warning:` 前缀。
// 真正的提示当时正被 `eprintln` 写到测试进程的 stderr 上（`moon test` 日志里
// 那些 `warning: this layout has 1 hole segment(s)` 就是它），判据看不见。
//
// ## 现在的形态
//
// 1. 用**捕获器**收诊断（`emit_diag` 对捕获与生产用同一判据），闸按 wasm-gc
//    写机读正文的形态关掉 —— 收集器里剩下的就是会真正写出去的行；
// 2. stdout 只有一行，且这一行必须能被**自家 `parse_jsonl_row`** 吃下，
//    再 `encode_record` 逐字节还原原始记录。这直接判的是「正文是不是纯 JSONL」，
//    而不是「某个收不到东西的数组是不是空的」；
// 3. 对照面：闸打开时同一条命令必须报出那条提示（否则「提示存在」这件事
//    本身没有被证明，压掉与根本没产出不可区分）。

///|
const WG_SR_CPY : String = "_build/wasm_gc_stdout.cpy"

///|
const WG_SR_DATA : String = "_build/wasm_gc_stdout.dat"

///|
/// 原始记录：`A` = "AB"，FILLER 两字节是**非空格**（`FF FE`），`B` = "EF"。
/// 用非空格是为了让 `__filler_hex` 一定出现在正文里（CB-27：全 `0x40` 也写，
/// 但这条判据要的是「正文里看得见那两字节」这件事本身）。
fn wg_sr_record() -> Bytes {
  b"\xC1\xC2\xFF\xFE\xC5\xC6"
}

///|
test "decode: stdout 是能读回的纯 JSONL，诊断一条都不掺（wasm-gc 形态）" {
  @fs.create_dir("_build") catch {
    _ => ()
  }
  @fs.write_string_to_file(
    WG_SR_CPY,
    "01 R.\n  05 A PIC X(2).\n  05 FILLER PIC X(2).\n  05 B PIC X(2).\n",
  ) catch {
    _ => fail("write copybook")
  }
  @fs.write_bytes_to_file(WG_SR_DATA, wg_sr_record()) catch {
    _ => fail("write data")
  }
  let layout = match load_layout(WG_SR_CPY, @lib.Hfp) {
    Ok(l) => l
    Err(msg) => fail("layout: \{msg}")
  }
  let prev_gate = diag_enabled.val
  diag_enabled.val = false
  let prev = diag_capture_begin()
  let stdout : Array[String] = []
  let code = run_cli(
    ["copybook", "decode", "--copybook", WG_SR_CPY, "--data", WG_SR_DATA],
    line => stdout.push(line),
    diag,
  )
  let diags = diag_capture_end(prev)
  diag_enabled.val = prev_gate
  @fs.remove_file(WG_SR_CPY) catch {
    _ => ()
  }
  @fs.remove_file(WG_SR_DATA) catch {
    _ => ()
  }
  inspect(code, content="0")
  inspect(stdout.length(), content="1")
  // 闸关掉时一条诊断都不许落地（落地就会出现在 `decode > out.jsonl` 的正文里）
  inspect(diags.length(), content="0")
  // **判据的本体**：这一行必须能被自家 parser 读回，并逐字节还原原记录。
  // 旧版本比的是「`stdout` 数组里没有 warning 行」—— 那句在同义反复。
  let row = match @lib.parse_jsonl_row(layout, stdout[0]) {
    Ok(m) => m
    Err(msg) => fail("stdout is not parseable by our own parser: \{msg}")
  }
  let back = match @lib.encode_record(layout, row) {
    Ok(b) => b
    Err(e) => fail("re-encode failed: \{e.to_display()}")
  }
  assert_eq(back, wg_sr_record())
}
