// CB-30（2026-11-29 第三十六轮）：**警告必须描述现在真实发生的事**。
//
// ## 缺陷形态（修复前实测，真 CLI）
//
//     $ copybook decode --copybook fill.cpy --data fill.dat        # exit 0
//     warning: ... once that side channel is gone (hand-written JSONL, a tool
//     that strips __ keys, ...) those bytes silently become 0x40. That is a
//     space character in EBCDIC, so the damaged record still looks valid.
//     {"R.A":"AB","R.B":"EF","__filler_hex":"4040","__filler_gap":[[2,4]]}
//
//     $ copybook encode --copybook fill.cpy --json stripped.jsonl --out rt.dat
//     encode: invalid bypass key: hole bytes have no carrier: ...              # exit 1
//     （rt.dat **没有生成**）
//
// 警告说「会被静默填成 0x40、记录看着仍然正常」，实际是**硬拒绝、不产出文件**。
// 方向正好相反：用户按警告会去下游找「哪几个字节变成了空格」，而真正的事实是
// 「根本没生成文件」。CB-27 把「缺键」变成确定的缺失信号、于是 encode 改成拒绝，
// 这是对的；错的是那句警告**照旧行为写的**，在预测一个已经不存在的行为。
//
// ## 判据（三条都要能证伪）
//
//   1. 删掉旁路键 → `encode` **exit ≠ 0**，且输出文件**没有生成**；
//   2. 诊断里**不再出现**「静默变 0x40 / 记录仍然看着正常」这类描述，
//      而是**点名拒绝**（`REFUSES`）—— 文案与可观察行为一致；
//   3. 反向：保留旁路键 → exit 0 且逐字节相同（CB-27 的正向面，这里并排再锁一次）。
//
// 注意：这条**不放宽** CB-27 的拒绝行为。判据是「拒绝 + 说清在拒绝」，
// 不是「别拒绝了」。

///|
fn cb30_cleanup() -> Unit {
  for
    p in [
      "_cb30_fill.cpy", "_cb30_fill.dat", "_cb30_ok.jsonl", "_cb30_stripped.jsonl",
      "_cb30_rt.dat", "_cb30_rt2.dat",
    ] {
    @fs.remove_file(p) catch {
      _ => ()
    }
  }
}

///|
fn cb30_opts(json : String, out : String) -> Options {
  {
    copybook: Some("_cb30_fill.cpy"),
    data: Some("_cb30_fill.dat"),
    json: Some(json),
    out: Some(out),
    format: "jsonl",
    record_length: None,
    float_mode: @lib.Hfp,
    given: [],
  }
}

///|
/// decode 侧写出 JSONL（与 `cmd_decode` 打印的完全同一份文本，去掉末尾换行）。
fn cb30_decode_to(path : String) -> Array[String] raise {
  let layout = load_layout("_cb30_fill.cpy", @lib.Hfp).unwrap()
  let record : Bytes = b"\xC1\xC2\x40\x40\xC5\xC6"
  let rows = @lib.decode_records(layout, record, layout.byte_length).unwrap()
  let text = @lib.render_jsonl(layout, rows)
  @fs.write_string_to_file(path, text[:text.length() - 1].to_owned())
  text.split("\n").map(fn(s) { s.to_owned() }).collect()
}

///|
fn cb30_any(lines : Array[String], needle : String) -> Bool {
  lines.any(fn(l) { l.contains(needle) })
}

///|
test "CB-30: 删掉旁路键 → 硬拒绝、不产出文件，警告不再说「静默填 0x40」" {
  cb30_cleanup()
  @fs.write_string_to_file(
    "_cb30_fill.cpy", "01 R.\n  05 A PIC X(2).\n  05 FILLER PIC X(2).\n  05 B PIC X(2).\n",
  ) catch {
    _ => fail("write cpy")
  }
  @fs.write_bytes_to_file("_cb30_fill.dat", b"\xC1\xC2\x40\x40\xC5\xC6") catch {
    _ => fail("write dat")
  }
  let decoded = cb30_decode_to("_cb30_ok.jsonl")
  // 前置：decode 确实把空洞字节带出来了（CB-27）。它没带的话本条会变成
  // 「测了另一件事」，所以先钉住。
  assert_true(cb30_any(decoded, "\"__filler_hex\":\"4040\""))
  // 1) 删掉旁路键
  @fs.write_string_to_file(
    "_cb30_stripped.jsonl", "{\"R.A\":\"AB\",\"R.B\":\"EF\"}",
  ) catch {
    _ => fail("write stripped")
  }
  let prev = diag_capture_begin()
  let code = cmd_encode(
    cb30_opts("_cb30_stripped.jsonl", "_cb30_rt.dat"),
    test_out,
  )
  let lines = diag_capture_end(prev)
  // 1a) 退出码必须非 0（拒绝，不是「成功但丢了几个字节」）
  assert_true(code != 0)
  // 1b) 输出文件必须**没有生成**（旧警告说「静默填 0x40」，那会写出文件）
  let written : Bytes = @fs.read_file_to_bytes("_cb30_rt.dat") catch {
    _ => b""
  }
  inspect(written.length(), content="0")
  // 2) 警告文案：不许再描述 CB-27 之前的行为
  assert_false(cb30_any(lines, "silently become 0x40"))
  assert_false(cb30_any(lines, "still looks valid"))
  // 而且必须**说清**是拒绝（这是文案与行为一致的正面判据）
  assert_true(cb30_any(lines, "REFUSES"))
  assert_true(cb30_any(lines, "no carrier"))
  // 3) 反向：保留旁路键 → exit 0 且逐字节相同
  let prev2 = diag_capture_begin()
  let code2 = cmd_encode(cb30_opts("_cb30_ok.jsonl", "_cb30_rt2.dat"), test_out)
  let lines2 = diag_capture_end(prev2)
  inspect(code2, content="0")
  let back : Bytes = @fs.read_file_to_bytes("_cb30_rt2.dat") catch { _ => b"" }
  assert_eq(back, b"\xC1\xC2\x40\x40\xC5\xC6")
  // 成功路径上**不该有拒绝消息**（`invalid bypass key:` 是拒绝路径的专属开头；
  // 布局警告里那句 `REFUSES` 说的是「原本会怎样」，与本次编码成没成功无关——
  // 实测它在这条成功路径上也在，所以判据只能盯拒绝消息本身，不能盯 REFUSES）。
  assert_false(cb30_any(lines2, "invalid bypass key"))
  ignore(lines2)
  cb30_cleanup()
}
