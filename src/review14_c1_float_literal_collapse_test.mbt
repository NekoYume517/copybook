// 第十四轮评审 C1（codec 面，silent-wrong 最高优先级）：
// **非零浮点字面量塌成 +0 时静默通过**。
//
// ## 缺陷形态（修复前，主仓复验）
//
//    01  R.
//        05  F1  COMP-1.
//
//    {"R.F1":1e-309}  → exit 1  value is smaller than the smallest IBM HFP magnitude (2^-260)
//    {"R.F1":1e-400}  → exit 0  写 00 00 00 00（+0），stderr 空
//    {"R.F1":1e-324}  → exit 0  同上
//    {"R.F1":1e-325}  → exit 0  同上
//    {"R.F1":0.000…1}（330 位小数）→ exit 0  同上
//
// 同一字段、同一类输入（非零但小于可表示下限）两个结论：报错的那条是
// `1e-309`（Double 里是非规格化数，`decompose_double` 的 `biased == 0`
// 分支直接拒），静默的那几条**先塌成了 double 0.0**，于是 `v == 0.0` 的
// 「用户就要 0」短路分支接住，写出 4 个 0x00。
//
// 根因不是 HFP 侧：`parse_double("1e-400")` 本来就是 0.0，字面量给出的
// 「非零」这个事实在进入 `encode_float_bytes` 之前就丢了。
// Decimal 分支的 `dd.scale > 308 → 0.0` / `dd.scale < -308 → +Inf` 同族。
//
// ## 判据
//
// 「字面量本身非零」与「解析结果为零」是两件事。非零字面量落到 0 或落到
// ±Inf 都是**塌陷**，必须报错（HFP 沿用 invalid numeric 通道；IEEE 也一样，
// 但 IEEE 的 denormal 与 ±0 合法，只有塌陷才报）。
// COMP-2 与 `--float-mode ieee` 同一修法。

///|
/// `05 F <usage>.` 的一字段布局，可指定浮点解释。
fn r14c1_layout(
  usage : String,
  mode : FloatMode,
) -> RecordLayout raise ParseError {
  compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 F1 \{usage}.\n"),
    mode,
  )
}

