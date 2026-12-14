// review16 L1（layout 域）：ODO 重编译把 `float_mode` 丢成 `Hfp`。
//
// ## 缺陷形态
//
// `compile_layout_with_counts`（layout.mbt 收尾）写死 `float_mode: Hfp`，签名里
// 根本没有 mode。于是**含 ODO 的 copybook** 上 `--float-mode ieee` 完全失效：
// decode/encode 在解析出对象值之后按 ODO 实际次数重编译布局，这一趟把用户
// 声明的 IEEE 悄悄换回 HFP。
//
//     01 R.
//        05 N PIC 9(1).
//        05 T OCCURS 0 TO 3 TIMES DEPENDING ON N.
//           10 F1 COMP-1.
//
//     --float-mode ieee + {"R.N":1,"R.T.F1(1)":1.5}
//       → 写出 41 18 00 00（HFP），decode 读回 0.046875
//     同一字段去掉 ODO → 3F C0 00 00（IEEE），读回 1.5
//
// `verify` 两侧同错，报 byte-identical、exit 0 —— 静默错值。
//
// ## 修法
//
// 新增 `compile_layout_with_counts_mode(specs, counts, mode)`，旧的
// `compile_layout_with_counts(specs, counts)` 转发到它并传 `Hfp`（既有调用点
// 编译不受影响）。
//
// ## 这些测试为什么把 `source_specs` 清空
//
// 端到端（`encode_record` 直接吃这份重编译布局）还差一步：decode/encode 内部
// 的 ODO 重编译入口 `layout_with_odo_counts_from_values` 自己调旧的
// `compile_layout_with_counts`（decode.mbt:1727），**那三个调用点在
// decode/encode/output 域**，本域不改。这里把 `source_specs` 清空，让
// decode/encode 直接用「重编译产物」本身（不再二次重编译），从而精确锁住
// 本域的契约：**重编译产物必须带着调用方声明的 float_mode 与正确的 ODO 几何**。
// 调用点切换是主评审的收口项（见报告）。

///|
fn l1_src() -> String {
  "01 R.\n  05 N PIC 9(1).\n  05 T OCCURS 0 TO 3 TIMES DEPENDING ON N.\n    10 F1 COMP-1.\n"
}

///|
fn l1_counts() -> Map[String, Int32] {
  Map([("r.t", 1)])
}

///|
fn l1_layout(mode : FloatMode) -> RecordLayout raise ParseError {
  let recompiled = compile_layout_with_counts_mode(
    parse_copybook(l1_src()),
    l1_counts(),
    mode,
  )
  { ..recompiled, source_specs: [], }
}

///|
test "review16 L1: ODO recompile keeps the requested float mode" {
  // 核心回归：重编译产物上的 float_mode 必须是调用方要的那一档。
  let specs = parse_copybook(l1_src())
  let ieee = compile_layout_with_counts_mode(specs, l1_counts(), Ieee754)
  assert_true(ieee.float_mode == Ieee754)
  let hfp = compile_layout_with_counts_mode(specs, l1_counts(), Hfp)
  assert_true(hfp.float_mode == Hfp)
  // 几何仍然是 ODO 的实际次数（count=1 → 4 字节的 COMP-1，记录 5 字节）
  assert_eq(ieee.byte_length, 5)
  assert_eq(hfp.byte_length, 5)
}

///|
test "review16 L1: ODO recompile honours Ieee754 (COMP-1 bytes are IEEE)" {
  let layout = l1_layout(Ieee754)
  let row : Map[String, CellValue] = Map([
    ("R.N", Int(1L)),
    ("R.T.F1(1)", Float(1.5)),
  ])
  let bytes = encode_record(layout, row).unwrap()
  // F1（计数 '1'） + 3F C0 00 00（IEEE 754 单精度 1.5）
  assert_eq(bytes, bs([0xF1, 0x3F, 0xC0, 0x00, 0x00]))
  match decode_record(layout, bytes) {
    Ok(out) =>
      match out.get("R.T.F1(1)") {
        Some(Float(f)) => assert_true(f == 1.5)
        Some(other) => fail("expected Float, got \{other.to_display()}")
        None => fail("missing R.T.F1(1)")
      }
    Err(e) => fail("IEEE ODO recompile must decode: \{e.to_display()}")
  }
}

///|
test "review16 L1: ODO recompile honours Hfp (same layout, other mode)" {
  let layout = l1_layout(Hfp)
  let row : Map[String, CellValue] = Map([
    ("R.N", Int(1L)),
    ("R.T.F1(1)", Float(1.5)),
  ])
  let bytes = encode_record(layout, row).unwrap()
  // F1 + 41 18 00 00（IBM 短浮点 1.5）
  assert_eq(bytes, bs([0xF1, 0x41, 0x18, 0x00, 0x00]))
  match decode_record(layout, bytes) {
    Ok(out) =>
      match out.get("R.T.F1(1)") {
        Some(Float(f)) => assert_true(f == 1.5)
        Some(other) => fail("expected Float, got \{other.to_display()}")
        None => fail("missing R.T.F1(1)")
      }
    Err(e) => fail("HFP ODO recompile must decode: \{e.to_display()}")
  }
}

///|
test "review16 L1: the counts-only entry point still means Hfp" {
  // 兼容契约：旧签名必须继续可用，语义就是 Hfp（IBM 主机默认）。
  let layout = {
    ..compile_layout_with_counts(parse_copybook(l1_src()), l1_counts()),
    source_specs: [],
  }
  assert_true(layout.float_mode == Hfp)
  assert_eq(
    encode_record(layout, Map([("R.N", Int(1L)), ("R.T.F1(1)", Float(1.5))])).unwrap(),
    bs([0xF1, 0x41, 0x18, 0x00, 0x00]),
  )
}

///|
test "review16 L1: ODO recompile keeps IEEE across a decode/encode roundtrip" {
  // 原缺陷最刺眼的一步：decode 出来的 0.046875 是 HFP 解释 IEEE 字节的产物。
  // 整条链路（decode → 值 → encode）在 IEEE 下必须回到原字节。
  let layout = l1_layout(Ieee754)
  let original = bs([0xF1, 0x3F, 0xC0, 0x00, 0x00])
  let row = decode_record(layout, original).unwrap()
  assert_eq(encode_record(layout, row).unwrap(), original)
}
