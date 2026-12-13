// 第十四轮评审 C2（codec 面）：符号半字节 **0xB** 在两处走了与 0xD 不同的路径。
//
// ## 缺陷形态（修复前，主仓复验）
//
//    01  R.
//        05  B  PIC 9(3).
//
//    {"R.B":0,"__nibbles":{"R.B":{"sign":13}}}  → 拒绝（正确）
//    {"R.B":0,"__nibbles":{"R.B":{"sign":11}}}  → exit 0，写 F0 F0 F0
//
// 第二条的声明被静默丢弃：无符号守卫只认 13，`sn_negative` 也只认 13，
// 于是 0xB 既不触发拒收、也不参与符号判定，最后落进 `encode_zoned` 的
// 默认分支写 0xF 区。
//
// 同一根因的第三处（本行没给值时物化旁路）：
//
//    05  N  PIC S9(3).
//    {"R.T":"AB","__nibbles":{"R.N":{"sign":11}}}  → exit 0，写 F0 F0 C0（B 掉成 C）
//    {"R.T":"AB","__nibbles":{"R.N":{"sign":13}}}  → exit 0，写 F0 F0 D0
//
// ## 根因
//
// 「是不是负号半字节」在 IBM「Sign representation of zoned and packed-decimal
// data」里有**两个**值：B 与 D。本构建的 decode 自己也把 B 算负号并写进
// `sign`（`decode.mbt` 的 `0xB | 0xD => embedded_negative = true`），
// 只有 jsonl 的三处判据写成了 `== 0xD`。
//
// ## 修法
//
// 把判据收成一个函数，三处同源使用：无符号守卫、`sn_negative`、物化写回。
// 同时把无符号字段的拒收文案改对：decode 对无符号 `PIC 9(3)` 喂 `F1 F2 A3`
// 就产出 `sign:10`，所以合法集合是 10/12/14/15，**不是**文案里的
// 「12 (C) and 15 (F)」。

///|
/// 四种数值字段：无符号 / 有符号 × zoned / COMP-3。
///
///   R.UZ 0..3   PIC 9(3)
///   R.UP 3..5   PIC 9(3) COMP-3
///   R.SZ 5..8   PIC S9(3)
///   R.SP 8..10  PIC S9(3) COMP-3
fn r14c2_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n  05 UZ PIC 9(3).\n  05 UP PIC 9(3) COMP-3.\n  05 SZ PIC S9(3).\n  05 SP PIC S9(3) COMP-3.\n",
    ),
  )
}

///|
fn r14c2_encode(line : String) -> Result[Bytes, String] raise ParseError {
  let layout = r14c2_layout()
  match parse_jsonl_row(layout, line) {
    Err(e) => Err(e.to_display())
    Ok(row) =>
      match encode_record(layout, row) {
        Err(e) => Err(e.to_display())
        Ok(b) => Ok(b)
      }
  }
}

///|
fn r14c2_bytes(b : Bytes, start : Int32, n : Int32) -> Array[Int32] {
  let out : Array[Int32] = []
  for i = 0; i < n; i = i + 1 {
    out.push(b[start + i].to_int())
  }
  out
}

///|
test "review14 C2: 无符号 zoned 字段上 B 与 D 都必须拒收（有值时也一样）" {
  // 修复前 sign=11 落在 `Pic 9(3)` 上 exit 0、写 F0 F0 F0。
  for sign in [11, 13] {
    for body in ["\"0\"", "\"123\"", "0"] {
      let line = "{\"R.UZ\":" +
        body +
        ",\"__nibbles\":{\"R.UZ\":{\"sign\":" +
        sign.to_string() +
        "}}}"
      match r14c2_encode(line) {
        Ok(b) =>
          fail(
            "sign \{sign} on an unsigned zoned field must be rejected, wrote \{r14c2_bytes(b, 0, 3)}",
          )
        Err(e) => assert_true(e.contains("unsigned"))
      }
    }
  }
}

///|
test "review14 C2: 无符号 COMP-3 字段上 B 与 D 都必须拒收" {
  for sign in [11, 13] {
    let line = "{\"R.UP\":\"123\",\"__nibbles\":{\"R.UP\":{\"sign\":" +
      sign.to_string() +
      "}}}"
    match r14c2_encode(line) {
      Ok(_) => fail("sign \{sign} on an unsigned COMP-3 field must be rejected")
      Err(e) => assert_true(e.contains("unsigned"))
    }
  }
}

///|
test "review14 C2: 无符号拒收文案必须列出真实合法集合（10/12/14/15）" {
  // decode 对无符号 `PIC 9(3)` 喂 `F1 F2 A3` 就产出 `sign:10`，
  // 所以「12 (C) and 15 (F)」这句话本身是错的：它把 A 与 E 说成非法。
  match
    r14c2_encode("{\"R.UZ\":\"0\",\"__nibbles\":{\"R.UZ\":{\"sign\":11}}}") {
    Err(e) => {
      assert_true(e.contains("10 (A)"))
      assert_true(e.contains("14 (E)"))
      assert_true(!e.contains("12 (C) and 15 (F)"))
    }
    Ok(_) => fail("sign 11 on an unsigned zoned field must be rejected")
  }
}

