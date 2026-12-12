// 第九轮评审（2026-12-12）：ODO 计数越界的报错偏移恒为 0。
//
// ## 缺陷形态
//
// `layout_with_odo_counts_from_*` 的收尾是
//
//   try Ok(compile_layout_with_counts(layout.source_specs, counts))
//   catch { e => Err(InvalidNumeric(0, e.to_display())) }
//
// —— 偏移写死 0。而这条 raised 错误的典型来源正是「数据里的计数项超出 copybook
// 声明的 `OCCURS min TO max`」，计数项**在自己的 offset 上**，通常不是第 0 字节：
//
//   01  R.
//       05  HDR  PIC X(20).
//       05  CNT  PIC 9(1).
//       05  ARR  PIC X(2) OCCURS 0 TO 3 TIMES DEPENDING ON CNT.
//       05  TAIL PIC X(1).
//
// 计数项在 offset 20。旧实现报 `invalid numeric at offset 0: OCCURS DEPENDING
// ON 'R.ARR' has runtime count 9, outside the declared range 0 TO 3` —— 指针
// 指到 HDR 的第 0 字节，用户按偏移去 `xxd` 会看到一片 A。
//
// 反证：把两处 `InvalidNumeric(count_offset, …)` 改回 0，下面两条立刻红。

///|
fn oce_layout(cb : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(cb))
}

///|
let oce_src : String = "01  R.\n    05  HDR  PIC X(20).\n    05  CNT  PIC 9(1).\n    05  ARR  PIC X(2) OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n    05  TAIL PIC X(1).\n"

///|
test "review9: 计数项的 offset 不是 0（前提自检）" {
  let layout = oce_layout(oce_src)
  inspect(layout.find("R.CNT").unwrap().offset, content="20")
}

///|
test "review9: 行值路径 —— 计数越界报在计数项的偏移上" {
  let layout = oce_layout(oce_src)
  // HDR(20) + CNT('2') + ARR 2 个元素(4) + TAIL(1) = 26 字节合法记录
  let rec = ebcdic_encode("AAAAAAAAAAAAAAAAAAAA2AABBZ")
  inspect(rec.length(), content="26")
  let row = decode_record(layout, rec).unwrap()
  // 数据说 9 个元素，copybook 只声明到 3
  row["R.CNT"] = Int(9L)
  match encode_record(layout, row) {
    Err(InvalidNumeric(offset, detail)) => {
      inspect(offset, content="20")
      assert_true(detail.contains("0 TO 3"))
    }
    Err(e) => fail("expected InvalidNumeric, got \{e.to_display()}")
    Ok(_) => fail("encode must reject a count outside the declared range")
  }
}

///|
test "review9: 字节路径 —— 计数越界报在计数项的偏移上" {
  let layout = oce_layout(oce_src)
  // 同样的数据，但对象字段值直接来自字节：CNT = '9'，后面只给到 TAIL
  let rec = ebcdic_encode("AAAAAAAAAAAAAAAAAAAA9ZZ")
  match decode_record(layout, rec) {
    Err(InvalidNumeric(offset, detail)) => {
      inspect(offset, content="20")
      assert_true(detail.contains("outside the declared range"))
    }
    Err(e) => fail("expected InvalidNumeric, got \{e.to_display()}")
    Ok(_) => fail("decode must reject a count outside the declared range")
  }
}
