// 第十二轮评审 D1：`encode --out` 与 `--json` 是**同一个文件的另一种拼写**
// 时，旧实现仍然原地覆盖输入，exit 0。
//
// ## 缺陷形态（实测）
//
// 变体 1（中段 `.`）：
//
//     copybook encode --copybook r.cpy --json d\rows.jsonl --out d\.\rows.jsonl
//
// 旧实现 exit 0，`encoded 1 record(s), 54 bytes`，那份 267 字节 JSONL 被原地
// 写成 54 字节 EBCDIC。
//
// 变体 2（绝对 vs 相对）：
//
//     --json ..\_scratch\rows.jsonl --out D:\…\_scratch\rows.jsonl
//
// 同型：exit 0，输入被覆盖。
//
// 对照组（这两条本来就正确，第九/十轮修的）：完全同拼写、只差大小写，都
// exit 2 且一个字节都不写。
//
// ## 为什么是漏判
//
// `API.md` 声明的边界是「不 realpath、不解符号链接」：比较必须是**词法**的。
// 中段 `.`（`d\.\x`）与「绝对/相对同一文件」都是词法上就能判定的同一性，
// 却被漏了 —— 上一版只剥**前缀** `./`，而且比较的是裸字符串（相对路径没有
// CWD 前缀，和绝对拼法永远不相等）。
//
// ## 修法
//
// `path_identity`：归一拼写（分量折叠丢 `.` 与空段）→ 相对路径补 CWD 前缀
// → 再按分量折 `..`（纯出栈，`..\_scratch\x` 里的 `..` 要吃掉 CWD 的最后一段）。
// 仍然不 realpath、不解符号链接。
//
// 判据全部是**行为级**的：真的写临时文件、真的跑 `run_cli`（`main` 里的
// `@sys.exit` 在进程内测不了退出码，但 `run_cli` 返回的就是那个码，见
// `demo_replay_wbtest.mbt` 的说明），真的比对输入文件的字节。

///|
/// 本轮判据的临时目录（`_build/` 已在 .gitignore 里）。
const R13_DIR : String = "_build/review13_d1"

///|
/// 4 字节定长记录的 copybook：`A` 两字节 + `B` 两位数字。
const R13_CPY_TEXT : String = "01 R.\n  05 A PIC X(2).\n  05 B PIC 9(2).\n"

///|
/// 上面那份 copybook 的单条记录（就是 `decode` 的渲染器写出来的那一行）。
const R13_JSONL_TEXT : String = "{\"R.A\":\"AB\",\"R.B\":12}\n"

///|
/// 写好一对输入文件，返回 copybook 路径。`json_path` 由调用方给：有的判据
/// 要的是 `/` 分隔的路径，有的要 `\` 分隔（绝对 vs 相对那一条）。
fn r13_write_inputs(tag : String, json_path : String) -> String {
  @fs.create_dir(R13_DIR) catch {
    _ => ()
  }
  let cpy = R13_DIR + "/r13_" + tag + ".cpy"
  @fs.write_string_to_file(cpy, R13_CPY_TEXT) catch {
    _ => abort("review13 D1: cannot write \{cpy}")
  }
  @fs.write_string_to_file(json_path, R13_JSONL_TEXT) catch {
    _ => abort("review13 D1: cannot write \{json_path}")
  }
  cpy
}

///|
/// 读文件字节；读不到时返回空（判据会因此报「字节变了」，不会静默通过）。
fn r13_read(path : String) -> Bytes {
  try @fs.read_file_to_bytes(path) catch {
    _ => b""
  } noraise {
    v => v
  }
}

///|
/// 跑一条 `encode`，返回退出码与诊断行。
///
/// 诊断走全局收集器（`cmd_encode` 的撞车报文是 `diag()` 写的，不是 `warn`），
/// 与 `cli_fatal_diag_gate_wbtest.mbt` 同一个用法。
fn r13_encode(
  cpy : String,
  json : String,
  out : String,
) -> (Int32, Array[String]) {
  let prev = diag_capture_begin()
  let code = run_cli(
    ["copybook", "encode", "--copybook", cpy, "--json", json, "--out", out],
    _ => (),
    _ => (),
  )
  let diags = diag_capture_end(prev)
  (code, diags)
}

