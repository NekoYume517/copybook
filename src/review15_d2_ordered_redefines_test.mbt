// 第十五轮评审（decode 域）D2：
//
// **`decode_record_ordered` 与 `decode_record` 对同一条 REDEFINES 记录给出
// 相反结论。**
//
// ## 缺陷形态（修复前实测）
//
//     01 R.
//         05 A PIC S9(4) COMP-3.
//         05 B REDEFINES A PIC X(3).
//         05 C PIC X(1).
//
// 记录 `01 23 4F C1`：
//   - `decode_record` → Ok，3 个键，视图 `R.B` 为 `Null`
//     （文档语义：主视图失败 → 报错；重定义视图失败 → Null）；
//   - `decode_record_ordered` → Err `invalid EBCDIC byte 0x01 at offset 0`。
//
// 项目自己的 `examples/redefines.cpy` 同样命中（`RAW-BYTE` 视图撞上 packed
// 字节里的 `0x12`）。
//
// ## 根因
//
// ordered 那条路复刻了 `decode_record_strict` 的「严格」字节校验
// （`Err(e) => return Err(e)`），而 `decode_record` 的文档语义是宽容的。
// 同一份数据、同一个库，两个入口互相矛盾 —— 且红线那条是 `decode_record`。
//
// ## 判据
//
// ordered 复用同一分支（`is_redefining` 的条目置 `Null`），让两个入口对同一
// 记录**逐值一致**。严格语义只留在名字上就写明了是严格的那个入口
// （`decode_record_strict`）。列数不变（`layout.fields` 的列序与列数），
// 表格不会因为某列是 Null 而错位。

