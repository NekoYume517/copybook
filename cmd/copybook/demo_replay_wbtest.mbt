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
/// 回放用的**私有工作目录**（CB-34，2026-11-30 第二轮）。
///
/// ## 为什么必须隔离
///
/// 上一版把 `empty.dat` / `short.dat` / `out.jsonl` 直接造在**仓根**（相对
/// 路径落到当前工作目录），再无条件 `remove_file` 掉 —— 于是 `moon test`
/// 会**删掉/覆盖用户在仓根自己的同名文件**。外部复测实测：跑完测试通过，
/// 但 `out.jsonl`、`roundtrip.dat`、`empty.dat`、`short.dat` 四个文件没了，
/// 其中前两个是用户的。这是测试在越权改用户的工作区，必须根治。
///
/// ## 为什么是 `_build/copybook_demo_replay/`（固定路径）而不是系统临时目录
///
/// 1. `moonbitlang/x/fs` **没有** `mkdtemp` / `getcwd` 原语（只有
///    `create_dir` / `remove_dir` / `is_dir` / `path_exists`），拼系统临时目录
///    要么加依赖、要么读 `%TEMP%` 环境变量 —— 前者为一个名字不值，后者在
///    wasm 后端下不保证有。
/// 2. `_build/` 已被 `.gitignore` 忽略，放这里**天然不会污染 `git status`**，
///    且是**固定路径**（可重现、CI 上可清理、不跨会话累积随机目录）——
///    与 lincheck 的 `_build/lincheck_cli_test/` 同一套做法。
/// 3. 固定路径 + 每次进来先 `remove_dir` 清空，同一次 `moon test` 里三个
///    测试先后各跑一次也不会互相看到对方的残留。
///
/// ## 路径怎么回指仓根
///
/// `run_cli` 的实参里写的是 `docs/DEMO.md`、`examples/customer.cpy` 这种
/// **仓根相对路径**，而 `@fs` 与 CLI 的读文件都是**相对当前工作目录**解析的
/// （没有 cwd 参数，`@fs` 也没有 chdir）。所以**不能**真的把进程 cwd 切走
/// （MoonBit 没有可靠的可重入 chdir，且会影响同进程其他测试）。
///
/// 做法是（方案 A）：把**要写**的实参值（`--out` / `--json`，以及 `--data`
/// 指向回放自造产物的那两个）改写成 `_build/copybook_demo_replay/<name>`，
/// 把**只读输入**（`--copybook examples/...`、`--data examples/...`）原样保留
/// （它们从仓根读）。这样写全部落进私有目录、仓根一个字节都不碰，读仍走
/// 仓根相对路径、不用复制 `examples/*`，清理只需删私有目录本身。
struct DemoReplayDir {
  /// 相对仓根的私有目录路径（**写**目标 + 自造产物）
  path : String
  /// 这次回放的**读基准**（`""` = 真实仓根）。
  ///
  /// CB-34d：哨兵判据需要在一个「与回放作用域重叠、但又不是真实仓根」的地方
  /// 放用户文件。做法是建一个沙盒目录，把 `examples/*` 的只读输入复制进去，
  /// 再把 `root` 指到那里 —— 于是回放读沙盒、写私有目录，
  /// **真实仓根一个字节都不碰**；而若 `demo_rewrite_args` 哪天坏掉
  /// （不再把写重定向到私有目录），写就会落到 `root` 这个沙盒上，
  /// 哨兵立刻被撞坏 → 判据红。这样既有牙齿，又不拿真实文件当实验品。
  root : String
}

///|
/// 私有回放目录的固定相对路径。改这里要同步改 `demo_prepare` /
/// `rewrite_args` 里对文件名的假设（它们都经由 `d.file(...)`，所以只改这一处）。
const DEMO_REPLAY_DIR : String = "_build/copybook_demo_replay"

///|
/// 建/清空私有回放目录。`path_exists` 再 `create_dir`，不假设目录已存在
/// （`_build` 可能被 `rm -rf` 过）；已存在则先删，防上次崩溃残留。
fn demo_replay_dir_new() -> DemoReplayDir {
  let path = DEMO_REPLAY_DIR
  @fs.create_dir("_build") catch {
    _ => ()
  }
  @fs.remove_dir(path) catch {
    _ => ()
  }
  @fs.create_dir(path) catch {
    _ => ()
  }
  DemoReplayDir::{ path, root: "", }
}

