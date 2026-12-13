// 第十五轮评审 C4（cli 域）：`copybook <未知子命令> --help` 报的是
// `unknown option '--help'`。
//
// ## 缺陷形态（主仓复验为真）
//
//     copybook frobnicate --help  → error: unknown option '--help'        exit 2
//     copybook frobnicate help    → error: unknown option 'help'          exit 2
//     copybook frobnicate         → error: unknown subcommand 'frobnicate' exit 2
//
// 仓库自己的测试标题就写着「未知子命令 + --help 仍是子命令错误」，但它只断言了
// exit 2、没锁消息，于是 `--help` 被当成**选项**报了出来：真正的错是子命令名，
// 用户得到的提示却指向一个根本不存在的选项。
//
// ## 根因
//
// `run_cli` 的分支是 `if help_requested && allowed_options(sub).length() > 0`：
// 未知子命令的白名单是空的，于是请求帮助的语句落到 `parse_options`，由它报
// `unknown option '--help'`。
//
// ## 修法
//
// 带帮助词时**先判子命令是否已知**：
//   - 已知 → 打印该子命令用法并 exit 0（既有行为）；
//   - 未知 → 走 unknown-subcommand 分支并点名子命令（与不带帮助词同一条）。
//
// 值位与 `--` 之后的行为一律不变：`layout --copybook --help` 仍是「缺值」，
// `layout -- --help` 仍是「`--` 后不接参数」。本文件最后的对照组锁这两条。

///|
fn r15c4_run(argv : Array[String]) -> (Int32, Array[String], Array[String]) {
  let outs : Array[String] = []
  let warns : Array[String] = []
  let prev = diag_capture_begin()
  let code = run_cli(argv, l => outs.push(l), l => warns.push(l))
  let diags = diag_capture_end(prev)
  for d in diags {
    warns.push(d)
  }
  (code, outs, warns)
}

///|
fn r15c4_argv(tail : Array[String]) -> Array[String] {
  let argv : Array[String] = ["copybook"]
  for t in tail {
    argv.push(t)
  }
  argv
}

///|
test "review15 C4: 未知子命令 + 帮助词报 unknown subcommand，不报 unknown option" {
  // 修复前：`--help` / `help` / `-h` 三条都是 "unknown option '…'"
  for
    tail in [
      ["frobnicate", "--help"],
      ["frobnicate", "help"],
      ["frobnicate", "-h"],
      ["frobnicate", "--bogus", "--help"],
    ] {
    let (code, outs, warns) = r15c4_run(r15c4_argv(tail))
    let ctx = tail.join(" ")
    if code != 2 {
      fail(
        "\{ctx} 必须 exit 2，实际 exit \{code}（诊断: \{warns.join(" | ")}）",
      )
    }
    if outs.length() != 0 {
      fail("\{ctx} 不许往 stdout 打印帮助，实际 \{outs.length()} 行")
    }
    if !warns.any(fn(l) { l.contains("unknown subcommand 'frobnicate'") }) {
      fail("\{ctx} 必须点名未知子命令: \{warns.join(" | ")}")
    }
    if warns.any(fn(l) { l.contains("unknown option") }) {
      fail("\{ctx} 不许把帮助词报成未知选项: \{warns.join(" | ")}")
    }
  }
}

///|
test "review15 C4 对照: 已知子命令的帮助仍然 exit 0 且只打印自己那一行" {
  for
    tail in [
      ["layout", "--help"],
      ["verify", "--data", "d.dat", "--help"],
      ["decode", "help"],
    ] {
    let (code, outs, warns) = r15c4_run(r15c4_argv(tail))
    let ctx = tail.join(" ")
    inspect(code, content="0")
    if outs.length() != 1 {
      fail(
        "\{ctx} 必须输出 1 行用法，实际 \{outs.length()} 行（诊断: \{warns.join(" | ")}）",
      )
    }
    let sub = tail[0]
    if !outs[0].contains("  copybook \{sub} ") {
      fail("\{ctx} 打印的不是自己那一行: \{outs[0]}")
    }
  }
}

///|
test "review15 C4 对照: 值位上的 --help 仍是缺值错误（模型不许被帮助抢先）" {
  let (code, outs, warns) = r15c4_run([
    "copybook", "layout", "--copybook", "--help",
  ])
  inspect(code, content="2")
  inspect(outs.length(), content="0")
  if !warns.any(fn(l) {
      l.contains("option --copybook requires a value") && l.contains("--help")
    }) {
    fail("值位的 --help 必须报缺值: \{warns.join(" | ")}")
  }
}

///|
test "review15 C4 对照: `--` 之后的 --help 仍是「不接位置参数」" {
  let (code, outs, warns) = r15c4_run(["copybook", "layout", "--", "--help"])
  inspect(code, content="2")
  inspect(outs.length(), content="0")
  if !warns.any(fn(l) { l.contains("--help") && l.contains("after '--'") }) {
    fail(
      "`--` 之后的 --help 不许被当成帮助请求: \{warns.join(" | ")}",
    )
  }
}
