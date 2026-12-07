// ODO-1（2026-12-06 审计）：**省略 OCCURS 最小值时的默认值是 1，不是上界**。
//
// ## 判据（IBM 原文，2026-12-06 于本次会话取回）
//
// Enterprise COBOL for z/OS 6.4.0「OCCURS clause」variable-length tables：
//   "integer-1  The minimum number of occurrences. The value of integer-1 must
//    be greater than or equal to zero, and it must also be less than the value
//    of integer-2. **If integer-1 is omitted, a value of 1 is assumed and the
//    keyword TO must also be omitted.**"
//   https://www.ibm.com/docs/en/cobol-zos/6.4.0?topic=clause-occurs
//
// ## 修复前的形态
//
// parser 把 `OCCURS 5 TIMES DEPENDING ON CNT` 记成 `5 TO 5`（`occurs_min = first`），
// 于是 layout 的区间检查在运行期 count=2 时直接拒绝：
//
//   decode: invalid numeric at offset 0: OCCURS DEPENDING ON 'ODO-REC.TBL' has
//   runtime count 2, outside the declared range 5 TO 5 (object 'ODO-COUNT', line 4)
//
// 一份**合法**的 IBM copybook 因此既解不出偏移、也解不出记录长度；而同一张表
// 改写成 `OCCURS 1 TO 5` 就一切正常 —— 缺陷只在「省略最小值」这一个默认值上，
// ODO 的算术本身是对的。既有 827+ 条测试里没有一条写过省略最小值的形态。

///|
fn odo1_layout(src : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(src))
}

///|
fn odo1_bytes(vals : Array[Int32]) -> Bytes {
  let out : Array[Byte] = []
  for v in vals {
    out.push(v.to_byte())
  }
  Bytes::from_array(out)
}

///|
test "ODO-1: OCCURS 5 TIMES DEPENDING ON 的范围是 1 TO 5（count=2 -> TAIL@10、记录 13）" {
  // 01 ODO-REC.
  //   05 ODO-COUNT PIC 9(2).                         @0  2 字节
  //   05 TBL OCCURS 5 TIMES DEPENDING ON ODO-COUNT.  上界 5（静态报告用）
  //      10 T-F1 PIC X(2).                          元素内 @2（相对组 0）
  //      10 T-F2 PIC 9(4) COMP SYNC.                m=2；前驱 4 -> @4，2 字节
  //   05 TAIL-F PIC X(3).                            count=2 时 @10
  // 运行期 count=2 -> 2 + 2*4 + 3 = 13 字节
  let layout = odo1_layout(
    "01 ODO-REC.\n  05 ODO-COUNT PIC 9(2).\n  05 TBL OCCURS 5 TIMES DEPENDING ON ODO-COUNT.\n    10 T-F1 PIC X(2).\n    10 T-F2 PIC 9(4) COMP SYNC.\n  05 TAIL-F PIC X(3).\n",
  )
  // 静态报告仍按上界 5：2 + 5*4 + 3 = 25
  assert_eq(layout.byte_length, 25)
  // 运行期 count=2 的记录：F0 F2 | C1 C2 00 2A | C3 C4 00 07 | E7 E8 E9
  let rec = odo1_bytes([
    0xF0, 0xF2, 0xC1, 0xC2, 0x00, 0x2A, 0xC3, 0xC4, 0x00, 0x07, 0xE7, 0xE8, 0xE9,
  ])
  let row = match decode_record(layout, rec) {
    Ok(m) => m
    Err(e) =>
      fail(
        "省略最小值的 ODO 必须按 1 TO <upper> 解（IBM: a value of 1 is assumed）: " +
        e.to_display(),
      )
  }
  assert_eq(row.get("ODO-REC.ODO-COUNT").unwrap().to_display(), "2")
  assert_eq(row.get("ODO-REC.TBL.T-F1(1)").unwrap().to_display(), "AB")
  assert_eq(row.get("ODO-REC.TBL.T-F2(1)").unwrap().to_display(), "42")
  assert_eq(row.get("ODO-REC.TBL.T-F1(2)").unwrap().to_display(), "CD")
  assert_eq(row.get("ODO-REC.TBL.T-F2(2)").unwrap().to_display(), "7")
  assert_eq(row.get("ODO-REC.TAIL-F").unwrap().to_display(), "XYZ")
  assert_true(row.get("ODO-REC.TBL.T-F1(3)") is None)
  // 编码同口径，逐字节还原
  assert_eq(encode_record(layout, row).unwrap(), rec)
}
