// 第四轮评审 B1（cli）：wasm-gc 上 `decode --format jsonl --record-length` 会
// 把唯一的「尾部字节被丢弃」告知整条压掉（exit 0、正文无任何承载键），
// 调用方拿到的 16 字节文件被悄悄写成 10 字节。
//
// 空洞字节有 __tail_hex / __filler_hex / __record_bytes 承载；`--record-length`
// 多出来的字节没有承载键、encode 也还原不了，所以这条提示不是「可以压掉的
// 提示」——它在被压掉时就是静默丢数据。修法：闸关着（无 stderr + 写机读正文）
// 且真有字节会被丢时，直接拒绝输出（Fatal 恒发），exit 2。

///|
test "review16 B1: wasm-gc 写机读 JSONL 时 --record-length 丢字节必须拒绝而不是静默" {
  @fs.create_dir("_build/review16_b1") catch {
    _ => ()
  }
  let cpy = "_build/review16_b1/r.cpy"
  let dat = "_build/review16_b1/two8.dat"
  @fs.write_string_to_file(cpy, "01 R.\n  05 A PIC X(2).\n  05 B PIC 9(3).\n") catch {
    _ => abort("review16 B1: cannot write cpy")
  }
  @fs.write_bytes_to_file(
    dat, b"\xC1\xC2\xF1\xF2\xF3\x40\x40\x40\xC1\xC2\xF1\xF2\xF3\x40\x40\x40",
  ) catch {
    _ => abort("review16 B1: cannot write dat")
  }
  // 模拟「后端没有独立 stderr 且写机读正文」：闸关掉。
  let saved = diag_enabled.val
  diag_enabled.val = false
  let outs : Array[String] = []
  let warns : Array[String] = []
  let prev = diag_capture_begin()
  let code = run_cli(
    [
      "copybook", "decode", "--copybook", cpy, "--data", dat, "--format", "jsonl",
      "--record-length", "8",
    ],
    l => outs.push(l),
    l => warns.push(l),
  )
  let diags = diag_capture_end(prev)
  diag_enabled.val = saved
  @fs.remove_file(cpy) catch {
    _ => ()
  }
  @fs.remove_file(dat) catch {
    _ => ()
  }
  // 必须失败，且正文一条都不能出去（先判后写）
  if code == 0 {
    fail("wasm-gc jsonl + dropped bytes must not exit 0")
  }
  assert_eq(outs.length(), 0)
  let text = diags.join("\n")
  assert_true(text.contains("--record-length"))
  assert_true(text.contains("silently dropped"))
  ignore(warns)
}

///|
test "review16 B1: 没有字节会被丢时，闸关着也照常输出" {
  @fs.create_dir("_build/review16_b1") catch {
    _ => ()
  }
  let cpy = "_build/review16_b1/r2.cpy"
  let dat = "_build/review16_b1/one5.dat"
  @fs.write_string_to_file(cpy, "01 R.\n  05 A PIC X(2).\n  05 B PIC 9(3).\n") catch {
    _ => abort("review16 B1: cannot write cpy")
  }
  @fs.write_bytes_to_file(dat, b"\xC1\xC2\xF1\xF2\xF3") catch {
    _ => abort("review16 B1: cannot write dat")
  }
  let saved = diag_enabled.val
  diag_enabled.val = false
  let outs : Array[String] = []
  let warns : Array[String] = []
  let prev = diag_capture_begin()
  let code = run_cli(
    [
      "copybook", "decode", "--copybook", cpy, "--data", dat, "--format", "jsonl",
      "--record-length", "5",
    ],
    l => outs.push(l),
    l => warns.push(l),
  )
  let _ = diag_capture_end(prev)
  diag_enabled.val = saved
  @fs.remove_file(cpy) catch {
    _ => ()
  }
  @fs.remove_file(dat) catch {
    _ => ()
  }
  assert_eq(code, 0)
  assert_eq(outs.length(), 1)
  ignore(warns)
}
