///|
/// review17 L1：手建 `FieldSpec` 的组级 SYNC 在 compile_layout 里必须向下继承，
/// 结果与 parse 出来的树逐项相同（len / offset / is_synced）。
test "review17 L1: hand-built group SYNC matches the parsed tree" {
  let parsed_specs = parse_copybook(
    "01 R.\n  05 G SYNC.\n    10 A PIC X(1).\n    10 B PIC S9(9) COMP.\n",
  )
  let parsed_layout = compile_layout(parsed_specs)
  // 手建：同一棵树，只保留组级 is_synced=true，子项未预填（false）
  let g = parsed_specs[0].children[0]
  let g_hand = {
    ..g,
    is_synced: true,
    children: g.children.map(fn(c) { { ..c, is_synced: false, } }),
  }
  let hand_specs = [{ ..parsed_specs[0], children: [g_hand], }]
  let hand_layout = compile_layout(hand_specs)
  assert_eq(hand_layout.byte_length, parsed_layout.byte_length)
  assert_eq(hand_layout.fields.length(), parsed_layout.fields.length())
  for i = 0; i < parsed_layout.fields.length(); i = i + 1 {
    let p = parsed_layout.fields[i]
    let h = hand_layout.fields[i]
    assert_eq(h.path, p.path)
    assert_eq(h.offset, p.offset)
    assert_eq(h.is_synced, p.is_synced)
  }
  // 解析版本身必须真的被 SYNC 改动过，否则这条测试没有判别力
  assert_eq(parsed_layout.byte_length, 8)
  assert_eq(parsed_layout.find("R.G.B").unwrap().offset, 4)
  assert_true(parsed_layout.find("R.G.B").unwrap().is_synced)
}
