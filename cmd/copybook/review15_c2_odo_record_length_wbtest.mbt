// 第十五轮评审 C2（cli 域）：ODO 上 `--record-length` = 静态上界时，
// decode 零提示丢字节、verify 报一个越界的 offset。
//
// ## 缺陷形态（主仓复验为真）
//
// copybook：`01 R. / 05 CNT PIC 9(2). / 05 T OCCURS 1 TO 5 TIMES DEPENDING ON
// CNT. / 10 X PIC X(1). / 05 TAIL PIC X(2).` —— 静态 LENGTH 9（5 个元素的上界），
// 这条数据每条实际 6 字节（CNT=02），共 18 字节。
//
//     decode --record-length 9  → exit 0、stderr 空、2 行 JSONL（每条静默丢 3 字节）
//     encode                    → encoded 2 record(s), 12 bytes   （18 → 12）
//     verify --record-length 9  → exit 1  "byte mismatch at offset 9"（该记录只有 0..8）
//
// 对照：`--record-length 10`（> 上界）会警告「每条尾部 1 字节不会被 encode
// 还原」。也就是说「丢 4 字节有警告、丢 3 字节没有」，而 verify 的 offset 还
// 越界（它指向记录里根本不存在的第 10 个字节）。
//
// ## 根因
//
// 两处判据都拿**静态** `layout.byte_length`（上界 9）当记录长度：
//   - decode 的警告条件是 `rec_len > layout.byte_length`，9 > 9 不成立 → 不响；
//   - verify 的 `check_len = min(rec_len, layout.byte_length)` = 9，把 9 字节喂给
//     `roundtrip_check`，而重编码只写 6 字节 → `reencoded.length() != check` →
//     `Some(9)`。
//
// ## 修法
//
// 一律改用**该记录实际的布局长度**（与 `encode_record_with` 重编译出来的
// `actual_layout.byte_length` 同一个量，CLI 用
// `RecordLayout::record_length_for_data` 取）：
//   - decode 的警告按 actual 判：`rec_len > actual` 就警告尾部 N 字节不还原；
//   - verify 的覆盖长度 `check_len = min(rec_len, actual)`，结论句的两个数字
//     也从同一处来。
//
// 非 ODO 布局上 `actual == layout.byte_length`，所以既有警告/结论逐字不变
// （本文件最后一条对照组就锁这个）。

///|
const R15C2_DIR : String = "_build/review15_c2"

///|
const R15C2_CPY_TEXT : String = "01 R.\n  05 CNT PIC 9(2).\n  05 T OCCURS 1 TO 5 TIMES DEPENDING ON CNT.\n    10 X PIC X(1).\n  05 TAIL PIC X(2).\n"

///|
/// 18 字节 = 两条「按 9 切」都能解出来的记录：偏移 0 与偏移 9 都是 CNT=02，
/// 于是 9 字节切片的前 6 字节总能解码，后面 3 字节无人承载。
const R15C2_DATA_18 : Bytes = b"\xF0\xF2\xC1\xC2\xC3\xC4\xC5\xC6\xC7\xF0\xF2\xC1\xC2\xC3\xC4\xC5\xC6\xC7"

///|
fn r15c2_mkdir() -> Unit {
  @fs.create_dir(R15C2_DIR) catch {
    _ => ()
  }
}

///|
fn r15c2_write(
  tag : String,
  cpy_text : String,
  data : Bytes,
) -> (String, String) {
  r15c2_mkdir()
  let cpy = R15C2_DIR + "/" + tag + ".cpy"
  let dat = R15C2_DIR + "/" + tag + ".dat"
  @fs.write_string_to_file(cpy, cpy_text) catch {
    _ => abort("review15 C2: cannot write \{cpy}")
  }
  @fs.write_bytes_to_file(dat, data) catch {
    _ => abort("review15 C2: cannot write \{dat}")
  }
  (cpy, dat)
}

///|
fn r15c2_drop(paths : Array[String]) -> Unit {
  for p in paths {
    @fs.remove_file(p) catch {
      _ => ()
    }
  }
}

///|
/// 跑一条 CLI，返回 `(退出码, stdout 行, 诊断行)`；诊断把 `diag()` 收集器与
/// `warn` 通道合在一起（两条通道对这个判据是同一件事）。
fn r15c2_run(
  sub : String,
  args : Array[String],
) -> (Int32, Array[String], Array[String]) {
  let outs : Array[String] = []
  let warns : Array[String] = []
  let argv : Array[String] = ["copybook", sub]
  for a in args {
    argv.push(a)
  }
  let prev = diag_capture_begin()
  let code = run_cli(argv, l => outs.push(l), l => warns.push(l))
  let diags = diag_capture_end(prev)
  for d in diags {
    warns.push(d)
  }
  (code, outs, warns)
}

///|
fn r15c2_has(lines : Array[String], a : String, b : String) -> Bool {
  lines.any(fn(l) { l.contains(a) && l.contains(b) })
}

