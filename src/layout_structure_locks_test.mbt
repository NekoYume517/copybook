// ROUND-4x 变异测试补锁（2026-12-03）—— 结构面
//
// 与 `pic_domain_edges_test.mbt` 同一轮：每条对应一个实测存活的变异体，
// **在未改动的源码上绿、在对应变异体上红**。

///|
/// 变异体 `src/layout.mbt:178`：`ls >= lo && le <= hi` → `||`。
///
/// 没被抓到的原因：既有的空声明用例（`sync_inert_wording_test.mbt`）
/// 用的是 `05 G SYNC.` + **不带 SYNC 的**叶子 `05 A PIC X.`。而内层循环
/// 第一句就是 `if !l.is_synced { continue }` —— 那个叶子根本进不了判定，
/// 于是 `&&` 与 `||` 给出同样的 `covered = false`，两种写法都报 inert。
///
/// 真正的判据是「记录里**另有一处**被点亮的 SYNC 叶子，且它不在这个组的
/// 跨度内」。此时 `&&` 说「没覆盖 → 该组是空声明」（正确），
/// `||` 说「覆盖了 → 不是空声明」（错误：只要有一端成立就算覆盖）。
///
/// 危害：`copybook layout` 会**漏报**一条「你写了 SYNC 但它什么也没影响」
/// 的警告 —— 用户以为对齐生效了，实际偏移里没有任何填充。
test "CB-R4-4: 空声明组的判据是「组跨度内」而非「任意一端」（&& 不可换成 ||）" {
  // 组 G 带 SYNC 且没有孩子；另有一个带 SYNC 的叶子 S 在组外。
  let cb = "01 R.\n    05 G SYNC.\n    05 S PIC S9(4) COMP SYNC.\n"
  let layout = compile_layout(parse_copybook(cb))
  let sync = layout.sync_summary()
  // 前提：确实有一个叶子被点亮，否则这条测试测不到那个分支
  assert_eq(sync.affected_leaves, 1)
  // 判据：G 的跨度内没有任何被点亮的叶子 → 必须报空声明
  assert_eq(sync.inert_groups, ["R.G"])
  assert_true(render_layout(layout).contains("no basic item"))
}

///|
/// 变异体 `src/layout.mbt:930`：`spec.occurs <= 0` → `<`。
///
/// 没被抓到的原因：解析器在 `parser.mbt:912` 就拒绝 `occurs < 1`，所以
/// **任何走 parse_copybook 的用例**都到不了这个钳位。但 `compile_layout`
/// 是 `pub`，签名直接收 `Array[FieldSpec]` —— 手建 spec 是公开入口
/// （`decode_test.mbt` 的 `one_numeric` 就是手建 FieldSpec 的）。
///
/// `occurs == 0` 时钳位必须仍把它抬到 1：否则字段占 0 字节、记录长度算成 0，
/// 后续每个字段的偏移都跟着塌掉。
test "CB-R4-5: 手建 FieldSpec 的 occurs==0 仍被钳到 1（<= 不可换成 <）" {
  let txt : PicClause = {
    category: Alphanumeric,
    digits: 4,
    scale: 0,
    storage_digits: 4,
    signed: false,
    usage: Display,
    sign_separate: false,
    sign_leading: false,
    justified_right: false,
    blank_when_zero: false,
    pic_text: "X(4)",
  }
  let leaf : FieldSpec = {
    level: 5,
    name: "A",
    pic: Some(txt),
    redefines: None,
    occurs: 0,
    occurs_min: 1,
    has_occurs: false,
    occurs_depending_on: None,
    value_literal: None,
    value_line: 0,
    value_col: 0,
    children: [],
    line: 1,
    group_usage: None,
    is_synced: false,
  }
  let root : FieldSpec = {
    level: 1,
    name: "R",
    pic: None,
    redefines: None,
    occurs: 1,
    occurs_min: 1,
    has_occurs: false,
    occurs_depending_on: None,
    value_literal: None,
    value_line: 0,
    value_col: 0,
    children: [leaf],
    line: 1,
    group_usage: None,
    is_synced: false,
  }
  let layout = compile_layout([root])
  // 记录仍是 4 字节，不是 0
  assert_eq(layout.byte_length, 4)
  assert_eq(layout.fields.length(), 1)
  assert_eq(layout.fields[0].occurs, 1)
  assert_eq(layout.fields[0].total_length, 4)
}

///|
/// 变异体 `src/layout.mbt:1226`：`sorted_all.sort_by` 里的
/// `x.offset != y.offset` → `==`。
///
/// 没被抓到的原因：既有用例都只 `inspect` `layout.fields`（叶子表），
/// **`all_fields` 的排序契约没有任何断言**。`FieldLayout` 的文档写明
/// 「`all_fields` 含中间层，按 offset 稳定排序（同偏移时层级深的在后）」，
/// 而把比较反过来之后，同偏移的组与叶子会颠倒。
///
/// 危害：`render_layout` 的中间层视图、以及任何按 `all_fields` 复核布局的
/// 人都拿到反序 —— 组排在它的孩子后面。
test "CB-R4-6: all_fields 同偏移时层级深的在后（排序比较不可反）" {
  let layout = compile_layout(parse_copybook("01 R.\n    05 A PIC X(7).\n"))
  let names : Array[String] = []
  let levels : Array[Int32] = []
  for f in layout.all_fields {
    names.push(f.path)
    levels.push(f.level)
  }
  // R(level 1) 与 R.A(level 5) 同偏移 0；组必须在前
  assert_eq(names, ["R", "R.A"])
  assert_eq(levels, [1, 5])
  assert_true(levels[0] < levels[1])
}
