// 第十二轮评审 E1：`encode_record` 用**静态上界**布局做 ODO 空洞几何校验与回填，
// 而实际编码用的是按对象值重编译后的布局。
//
// 三个症状（同一根因）：
//   A) decode 自己产出的 JSONL —— `__tail_gap` 是实际布局的 [5,9)，静态上界布局
//      的尾部空洞是 [9,13) → encode_record 报 "must lie inside this record's tail gap(s)"，
//      而 encode_records 对同一行逐字节还原；
//   B) ODO 表后的 FILLER 空洞 —— 实际 [2,4)、静态 [4,6) → 同样被拒；
//   C) 伪造「静态长度」的几何 [[4,6]] 能通过 `gaps_within`（静态超集），随后
//      `restore_overlaps → Writer::set` 往 5 字节记录的下标 5 写 → wasm 越界 trap。
//
// 锁的是：两个编码入口对同一行必须逐字节同结果；任何几何都不得写出记录。

///|
fn r13_e1_hex(b : Bytes) -> String {
  let sb = StringBuilder()
  for i = 0; i < b.length(); i = i + 1 {
    let v = b[i].to_int()
    let hi = if v >> 4 < 10 { 0x30 + (v >> 4) } else { 0x57 + (v >> 4) }
    let lo = if (v & 0xF) < 10 { 0x30 + (v & 0xF) } else { 0x57 + (v & 0xF) }
    sb.write_char(hi.unsafe_to_char())
    sb.write_char(lo.unsafe_to_char())
  }
  sb.to_string()
}

///|
fn r13_e1_layout(src : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(src))
}

///|
test "review13 E1-A: encode_record 必须接受 decode 产出的 ODO 尾部几何" {
  let layout = r13_e1_layout(
    "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 1 TO 3 TIMES DEPENDING ON CNT.\n    10 A PIC X(2).\n  05 B PIC X(2).\n  05 V REDEFINES B PIC 9(6).\n",
  )
  let record : Bytes = b"\xF1\xC1\xC1\xC1\xC1\xC1\xC1\x40\x40"
  let row = decode_record(layout, record).unwrap()
  let jsonl = render_jsonl(layout, [row]).trim_end().to_owned()
  // decode 的尾部空洞按**实际**布局 5..9 写出，不是静态上界 9..13。
  assert_true(jsonl.contains("__tail_gap"))
  let back = parse_jsonl_row(layout, jsonl).unwrap()
  let single = match encode_record(layout, back) {
    Ok(b) => b
    Err(e) =>
      fail(
        "encode_record rejected decode's own JSONL (ODO tail geometry): \{e.to_display()}; jsonl=\{jsonl}",
      )
  }
  let batch = match encode_records(layout, [back]) {
    Ok(b) => b
    Err(e) => fail("encode_records must accept the same row: \{e.to_display()}")
  }
  assert_eq(r13_e1_hex(single), r13_e1_hex(record))
  assert_eq(r13_e1_hex(batch), r13_e1_hex(record))
}

///|
test "review13 E1-B: encode_record 必须接受 decode 产出的 ODO 中部 FILLER 几何" {
  let layout = r13_e1_layout(
    "01 R.\n  05 CNT PIC 9(1).\n  05 LINES OCCURS 1 TO 3 TIMES DEPENDING ON CNT.\n    10 X PIC X(1).\n  05 FILLER PIC X(2).\n  05 T PIC X(1).\n",
  )
  let record : Bytes = b"\xF1\xC1\xC3\xC4\xC2"
  let row = decode_record(layout, record).unwrap()
  let jsonl = render_jsonl(layout, [row]).trim_end().to_owned()
  // 实际布局的 FILLER 区是 [2,4)（静态上界是 [4,6)）。
  assert_true(jsonl.contains("__filler_gap"))
  let back = parse_jsonl_row(layout, jsonl).unwrap()
  let single = match encode_record(layout, back) {
    Ok(b) => b
    Err(e) =>
      fail(
        "encode_record rejected decode's own JSONL (ODO filler geometry): \{e.to_display()}; jsonl=\{jsonl}",
      )
  }
  let batch = match encode_records(layout, [back]) {
    Ok(b) => b
    Err(e) => fail("encode_records must accept the same row: \{e.to_display()}")
  }
  assert_eq(r13_e1_hex(single), r13_e1_hex(record))
  assert_eq(r13_e1_hex(batch), r13_e1_hex(record))
}

///|
test "review13 E1-C: 静态长度的 FILLER 几何必须报错，不能越界写" {
  let layout = r13_e1_layout(
    "01 R.\n  05 CNT PIC 9(1).\n  05 LINES OCCURS 1 TO 3 TIMES DEPENDING ON CNT.\n    10 X PIC X(1).\n  05 FILLER PIC X(2).\n  05 T PIC X(1).\n",
  )
  // [[4,6]] 是**静态 7 字节布局**的 FILLER 区；CNT=1 时实际记录只有 5 字节。
  // 修复前：gaps_within(静态超集) 放行 → restore 写 offset 5 → Array::set 越界 trap。
  let line = "{\"R.CNT\":1,\"R.LINES.X(1)\":\"A\",\"R.T\":\"B\",\"__filler_hex\":\"c3c4\",\"__filler_gap\":[[4,6]]}"
  let row = parse_jsonl_row(layout, line).unwrap()
  match encode_record(layout, row) {
    Ok(b) =>
      fail(
        "a gap beyond the 5-byte actual record must be rejected, got \{r13_e1_hex(b)}",
      )
    Err(e) => {
      let msg = e.to_display()
      assert_true(msg.contains("FILLER") || msg.contains("record"))
    }
  }
}
