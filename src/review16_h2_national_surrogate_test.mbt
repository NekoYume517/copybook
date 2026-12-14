// 第十六轮评审（hfp 域）H2：
//
// **NATIONAL 代理对错误在 encode 侧落进 `InvalidNumeric`，decode 侧是
// `InvalidNational`。**
//
// ## 缺陷形态（修复前实测）
//
// `encode_record` 对 `PIC N` 字段里坏掉的 UTF-16 码元序列报：
//
//     invalid numeric at offset 0: unpaired UTF-16 high surrogate
//
// 而同一个字段走 decode 时报的是：
//
//     invalid national text at offset 0: unpaired UTF-16BE low surrogate
//
// `InvalidNational` 这个变体自己的文档（`decode.mbt` 里枚举注释）点名批评的
// 正是这种写法 ——「旧实现把这类错误塞进 `InvalidNumeric`，于是 CLI 把一个
// 根本没有数字的 `PIC N` 字段报成 invalid numeric，类别和文案都把排查方向
// 指错（去看数值半字节，而问题在代理对）」。decode 侧在 2026-12-12 已经
// 改成独立类别，encode 侧三处漏改，于是同一个 copybook 的同一类坏数据
// 「读」和「写」给出两个类别、两套文案。
//
// ## 修法
//
// 三处改 `InvalidNational`，detail 与 decode 侧同名（`invalid / unpaired
// UTF-16BE … surrogate`），于是 `to_display()` 两副对齐成
// `invalid national text at offset N: …`。

///|
fn h2_national_text(units : Array[Int32]) -> String {
  let sb = StringBuilder()
  for u in units {
    sb.write_char(u.unsafe_to_char())
  }
  sb.to_string()
}

///|
fn h2_encode_national(
  units : Array[Int32],
) -> Result[Bytes, DecodeError] raise ParseError {
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC N(2).\n"))
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Text(h2_national_text(units))
  encode_record(layout, row)
}

///|
test "review16 H2: NATIONAL encode reports unpaired high surrogate as InvalidNational" {
  // 高代理项收尾（后面没有低代理项）
  match h2_encode_national([0xD800]) {
    Err(InvalidNational(offset, msg)) => {
      assert_eq(offset, 0)
      assert_true(msg.contains("surrogate"))
      assert_true(msg.contains("UTF-16BE"))
    }
    Ok(_) => fail("a lone high surrogate must not encode")
    Err(e) => fail("expected InvalidNational, got " + e.to_display())
  }
  // 文案与 decode 侧同前缀：不允许再出现 "invalid numeric"
  match h2_encode_national([0xD800]) {
    Err(e) => {
      assert_true(e.to_display().contains("invalid national text at offset 0"))
      assert_false(e.to_display().contains("invalid numeric"))
    }
    Ok(_) => fail("a lone high surrogate must not encode")
  }
}

///|
test "review16 H2: NATIONAL encode reports a bad surrogate pair as InvalidNational" {
  // 高代理项后面跟的不是低代理项
  match h2_encode_national([0xD800, 0x41]) {
    Err(InvalidNational(offset, msg)) => {
      assert_eq(offset, 0)
      assert_true(msg.contains("surrogate"))
    }
    Ok(_) => fail("a truncated surrogate pair must not encode")
    Err(e) => fail("expected InvalidNational, got " + e.to_display())
  }
}

///|
test "review16 H2: NATIONAL encode reports a lone low surrogate as InvalidNational" {
  // 孤立低代理项
  match h2_encode_national([0x20, 0xDC00]) {
    Err(InvalidNational(offset, msg)) => {
      // 偏移按码元位置 × 2 给出：第二个码元 → 第 2 字节
      assert_eq(offset, 2)
      assert_true(msg.contains("surrogate"))
    }
    Ok(_) => fail("a lone low surrogate must not encode")
    Err(e) => fail("expected InvalidNational, got " + e.to_display())
  }
}
