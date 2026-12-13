// 第十四轮评审 K1（cli 域）：`--out` 的「同一文件」判据漏掉 Win32 路径语法，
// 尾随空格 / 尾随点 / `\\?\` 前缀 / 盘符相对形式都能绕过它。
//
// ## 缺陷形态（主仓复验为真）
//
//     copybook encode --copybook r.cpy --json rows.jsonl --out "rows.jsonl "
//     copybook encode --copybook r.cpy --json rows.jsonl --out "rows.jsonl."
//
// 两条都 **exit 0**，`rows.jsonl` 从 21 字节被原地覆盖成 4 字节（定长记录流）。
// Win32 在**打开文件时**就把每个分量的尾随 `.` 与空格去掉，所以这两种拼法与
// `rows.jsonl` 是同一个文件；而 `path_identity` 只做「分量折叠 + 补 CWD +
// `..` 出栈 + 小写」，把它们当成两个不同文件放了过去。
//
// 另外 `--out D:rows.jsonl` 被当成**字面文件名**写进 CWD：盘符相对形式
// （`X:name`，盘符后没有分隔符）在 Win32 上指的是「X: 盘的当前目录」下的
// name，不是当前目录，也不是绝对路径。判据这里两种拼法都不许静默放行。
//
// ## 修法（按「宁可多拦，不可丢文件」的既有取舍）
//
//   1. 每个路径分量 rtrim 掉尾随的 `.` 与空格（分量恰好是 `.` / `..` 时保留
//      原义，不许 rtrim 成空 —— 那会把父目录语义吃掉）；
//   2. 剥掉 `\\?\` 与 `\\.\` 前缀（`\\?\UNC\…` 也一并回到 UNC 形态）；
//   3. 盘符相对 `X:name`：CWD 在同一块盘上时解析成「CWD + name」（进程 CWD
//      就是那块盘的当前目录）；不在同一块盘上时判为**无法判定**，走与撞车
//      判据同一个 exit 2 通道拒绝写。
//
// API.md 已写明的对照组（大小写、末尾分隔符、`./` 前缀、绝对同路径、
// `..` 出栈）必须继续 exit 2。

///|
/// 本轮 K1 判据的临时目录（`_build/` 在 .gitignore 里）。
const R14K1_DIR : String = "_build/review14_k1"

///|
/// 4 字节定长记录的 copybook：`A` 两字节 + `B` 两位数字。
const R14K1_CPY_TEXT : String = "01 R.\n  05 A PIC X(2).\n  05 B PIC 9(2).\n"

///|
/// 上面那份 copybook 的单条记录（`decode` 渲染器的输出行）。
const R14K1_JSONL_TEXT : String = "{\"R.A\":\"AB\",\"R.B\":12}\n"

///|
/// 读文件字节；读不到时返回空（判据会因此报「字节变了」，不会静默通过）。
fn r14k1_read(path : String) -> Bytes {
  try @fs.read_file_to_bytes(path) catch {
    _ => b""
  } noraise {
    v => v
  }
}

///|
/// 当前工作目录（判据要用它拼绝对拼法）。
fn r14k1_cwd() -> String {
  match @env.current_dir() {
    Some(d) => d
    None => abort("review14 K1: cannot determine the current directory")
  }
}

///|
/// 写好一对输入文件，返回 `(copybook 路径, jsonl 路径, jsonl 的原始字节)`。
fn r14k1_setup(tag : String) -> (String, String, Bytes) {
  @fs.create_dir(R14K1_DIR) catch {
    _ => ()
  }
  let cpy = R14K1_DIR + "/k1_" + tag + ".cpy"
  let json = R14K1_DIR + "/k1_" + tag + ".jsonl"
  @fs.write_string_to_file(cpy, R14K1_CPY_TEXT) catch {
    _ => abort("review14 K1: cannot write \{cpy}")
  }
  @fs.write_string_to_file(json, R14K1_JSONL_TEXT) catch {
    _ => abort("review14 K1: cannot write \{json}")
  }
  (cpy, json, r14k1_read(json))
}

///|
fn r14k1_cleanup(cpy : String, json : String) -> Unit {
  @fs.remove_file(cpy) catch {
    _ => ()
  }
  @fs.remove_file(json) catch {
    _ => ()
  }
}