///|
/// 把一行 JSONL 走完 parse + encode，结论收成 `Result`。
fn r14c1_encode(layout : RecordLayout, line : String) -> Result[Bytes, String] {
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
/// 330 位小数、非零的最右位：整数值是 1e-330，任何 double 都装不下。
fn r14c1_330dp_literal() -> String {
  "0." + "0".repeat(329) + "1"
}

///|
/// C1 的四条塌陷字面量（都以非零结尾）。
fn r14c1_collapsed_literals() -> Array[String] {
  ["1e-400", "1e-324", "1e-325", r14c1_330dp_literal()]
}

///|
/// {HFP, IEEE 754} 两档，带可读标签（`FloatMode` 没有 `Show`）。
fn r14c1_modes() -> Array[(FloatMode, String)] {
  [(FloatMode::Hfp, "HFP"), (FloatMode::Ieee754, "IEEE")]
}

///|
test "review14 C1: 非零字面量塌成 +0 必须在两种浮点模式下都报错（COMP-1）" {
  // 修复前：这四行的字节恒为 00 00 00 00，exit 0 —— 记录里是 +0，
  // 而用户写的是一个明确的非零数。
  for lit in r14c1_collapsed_literals() {
    for (mode, label) in r14c1_modes() {
      let layout = r14c1_layout("COMP-1", mode)
      let line = "{\"R.F1\":" + lit + "}"
      match r14c1_encode(layout, line) {
        Ok(b) =>
          fail(
            "COMP-1 (\{label}) must refuse the nonzero literal \{lit}, wrote \{b.length()} zero bytes instead",
          )
        Err(_) => ()
      }
    }
  }
}

///|
test "review14 C1: 非零字面量塌成 +0 必须在两种浮点模式下都报错（COMP-2）" {
  for lit in r14c1_collapsed_literals() {
    for (mode, label) in r14c1_modes() {
      let layout = r14c1_layout("COMP-2", mode)
      let line = "{\"R.F1\":" + lit + "}"
      match r14c1_encode(layout, line) {
        Ok(b) =>
          fail(
            "COMP-2 (\{label}) must refuse the nonzero literal \{lit}, wrote \{b.length()} zero bytes instead",
          )
        Err(_) => ()
      }
    }
  }
}

///|
test "review14 C1: 塌陷的报错必须指名下溢，而不是笼统的 invalid numeric" {
  // 报错口径与 1e-309 那条同族：用户看到的是「这个值太小」，不是
  // 「你的字段坏了」。
  let layout = r14c1_layout("COMP-1", FloatMode::Hfp)
  match r14c1_encode(layout, "{\"R.F1\":1e-400}") {
    Err(e) => assert_true(e.contains("smallest"))
    Ok(_) => fail("1e-400 must be refused with an underflow message")
  }
  // IEEE binary64 的塌陷也必须点名它自己的下限（2^-1074），
  // 不能照抄 binary32 的 2^-149。
  let l64 = r14c1_layout("COMP-2", FloatMode::Ieee754)
  match r14c1_encode(l64, "{\"R.F1\":1e-400}") {
    Err(e) => assert_true(e.contains("binary64"))
    Ok(_) => fail("ieee COMP-2 underflow must be refused")
  }
}

///|
test "review14 C1: 1e-309 在 HFP 下仍报错（既有结论不变）" {
  // 这条是修复前唯一报错的那一格 —— 不能被改动顺手放行。
  let layout = r14c1_layout("COMP-1", FloatMode::Hfp)
  match r14c1_encode(layout, "{\"R.F1\":1e-309}") {
    Err(e) => assert_true(e.contains("smallest IBM HFP magnitude"))
    Ok(_) => fail("1e-309 must keep failing under HFP")
  }
}

///|
test "review14 C1: 合法值不受影响（1.5 / ±0 / IEEE denormal）" {
  // 1.5 的 HFP COMP-1 = 41 18 00 00
  let hfp1 = r14c1_layout("COMP-1", FloatMode::Hfp)
  match r14c1_encode(hfp1, "{\"R.F1\":1.5}") {
    Err(e) => fail("1.5 must still encode: \{e}")
    Ok(b) => {
      assert_eq(b[0].to_int(), 0x41)
      assert_eq(b[1].to_int(), 0x18)
    }
  }
  // ±0 是**字面量的零**，不是塌陷：照旧写 0 字节（HFP 保留符号位）
  match r14c1_encode(hfp1, "{\"R.F1\":0}") {
    Err(e) => fail("zero must still encode: \{e}")
    Ok(b) => assert_eq(b[0].to_int(), 0x00)
  }
  match r14c1_encode(hfp1, "{\"R.F1\":-0.0}") {
    Err(e) => fail("-0.0 must still encode: \{e}")
    Ok(b) => assert_eq(b[0].to_int(), 0x80)
  }
  // IEEE binary64 的 denormal 是合法的（1e-310 > 2^-1074）：不能被
  // 「塌陷」判据误伤。
  let ieee2 = r14c1_layout("COMP-2", FloatMode::Ieee754)
  match r14c1_encode(ieee2, "{\"R.F1\":1e-310}") {
    Err(e) => fail("an IEEE denormal must stay encodable: \{e}")
    Ok(b) => assert_eq(b.length(), 8)
  }
  // IEEE binary32 的 denormal 下限约 1.4e-45，正常值 1.5 照写
  let ieee1 = r14c1_layout("COMP-1", FloatMode::Ieee754)
  match r14c1_encode(ieee1, "{\"R.F1\":1.5}") {
    Err(e) => fail("ieee 1.5 must still encode: \{e}")
    Ok(b) => {
      assert_eq(b[0].to_int(), 0x3F)
      assert_eq(b[1].to_int(), 0xC0)
    }
  }
}

///|
test "review14 C1: 字符串单元格里的塌陷字面量同样报错" {
  // 文本单元格与数字字面量走同一解析（`parse_double`），结论必须一致。
  let layout = r14c1_layout("COMP-2", FloatMode::Hfp)
  match r14c1_encode(layout, "{\"R.F1\":\"1e-400\"}") {
    Ok(_) => fail("a text cell holding a collapsing literal must be refused")
    Err(_) => ()
  }
}

///|
test "review14 C1: 非零字面量塌成 ±Inf 也报错（IEEE COMP-2 上溢）" {
  // 与「塌成 0」同族：字面量非零有限，解析结果非有限。
  let layout = r14c1_layout("COMP-2", FloatMode::Ieee754)
  match r14c1_encode(layout, "{\"R.F1\":1e400}") {
    Ok(_) => fail("1e400 must not be silently written as +Infinity")
    Err(_) => ()
  }
}
