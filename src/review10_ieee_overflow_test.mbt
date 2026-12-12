// 第十轮评审 F2（codec 面）：`--float-mode ieee` 下 COMP-1 越界被静默写成 ∞ / 0。
//
// ## 缺陷形态（修复前）
//
//    01  R.
//        05  F  PIC S9 COMP-1.
//
//    {"R.F":1e40}  --float-mode ieee  → exit 0，字节 7F 80 00 00（记录里是 +∞）
//    {"R.F":1e-50} --float-mode ieee  → exit 0，字节 00 00 00 00（非零被冲成 0）
//
// 同一份 JSONL 换成默认 HFP 模式，两条都**报错**（`value overflows COMP-1` /
// `value is smaller than the smallest IBM HFP magnitude`）。`SCOPE.md` 把
// COMP-1 的越界行为定成 `overflows COMP-1`，而 README 又专门提醒 GnuCOBOL
// 来源的数据要加 `--float-mode ieee` —— 两条最容易被同时读到的说明在这条
// 路径上互相矛盾。`verify` 抓不到（重编码自身一致）。
//
// 只拦**塌陷**（有限 → 非有限、非零 → 零）；普通舍入必须继续接受。

///|
fn r10_float_layout(double_precision : Bool) -> RecordLayout raise ParseError {
  let src = if double_precision {
    "01 R.\n  05 D COMP-2.\n"
  } else {
    "01 R.\n  05 F PIC S9 COMP-1.\n"
  }
  compile_layout_with_float_mode(parse_copybook(src), Ieee754)
}

///|
fn r10_float_ok(r : Result[Bytes, DecodeError]) -> Bool {
  match r {
    Ok(_) => true
    Err(_) => false
  }
}

///|
fn r10_encode_float(
  layout : RecordLayout,
  path : String,
  v : Double,
) -> Result[Bytes, DecodeError] {
  let row : Map[String, CellValue] = Map([])
  row[path] = Float(v)
  encode_record(layout, row)
}

///|
test "review10: ieee 上溢报 overflows COMP-1，不写 +∞" {
  let layout = r10_float_layout(false)
  match r10_encode_float(layout, "R.F", 1.0e40) {
    Err(InvalidNumeric(_, msg)) => {
      assert_true(msg.contains("overflows COMP-1"))
      // 必须指名是 IEEE 二进制32，别让用户以为自己在 HFP 里
      assert_true(msg.contains("IEEE binary32"))
    }
    Ok(_) => fail("1e40 must not be silently encoded as +Infinity")
    Err(_) => fail("expected InvalidNumeric")
  }
}

///|
test "review10: ieee 下溢报错，不静默写零" {
  let layout = r10_float_layout(false)
  match r10_encode_float(layout, "R.F", 1.0e-50) {
    Err(InvalidNumeric(_, msg)) =>
      assert_true(msg.contains("smallest IEEE binary32"))
    Ok(_) => fail("1e-50 must not be silently flushed to zero")
    Err(_) => fail("expected InvalidNumeric")
  }
}

///|
test "review10: 普通舍入仍然接受（不能把 IEEE 的常态当错误）" {
  let layout = r10_float_layout(false)
  // 0.1 在二进制32 里本来就不可精确表示，舍入是正常的
  match r10_encode_float(layout, "R.F", 0.1) {
    Ok(bytes) => inspect(bytes.length(), content="4")
    Err(_) => fail("0.1 must be accepted (rounding is normal)")
  }
  // 边界内的最大值照写
  assert_true(r10_float_ok(r10_encode_float(layout, "R.F", 3.4e38)))
  // 零与负零
  assert_true(r10_float_ok(r10_encode_float(layout, "R.F", 0.0)))
  assert_true(r10_float_ok(r10_encode_float(layout, "R.F", -0.0)))
}

///|
test "review10: Infinity / NaN 仍能编码（decode 的 \"Infinity\" 文本要能往返）" {
  // 反向判据：判别式只针对「有限值塌陷」，非有限入口本身必须照旧可写 ——
  // 否则 decode 出的 `"Infinity"` 再也 encode 不回去，往返直接断掉。
  let layout = r10_float_layout(false)
  assert_true(r10_float_ok(r10_encode_float(layout, "R.F", 1.0 / 0.0)))
  assert_true(r10_float_ok(r10_encode_float(layout, "R.F", -1.0 / 0.0)))
  match r10_encode_float(layout, "R.F", 0.0 / 0.0) {
    Ok(bytes) => inspect(bytes.length(), content="4")
    Err(_) => fail("NaN must stay encodable")
  }
}
