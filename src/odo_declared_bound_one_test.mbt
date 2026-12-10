// 2026-12-10 评审：**声明上界为 1 的 ODO 表**（`OCCURS 0 TO 1` / `1 TO 1`）
// 在运行期 count=0 时没有真正消失 —— 幻影元素、假越界、静默覆盖三种形态。
//
// ## 缺陷（修复前实测）
//
// `expand_slots`（layout.mbt）的判据是
// `occurs > 1 || (spec.occurs > 1 && spec.occurs_depending_on is Some(_))`。
// 声明上界 = 1 时两条都为假：叶/组都走「不展开」路径，于是运行期
// `occurs = 0` 既不被抑制、也不被移除。
//
// ### (A) 组形态：幻影元素读到别人的字节（静默错值）
//
// ```
// 01 R.
//    05 N    PIC 9(1).
//    05 T    OCCURS 0 TO 1 TIMES DEPENDING ON N.
//        10 A PIC X(2).
//    05 TAIL PIC X(2).
// ```
// 记录 `F0 C1 C2`（N=0，表 0 元素，TAIL='AB'，3 字节）：
//   - 修复前：`{"R.N":0,"R.T.A":"AB","R.TAIL":"AB"}` —— `R.T.A` 在记录里
//     根本不存在，它拿的就是 TAIL 的两个字节；`verify` 仍报 byte-identical
//     （自洽往返把错值洗干净了）。
//   - 上界改成 `0 TO 5` 时输出正确（`{"R.N":0,"R.TAIL":"AB"}`）——
//     同一个语义只在上界 1 上破功。
//
// ### (B) 叶形态：合法记录被判成假越界
//
// 同一形状但 A 是叶子（`05 A PIC X(2) OCCURS 0 TO 1 TIMES DEPENDING ON N`）：
// 修复前 `decode` 报 `field 'R.A' out of bounds: offset 1, length 0`，exit 1
// —— offset 1 + 长度 0 本来就在 3 字节记录内，这不是越界，是 `occurs=0` 的
// 条目被当成不可能布局。
//
// ## 判据
//
// IBM「OCCURS clause」：`integer-1` 是**最小**出现次数，可以是 0；运行期
// count=0 表示该表**不占存储**，后续字段紧接其上界为 0 的位置。键空间由
// **声明**决定（静态与运行期同一套下标），所以 count=0 时这些键应当缺席，
// 而不是换个名字指到别的字节上。

///|
fn odo1b_bytes(vals : Array[Int32]) -> Bytes {
  let out : Array[Byte] = []
  for v in vals {
    out.push(v.to_byte())
  }
  Bytes::from_array(out)
}

///|
fn odo1b_layout(src : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(src))
}

///|
/// 组形态：`05 T OCCURS 0 TO 1`，count=0 时 T 一个元素都不该出现。
test "ODO 0 TO 1（组）：count=0 不产出幻影元素，TAIL 不被当成表元素" {
  let layout = odo1b_layout(
    "01 R.\n  05 N PIC 9(1).\n  05 T OCCURS 0 TO 1 TIMES DEPENDING ON N.\n    10 A PIC X(2).\n  05 TAIL PIC X(2).\n",
  )
  // 静态报告按上界 1：N@0、T@1..2、TAIL@3、记录 5。
  assert_eq(layout.byte_length, 5)
  // 静态报告仍是「上界 1」的形状：组 T 存在且占 2 字节。
  assert_eq(layout.find("R.T").unwrap().byte_length, 2)
  // 运行期 count=0 的记录：F0 | C1 C2（N=0，TAIL='AB'，共 3 字节）
  let rec = odo1b_bytes([0xF0, 0xC1, 0xC2])
  let row = match decode_record(layout, rec) {
    Ok(m) => m
    Err(e) => fail("count=0 的 ODO 组必须是空表: " + e.to_display())
  }
  assert_eq(row.get("R.N").unwrap().to_display(), "0")
  assert_eq(row.get("R.TAIL").unwrap().to_display(), "AB")
  // 幻影元素：修复前这里是 "AB"（读的是 TAIL 的字节）。
  assert_true(row.get("R.T.A(1)") is None)
  assert_true(row.get("R.T.A") is None)
  // 往返仍然逐字节恒等
  assert_eq(encode_record(layout, row).unwrap(), rec)
}

///|
/// 叶形态：同一个形状换成叶子自带 `OCCURS 0 TO 1`，合法记录必须解得出来。
test "ODO 0 TO 1（叶）：count=0 不是越界，记录能正常解码" {
  let layout = odo1b_layout(
    "01 R.\n  05 N PIC 9(1).\n  05 A PIC X(2) OCCURS 0 TO 1 TIMES DEPENDING ON N.\n  05 TAIL PIC X(2).\n",
  )
  assert_eq(layout.byte_length, 5)
  let rec = odo1b_bytes([0xF0, 0xC1, 0xC2])
  let row = match decode_record(layout, rec) {
    Ok(m) => m
    Err(e) =>
      fail(
        "count=0 的 ODO 叶子必须是空表，不是越界: " +
        e.to_display(),
      )
  }
  assert_eq(row.get("R.N").unwrap().to_display(), "0")
  assert_eq(row.get("R.TAIL").unwrap().to_display(), "AB")
  assert_true(row.get("R.A(1)") is None)
  assert_eq(encode_record(layout, row).unwrap(), rec)
}

///|
/// count=1 时上界 1 的表仍要正常解出一份 —— 修复不能把「只有一份」变成「没有」。
test "ODO 0 TO 1：count=1 时解出一个元素并与静态键空间同名" {
  let layout = odo1b_layout(
    "01 R.\n  05 N PIC 9(1).\n  05 T OCCURS 0 TO 1 TIMES DEPENDING ON N.\n    10 A PIC X(2).\n  05 TAIL PIC X(2).\n",
  )
  // N=1、T(1)='AB'、TAIL='CD' → F1 C1 C2 C3 C4（5 字节）
  let rec = odo1b_bytes([0xF1, 0xC1, 0xC2, 0xC3, 0xC4])
  let row = match decode_record(layout, rec) {
    Ok(m) => m
    Err(e) =>
      fail("count=1 的 ODO 组必须解出一个元素: " + e.to_display())
  }
  assert_eq(row.get("R.T.A(1)").unwrap().to_display(), "AB")
  assert_eq(row.get("R.TAIL").unwrap().to_display(), "CD")
  assert_eq(encode_record(layout, row).unwrap(), rec)
}
