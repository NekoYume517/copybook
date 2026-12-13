// 第十五轮评审 R4：`OCCURS 1 TO 5 TIMES`（**不写** `DEPENDING ON`）按定长
// 上界展开 —— 这条**不是缺陷**，本轮只是把口径锁住，免得下一轮又把它当
// 「变长表被当成定长表」重开。
//
// ## 两种读法
//
// IBM「OCCURS clause」的变长表格语法里 `TO integer-2` 与 `DEPENDING ON`
// 成对出现（`OCCURS integer-1 TO integer-2 TIMES DEPENDING ON x`）；只写
// `TO` 不写 `DEPENDING ON` 在 IBM 的语法图上没有位置。GnuCOBOL 则接受
// 「定长上界」读法：没有 ODO 对象，表就按 `integer-2` 个元素分配。
//
// ## 本实现的取舍（维持接受）
//
// 主机侧流通的 copybook 里两种写法都有；这类输入的信息量是「最多 5 个
// 元素」，按上界分配既不丢字节、也不会读错偏移（真正的变长表只要写了
// `DEPENDING ON` 就走运行期重算）。拒绝它只会把一份能正确读的数据挡在门外，
// 而按上界展开是**可见**的（`layout` 报告的 LENGTH/OFFSET 就是这个），不
// 存在静默错读。所以：接受，并在这里把「按上界、无运行期重算」写成契约。
//
// 判据：`layout.byte_length`、每个元素的偏移、以及「短记录被拒」三处同时
// 成立才算「按定长上界」；任何一处按运行期重算都会红。

///|
fn r15r4_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n  05 T OCCURS 1 TO 5 TIMES.\n    10 A PIC X(2).\n  05 Z PIC X(1).\n",
    ),
  )
}

///|
/// 摊平后的叶子按路径取（`RecordLayout::find` 只看 `all_fields`，组级
/// OCCURS 的展开只重写 `fields`，所以这里直接扫 `fields`）。
fn r15r4_leaf(layout : RecordLayout, path : String) -> FieldLayout? {
  for f in layout.fields {
    if f.path == path {
      return Some(f)
    }
  }
  None
}

///|
test "review15(R4): OCCURS 1 TO 5 TIMES 按 5 个元素定长展开" {
  let layout = r15r4_layout()
  // 5 × 2 + 1 = 11：上界展开
  inspect(layout.byte_length, content="11")
  // 组项记 5（声明上界）
  let mut group_occurs = -1
  for f in layout.all_fields {
    if f.path == "R.T" {
      group_occurs = f.occurs
    }
  }
  inspect(group_occurs, content="5")
  // 5 个元素都在 fields 里，偏移逐个 +2
  for i = 1; i <= 5; i = i + 1 {
    match r15r4_leaf(layout, "R.T.A(\{i})") {
      Some(f) => inspect(f.offset, content="\{(i - 1) * 2}")
      None => fail("R.T.A(\{i}) must be a flattened leaf")
    }
  }
  // 第 6 个元素不存在
  assert_true(r15r4_leaf(layout, "R.T.A(6)") is None)
  // 后续字段落在上界之后
  inspect(layout.find("R.Z").unwrap().offset, content="10")
}

///|
test "review15(R4): 没有运行期重算 —— 记录长度固定，短记录照旧拒绝" {
  let layout = r15r4_layout()
  // 11 字节解码成功（不要求任何计数字段）
  assert_true(
    decode_record(
      layout,
      bs([0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40])[:],
    )
    is Ok(_),
  )
  // 7 字节（按 3 个元素算出来的长度）必须被拒：长度是定长的
  assert_true(
    decode_record(layout, bs([0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40])[:])
    is Err(_),
  )
  // 静态报告不许出现 ODO 说明（没有 DEPENDING ON 就没有运行期重算）
  assert_false(render_layout(layout).contains("OCCURS DEPENDING ON"))
}

///|
test "review15(R4): 下界照旧生效（OCCURS 2 TO 5 TIMES 仍按 5 展开）" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 T OCCURS 2 TO 5 TIMES.\n    10 A PIC X(1).\n"),
  )
  inspect(layout.byte_length, content="5")
  // 下界只影响 ODO 的范围检查，不影响定长布局的元素数
  assert_true(r15r4_leaf(layout, "R.T.A(5)") is Some(_))
  assert_true(r15r4_leaf(layout, "R.T.A(6)") is None)
}
