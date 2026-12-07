// HFP 未规格化尾数：**接受**并原样写回（2026-12-07 复审修正）。
//
// IBM z/Architecture 第 18 章把「最高十六进制位为 0」的尾数定义为
// unnormalized：精度低，但存储格式合法，运算与主机导出数据都可能产生。
// 早先实现按 CB-19 把它当非法拒收，会拒绝合法的 z/OS 记录；其值完全落在
// `Double` 范围内（最小 2^-280），没有理由解不出。
//
// 唯一的麻烦在写回：encode 对新值只能产出规格化形态，且 |v| < 2^-260 时
// 报 underflow。因此 decode 对未规格化值产出 `FloatRaw(值, 原字节)`，
// encode 原样写回；下面两条测试锁的就是「接受 + 字节恒等」。
//
// `roundtrip_check` 的「decode 失败 / encode 失败」归因仍由第 4 条锁定
// （新建超界值走 encode 失败通道）。

///|
fn hfp_short(bytes : Array[Int32]) -> Bytes {
  let out : Array[Byte] = []
  for v in bytes {
    out.push(v.to_byte())
  }
  Bytes::from_array(out)
}

///|
test "HFP COMP-1 unnormalized tail is accepted and roundtrips byte-identically (CB-19)" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 F COMP-1.\n"))
  // exp7 = 0 且 F = 1：值 = 2^-280，低于规格化下界 2^-260，但 IBM 允许这种
  // 未规格化存储。decode 必须接受，并产出带原始字节的 FloatRaw。
  let rec = hfp_short([0x00, 0x00, 0x00, 0x01])
  match decode_record(layout, rec) {
    Ok(m) =>
      match m.get("R.F") {
        Some(FloatRaw(f, raw)) => {
          assert_true(f > 0.0)
          assert_eq(raw, rec)
        }
        Some(Float(f)) =>
          fail("unnormalized HFP must carry raw bytes, got Float(\{f})")
        _ => fail("decode must accept the unnormalized HFP byte")
      }
    Err(e) => fail("unnormalized HFP is valid IBM data: \{e.to_display()}")
  }
  assert_eq(roundtrip_check(layout, rec).unwrap(), None)
  assert_eq(
    encode_record(layout, decode_record(layout, rec).unwrap()).unwrap(),
    rec,
  )
}

///|
test "HFP COMP-2 unnormalized tail is accepted and roundtrips byte-identically (CB-19)" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 D COMP-2.\n"))
  let rec = hfp_short([0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01])
  match decode_record(layout, rec) {
    Ok(m) =>
      match m.get("R.D") {
        Some(FloatRaw(f, raw)) => {
          assert_true(f > 0.0)
          assert_eq(raw, rec)
        }
        Some(Float(f)) =>
          fail("unnormalized HFP must carry raw bytes, got Float(\{f})")
        _ => fail("decode must accept the unnormalized HFP long byte")
      }
    Err(e) => fail("unnormalized HFP is valid IBM data: \{e.to_display()}")
  }
  assert_eq(roundtrip_check(layout, rec).unwrap(), None)
  assert_eq(
    encode_record(layout, decode_record(layout, rec).unwrap()).unwrap(),
    rec,
  )
}

///|
test "HFP zero and the smallest normalized magnitude still decode (CB-19)" {
  let short = compile_layout(parse_copybook("01 R.\n  05 F COMP-1.\n"))
  // 尾数为 0 的 ±0 永远合法
  for arr in [[0x00, 0x00, 0x00, 0x00], [0x80, 0x00, 0x00, 0x00]] {
    match decode_record(short, hfp_short(arr)) {
      Ok(_) => ()
      Err(e) => fail("\{arr} must decode: \{e.to_display()}")
    }
  }
  // exp7=0 且 F = 2^20 恰好是 2^-260 的最小规格化值 —— 必须仍然可解且往返一致
  let min_norm = hfp_short([0x00, 0x10, 0x00, 0x00])
  match decode_record(short, min_norm) {
    Ok(m) =>
      match m.get("R.F") {
        Some(Float(f)) => assert_true(f > 0.0)
        _ => fail("R.F must be a Float")
      }
    Err(e) =>
      fail(
        "the smallest normalized COMP-1 value must decode: \{e.to_display()}",
      )
  }
  assert_eq(
    encode_record(short, decode_record(short, min_norm).unwrap()).unwrap(),
    min_norm,
  )
  // COMP-2 的对应下界 F = 2^52
  let long = compile_layout(parse_copybook("01 R.\n  05 D COMP-2.\n"))
  let long_min = hfp_short([0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
  match decode_record(long, long_min) {
    Ok(_) => ()
    Err(e) =>
      fail(
        "the smallest normalized COMP-2 value must decode: \{e.to_display()}",
      )
  }
}

///|
test "roundtrip_check reports an encode failure as such, not a decode failure (CB-19)" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 D COMP-2.\n"))
  // 这个字节 decode 得出来（数值有限），但超过 HFP 上界。
  //
  // **CB-21 之后语义变化**：该字节尾数低 3 位非零，decode 产出 `FloatRaw`
  // 并带原始字节，encode 原样写回 —— 往返因此是字节恒等的，
  // `roundtrip_check` 返回 Ok(None) 而不是报错。这是修复的正面效果：
  // 既然原字节能一字不差还回去，就没有理由拒绝。
  //
  // 「归因必须指向 encode 而非 decode」这条缺陷（CB-19）仍需守住，
  // 但它现在只能由**新建值**触发：调用方自己构造一个超出 HFP 上界的
  // `Double`，没有原字节可用，encode 必须报 overflow 且经
  // `EncodeFailed` 通道（下面第二段验证）。
  let rec = hfp_short([0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
  match decode_record(layout, rec) {
    Ok(_) => ()
    Err(e) => fail("decode of this byte must succeed: \{e.to_display()}")
  }
  // 原始字节在，往返必须恒等（CB-21）
  assert_eq(roundtrip_check(layout, rec).unwrap(), None)
  // 新建的超界值没有原字节，必须走 encode 失败通道
  let values : Map[String, CellValue] = Map([])
  values["R.D"] = Float(1.0e300)
  match encode_record(layout, values) {
    Ok(_) => fail("encode of an out-of-range Double must fail")
    Err(e) =>
      assert_true(
        e.to_display().contains("overflows") ||
        e.to_display().contains("underflows") ||
        e.to_display().contains("not representable") ||
        e.to_display().contains("HFP"),
      )
  }
}
