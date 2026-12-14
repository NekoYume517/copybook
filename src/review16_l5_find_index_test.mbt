// review16 L5（layout 域）：`RecordLayout::find` 的预存索引（perf 回退修复）。
//
// ## 缺陷形态（已量化）
//
// 2000 字段、wasm release、200 次调用中位数：裸名命中首字段 39 ms → 179 ms
// （+359%）、未命中 150 → 415 ms（+177%）、精确命中 +15%。根因是每趟调用：
//
//   1. 第 1 步逐字段 `f.path.to_lower()` —— 每字段一条新 String；
//   2. 第 2 步逐字段 `strip_all_subscripts` —— 又一次分配；
//   3. 第 3 步 `fields_have_path` 再全扫一遍 `fields`。
//
// ## 修法（判据一个字不改，只换数据结构）
//
//   · `RecordLayout` 增加 `index : LayoutIndex`（编译期一次建好）；
//   · 第 1 步查 `by_path`、第 2 步查 `by_stripped`、第 3 步查 `by_all_path`；
//   · 第 4 步保留扫描，但读预存的小写串（不再每次 `to_lower()`）。
//
// 这个文件锁的是**语义等价**：四步的答案必须与 0.1.17 逐条相同（含「部分
// 下标链不返回幻影」那条），以及手建布局替换 `fields` 后索引过期时的兜底。
// 计时对比数字写在报告里（用 `moon test --release` 的循环基准测得）。

///|
fn l5_n_fields(n : Int32) -> String {
  let sb = StringBuilder()
  sb.write_string("01 R.\n")
  let mut i = 0
  while i < n {
    let name = if i < 10 {
      "F000\{i}"
    } else if i < 100 {
      "F00\{i}"
    } else if i < 1000 {
      "F0\{i}"
    } else {
      "F\{i}"
    }
    sb.write_string("  05 \{name} PIC X(1).\n")
    i = i + 1
  }
  sb.to_string()
}

///|
test "review16 L5: index answers every step on a 2000-field table" {
  let layout = compile_layout(parse_copybook(l5_n_fields(2000)))
  assert_eq(layout.fields.length(), 2000)
  // 精确路径（首 / 末）
  assert_eq(layout.find("R.F0000").unwrap().offset, 0)
  assert_eq(layout.find("R.F1999").unwrap().offset, 1999)
  // 大小写不敏感
  assert_eq(layout.find("r.f1999").unwrap().offset, 1999)
  // 裸名（第 4 步）
  assert_eq(layout.find("F1999").unwrap().offset, 1999)
  assert_eq(layout.find("F0000").unwrap().offset, 0)
  // 后缀（第 4 步）
  assert_eq(layout.find("R.F0000").unwrap().name, "F0000")
  // 未命中
  assert_true(layout.find("R.NOPE") is None)
  assert_true(layout.find("NOPE") is None)
}

///|
test "review16 L5: nested OCCURS bare path still resolves to the first element" {
  // 第 2 步必须剥掉**全部**下标（`R.G.F(k)(j)` → `R.G.F`），并且挑偏移最小的
  // 那条；第 3 步不得把 `R.G.F(1)` 这种「部分下标链」当命中。
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 G OCCURS 3 TIMES.\n    10 F PIC X(2) OCCURS 2 TIMES.\n",
    ),
  )
  assert_eq(layout.find("R.G.F").unwrap().path, "R.G.F(1)(1)")
  assert_eq(layout.find("R.G.F(1)(2)").unwrap().path, "R.G.F(1)(2)")
  assert_eq(layout.find("R.G.F(2)(1)").unwrap().path, "R.G.F(2)(1)")
  assert_eq(layout.find("R.G.F(2)(2)").unwrap().path, "R.G.F(2)(2)")
  assert_true(layout.find("R.G.F(1)") is None)
  // 组项本身仍按路径命中（第 3 步）
  assert_eq(layout.find("R.G").unwrap().path, "R.G")
  assert_true(layout.find("R.G").unwrap().is_group)
}

///|
test "review16 L5: leaf-level OCCURS and FILLER stay reachable" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(1) OCCURS 3 TIMES.\n  05 FILLER PIC X(2).\n",
    ),
  )
  assert_eq(layout.find("R.A(2)").unwrap().offset, 1)
  assert_eq(layout.find("R.A").unwrap().path, "R.A(1)")
  // FILLER 不在 fields，但在 all_fields（第 3 步）
  assert_true(layout.find("R.FILLER") is Some(_))
  assert_eq(layout.find("R.FILLER").unwrap().byte_length, 2)
}

///|
test "review16 L5: a hand-built layout with replaced fields ignores the stale index" {
  // 手建布局的写法：`{ ..compiled, fields: [...], all_fields: [...] }`。
  // 编译期建好的索引指向旧数组，`is_fresh` 必须判出来并退回逐字段实现。
  let compiled = compile_layout(parse_copybook("01 R.\n  05 A PIC X(1).\n"))
  let renamed = { ..compiled.fields[0], name: "B", path: "R.B", }
  let manual = { ..compiled, fields: [renamed], all_fields: [renamed], }
  // 旧路径必须查不到（索引里还留着 r.a），新路径必须查得到
  assert_true(manual.find("R.A") is None)
  assert_true(manual.find("A") is None)
  assert_eq(manual.find("R.B").unwrap().offset, 0)
  assert_eq(manual.find("B").unwrap().offset, 0)
}

///|
test "review16 L5: a same-length replacement with a renamed middle field is caught" {
  // 长度不变、首末路径不变、只有中间那条改名 —— 最刁的过期形态。
  // `is_fresh` 的「中位」取样就是为了它。
  let compiled = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC X(1).\n  05 B PIC X(1).\n  05 C PIC X(1).\n",
    ),
  )
  let fields = [
    compiled.fields[0],
    { ..compiled.fields[1], name: "MID", path: "R.MID", },
    compiled.fields[2],
  ]
  let manual = { ..compiled, fields, all_fields: fields, }
  assert_true(manual.find("R.B") is None)
  assert_eq(manual.find("R.MID").unwrap().offset, 1)
  assert_eq(manual.find("MID").unwrap().offset, 1)
}

///|
test "review16 L5: manual OCCURS fields still resolve through the fallback" {
  // `manual_occurs_test` 的那种布局：替换出来的 fields 只有一条，路径不变。
  let compiled = compile_layout(parse_copybook("01 R.\n  05 A PIC X(1).\n"))
  let field = { ..compiled.fields[0], occurs: 2, total_length: 2, }
  let manual = { ..compiled, fields: [field], all_fields: [field], }
  assert_true(manual.find("R.A") is Some(_))
  assert_true(manual.find("A") is Some(_))
  assert_true(manual.find("NOPE") is None)
}
