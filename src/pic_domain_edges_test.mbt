// ROUND-4x 变异测试补锁（2026-12-03）
//
// ## 这些测试为什么存在
//
// 第四轮做的是**测试套件的变异测试**：对 `src/` 与 `cmd/copybook/` 的源码逐个
// 施加一处小改动（`<=`↔`<`、`==`↔`!=`、`&&`↔`||`、`0`↔`1`、删一个守卫…），
// 然后跑全套，看测试**会不会红**。绿的（SURVIVED）就是「代码错了但没人发现」。
//
// 下面每一条都对应一个实测存活的变异体：**在未改动的源码上是绿的，在对应
// 变异体上是红的**。也就是说它们补的正是当时没锁住的那个判据，而不是把
// 现有行为再抄一遍。
//
// 每条注释都写了「变异体长什么样 / 为什么没被抓到 / 这里锁的是什么」。

///|
fn edge_layout(
  scale : Int32,
  digits : Int32,
  storage : Int32,
) -> RecordLayout raise ParseError {
  let base = compile_layout(parse_copybook("01 R.\n    05 A PIC 9(3).\n"))
  let f = base.fields[0]
  {
    ..base,
    fields: [
      { ..f, pic: { ..f.pic, scale, digits, storage_digits: storage, }, },
    ],
  }
}

///|
/// 变异体 `src/layout.mbt:354`：`pic.scale <= MAX_DECIMAL_SCALE` → `<`。
///
/// 没被抓到的原因：既有的域测试只打 `19 / -19 / Int32::MAX` 三个**越界**值
/// （`pic_report_scale_guard_test.mbt`），**边界本身** `scale == 18` 一次都
/// 没出现过。而 `MAX_DECIMAL_SCALE = 18` 的定义就是「18 在内、19 在外」，
/// 把 `<=` 改成 `<` 恰好把唯一合法的上边界踢出域。
///
/// 锁的是：`scale == +18` 必须**可报告**。
///
/// 这条不是纸上构造：`PIC V9(18)` 是合法 copybook，解析出来就是
/// `digits=0 scale=18 storage=18`，改坏之后 `copybook layout` 会把一个完全
/// 正常的字段打成 `<PIC out of range: …>` 并追加一条 WARNING。
test "CB-R4-1: PIC 域的上边界 scale==+18 可报告（合法 V9(18) 不被误报）" {
  // 合法输入路径
  let legal = compile_layout(parse_copybook("01 R.\n    05 A PIC V9(18).\n"))
  let p = legal.fields[0].pic
  assert_eq(p.scale, 18)
  let name = pic_type_name(p)
  assert_false(name.contains("out of range"))
  assert_false(
    render_layout(legal).contains("outside the supported decimal domain"),
  )
  // 手建 PicClause 路径：域判据必须逐字相同
  assert_false(
    pic_type_name(edge_layout(18, 3, 3).fields[0].pic).contains("out of range"),
  )
}

///|
/// 变异体 `src/layout.mbt:353`：`pic.scale >= -MAX_DECIMAL_SCALE` → `>`。
///
/// 与上一条对称，但**下边界**另有独立的证据缺口：解析器最多接受 17 个尾随
/// `P`（`PIC 9` + 18 个 `P` 被拒），所以 `scale == -18` 只能由**手建
/// `PicClause`** 到达 —— 而 `pic_type_name` 是 `pub`，手建正是本项目承认的
/// 入口（C11 的守卫就是为这条路径存在的）。
///
/// 锁的是：`scale == -18` 必须**可报告**，且渲染成 18 个 P 而不是越域说明。
test "CB-R4-2: PIC 域的下边界 scale==-18 可报告（手建 PicClause 不误报）" {
  let name = pic_type_name(edge_layout(-18, 3, 3).fields[0].pic)
  assert_false(name.contains("out of range"))
  assert_true(name.contains("PPPPPPPPPPPPPPPPPP"))
}

///|
/// 变异体 `src/layout.mbt:356`：`pic.storage_digits >= 0` → `> 0`。
///
/// 没被抓到的原因：域测试全部用 `storage_digits = 3` 或负值，
/// **恰好等于 0** 从未出现。而 0 是合法存储宽度 —— `group_pic(0)` 就产出
/// `storage_digits = 0`，`PIC 9(0)` 之外的空组也走这条。
///
/// 锁的是：`storage_digits == 0` 必须**可报告**（渲染成 `9(0) DISPLAY`）。
test "CB-R4-3: PIC 域允许 storage_digits==0（零宽度不误报）" {
  let name = pic_type_name(edge_layout(0, 0, 0).fields[0].pic)
  assert_eq(name, "9(0) DISPLAY")
  assert_false(name.contains("out of range"))
  // 负值仍然必须越域 —— 补锁不能把守卫整条删掉
  assert_true(
    pic_type_name(edge_layout(18, 0, -2000000000).fields[0].pic).contains(
      "out of range",
    ),
  )
}