///|
/// 十六进制串 → BytesView（测试内部用；`hex_to_bytes` 是本包私有实现）。
fn r15d2_hex(h : String) -> BytesView {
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
/// `examples/redefines.cpy` 的最小同构形态：主视图是 packed 金额，视图是
/// 同一段字节的 `X(n)` 文本 —— 文本视图必然撞上不可打印字节。
fn r15d2_cb() -> String {
  "01 R.\n" +
  "  05 A PIC S9(4) COMP-3.\n" +
  "  05 B REDEFINES A PIC X(3).\n" +
  "  05 C PIC X(1).\n"
}

///|
/// 断言有序数组的第 i 列是给定文本。
fn r15d2_cell_text(
  vals : Array[CellValue],
  i : Int32,
  want : String,
) -> Unit raise {
  if i >= vals.length() {
    fail("column \{i} missing (only \{vals.length()} column(s))")
  }
  match vals[i] {
    Text(s) => assert_eq(s, want)
    other =>
      fail("column \{i}: expected Text(\"\{want}\"), got \{other.to_display()}")
  }
}

///|
test "D2: REDEFINES 视图解不出时，ordered 与 decode_record 的结论必须一致" {
  let layout = compile_layout(parse_copybook(r15d2_cb()))
  // 3 列：A(packed, 主视图) / B(文本视图) / C(文本)
  assert_eq(layout.fields.length(), 3)
  let rec = r15d2_hex("01234FC1")
  // 宽容入口（文档语义：视图失败 → Null）
  let row = match decode_record(layout, rec) {
    Ok(m) => m
    Err(e) =>
      fail("decode_record must be tolerant here, got: " + e.to_display())
  }
  assert_true(row.get("R.B") is Some(Null))
  assert_true(row.get("R.C") is Some(Text("A")))
  // 有序入口：修复前这里是 `invalid EBCDIC byte 0x01 at offset 0`
  let vals = match decode_record_ordered(layout, rec) {
    Ok(a) => a
    Err(e) =>
      fail(
        "decode_record_ordered must agree with decode_record, got: " +
        e.to_display(),
      )
  }
  // 列数 = 字段数（表格列不会少一列）
  assert_eq(vals.length(), layout.fields.length())
  // 逐值一致：A 是数值 1234，B 是 Null，C 是 "A"
  match vals[0] {
    Decimal(d) => assert_eq(d.to_string(), "1234")
    other => fail("column 0 must be the packed 1234, got " + other.to_display())
  }
  assert_true(vals[1] is Null)
  r15d2_cell_text(vals, 2, "A")
  // 与 map 入口逐值同源：同一列在两条路径上的文本完全相同
  for i = 0; i < vals.length(); i = i + 1 {
    let f = layout.fields[i]
    let from_map = match row.get(f.path) {
      Some(v) => v
      None => fail("map entry missing for \{f.path}")
    }
    assert_eq(vals[i].to_display(), from_map.to_display())
  }
}

///|
test "D2: 重定义组的成员同样置 Null（组级 REDEFINES，ordered 不报错）" {
  let cb = "01 R.\n" +
    "  05 G1.\n" +
    "    10 X PIC X(2).\n" +
    "  05 G2 REDEFINES G1.\n" +
    "    10 Y PIC 9(2).\n" +
    "  05 C PIC X(1).\n"
  let layout = compile_layout(parse_copybook(cb))
  let rec = r15d2_hex("C1C2C3")
  let row = match decode_record(layout, rec) {
    Ok(m) => m
    Err(e) => fail("decode_record must be tolerant, got: " + e.to_display())
  }
  // 视图成员（zoned 解不出 "AB"）在宽容入口是 Null
  assert_true(row.get("R.G2.Y") is Some(Null))
  let vals = match decode_record_ordered(layout, rec) {
    Ok(a) => a
    Err(e) =>
      fail("ordered must agree with decode_record, got: " + e.to_display())
  }
  assert_eq(vals.length(), layout.fields.length())
  for i = 0; i < vals.length(); i = i + 1 {
    let f = layout.fields[i]
    let from_map = row.get(f.path).unwrap()
    assert_eq(vals[i].to_display(), from_map.to_display())
  }
  // 视图成员那一列必须是 Null，主视图列不受影响
  assert_true(vals[1] is Null)
}

///|
test "D2: 主视图解不出时两个入口都报错（宽容只对视图生效）" {
  // C 是主视图（非 REDEFINES），字节 0x00 不是合法 zoned 符号区
  let cb = "01 R.\n" +
    "  05 A PIC S9(4) COMP-3.\n" +
    "  05 B REDEFINES A PIC X(3).\n" +
    "  05 C PIC 9(1).\n"
  let layout = compile_layout(parse_copybook(cb))
  let rec = r15d2_hex("01234F00")
  let loose = match decode_record(layout, rec) {
    Ok(_) => fail("decode_record must reject a broken primary view")
    Err(e) => e.to_display()
  }
  let ordered = match decode_record_ordered(layout, rec) {
    Ok(_) => fail("decode_record_ordered must reject a broken primary view")
    Err(e) => e.to_display()
  }
  // 两条都是错误；宽容只针对重定义视图，主视图一律报错
  assert_true(loose.length() > 0)
  assert_true(ordered.length() > 0)
}

///|
test "D2: 严格语义仍在 decode_record_strict 名下（不随 ordered 放宽）" {
  let layout = compile_layout(parse_copybook(r15d2_cb()))
  let rec = r15d2_hex("01234FC1")
  match decode_record_strict(layout, rec) {
    Ok(_) =>
      fail("decode_record_strict must stay strict and reject the view failure")
    Err(e) => assert_true(e.to_display().contains("EBCDIC"))
  }
}

///|
test "D2 回归：没有 REDEFINES 的布局，ordered 与 map 仍然逐列一致" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(2).\n  05 B PIC 9(3).\n  05 C PIC S9(4) COMP-3.\n",
    ),
  )
  let rec = r15d2_hex("C1C2F1F2F301234F")
  let row = decode_record(layout, rec).unwrap()
  let vals = decode_record_ordered(layout, rec).unwrap()
  assert_eq(vals.length(), 3)
  for i = 0; i < vals.length(); i = i + 1 {
    let f = layout.fields[i]
    assert_eq(vals[i].to_display(), row.get(f.path).unwrap().to_display())
  }
}

///|
test "D2 回归：ordered 仍然拒绝越界手建布局（五条入口同一个域）" {
  // 手建布局：occurs=3 但 total_length=0 —— ordered 必须与其它入口一样报错，
  // 不能因为本轮放宽 REDEFINES 就把这道校验一起丢掉。
  let base = compile_layout(parse_copybook("01 R.\n  05 A PIC X(2).\n"))
  let f = base.fields[0]
  let layout : RecordLayout = {
    ..base,
    byte_length: 6,
    fields: [{ ..f, offset: 0, byte_length: 2, occurs: 3, total_length: 0, }],
  }
  match decode_record_ordered(layout, r15d2_hex("C1C2C3C4C5C6")) {
    Ok(_) => fail("ordered must reject a layout whose span invariant is broken")
    Err(_) => ()
  }
  match decode_record(layout, r15d2_hex("C1C2C3C4C5C6")) {
    Ok(_) => fail("decode_record accepted the same broken layout")
    Err(_) => ()
  }
}