///|
/// 沙盒目录：**替身仓根**，给哨兵判据用。
///
/// 里面放两样东西：
///   * `examples/` 下的只读输入（复制自真实仓根 —— 它们很小，四个文件合计
///     不到 20 KB；复制换来的是「回放全程不读真实仓根」）；
///   * 判据自己的哨兵文件（由调用方写，**二进制**，不经过任何文本编解码）。
///
/// 回放时 `root` 指向它，`path` 仍是 `_build/copybook_demo_replay` ——
/// 读写都在 `_build/` 下，真实仓根不参与。
const DEMO_SANDBOX_DIR : String = "_build/copybook_demo_sandbox"

///|
/// 建（并清空）沙盒目录 + 复制只读输入。
///
/// 复制的输入清单是 `docs/DEMO.md` 里所有 `--copybook` / `--data` 指向的
/// **真实存在**的文件：`examples/customer.cpy`、`examples/customer.dat`、
/// `examples/order.cpy`、`examples/redefines.cpy`。
/// `nope.cpy` 是 DEMO 故意引用的不存在文件（测错误路径），**不复制** ——
/// 复制了反而会把「找不到文件」这条行为测没了。
fn demo_sandbox_dir_new() -> DemoReplayDir {
  let root = DEMO_SANDBOX_DIR
  @fs.create_dir("_build") catch {
    _ => ()
  }
  @fs.remove_dir(root) catch {
    _ => ()
  }
  @fs.create_dir(root) catch {
    _ => ()
  }
  @fs.create_dir("\{root}/examples") catch {
    _ => ()
  }
  for
    name in [
      "examples/customer.cpy", "examples/customer.dat", "examples/order.cpy", "examples/redefines.cpy",
    ] {
    let bytes = @fs.read_file_to_bytes(name) catch {
      _ => abort("sandbox: cannot read input \{name}")
    }
    @fs.write_bytes_to_file("\{root}/\{name}", bytes) catch {
      _ => abort("sandbox: cannot copy input \{name}")
    }
  }
  let path = DEMO_REPLAY_DIR
  @fs.remove_dir(path) catch {
    _ => ()
  }
  @fs.create_dir(path) catch {
    _ => ()
  }
  DemoReplayDir::{ path, root, }
}

///|
/// 沙盒里的文件路径（哨兵就写在这里，**字节级**读写，不经文本编解码）。
fn demo_sandbox_file(d : DemoReplayDir, name : String) -> String {
  "\{d.root}/\{name}"
}

///|
/// 删掉沙盒与私有目录。两者都在 `_build/` 下，不碰仓根。
fn demo_sandbox_cleanup(d : DemoReplayDir) -> Unit {
  @fs.remove_dir(d.path) catch {
    _ => ()
  }
  @fs.remove_dir(d.root) catch {
    _ => ()
  }
}

///|
/// 把回放目录里的文件名拼成仓根相对路径（`_build/copybook_demo_replay/<name>`）。
fn demo_dir_file(d : DemoReplayDir, name : String) -> String {
  "\{d.path}/\{name}"
}

///|
/// 删掉整个私有目录（含里面所有文件）。**只删这个目录**，绝不碰仓根。
fn demo_dir_cleanup(d : DemoReplayDir) -> Unit {
  @fs.remove_dir(d.path) catch {
    _ => ()
  }
}

///|
/// 把一条 DEMO 命令的实参改写成「写进私有目录、读仍走仓根」。
///
/// 规则（只改**值**是路径的选项，且只改那些会**写**的）：
///   * `--out <p>` / `--json <p>`：写目标 → 私有目录里的同名文件；
///   * `--data <p>`：若文件名是回放自造的产物（`empty.dat` / `short.dat` /
///     `out.jsonl`），改指私有目录里 `demo_prepare` 造好的那份；其余
///     `--data examples/...` 是仓根只读输入，原样保留。
///   * `--copybook <p>` 等其余：**读**输入，按 `d.root` 加前缀
///     （`root` 为空时就是原样走仓根）。
fn demo_rewrite_args(d : DemoReplayDir, args : Array[String]) -> Array[String] {
  let out : Array[String] = []
  let mut i = 0
  while i < args.length() {
    let a = args[i]
    out.push(a)
    if (a == "--out" || a == "--json") && i + 1 < args.length() {
      // 写目标：改指私有目录里的同名文件
      i = i + 1
      out.push(demo_dir_file(d, demo_basename(args[i])))
    } else if a == "--data" && i + 1 < args.length() {
      i = i + 1
      let v = args[i]
      // 回放自造的输入文件（DEMO 里由 `> empty.dat` 之类产出）改指私有目录；
      // 其余 `--data`（`examples/customer.dat`）是**只读输入**，按沙盒加前缀。
      //
      // **带目录成分的值一律按只读输入走**（2026-12-12 第十轮评审）：DEMO 第 7 节
      // 的两个畸形夹具现在是真的入库文件（`examples/empty.dat` 0 字节、
      // `examples/short.dat` 20 字节），文档里写的就是这个路径。若还按 basename
      // 改写，诊断里会出现私有目录名，与文档逐字比对就永远不等 —— 而这里要锁的
      // 恰恰是「消息引用的是用户传的那个值」。`demo_strip_dir` 会把沙盒前缀剥掉，
      // 剩下的 `examples/empty.dat` 与 DEMO 原文逐字对上。
      let base = demo_basename(v)
      let has_dir = v.contains("/") || v.contains("\\")
      if !has_dir &&
        (base == "empty.dat" || base == "short.dat" || base == "out.jsonl") {
        out.push(demo_dir_file(d, base))
      } else {
        out.push(demo_read_path(d, v))
      }
      // `--copybook` 等只读输入：按沙盒加前缀
    } else if a == "--copybook" && i + 1 < args.length() {
      i = i + 1
      out.push(demo_read_path(d, args[i]))
    }
    i = i + 1
  }
  out
}

