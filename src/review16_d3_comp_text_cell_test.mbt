// D3（contradiction）：COMP-1 / COMP-2 的 Text 单元格：表格印展开式、
// JSONL 印指数式。
//
// `CellValue::to_display` 只对 `Float` / `FloatRaw` 走 `format_json_number`，
// `Text` 直接返回原串；而 `parse_jsonl_row` 把每个 JSON number 存成 `Text`
// （原文优先）。于是同一段字节：
//
//     render_jsonl(decode(rec))            → {"R.A":2.0848244276918748e-16}
//     render_table(decode(rec))            → 2.0848244276918748e-16
//     render_table(parse(第一行))          → 0.00000000000000020848244276918748
//
// 第二次导出把列宽从 22 撑到 34，「同一份数据两次导出可逐字节比较」直接失效。
//
// 修法：把「某 CellValue 在某 PIC 上印成什么」收成一个函数 `cell_text(pic, v)`，
// `render_table` 与 `to_display` 的浮点分支同源；COMP-1/COMP-2 上的 `Text`
// 先 `parse_double` 再 `format_json_number`，解析失败退回原串（与
// `numeric_text_json` 的坏字面量回退同一条路）。

///|
fn r16d3_comp1_layout() -> RecordLayout raise ParseError {
  compile_layout(parse_copybook("01 R.\n  05 A COMP-1.\n"))
}

///|
fn r16d3_comp2_layout() -> RecordLayout raise ParseError {
  compile_layout(parse_copybook("01 R.\n  05 B COMP-2.\n"))
}

///|
/// 一次 decode 的表格 vs 「decode → JSONL → parse」的表格。
fn r16d3_tables(layout : RecordLayout, rec : Bytes) -> (String, String, String) {
  let rows = match decode_records(layout, rec, layout.byte_length) {
    Ok(r) => r
    Err(e) => abort("decode_records failed: " + e.to_display())
  }
  let direct = render_table(layout, rows)
  let line = render_jsonl(layout, rows).trim_end().to_string()
  let parsed = match parse_jsonl_row(layout, line) {
    Ok(m) => m
    Err(e) => abort("parse_jsonl_row failed: " + e.to_display())
  }
  let second = render_table(layout, [parsed])
  (direct, second, line)
}

///|
test "review16 D3: COMP-1 table is stable across render → parse → render" {
  let layout = r16d3_comp1_layout()
  let (direct, second, line) = r16d3_tables(
    layout,
    bs([0x33, 0xF0, 0x5D, 0x28]),
  )
  // 前提自检：这个值确实落在指数记法区间，否则本条是空转
  if !line.contains("e-") {
    abort("expected exponent notation in JSONL, got: " + line)
  }
  if direct != second {
    abort(
      "table differs after a JSONL roundtrip:\n--- direct ---\n" +
      direct +
      "--- parsed ---\n" +
      second,
    )
  }
  if !direct.contains("e-") {
    abort("table must print the same exponent form as JSONL, got: " + direct)
  }
}

///|
test "review16 D3: COMP-2 table is stable across render → parse → render" {
  let layout = r16d3_comp2_layout()
  let (direct, second, line) = r16d3_tables(
    layout,
    bs([0x33, 0xF0, 0x5D, 0x28, 0x00, 0x00, 0x00, 0x00]),
  )
  if !line.contains("e-") {
    abort("expected exponent notation in JSONL, got: " + line)
  }
  if direct != second {
    abort(
      "table differs after a JSONL roundtrip:\n--- direct ---\n" +
      direct +
      "--- parsed ---\n" +
      second,
    )
  }
  if !direct.contains("e-") {
    abort("table must print the same exponent form as JSONL, got: " + direct)
  }
}

///|
test "review16 D3: a non-numeric Text cell is still printed verbatim" {
  // 反向外壳：`cell_text` 只对 COMP-1/COMP-2 做 double 中转。`PIC X` 上的
  // Text 必须原样输出（手写 JSONL 里的 "007" 不能变成 "7"）。
  let layout = compile_layout(parse_copybook("01 R.\n  05 S PIC X(4).\n"))
  let row : Map[String, CellValue] = Map([])
  row["R.S"] = Text("007")
  let table = render_table(layout, [row])
  if !table.contains("007") {
    abort("X field text must be verbatim, got: " + table)
  }
  // 同样：COMP-1 上的坏字面量退回原串，而不是变成 0
  let comp1 = r16d3_comp1_layout()
  let bad : Map[String, CellValue] = Map([])
  bad["R.A"] = Text("not-a-number")
  let t = render_table(comp1, [bad])
  if !t.contains("not-a-number") {
    abort("unparsable COMP-1 text must fall back to the raw string, got: " + t)
  }
}
