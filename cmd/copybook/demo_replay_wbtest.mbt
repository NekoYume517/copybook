// DEMO 输出回放锁（第三十七轮，补 §36.3 记的假绿通道）。
//
// ## 为什么需要它
//
// §35.0 第 1 条记过一个独立的缺陷形态：**「文档引用了工具打不出来的输出」**。
// bitnum 的 `API.md` 里那段 `$ bitnum check … → value NaN891999999` 从来跑
// 不出来，而它一直是绿的 —— 因为回放判据只覆盖 DEMO，API.md **从来没有被
// 回放过**。copybook 这边同一个坑反过来：`docs/DEMO.md` 贴了 11 个 CLI 输出块，
// 但仓里只有「文档里的测试条数」那把计数锁（`doc_test_count_lock_wbtest`），
// **没有任何东西回放过这些输出块**。于是 DEMO 的每一个字节都可以悄悄变成
// 虚构：改一个 offset、把 `1234567.89` 写成 `1235678.89`、把 exit 码从 1 写成
// 0，827 条测试一条都不会红。
//
// ## 这条锁判什么
//
// 把 DEMO 里「命令 + 紧随其后的输出块」逐块取出来，**真的跑那条命令**，
// 把实际输出与文档里的期望块**逐字节**比对，并把退出码也比对。然后断言
// **回放的块数 == 期望值**。
//
// 最后那条不是多余的：如果只写「每个块都比对通过」，那么把整个 DEMO 的输出
// 块删光、或者把解析器改坏让它一个块都收不到，判据都会以「比对了 0 块」的
// 形式全绿 —— 这正是 §35.0 第 1 条点名的失败方式。
//
// ## 是怎么做到「真的跑」的
//
// 这里没有起子进程：仓的依赖只有 `moonbitlang/x`（无 `process`），为了这条
// 判据引一个子进程依赖不合算，而且 §34.3.2 已经吃过「号称真跑、实际是源码
// 子串搜索」的亏 —— 那种写法测的是**文本**，不是**行为**。
//
// 所以走的是同一条**真的代码路径**：`main.mbt` 把整个 CLI 主体抽成
// `run_cli(args, out, diag) -> Int32`，`main` 只是
// `@sys.exit(run_cli(@env.args()[argv_prefix-1:], println, diag))`。
// 本判据直接调 `run_cli`，拿到它在**同一个进程里**写出的 stdout 行与诊断行、
// 以及它要返回的退出码。凡是 `println` 出来的东西都一模一样（`cmd_layout` /
// `cmd_decode` / `cmd_verify` 的正文全部走 `println`），凡是 `diag` 出来的
// 也一样（`diag()` 生产分支写 stderr、诊断分支进收集器）。
//
// 与「起子进程」的唯一差别是**没有真的退出进程**，而这恰恰是本判据要的：
// `@sys.exit` 之后没法继续比下一块。

///|
/// 从 `docs/DEMO.md` 里取出的一份回放任务。
struct DemoBlock {
  /// 这一块在 DEMO.md 里是第一段声明（用于报错定位）
  label : String
  /// 命令原文（`moon run cmd/copybook -- …` 的 `--` 之后那段，已切好词）
  args : Array[String]
  /// 期望的 stdout（空数组 = 这一块不声明 stdout）
  stdout_expected : Array[String]
  /// 期望的诊断行（空数组 = 这一块不声明）
  stderr_expected : Array[String]
  /// 期望的退出码；`None` = 这一块不声明退出码
  exit_expected : Int32?
}

///|
fn demo_lines_of(text : String) -> Array[String] {
  let out : Array[String] = []
  for part in text.split("\n") {
    out.push(part.to_owned())
  }
  out
}

