// 第十四轮评审 · layout 域（L1/L2/L3/L4/L6/L7）。
//
// 这一组缺陷共同的形状：**报告的一句话与自己另一半的证据相反**。
// 四条 contradiction 都能用「同一份报告里两处必须相等」来机检，不需要人眼
// 比对 IBM 手册；L6 / L7 是报告自身的列宽/列数契约。
//
// 每条测试先锁**修复前的红**（断言的方向），再锁**事实**（offset / HOLES /
// 逐行标注条数），这样修法一旦只改文案不改判据，断言照样会红。

///|
fn r14_layout(src : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(src))
}

///|
/// 按 `path` 取**叶子**的 offset（找不到返回 -1）。
///
/// 不能用 `RecordLayout::find`：它只扫 `all_fields`，而组级 `OCCURS` 的摊平
/// 只重写 `fields`（`R.T.B(1)` / `R.T.B(2)` 不在 `all_fields` 里）。
fn r14_leaf_offset(layout : RecordLayout, path : String) -> Int32 {
  for f in layout.fields {
    if f.path == path {
      return f.offset
    }
  }
  -1
}

///|
/// 取 `render_layout` 里包含 `needle` 的**第一行**；找不到返回空串。
fn r14_line_of(report : String, needle : String) -> String {
  for line in report.split("\n") {
    if line.contains(needle) {
      return line.to_owned()
    }
  }
  ""
}

///|
/// 报告里包含 `needle` 的**行数**。
fn r14_count_lines(report : String, needle : String) -> Int32 {
  let mut n = 0
  for line in report.split("\n") {
    if line.contains(needle) {
      n = n + 1
    }
  }
  n
}

///|
/// `needle` 在行内的起始**显示列**（0-based）。
///
/// 报告里的 TYPE / NAME 都是 ASCII（PIC 文本、字段路径），所以「`needle`
/// 之前那段前缀的码点数」就是终端列号 —— 不需要宽度表。
fn r14_name_col(line : String, needle : String) -> Int32 {
  for part in line.split(needle) {
    return part.length()
  }
  -1
}

///|
/// 直接给单元格文本做一张表（不经过解码器，专测排版）。
fn r14_table_of(
  cpy : String,
  rows : Array[Array[String]],
) -> String raise ParseError {
  let layout = r14_layout(cpy)
  let out : Array[Map[String, CellValue]] = []
  for cells in rows {
    let m : Map[String, CellValue] = Map([])
    for i, cell in cells {
      m[layout.fields[i].path] = Text(cell)
    }
    out.push(m)
  }
  render_table(layout, out)
}

///|
/// `offset` 的前一字节是否落在某个洞（`layout_static_gaps`）里。
fn r14_hole_before(gaps : Array[(Int32, Int32)], offset : Int32) -> Bool {
  if offset <= 0 {
    return false
  }
  let probe = offset - 1
  for (s, e) in gaps {
    if s <= probe && probe < e {
      return true
    }
  }
  false
}

///|
/// `offset` 的前一字节是否被 **FILLER** 覆盖。
///
/// 这一位很关键：`HOLES` 里的字节分两种 —— **FILLER 区**（布局层真的推进了
/// 游标、只是没有可解码字段承载）与 **slack**（为了对齐而跳过的字节）。两者
/// 都是「没有字段覆盖的存储」，但对 SYNC 标注的含义相反：FILLER 是**真存储**，
/// 基本项紧贴在它后面 ⇒ 本来就是对齐的。
fn r14_filler_covers(layout : RecordLayout, probe : Int32) -> Bool {
  for f in layout.all_fields {
    if f.name == "FILLER" && !f.is_group {
      let s = f.offset
      if s <= probe && probe < s + f.total_length {
        return true
      }
    }
  }
  false
}