///|
/// 只读输入的实际路径：`root` 非空（沙盒模式）时加前缀，空则原样（真实仓根）。
///
/// 不存在于沙盒的文件（`nope.cpy`）**照样加前缀** —— 那正是 DEMO 要测的
/// 「文件不存在」这条路径，前缀加不加都不存在，行为一致。
fn demo_read_path(d : DemoReplayDir, p : String) -> String {
  if d.root.length() == 0 {
    p
  } else {
    "\{d.root}/\{p}"
  }
}

///|
/// 取路径的最后一段（不引入 `@path` 依赖，只为几个固定文件名）。
fn demo_basename(p : String) -> String {
  let cs = p.to_array()
  let mut start = 0
  for i = 0; i < cs.length(); i = i + 1 {
    if cs[i] == '/' || cs[i] == '\\' {
      start = i + 1
    }
  }
  p[start:].to_owned()
}

///|
/// 在私有目录里造出回放需要的产物文件（**全部落进 `d`，不碰仓根**）。
///
/// DEMO 第 5/7 节里 `empty.dat` / `short.dat` / `out.jsonl` 是**上一行命令
/// 的产物**（shell 重定向 `> empty.dat`），而 shell 重定向不进 CLI 的实参表。
/// 不补出它们，回放看到的是 `cannot read data file 'empty.dat'` —— 一条与
/// 文档无关的差异。这里把它们造在私有目录，文件内容与 DEMO 说明一致。
fn demo_prepare(d : DemoReplayDir) -> Unit {
  // 0 字节：`> empty.dat` 之后 decode 看到的就是空文件
  @fs.write_bytes_to_file(
    demo_dir_file(d, "empty.dat"),
    Bytes::make(0, b'\x00'),
  ) catch {
    _ => ()
  }
  // 20 字节：DEMO 说 "got 20"，内容无关紧要（只测长度），用 EBCDIC 'A'
  let short : Array[Byte] = []
  for i = 0; i < 20; i = i + 1 {
    short.push(b'\xC1')
  }
  @fs.write_bytes_to_file(
    demo_dir_file(d, "short.dat"),
    Bytes::from_array(short),
  ) catch {
    _ => ()
  }
  // `encode --json out.jsonl` 的输入：由 decode 那一步在 shell 里产出。
  // 这里直接跑同一条 decode 生成它（与 DEMO 第 5 节的命令逐字相同），
  // 输出落到私有目录的 out.jsonl。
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
    @fs.write_string_to_file(demo_dir_file(d, "out.jsonl"), outs.join("")) catch {
      _ => ()
    }
  }
}

