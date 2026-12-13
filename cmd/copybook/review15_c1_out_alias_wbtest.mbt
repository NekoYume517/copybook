// 第十五轮评审 C1（cli 域）：`--out` 用 **8.3 短名**指向输入文件时静默覆盖。
//
// ## 缺陷形态（主仓复验为真）
//
//     copybook encode --copybook odo.cpy --json rows_for_alias_repro.jsonl \
//                     --out ROWS_F~1.JSO
//     → encoded 1 record(s), 6 bytes      exit 0
//
// `ROWS_F~1.JSO` 是同一目录下 `rows_for_alias_repro.jsonl` 的 8.3 短名（NTFS
// 为长名生成的别名），Win32 上是**同一个文件**；而 `path_identity` 只比字符串，
// 短名与长名是两个不同的串，于是判据放行，那份 22 字节的 JSONL 被原地覆盖成
// 6 字节记录流。换成 `--copybook` 的短名同样。这是「丢文件级」缺陷的第五次。
//
// ## 修法（不依赖文件系统 API 的判据）
//
// 短名解析要 `GetLongPathName`，wasm/js 上没有；符号链接 / 硬链接同样。三个
// 后端都成立的判据只有一条：**在写盘前，若目标路径已存在，且它的内容与
// `--json`（或 `--copybook`）逐字节相同**，就判定「极可能是同一文件的另一个
// 名字」（8.3 短名 / 硬链接 / 符号链接）→ exit 2，一个字节都不写。
//
// 副作用（真要用相同内容覆盖另一个文件被拦）可接受：那种覆盖没有语义。
// 现有全部**词法**判据（尾随空格/点、`\\?\`、大小写、末尾分隔符、`./`、
// 绝对路径、`..` 折叠、盘符相对）保持为绿 —— 最后的对照组就锁这一条。
//
// 本文件用「同内容、不同文件名」的**替身**来复现短名的效果：判据本身看的就是
// 内容，测试不需要真的创建 8.3 别名（那要文件系统 API，wasm/js 上做不到）。

///|
const R15C1_DIR : String = "_build/review15_c1"

///|
/// 4 字节定长记录：`A` 两字节 + `B` 两位数字。
const R15C1_CPY_TEXT : String = "01 R.\n  05 A PIC X(2).\n  05 B PIC 9(2).\n"

///|
/// 上面那份 copybook 的单条记录（`decode` 渲染器会输出的那一行）。
const R15C1_JSONL_TEXT : String = "{\"R.A\":\"AB\",\"R.B\":12}\n"

///|
fn r15c1_mkdir() -> Unit {
  @fs.create_dir(R15C1_DIR) catch {
    _ => ()
  }
}

///|
fn r15c1_read(path : String) -> Bytes {
  try @fs.read_file_to_bytes(path) catch {
    _ => b""
  } noraise {
    v => v
  }
}

///|
fn r15c1_eq(a : Bytes, b : Bytes) -> Bool {
  if a.length() != b.length() {
    return false
  }
  let mut i = 0
  while i < a.length() {
    if a[i].to_int() != b[i].to_int() {
      return false
    }
    i = i + 1
  }
  true
}

///|
fn r15c1_write(path : String, text : String) -> Unit {
  @fs.write_string_to_file(path, text) catch {
    _ => abort("review15 C1: cannot write \{path}")
  }
}

///|
fn r15c1_drop(paths : Array[String]) -> Unit {
  for p in paths {
    @fs.remove_file(p) catch {
      _ => ()
    }
  }
}

///|
/// 跑一条 `encode`，返回 `(退出码, 诊断行)`。诊断走全局收集器（`cmd_encode`
/// 的撞车报文是 `diag()` 写的），`warn` 通道也一并收进来。
fn r15c1_encode(
  cpy : String,
  json : String,
  out : String,
) -> (Int32, Array[String]) {
  let warns : Array[String] = []
  let prev = diag_capture_begin()
  let code = run_cli(
    ["copybook", "encode", "--copybook", cpy, "--json", json, "--out", out],
    _ => (),
    l => warns.push(l),
  )
  let diags = diag_capture_end(prev)
  for d in diags {
    warns.push(d)
  }
  (code, warns)
}

///|
/// 建一对输入，再在**另一个路径名**下放一份内容逐字节相同的副本（8.3 短名的
/// 替身）。返回 `(copybook, jsonl, 别名路径, copybook 原字节, jsonl 原字节)`。
fn r15c1_setup(
  tag : String,
  alias_name : String,
  alias_is_copybook : Bool,
) -> (String, String, String, Bytes, Bytes) {
  r15c1_mkdir()
  let cpy = R15C1_DIR + "/c1_" + tag + ".cpy"
  let json = R15C1_DIR + "/c1_" + tag + ".jsonl"
  let alias_path = R15C1_DIR + "/" + alias_name
  r15c1_write(cpy, R15C1_CPY_TEXT)
  r15c1_write(json, R15C1_JSONL_TEXT)
  let src = if alias_is_copybook { cpy } else { json }
  let src_bytes = r15c1_read(src)
  if src_bytes.length() == 0 {
    abort("review15 C1: source file '\{src}' is empty")
  }
  @fs.write_bytes_to_file(alias_path, src_bytes) catch {
    _ => abort("review15 C1: cannot write \{alias_path}")
  }
  (cpy, json, alias_path, r15c1_read(cpy), r15c1_read(json))
}

