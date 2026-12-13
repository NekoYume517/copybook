// 第十五轮复核（收敛轮）· CLI 面：两条「修复自己的边上」的残留。
//
// ## C1' 记录级 `record too short` 被当成文件级，丢掉记录号
//
// `01 R. / 05 CNT PIC 9(1). / 05 T OCCURS 1 TO 5 TIMES DEPENDING ON CNT. /
// 10 V PIC X(1).`（静态 LENGTH 6），数据 8 字节 = `F3 C1 C2 C3` + `F5 C4 C5 C6`，
// `--record-length 4`：record 0 的 CNT=3 正好 4 字节、record 1 的 CNT=5 需要 6。
//
//     decode → record too short: expected 6 bytes, got 4    （无记录号，与 verify 相反）
//     verify → record 1: decode failed: record too short …
//
// 根因：`decode_error_is_file_level` 用 `expected == layout_len && actual == rec_len`
// 判文件级，而 ODO 上 `layout_len` 是静态上界，一条记录按自己 count 需要 6 字节时
// 该式恰好成立。修法：只有 `actual == data_len`（数据连一条记录都不满）才是文件级。
//
// ## C3' 混合长度布局的「每条记录尾部 N 字节」出自第一条记录
//
// 数据 12 字节、`--record-length 6`：record 0 的 CNT=1（实际 2）、record 1 的
// CNT=5（实际 6）。旧文案说「the trailing 4 byte(s) of each record are … skipped
// on decode」，而紧跟着那行 `V(2)…V(5)` 正是从这 4 个字节解出来的。
// 修法：按逐条实际长度取区间（`between 0 and 4`），全相等时与旧文案逐字相同。

///|
const R15CF_DIR : String = "_build/review15_confirm"

///|
const R15CF_ODO : String = "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 1 TO 5 TIMES DEPENDING ON CNT.\n    10 V PIC X(1).\n"

///|
fn r15cf_mkdir() -> Unit {
  @fs.create_dir(R15CF_DIR) catch {
    _ => ()
  }
}

///|
fn r15cf_write(tag : String, data : Bytes) -> (String, String) {
  r15cf_mkdir()
  let cpy = R15CF_DIR + "/" + tag + ".cpy"
  let dat = R15CF_DIR + "/" + tag + ".dat"
  @fs.write_string_to_file(cpy, R15CF_ODO) catch {
    _ => abort("review15 confirm: cannot write \{cpy}")
  }
  @fs.write_bytes_to_file(dat, data) catch {
    _ => abort("review15 confirm: cannot write \{dat}")
  }
  (cpy, dat)
}

///|
fn r15cf_drop(paths : Array[String]) -> Unit {
  for p in paths {
    @fs.remove_file(p) catch {
      _ => ()
    }
  }
}

///|
fn r15cf_run(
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
fn r15cf_joined(lines : Array[String]) -> String {
  let sb = StringBuilder()
  for l in lines {
    sb.write_string(l)
    sb.write_char('\n')
  }
  sb.to_string()
}

///|
test "review15-confirm: 记录级 record too short 必须带记录号（与 verify 一致）" {
  // record 0: CNT=3 → 4 字节；record 1: CNT=5 → 需要 6 字节，切 4 字节不够
  let (cpy, dat) = r15cf_write("short", b"\xF3\xC1\xC2\xC3\xF5\xC4\xC5\xC6")
  let (dcode, _, dwarn) = r15cf_run("decode", [
    "--copybook", cpy, "--data", dat, "--record-length", "4",
  ])
  let (vcode, _, vwarn) = r15cf_run("verify", [
    "--copybook", cpy, "--data", dat, "--record-length", "4",
  ])
  r15cf_drop([cpy, dat])
  let dtext = r15cf_joined(dwarn)
  let vtext = r15cf_joined(vwarn)
  if dcode == 0 || vcode == 0 {
    fail("both commands must fail: decode=\{dcode} verify=\{vcode}")
  }
  // decode 必须点名第 1 条记录（不许报成整份文件的形态）
  assert_true(dtext.contains("record 1"))
  assert_true(vtext.contains("record 1"))
}

///|
test "review15-confirm: 混合长度的 --record-length 警告给区间，不谎称每条都跳同样多" {
  // record 0: CNT=1（实际 2 字节）；record 1: CNT=5（实际 6 字节）
  let (cpy, dat) = r15cf_write(
    "mixed", b"\xF1\xC1\xF5\xC3\xC4\xC5\xC6\xC7\xC8\xC1\xC2\xC3",
  )
  let (code, _, warn) = r15cf_run("decode", [
    "--copybook", cpy, "--data", dat, "--record-length", "6",
  ])
  r15cf_drop([cpy, dat])
  let text = r15cf_joined(warn)
  // 两条记录尾部字节数不同（4 与 0）→ 必须给区间
  assert_true(text.contains("between 0 and 4 trailing byte(s)"))
  ignore(code)
}

///|
test "review15-confirm: 非 ODO 布局的警告与结论逐字不变" {
  r15cf_mkdir()
  let cpy = R15CF_DIR + "/plain.cpy"
  let dat = R15CF_DIR + "/plain.dat"
  @fs.write_string_to_file(cpy, "01 R.\n  05 A PIC X(4).\n") catch {
    _ => abort("review15 confirm: cannot write cpy")
  }
  @fs.write_bytes_to_file(dat, b"\xC1\xC2\xC3\xC4\xC1\xC2\xC3\xC4") catch {
    _ => abort("review15 confirm: cannot write dat")
  }
  let (_, _, warn) = r15cf_run("decode", [
    "--copybook", cpy, "--data", dat, "--record-length", "9",
  ])
  r15cf_drop([cpy, dat])
  let text = r15cf_joined(warn)
  assert_true(
    text.contains(
      "--record-length 9 exceeds the layout length 4; the trailing 5 byte(s) of each record",
    ),
  )
}
