// 第四轮评审 api-F3：`Decimal::to_string` 对 |scale| 超界既不 trap、也不静默回绕、
// 更不按 |scale| 分配。
//
// 旧行为（全部实测）：
//   scale = Int32::MIN      → "123"（`-scale` 回绕，循环一次不执行 → 静默错值）
//   scale = ±2147483647     → wasm `unreachable`（trap）
//   scale = 2_000_000       → 200 万字符（render_table 6 MB、render_jsonl 2 MB）
//
// 现在：|scale| > 4096 印 `<Decimal scale N out of range>`，且 `render_jsonl`
// 把它写成 JSON 字符串（不是非法 JSON）。

///|
test "review16 api-F3: 越界 scale 的 Decimal 不 trap、不静默回绕、不按 scale 分配" {
  // Int32 下限：以前 `-scale` 回绕成负、循环 0 次 → "123"
  let min_scale = Decimal::from_parts(123L, -2147483647 - 1, false)
  let a = min_scale.to_string()
  assert_true(a.contains("out of range"))
  assert_false(a == "123")
  // 上界：以前 wasm trap
  let huge = Decimal::from_parts(123L, 2147483647, false)
  assert_true(huge.to_string().contains("out of range"))
  let huge_neg = Decimal::from_parts(123L, -2147483647, false)
  assert_true(huge_neg.to_string().contains("out of range"))
  // 分配上界：以前真的产出 200 万字符
  let big = Decimal::from_parts(1L, 2000000, false)
  let text = big.to_string()
  assert_true(text.contains("out of range"))
  assert_true(text.length() < 128)
  // 合法域不受影响（38 位有效数字以内）
  assert_eq(Decimal::from_parts(123L, 2, false).to_string(), "1.23")
  assert_eq(Decimal::from_parts(123L, -2, false).to_string(), "12300")
  assert_eq(Decimal::from_parts(0L, 2, false).to_string(), "0.00")
}

///|
test "review16 api-F3: 越界 scale 的 Decimal 在 render_jsonl 里仍是合法 JSON" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC S9(3).\n"))
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Decimal(Decimal::from_parts(123L, 2147483647, false))
  let out = render_jsonl(layout, [row])
  // 标记必须以 JSON 字符串形式出现（带引号），整行仍可被解析
  assert_true(out.contains("\"<Decimal scale"))
  match parse_jsonl_row(layout, out.trim_end().to_string()) {
    Ok(_) => ()
    // 解析器可能因为「文本喂数值字段」拒绝该行 —— 那也是显式错误，不是非法 JSON
    Err(e) => assert_false(e.to_display().contains("invalid JSON"))
  }
}
