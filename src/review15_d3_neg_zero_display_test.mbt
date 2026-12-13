// 第十五轮评审（decode 域）D3：
//
// **浮点 `-0` 在 `--format table` / `CellValue::to_display` / `Show` 上变成
// `0`，而同一条记录的 JSONL 是 `-0`。**
//
// ## 缺陷形态（修复前实测）
//
//     01 R.
//         05 A PIC S9(7) COMP-1.
//
// 记录 `80 00 00 00`（HFP 负零）：
//   - `decode`（jsonl）    → `{"R.A":-0}`          ← 对
//   - `decode --format table` 单元格 → `0`          ← 符号位丢了
//   - `CellValue::to_display(Float(-0.0))` → `"0"`  ← 同一处
//
// ## 根因
//
// `to_display` 的 `Float` / `FloatRaw` 分支用 `f.to_string()`，而
// `Double::to_string()` 对 ±0 都返回 `"0"`（符号位在文本这一环丢失）。
// `output.mbt` 的 `cell_to_json` 早在 CB-17 就改用了 `format_json_number`
// （它 reinterpret 成 Int64 取符号位），但 `to_display` 这一份没跟上 ——
// 于是「给人看的表格」与「给机器的 JSONL」对同一个值给出不同文本。
//
// ## 判据
//
// `to_display` 的浮点分支与 `cell_to_json` 同源（`format_json_number`），
// `Show`（复用 `to_display`）自动跟上；zoned / packed 的 `-0` 本来就对
// （它们走 `Decimal::to_string`），必须继续保持。
//
// 顺带订正 `decode.mbt` 里「表格与 JSONL 共用」的注释 —— 修复前它只在
// Decimal / Int / Text 上成立，浮点这一支不成立。

///|
/// 十六进制串 → BytesView（测试内部用；`hex_to_bytes` 是本包私有实现）。
fn r15d3_hex(h : String) -> BytesView {
  let cs = h.to_array()
  let out : Array[Byte] = []
  fn nib(c : Char) -> Int32 {
    if c >= '0' && c <= '9' {
      c.to_int() - '0'.to_int()
    } else if c >= 'a' && c <= 'f' {
      c.to_int() - 'a'.to_int() + 10
    } else {
      c.to_int() - 'A'.to_int() + 10
    }
  }
  let mut i = 0
  while i < cs.length() {
    out.push(((nib(cs[i]) << 4) | nib(cs[i + 1])).to_byte())
    i = i + 2
  }
  Bytes::from_array(out)[:]
}

///|
/// 单元的文本形式：`to_display` 与 `Show` 必须给出**同一串**。
fn r15d3_both(v : CellValue) -> (String, String) {
  (v.to_display(), Show::to_string(v))
}

///|
test "D3: to_display 与 Show 必须保住浮点负零的符号位" {
  let (disp, shown) = r15d3_both(Float(-0.0))
  assert_eq(disp, "-0")
  assert_eq(shown, "-0")
  // FloatRaw（COMP-2 超精度路径）同一份文本
  let (disp_raw, shown_raw) = r15d3_both(FloatRaw(-0.0, b"\x80\x00\x00\x00"))
  assert_eq(disp_raw, "-0")
  assert_eq(shown_raw, "-0")
  // 正零不能凭空长出负号
  assert_eq(CellValue::to_display(Float(0.0)), "0")
  assert_eq(CellValue::to_display(FloatRaw(0.0, b"\x00\x00\x00\x00")), "0")
}

///|
test "D3: 表格单元格与 JSONL 对同一条 COMP-1 记录必须是同一个 `-0`" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(7) COMP-1.\n"),
  )
  let rec = r15d3_hex("80000000")
  let row = decode_record(layout, rec).unwrap()
  match row.get("R.A") {
    Some(Float(f)) => assert_true(f == 0.0)
    _ => fail("expected a Float cell")
  }
  let jsonl = render_jsonl(layout, [row])
  assert_true(jsonl.contains("\"R.A\":-0"))
  let table = render_table(layout, [row])
  // 表格里的单元格必须是 `-0`（修复前是 `0`）
  assert_true(table.contains("-0"))
  // 两侧文本同源：表格最后一条非空行就是唯一的数据行
  let mut cell = ""
  for line in table.split("\n") {
    let t = line.to_owned()
    if t.trim() != "" {
      cell = t.trim().to_owned()
    }
  }
  assert_eq(cell, "-0")
}

///|
test "D3 回归：zoned / packed 的 -0 在表格里仍然印 -0" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(3).\n  05 B PIC S9(3) COMP-3.\n"),
  )
  // zoned F0 F0 D0（符号 D） + packed 00 0D
  let row = decode_record(layout, r15d3_hex("F0F0D0000D")).unwrap()
  assert_eq(CellValue::to_display(row.get("R.A").unwrap()), "-0")
  assert_eq(CellValue::to_display(row.get("R.B").unwrap()), "-0")
  let table = render_table(layout, [row])
  assert_true(table.contains("-0"))
  // 正零仍是 0
  let pos = decode_record(layout, r15d3_hex("F0F0F0000C")).unwrap()
  assert_eq(CellValue::to_display(pos.get("R.A").unwrap()), "0")
  assert_eq(CellValue::to_display(pos.get("R.B").unwrap()), "0")
}

///|
test "D3 回归：非零浮点的文本形态一点不动（含 NaN / ±Infinity / 指数记法）" {
  // 与修复前 `f.to_string()` 的实测输出逐个比对
  assert_eq(CellValue::to_display(Float(1234.0)), "1234")
  assert_eq(CellValue::to_display(Float(1.5)), "1.5")
  assert_eq(CellValue::to_display(Float(1.0e-7)), "1e-7")
  assert_eq(CellValue::to_display(Float(1.0e300)), "1e+300")
  assert_eq(CellValue::to_display(Float(1.0 / 0.0)), "Infinity")
  assert_eq(CellValue::to_display(Float(-1.0 / 0.0)), "-Infinity")
  let nan = 1.0 / 0.0 - 1.0 / 0.0
  assert_eq(CellValue::to_display(Float(nan)), "NaN")
  // JSONL 与表格对普通浮点也必须同文本（cell_to_json 与 to_display 同源）
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(7) COMP-1.\n"),
  )
  let row = decode_record(layout, r15d3_hex("42F00000")).unwrap()
  let cell = CellValue::to_display(row.get("R.A").unwrap())
  assert_true(render_table(layout, [row]).contains(cell))
  assert_true(render_jsonl(layout, [row]).contains(cell))
}

///|
test "D3: IEEE 浮点模式下的 -0 同结论（--float-mode ieee）" {
  let layout = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 A COMP-1.\n"),
    Ieee754,
  )
  let row = decode_record(layout, r15d3_hex("80000000")).unwrap()
  assert_eq(CellValue::to_display(row.get("R.A").unwrap()), "-0")
  let table = render_table(layout, [row])
  assert_true(table.contains("-0"))
}
