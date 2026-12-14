///|
fn r17l2_find_opt(layout : RecordLayout, name : String) -> Bool {
  match layout.find(name) {
    Some(_) => true
    None => false
  }
}

///|
/// 5 个字段 A..E，index 由 compile_layout 建好。
fn r17l2_base() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(1).\n  05 B PIC X(1).\n  05 C PIC X(1).\n  05 D PIC X(1).\n  05 E PIC X(1).\n",
    ),
  )
}

///|
test "review17 L2: stale index after replacing a middle field path still finds it" {
  let compiled = r17l2_base()
  let f = compiled.fields
  // 只换中间字段的 path/name，首/中/末原始路径指纹不受影响（中间字段是 fields[1]）
  let changed = { ..f[1], path: "R.ZZ", name: "ZZ", }
  let layout = { ..compiled, fields: [f[0], changed, f[2], f[3], f[4]], }
  assert_true(r17l2_find_opt(layout, "R.ZZ"))
  assert_eq(layout.find("R.ZZ").unwrap().path, "R.ZZ")
  // 旧名字 R.B 仍在未改动的 all_fields 里（合法查询目标），这里不锁定它
  assert_true(r17l2_find_opt(layout, "R.A"))
  assert_true(r17l2_find_opt(layout, "R.E"))
}

///|
test "review17 L2: stale index after renaming a middle field still finds the new name" {
  let compiled = r17l2_base()
  let f = compiled.fields
  let changed = { ..f[1], name: "QZ", }
  let layout = { ..compiled, fields: [f[0], changed, f[2], f[3], f[4]], }
  assert_true(r17l2_find_opt(layout, "QZ"))
  assert_eq(layout.find("QZ").unwrap().name, "QZ")
  // path 未变仍按 path 命中，返回的是改过名的字段
  assert_eq(layout.find("R.B").unwrap().name, "QZ")
}

///|
test "review17 L2: stale index after changing a middle all_fields path still finds it" {
  let compiled = r17l2_base()
  let a = compiled.all_fields
  // sorted all_fields: [R@0, A@0, B@1, C@2, D@3, E@4] —— 改中间位置的 B
  assert_eq(a[2].path, "R.B")
  let changed = { ..a[2], path: "R.GZZ", name: "GZZ", }
  let layout = {
    ..compiled,
    all_fields: [a[0], a[1], changed, a[3], a[4], a[5]],
  }
  assert_true(r17l2_find_opt(layout, "R.GZZ"))
  assert_eq(layout.find("R.GZZ").unwrap().path, "R.GZZ")
}
