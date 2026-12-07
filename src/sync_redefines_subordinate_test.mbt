// 2026-12-06 验收补盲：**REDEFINES 组的下属 SYNC 项仍按「记录起点」对齐**。
//
// ## 上一轮（17662d3）为什么没抓到
//
// `c06de28` 实现了 IBM COMP SYNC 对齐，`17662d3` 的 12 条家族判据全部通过，
// 但**没有任何一条覆盖「重定义组里的下属项」**：实现用继承下来的
// `is_redefining` 当判据，把整个重定义组的子项都跳过对齐。它的表现恰好是
// 「记录长度不变 + 往返逐字节一致」，所以 `layout` 的记录长度和 Wasm 的
// `verify` 往返都抓不到。
//
// ## 判据（只取规范原文，不拿本仓文档/既有断言）
//
// IBM Enterprise COBOL for z/OS 6.4.0「Slack bytes within records」
// https://www.ibm.com/docs/en/cobol-zos/6.4.0?topic=clause-slack-bytes-within-records
//   · 「The total number of bytes occupied by all elementary data items that
//      precede the binary item are added together, including any slack bytes
//      that are previously added. This sum is divided by m ...」
//   —— 算法按「前驱基本项字节数」判，**没有**把 REDEFINES 的下属项排除在外。
//   · m：二进制项 ≤4 位 -> 2；≥5 位 -> 4。
//
// IBM「SYNCHRONIZED clause」Table 1
// https://www.ibm.com/docs/en/cobol-zos/6.4.0?topic=entry-synchronized-clause
//   · REDEFINES：「the data item that is redefined must have the proper
//      boundary alignment for the data item that redefines it」——**视图自身**
//      （带 REDEFINES 子句的那一项）起点由目标决定，不补 slack。
//   · 只有「the first elementary item subordinate to an item that contains a
//      REDEFINES clause」被要求「must not require the addition of unused
//      character positions」；其后的基本项照常对齐。
//
// ## 本轮实测（修复前，三后端一致）
//
//   layout: R.V.B @1   ← 错误，应为 @2
//   decode: "R.V.B":256 ← 错误，应为 42（记录字节 00 01 00 2A）
//   记录长度 9 不变；verify 的字节级往返仍然通过 —— 两项检查都抓不到。

///|
fn srsub_layout(src : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(src))
}

///|
fn srsub_bytes(vals : Array[Int32]) -> Bytes {
  let out : Array[Byte] = []
  for v in vals {
    out.push(v.to_byte())
  }
  Bytes::from_array(out)
}

///|
test "SYNC M: REDEFINES 组的下属 SYNC 项按记录起点对齐（B@2，值 42）" {
  // 01 R.
  //   05 F PIC S9(1) COMP-3.          1 字节，@0
  //   05 V REDEFINES F.
  //      10 K PIC S9(1) COMP-3.       1 字节，@0（组起点不变）
  //      10 B PIC S9(4) COMP SYNC.    m=2；前驱 2 字节 -> 已对齐 @2
  //   05 T PIC S9(9) COMP.            4 字节，@1
  //   05 U PIC S9(9) COMP.            4 字节，@5；记录 9
  //
  // 记录字节 1C 01 00 2A 00 00 00 00 00：
  //   F/K = 0x1C = +1
  //   B@2 -> 0x002A = 42（若错放 @1 -> 0x0100 = 256）
  //   T@1 -> 0x01002A00 = 16787968
  let layout = srsub_layout(
    "01 R.\n  05 F PIC S9(1) COMP-3.\n  05 V REDEFINES F.\n    10 K PIC S9(1) COMP-3.\n    10 B PIC S9(4) COMP SYNC.\n  05 T PIC S9(9) COMP.\n  05 U PIC S9(9) COMP.\n",
  )
  assert_eq(layout.byte_length, 9)
  // 组起点不变
  assert_eq(layout.find("R.V").unwrap().offset, 0)
  assert_eq(layout.find("R.V.K").unwrap().offset, 0)
  // 后续 COMP SYNC 字段落在偏移 2
  let b = layout.find("R.V.B").unwrap()
  assert_eq(b.offset, 2)
  assert_eq(b.byte_length, 2)
  // 解码值 42（不是 256）
  let rec = srsub_bytes([0x1C, 0x01, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x00, 0x00])
  match decode_record(layout, rec) {
    Ok(m) =>
      match m.get("R.V.B") {
        Some(v) => assert_eq(v.to_display(), "42")
        None => fail("R.V.B must decode")
      }
    Err(e) => fail("decode must accept: " + e.to_display())
  }
}

///|
test "SYNC N: 组起点在奇偏移时，下属项仍按记录绝对偏移对齐（m=4 -> B@4）" {
  // 01 R.
  //   05 P PIC X(1).                  @0
  //   05 F PIC S9(9) COMP.            4 字节，@1
  //   05 V REDEFINES F.
  //      10 K PIC S9(1) COMP-3.       @1
  //      10 B PIC S9(9) COMP SYNC.    m=4；前驱 2 字节 -> slack 2 -> @4
  // 记录 = max(F 末端 5, 视图末端 8) = 8
  let layout = srsub_layout(
    "01 R.\n  05 P PIC X(1).\n  05 F PIC S9(9) COMP.\n  05 V REDEFINES F.\n    10 K PIC S9(1) COMP-3.\n    10 B PIC S9(9) COMP SYNC.\n",
  )
  assert_eq(layout.find("R.V").unwrap().offset, 1)
  assert_eq(layout.find("R.V.K").unwrap().offset, 1)
  assert_eq(layout.find("R.V.B").unwrap().offset, 4)
  assert_eq(layout.byte_length, 8)
}

///|
test "SYNC O: 视图自身（带 REDEFINES 的基本项）仍不参与对齐（反例守恒）" {
  // 05 A PIC X(3). 05 B REDEFINES A PIC S9(4) COMP SYNC. —— B 必须留在 @1，
  // 不能被推到 @2。这一条锁住「修复没有把视图自身也一起对齐」。
  let layout = srsub_layout(
    "01 R.\n  05 P PIC X(1).\n  05 A PIC X(3).\n  05 B REDEFINES A PIC S9(4) COMP SYNC.\n",
  )
  let b = layout.find("R.B").unwrap()
  assert_eq(b.offset, 1)
  assert_true(b.byte_length == 2)
}
