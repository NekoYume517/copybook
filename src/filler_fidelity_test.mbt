// P1-2 回归：FILLER 区域的原始字节必须在 decode → JSONL → encode 与
// verify（内存往返）全链路逐字节保留，不能被 Writer 初始的 0x40 静默替换。
//
// 复现（修复前）：`01 R. 05 A PIC X(2). 05 FILLER PIC X(2). 05 B PIC X(2).`
// 数据 C1 C2 C3 C4 C5 C6 —— FILLER 区的 C3 C4 往返后变 40 40，
// `copybook verify` 自身 exit 1（byte mismatch at offset 2）。
// JSONL 契约保持：输出里不出现 FILLER 字段，旁路信息走保留键 __filler_hex
// （与 __tail_hex 同一手法）。
//
// **CB-27（2026-11-29 第三十五轮）改了「全 0x40 不携带」这一条**：见本文件
// 第二个用例。旧契约让 `decode` 的合法输出在 `encode` 那里被当成「缺载体」
// 拒绝，于是 `decode > out.jsonl && encode --json out.jsonl` 在 FILLER 区
// 填空格的记录上 exit 1（实测），而同一份数据 `verify` 报 byte-identical。

///|
test "filler: interior FILLER bytes survive the JSONL roundtrip (P1-2)" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(2).\n  05 FILLER PIC X(2).\n  05 B PIC X(2).\n",
    ),
  )
  inspect(layout.byte_length, content="6")
  let record = bs([0xC1, 0xC2, 0xC3, 0xC4, 0xC5, 0xC6])
  // 1) 宽容解码挂原始字节；JSONL 用 __filler_hex 带出 C3 C4
  let row = decode_record(layout, record).unwrap()
  match row.get("R.A") {
    Some(Text(s)) => inspect(s, content="AB")
    _ => fail("R.A must decode")
  }
  let text = render_jsonl(layout, [row])
  assert_true(text.contains("\"__filler_hex\":\"c3c4\""))
  // 2) JSONL 往返逐字节一致
  let parsed = parse_jsonl_row(layout, text).unwrap()
  assert_eq(encode_record(layout, parsed).unwrap(), record)
  // 3) 内存往返（verify 核心）逐字节一致
  match roundtrip_check(layout, record) {
    Ok(None) => ()
    Ok(Some(off)) =>
      fail("filler roundtrip must be byte-identical, diff at \{off}")
    Err(_) => fail("filler roundtrip must not error")
  }
}

///|
test "filler: all-space FILLER is carried too, so decode output is encodable (CB-27)" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(2).\n  05 FILLER PIC X(2).\n  05 B PIC X(2).\n",
    ),
  )
  // 全 0x40：真实 copybook 里 FILLER 区的**常态**（未赋值工作存储区）。
  let record = bs([0xC1, 0xC2, 0x40, 0x40, 0xC5, 0xC6])
  let row = decode_record(layout, record).unwrap()
  let text = render_jsonl(layout, [row])
  // CB-27 之前的契约是「不携带」，于是这一段字节在 JSONL 上无迹可寻，
  // 而 encode 的缺载体判据（CB-20-3）必须拒绝无迹可寻的空洞 ——
  // 两个各自正确的判据叠起来，恰好把 decode 自己的输出判成非法输入。
  assert_true(text.contains("\"__filler_hex\":\"4040\""))
  assert_true(text.contains("\"__filler_gap\":[[2,4]]"))
  // 1) decode → JSONL → encode：逐字节一致（这才是 L1 在 JSONL 路径上的判据）
  let parsed = parse_jsonl_row(layout, text).unwrap()
  assert_eq(encode_record(layout, parsed).unwrap(), record)
  // 2) 内存路径（`__record_bytes`）照旧逐字节保真
  assert_eq(encode_record(layout, row).unwrap(), record)
  match roundtrip_check(layout, record) {
    Ok(None) => ()
    _ => fail("space filler roundtrip must be byte-identical")
  }
  // 3) CB-20-3 的保护不能被这一次放宽吃掉：**手工**去掉快照的行仍然必须报错
  //    （它的形态与旧 decode 输出相同，但现在是「只有人删过键才会长这样」）。
  let bare = parse_jsonl_row(layout, "{\"R.A\":\"AB\",\"R.B\":\"EF\"}").unwrap()
  match encode_record(layout, bare) {
    Err(InvalidBypass(detail)) => assert_true(detail.contains("no carrier"))
    Ok(_) => fail("删掉 __filler_hex 的行不得静默补 0x40")
    Err(e) => fail("应当是 InvalidBypass，实际 \{e.to_display()}")
  }
}

///|
test "filler: trailing FILLER rides the __tail_hex path (P1-2)" {
  // 尾部 FILLER 是「主视图结束之后的空洞」，语义上与 REDEFINES 尾部空洞
  // 同类，走既有 __tail_hex 通道，同样必须保真。
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(1).\n  05 FILLER PIC X(2).\n"),
  )
  inspect(layout.byte_length, content="3")
  let record = bs([0xC1, 0xC3, 0xC4])
  let row = decode_record(layout, record).unwrap()
  let text = render_jsonl(layout, [row])
  assert_true(text.contains("\"__tail_hex\":\"c3c4\""))
  let parsed = parse_jsonl_row(layout, text).unwrap()
  assert_eq(encode_record(layout, parsed).unwrap(), record)
  match roundtrip_check(layout, record) {
    Ok(None) => ()
    _ => fail("trailing filler roundtrip must be byte-identical")
  }
}

///|
test "filler: multiple interior gaps each preserved in order (P1-2)" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(1).\n  05 FILLER PIC X(1).\n  05 B PIC X(1).\n  05 FILLER PIC X(1).\n  05 C PIC X(1).\n",
    ),
  )
  inspect(layout.byte_length, content="5")
  let record = bs([0xC1, 0xC3, 0xC5, 0xC7, 0xC9])
  let row = decode_record(layout, record).unwrap()
  let text = render_jsonl(layout, [row])
  // 两个 1 字节空洞按偏移序拼接：c3 c7
  assert_true(text.contains("\"__filler_hex\":\"c3c7\""))
  let parsed = parse_jsonl_row(layout, text).unwrap()
  assert_eq(encode_record(layout, parsed).unwrap(), record)
  match roundtrip_check(layout, record) {
    Ok(None) => ()
    _ => fail("multi-gap filler roundtrip must be byte-identical")
  }
}