///|
/// 把一行输出里的私有回放目录前缀剥掉，**之后**才与 DEMO 比对。
///
/// ## 为什么必须剥
///
/// 回放为了不碰仓根，把 `--out` / `--json` / 那两个自造 `--data` 的值改写成
/// `_build/copybook_demo_replay/<name>`（见 `demo_rewrite_args`）。而 CLI 的
/// 诊断会原样引用那个路径：
///
///     encoded 5 record(s), 270 bytes -> _build/copybook_demo_replay/roundtrip.dat
///     decode: data file '_build/copybook_demo_replay/empty.dat' is empty (...)
///
/// 而 `docs/DEMO.md` 写的是裸文件名（`-> roundtrip.dat`、`'empty.dat'`）。
/// 不剥就会报「diagnostics differ」，差异只在隔离目录这层**实现手段**上，
/// 与文档承诺的行为无关。
///
/// ## 剥掉会不会让判据变松
///
/// 会松掉一部分，但松的正好是「文档**不该**承诺的那部分」：DEMO 从没写过
/// 「输出路径必须是 `roundtrip.dat`（相对仓根）」。真正该锁的是「消息里引用
/// 的是**用户传的那个 `--out` 值**」—— 而这一点在改写之后依然被逐字节比对
/// （因为前缀剥掉后剩下的 `roundtrip.dat` 就是 DEMO 里的那个名字，若 CLI 改成
/// 硬写别的名字，剥完仍然不等）。
/// 换句话说：剥的是**目录**，文件名与全部措辞仍逐字节锁着。
fn demo_strip_dir(d : DemoReplayDir, s : String) -> String {
  let a = s.replace(old="\{d.path}/", new="")
  if d.root.length() == 0 {
    a
  } else {
    a.replace(old="\{d.root}/", new="")
  }
}

