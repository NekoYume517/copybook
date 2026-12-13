// 第十五轮评审 C3（cli 域）：`decode` 用**记录级**错误无条件替换**文件级**错误。
//
// ## 缺陷形态（主仓复验为真）
//
//     decode --copybook odo.cpy --data d18.dat --record-length 5   （18 ∤ 5）
//     → decode: record 0: record too short: expected 6 bytes, got 5      exit 1
//     → verify: data length 18 is not a multiple of record length 5      exit 1
//
// 另一形态（9 字节 = 1 条坏记录 + 3 字节尾随）同样分歧。
//
// ## 根因
//
// `cmd_decode` 在 `decode_records` 返回 `Err` 后无条件重扫一遍取「第一条失败
// 的记录」，用来给用户一个记录号。但重扫只能看见「按 rec_len 切出来的每一片」：
// 文件级错误（长度不整除 = 尾部残片、整份文件装不下一条记录、记录长度小于
// 布局长度）在这里必被替换成**第 0 条记录**的局部错误——而那条记录根本不存在。
// 用户拿到的 `record 0: record too short: expected 6 bytes, got 5` 指向一个
// 凭空出现的坏记录，与 verify 对同一份数据给出的结论不是一个毛病。
//
// ## 修法
//
// 按错误构造子分流：`RecordRemainder` / 整文件 `RecordTooShort` /
// `VariableRecordLength` 这类**文件级**错误直接报原错；只有**记录级**错误
// （`InvalidNumeric`、`InvalidEbcdic`、记录真的短于实际布局 等）才走
// `first_failing_record` 补记录号。最后一条对照组锁住「记录级仍然报记录号」。

///|
const R15C3_DIR : String = "_build/review15_c3"

///|
const R15C3_CPY_TEXT : String = "01 R.\n  05 CNT PIC 9(2).\n  05 T OCCURS 1 TO 5 TIMES DEPENDING ON CNT.\n    10 X PIC X(1).\n  05 TAIL PIC X(2).\n"

///|
/// 18 字节 = 三条 6 字节记录（CNT=02、X=A,B、TAIL=CD）。
const R15C3_DATA_18 : Bytes = b"\xF0\xF2\xC1\xC2\xC3\xC4\xF0\xF2\xC1\xC2\xC3\xC4\xF0\xF2\xC1\xC2\xC3\xC4"

///|
/// 9 字节 = 1 条完整 6 字节记录 + 3 字节尾随。
const R15C3_DATA_9 : Bytes = b"\xF0\xF2\xC1\xC2\xC3\xC4\xC5\xC6\xC7"

///|
/// 12 字节 = 2 条 6 字节记录，第 1 条的 CNT 字节是 0xFF（记录级坏数据）。
const R15C3_DATA_12_BAD : Bytes = b"\xF0\xF2\xC1\xC2\xC3\xC4\xFF\xFF\xC1\xC2\xC3\xC4"

///|
fn r15c3_mkdir() -> Unit {
  @fs.create_dir(R15C3_DIR) catch {
    _ => ()
  }
}

///|
fn r15c3_write(tag : String, data : Bytes) -> (String, String) {
  r15c3_mkdir()
  let cpy = R15C3_DIR + "/" + tag + ".cpy"
  let dat = R15C3_DIR + "/" + tag + ".dat"
  @fs.write_string_to_file(cpy, R15C3_CPY_TEXT) catch {
    _ => abort("review15 C3: cannot write \{cpy}")
  }
  @fs.write_bytes_to_file(dat, data) catch {
    _ => abort("review15 C3: cannot write \{dat}")
  }
  (cpy, dat)
}

///|
fn r15c3_drop(paths : Array[String]) -> Unit {
  for p in paths {
    @fs.remove_file(p) catch {
      _ => ()
    }
  }
}

///|
fn r15c3_run(
  sub : String,
  cpy : String,
  dat : String,
  rec_len : String,
) -> (Int32, Array[String]) {
  let warns : Array[String] = []
  let prev = diag_capture_begin()
  let code = run_cli(
    [
      "copybook", sub, "--copybook", cpy, "--data", dat, "--record-length", rec_len,
    ],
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
fn r15c3_has(lines : Array[String], needle : String) -> Bool {
  lines.any(fn(l) { l.contains(needle) })
}

///|
test "review15 C3: 18 字节 / --record-length 5：decode 与 verify 同报文件级错误" {
  let (cpy, dat) = r15c3_write("r5", R15C3_DATA_18)
  let (dcode, dwarns) = r15c3_run("decode", cpy, dat, "5")
  let (vcode, vwarns) = r15c3_run("verify", cpy, dat, "5")
  r15c3_drop([cpy, dat])
  inspect(dcode, content="1")
  inspect(vcode, content="1")
  if !r15c3_has(dwarns, "data length 18 is not a multiple of record length 5") {
    fail(
      "decode 必须报文件级错误（修复前：record 0: record too short: expected 6 bytes, got 5）: \{dwarns.join(" | ")}",
    )
  }
  if r15c3_has(dwarns, "record 0: record too short") {
    fail(
      "decode 不许把文件级错误说成第 0 条记录坏了: \{dwarns.join(" | ")}",
    )
  }
  if !r15c3_has(vwarns, "data length 18 is not a multiple of record length 5") {
    fail("verify 的结论必须是同一条: \{vwarns.join(" | ")}")
  }
}

///|
test "review15 C3: 9 字节 = 1 条坏记录 + 3 字节尾随：decode 报文件级错误" {
  let (cpy, dat) = r15c3_write("r5b", R15C3_DATA_9)
  let (dcode, dwarns) = r15c3_run("decode", cpy, dat, "5")
  let (vcode, vwarns) = r15c3_run("verify", cpy, dat, "5")
  r15c3_drop([cpy, dat])
  inspect(dcode, content="1")
  inspect(vcode, content="1")
  if !r15c3_has(dwarns, "data length 9 is not a multiple of record length 5") {
    fail("decode 必须报文件级错误: \{dwarns.join(" | ")}")
  }
  if !r15c3_has(vwarns, "data length 9 is not a multiple of record length 5") {
    fail("verify 的结论必须是同一条: \{vwarns.join(" | ")}")
  }
}

///|
test "review15 C3 对照: 记录级错误仍然点名第几条（不许被文件级判据吞掉）" {
  let (cpy, dat) = r15c3_write("bad1", R15C3_DATA_12_BAD)
  let (dcode, dwarns) = r15c3_run("decode", cpy, dat, "6")
  let (vcode, vwarns) = r15c3_run("verify", cpy, dat, "6")
  r15c3_drop([cpy, dat])
  inspect(dcode, content="1")
  inspect(vcode, content="1")
  if !r15c3_has(dwarns, "decode: record 1: invalid numeric") {
    fail("decode 仍然必须报出坏记录号 1: \{dwarns.join(" | ")}")
  }
  if !r15c3_has(vwarns, "verify: record 1: decode failed") {
    fail("verify 仍然必须报出坏记录号 1: \{vwarns.join(" | ")}")
  }
}