///|
/// 把一行 `moon run cmd/copybook -- a b c` 切成 CLI 的实参表。
/// 只认这一种前缀：DEMO 里其余命令（`moon test`、`cmp`）不是本 CLI 的输出，
/// 由计数锁与文档本身负责，这里**不假装回放它们**。
fn demo_cli_args(line : String) -> Array[String]? {
  let prefix = "moon run cmd/copybook --"
  let t = line.trim()
  if !t.has_prefix(prefix) {
    return None
  }
  let rest = t[prefix.length():].trim()
  // `run_cli` 的实参表和 `main` 收到的一致：**`args[0]` 是可执行文件路径**
  // （`main` 里 index 0 放「程序自身」，`args[1]` 才是子命令）。
  // 少了这个占位，`sub` 会取到 `layout`，于是 `layout` 被当成选项名 →
  // 每一块都 exit 2（用法错误）。这是本判据第一版的实际失败方式。
  let args : Array[String] = ["cmd/copybook"]
  for tok in rest.split(" ") {
    let w = tok.trim()
    if w.length() > 0 {
      // 输出重定向（`> out.jsonl`）是 **shell 的**语法，不是 CLI 的实参：
      // 留在实参表里会让 `parse_options` 报「意料之外的参数」，回放看上去
      // 就是红的 —— 而真正的 DEMO 命令（在 shell 里）是好的。
      // 故意**不支持**重定向回放：那需要子进程或一台假文件系统，
      // 而这两者这里都没有（见文件头）。切掉之后命令本身照样回放，
      // stdout / 诊断 / 退出码一样逐字节比。
      if w == ">" || w.has_prefix(">") {
        break
      }
      args.push(w.to_owned())
    }
  }
  Some(args)
}

///|
fn demo_leading_number(s : String) -> Int32 {
  let mut n = 0
  for ch in s.to_array() {
    if ch >= '0' && ch <= '9' {
      n = n * 10 + (ch.to_int() - '0'.to_int())
    } else {
      break
    }
  }
  n
}

///|
/// `# → <文本>   exit N` 拆成 (文本, 退出码)。
fn demo_split_arrow(arrow : String) -> (String, Int32?) {
  let t = arrow.trim()
  let payload = if t.has_prefix("# →") { t[3:].trim() } else { t }
  let cs = payload.to_array()
  // 行尾是 `exit N`？
  let mut e = cs.length() - 1
  while e >= 0 && (cs[e] == ' ' || cs[e] == '\t') {
    e = e - 1
  }
  let end = e
  while e >= 0 && cs[e] >= '0' && cs[e] <= '9' {
    e = e - 1
  }
  let nstart = e + 1
  if end > e && e >= 4 {
    let before = payload[e - 4:e + 1].to_owned()
    if before == "exit " {
      let code = demo_leading_number(payload[nstart:end + 1].to_owned())
      let head = payload[:e - 4].trim_end().to_owned()
      return (head, Some(code))
    }
  }
  (payload.to_owned(), None)
}

