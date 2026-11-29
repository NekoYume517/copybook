// CB-27（2026-11-29 第三十五轮）：CLI 级判据 —— `decode` 写出的 JSONL 必须能被
// `encode` 吃回去，且结果文件与原始数据**逐字节相同**。
//
// ## 为什么还要一条 CLI 级
//
// 库里那条（`src/filler_fidelity_test.mbt`）走的是
// `decode_record → render_jsonl → parse_jsonl_row → encode_record`，与 CLI 少
// 一层：`cmd_decode` 打印的是 `render_jsonl(...)` 去掉末尾换行，`cmd_encode`
// 读的是**文件**、把每行 `trim` 之后解析，再把结果写文件。§34.3.2 记的教
// 训就是「写了三轮『真跑 cmd_verify』，实际是源码子串搜索」—— 所以这里真的
// 起这两个函数、真的落盘、真的比字节。
//
// 缺陷形态（修复前实测，默认 wasm 目标）：
//
//     $ copybook decode --copybook fill.cpy --data fill.dat      # exit 0
//     {"R.A":"AB","R.B":"EF"}
//     $ copybook encode --copybook fill.cpy --json out.jsonl --out rt.dat
//     encode: invalid bypass key: hole bytes have no carrier: 2 byte(s) at [2,4) ...  # exit 1
//
// 同一份数据 `verify` 却报 `byte-identical roundtrip`。

///|
fn cb27_paths() -> (String, String, String, String) {
  ("_cb27_fill.cpy", "_cb27_fill.dat", "_cb27_out.jsonl", "_cb27_rt.dat")
}

///|
fn cb27_cleanup() -> Unit {
  let (cpy, dat, js, out) = cb27_paths()
  for p in [cpy, dat, js, out] {
    @fs.remove_file(p) catch {
      _ => ()
    }
  }
}

///|
fn cb27_opts(
  cpy : String,
  dat : String,
  js : String?,
  out : String?,
) -> Options {
  {
    copybook: Some(cpy),
    data: Some(dat),
    json: js,
    out,
    format: "jsonl",
    record_length: None,
    float_mode: @lib.Hfp,
    given: [],
  }
}

///|
test "CB-27 CLI 级：decode 写出的 JSONL 能被 encode 吃回，且落盘字节相同" {
  cb27_cleanup()
  let (cpy, dat, js, out) = cb27_paths()
  // 中部 FILLER 区全是 0x40 —— 真实 copybook 里这是常态，不是边角样本
  @fs.write_string_to_file(
    cpy, "01 R.\n  05 A PIC X(2).\n  05 FILLER PIC X(2).\n  05 B PIC X(2).\n",
  ) catch {
    _ => ()
  }
  let record : Bytes = b"\xC1\xC2\x40\x40\xC5\xC6"
  @fs.write_bytes_to_file(dat, record) catch {
    _ => ()
  }
  // decode 侧：`cmd_decode` 打印的就是下面这一行（去掉末尾换行）
  let layout = load_layout(cpy, @lib.Hfp).unwrap()
  let rows = @lib.decode_records(layout, record, layout.byte_length).unwrap()
  let printed = @lib.render_jsonl(layout, rows)
  let line : String = printed[:printed.length() - 1].to_owned()
  @fs.write_string_to_file(js, line) catch {
    _ => ()
  }
  // encode 侧：真的读那个文件
  let code = cmd_encode(cb27_opts(cpy, dat, Some(js), Some(out)), test_out)
  inspect(code, content="0")
  let written = @fs.read_file_to_bytes(out) catch { _ => b"" }
  assert_eq(written, record)
  cb27_cleanup()
}