///|
/// L1/L2 的**不变量**（不是逐例文案）：每一行 `[SYNC: aligned to m-byte
/// boundary …]` 的括号内容必须与 `HOLES`（`layout_static_gaps`）同源 ——
/// 本项起点前一字节是洞、且那个洞不是 FILLER 区 ⇔ 说「slack bytes precede
/// this item」，否则 ⇔ 说「already aligned」。
///
/// 这条不变量对 L1 与 L2 同时成立：旧实现两种形态各错一次（视图覆盖被当成
/// 真存储 / 组级 OCCURS 的后续元素不在 `all_fields` 里），但判据只有一个。
test "review14(L1/L2): SYNC 标注与 HOLES 同源（跨形态不变量）" {
  let cases : Array[String] = [
    // L1：前一字节只被视图覆盖 ⇒ 是 slack
    "01  R.\n    05  A   PIC X(3).\n    05  V   REDEFINES A PIC X(4).\n    05  C   PIC S9(4) COMP SYNC.\n",
    // L2：组级 OCCURS 的第二个元素 ⇒ 前一字节被 A(2) 覆盖 ⇒ already aligned
     "01  R.\n    05  T   OCCURS 2 TIMES.\n        10  A   PIC S9(4) COMP.\n        10  B   PIC S9(4) COMP SYNC.\n",
    // L3 形态：组级 OCCURS 里 1 字节 A + 2 字节 B ⇒ 每个元素的 B 前都有 1 字节 slack
     "01  R.\n    05  T   OCCURS 3 TIMES.\n        10  A   PIC X(1).\n        10  B   PIC S9(4) COMP SYNC.\n",
    // FILLER 覆盖前一字节 ⇒ 是 FILLER 区（真存储）而不是 slack ⇒ already aligned
     "01  R.\n    05  A   PIC X(1).\n    05  FILLER PIC X(1).\n    05  B   PIC S9(4) COMP SYNC.\n",
    // 起点 0 ⇒ 没有前一字节可插 slack
     "01  R.\n    05  B   PIC S9(4) COMP SYNC.\n",
    // 普通真 slack
     "01  R.\n    05  A   PIC X(1).\n    05  B   PIC S9(4) COMP SYNC.\n",
  ]
  for src in cases {
    let layout = r14_layout(src)
    let report = render_layout(layout)
    let gaps = layout_static_gaps(layout)
    for f in layout.fields {
      if !f.is_synced {
        continue
      }
      let line = r14_line_of(report, f.path)
      if !line.contains("aligned to") {
        // 「REDEFINES view, no slack inserted」/「no effect for this USAGE」
        // 两类不属于同一判据，这里只校验真正被对齐的项。
        continue
      }
      let expect_slack = r14_hole_before(gaps, f.offset) &&
        !r14_filler_covers(layout, f.offset - 1)
      let says_slack = line.contains("slack bytes precede this item")
      inspect(says_slack, content=expect_slack.to_string())
    }
  }
}

///|
/// L1：`SYNC` 逐行标注说「already aligned」，而同一份报告有 `HOLES: 1`。
///
/// ```
/// 01  R.
///     05  A   PIC X(3).
///     05  V   REDEFINES A PIC X(4).
///     05  C   PIC S9(4) COMP SYNC.
/// ```
///
/// C@4 之前那一字节 [3,4) **只被视图 V 覆盖**（A 到 3 就结束了），视图不分配
/// 存储，所以布局层在 3 处插了 1 字节 slack 把游标推到 4 —— 报告自己的 HOLES
/// 就是这么说的。旧文案却说「already aligned at offset 4」。
test "review14(L1): 只被视图覆盖的前一字节是 slack，不是「已经对齐」" {
  let layout = r14_layout(
    "01  R.\n    05  A   PIC X(3).\n    05  V   REDEFINES A PIC X(4).\n    05  C   PIC S9(4) COMP SYNC.\n",
  )
  let report = render_layout(layout)
  // 事实：C@4，slack 就是 [3,4) —— 报告自己已经这么写了。
  inspect(layout.find("R.C").unwrap().offset, content="4")
  let gaps = layout_static_gaps(layout)
  inspect(gaps.length(), content="1")
  inspect(gaps[0].0, content="3")
  inspect(gaps[0].1, content="4")
  inspect(report.contains("HOLES: 1 segment(s), 1 byte(s)"), content="true")
  // 标注必须与 HOLES 同源。
  let line = r14_line_of(report, "R.C")
  assert_true(line.length() > 0)
  inspect(line.contains("slack bytes precede this item"), content="true")
  inspect(line.contains("already aligned"), content="false")
}