///|
test "review15 C2: ODO + --record-length 9 的 decode 必须警告丢掉的 3 字节" {
  let (cpy, dat) = r15c2_write("odo9", R15C2_CPY_TEXT, R15C2_DATA_18)
  let (code, outs, warns) = r15c2_run("decode", [
    "--copybook", cpy, "--data", dat, "--record-length", "9",
  ])
  r15c2_drop([cpy, dat])
  // 按 9 切仍能解码（前 6 字节自洽），所以退出码是 0 —— 但静默不许继续
  inspect(code, content="0")
  // `decode` 把整份 JSONL 作为**一次** `out` 调用写出，所以按行数说话
  inspect(outs.length(), content="1")
  assert_eq(outs[0].split("\n").collect().length(), 2)
  if !r15c2_has(warns, "exceeds the layout length 6", "trailing 3 byte(s)") {
    fail(
      "decode 必须按实际布局长度 6 警告尾 3 字节（修复前：stderr 全空）: \{warns.join(" | ")}",
    )
  }
  if !r15c2_has(warns, "trailing 3 byte(s)", "NOT restored by encode") {
    fail("警告必须说明 encode 不还原: \{warns.join(" | ")}")
  }
}

///|
test "review15 C2: ODO + --record-length 9 的 verify 不许报越界 offset" {
  let (cpy, dat) = r15c2_write("odo9v", R15C2_CPY_TEXT, R15C2_DATA_18)
  let (code, _outs, warns) = r15c2_run("verify", [
    "--copybook", cpy, "--data", dat, "--record-length", "9",
  ])
  r15c2_drop([cpy, dat])
  // 修复前：exit 1，"verify: record 0: byte mismatch at offset 9"
  inspect(code, content="0")
  if warns.any(fn(l) { l.contains("byte mismatch") }) {
    fail(
      "9 字节切片里只有前 6 字节属于布局，不许报 byte mismatch: \{warns.join(" | ")}",
    )
  }
  if !r15c2_has(warns, "first 6 byte(s)", "trailing 3 byte(s)") {
    fail(
      "结论必须写出实际覆盖 6 字节、尾部 3 字节不参与往返: \{warns.join(" | ")}",
    )
  }
  if !r15c2_has(warns, "2 record(s) OK", "NOT part of the roundtrip") {
    fail(
      "结论必须说明 2 条记录、且尾字节不在往返内: \{warns.join(" | ")}",
    )
  }
}

///|
test "review15 C2 对照: ODO + --record-length 10 的警告按实际长度算（4 字节）" {
  // 修复前这条警告说的是「exceeds the layout length 9; trailing 1 byte(s)」：
  // 只承认 1 字节在 copybook 之外，而真正不还原的是 4 字节（10 - 6）。
  let (cpy, dat) = r15c2_write("odo10", R15C2_CPY_TEXT, R15C2_DATA_18)
  let (dcode, douts, dwarns) = r15c2_run("decode", [
    "--copybook", cpy, "--data", dat, "--record-length", "10",
  ])
  let (vcode, _vouts, vwarns) = r15c2_run("verify", [
    "--copybook", cpy, "--data", dat, "--record-length", "10",
  ])
  r15c2_drop([cpy, dat])
  // 18 字节按 10 切不整除 → decode / verify 都是数据错误，但警告先出
  assert_true(dcode != 0)
  assert_true(vcode != 0)
  assert_true(douts.length() == 0)
  if !r15c2_has(dwarns, "exceeds the layout length 6", "trailing 4 byte(s)") {
    fail(
      "decode 的警告必须按实际长度 6 算，尾 4 字节: \{dwarns.join(" | ")}",
    )
  }
  if !r15c2_has(vwarns, "exceeds the layout length 6", "trailing 4 byte(s)") {
    fail(
      "verify 的警告必须按实际长度 6 算，尾 4 字节: \{vwarns.join(" | ")}",
    )
  }
}

///|
test "review15 C2 对照: 非 ODO 布局的警告与结论逐字不变" {
  // 布局 4 字节、--record-length 8：实际长度就是静态长度，两个数字都不许变。
  let cpy_text = "01 R.\n  05 A PIC X(4).\n"
  let (cpy, dat) = r15c2_write(
    "plain8", cpy_text, b"\xC1\xC2\xC3\xC4\xAA\xAA\xAA\xAA",
  )
  let (dcode, _do, dwarns) = r15c2_run("decode", [
    "--copybook", cpy, "--data", dat, "--record-length", "8",
  ])
  let (vcode, _vo, vwarns) = r15c2_run("verify", [
    "--copybook", cpy, "--data", dat, "--record-length", "8",
  ])
  r15c2_drop([cpy, dat])
  inspect(dcode, content="0")
  inspect(vcode, content="0")
  if !r15c2_has(dwarns, "exceeds the layout length 4", "trailing 4 byte(s)") {
    fail("非 ODO 的 decode 警告被改动了: \{dwarns.join(" | ")}")
  }
  if !r15c2_has(
      vwarns, "first 4 byte(s) of each record roundtrip byte-identical", "the trailing 4 byte(s) per record are outside the copybook",
    ) {
    fail("非 ODO 的 verify 结论被改动了: \{vwarns.join(" | ")}")
  }
}