///|
test "review14 C2: 有符号 zoned 字段没给值时 B 与 D 都原样写回" {
  // 修复前：sign=11 写 F0 F0 C0（B 掉成正号 C），只有 13 才对。
  // 「本行没给这个字段的值」的形状（与主仓复验的
  // `{"R.T":"AB","__nibbles":{"R.N":{"sign":11}}}` 同一分支：别的字段正常给值、
  // 目标字段缺键）。
  for (sign, want) in [(11, 0xB0), (13, 0xD0)] {
    let other = "{\"R.UZ\":null,\"__nibbles\":{\"R.SZ\":{\"sign\":" +
      sign.to_string() +
      "}}}"
    match r14c2_encode(other) {
      Err(e) => fail("sign \{sign} on a signed field must encode: \{e}")
      Ok(b) => {
        let got = r14c2_bytes(b, 5, 3)
        assert_eq(got, [0xF0, 0xF0, want])
      }
    }
  }
}

///|
test "review14 C2: 有符号 COMP-3 字段没给值时 B 与 D 都原样写回" {
  for (sign, want) in [(11, 0x0B), (13, 0x0D)] {
    let line = "{\"__nibbles\":{\"R.SP\":{\"sign\":" + sign.to_string() + "}}}"
    match r14c2_encode(line) {
      Err(e) => fail("sign \{sign} on a signed COMP-3 field must encode: \{e}")
      Ok(b) => {
        let got = r14c2_bytes(b, 8, 2)
        assert_eq(got, [0x00, want])
      }
    }
  }
}

///|
test "review14 C2: 六格矩阵——B 与 D 在四个字段上同结论" {
  // {11,13} × {PIC 9, PIC S9} × {zoned, COMP-3}
  //   无符号两格：两种拼写都必须拒收（decode 永远不产出它们）
  //   有符号两格：两种拼写都必须保真写回（decode 产出它们）
  for sign in [11, 13] {
    let s = sign.to_string()
    let cells : Array[(String, Bool)] = [
      ("R.UZ", false),
      ("R.UP", false),
      ("R.SZ", true),
      ("R.SP", true),
    ]
    for (path, signed) in cells {
      let line = "{\"__nibbles\":{\"" + path + "\":{\"sign\":" + s + "}}}"
      match r14c2_encode(line) {
        Ok(_) =>
          if !signed {
            fail("sign \{sign} on unsigned \{path} must be rejected")
          }
        Err(e) =>
          if signed {
            fail("sign \{sign} on signed \{path} must encode: \{e}")
          }
      }
    }
  }
}

///|
test "review14 C2: 无符号字段的合法正号 10/12/14/15 仍然照写（不误伤）" {
  // decode 对无符号 `PIC 9(3)` 喂 `F1 F2 A3` 就产出 `sign:10`，
  // 所以 A 必须继续可用；C/E/F 同属 IBM 的正号表。
  for (sign, want) in [(10, 0xA0), (12, 0xC0), (14, 0xE0), (15, 0xF0)] {
    let line = "{\"R.UZ\":\"0\",\"__nibbles\":{\"R.UZ\":{\"sign\":" +
      sign.to_string() +
      "}}}"
    match r14c2_encode(line) {
      Err(e) => fail("legal unsigned positive sign \{sign} must encode: \{e}")
      Ok(b) => assert_eq(r14c2_bytes(b, 0, 3), [0xF0, 0xF0, want])
    }
  }
}

///|
test "review14 C2: 有符号字段解码出的 B 能逐字节往返" {
  // 端到端：`F1 F2 B3`（IBM 合法的负号 B）decode → JSONL → encode 必须
  // 还是 `F1 F2 B3`。这是 decode 侧已经把 B 算负号的那条事实在编码侧的镜像。
  let layout = compile_layout(parse_copybook("01 R.\n  05 SZ PIC S9(3).\n"))
  let record : Bytes = b"\xF1\xF2\xB3"
  let decoded = decode_record(layout, record).unwrap()
  let rendered = render_jsonl(layout, [decoded]).trim_end().to_owned()
  assert_true(rendered.contains("-123"))
  assert_true(rendered.contains("\"sign\":11"))
  let row = parse_jsonl_row(layout, rendered).unwrap()
  let out = encode_record(layout, row).unwrap()
  assert_eq(r14c2_bytes(out, 0, 3), [0xF1, 0xF2, 0xB3])
  // 同一个值换成 D 写法的记录也要各自往返（B ≠ D 是字节事实）。
  let record_d : Bytes = b"\xF1\xF2\xD3"
  let rendered_d = render_jsonl(layout, [
      decode_record(layout, record_d).unwrap(),
    ])
    .trim_end()
    .to_owned()
  assert_true(rendered_d.contains("\"sign\":13"))
  let out_d = encode_record(
    layout,
    parse_jsonl_row(layout, rendered_d).unwrap(),
  ).unwrap()
  assert_eq(r14c2_bytes(out_d, 0, 3), [0xF1, 0xF2, 0xD3])
}