///|
/// 解析 `docs/DEMO.md`，产出要回放的块。只认 DEMO 里实际出现的两种形态：
///
/// A. **bash 块 → 「预期：」→ 代码块**（期望是纯 stdout）
///
/// B. **bash 块里命令后跟 `# → <文本>   exit N`**（期望是诊断 + 退出码）
///
/// 两者分别比对 stdout / 诊断，不混通道 —— 混在一起会把「写错的通道」
/// 也算通过。回放正文时只看 `moon run cmd/copybook --` 开头的命令。
fn demo_parse_blocks(text : String) -> Array[DemoBlock] {
  let lines = demo_lines_of(text)
  let n = lines.length()
  let blocks : Array[DemoBlock] = []
  let mut i = 0
  let mut seq = 0
  while i < n {
    if lines[i].trim() != "```bash" {
      i = i + 1
      continue
    }
    // 收集 bash 块
    let body : Array[String] = []
    let mut j = i + 1
    while j < n && lines[j].trim() != "```" {
      body.push(lines[j])
      j = j + 1
    }
    let after_fence = j + 1
    let mut k = 0
    while k < body.length() {
      match demo_cli_args(body[k]) {
        None => ()
        Some(args) => {
          seq = seq + 1
          let label = "block #\{seq} (\{args.join(" ")})"
          // B 形态
          let mut m = k + 1
          while m < body.length() && body[m].trim().length() == 0 {
            m = m + 1
          }
          if m < body.length() && body[m].trim().has_prefix("# →") {
            let (text_part, code) = demo_split_arrow(body[m])
            blocks.push(DemoBlock::{
              label,
              args,
              stdout_expected: [],
              stderr_expected: [text_part],
              exit_expected: code,
            })
            k = k + 1
            continue
          }
          // A 形态：本 bash 块里**最后一条** CLI 命令才配得上块后的「预期 …」。
          //
          // 只认最后一条，是因为 DEMO 第 5 节写的是
          //   decode … --format jsonl > out.jsonl
          //   encode … --json out.jsonl --out roundtrip.dat
          // 两条命令、**一份**预期输出（`encode` 的）。若对块里每条命令都去
          // 找「预期」，`decode` 那条会把 `encode` 的输出块认成自己的 —— 多
          // 出一个块，而它永远比不过（decode 写的是 5 行 JSONL）。这不是
          // 假设：本判据第一版就是这么多出一块，块数从 11 涨到 12。
          let mut last_cmd = -1
          for kk = 0; kk < body.length(); kk = kk + 1 {
            if demo_cli_args(body[kk]) is Some(_) {
              last_cmd = kk
            }
          }
          if k != last_cmd {
            k = k + 1
            continue
          }
          let mut p = after_fence
          while p < n && lines[p].trim().length() == 0 {
            p = p + 1
          }
          let mut is_expect = false
          if p < n && lines[p].trim().has_prefix("预期") {
            is_expect = true
            p = p + 1
          }
          while is_expect && p < n && lines[p].trim().length() == 0 {
            p = p + 1
          }
          if is_expect && p < n && lines[p].trim() == "```" {
            let out_lines : Array[String] = []
            p = p + 1
            while p < n && lines[p].trim() != "```" {
              out_lines.push(lines[p])
              p = p + 1
            }
            if out_lines.length() > 0 {
              // **哪一块是 stdout、哪一块是 stderr**，由 DEMO 自己的措辞决定，
              // 不由「预期：」这个标题决定（第三十七轮实测）：
              //   `layout` / `decode --format table` 的正文走 `println` → stdout
              //   `verify` / `encode` 的**结论行**走 `diag` → stderr
              //     （CB-28 把 CLI 的全部诊断收敛到 `diag()`，`diag` 的生产
              //      分支就是 `eprintln`：结论行一直是 stderr 的输出）
              // 判据若把它们一律当成 stdout 来比，被标记红的会是**文档写错了
              // 通道**这件事，而回放锁本身永远判不出来 —— 那反而是对的：
              // 它逼我们把「脚本里怎么取这一行」写清楚（DEMO 该注明 `2>&1`）。
              let sub = if args.length() > 1 { args[1] } else { "" }
              let expect_diag = sub == "verify" || sub == "encode"
              blocks.push(DemoBlock::{
                label,
                args,
                stdout_expected: if expect_diag {
                  []
                } else {
                  demo_anchor(out_lines)
                },
                stderr_expected: if expect_diag {
                  demo_anchor(out_lines)
                } else {
                  []
                },
                exit_expected: Some(0),
              })
            }
          }
          // 取不到期望块时**不入表**：块数断言会发现「能取的变少了」。
          // 这条路径同时是判据的自检：把 DEMO 的输出块删掉，块数立刻掉。
        }
      }
      k = k + 1
    }
    i = after_fence
  }
  blocks
}

///|
/// 把 DEMO 里块尾的**空行**剥掉再当期望值。
///
/// 为什么不能直接拿代码块的原文：Markdown 的代码块在 `\n```\n` 结束解析，
/// 块尾那个换行是**围栏的语法**，不是输出的一部分；而 `println` 每条
/// 语句恒带一个换行，两者一比就永远差一个 `\n`。剥尾部空行是唯一不依赖
/// 文件末尾换行数的比较口径。**中间的行（含中间空行）一个字节都不动**：
/// `verify` 与 `decode --format table` 的正文里确实有空白行。
fn demo_anchor(lines : Array[String]) -> Array[String] {
  let out : Array[String] = []
  for l in lines {
    out.push(l)
  }
  let mut end = out.length()
  while end > 0 && out[end - 1].trim().length() == 0 {
    end = end - 1
  }
  let trimmed : Array[String] = []
  for i = 0; i < end; i = i + 1 {
    trimmed.push(out[i])
  }
  trimmed
}