///|
/// L2：组级 `OCCURS 2` 的两个元素，一个说「already aligned」、一个说
/// 「slack bytes precede」，而报告零个 HOLES、8 字节全被字段覆盖。
///
/// 两个元素的事实完全相同（A 结束在 2 / 6，B 紧跟在 2 / 6），标注必须一致；
/// 既然零 HOLES，就只能是「already aligned」两次。
test "review14(L2): 组级 OCCURS 的同形态元素不许一个 aligned、一个 slack" {
  let layout = r14_layout(
    "01  R.\n    05  T   OCCURS 2 TIMES.\n        10  A   PIC S9(4) COMP.\n        10  B   PIC S9(4) COMP SYNC.\n",
  )
  let report = render_layout(layout)
  // 事实：零洞、8 字节全被覆盖 —— 一个 slack 字节都没有。
  let gaps = layout_static_gaps(layout)
  inspect(gaps.length(), content="0")
  inspect(report.contains("HOLES:"), content="false")
  inspect(r14_leaf_offset(layout, "R.T.B(1)"), content="2")
  inspect(r14_leaf_offset(layout, "R.T.B(2)"), content="6")
  let b1 = r14_line_of(report, "R.T.B(1)")
  let b2 = r14_line_of(report, "R.T.B(2)")
  assert_true(b1.length() > 0)
  assert_true(b2.length() > 0)
  inspect(b1.contains("already aligned at offset 2"), content="true")
  inspect(b2.contains("already aligned at offset 6"), content="true")
  inspect(b1.contains("slack bytes precede"), content="false")
  inspect(b2.contains("slack bytes precede"), content="false")
}

///|
/// L3：`sync_summary.affected_leaves` 对组级 OCCURS 少报。
///
/// ```
/// 01  R.
///     05  T   OCCURS 3 TIMES.
///         10  A   PIC X(1).
///         10  B   PIC S9(4) COMP SYNC.
/// ```
///
/// 报告有 3 行 SYNC 标注、`HOLES: 3 segment(s)`，NOTE 却说「1 field(s)」。
/// 口径必须是**被逐行标注的那些行**（摊平后的叶子数）。
test "review14(L3): affected_leaves 必须等于逐行标注的条数（组级 OCCURS 3 次 ⇒ 3）" {
  let layout = r14_layout(
    "01  R.\n    05  T   OCCURS 3 TIMES.\n        10  A   PIC X(1).\n        10  B   PIC S9(4) COMP SYNC.\n",
  )
  let report = render_layout(layout)
  let summary = layout.sync_summary()
  let annotated = r14_count_lines(report, "[SYNC: aligned to")
  inspect(annotated, content="3")
  inspect(report.contains("HOLES: 3 segment(s)"), content="true")
  // NOTE 里的数字就是 affected_leaves，二者必须相等，也必须等于逐行标注数。
  inspect(summary.affected_leaves, content="3")
  inspect(
    report.contains("NOTE: 3 field(s) declare SYNC/SYNCHRONIZED"),
    content="true",
  )
  inspect(summary.inert_groups.length(), content="0")
}

///|
/// L3 第二条（inert 与 affected 同一份集合）：组上声明 SYNC，组级 OCCURS 三次，
/// 组内唯一基本项是 COMP。三个叶子都受对齐 —— affected = 3，且这个组**不是**
/// 空声明（旧实现会对它误报 inert，或把 affected 报成 1）。
test "review14(L3): 组级 SYNC 经组级 OCCURS 传达到 3 个叶子 —— affected 3、inert 0" {
  let layout = r14_layout(
    "01  R.\n    05  T   OCCURS 3 TIMES SYNC.\n        10  B   PIC S9(4) COMP.\n",
  )
  let summary = layout.sync_summary()
  inspect(summary.affected_leaves, content="3")
  inspect(summary.inert_groups.length(), content="0")
  inspect(
    r14_count_lines(render_layout(layout), "[SYNC: aligned to"),
    content="3",
  )
}