///|
test "review15 C1: --out 是 --json 的同内容别名（8.3 短名）时 exit 2 且输入不变" {
  let (cpy, json, alias_path, _cpy_before, json_before) = r15c1_setup(
    "json", "ROWS_F~1.JSO", false,
  )
  let (code, warns) = r15c1_encode(cpy, json, alias_path)
  let json_after = r15c1_read(json)
  let alias_after = r15c1_read(alias_path)
  r15c1_drop([cpy, json, alias_path])
  // 修复前：exit 0，`encoded 1 record(s), 4 bytes`，那份 JSONL 变成 4 字节。
  if code != 2 {
    fail(
      "同内容别名必须 exit 2，实际 exit \{code}（诊断: \{warns.join(" | ")}）",
    )
  }
  if !r15c1_eq(json_after, json_before) {
    fail(
      "输入 JSONL 被改写了：\{json_before.length()} → \{json_after.length()} 字节",
    )
  }
  if !r15c1_eq(alias_after, json_before) {
    fail(
      "别名路径被改写了：\{json_before.length()} → \{alias_after.length()} 字节",
    )
  }
  if !warns.any(fn(l) {
      l.contains("--out") &&
      l.contains("--json") &&
      l.contains("byte-identical")
    }) {
    fail(
      "诊断必须点名 --json 且说明内容逐字节相同: \{warns.join(" | ")}",
    )
  }
  if !warns.any(fn(l) { l.contains("different --out path") }) {
    fail("诊断必须提示改用不同路径: \{warns.join(" | ")}")
  }
}

///|
test "review15 C1: --out 是 --copybook 的同内容别名时 exit 2 且 copybook 不变" {
  let (cpy, json, alias_path, cpy_before, _json_before) = r15c1_setup(
    "cpy", "ODO_C~1.CPY", true,
  )
  let (code, warns) = r15c1_encode(cpy, json, alias_path)
  let cpy_after = r15c1_read(cpy)
  let alias_after = r15c1_read(alias_path)
  r15c1_drop([cpy, json, alias_path])
  if code != 2 {
    fail(
      "同内容别名必须 exit 2，实际 exit \{code}（诊断: \{warns.join(" | ")}）",
    )
  }
  if !r15c1_eq(cpy_after, cpy_before) {
    fail(
      "copybook 被改写了：\{cpy_before.length()} → \{cpy_after.length()} 字节",
    )
  }
  if !r15c1_eq(alias_after, cpy_before) {
    fail("别名路径被改写了")
  }
  if !warns.any(fn(l) {
      l.contains("--out") &&
      l.contains("--copybook") &&
      l.contains("byte-identical")
    }) {
    fail(
      "诊断必须点名 --copybook 且说明内容逐字节相同: \{warns.join(" | ")}",
    )
  }
}

///|
test "review15 C1 对照: 目标不存在时照旧写盘（exit 0）" {
  let (cpy, json, alias_path, _cpy_before, json_before) = r15c1_setup(
    "fresh", "unused.dat", false,
  )
  let out = R15C1_DIR + "/c1_fresh_out.dat"
  r15c1_drop([out])
  let (code, warns) = r15c1_encode(cpy, json, out)
  let written = r15c1_read(out)
  let json_after = r15c1_read(json)
  r15c1_drop([cpy, json, alias_path, out])
  if code != 0 {
    fail(
      "目标不存在时必须 exit 0，实际 exit \{code}（诊断: \{warns.join(" | ")}）",
    )
  }
  if written.length() != 4 {
    fail("必须写出 4 字节记录，实际 \{written.length()} 字节")
  }
  if !r15c1_eq(json_after, json_before) {
    fail("输入 JSONL 被改写了")
  }
}

///|
test "review15 C1 对照: 目标已存在但内容不同时照旧覆盖（exit 0）" {
  let (cpy, json, alias_path, _cpy_before, _json_before) = r15c1_setup(
    "other", "unused.dat", false,
  )
  let out = R15C1_DIR + "/c1_other_out.dat"
  r15c1_write(out, "DEFINITELY-NOT-THE-INPUT\n")
  let (code, warns) = r15c1_encode(cpy, json, out)
  let written = r15c1_read(out)
  r15c1_drop([cpy, json, alias_path, out])
  if code != 0 {
    fail(
      "目标内容与输入不同时必须 exit 0，实际 exit \{code}（诊断: \{warns.join(" | ")}）",
    )
  }
  if written.length() != 4 {
    fail("必须写出 4 字节记录，实际 \{written.length()} 字节")
  }
}

///|
test "review15 C1 对照: 词法判据（同一路径）仍然是同一条拒绝，文案不变" {
  let (cpy, json, alias_path, _cpy_before, json_before) = r15c1_setup(
    "same", "unused.dat", false,
  )
  let (code, warns) = r15c1_encode(cpy, json, json)
  let json_after = r15c1_read(json)
  r15c1_drop([cpy, json, alias_path])
  inspect(code, content="2")
  if !r15c1_eq(json_after, json_before) {
    fail("同一路径的 --out 改写了输入")
  }
  // 词法分支的既有文案必须原样保留（内容判据排在它后面，不许抢先）
  if !warns.any(fn(l) {
      l.contains("encode: --out") &&
      l.contains("is the same file as --json") &&
      l.contains("refusing to overwrite")
    }) {
    fail("词法判据的文案被改掉了: \{warns.join(" | ")}")
  }
}
