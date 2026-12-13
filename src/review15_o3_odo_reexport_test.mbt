// review15 O3：ODO 布局重编译失败时，`render_jsonl` 不能拿**静态上界布局**
// 去渲染——那会写出记录里根本不存在的下标键（值为 null），再把这一行喂回
// `encode` 就报 `OCCURS DEPENDING ON object '…' is missing from the row`。
//
//     01 R.
//        05 N   PIC 9(1).
//        05 ARR OCCURS 0 TO 3 TIMES DEPENDING ON N.
//           15 V PIC X(1).
//        05 TAIL PIC X(2).
//
// 数据 `F1 C1 E7 E8`：N=1，实际布局只有 1 个 ARR 元素（TAIL 在 2..4，静态上界是 4..6）。
//
// 夹具用「计数器在 01 层、表在 01 层」的合法形态：把计数器放进组级 OCCURS、
// 或把 ODO 表放进组级 OCCURS，都会命中 0.1.18 新增的「DEPENDING ON 对象不得
// 变址」判据（IBM《OCCURS DEPENDING ON clause》），那是解析期拒绝，无法用来
// 构造运行期几何。

///|
fn r15o3_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n  05 N PIC 9(1).\n  05 ARR OCCURS 0 TO 3 TIMES DEPENDING ON N.\n    15 V PIC X(1).\n  05 TAIL PIC X(2).\n",
    ),
  )
}

///|
fn r15o3_record() -> Bytes {
  bs([0xF1, 0xC1, 0xE7, 0xE8])
}

///|
fn r15o3_row() -> Map[String, CellValue] raise ParseError {
  decode_records(r15o3_layout(), r15o3_record(), 4).unwrap()[0]
}

///|
test "review15 O3: no element index that is not in the record" {
  let layout = r15o3_layout()
  let out = render_jsonl(layout, [r15o3_row()])
  // 记录里只有 1 个 ARR 元素（叶子键带下标：R.ARR.V(i)）：下标 2/3 的键不存在
  assert_false(out.contains("(2)"))
  assert_false(out.contains("(3)"))
  assert_false(out.contains("null"))
  assert_true(out.contains("\"R.ARR.V(1)\":\"A\""))
}

///|
test "review15 O3: decode -> render -> parse -> encode is the identity" {
  let layout = r15o3_layout()
  let rec = r15o3_record()
  let first = render_jsonl(layout, [r15o3_row()])
  let row = parse_jsonl_row(layout, first.trim_end().to_string()).unwrap()
  // 再导出逐字节相同
  assert_eq(render_jsonl(layout, [row]), first)
  match encode_record(layout, row) {
    Ok(b) => assert_eq(b, rec)
    Err(e) => fail("the re-exported ODO row must encode: \{e.to_display()}")
  }
}

///|
test "review15 O3: an unreadable ODO count does not fabricate null keys" {
  let layout = r15o3_layout()
  // 手写行缺了 ODO 对象：重编译必然失败，此时只许写出这一行真有的键
  let row = parse_jsonl_row(layout, "{\"R.TAIL\":\"XY\"}").unwrap()
  let out = render_jsonl(layout, [row])
  assert_false(out.contains("null"))
  assert_true(out.contains("\"R.TAIL\":\"XY\""))
  assert_true(out.split("\n").collect().length() == 2)
}
