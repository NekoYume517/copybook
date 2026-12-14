// ============================================================================
// review18 — 布局 / SYNC / 摊平预算 / 手建 PIC 回归
// ============================================================================

///|
test "review18 L1: OCCURS group with runtime count 1 keeps trailing SYNC slack" {
  let cpy = "01 R.\n  05 N PIC 9(1).\n  05 G OCCURS 1 TO 3 TIMES DEPENDING ON N SYNC.\n    10 A PIC X(1).\n    10 B PIC S9(4) COMP.\n  05 TAIL PIC X(1).\n"
  let specs = parse_copybook(cpy)
  // 静态上界 3：G 元素 4 字节，TAIL@13，记录 14
  let static_l = compile_layout(specs)
  assert_eq(static_l.find("R.TAIL").unwrap().offset, 13)
  assert_eq(static_l.byte_length, 14)
  // 运行时 count=1：仍有 1 份 occurrence + 每 occurrence 的尾部 slack
  let counts : Map[String, Int32] = Map([])
  counts["r.g"] = 1
  let rt = compile_layout_with_counts(specs, counts)
  assert_eq(rt.find("R.G").unwrap().byte_length, 4)
  assert_eq(rt.find("R.TAIL").unwrap().offset, 5)
  assert_eq(rt.byte_length, 6)
  // 显式 OCCURS 1 TIMES（非 ODO）同样是带 OCCURS 的组
  let one = compile_layout(
    parse_copybook(
      "01 R.\n  05 N PIC 9(1).\n  05 G OCCURS 1 TIMES SYNC.\n    10 A PIC X(1).\n    10 B PIC S9(4) COMP.\n  05 TAIL PIC X(1).\n",
    ),
  )
  assert_eq(one.find("R.G").unwrap().byte_length, 4)
  assert_eq(one.find("R.TAIL").unwrap().offset, 5)
  assert_eq(one.byte_length, 6)
}

///|
test "review18 L3: FILLER-only OCCURS group respects the flattening budget" {
  let rejected = try {
    let _ = compile_layout(
      parse_copybook(
        "01 R.\n  05 G OCCURS 2000001 TIMES.\n    10 FILLER PIC S9(4) COMP SYNC.\n",
      ),
    )
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
  assert_true(rejected.contains("including FILLER"))
  assert_true(rejected.contains("flattening limit"))
  // 恰在预算内的 FILLER-only 组仍可用；sync_summary 不再按 occurrence 物化
  let ok = compile_layout(
    parse_copybook(
      "01 R.\n  05 G OCCURS 2000000 TIMES.\n    10 FILLER PIC S9(4) COMP SYNC.\n",
    ),
  )
  assert_eq(ok.sync_summary().affected_leaves, 2000000)
  assert_eq(ok.byte_length, 4000000)
}

///|
test "review18 L5: hand-built numeric PIC consistency covers digits==0, scale<=0" {
  let specs = parse_copybook("01 R.\n  05 A PIC 9(5).\n")
  let root = specs[0]
  let leaf = root.children[0]
  let base_pic = leaf.pic.unwrap()
  let bad_pic = {
    ..base_pic,
    category: Numeric,
    digits: 0,
    scale: 0,
    storage_digits: 5,
    usage: Display,
    pic_text: "",
  }
  let bad_specs = [{ ..root, children: [{ ..leaf, pic: Some(bad_pic), }], }]
  let err = try {
    let _ = compile_layout(bad_specs)
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
  assert_true(err.contains("expected 0 storage digit"))
  let zero_ok = { ..bad_pic, storage_digits: 0, }
  let zero_specs = [{ ..root, children: [{ ..leaf, pic: Some(zero_ok), }], }]
  assert_eq(compile_layout(zero_specs).byte_length, 0)
  // Edited 的空模式串没有宽度来源，必须报错而不是静默 0 字节
  let bad_edited = {
    ..base_pic,
    category: Edited,
    digits: 3,
    scale: 0,
    storage_digits: 3,
    usage: Display,
    pic_text: "",
  }
  let edited_specs = [
    { ..root, children: [{ ..leaf, pic: Some(bad_edited), }], },
  ]
  let eerr = try {
    let _ = compile_layout(edited_specs)
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
  assert_true(eerr.contains("empty PIC pattern"))
}