///|
test "review13 D1: 中段 `.` 的同文件拼法必须 exit 2，且输入一个字节不变" {
  let json = R13_DIR + "/rows_middot.jsonl"
  let cpy = r13_write_inputs("middot", json)
  let before = r13_read(json)
  // 对照：完全同拼写本来就拦（第九轮修的，这条改造前后都绿）
  let (same_code, _) = r13_encode(cpy, json, json)
  inspect(same_code, content="2")
  // **本轮的缺陷**：`d\rows.jsonl` 与 `d\.\rows.jsonl` 是同一个文件
  let dotted = R13_DIR + "\\.\\rows_middot.jsonl"
  let (code, diags) = r13_encode(cpy, json, dotted)
  let after = r13_read(json)
  @fs.remove_file(json) catch {
    _ => ()
  }
  @fs.remove_file(cpy) catch {
    _ => ()
  }
  inspect(code, content="2")
  assert_eq(after, before)
  // 报文要说清是哪两个选项撞了（不能只说「失败了」）
  assert_true(diags.any(fn(l) { l.contains("--out") && l.contains("--json") }))
}

///|
test "review13 D1: 绝对路径与相对路径指向同一文件时必须 exit 2" {
  // 这一条用 `\` 分隔来写相对路径，让绝对拼法只差一个 CWD 前缀
  let rel = R13_DIR + "\\rows_absrel.jsonl"
  let cpy = r13_write_inputs("absrel", rel)
  let before = r13_read(rel)
  let cwd = match @env.current_dir() {
    Some(d) => d
    None => abort("review13 D1: cannot determine the current directory")
  }
  let abs = cwd + "\\" + rel
  let (code, diags) = r13_encode(cpy, rel, abs)
  let after = r13_read(rel)
  @fs.remove_file(rel) catch {
    _ => ()
  }
  @fs.remove_file(cpy) catch {
    _ => ()
  }
  inspect(code, content="2")
  assert_eq(after, before)
  assert_true(diags.any(fn(l) { l.contains("--out") && l.contains("--json") }))
}

///|
test "review13 D1: 变体 2 的字面形态（`..` 折回同一文件）必须 exit 2" {
  // 评审列出的第二条命令里相对那半是 `..\_scratch\rows.jsonl`：`..` 吃掉
  // 一段 CWD 之后与绝对拼法是同一个文件。这里用 `_build/review13_d1` 里
  // 一段 `..` 复现同一个形态（不往仓外写东西）。
  let json = R13_DIR + "/rows_dotdot.jsonl"
  let cpy = r13_write_inputs("dotdot", json)
  let before = r13_read(json)
  let via_parent = R13_DIR + "/../review13_d1/rows_dotdot.jsonl"
  let (code, diags) = r13_encode(cpy, json, via_parent)
  let after = r13_read(json)
  @fs.remove_file(json) catch {
    _ => ()
  }
  @fs.remove_file(cpy) catch {
    _ => ()
  }
  inspect(code, content="2")
  assert_eq(after, before)
  assert_true(diags.any(fn(l) { l.contains("--out") && l.contains("--json") }))
}

///|
test "review13 D1: 真正不同的路径照常写出（不许把正常写入也拦了）" {
  let json = R13_DIR + "/rows_distinct.jsonl"
  let cpy = r13_write_inputs("distinct", json)
  let before = r13_read(json)
  // `--out` 指向**尚不存在**的文件：必须真的被创建
  let out_new = R13_DIR + "/out_distinct.dat"
  @fs.remove_file(out_new) catch {
    _ => ()
  }
  let (code, _) = r13_encode(cpy, json, out_new)
  let written = r13_read(out_new)
  // 同一个 basename、不同目录：不能误判（词法比较不许退化成比文件名）
  @fs.create_dir(R13_DIR + "/other") catch {
    _ => ()
  }
  let other = R13_DIR + "/other/rows_distinct.jsonl"
  let (code2, _) = r13_encode(cpy, json, other)
  let after = r13_read(json)
  @fs.remove_file(out_new) catch {
    _ => ()
  }
  @fs.remove_file(other) catch {
    _ => ()
  }
  @fs.remove_file(json) catch {
    _ => ()
  }
  @fs.remove_file(cpy) catch {
    _ => ()
  }
  inspect(code, content="0")
  // A="AB"、B=12 在 EBCDIC 上是这四个字节
  assert_eq(written, b"\xC1\xC2\xF1\xF2")
  inspect(code2, content="0")
  assert_eq(after, before)
}

