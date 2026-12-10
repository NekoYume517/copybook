// CB-A3（2026-11-10 审计；2026-12-09 复审修订）：__nibbles.sign 值域。
//
// ## 当前语义
//
// decode 的 zoned/packed 侧按 IBM「Sign representation of zoned and
// packed-decimal data」接受完整符号表 —— 正号 A/C/E/F、负号 B/D，并把实际
// 读到的半字节写进 `__nibbles.sign`。因此 encode 必须接受 A/B/C/D/E/F
// 全部六个值，否则 `decode → encode` 主工作流会拒收自己的输出（而同一份
// 数据的 `verify` 却报 byte-identical）。旧实现的白名单是 C/D/F，是 D2
// （2026-12-04）把 decode 拓宽之后的遗留。
//
// 值域之外的 0..9（以及 16+）仍然是损坏，显式报错。
//
// pad 侧：非零 pad 只在 COMP-3 有意义（尾字节高半字节），zoned 等其他
// 用法的 pad 被 encode 静默忽略——decode 从不为它们写 pad，pad≠0 只可能
// 是损坏。

///|
fn sd_encode_line(line : String) -> Result[Bytes, String] raise ParseError {
  let layout = compile_layout(parse_copybook("01  R.\n    05  N  PIC S9(3).\n"))
  match parse_jsonl_row(layout, line) {
    Err(e) => Err(e.to_display())
    Ok(row) =>
      match encode_record(layout, row) {
        Err(e) => Err(e.to_display())
        Ok(b) => Ok(b)
      }
  }
}

///|
test "CB-A3: sign=10（0xA）是合法正号，原样写回（不再静默降级）" {
  // decode 从 D2 起接受 A/C/E/F 正号；sign=10 必须写出 `F1 F2 A3`
  // 而不是报错，也不是退化成 F 区号。旧实现（白名单 C/D/F）会拒收。
  let b = sd_encode_line("{\"R.N\":123,\"__nibbles\":{\"R.N\":{\"sign\":10}}}").unwrap()
  assert_eq(b.length(), 3)
  assert_eq(b[0].to_int(), 0xF1)
  assert_eq(b[1].to_int(), 0xF2)
  assert_eq(b[2].to_int(), 0xA3)
}

///|
test "CB-A3: sign=14（0xE）是合法正号，原样写回" {
  let b = sd_encode_line("{\"R.N\":123,\"__nibbles\":{\"R.N\":{\"sign\":14}}}").unwrap()
  assert_eq(b.length(), 3)
  assert_eq(b[2].to_int(), 0xE3)
}

///|
test "CB-A3: sign=11（0xB）是合法负号，原样写回" {
  let b = sd_encode_line("{\"R.N\":-123,\"__nibbles\":{\"R.N\":{\"sign\":11}}}").unwrap()
  assert_eq(b.length(), 3)
  assert_eq(b[2].to_int(), 0xB3)
}

///|
test "CB-A3: sign=5 这种非法区号仍报错" {
  match sd_encode_line("{\"R.N\":123,\"__nibbles\":{\"R.N\":{\"sign\":5}}}") {
    Err(e) => assert_true(e.contains("sign must be one of"))
    Ok(_) => fail("sign=5 must be rejected")
  }
}

///|
test "CB-A3: 非零 pad 落在 zoned 字段必须报错" {
  // zoned 没有 pad 半字节；decode 从不为它写 pad。pad=5 被静默忽略
  // 是「损坏静默降级」的同型
  inspect(
    sd_encode_line(
      "{\"R.N\":123,\"__nibbles\":{\"R.N\":{\"sign\":12,\"pad\":5}}}",
    ),
    content="Err(invalid JSONL row: __nibbles['R.N'].pad applies only to COMP-3 fields, got 5)",
  )
}

///|
test "CB-A3: 合法 sign 与 pad=0 不受影响（修复不伤正路径）" {
  // sign 13（负）+ pad 0：decode 的正常输出形态，原样往返
  match
    sd_encode_line(
      "{\"R.N\":-123,\"__nibbles\":{\"R.N\":{\"sign\":13,\"pad\":0}}}",
    ) {
    Err(e) => fail("legal sign/pad must encode: \{e}")
    Ok(b) => {
      let want = [0xF1, 0xF2, 0xD3]
      assert_eq(b.length(), 3)
      for i in 0..<3 {
        assert_eq(b[i].to_int(), want[i])
      }
    }
  }
}
