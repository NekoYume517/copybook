// 第十四轮评审 K2（cli 域）：`<子命令> --help` 只在**第一个 token** 生效。
//
// ## 缺陷形态（主仓复验为真）
//
//     copybook layout --copybook r.cpy --help
//     → error: unknown option '--help'   exit 2
//
//     copybook layout --help --copybook=r.cpy
//     → 打印用法 exit 0，并把 --copybook **静默忽略**
//
// 而 API.md 的表述是**无位置限定**的：「`copybook <子命令> --help`（或 `-h` /
// `help`）只打印该子命令那一行并 exit 0」。同一个工具里「怎么看帮助」取决于
// 帮助词写在第几个 token。
//
// ## 修法
//
// 把 `--help` / `-h` / `help` 当成「**选项位置**」的关键词：只要它出现在
// **键位**（不是某个选项的值位）上，不论前后还有什么，都打印该子命令用法并
// exit 0。三条不许动的边界：
//
//   - **值位不上钩**：`--copybook --help` 的真实错误是「缺值」，帮助若抢先
//     就把用户错误静默成一次帮助打印（review13 已锁，编号 e13 的判据）。
//   - **值位里的 `help` / `-h` 是值**：`--copybook help`、`--copybook -h` 都把
//     那一串当文件名，照旧 exit 1。
//   - **`--` 之后没有键位**：`layout -- --help` 照旧报「多余参数」exit 2。
//   - 未知子命令 + `--help` 仍是子命令错误（帮助只对已知子命令存在）。

///|
/// 跑一条 CLI，返回 `(退出码, stdout 行, 诊断行)`。
fn r14k2_run(argv : Array[String]) -> (Int32, Array[String], Array[String]) {
  let outs : Array[String] = []
  let warns : Array[String] = []
  let code = run_cli(argv, line => outs.push(line), line => warns.push(line))
  (code, outs, warns)
}

///|
/// 拼一条 `["copybook", sub] + tail` 的命令行。
fn r14k2_argv(sub : String, tail : Array[String]) -> Array[String] {
  let argv : Array[String] = ["copybook", sub]
  for t in tail {
    argv.push(t)
  }
  argv
}

///|
/// 打印出来的必须是**这个**子命令自己的那一行，且只打一行。
fn r14k2_assert_own_usage(
  sub : String,
  text : String,
  context : String,
) -> Unit raise {
  if !text.contains("  copybook \{sub} ") {
    fail("\{context} 没有打印 '\{sub}' 的用法行: \{text}")
  }
  for other in subcommand_names() {
    if other != sub && text.contains("  copybook \{other} ") {
      fail("\{context} 里混进了 '\{other}' 的用法行: \{text}")
    }
  }
}

///|
test "review14 K2: `--help` 出现在选项之后仍然打印该子命令用法并 exit 0" {
  // 同一组「帮助词写在键位最后」的拼法，四个子命令逐个跑
  let tails : Array[Array[String]] = [
    ["--copybook", "r.cpy", "--help"],
    ["--copybook", "r.cpy", "-h"],
    ["--copybook", "r.cpy", "help"],
    ["--copybook=r.cpy", "--help"],
    ["--copybook=r.cpy", "--bogus", "--help"],
  ]
  for sub in subcommand_names() {
    for tail in tails {
      let argv = r14k2_argv(sub, tail)
      let (code, outs, warns) = r14k2_run(argv)
      let context = "copybook " + tail.join(" ")
      if code != 0 {
        fail(
          "\{context}（子命令 \{sub}）必须 exit 0，实际 exit \{code}（诊断: \{warns.join(" | ")}）",
        )
      }
      if outs.length() != 1 {
        fail(
          "\{context}（子命令 \{sub}）输出了 \{outs.length()} 行，期望 1 行",
        )
      }
      r14k2_assert_own_usage(sub, outs[0], context)
    }
  }
}