///|
test "review13 D1: `.` 分量在路径任意位置都折叠（不只前缀 `./`）" {
  // 旧实现只剥**前缀** `./`，所以 `d\.\x` 与 `d/x` 被判成两个文件
  assert_true(
    output_path_conflict("d/./rows.jsonl", "d/rows.jsonl", "r.cpy") is Some(_),
  )
  assert_true(
    output_path_conflict("d/\\.\\rows.jsonl", "d/rows.jsonl", "r.cpy")
    is Some(_),
  )
  // 多个 `.` 与重复分隔符混合
  assert_true(
    output_path_conflict("d//.//./rows.jsonl", "d/rows.jsonl", "r.cpy")
    is Some(_),
  )
  // 大小写折叠是第十轮修的，不能被本轮改回去
  assert_true(
    output_path_conflict("D/ROWS.jsonl", "d/rows.jsonl", "r.cpy") is Some(_),
  )
}

///|
test "review13 D1: 相对路径补 CWD 后与同一文件的绝对拼法相等（单位级）" {
  let cwd = match @env.current_dir() {
    Some(d) => d
    None => abort("review13 D1: cannot determine the current directory")
  }
  // 绝对在前、相对在后
  assert_true(
    output_path_conflict(
      cwd + "\\_build\\review13_d1\\unit.jsonl",
      "_build/review13_d1/unit.jsonl",
      "r.cpy",
    )
    is Some(_),
  )
  // 反向：相对在前、绝对在后
  assert_true(
    output_path_conflict(
      "_build/review13_d1/unit.jsonl",
      cwd + "/_build/review13_d1/unit.jsonl",
      "r.cpy",
    )
    is Some(_),
  )
  // 同一目录下的**另一个**文件不能误判（补 CWD 前缀不许把目录前缀比没）
  assert_true(
    output_path_conflict(
      cwd + "\\_build\\review13_d1\\other.jsonl",
      "_build/review13_d1/unit.jsonl",
      "r.cpy",
    )
    is None,
  )
}

///|
test "review13 D1: `..` 只按分量出栈，解不出文件系统语义（不 pretend realpath）" {
  // 折 `..`：`a/../rows.jsonl` 就是 `rows.jsonl`（D1 变体 2 靠这一条）
  assert_true(
    output_path_conflict("a/../rows.jsonl", "rows.jsonl", "r.cpy") is Some(_),
  )
  assert_true(
    output_path_conflict("a/b/../../rows.jsonl", "rows.jsonl", "r.cpy")
    is Some(_),
  )
  // **前导 `..` 不许折**：`../rows.jsonl` 与 `rows.jsonl` 是两个不同的文件，
  // 折成同一个会把正常用法拦掉
  assert_true(
    output_path_conflict("../rows.jsonl", "rows.jsonl", "r.cpy") is None,
  )
  assert_true(
    output_path_conflict("a/../../rows.jsonl", "rows.jsonl", "r.cpy") is None,
  )
  // 仍然**不碰文件系统**：这两个目录都不存在，判据照样给答案（也没有解符号
  // 链接这一步）。若有人把它换成 realpath，这条会变（要么抛，要么 None）。
  assert_true(
    output_path_conflict(
      "no/such/dir/rows.jsonl", "no/such/dir/./rows.jsonl", "r.cpy",
    )
    is Some(_),
  )
}
