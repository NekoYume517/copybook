// D7（perf/内存）：只要布局有空洞，decode 就给每一行复制整条记录到
// `__record_bytes`。
//
// 40004 字节记录 × 5000 行 → 进程峰值 403 MB（200 MB 输入 + 200 MB 副本）。
// 而 `__record_bytes` 的唯一用途是**空洞字节**（`layout_tail_gap_bytes` /
// `layout_filler_gap_bytes` 按 gaps 取字节，encode 的 `gap_carrier_report`
// 也只用空洞位置）。整条复制里 99.99% 的字节，字段值里已经有了。
//
// 修法（批量入口 `decode_records`）：
//   - 布局没有静态空洞 → 不挂任何载体（既有行为，已由 `has_static_gaps` 保证）；
//   - 有静态空洞 → 只挂**空洞区间所需的字节**：`__tail_hex` / `__filler_hex`
//     （`Bytes`）+ 配套几何 `__tail_gap` / `__filler_gap`（规范串）。
//     这是 encode 早就实现了的 JSONL 载体，语义与 `__record_bytes` 等价；
//   - 单条入口 `decode_record` 保持整条 `__record_bytes`（内存有界，且
//     `decode → 改视图 → encode` 的既有语义不变）；
//   - `decode_records(..., ~whole_record_bytes = true)` 可回到旧行为。
//
// 等价的判据（本文件锁定）：对同一份数据，
//     render(decode_records) == render(decode_record)
//     encode(decode_records 的行) == encode(decode_record 的行) == 原始字节
// 包括**把一个视图改成 Null 之后**（那会把新的空洞暴露出来，旧字节必须还在）。

///|
/// 40000 字节主视图 + 4 字节尾部 FILLER：空洞 = [40000, 40004)。
fn r16d7_big_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(40000).\n  05 FILLER PIC X(4).\n"),
  )
}

///|
fn r16d7_big_record() -> Bytes {
  let arr : Array[Int32] = []
  for i = 0; i < 40000; i = i + 1 {
    arr.push(0xC1)
  }
  arr.push(0xFF)
  arr.push(0xFE)
  arr.push(0xFD)
  arr.push(0xFC)
  bs(arr)
}

///|
/// 一行里所有空洞载体的字节总数（`__record_bytes` / `__tail_hex` / `__filler_hex`）。
fn r16d7_carrier_bytes(row : Map[String, CellValue]) -> Int32 {
  let mut n = 0
  for k in ["__record_bytes", "__tail_hex", "__filler_hex"] {
    match row.get(k) {
      Some(Bytes(b)) => n = n + b.length()
      _ => ()
    }
  }
  n
}

///|
test "review16 D7: a 40004-byte record carries gap bytes only" {
  let layout = r16d7_big_layout()
  let rec = r16d7_big_record()
  assert_eq(layout.byte_length, 40004)
  let rows = match decode_records(layout, rec, layout.byte_length) {
    Ok(r) => r
    Err(e) => abort("decode_records failed: " + e.to_display())
  }
  assert_eq(rows.length(), 1)
  let row = rows[0]
  // 修复前：整条 40004 字节的副本
  assert_true(row.get("__record_bytes") is None)
  let carried = r16d7_carrier_bytes(row)
  assert_eq(carried, 4)
  // 空洞字节本身必须还在（否则字节保真就没了）
  let tail = match row.get("__tail_hex") {
    Some(Bytes(b)) => b
    _ => abort("expected a __tail_hex carrier for the 4-byte tail hole")
  }
  assert_eq(tail.length(), 4)
  assert_eq(tail[0].to_int(), 0xFF)
  assert_eq(tail[3].to_int(), 0xFC)
}

///|
test "review16 D7: render_jsonl output is unchanged by the carrier switch" {
  let layout = r16d7_big_layout()
  let rec = r16d7_big_record()
  let batch = match decode_records(layout, rec, layout.byte_length) {
    Ok(r) => r
    Err(e) => abort("decode_records failed: " + e.to_display())
  }
  // 单条入口仍是整条 `__record_bytes`（既有语义）：它的渲染结果就是基准。
  let single = match decode_record(layout, rec) {
    Ok(m) => m
    Err(e) => abort("decode_record failed: " + e.to_display())
  }
  assert_true(single.get("__record_bytes") is Some(Bytes(_)))
  let from_batch = render_jsonl(layout, batch)
  let from_single = render_jsonl(layout, [single])
  if from_batch != from_single {
    abort(
      "render_jsonl changed with the compact carrier:\n batch=" +
      from_batch +
      "\n single=" +
      from_single,
    )
  }
}

///|
test "review16 D7: in-memory encode of a compact row is byte-identical" {
  let layout = r16d7_big_layout()
  let rec = r16d7_big_record()
  let rows = match decode_records(layout, rec, layout.byte_length) {
    Ok(r) => r
    Err(e) => abort("decode_records failed: " + e.to_display())
  }
  match encode_record(layout, rows[0]) {
    Ok(b) => assert_eq(b, rec)
    Err(e) => abort("in-memory encode must roundtrip: " + e.to_display())
  }
  // JSONL 路径同样逐字节往返
  let line = render_jsonl(layout, rows).trim_end().to_string()
  let parsed = match parse_jsonl_row(layout, line) {
    Ok(m) => m
    Err(e) => abort("parse failed: " + e.to_display())
  }
  match encode_record(layout, parsed) {
    Ok(b) => assert_eq(b, rec)
    Err(e) =>
      abort("JSONL roundtrip must stay byte-identical: " + e.to_display())
  }
}

