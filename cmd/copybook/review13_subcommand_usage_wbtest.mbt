// 第十二轮评审 D2：`--help` / usage 与实际接受的选项不一致。
//
// ## 缺陷形态（实测）
//
// a) `copybook --help` 的用法行里，`verify` 写的是
//        copybook verify --copybook <file.cpy> --data <file.dat>
//    可是 `verify --record-length 54` **实际被接受并 exit 0**；同一件事在
//    报错里说的又是另一套：
//        error: 'verify' accepts: --copybook, --data, --record-length, --float-mode
//    也就是说：白名单、usage、报错文案是**三个书写点**，usage 那个漂了。
//
// b) `copybook layout --help` → `error: unknown option '--help'` **exit 2**，
//    而 `copybook --help` **exit 0**。同一个工具里「怎么看帮助」有两个答案。
//
// ## 修法
//
// 用法行不再手写：每个子命令的选项签名只有一张表（`option_signatures`），
// `allowed_options`（白名单）与 `usage_text()` / 子命令帮助都从它渲染，
// 所以「usage 里出现的选项集合 == 白名单集合」是**构造上**成立，而不是靠
// 人记得同步。
//
// 另外子命令位置认 `--help` / `-h` / `help`，打印**这个子命令**的用法 exit 0。
// 只认 rest[0]：值位上的 `--help`（`--copybook --help`）是 `parse_options`
// 的明确判据，在这里抢先识别会把「缺值」这条错误静默掉。
//
// ## 判据
//
// 1. 子命令位置的三种帮助词都 exit 0，且打印的是**它自己**那一行；
// 2. 值位上的 `--help` 仍然报用法错误（不许被帮助抢先）；
// 3. 未知子命令 + `--help` 仍然是子命令错误（帮助只对已知子命令存在）；
// 4. **最重要的一条**：逐个子命令对拍「usage 行里的选项集合 == allowed_options」，
//    两侧任一方向多一个/少一个都红 —— 这条防的是同一个漂移**再次**发生；
// 5. `copybook --help` 本身仍然 exit 0，且四个子命令的用法行都在（防「修完
//    帮助入口把总帮助弄没了」）。

///|
/// 从一行用法里抽出所有 `--opt` 键：剥掉 `[` `]` 与 `metavar`。
///
/// 判据必须**从文本反推选项集合**（而不是调用法生成器问它「你印了什么」），
/// 否则「usage 漂了」这件事仍然测不出来。
fn r13_usage_keys(line : String) -> Array[String] {
  let keys : Array[String] = []
  for raw in line.split(" ") {
    let mut tok = raw.to_owned()
    if tok.has_prefix("[") {
      tok = tok[1:].to_owned()
    }
    if tok.has_suffix("]") {
      tok = tok[:tok.length() - 1].to_owned()
    }
    if tok.has_prefix("--") && !keys.contains(tok) {
      keys.push(tok)
    }
  }
  keys
}

///|
/// 在整份 usage 正文里找某个子命令的用法行（`  copybook <sub> ...`）。
fn r13_usage_line(full : String, sub : String) -> String? {
  let prefix = "  copybook " + sub + " "
  let mut found : String? = None
  for line in full.split("\n") {
    if line.has_prefix(prefix) {
      found = Some(line.to_owned())
    }
  }
  found
}

///|
/// 跑一条 CLI，返回 (退出码, stdout 行, 诊断行)。
///
/// 两个出口都收进数组：`run_cli` 是 `main` 的主体，`main` 只是
/// `@sys.exit(run_cli(...))`（见 `demo_replay_wbtest.mbt` 的说明）。
fn r13_d2_run(argv : Array[String]) -> (Int32, Array[String], Array[String]) {
  let outs : Array[String] = []
  let warns : Array[String] = []
  let code = run_cli(argv, line => outs.push(line), line => warns.push(line))
  (code, outs, warns)
}

