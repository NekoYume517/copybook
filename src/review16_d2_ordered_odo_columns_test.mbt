// D2（contradiction）：`decode_record_ordered` 的列数与文档承诺不符。
//
// `src/decode.mbt` 该函数的注释与 API.md 都写「列数恒等于 `layout.fields`、
// 顺序同 `layout.fields`」，实现在 ODO 上按 `actual_layout.fields` 遍历。
// 静态 5 列（CNT / T.X(1..3) / TAIL）、运行期 3 列（CNT / T.X(1) / TAIL）时：
//
//     CNT=1，记录 [F1][A][T]
//     decode_record_ordered → [1][A][T]                ← 3 列，TAIL 落在下标 2
//     按下标 zip 静态 layout.fields → R.T.X(2) 拿到 "T"，R.TAIL 什么都没有
//
// 「中间元素缺失」因此让整条记录**前移**：靠下标对齐的消费者（表格、导出器）
// 把 TAIL 的值读成别的字段，末字段凭空丢失，且没有任何错误通道。
//
// 修法：按**静态** `layout.fields` 的位置回填，运行期不存在的元素置 `Null`
// （与 REDEFINES 视图「解不出 → Null」同一口径），列数恒等于静态列数。

///|
fn r16d2_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n    10 X PIC X(1).\n  05 TAIL PIC X(1).\n",
    ),
  )
}

///|
/// 静态布局里某列的列号（按 `layout.fields` 顺序）。
fn r16d2_col(layout : RecordLayout, path : String) -> Int32 {
  let mut i = 0
  for f in layout.fields {
    if f.path == path {
      return i
    }
    i = i + 1
  }
  abort("no such column: " + path)
}

///|
/// 列数不变量：`ordered.length() == layout.fields.length()`，顺序同静态布局。
fn r16d2_check(layout : RecordLayout, rec : Bytes) -> Array[CellValue] {
  let ordered = match decode_record_ordered(layout, rec) {
    Ok(v) => v
    Err(e) => abort("decode_record_ordered failed: " + e.to_display())
  }
  if ordered.length() != layout.fields.length() {
    abort(
      "ordered column count " +
      ordered.length().to_string() +
      " != static field count " +
      layout.fields.length().to_string(),
    )
  }
  ordered
}

///|
test "review16 D2: CNT=0 keeps the static column count and TAIL's value" {
  let layout = r16d2_layout()
  // CNT=0：记录只有 CNT + TAIL 两个字节
  let ordered = r16d2_check(layout, bs([0xF0, 0xE3]))
  assert_eq(ordered[r16d2_col(layout, "R.CNT")].to_display(), "0")
  // 运行期不存在的元素显式 Null，而不是把后面的值前移过来
  assert_true(ordered[r16d2_col(layout, "R.T.X(1)")] is Null)
  assert_true(ordered[r16d2_col(layout, "R.T.X(2)")] is Null)
  assert_true(ordered[r16d2_col(layout, "R.T.X(3)")] is Null)
  assert_eq(ordered[r16d2_col(layout, "R.TAIL")].to_display(), "T")
}

///|
test "review16 D2: CNT=1 zips TAIL correctly (the mid-element gap)" {
  let layout = r16d2_layout()
  let ordered = r16d2_check(layout, bs([0xF1, 0xC1, 0xE3]))
  assert_eq(ordered[r16d2_col(layout, "R.CNT")].to_display(), "1")
  assert_eq(ordered[r16d2_col(layout, "R.T.X(1)")].to_display(), "A")
  assert_true(ordered[r16d2_col(layout, "R.T.X(2)")] is Null)
  assert_true(ordered[r16d2_col(layout, "R.T.X(3)")] is Null)
  // 旧实现：T.X(2) 拿到 "T"，TAIL 丢失
  assert_eq(ordered[r16d2_col(layout, "R.TAIL")].to_display(), "T")
}

///|
test "review16 D2: the declared upper bound keeps every column" {
  let layout = r16d2_layout()
  let ordered = r16d2_check(layout, bs([0xF3, 0xC1, 0xC2, 0xC3, 0xF4]))
  assert_eq(ordered[r16d2_col(layout, "R.CNT")].to_display(), "3")
  assert_eq(ordered[r16d2_col(layout, "R.T.X(1)")].to_display(), "A")
  assert_eq(ordered[r16d2_col(layout, "R.T.X(2)")].to_display(), "B")
  assert_eq(ordered[r16d2_col(layout, "R.T.X(3)")].to_display(), "C")
  assert_eq(ordered[r16d2_col(layout, "R.TAIL")].to_display(), "4")
}

///|
test "review16 D2: ordered columns agree with the static column map" {
  // 同一份数据：表格按静态布局取列，`decode_record_ordered` 必须给同一口径，
  // 否则「按下标 zip」的消费者读到的就是另一条记录。
  let layout = r16d2_layout()
  let ordered = r16d2_check(layout, bs([0xF1, 0xC1, 0xE3]))
  let row : Map[String, CellValue] = Map([])
  let mut i = 0
  for f in layout.fields {
    row[f.path] = ordered[i]
    i = i + 1
  }
  let table = render_table(layout, [row])
  let lines = table.split("\n").collect()
  let last = lines[lines.length() - 2]
  if !last.contains("T") {
    abort("TAIL column must show T, got: " + last.to_owned())
  }
  if !last.contains("A") {
    abort("T.X(1) must show A, got: " + last.to_owned())
  }
}