///|
/// 只有重定义视图覆盖的尾部空洞：`M` 占 2 字节，视图 `A` 覆盖 4 字节。
fn r16d7_view_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook("01 R.\n  05 M PIC X(2).\n  05 A REDEFINES M PIC X(4).\n"),
  )
}

///|
test "review16 D7: nulling a view after decode still restores the original bytes" {
  // **这是整条修复的关键等价性**：静态空洞载体必须覆盖「视图被编辑成 Null
  // 之后才暴露出来的空洞」，否则那几字节会落回 0x40（静默改字节）。
  //
  // 记录 C1 C2 C3 C4：M（X(2)）覆盖 [0,2)，视图 A（X(4)）覆盖 [0,4)。
  // 两个视图都解得出，所以**此刻**没有空洞；把 A 改成 Null，[2,4) 才空出来。
  let layout = r16d7_view_layout()
  assert_eq(layout.byte_length, 4)
  let rec = bs([0xC1, 0xC2, 0xC3, 0xC4])
  let batch = match decode_records(layout, rec, layout.byte_length) {
    Ok(r) => r
    Err(e) => abort("decode_records failed: " + e.to_display())
  }
  let single = match decode_record(layout, rec) {
    Ok(m) => m
    Err(e) => abort("decode_record failed: " + e.to_display())
  }
  // 视图此刻有值：空洞为空
  assert_true(batch[0].get("R.A") is Some(Text(_)))
  // 让视图变成 Null：尾部 [2,4) 于是成为空洞
  let edited_batch = batch[0].copy()
  edited_batch["R.A"] = Null
  let edited_single = single.copy()
  edited_single["R.A"] = Null
  let from_batch = match encode_record(layout, edited_batch) {
    Ok(b) => b
    Err(e) =>
      abort("compact carrier must still restore the hole: " + e.to_display())
  }
  let from_single = match encode_record(layout, edited_single) {
    Ok(b) => b
    Err(e) => abort("whole-record carrier failed: " + e.to_display())
  }
  assert_eq(from_batch, from_single)
  // 空洞字节没有被写成 0x40
  assert_eq(from_batch[2].to_int(), 0xC3)
  assert_eq(from_batch[3].to_int(), 0xC4)
}

///|
test "review16 D7: a view-only tail hole still renders and roundtrips on the JSONL path" {
  // 同一形态走文本路径：视图解不出（→ Null）时尾部是空洞，载体必须把它带出去。
  let layout = r16d7_view_layout()
  // 前两字节可打印、后两字节不可打印：M 解得出，视图 A 解不出 → [2,4) 是空洞
  let rec = bs([0xC1, 0xC2, 0xFF, 0xEE])
  let rows = match decode_records(layout, rec, layout.byte_length) {
    Ok(r) => r
    Err(e) => abort("decode_records failed: " + e.to_display())
  }
  let single = match decode_record(layout, rec) {
    Ok(m) => m
    Err(e) => abort("decode_record failed: " + e.to_display())
  }
  let from_batch = render_jsonl(layout, rows)
  let from_single = render_jsonl(layout, [single])
  if from_batch != from_single {
    abort(
      "render_jsonl differs:\n batch=" + from_batch + "\n single=" + from_single,
    )
  }
  if !from_batch.contains("\"__tail_hex\":\"ffee\"") {
    abort("tail bytes must be carried: " + from_batch)
  }
  let parsed = match
    parse_jsonl_row(layout, from_batch.trim_end().to_string()) {
    Ok(m) => m
    Err(e) => abort("parse failed: " + e.to_display())
  }
  match encode_record(layout, parsed) {
    Ok(b) => assert_eq(b, rec)
    Err(e) => abort("JSONL roundtrip failed: " + e.to_display())
  }
}

///|
test "review16 D7: a hole-free layout carries nothing on either entry" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC X(4).\n"))
  let rows = match decode_records(layout, b"\xC1\xC2\xC3\xC4", 4) {
    Ok(r) => r
    Err(e) => abort("decode_records failed: " + e.to_display())
  }
  assert_eq(r16d7_carrier_bytes(rows[0]), 0)
  let single = match decode_record(layout, b"\xC1\xC2\xC3\xC4") {
    Ok(m) => m
    Err(e) => abort("decode_record failed: " + e.to_display())
  }
  assert_eq(r16d7_carrier_bytes(single), 0)
}

///|
test "review16 D7: the legacy whole-record carrier is still reachable" {
  // 兼容开关：需要「decode → 改视图 → encode」而不依赖几何的调用方可以要回
  // 整条 `__record_bytes`。
  let layout = r16d7_big_layout()
  let rec = r16d7_big_record()
  let rows = match
    decode_records(layout, rec, layout.byte_length, whole_record_bytes=true) {
    Ok(r) => r
    Err(e) => abort("decode_records failed: " + e.to_display())
  }
  match rows[0].get("__record_bytes") {
    Some(Bytes(b)) => assert_eq(b.length(), 40004)
    _ => abort("whole_record_bytes=true must attach the full record")
  }
  match encode_record(layout, rows[0]) {
    Ok(b) => assert_eq(b, rec)
    Err(e) => abort("legacy path must still roundtrip: " + e.to_display())
  }
}
