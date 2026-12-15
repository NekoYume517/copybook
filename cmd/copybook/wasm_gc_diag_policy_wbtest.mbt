// Wasm GC stdout contract (2026-12-01, 2026-12-03 增补).
//
// `decode` 的正文是 JSONL，默认 `--format jsonl`。core 的 `console.mbt` 明写
// `eprintln` 在 wasm-gc 上 “will fallback to standard output”，所以空洞警告
// 会和记录混在同一条流里：`copybook decode > out.jsonl` 之后，自家 `encode`
// 读回第一行就报 invalid JSON（退出码仍是 0，错在**输出契约**，不在数据）。
//
// 修法不是起子进程，而是一条可判定的策略：后端没有独立 stderr、且这条命令
// 正在写机读正文时，**提示**压下去。这里把策略与它的输入（命令行形状）都钉住。
//
// CB-41（2026-12-03）把这条策略拆成两半：判据只管 `advisory()`
// （`should_emit_diag_kind`），错误与结论行恒发。否则 wasm-gc 上的
// `decode --copybook nope.cpy` 是「exit 1 + 零输出」——把失败伪装成什么都没发生。

///|
test "wasm-gc: 没有独立 stderr 时，机读正文的命令必须压掉提示" {
  // 有独立 stderr：无论正文形态，诊断都该出去。
  assert_true(should_emit_diag(true, true))
  assert_true(should_emit_diag(true, false))
  // 没有独立 stderr：写机读正文时压掉，写报告时照旧（报告本身就要求人读，
  // 混一行警告不会让任何解析器失败）。
  assert_false(should_emit_diag(false, true))
  assert_true(should_emit_diag(false, false))
}

///|
test "CB-41: 闸只对提示生效，错误与结论恒发" {
  // 提示：受闸。
  assert_true(should_emit_diag_kind(Advisory, true))
  assert_false(should_emit_diag_kind(Advisory, false))
  // 错误 / 结论：闸关掉也发。旧实现只有一条闸，这两条断言在当时是红的一半
  // （另一半是 `emit_diag` 对捕获分支也生效，见 `cli_fatal_diag_gate_wbtest`）。
  assert_true(should_emit_diag_kind(Fatal, true))
  assert_true(should_emit_diag_kind(Fatal, false))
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
  // table 是给人看的报告。
  assert_false(
    machine_output_from_args(["copybook", "decode", "--format", "table"]),
  )
  // **内联式与空格式必须同义**（CB-42 的同一形状，判定式侧）：`parse_options`
  // 两种写法都接受，判据只认空格式时 `--format=table` 会留在默认的 jsonl 上，
  // 于是给人看的报告在 wasm-gc 上照样丢提示。
  assert_false(
    machine_output_from_args(["copybook", "decode", "--format=table"]),
  )
  // **`--format csv` 没有任何子命令接受**（`cmd_decode` 只认 jsonl / table），
  // 旧判据把它算成机读并把这条不可达状态锁成契约，于是「decode 的 stdout 是
  // 机读正文」这句话在一份永远写不出 csv 的实现上被声明了两次。
  assert_false(
    machine_output_from_args(["copybook", "decode", "--format", "csv"]),
  )
  // **`--json` 是 encode 的输入，不是 stdout 正文**：旧的 `--json → true` 分支
  // 让 `encode --json x.jsonl` 的提示在 wasm-gc 上全被压掉，而且只压这一种
  // 拼写（`--json=x` 走不进那个分支）—— 同一件事两种拼写两种行为。
  assert_false(
    machine_output_from_args(["copybook", "encode", "--json", "x.jsonl"]),
  )
  assert_false(
    machine_output_from_args(["copybook", "encode", "--json=x.jsonl"]),
  )
  // 其余子命令的正文是报告/结论，不该丢诊断。
  assert_false(machine_output_from_args(["copybook", "layout"]))
  assert_false(
    machine_output_from_args(["copybook", "verify", "--copybook", "a.cpy"]),
  )
  // **子命令之前的 `--format` 不是全局选项**（review32）：`run_cli` 用
  // `args[1]` 当子命令字面值、`parse_options` 只解析 `args[2:]`，所以
  // `copybook --format jsonl decode` 的「子命令」其实是 `--format`（未知子命令，
  // 走错误分支，不写机读正文）。判据必须与 run_cli 同源：`--format` 只在子命令
  // 之后才算数。旧测试把这条形状锁成 true，与 run_cli 的真实行为相反。
  assert_false(
    machine_output_from_args(["copybook", "--format", "jsonl", "decode"]),
  )
}

///|
/// 判据用的 copybook / 数据：中部 2 字节 FILLER 空洞，数据里那两字节**非空格**
/// （`FF FE`），所以 decode 一定会产出一条空洞提示，且它必须落在 JSONL 之外。
const WG_CPY : String = "_build/wg_policy.cpy"

///|
const WG_DATA : String = "_build/wg_policy.dat"

///|
fn wg_prepare() -> Unit {
  @fs.create_dir("_build") catch {
    _ => ()
  }
  @fs.write_string_to_file(
    WG_CPY,
    "01 R.\n  05 A PIC X(2).\n  05 FILLER PIC X(2).\n  05 B PIC X(2).\n",
  ) catch {
    _ => abort("wasm-gc policy: cannot write \{WG_CPY}")
  }
  @fs.write_bytes_to_file(WG_DATA, b"\xC1\xC2\xFF\xFE\xC5\xC6") catch {
    _ => abort("wasm-gc policy: cannot write \{WG_DATA}")
  }
}

///|
fn wg_cleanup() -> Unit {
  @fs.remove_file(WG_CPY) catch {
    _ => ()
  }
  @fs.remove_file(WG_DATA) catch {
    _ => ()
  }
}

///|
/// 在给定闸状态下跑 `decode --format jsonl`，返回 (退出码, stdout 行, 诊断行)。
///
/// 诊断走**捕获器**：`emit_diag` 对捕获与生产用同一个判据，所以收集器里剩下的
/// 就是 wasm-gc 上会真正写出去的那些行 —— 旧实现里捕获绕过闸，这条判据因此
/// 只能测到「全收」，什么也证明不了。
fn wg_run_decode(enabled : Bool) -> (Int32, Array[String], Array[String]) {
  let prev_gate = diag_enabled.val
  diag_enabled.val = enabled
  let prev = diag_capture_begin()
  let outs : Array[String] = []
  let code = run_cli(
    ["copybook", "decode", "--copybook", WG_CPY, "--data", WG_DATA],
    line => outs.push(line),
    diag,
  )
  let diags = diag_capture_end(prev)
  diag_enabled.val = prev_gate
  (code, outs, diags)
}

///|
test "wasm-gc: 闸关掉时 stdout 只剩 JSONL 记录、提示一条都不写" {
  wg_prepare()
  let (code, outs, diags) = wg_run_decode(false)
  // 提示闸确实关着时，同一份输入必须仍然产出一条提示 —— 用它反证闸有效。
  let (code2, _, diags2) = wg_run_decode(true)
  wg_cleanup()
  inspect(code, content="0")
  inspect(outs.length(), content="1")
  assert_true(outs[0].has_prefix("{"))
  assert_true(outs[0].contains("\"__filler_hex\":\"fffe\""))
  // 闸关着：一条提示都不许写出去（否则 `decode > out.jsonl` 的正文非 JSON）
  inspect(diags.length(), content="0")
  // 闸打开：同一条命令必须报出那条提示，否则「压掉」与「根本没产出」不可区分
  inspect(code2, content="0")
  inspect(diags2.length(), content="1")
  assert_true(diags2[0].has_prefix("warning:"))
}
