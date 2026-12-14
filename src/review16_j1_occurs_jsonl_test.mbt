// 本轮（J1，silent-wrong）：手工构造的 `occurs > 1` 布局在 JSONL 往返里丢值。
//
// ## 缺陷形态（修复前）
//
// `decode_record` 对未展开的 `OCCURS n` 按元素展开，键是 `PATH(i)`：
// `R.A(1)` / `R.A(2)` / `R.A(3)`。而 `parse_jsonl_row` 的**已知键集合**只按
// `field.path`（即 `R.A`）建，于是：
//
//   - `{"R.A(1)":"A"}` 被判成 `unknown field key 'R.A(1)'`，而报错文案推荐的
//     正是「`G.A(1)` 这种组级 OCCURS 写法」—— 自己拒收自己推荐的形态；
//   - 就算绕过键校验，取值循环也只查 `field.path`，三个元素一个都读不到。
//
// 结果：`decode → render_jsonl → parse → encode` 把三个元素全丢
// （`C1 C2 C3` → `40 40 40`）。
//
// ## 修法
//
// 键集合与取值两侧都支持「`PATH(i)` 逐元素」形态，与 `encode` 的
// `occurs_element_values` 同一套键。`render_jsonl` 不在本域（D5 处理），
// 这里只锁 parse 侧：只要给的是 `PATH(i)`，就必须逐元素落进行映射。
//
// ## 语义边界（与 `occurs_element_values` 一致）
//
//   - 显式下标键优先；
//   - 裸路径 `R.A` / 裸名 `A` 是**第一项的后备**，不是三个元素一起赋值；
//   - 超出 `occurs` 的下标（`R.A(4)`）不是合法键，照旧报错。

///|
/// 本轮（J1）夹具：`05 A PIC X(1) OCCURS 3` 的**手工未展开**布局形态
/// （`compile_layout` 会把它摊平成三个字段，这里故意保留 `occurs = 3`）。
fn review16_j1_layout() -> RecordLayout raise ParseError {
  let compiled = compile_layout(parse_copybook("01 R.\n    05 A PIC X(1).\n"))
  let field = { ..compiled.fields[0], occurs: 3, total_length: 3, }
  { ..compiled, byte_length: 3, fields: [field], all_fields: [field], }
}

///|
fn review16_j1_msg(layout : RecordLayout, line : String) -> String {
  match parse_jsonl_row(layout, line) {
    Ok(_) => "ok"
    Err(e) => e.to_display()
  }
}

///|
test "review16(J1): 手建 occurs>1 的 PATH(i) 键被 parse 接受且逐元素编码" {
  let layout = review16_j1_layout()
  let bytes = b"\xC1\xC2\xC3"
  // decode 产出的键就是 `PATH(i)` 形态（这是本条的起点，也是 encode 认的形态）
  let decoded = match decode_record(layout, bytes) {
    Ok(r) => r
    Err(e) => fail("decode: \{e.to_display()}")
  }
  assert_true(decoded.get("R.A(1)") is Some(_))
  assert_true(decoded.get("R.A(2)") is Some(_))
  assert_true(decoded.get("R.A(3)") is Some(_))
  // 修复前：Err(invalid JSONL row: unknown field key 'R.A(1)': … check OCCURS naming …)
  let line = "{\"R.A(1)\":\"A\",\"R.A(2)\":\"B\",\"R.A(3)\":\"C\"}"
  assert_eq(review16_j1_msg(layout, line), "ok")
  let row = match parse_jsonl_row(layout, line) {
    Ok(m) => m
    Err(_) => fail("PATH(i) element keys must parse")
  }
  match encode_record(layout, row) {
    Ok(out) => assert_eq(out, bytes)
    Err(e) => fail("encode: \{e.to_display()}")
  }
}

///|
test "review16(J1): decode 出来的行原序回解析后逐字节往返" {
  let layout = review16_j1_layout()
  let bytes = b"\xC1\xC2\xC3"
  let decoded = match decode_record(layout, bytes) {
    Ok(r) => r
    Err(e) => fail("decode: \{e.to_display()}")
  }
  // 用手工拼的 JSONL 模拟 `render_jsonl` 对未展开 OCCURS 的**期望**输出形态：
  // 每个元素一个 `PATH(i)` 键（D5 在 output 侧对齐这一点）。
  let line = "{\"R.A(1)\":\"A\",\"R.A(2)\":\"B\",\"R.A(3)\":\"C\"}"
  let parsed = match parse_jsonl_row(layout, line) {
    Ok(m) => m
    Err(e) => fail("parse: \{e.to_display()}")
  }
  assert_eq(parsed.length(), decoded.length())
  for k in decoded.keys() {
    assert_true(parsed.get(k) is Some(_))
  }
}

///|
test "review16(J1): 裸路径与裸名是既有兼容形态，只补给第一个元素" {
  let layout = review16_j1_layout()
  // 裸路径 `R.A`：修复前后都必须被接受（既有兼容形态）
  assert_eq(review16_j1_msg(layout, "{\"R.A\":\"A\"}"), "ok")
  let row = match parse_jsonl_row(layout, "{\"R.A\":\"A\"}") {
    Ok(m) => m
    Err(_) => fail("bare path must stay accepted")
  }
  match encode_record(layout, row) {
    // 第一项 A，其余未赋值 → 空格
    Ok(out) => assert_eq(out, b"\xC1\x40\x40")
    Err(e) => fail("encode: \{e.to_display()}")
  }
  // 裸名 `A` 同理（COBOL 惯用写法）
  assert_eq(review16_j1_msg(layout, "{\"A\":\"A\"}"), "ok")
  // 显式下标优先于裸路径（`occurs_element_values` 的次序）
  assert_eq(review16_j1_msg(layout, "{\"R.A\":\"X\",\"R.A(1)\":\"A\"}"), "ok")
  let both = match parse_jsonl_row(layout, "{\"R.A\":\"X\",\"R.A(1)\":\"A\"}") {
    Ok(m) => m
    Err(_) => fail("indexed plus bare path must parse")
  }
  match encode_record(layout, both) {
    Ok(out) => assert_eq(out, b"\xC1\x40\x40")
    Err(e) => fail("encode: \{e.to_display()}")
  }
}

///|
test "review16(J1): 超出 occurs 的下标不是合法键" {
  let layout = review16_j1_layout()
  let msg = review16_j1_msg(layout, "{\"R.A(4)\":\"D\"}")
  assert_true(msg.contains("unknown field key 'R.A(4)'"))
}

///|
test "review16(J1): 单行入口与批量入口同结论" {
  let layout = review16_j1_layout()
  let good = "{\"R.A(1)\":\"A\",\"R.A(2)\":\"B\",\"R.A(3)\":\"C\"}"
  let bad = "{\"R.A(4)\":\"D\"}"
  let batch = parse_jsonl_rows(layout, [good, bad])
  assert_true(batch[0] is Ok(_))
  match batch[1] {
    Ok(_) => fail("out-of-range element key must fail in batch entry too")
    Err(e) => assert_true(e.to_display().contains("unknown field key"))
  }
}
