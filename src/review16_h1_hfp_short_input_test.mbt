// 第十六轮评审（hfp 域）H1：
//
// **`hfp_decode_short` / `hfp_decode_long` 对短输入越界读，wasm 上直接 trap。**
//
// ## 缺陷形态（修复前实测）
//
//     hfp_decode_short(b"")             → RuntimeError（trap，测试进程死）
//     hfp_decode_short(b"\x41\x18")     → RuntimeError
//     hfp_decode_long(b"")              → RuntimeError
//     hfp_decode_long(7 字节)            → RuntimeError
//
// 这两个入口在 `pkg.generated.mbti` 里是 `pub`：签名 `(BytesView) -> Double`
// 没有任何前置条件，调用方无从知道「必须给满 4 / 8 字节」。同包其它读字节的
// 公开入口（`decode_record` / `decode_field` / `hfp_raw_*`）对短输入一律
// `Err(RecordTooShort|FieldOutOfBounds)`，只有这两处是第六态（trap）。
//
// ## 契约
//
// **短于容器宽度按 0 处理**（`+0.0`）：HFP 的「零」就是「尾数为 0」，
// 缺字节没有任何尾数可读，返回 0 是最保守的可解释值；需要区分「真零」与
// 「输入不全」的调用方请先自己查 `bytes.length()`（doc 已写明）。
// 要点是**不再 trap**：库函数不把进程杀掉。

///|
test "review16 H1: hfp_decode_short does not trap on short input" {
  // 0 字节
  assert_eq(hfp_decode_short(b""), 0.0)
  // 1 字节
  assert_eq(hfp_decode_short(b"\x41"), 0.0)
  // 3 字节（差一个字节，最容易「差一点就成功」的形态）
  assert_eq(hfp_decode_short(b"\x41\x18\x00"), 0.0)
}

///|
test "review16 H1: hfp_decode_long does not trap on short input" {
  // 0 字节
  assert_eq(hfp_decode_long(b""), 0.0)
  // 1 字节
  assert_eq(hfp_decode_long(b"\x41"), 0.0)
  // 7 字节（COMP-2 差一个字节）
  assert_eq(hfp_decode_long(b"\x41\x18\x00\x00\x00\x00\x00"), 0.0)
}

///|
test "review16 H1: full-width input still decodes exactly as before" {
  // 守卫不能碰正常路径：1.0 的 COMP-1 / COMP-2 字节形态。
  assert_eq(hfp_decode_short(b"\x41\x10\x00\x00"), 1.0)
  assert_eq(hfp_decode_long(b"\x41\x10\x00\x00\x00\x00\x00\x00"), 1.0)
  // 符号位与「非规范零」也照旧。
  assert_eq(hfp_decode_short(b"\xC1\x10\x00\x00"), -1.0)
  assert_eq(hfp_decode_short(b"\x41\x00\x00\x00"), 0.0)
}
