// CB-41（2026-12-03）：诊断闸把**致命错误**一起吞掉了。
//
// ## 缺陷本体
//
// `should_emit_diag` 只回答「这条命令的 stdout 是不是机读正文」。round-40 拿它
// 关掉**提示**是对的：wasm-gc 没有独立 stderr，`warning:` 落进 JSONL 会把正文
// 变成非 JSON。但同一道闸也挂在 `diag()` 的生产分支上，于是**错误行与结论行**
// 一起消失。实测（`moon run cmd/copybook --target <t> -- decode --copybook
// nope.cpy --data nope.dat --format jsonl`，只统计**本程序**写出的字节，
// 不含编译器 warning）：
//
//     target   exit   stdout   stderr（本程序）
//     wasm     1      0 B      "cannot read copybook 'nope.cpy'"   31 B
//     js       1      0 B      同上                                31 B
//     wasm-gc  1      0 B       0 B      ← 失败，但一句话都不说
//
// 修完之后 wasm-gc 那一行是 `exit 1 / stdout 32 B（含换行）/ 0 B`：错误写进了
// 它唯一拥有的那条流。wasm / js 一字未变。
//
// 「静默失败」比「少一条提示」贵得多：调用方拿到 exit 1，却没有任何线索说明
// 哪一步错了，也分不清「静默成功」与「静默失败」。
//
// ## 为什么两个方向的修法都在这一处
//
// 只把 `diag()` 的闸摘掉是不够的 —— 那样 wasm-gc 上的错误会写进 stdout（这是
// 可接受的：失败路径根本不产出正文），但**提示**也会跟着漏进 `decode > out.jsonl`
// 的正文里，正是 round-40 修掉的那个缺陷。所以必须把「提示」与「错误/结论」
// 分成两个出口：`advisory()` 受闸，`diag()` 恒发。
//
// ## 判据为什么以前是空转的
//
// 捕获器（`diag_sink = Some`）**绕过了闸**：不管闸开闸关，收集器都全收。于是
// 进程内判据既测不出「提示被压掉」，也测不出「错误被压掉」——仓里那两条
// wasm-gc 判据实际断言的是一个永远收不到诊断的收集器。
//
// 修法把判据移进 `emit_diag`，对捕获与生产**两条分支同时生效**：收集器看到的
// 行 == 生产路径会写出的行。下面两条判据因此才有判别力：闸关掉时收集器里
// 只剩致命错误，闸打开时提示在前、错误在后。

///|
/// 判据用的 copybook：中部有一个 2 字节的 FILLER 空洞（`[2,4)`），所以
/// `decode` 一定会先产出一条**提示**（`warn_layout_holes`）。
/// 每条判据用**自己的一对文件名**：共用同一份文件时，一个用例的清理会把另一个
/// 用例的输入删掉（CB-34 家族：判据自己成了新的破坏者），而且失败信息会变成
/// 「读不到 copybook」——与要测的那件事无关。
fn cb41_cpy(tag : String) -> String {
  "_build/cb41_\{tag}.cpy"
}

///|
/// 一条**太短**的数据（布局 6 字节、这里 3 字节）：`decode` 先产出提示
/// （空洞），再在 `decode_records` 上失败 —— 正是「提示在前、错误在后」的形态。
fn cb41_data(tag : String) -> String {
  "_build/cb41_\{tag}.dat"
}

///|
fn cb41_prepare(tag : String) -> Unit {
  @fs.create_dir("_build") catch {
    _ => ()
  }
  @fs.write_string_to_file(
    cb41_cpy(tag),
    "01 R.\n  05 A PIC X(2).\n  05 FILLER PIC X(2).\n  05 B PIC X(2).\n",
  ) catch {
    _ => abort("CB-41: cannot write \{cb41_cpy(tag)}")
  }
  @fs.write_bytes_to_file(cb41_data(tag), b"\xC1\xC2\xFF") catch {
    _ => abort("CB-41: cannot write \{cb41_data(tag)}")
  }
}

///|
fn cb41_cleanup(tag : String) -> Unit {
  @fs.remove_file(cb41_cpy(tag)) catch {
    _ => ()
  }
  @fs.remove_file(cb41_data(tag)) catch {
    _ => ()
  }
}

///|
/// 在给定的闸状态下跑同一条 `decode`，返回 (退出码, stdout 行, 诊断行)。
///
/// 收集器就是生产出口的替身：`emit_diag` 对两条分支用同一个判据。
fn cb41_run_decode(
  tag : String,
  enabled : Bool,
) -> (Int32, Array[String], Array[String]) {
  let prev_gate = diag_enabled.val
  diag_enabled.val = enabled
  let prev = diag_capture_begin()
  let outs : Array[String] = []
  let code = run_cli(
    [
      "copybook",
      "decode",
      "--copybook",
      cb41_cpy(tag),
      "--data",
      cb41_data(tag),
      "--format",
      "jsonl",
    ],
    line => outs.push(line),
    diag,
  )
  let diags = diag_capture_end(prev)
  diag_enabled.val = prev_gate
  (code, outs, diags)
}

///|
test "CB-41 行为级：闸关掉（wasm-gc 写 JSONL）时，致命错误仍然出声、提示被压掉" {
  cb41_prepare("off")
  let (code, outs, diags) = cb41_run_decode("off", false)
  cb41_cleanup("off")
  // 失败仍然是失败（这条改造前后都成立，留作对照）
  inspect(code, content="1")
  // **CB-41 的本体**：错误必须还在。旧实现这里 0 行 —— 进程静默失败。
  assert_true(
    diags.any(fn(l) { l.contains("record too short: expected 6 bytes, got 3") }),
  )
  // round-40 的意图保住：提示仍然被压掉（它会把 JSONL 正文变成非 JSON）
  assert_false(diags.any(fn(l) { l.contains("hole segment") }))
  // 恰好一条：多一条就说明有东西漏过闸，少一条就说明还有诊断被吞
  inspect(diags.length(), content="1")
  // 失败路径不产出正文（旧实现与现在一致，这条防「错误混进 stdout」）
  inspect(outs.length(), content="0")
}

///|
test "CB-41 行为级：闸打开时提示在前、错误在后（不误伤提示）" {
  cb41_prepare("on")
  let (code, outs, diags) = cb41_run_decode("on", true)
  cb41_cleanup("on")
  inspect(code, content="1")
  inspect(diags.length(), content="2")
  // 顺序也是契约：`verify` 的「先警告、后结论」靠的就是写出顺序
  assert_true(diags[0].contains("hole segment"))
  assert_true(diags[1].contains("record too short"))
  inspect(outs.length(), content="0")
}