///|
/// 逐块回放：跑命令，比 stdout / 诊断 / 退出码。所有**写**都落进 `d`。
///
/// 返回 (回放块数, 失败描述列表)。**两者都返回**：调用方必须自己断言块数，
/// 这样「块被删光」与「块都通过」不可区分 —— 判据才能证伪。
fn demo_replay(
  d : DemoReplayDir,
  blocks : Array[DemoBlock],
) -> (Int32, Array[String]) {
  let failures : Array[String] = []
  let mut played = 0
  for b in blocks {
    let outs : Array[String] = []
    let prev = diag_capture_begin()
    let code = run_cli(demo_rewrite_args(d, b.args), s => outs.push(s), _ => ())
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
      let got_text = outs
        .map(fn(s) { demo_strip_dir(d, s).trim_end(chars="\n") })
        .join("\n")
      if want_text != got_text {
        failures.push(
          "\{b.label}: stdout differs\n--- expected ---\n\{want_text}\n--- actual ---\n\{got_text}",
        )
      }
    }
    // 3. 诊断逐字节
    if b.stderr_expected.length() > 0 {
      let want_text = b.stderr_expected.join("\n")
      let got_text = diags
        .map(fn(s) { demo_strip_dir(d, s).trim_end(chars="\n") })
        .join("\n")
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
/// 一次**隔离**的回放：建私有目录 → 造产物 → 回放 → 清目录。
///
/// 清理放在**回放之后无条件执行**（`demo_replay` 与 `demo_prepare` 都不 raise：
/// 它们内部对每个 `@fs` 调用都 `catch` 掉了，`run_cli` 也不向调用方抛），
/// 所以这里不需要 try/finally 的异常路径；即便将来 `run_cli` 变成会抛，
/// 也只需在调用点包一层 `catch { e => demo_dir_cleanup(d); raise e }`。
/// 仓根一个字节都不碰 —— 所有写都在 `d` 里，清理只删 `d` 本身。
fn demo_replay_isolated(blocks : Array[DemoBlock]) -> (Int32, Array[String]) {
  let d = demo_replay_dir_new()
  demo_prepare(d)
  let r = demo_replay(d, blocks)
  demo_dir_cleanup(d)
  r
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
  // 全部写进 `_build/copybook_demo_replay/`，仓根一个字节都不碰（CB-34）
  let (played, failures) = demo_replay_isolated(blocks)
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
  let (played, failures) = demo_replay_isolated(blocks)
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
/// CB-34 的**哨兵判据**：回放**不许**删/改"用户目录"里已有的同名文件。
///
/// ## 三轮才收口的历史（这条判据自己出过两次事，值得留着）
///
/// 1. `b0e2b47` 的回放把产物造在**真实仓根**再无条件删 → 用户文件全没。
/// 2. `e3ff5d5` 把回放隔离到 `_build/`，但**这条判据自己**为了占名字，
///    在真实仓根覆盖再删除用户文件 → 同一形状，肇事者从回放换成了判据。
/// 3. `7e36e77` 加了「备份 → 占用 → 恢复」，但备份/恢复走的是
///    `read_file_to_string` / `write_string_to_file`（**UTF-8 文本**）——
///    二进制用户文件被这一趟往返改坏：270 字节的 `roundtrip.dat` 变成 268/271，
///    3 字节的 `E1 E2 E3` 变成一个 `?`。**纯文本 `out.jsonl` 没事**，
///    所以只看 jsonl 的验证会漏。测试仍然全绿。
///
/// ## 现在这条判据的形态（CB-34d）
///
/// **完全不碰真实仓根**：建一个沙盒目录 `_build/copybook_demo_sandbox/`，
/// 把 `examples/*` 的只读输入复制进去，让回放的**读基准**指向它（`d.root`），
/// 哨兵也放在那里。
///
/// 而且哨兵是**字节**（不是 `String`）—— 里面故意塞入非 UTF-8 序列
/// （`0xE1 0xE2 0xE3`、`0x00`、`0xFF`）。任何"把文件当文本读进来再写回去"
/// 的实现都会在它上面翻车，这正是第 3 代踩到的那个坑。
///
/// 判据仍有牙齿：若 `demo_rewrite_args` 哪天不再把**写**重定向到私有目录，
/// 写就会落到读基准（= 沙盒），哨兵立刻被撞坏 → 红。
/// 只是这次的"实验品"是沙盒里的替身，而不是真实文件。
test "docs: DEMO 回放不删不覆盖用户目录里已有的同名文件（CB-34）" {
  let text = @fs.read_file_to_string("docs/DEMO.md") catch { _ => "" }
  assert_true(text.length() > 0)
  let blocks = demo_parse_blocks(text)
  assert_eq(blocks.length(), DEMO_EXPECTED_BLOCKS)

  // 沙盒 = 替身仓根。读写都在 `_build/` 下，真实仓根不参与。
  let d = demo_sandbox_dir_new()

  // 四个哨兵，**字节级**，故意含非 UTF-8 与零字节。
  let sentinels : Array[(String, Bytes)] = [
    ("out.jsonl", b"{\"A\":\"AB\"}\n"),
    (
      "roundtrip.dat",
      Bytes::from_array([
        b'\x00', b'\xE1', b'\xE2', b'\xE3', b'\xFF', b'\xD9', b'\x00', b'\xC1', b'\xC2',
        b'\xC3', b'\x40', b'\x80', b'\xFE',
      ]),
    ),
    ("empty.dat", Bytes::from_array([b'\xE1', b'\xE2', b'\xE3'])),
    ("short.dat", Bytes::from_array([b'\xFF', b'\x00', b'\xD9'])),
  ]
  for pair in sentinels {
    let (name, body) = pair
    @fs.write_bytes_to_file(demo_sandbox_file(d, name), body) catch {
      _ => abort("cannot create sentinel \{name}")
    }
  }
  // 回放：**完整流程**（prepare + replay），与 `demo_replay_isolated` 一致。
  // 只调裸 `demo_replay` 是不够的：`demo_prepare` 会把 `out.jsonl` / `short.dat`
  // / `empty.dat` 重造到写目标里 —— 那正是「回放会写同名文件」的主要来源，
  // 漏了它这条判据就是空转的（实测：只调 `demo_replay` 时，即便把写目标与
  // 读基准设成同一个目录，哨兵也不会被撞，测试照样绿）。
  demo_prepare(d)
  let _ = demo_replay(d, blocks)
  // 读回（字节），随后立刻清理沙盒，**然后**才断言 —— 顺序与 CB-34b 一致：
  // 断言一旦 fail 就跳过它后面的一切，这里已经没有"需要恢复"的东西了
  // （沙盒整个删掉即可），所以清理放在断言前才不会留下垃圾。
  let survivors : Array[(String, Bytes?)] = []
  for pair in sentinels {
    let (name, _) = pair
    let got = Some(@fs.read_file_to_bytes(demo_sandbox_file(d, name))) catch {
      _ => None
    }
    survivors.push((name, got))
  }
  demo_sandbox_cleanup(d)
  // 断言：还在、字节一字不差。
  for i, pair in sentinels {
    let (name, body) = pair
    match survivors[i].1 {
      None => fail("CB-34: replay DELETED the sentinel \{name}")
      Some(got) =>
        if got != body {
          fail(
            "CB-34: replay MODIFIED the sentinel \{name} (\{body.length()} B -> \{got.length()} B). A ``text`` round-trip would do exactly this to non-UTF-8 bytes.",
          )
        }
    }
  }
}

///|
/// 测试里「不关心 stdout」的出口。`cmd_*` 把正文交给 `out` 之后，既有判据
/// 只关心返回值，统一传这个函数即可 —— 语义与抽取前的 `println` 对返回值
/// **毫无影响**（`cmd_*` 的返回值从来不看写没写成功）。
fn test_out(_text : String) -> Unit {

}