///|
/// 逐块回放：跑命令，比 stdout / 诊断 / 退出码。
///
/// 返回 (回放块数, 失败描述列表)。**两者都返回**：调用方必须自己断言块数，
/// 这样「块被删光」与「块都通过」不可区分 —— 判据才能证伪。
fn demo_replay(blocks : Array[DemoBlock]) -> (Int32, Array[String]) {
  let failures : Array[String] = []
  let mut played = 0
  for b in blocks {
    let outs : Array[String] = []
    let prev = diag_capture_begin()
    let code = run_cli(b.args, s => outs.push(s), _ => ())
    let diags = diag_capture_end(prev)
    played = played + 1
    // 1. 退出码
    match b.exit_expected {
      Some(want) =>
        if code != want {
          failures.push("\{b.label}: expected exit \{want}, got \{code}")
        }
      None => ()
    }
    // 2. stdout 逐字节
    if b.stdout_expected.length() > 0 {
      let want_text = b.stdout_expected.join("\n")
      let got_text = outs.map(fn(s) { s.trim_end(chars="\n") }).join("\n")
      if want_text != got_text {
        failures.push(
          "\{b.label}: stdout differs\n--- expected ---\n\{want_text}\n--- actual ---\n\{got_text}",
        )
      }
    }
    // 3. 诊断逐字节
    if b.stderr_expected.length() > 0 {
      let want_text = b.stderr_expected.join("\n")
      let got_text = diags.map(fn(s) { s.trim_end(chars="\n") }).join("\n")
      if want_text != got_text {
        failures.push(
          "\{b.label}: diagnostics differ\n--- expected ---\n\{want_text}\n--- actual ---\n\{got_text}",
        )
      }
    }
  }
  (played, failures)
}

///|
/// 回放**之前**要准备的东西 —— 目前只有一件事：让重定向目标真的存在。
///
/// DEMO 第 7 节写着
///
///     moon run cmd/copybook -- decode … --data empty.dat
///     # → decode: data file 'empty.dat' is empty (expected 54-byte records)
///
/// 这里的 `empty.dat` / `short.dat` 是**上一行命令的产物**（`> empty.dat`），
/// 而 shell 重定向不进 CLI 的实参表。不补出这两个文件，回放看到的是
/// `cannot read data file 'empty.dat'` —— 一条**与文档无关**的差异。
/// 所以这里显式造出它们，文件内容与 DEMO 的说明完全一致
/// （0 字节 / 20 字节），失败时清掉，不污染工作区。
fn demo_prepare_redirect_targets() -> Array[String] {
  let created : Array[String] = []
  // 0 字节：`> empty.dat` 之后 decode 看到的就是空文件
  try {
    @fs.write_bytes_to_file("empty.dat", Bytes::make(0, b'\x00'))
    created.push("empty.dat")
  } catch {
    _ => ()
  }
  // 20 字节：DEMO 说 "got 20"，内容无关紧要（只测长度），用 EBCDIC 'A'
  let short : Array[Byte] = []
  for i = 0; i < 20; i = i + 1 {
    short.push(b'\xC1')
  }
  try {
    @fs.write_bytes_to_file("short.dat", Bytes::from_array(short))
    created.push("short.dat")
  } catch {
    _ => ()
  }
  // `encode --json out.jsonl` 的输入：由 decode 那一步在 shell 里产出。
  // 这里直接跑同一条 decode 生成它（与 DEMO 第 5 节的命令逐字相同）——
  // 否则这条 encode 永远只报 `cannot read json file 'out.jsonl'`。
  let outs : Array[String] = []
  let prev = diag_capture_begin()
  let _ = run_cli(
    [
      "cmd/copybook", "decode", "--copybook", "examples/customer.cpy", "--data",
      "examples/customer.dat", "--format", "jsonl",
    ],
    s => outs.push(s),
    _ => (),
  )
  let _ = diag_capture_end(prev)
  if outs.length() > 0 {
    try {
      @fs.write_string_to_file("out.jsonl", outs.join(""))
      created.push("out.jsonl")
    } catch {
      _ => ()
    }
  }
  // `encode` 那一块自己会写出 `roundtrip.dat`（DEMO 第 5 节那两条命令里
  // 第二条的 `--out`）。它不在「回放前要准备」之列，但**回放结束后必须清掉**，
  // 否则每跑一次 `moon test` 就往工作区丢一个未跟踪文件 —— 实测第一版漏了。
  created.push("roundtrip.dat")
  created
}

