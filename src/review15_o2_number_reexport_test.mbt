// review15 O2：数值字段经一次 `parse_jsonl_row` 之后再 `render_jsonl`，
// 必须仍是 JSON number（API §6：Int / Decimal / 有限 Float 输出 JSON number）。
//
// 缺陷：`parse_jsonl_row` 把 `Json::Number` 一律存成 `Text`，而 `render_jsonl`
// 只按单元格类型决定 JSON 类型，于是
//
//     render(decode(x))            → {"R.N":123,"R.C":10}
//     render(parse(上面那一行))     → {"R.N":"123","R.C":"10"}
//
// 「同一份数据两次导出可逐字节比较」在这类字段上不成立。修法在 render 侧：
// 数值类 PIC 上的 `Text` 若本身是合法十进制字面量，就按 number 写回。

///|
fn r15o2_reexport(
  copybook : String,
  record : Bytes,
) -> (String, String) raise ParseError {
  let layout = compile_layout(parse_copybook(copybook))
  let first = render_jsonl(layout, [decode_record(layout, record).unwrap()])
  let row = parse_jsonl_row(layout, first.trim_end().to_string()).unwrap()
  let second = render_jsonl(layout, [row])
  (first, second)
}

///|
test "review15 O2: unsigned zoned + COMP stay numbers after a re-export" {
  let (first, second) = r15o2_reexport(
    "01 R.\n  05 N PIC 9(3).\n  05 C PIC S9(4) COMP.\n",
    bs([0xF1, 0xF2, 0xF3, 0x00, 0x0A]),
  )
  assert_eq(first, "{\"R.N\":123,\"R.C\":10}\n")
  assert_eq(second, first)
}

///|
test "review15 O2: every numeric family survives a re-export" {
  let cases : Array[(String, Bytes)] = [
    // 无符号 zoned
    ("01 R.\n  05 A PIC 9(3).\n", bs([0xF1, 0xF2, 0xF3])),
    // 有符号 zoned（负号 D）
    ("01 R.\n  05 A PIC S9(3).\n", bs([0xF1, 0xF2, 0xD3])),
    // COMP
    ("01 R.\n  05 A PIC S9(4) COMP.\n", bs([0x00, 0x0A])),
    // COMP-5
    ("01 R.\n  05 A PIC S9(4) COMP-5.\n", bs([0x00, 0x0A])),
    // COMP-3
    ("01 R.\n  05 A PIC S9(3)V99 COMP-3.\n", bs([0x12, 0x34, 0x5C])),
    // COMP-1（HFP 1.0）
    ("01 R.\n  05 A COMP-1.\n", bs([0x41, 0x10, 0x00, 0x00])),
    // COMP-2（HFP 1.0）
    (
      "01 R.\n  05 A COMP-2.\n",
      bs([0x41, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]),
    ),
  ]
  for (copybook, record) in cases {
    let (first, second) = r15o2_reexport(copybook, record)
    // 第一次导出就已经是 number（不是带引号的字符串）
    assert_false(first.contains("\":\""))
    assert_eq(second, first)
  }
}

///|
test "review15 O2: exponent-form and negative-zero floats survive a re-export" {
  // COMP-1/2 的文本形态可能是指数记法（`1e-7`）或 `-0`：parse 会把指数展开成
  // 定点串，第二次导出必须回到同一个 JSON number，而不是变成字符串。
  let layout = compile_layout(parse_copybook("01 R.\n  05 A COMP-2.\n"))
  let vals : Array[CellValue] = [
    CellValue::Float(1.0e-7),
    CellValue::Float(-1.0e-7),
    CellValue::Float(0.0),
    CellValue::Float(-0.0),
  ]
  for v in vals {
    let row : Map[String, CellValue] = Map([("R.A", v)])
    let first = render_jsonl(layout, [row])
    let second = render_jsonl(layout, [
      parse_jsonl_row(layout, first.trim_end().to_string()).unwrap(),
    ])
    assert_eq(second, first)
    assert_false(first.contains("\":\""))
  }
}

///|
test "review15 O2: text fields that look numeric stay strings" {
  // 字符类字段的值就是文本：`PIC X(3)` 里的 "123" 不能被当成 number 写出来
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC X(3).\n"))
  let row = parse_jsonl_row(layout, "{\"R.A\":\"123\"}").unwrap()
  assert_eq(render_jsonl(layout, [row]), "{\"R.A\":\"123\"}\n")
}

///|
test "review15 O2: a non-numeric string on a numeric field stays a string" {
  // 手写 JSONL 里数值字段给了非数字文本：不能凭空造出一个非法 JSON 字面量
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC 9(3).\n"))
  let row = parse_jsonl_row(layout, "{\"R.A\":\"007\"}").unwrap()
  let out = render_jsonl(layout, [row])
  // "007" 不是合法 JSON number 字面量（前导零），要么保持字符串，要么规范化
  assert_true(out == "{\"R.A\":\"007\"}\n" || out == "{\"R.A\":7}\n")
}
