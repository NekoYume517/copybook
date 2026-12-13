// 第十二轮评审 E5 的连带收口：报告面的数值域写死 `|scale| <= 18`，
// 与刚放行的数据面（COMP-3 到 31 位、编辑型跳过守卫）不同源。
//
// 复现（修复前）：`05 A PIC S9(10)V9(21) COMP-3.` 是 parser 可达的合法声明，
// E5 之后 decode / encode 都能往返，但 `layout` 的 TYPE 列仍印
// `<PIC out of range: digits=10 scale=21 storage=31>`，末尾追加
// `WARNING: … decode/encode reject such a layout with InvalidNumeric …` ——
// 同一份布局，数据面放行、报告面断言拒绝。`PIC Z(1)V9(19)` 同型。
//
// 锁的是：报告面的域必须与 `check_pic_scale` 用**同一条推导**（Numeric 18、
// Numeric+COMP-3 31、非 Numeric 不展开 scale），而不许再单独写一个 18。

///|
test "review13 报告域: S9(10)V9(21) COMP-3 的 TYPE 列必须照实渲染" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(10)V9(21) COMP-3.\n  05 B PIC X(1).\n"),
  )
  let a = layout.find("R.A").unwrap()
  let name = pic_type_name(a.pic)
  assert_false(name.contains("out of range"))
  // 21 个小数位照 `V` + 21 个 `9` 展开，与其余 Numeric 的归一化风格一致。
  let mut expected = "S9(10)V"
  for _ in 0..<21 {
    expected = expected + "9"
  }
  assert_eq(name, expected + " COMP-3")
  // 整份报告不许多出「本工具不接受」的 WARNING。
  assert_false(
    render_layout(layout).contains("outside the supported decimal domain"),
  )
  // 数据面同一结论（E5 已锁往返，这里只锁「报告不再否认它」的前提）。
  let record : Bytes = b"\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x0C\xC1"
  match decode_record(layout, record) {
    Ok(_) => ()
    Err(e) =>
      fail(
        "the report says this layout is fine, decode must agree: \{e.to_display()}",
      )
  }
}

///|
test "review13 报告域: numeric-edited 不展开 scale，报告域必须放过" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC Z(1)V9(19).\n"))
  let a = layout.find("R.A").unwrap()
  let name = pic_type_name(a.pic)
  assert_false(name.contains("out of range"))
  // 编辑型印源模式串（review15 O6：`EDITED(digits)` 分不出 `Z(1)V9(19)` 与
  // `ZZ9.99-` 这类不同形状；`pic_text` 回放的就是源里的写法）。
  assert_true(name.contains("Z(1)V9(19)"))
  assert_false(
    render_layout(layout).contains("outside the supported decimal domain"),
  )
}

///|
/// 反向守卫：域放宽的是「有依据的那几支」，不是整条守卫。
/// - `Numeric`（DISPLAY）仍按 18 位上界：手建 scale=19 依旧越域；
/// - `Numeric + COMP-3` 的上界是 31：31 必须可报告、32 必须越域。
test "review13 报告域: 放宽后越域判据仍在（19 / 31 / 32 三点）" {
  let base = compile_layout(parse_copybook("01 R.\n  05 A PIC 9(3).\n"))
  let f = base.fields[0]
  let with_scale = fn(scale : Int32, usage : Usage) -> String {
    let patched : RecordLayout = {
      ..base,
      fields: [{ ..f, pic: { ..f.pic, scale, usage, }, }],
    }
    pic_type_name(patched.fields[0].pic)
  }
  // DISPLAY：19 越域（上界仍是 18）
  assert_true(with_scale(19, Display).contains("out of range"))
  assert_false(with_scale(18, Display).contains("out of range"))
  // COMP-3：31 可报告、32 越域
  assert_false(with_scale(31, Comp3).contains("out of range"))
  assert_true(with_scale(32, Comp3).contains("out of range"))
}
