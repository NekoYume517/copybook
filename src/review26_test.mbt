// ============================================================================
// review26 — 第二十六轮评审回归
// ============================================================================

///|
test "review26: top-level path key is not also consumed as another field's bare name" {
  let layout = compile_layout(
    parse_copybook(
      "01 A PIC X(5).\n01 B.\n  05 FILLER PIC X(3).\n  05 A PIC X(2).\n",
    ),
  )
  let row = parse_jsonl_row(layout, "{\"A\":\"AB\"}").unwrap()
  assert_true(row.contains("A"))
  assert_false(row.contains("B.A"))
  let b = encode_record(layout, row).unwrap()
  assert_eq(b.to_array(), [b'\xC1', b'\xC2', b'\x40', b'\x40', b'\x40'])
  // 同一行的渲染也只给 A，不给 B.A
  let line = render_jsonl(layout, [row])
  assert_true(line.contains("\"A\":\"AB\""))
  assert_false(line.contains("\"B.A\":\"AB\""))
}

///|
test "review26: nested OCCURS unknown-key hint names a key the parser accepts" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 G OCCURS 2 TIMES.\n    10 H OCCURS 2 TIMES.\n      15 A PIC X(1).\n",
    ),
  )
  let err = match parse_jsonl_row(layout, "{\"R.G(1).H.A\":\"A\"}") {
    Err(e) => e.to_display()
    Ok(_) => "ok"
  }
  assert_true(err.contains("G.H.A(1)(1)"))
  assert_true(err.contains("canonical (i) subscript"))
  let ok = parse_jsonl_row(layout, "{\"R.G.H.A(1)(1)\":\"A\"}").unwrap()
  assert_eq(encode_record(layout, ok).unwrap().to_array(), [
    b'\xC1', b'\x40', b'\x40', b'\x40',
  ])
}