///|
test "review13 D2: 子命令位置的 --help 打印该子命令用法并 exit 0" {
  for sub in ["layout", "decode", "encode", "verify"] {
    let (code, outs, warns) = r13_d2_run(["copybook", sub, "--help"])
    if code != 0 {
      fail(
        "copybook \{sub} --help: exit \{code}, expected 0 (diag: \{warns.join(" | ")})",
      )
    }
    if outs.length() != 1 {
      fail(
        "copybook \{sub} --help: \{outs.length()} stdout line(s), expected 1",
      )
    }
    let usage = outs[0]
    // 打印的必须是**这个**子命令的用法行
    match r13_usage_line(usage, sub) {
      Some(_) => ()
      None =>
        fail(
          "copybook \{sub} --help 没有打印它自己的用法行: \{usage}",
        )
    }
    // 而且只有它自己那一行：不把别的子命令堆进来
    for other in ["layout", "decode", "encode", "verify"] {
      if other != sub {
        match r13_usage_line(usage, other) {
          Some(_) =>
            fail(
              "copybook \{sub} --help 里混进了 '\{other}' 的用法行: \{usage}",
            )
          None => ()
        }
      }
    }
    // 用法行里的选项集合 == 白名单（帮助不许和真正接受的选项说两种话）
    let keys = r13_usage_keys(
      match r13_usage_line(usage, sub) {
        Some(l) => l
        None => ""
      },
    )
    let allowed = allowed_options(sub)
    if keys.length() != allowed.length() {
      fail(
        "copybook \{sub} --help 列了 \{keys.length()} 个选项、白名单有 \{allowed.length()} 个: \{usage}",
      )
    }
    for key in allowed {
      if !keys.contains(key) {
        fail("copybook \{sub} --help 没有列出它接受的 \{key}")
      }
    }
  }
}

///|
test "review13 D2: `-h` 与 `help` 在子命令位置同样 exit 0" {
  for tok in ["-h", "help"] {
    let (code, outs, warns) = r13_d2_run(["copybook", "verify", tok])
    if code != 0 {
      fail(
        "copybook verify \{tok}: exit \{code}, expected 0 (diag: \{warns.join(" | ")})",
      )
    }
    if outs.length() != 1 {
      fail(
        "copybook verify \{tok}: \{outs.length()} stdout line(s), expected 1",
      )
    }
    if !outs[0].contains("  copybook verify ") {
      fail(
        "copybook verify \{tok} 没有打印 verify 的用法行: \{outs[0]}",
      )
    }
  }
}

///|
test "review13 D2: 值位上的 --help 仍然报用法错误（不许被帮助抢先吞掉）" {
  // `--copybook --help` 的真实错是「缺值」，不是「要看帮助」。若把
  // `--help` 做成「任何位置都抢先」，这条用户错误会被静默成一次帮助打印。
  let (code, outs, warns) = r13_d2_run([
    "copybook", "layout", "--copybook", "--help",
  ])
  inspect(code, content="2")
  inspect(outs.length(), content="0")
  assert_true(
    warns.any(fn(l) {
      l.contains("option --copybook requires a value") && l.contains("--help")
    }),
  )
}

///|
test "review13 D2: 未知子命令 + --help 仍按子命令错误处理" {
  // 帮助只对**已知**子命令存在；`copybook bogus --help` 的真错是子命令名。
  let (code, _outs, _warns) = r13_d2_run(["copybook", "bogus", "--help"])
  inspect(code, content="2")
}

///|
test "review13 D2: usage 每一行列出的选项集合 == 该子命令的白名单" {
  // **本轮最重要的一条**：D2a 的病根是「usage 手写、白名单另写」，两处漂了
  // 也没人红。这条判据把两侧逐个子命令对拍，任一方向多一个/少一个都红。
  let full = usage_text()
  for sub in ["layout", "decode", "encode", "verify"] {
    let line = match r13_usage_line(full, sub) {
      Some(l) => l
      None => fail("usage 里没有 '\{sub}' 的用法行")
    }
    let from_usage = r13_usage_keys(line)
    let allowed = allowed_options(sub)
    // usage 少列了白名单里有的（D2a 就是这一侧：verify 漏了 --record-length）
    for key in allowed {
      if !from_usage.contains(key) {
        fail("usage 的 '\{sub}' 行没有列出它接受的 \{key}: \{line}")
      }
    }
    // usage 多列了白名单没有的（另一侧：让用户以为能传）
    for key in from_usage {
      if !allowed.contains(key) {
        fail(
          "usage 的 '\{sub}' 行列出了它并不接受的 \{key}: \{line}",
        )
      }
    }
    if from_usage.length() != allowed.length() {
      fail(
        "usage 的 '\{sub}' 行写了 \{from_usage.length()} 个选项、白名单有 \{allowed.length()} 个: \{line}",
      )
    }
  }
}

///|
test "review13 D2: `copybook --help` 仍 exit 0，四个子命令的用法行都在" {
  let (code, outs, warns) = r13_d2_run(["copybook", "--help"])
  inspect(code, content="0")
  inspect(warns.length(), content="0")
  inspect(outs.length(), content="1")
  for sub in ["layout", "decode", "encode", "verify"] {
    match r13_usage_line(outs[0], sub) {
      Some(_) => ()
      None => fail("`copybook --help` 里没有 '\{sub}' 的用法行")
    }
  }
  // 没有固定成「四条」以外的数量：用法行数必须等于子命令数
  let mut lines = 0
  for line in outs[0].split("\n") {
    if line.has_prefix("  copybook ") {
      lines = lines + 1
    }
  }
  inspect(lines, content="4")
}