///|
test "review14 K2: 帮助词在首位、后面还有别的 token 时不再静默忽略" {
  // 旧实现只认 rest[0]，于是 `--copybook=r.cpy` 被静默丢掉；新实现照样
  // exit 0 打印帮助（帮助优先），但必须真的打印帮助而不是把后面的 token
  // 当未知选项报错。
  for sub in subcommand_names() {
    for
      tail in [
        ["--help", "--copybook=r.cpy"],
        ["--help", "--data", "x.dat"],
        ["-h", "--copybook=r.cpy", "--out", "o.dat"],
        ["help", "--format", "table"],
      ] {
      let (code, outs, warns) = r14k2_run(r14k2_argv(sub, tail))
      let context = "copybook \{sub} " + tail.join(" ")
      if code != 0 {
        fail(
          "\{context} 必须 exit 0，实际 exit \{code}（诊断: \{warns.join(" | ")}）",
        )
      }
      if outs.length() != 1 {
        fail("\{context} 输出了 \{outs.length()} 行，期望 1 行")
      }
      r14k2_assert_own_usage(sub, outs[0], context)
    }
  }
}

///|
test "review14 K2: 值位上的 `--help` 仍然报「缺值」（不许被帮助抢先吞掉）" {
  let (code, outs, warns) = r14k2_run([
    "copybook", "layout", "--copybook", "--help",
  ])
  inspect(code, content="2")
  inspect(outs.length(), content="0")
  assert_true(
    warns.any(fn(l) {
      l.contains("option --copybook requires a value") && l.contains("--help")
    }),
  )
  // 后面再接一个真帮助词也不许改变结论：缺值那条错误优先
  let (code2, outs2, _warns2) = r14k2_run([
    "copybook", "layout", "--copybook", "--help", "--help",
  ])
  inspect(code2, content="2")
  inspect(outs2.length(), content="0")
}

///|
test "review14 K2: 值位上的 `help` / `-h` 是值本身，不是帮助请求" {
  // `--copybook help` 里的 `help` 是文件名：读不到 → 数据错误 exit 1，
  // 不是「打印帮助 exit 0」。
  for value in ["help", "-h"] {
    let (code, outs, _warns) = r14k2_run([
      "copybook", "layout", "--copybook", value,
    ])
    inspect(code, content="1")
    inspect(outs.length(), content="0")
  }
  // 内联写法同理（内联值不经过「值位不许像选项」那条判据）
  let (code, outs, _warns) = r14k2_run(["copybook", "layout", "--copybook=help"])
  inspect(code, content="1")
  inspect(outs.length(), content="0")
}

///|
test "review14 K2: `--` 之后没有键位，`--help` 仍按多余参数报错" {
  let (code, outs, warns) = r14k2_run(["copybook", "layout", "--", "--help"])
  inspect(code, content="2")
  inspect(outs.length(), content="0")
  assert_true(
    warns.any(fn(l) { l.contains("--help") && l.contains("after '--'") }),
  )
  // `--` 之前出现帮助词仍然是帮助（终止符只切断它后面的键位）
  let (code2, outs2, _warns2) = r14k2_run([
    "copybook", "layout", "--copybook=r.cpy", "--help", "--",
  ])
  inspect(code2, content="0")
  inspect(outs2.length(), content="1")
}

///|
test "review14 K2: 未知子命令 + --help 仍按子命令错误处理" {
  // 帮助只对**已知**子命令存在；`copybook bogus --help` 的真错是子命令名。
  for tail in [["--help"], ["--bogus", "--help"], ["--copybook=x", "--help"]] {
    let (code, outs, _warns) = r14k2_run(r14k2_argv("bogus", tail))
    inspect(code, content="2")
    inspect(outs.length(), content="0")
  }
}

///|
test "review14 K2: `copybook --help` 与无参数两条老入口不回退" {
  let (code, outs, warns) = r14k2_run(["copybook", "--help"])
  inspect(code, content="0")
  inspect(warns.length(), content="0")
  inspect(outs.length(), content="1")
  for sub in subcommand_names() {
    assert_true(outs[0].contains("  copybook \{sub} "))
  }
  // 无参数仍是用法错误（打印到 stderr，exit 2）
  let (code2, outs2, warns2) = r14k2_run(["copybook"])
  inspect(code2, content="2")
  inspect(outs2.length(), content="0")
  assert_true(warns2.length() > 0)
}
