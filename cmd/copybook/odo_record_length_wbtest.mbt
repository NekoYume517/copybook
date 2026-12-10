// 2026-12-10 评审（CLI 侧）：ODO 布局上的记录长度契约。
//
// ## 缺陷一：显式 `--record-length` 被静默改写
//
// `decode_records` 曾在 `record_length == layout.byte_length` 时用首条记录的
// 对象值重算长度，分不出「调用方没给」与「调用方给了上界」。于是同一份
// 18 字节 ODO 数据（静态布局 9、实际 6）：
//
//   decode --record-length 9 → 被悄悄按 6 切，3 条记录，exit 0，零提示
//   verify --record-length 9 → 按 9 切，byte mismatch，exit 1
//
// 两个子命令对同一条命令给出相反结论。修复后默认长度由 CLI 用
// `record_length_for_data` 算好再传，库里对传入值不再二次猜测：显式 9 就按 9
// 切，切出来的东西不合法就报错。
//
// ## 缺陷二：encode 拼出长度不一的记录流
//
// 两行 `CNT=2` / `CNT=3` 写出 6 + 7 字节，`encoded 2 record(s), 13 bytes`、
// exit 0；随后 decode / verify 都读不回。修复后显式失败。

///|
fn odort_opts(cpy : String, data : String) -> Options {
  {
    copybook: Some(cpy),
    data: Some(data),
    json: None,
    out: None,
    format: "jsonl",
    record_length: None,
    float_mode: @lib.Hfp,
    given: [],
  }
}

///|
fn odort_cpy() -> String {
  "01 R.\n  05 CNT PIC 9(2).\n  05 T OCCURS 1 TO 5 TIMES DEPENDING ON CNT.\n    10 X PIC X(1).\n  05 TAIL PIC X(2).\n"
}

///|
/// 三条合法 6 字节记录（CNT=02、T=A,B、TAIL=CD），共 18 字节。
fn odort_data() -> Bytes {
  b"\xF0\xF2\xC1\xC2\xC3\xC4\xF0\xF2\xC1\xC2\xC3\xC4\xF0\xF2\xC1\xC2\xC3\xC4"
}

///|
fn odort_write(cpy : String, data : Bytes) -> Unit {
  @fs.write_string_to_file(cpy, odort_cpy()) catch {
    _ => ()
  }
  @fs.write_bytes_to_file(cpy + ".dat", data) catch {
    _ => ()
  }
}

///|
fn odort_clean(paths : Array[String]) -> Unit {
  for p in paths {
    @fs.remove_file(p) catch {
      _ => ()
    }
  }
}

///|
test "ODO: 不给 --record-length 时按实际 6 字节切分（3 条记录，exit 0）" {
  let cpy = "_odort_default.cpy"
  odort_write(cpy, odort_data())
  let prev = diag_capture_begin()
  let code = cmd_decode(odort_opts(cpy, cpy + ".dat"), test_out)
  let lines = diag_capture_end(prev)
  odort_clean([cpy, cpy + ".dat"])
  inspect(code, content="0")
  assert_true(lines.any(fn(l) { l.contains("error") }) == false)
}

///|
test "ODO: 显式 --record-length 是权威，不被静默换成实际长度" {
  let cpy = "_odort_explicit.cpy"
  odort_write(cpy, odort_data())
  let opts = odort_opts(cpy, cpy + ".dat")
  opts.record_length = Some(9)
  let prev = diag_capture_begin()
  let code = cmd_decode(opts, test_out)
  let lines = diag_capture_end(prev)
  odort_clean([cpy, cpy + ".dat"])
  // 按 9 切会把记录 1 从偏移 9 开始读，那里是 CNT 的低半字节 —— 不合法。
  // 修复前这里是 exit 0（被静默按 6 切、输出 3 条记录）。
  assert_true(code != 0)
  assert_true(lines.length() > 0)
}

///|
test "ODO: encode 拒绝长度不一的记录流（不再是 exit 0 写出坏文件）" {
  let cpy = "_odort_encode.cpy"
  @fs.write_string_to_file(cpy, odort_cpy()) catch {
    _ => ()
  }
  let json = "_odort_encode.jsonl"
  let out = "_odort_encode.dat"
  @fs.write_string_to_file(
    json, "{\"R.CNT\":2,\"R.TAIL\":\"CD\"}\n{\"R.CNT\":3,\"R.TAIL\":\"EF\"}\n",
  ) catch {
    _ => ()
  }
  let opts = odort_opts(cpy, "")
  opts.data = None
  opts.json = Some(json)
  opts.out = Some(out)
  let prev = diag_capture_begin()
  let code = cmd_encode(opts, test_out)
  let lines = diag_capture_end(prev)
  let wrote = (@fs.read_file_to_bytes(out) catch { _ => b"" }).length() > 0
  odort_clean([cpy, json, out])
  assert_eq(code, 1)
  assert_true(lines.any(fn(l) { l.contains("fixed-length") }))
  // 失败时不得留下半成品文件
  assert_true(wrote == false)
}
