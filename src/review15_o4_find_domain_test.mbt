// review15 O4：`RecordLayout::find` 的域必须与 `fields` 一致，方向也必须一致。
//
// 缺陷：旧实现只扫 `all_fields`，于是同一个 `OCCURS` 在两个方向各错一次：
//   · 组级 `OCCURS 3`：`find("R.T.A(1)")` → None，`find("R.T.A")` → Some；
//   · 叶级 `OCCURS 3`：`find("R.A(1)")`   → Some，`find("R.A")`   → None。
//
// 修法（写进 docstring，可预测的四步）：
//   1. 精确命中 `fields`（展开后的叶子，含下标）→ 返回它；
//   2. 不带下标的路径，且 `fields` 里有 `name(1)` → 返回第一个元素
//      （`R.T.A` → `R.T.A(1)`，裸路径的后备语义与 `field_value` 一致）；
//   3. 精确命中 `all_fields`（未展开路径、FILLER、组项）→ 返回它；
//   4. 名字 / 后缀匹配（`--field CUST-ID` 这类查询辅助，保持原有宽容度）。
//
// 第 2 步是 decode/encode 侧 ODO 目标解析的依赖：`DEPENDING ON N` 记的是
// 未展开路径 `R.T.N`，而记录里的键是 `R.T.N(1)`。

///|
test "review15 O4: group-level OCCURS resolves from both directions" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 T OCCURS 3 TIMES.\n    10 A PIC X(1).\n"),
  )
  assert_eq(layout.find("R.T.A(1)").unwrap().path, "R.T.A(1)")
  // 裸路径 = 第一个元素（不是「所有元素都命中」）
  assert_eq(layout.find("R.T.A").unwrap().path, "R.T.A(1)")
  // 组项本身仍按路径命中
  assert_eq(layout.find("R.T").unwrap().path, "R.T")
  assert_true(layout.find("R.T").unwrap().is_group)
}

///|
test "review15 O4: leaf-level OCCURS resolves from both directions" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(1) OCCURS 3 TIMES.\n"),
  )
  assert_eq(layout.find("R.A(1)").unwrap().path, "R.A(1)")
  assert_eq(layout.find("R.A(3)").unwrap().path, "R.A(3)")
  assert_eq(layout.find("R.A").unwrap().path, "R.A(1)")
}

///|
test "review15 O4: FILLER, groups and bare names stay reachable" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 G.\n    10 A PIC X(1).\n  05 FILLER PIC X(2).\n",
    ),
  )
  // 组项与 FILLER 都不是可解码叶子，但仍是合法查询目标
  assert_true(layout.find("R.G") is Some(_))
  assert_true(layout.find("R.FILLER") is Some(_))
  assert_eq(layout.find("R.FILLER").unwrap().name, "FILLER")
  // 叶子路径
  assert_eq(layout.find("R.G.A").unwrap().offset, 0)
  // 裸名与后缀匹配（CLI 的 --field 简写依赖）
  assert_true(layout.find("A") is Some(_))
  assert_true(layout.find("G.A") is Some(_))
  assert_true(layout.find("NOPE") is None)
}

///|
test "review15 O4: an ODO table inside a group resolves through its unsubscripted path" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 N PIC 9(1).\n  05 G.\n    10 ARR OCCURS 0 TO 3 TIMES DEPENDING ON N.\n      15 V PIC X(1).\n  05 TAIL PIC X(2).\n",
    ),
  )
  // `DEPENDING ON N` 记的是 `R.N`（计数器在组外，解析期要求它不可变址）；
  // 而 OCCURS 打在组 ARR 上，叶子键是 `R.G.ARR.V(1..3)`：裸路径必须命中第一个元素
  assert_eq(layout.find("R.N").unwrap().path, "R.N")
  assert_eq(layout.find("R.G.ARR.V").unwrap().path, "R.G.ARR.V(1)")
  assert_eq(layout.find("R.G.ARR.V(3)").unwrap().path, "R.G.ARR.V(3)")
  // 组本身仍按路径命中
  assert_eq(layout.find("R.G.ARR").unwrap().path, "R.G.ARR")
  // 非 OCCURS 的完整路径照样精确命中
  assert_eq(layout.find("R.TAIL").unwrap().path, "R.TAIL")
  // 大小写不敏感
  assert_eq(layout.find("r.g.arr.v(2)").unwrap().path, "R.G.ARR.V(2)")
}

///|
test "review15 O4: find follows the expanded field list" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 T OCCURS 3 TIMES.\n    10 A PIC X(2).\n"),
  )
  // `fields` 里每个元素都在，且各自的 offsets 递增
  let mut prev : Int32 = -1
  for i = 1; i <= 3; i = i + 1 {
    let f = layout.find("R.T.A(\{i})").unwrap()
    assert_true(f.offset > prev)
    prev = f.offset
  }
  // 第一个元素与裸路径是同一个条目
  assert_eq(
    layout.find("R.T.A").unwrap().offset,
    layout.find("R.T.A(1)").unwrap().offset,
  )
}