///|
fn demo_cleanup(paths : Array[String]) -> Unit {
  for p in paths {
    @fs.remove_file(p) catch {
      _ => ()
    }
  }
}

///|
/// DEMO.md 里必须被回放的块数 —— **期望值写死在这里**。
///
/// 11 = 5 个 A 形态（layout customer / decode table / verify / encode /
///          layout order / layout redefines 里实际带输出块的那几个）
///      + 5 个 B 形态（empty / short / nope.cpy / missing --copybook /
///          bad --format 等错误行）。
/// 少一块就红：这正是「块被删掉后判据以 0 块全绿」的防线（§35.0 第 1 条）。
const DEMO_EXPECTED_BLOCKS : Int32 = 11

///|

///|
test "docs: DEMO.md 的每一个 CLI 输出块都被逐字节回放过（且块数 == 11）" {
  let text = @fs.read_file_to_string("docs/DEMO.md") catch { _ => "" }
  assert_true(text.length() > 0)
  let blocks = demo_parse_blocks(text)
  // 解析器自身的哨兵：真读到了 11 块才算这轮比对有意义
  assert_eq(blocks.length(), DEMO_EXPECTED_BLOCKS)
  let created = demo_prepare_redirect_targets()
  let (played, failures) = demo_replay(blocks)
  demo_cleanup(created)
  assert_eq(played, DEMO_EXPECTED_BLOCKS)
  if failures.length() > 0 {
    fail(failures.join("\n\n"))
  }
}

///|
test "docs: DEMO 回放锁能证伪 —— 改一个字节必须红" {
  // 把 DEMO 里真实存在的 `LENGTH: 54 bytes` 改成 `LENGTH: 55 bytes`，
  // 回放必须报 stdout 不一致。这条是「锁本身可被证伪」的自检：它同时证明
  // `demo_replay` 真的在比内容，而不是无论怎样都返回成功。
  let text = @fs.read_file_to_string("docs/DEMO.md") catch { _ => "" }
  assert_true(text.length() > 0)
  let tampered = text.replace(old="LENGTH: 54 bytes", new="LENGTH: 55 bytes")
  assert_true(tampered != text)
  let blocks = demo_parse_blocks(tampered)
  assert_eq(blocks.length(), DEMO_EXPECTED_BLOCKS)
  let (played, failures) = demo_replay(blocks)
  assert_eq(played, DEMO_EXPECTED_BLOCKS)
  assert_true(failures.length() > 0)
  assert_true(failures[0].contains("LENGTH: 55 bytes"))
}

///|
test "docs: DEMO 里删掉一个输出块会让块数断言红" {
  // 把 `verify: 5 record(s) OK` 那个块整块删掉（连命令带期望），
  // 剩余块应当仍是自洽的 —— 只是**少了一块**。若判据只写「每块都比对通过」，
  // 这时会全绿；块数断言必须把它抓住。
  let text = @fs.read_file_to_string("docs/DEMO.md") catch { _ => "" }
  assert_true(text.length() > 0)
  let keep : Array[String] = []
  let mut skipping = false
  let mut dropped = false
  for l in demo_lines_of(text) {
    if l.trim() ==
      "moon run cmd/copybook -- verify --copybook examples/customer.cpy --data examples/customer.dat" {
      skipping = true
      dropped = true
      continue
    }
    if skipping {
      if l.trim() == "```" {
        skipping = false
      }
      continue
    }
    keep.push(l)
  }
  assert_true(dropped)
  let blocks = demo_parse_blocks(keep.join("\n"))
  assert_true(blocks.length() < DEMO_EXPECTED_BLOCKS)
}

///|
/// 测试里「不关心 stdout」的出口。`cmd_*` 把正文交给 `out` 之后，既有判据
/// 只关心返回值，统一传这个函数即可 —— 语义与抽取前的 `println` 对返回值
/// **毫无影响**（`cmd_*` 的返回值从来不看写没写成功）。
fn test_out(_text : String) -> Unit {

}