///|
/// L4：`compile_layout` 的文档注释曾写「后续 01 当作并列拼接（偏移连续）」，
/// 实现（与 IBM）是**隐式重定义**：每个 01 都从 0 开始，记录长度取 max。
///
/// 这条测试锁的是**实现**（文档必须向它靠拢，不是反过来）：
/// 照旧注释改代码会把已经修好的行为改回去。
test "review14(L4): 多个 01 是隐式重定义 —— 都从 0 开始，长度取 max" {
  let layout = r14_layout(
    "01  A.\n    05  X   PIC X(4).\n01  B.\n    05  Y   PIC X(6).\n",
  )
  inspect(layout.byte_length, content="6")
  inspect(layout.find("A.X").unwrap().offset, content="0")
  inspect(layout.find("B.Y").unwrap().offset, content="0")
}

///|
/// L4：`compile_field` 的文档注释曾写 `cursor = max(save, 目标 + 视图跨度)`，
/// 实现是「视图**不推进** cursor」：后续兄弟从目标末端开始，记录末端由独立的
/// 高水位记住。
test "review14(L4): REDEFINES 视图不推进 cursor —— 后续兄弟从目标末端开始" {
  let layout = r14_layout(
    "01  R.\n    05  A   PIC X(4).\n    05  B   REDEFINES A PIC X(6).\n    05  C   PIC X(1).\n",
  )
  inspect(layout.find("R.C").unwrap().offset, content="4")
  inspect(layout.byte_length, content="6")
}

///|
/// L6：TYPE 列固定 16 列时，长 PIC 的 TYPE 串把该行的 NAME 推走。
///
/// 列宽必须是 `max(16, 所有行的 type 显示宽度)`，因此两行的 NAME 落在同一列；
/// 列宽契约的其余部分（offset 6 / length 6 / occurs 6 / 两空格）不变。
test "review14(L6): 长 TYPE 串不许把 NAME 列推走（两行 NAME 同列）" {
  let layout = r14_layout(
    "01  R.\n    05  A   PIC X(3).\n    05  B   PIC S9(10)V9(21) COMP-3.\n",
  )
  let report = render_layout(layout)
  let line_a = r14_line_of(report, "R.A")
  let line_b = r14_line_of(report, "R.B")
  assert_true(line_a.length() > 0)
  assert_true(line_b.length() > 0)
  let col_a = r14_name_col(line_a, "R.A")
  let col_b = r14_name_col(line_b, "R.B")
  inspect(col_a, content=col_b.to_string())
  // 24 = 6 + 2 + 6 + 2 + 6 + 2；35 = len("S9(10)V999999999999999999999 COMP-3")
  // （scale 21 被逐位展开，所以 TYPE 串远长于 16 列下限）。
  inspect(col_b, content="61")
}

///|
/// L6 反向：短 TYPE 布局的 NAME 列**照旧在第 42 列**（TYPE 列宽下限 16），
/// 与 API.md 的逐字符样例一致 —— 修法只能把列宽取 max，不许整体挪列。
test "review14(L6): 短 TYPE 布局 NAME 仍从第 42 列开始（下限 16 不变）" {
  let layout = r14_layout(
    "01  R.\n    05  A   PIC X(3).\n    05  B   PIC S9(7)V99 COMP-3.\n",
  )
  let report = render_layout(layout)
  let line_a = r14_line_of(report, "R.A")
  let line_b = r14_line_of(report, "R.B")
  assert_true(line_a.length() > 0)
  assert_true(line_b.length() > 0)
  inspect(r14_name_col(line_a, "R.A"), content="42")
  inspect(r14_name_col(line_b, "R.B"), content="42")
}

///|
/// L7：`PIC N(2)` 里的 U+1F680（🚀）显示宽度被算成 1，表格数据行比表头/分隔线
/// 多 1 列，第三列右移。
///
/// 逐字符锁整张表：宽字符（非 BMP，East_Asian_Width = W）必须按 2 列排版。
test "review14(L7): 非 BMP 宽字符按 2 列排版（表格逐字符锁定）" {
  let cpy = "01  R.\n    05  A   PIC N(2).\n    05  B   PIC X(1).\n"
  inspect(
    r14_table_of(cpy, [["\u{1F680}", "Z"]]),
    content="A   B\n--  -\n\u{1F680}  Z\n",
  )
  // 同一形态换 BMP 宽字符（中），排版必须逐字符相同（只是字形不同）。
  inspect(
    r14_table_of(cpy, [["\u{4E2D}", "Z"]]),
    content="A   B\n--  -\n\u{4E2D}  Z\n",
  )
}