///|
/// 跑一条 `encode`，返回 `(退出码, 诊断行)`。诊断走全局收集器：`cmd_encode`
/// 的撞车报文是 `diag()` 写的，不是 `warn`。
fn r14k1_encode(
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
test "review14 K1: --out 的尾随空格 / 尾随点是同一个文件（必须 exit 2 且不写）" {
  // Win32 打开文件时把每个分量的尾随 `.` 与空格去掉，所以这四种拼法落盘的
  // 都是那份 JSONL。旧实现四条全部 exit 0 并原地覆盖。
  for tail in [" ", ".", ". ", " ."] {
    let (cpy, json, before) = r14k1_setup("tail")
    let out = json + tail
    let (code, diags) = r14k1_encode(cpy, json, out)
    let after = r14k1_read(json)
    r14k1_cleanup(cpy, json)
    if code != 2 {
      fail(
        "--out '\{out}' 与 --json 是同一个文件，必须 exit 2，实际 exit \{code}（诊断: \{diags.join(" | ")}）",
      )
    }
    assert_eq(after, before)
    // 报文要说清是哪两个选项撞了（不能只说「失败了」）
    assert_true(
      diags.any(fn(l) { l.contains("--out") && l.contains("--json") }),
    )
  }
}

///|
test "review14 K1: API.md 列出的对照组仍然 exit 2（大小写 / 末尾分隔符 / ./ / 绝对 / ..）" {
  let cwd = r14k1_cwd()
  let (cpy, json, before) = r14k1_setup("ctrl")
  // 这五条是前几轮修的，本轮不许改回去
  let spellings : Array[String] = [
    json.to_upper(), // 大小写（NTFS 上同一个文件）
    json + "/", // 末尾分隔符
    "./" + json, // `./` 前缀
    cwd + "\\" + json, // 绝对拼法
    R14K1_DIR + "/idir/../k1_ctrl.jsonl", // `..` 出栈
  ]
  let bad : Array[String] = []
  for out in spellings {
    let (code, _) = r14k1_encode(cpy, json, out)
    if code != 2 {
      bad.push("\{out} → exit \{code}")
    }
  }
  let after = r14k1_read(json)
  r14k1_cleanup(cpy, json)
  assert_eq(after, before)
  if bad.length() > 0 {
    fail("以下已覆盖的拼法本轮被放过去了: \{bad.join("; ")}")
  }
}

///|
test "review14 K1: 尾随点与空格在**每个**分量上都被 rtrim（单位级）" {
  let cwd = r14k1_cwd()
  for spelling in ["rows.jsonl ", "rows.jsonl.", "rows.jsonl. ", "rows.jsonl ."] {
    assert_eq(path_identity(spelling, cwd), path_identity("rows.jsonl", cwd))
  }
  // 中间的目录分量同样适用（`d. /x` 与 `d/x` 在 Win32 上是同一个目录）
  assert_eq(
    path_identity("d. /rows.jsonl", cwd),
    path_identity("d/rows.jsonl", cwd),
  )
  assert_eq(
    path_identity("d./x /rows.jsonl", cwd),
    path_identity("d/x/rows.jsonl", cwd),
  )
  // 归一器本身（第九轮锁住的那条）不能回退
  assert_eq(normalize_path("rows.jsonl "), "rows.jsonl")
  assert_eq(normalize_path("rows.jsonl."), "rows.jsonl")
  // 不同文件名照旧不等（rtrim 不许把前缀吃掉）
  assert_true(
    path_identity("rows.jsonl.bak", cwd) != path_identity("rows.jsonl", cwd),
  )
}

///|
test "review14 K1: `.` / `..` 分量不被 rtrim 成空（父目录语义不许丢）" {
  let cwd = r14k1_cwd()
  // 前导 `..` 仍不许折（review13 锁住：那是另一个文件）
  assert_true(
    path_identity("../rows.jsonl", cwd) != path_identity("rows.jsonl", cwd),
  )
  assert_true(
    path_identity("a/../../rows.jsonl", cwd) != path_identity("rows.jsonl", cwd),
  )
  // `.. ` 在 Win32 上仍是 `..`：尾随空格 rtrim 之后按父目录出栈
  assert_eq(
    path_identity("a/.. /rows.jsonl", cwd),
    path_identity("rows.jsonl", cwd),
  )
  // 折 `..` 的既有契约不能回退
  assert_eq(
    path_identity("a/../rows.jsonl", cwd),
    path_identity("rows.jsonl", cwd),
  )
  // 中段 `.` 折叠也不能回退（review13 D1）
  assert_eq(
    path_identity("d/./rows.jsonl", cwd),
    path_identity("d/rows.jsonl", cwd),
  )
}

///|
test "review14 K1: `\\\\?\\` 与 `\\\\.\\` 前缀剥掉后与裸绝对路径同一身份" {
  let cwd = r14k1_cwd()
  let abs = cwd + "\\_build\\review14_k1\\k1_prefix.jsonl"
  assert_eq(path_identity("\\\\?\\" + abs, cwd), path_identity(abs, cwd))
  assert_eq(path_identity("\\\\.\\" + abs, cwd), path_identity(abs, cwd))
  // 行为级：带前缀的 `--out` 指向那份 JSONL 同样 exit 2
  let (cpy, json, before) = r14k1_setup("prefix")
  let absjson = cwd + "\\" + json
  let (code, diags) = r14k1_encode(cpy, json, "\\\\?\\" + absjson)
  let after = r14k1_read(json)
  r14k1_cleanup(cpy, json)
  if code != 2 {
    fail(
      "--out '\\\\?\\' + 绝对同路径 必须 exit 2，实际 exit \{code}（诊断: \{diags.join(" | ")}）",
    )
  }
  assert_eq(after, before)
}

///|
test "review14 K1: 盘符相对 `X:name` 不再被当成绝对路径静默放行" {
  // 单位级：外部盘的当前目录无法得知 → 判为无法判定
  match out_path_undecidable_in("Z:rows.jsonl", "D:/code/x") {
    Some(reason) => assert_true(reason.contains("Z:rows.jsonl"))
    None =>
      fail(
        "`Z:rows.jsonl` 在 CWD 位于 D: 盘时无法解析成文件，必须判为无法判定",
      )
  }
  // 同一块盘：盘符相对 == CWD 相对（进程 CWD 就是那块盘的当前目录）
  assert_true(out_path_undecidable_in("D:rows.jsonl", "D:/code/x") is None)
  assert_eq(
    path_identity("D:rows.jsonl", "D:/code/x"),
    path_identity("rows.jsonl", "D:/code/x"),
  )
  // `D:\…` 与 `D:/…` 仍是绝对路径（不许被上面那条连坐）
  assert_true(
    out_path_undecidable_in("D:\\code\\x\\rows.jsonl", "D:/code/x") is None,
  )
  assert_true(
    out_path_undecidable_in("D:/code/x/rows.jsonl", "D:/code/x") is None,
  )
  // 裸相对路径当然也不是「无法判定」
  assert_true(out_path_undecidable_in("rows.jsonl", "D:/code/x") is None)
  // 行为级：盘符相对拼法指向那份 JSONL 时必须 exit 2、一个字节不写
  let cwd = r14k1_cwd()
  if cwd.length() > 1 && (cwd.get_char(1) : Char?) == Some(':') {
    let drive = cwd[:1].to_owned()
    let (cpy, json, before) = r14k1_setup("drive")
    let (code, diags) = r14k1_encode(cpy, json, drive + ":" + json)
    let after = r14k1_read(json)
    r14k1_cleanup(cpy, json)
    if code != 2 {
      fail(
        "--out '\{drive}:\{json}' 指向 --json 同一文件，必须 exit 2，实际 exit \{code}（诊断: \{diags.join(" | ")}）",
      )
    }
    assert_eq(after, before)
    assert_true(diags.any(fn(l) { l.contains("--out") }))
  }
}

///|
test "review14 K1: 真正不同的输出路径照常写出（不许把正常用法也拦掉）" {
  let (cpy, json, before) = r14k1_setup("ok")
  let out = R14K1_DIR + "/k1_out.dat"
  @fs.remove_file(out) catch {
    _ => ()
  }
  let (code, diags) = r14k1_encode(cpy, json, out)
  let written = r14k1_read(out)
  let after = r14k1_read(json)
  // 同一个 basename、不同目录：不能误判（词法比较不许退化成比文件名）
  @fs.create_dir(R14K1_DIR + "/other") catch {
    _ => ()
  }
  let other = R14K1_DIR + "/other/k1_ok.jsonl"
  let (code2, _) = r14k1_encode(cpy, json, other)
  let other_written = r14k1_read(other)
  @fs.remove_file(out) catch {
    _ => ()
  }
  @fs.remove_file(other) catch {
    _ => ()
  }
  r14k1_cleanup(cpy, json)
  if code != 0 {
    fail(
      "不同路径必须照常写出，实际 exit \{code}（诊断: \{diags.join(" | ")}）",
    )
  }
  // A="AB"、B=12 在 EBCDIC 上是这四个字节
  assert_eq(written, b"\xC1\xC2\xF1\xF2")
  assert_eq(after, before)
  inspect(code2, content="0")
  assert_eq(other_written, b"\xC1\xC2\xF1\xF2")
  // 单位级：只是名字前缀相同的不同文件不许误判
  assert_true(
    output_path_conflict("rows.jsonl.bak", "rows.jsonl", "r.cpy") is None,
  )
  assert_true(
    output_path_conflict("a/rows.jsonl", "rows.jsonl", "r.cpy") is None,
  )
}
