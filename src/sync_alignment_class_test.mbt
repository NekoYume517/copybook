// SYNC 对齐族（class-level corpus）：**期望值从 IBM 规范手算，不从实现反推**。
//
// ## 判据（唯一权威；本仓 README / API.md / 注释都曾把这条缺陷写成「已声明的
// 简化」，以它们为判据的审计连答四轮「一致」，所以这里只引规范）
//
// 1. IBM Enterprise COBOL for z/OS 6.4.0「Slack bytes within records」
//    https://www.ibm.com/docs/en/cobol-zos/6.4.0?topic=clause-slack-bytes-within-records
//    · 算法：该项**之前**所有基本项占的字节数（含此前补过的 slack）除以 m 取余
//      r；r != 0 就补 m - r 字节，插在**该项之前**，并计入所属组的长度。
//    · m：二进制项 ≤4 位 -> 2；≥5 位 -> 4；COMP-1 -> 4；COMP-2 -> 8；
//      INDEX / POINTER / PROCEDURE-POINTER / OBJECT REFERENCE -> 4。
//    · 组带 OCCURS 且组内含 SYNC 项：先算「含内部 slack 的组元素长度」，再除以
//      组内**任一基本项要求的最大 m**；余数非 0 就在**每个组元素末尾**补
//      m - r 字节。
//    · 同一页还给了一道完整例题 WORK-RECORD（标准答案：记录 161 字节）。
// 2. Fujitsu COBOL2000「SYNCHRONIZED clause」（表 16 + EXAMPLE 7-29）
//    https://bs2manuals.ts.fujitsu.com/psCOBOL2000V16en/synchronized-clause-cobol-compiler-reference-manual-2022-11-162-22036866.html
//    · BINARY/COMP/COMP-5 1-4 位 -> HW(2)，≥5 位 -> W(4)；COMP-1 -> W(4)；
//      COMP-2 -> DW(8)；
//    · **DISPLAY / COMP-3（PACKED-DECIMAL）上的 SYNC 当注释**：边界是 1 字节，
//      即不产生任何 slack；
//    · **组级 SYNC 对其下 COMP / COMP-1 / COMP-2 生效**（等价于逐项声明）；
//    · **REDEFINES 视图的对齐由程序员负责**（编译器不替视图补 slack）。
//
// ## 家族定义
//
// 一个「用例」= 一份 copybook + 一组 (字段绝对偏移, 字段宽度, 记录长度) 期望。
// 期望值的唯一来源是上面两条规范的算式：
//
//     m      = f(USAGE, PIC 里数字位的**总个数**)       ← 见 A 的表
//     r      = 该项之前已占字节数 mod m
//     slack  = 0 (r == 0) / m - r (r != 0)
//     offset = 该项之前已占字节数 + slack
//
// 本篇覆盖 12 个维度，**12 条 test 块 / 39 个用例**（每个维度一条）：
//
//   A 边界表：S9(1/4/5/9/10/18) COMP SYNC         1 条 / 6 用例
//   B 小数位参与判位（总位数 vs 整数位）          1 条 / 3 用例
//   C 前置长度 0..8 扫描，m=4                     1 条 / 9 用例
//   D 前置长度 0..8 扫描，m=2                     1 条 / 9 用例
//   E COMP-1(m=4)                                 1 条 / 1 用例
//   F COMP-2(m=8)                                 1 条 / 1 用例
//   G COMP-3 / DISPLAY 上 SYNC 无效               1 条 / 3 用例
//   H 组级 SYNC 向下继承                          1 条 / 2 用例
//   I 组 OCCURS + 组内 SYNC（最大 m / 尾部 slack / 相位）
//                                                 1 条 / 1 用例
//   J REDEFINES 视图不被对齐                      1 条 / 2 用例
//   K 无 SYNC 的布局逐字节不变                    1 条 / 1 用例
//   L IBM WORK-RECORD 例题                        1 条 / 1 用例
//
// （A/B/C/D/E/F/G/H/I/J/K/L 各一条 test 块 = 12 条。）
//
// ## 两个已经踩到的坑（期望值按规范算，别照抄实现）
//
// 1. 判 1-4 / ≥5 位要用 **PIC 里数字位的总个数**（小数位算在内），不是整数位：
//    `PIC S9(4)V99` 是 **6 位** -> m=4。整数位只有 4，按整数位判会错成 m=2，
//    于是 COMP-PAY 落在 @2 而不是 @4、记录长度 121 而不是 161（L 会当场变红）。
//    本仓 `PicClause.digits` 是整数位、`storage_digits` 是总位数 —— 两者的差
//    正是这条判据的着力点。
// 2. **边界不是存储宽度**：10-18 位 COMP 存 8 字节，但对齐边界仍是 **4**。
//    把 `comp_byte_width` 的 2/4/8 直接当边界，会让 5 位以上的字段被推到 8 的
//    倍数上，记录里第一处 slack 从 0..3 变成 4..7，之后每个偏移整体平移。
//    A 的 n=10 / n=18 两行（边界 4、宽度 8）就是为此设的。
//
// ## 一个**在规范下不可达**的分支（如实记下，不假装覆盖）
//
// `layout.mbt` 里叶子自带 OCCURS + SYNC 时会把步长向上取整到 m 的倍数。按
// 规范 m ∈ {2,4}（COMP 的宽度只有 2/4/8），而 m=4 只在总位数 ≥5 时出现
// （此时宽度是 4 或 8），m=2 只在总位数 ≤4 时出现（宽度恒 2）—— 于是
// `width mod m` 恒为 0，那个取整永远不生效。本篇不造假用例去点它。

///|
/// copybook 源文本 -> 布局。族内所有样例都走这条路径（词法 + 语法 + 布局），
/// 判据锚在**源文本到偏移**的整段上，不手搓 FieldSpec。
fn sac_layout(cb : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(cb))
}

///|
/// 「前置 N 字节 + 一个带 SYNC 的基本项」的最小形态：
///
/// ```cobol
/// 01  R.
///     05  P  PIC X(N).
///     05  F  <field> SYNC.
/// ```
///
/// 前置字段选 `PIC X` —— DISPLAY 字符项不参与对齐（m 视为 1），所以光标
/// 恰好停在 N，r = N mod m 就是被扫描的那个余数。
fn sac_prefixed(prefix_len : Int32, field : String) -> String {
  let head = if prefix_len == 0 {
    ""
  } else {
    "    05  P  PIC X(\{prefix_len}).\n"
  }
  "01  R.\n\{head}    05  F  \{field} SYNC.\n"
}

///|
/// 按**摊平后的**叶子路径取字段（带下标：`R.T.V(2)`）。
///
/// 不能用 `RecordLayout::find`：它只在 `all_fields` 上找，而 `all_fields` 里
/// 留的是摊平**之前**的条目（`05 T OCCURS 3.` 下的 `10 V.` 只有一条 `R.T.V`、
/// 没有下标），带下标的路径只存在于 `fields`（数据面权威）。取不到就显式
/// 报错 —— 返回 `None` 再 `unwrap()` 只会得到一句「Error」，看不出是哪一行。
fn sac_leaf(
  layout : RecordLayout,
  path : String,
) -> FieldLayout raise ParseError {
  for f in layout.fields {
    if f.path.to_lower() == path.to_lower() {
      return f
    }
  }
  raise InvalidLayout("\{layout.name}: no flattened leaf path '\{path}'")
}

///|
test "SYNC A: m 跟 PIC 的数字位总数走，不跟存储宽度走（S9(1)..S9(18) COMP）" {
  // 六个档位共用同一个骨架，前置字段固定 1 字节：
  //   01  R.  05  P  PIC X(1).  05  F  PIC S9(n) COMP SYNC.
  //
  // 规范算式（n = PIC 里数字位的总个数；本表全是纯整数，storage_digits == n）：
  //   m     = 2 (n<=4) / 4 (n>=5)                     IBM 算法第 2 条
  //   r     = 1 mod m                                 前置字段只占 1 字节
  //   slack = 0 (r==0) / m-r (r!=0)                   六个档位 r 都等于 1
  //   off   = 1 + slack
  //   width = 2 (n<=4) / 4 (5<=n<=9) / 8 (n>=10)      存储宽度，**不是** m
  //   len   = off + width
  //
  //   n  | m | r | slack | off | width | len
  //   1  | 2 | 1 |   1   |  2  |   2   |  4
  //   4  | 2 | 1 |   1   |  2  |   2   |  4     <- 1-4 位的上沿，仍 m=2
  //   5  | 4 | 1 |   3   |  4  |   4   |  8     <- ≥5 位的下沿，跳到 m=4
  //   9  | 4 | 1 |   3   |  4  |   4   |  8     <- 4 字节宽的上沿
  //   10 | 4 | 1 |   3   |  4  |   8   | 12     <- 边界 4 而宽度 8：两版实现在此分叉
  //   18 | 4 | 1 |   3   |  4  |   8   | 12
  let pics : Array[String] = [
    "S9(1)", "S9(4)", "S9(5)", "S9(9)", "S9(10)", "S9(18)",
  ]
  let want_off : Array[Int32] = [2, 2, 4, 4, 4, 4]
  let want_width : Array[Int32] = [2, 2, 4, 4, 8, 8]
  let want_len : Array[Int32] = [4, 4, 8, 8, 12, 12]
  let mut i = 0
  while i < pics.length() {
    let layout = sac_layout(sac_prefixed(1, "PIC \{pics[i]} COMP"))
    let f = layout.find("R.F").unwrap()
    assert_eq(f.offset, want_off[i])
    assert_eq(f.byte_length, want_width[i])
    assert_eq(layout.byte_length, want_len[i])
    i = i + 1
  }
}

///|
test "SYNC B: 小数位参与判位 —— 总位数 5 位即 m=4，不是整数位 3/4 位" {
  // 三个档位，前置字段都是 1 字节，所以 r = 1、slack = m-1：
  //
  //   PIC          | digits | scale | storage_digits | m | slack | off | width | len
  //   S9(3)V9(2)   |   3    |   2   |       5        | 4 |   3   |  4  |   4   |  8
  //   S9(2)V99     |   2    |   2   |       4        | 2 |   1   |  2  |   2   |  4
  //   S9(4)V9      |   4    |   1   |       5        | 4 |   3   |  4  |   4   |  8
  //
  // 判据是 storage_digits（数字位总个数）：
  //   · S9(3)V9(2)：3+2 = 5 >= 5 -> m=4。若按整数位 digits=3 判 -> m=2 -> off 2（红）。
  //   · S9(2)V99  ：2+2 = 4 <= 4 -> m=2。整数位与总位数同侧，两版实现一致。
  //   · S9(4)V9   ：4+1 = 5 >= 5 -> m=4。整数位正好是 4（错误实现的边界值），
  //                 按 digits 判会落成 m=2 -> off 2（红）—— 从另一侧压同一个洞。
  // width 由 comp_byte_width(总位数) 决定：5 位 -> 4 字节，4 位 -> 2 字节。
  let pics : Array[String] = ["S9(3)V9(2)", "S9(2)V99", "S9(4)V9"]
  let want_off : Array[Int32] = [4, 2, 4]
  let want_width : Array[Int32] = [4, 2, 4]
  let want_len : Array[Int32] = [8, 4, 8]
  let mut i = 0
  while i < pics.length() {
    let layout = sac_layout(sac_prefixed(1, "PIC \{pics[i]} COMP"))
    let f = layout.find("R.F").unwrap()
    assert_eq(f.offset, want_off[i])
    assert_eq(f.byte_length, want_width[i])
    assert_eq(layout.byte_length, want_len[i])
    i = i + 1
  }
}

///|
test "SYNC C: 前置 0..8 字节扫描，m=4（slack = (4 - p mod 4) mod 4）" {
  // S9(5) COMP：总位数 5 -> m=4；宽度 4。前置字段长度 p 逐一扫 0..8：
  //
  //   p | p mod 4 | slack | off(F) | len
  //   0 |    0    |   0   |   0    |  4
  //   1 |    1    |   3   |   4    |  8
  //   2 |    2    |   2   |   4    |  8
  //   3 |    3    |   1   |   4    |  8
  //   4 |    0    |   0   |   4    |  8     <- 已对齐：零 slack，但偏移不因此变小
  //   5 |    1    |   3   |   8    | 12
  //   6 |    2    |   2   |   8    | 12
  //   7 |    3    |   1   |   8    | 12
  //   8 |    0    |   0   |   8    | 12
  //
  // 即 off(F) = ceil(p/4)*4，len = off + 4。覆盖 r=0（p=0,4,8）与 r!=0（其余）。
  let want_off : Array[Int32] = [0, 4, 4, 4, 4, 8, 8, 8, 8]
  let want_len : Array[Int32] = [4, 8, 8, 8, 8, 12, 12, 12, 12]
  let mut p = 0
  while p <= 8 {
    let layout = sac_layout(sac_prefixed(p, "PIC S9(5) COMP"))
    let f = layout.find("R.F").unwrap()
    assert_eq(f.offset, want_off[p])
    assert_eq(layout.byte_length, want_len[p])
    p = p + 1
  }
}

///|
test "SYNC D: 前置 0..8 字节扫描，m=2（slack = (2 - p mod 2) mod 2）" {
  // S9(4) COMP：总位数 4 -> m=2；宽度 2。前置长度 p 扫 0..8：
  //
  //   p | p mod 2 | slack | off(F) | len
  //   0 |    0    |   0   |   0    |  2
  //   1 |    1    |   1   |   2    |  4
  //   2 |    0    |   0   |   2    |  4
  //   3 |    1    |   1   |   4    |  6
  //   4 |    0    |   0   |   4    |  6
  //   5 |    1    |   1   |   6    |  8
  //   6 |    0    |   0   |   6    |  8
  //   7 |    1    |   1   |   8    | 10
  //   8 |    0    |   0   |   8    | 10
  //
  // 即 off(F) = ceil(p/2)*2 = p + (p mod 2)，len = off + 2。
  let want_off : Array[Int32] = [0, 2, 2, 4, 4, 6, 6, 8, 8]
  let want_len : Array[Int32] = [2, 4, 4, 6, 6, 8, 8, 10, 10]
  let mut p = 0
  while p <= 8 {
    let layout = sac_layout(sac_prefixed(p, "PIC S9(4) COMP"))
    let f = layout.find("R.F").unwrap()
    assert_eq(f.offset, want_off[p])
    assert_eq(layout.byte_length, want_len[p])
    p = p + 1
  }
}

///|
test "SYNC E: COMP-1 对齐到全字边界 m=4" {
  // 规范：COMP-1 -> m = 4（IBM 算法 m 表第 3 项 / Fujitsu 表 16 的 W）。
  // 前置 1 字节：r = 1 mod 4 = 1 -> slack = 3 -> F@4；COMP-1 宽度 4 -> len = 8。
  // 反例：把 COMP-1 判成 m=8 会得到 F@8、len 16。
  let layout = sac_layout(sac_prefixed(1, "COMP-1"))
  let f = layout.find("R.F").unwrap()
  assert_eq(f.byte_length, 4)
  assert_eq(f.offset, 4)
  inspect(layout.byte_length, content="8")
}

///|
test "SYNC F: COMP-2 对齐到双字边界 m=8" {
  // 规范：COMP-2 -> m = 8。前置 1 字节：r = 1 mod 8 = 1 -> slack = 7
  // -> F@8；COMP-2 宽度 8 -> len = 16。
  // 反例：把 COMP-2 当 4（或 2）会得到 F@4（len 12）或 F@2（len 10）。
  let layout = sac_layout(sac_prefixed(1, "COMP-2"))
  let f = layout.find("R.F").unwrap()
  assert_eq(f.byte_length, 8)
  assert_eq(f.offset, 8)
  inspect(layout.byte_length, content="16")
}

///|
test "SYNC G: COMP-3 / DISPLAY 上的 SYNC 是注释（m=1，不产生 slack）" {
  // 规范：DISPLAY / PACKED-DECIMAL 的边界是**字节**，即 SYNC 只当注释。
  // 三个用例，前置字段都是 1 字节：
  //
  //   PIC                | m | off | width | len   （width 由 PIC 公式给，与 SYNC 无关）
  //   S9(7)V99 COMP-3    | 1 |  1  |   5   |  6    ceil((7+2+1)/2) = 5
  //   S9(4) DISPLAY      | 1 |  1  |   4   |  5    zoned：一位一字节
  //   X(3) DISPLAY       | 1 |  1  |   3   |  4
  //
  // 若给 DISPLAY/COMP-3 也判 m=2（把 SYNC 当对齐），三行的 off 都会变 2、len
  // 各多 1 —— 而 IBM 上一律是「声明被接受、布局不变」。
  // 同时断言 `is_synced` 仍为 true：声明被**记录**（警告面要用），但**不影响
  // 偏移**。这两件事必须同时成立，只锁一半等于没锁。
  let fields : Array[String] = ["PIC S9(7)V99 COMP-3", "PIC S9(4)", "PIC X(3)"]
  let want_width : Array[Int32] = [5, 4, 3]
  let want_len : Array[Int32] = [6, 5, 4]
  let mut i = 0
  while i < fields.length() {
    let layout = sac_layout(sac_prefixed(1, fields[i]))
    let f = layout.find("R.F").unwrap()
    assert_true(f.is_synced)
    assert_eq(f.offset, 1)
    assert_eq(f.byte_length, want_width[i])
    assert_eq(layout.byte_length, want_len[i])
    i = i + 1
  }
}

///|
test "SYNC H: 组级 SYNC 向下继承 —— 组内每个 COMP 项各自对齐" {
  // 规范（Fujitsu「组级 SYNC 对其下 COMP/COMP-1/COMP-2 生效」）：
  // `05 G SYNC.` 等价于把 SYNC 写在组内每个基本项上，**不是**把整个组当成
  // 一个对齐单元。样例 1：
  //
  //   01 R.
  //      05 G SYNC.
  //         10 A PIC X(1).
  //         10 B PIC S9(4) COMP.
  //         10 C PIC S9(5) COMP.
  //         10 D PIC X(1).
  //
  //   A: X -> m=1（不参与）          @0，占 1  -> 光标 1
  //   B: m=2，r = 1 mod 2 = 1 -> slack 1  -> @2，宽 2 -> 光标 4
  //   C: m=4，r = 4 mod 4 = 0 -> slack 0  -> @4，宽 4 -> 光标 8
  //   D: X -> m=1                       @8，占 1 -> 光标 9
  //   len(R) = 9                （组外若没有 SYNC，同一份声明是 8 字节）
  let g = sac_layout(
    "01  R.\n    05  G  SYNC.\n        10  A  PIC X(1).\n        10  B  PIC S9(4) COMP.\n        10  C  PIC S9(5) COMP.\n        10  D  PIC X(1).\n",
  )
  assert_eq(g.find("R.G.A").unwrap().offset, 0)
  assert_eq(g.find("R.G.B").unwrap().offset, 2)
  assert_eq(g.find("R.G.C").unwrap().offset, 4)
  assert_eq(g.find("R.G.D").unwrap().offset, 8)
  inspect(g.byte_length, content="9")
  // 「继承到每个基本项」本身也要锁：标志为 false 时上面那些偏移在别的
  // 实现里也能凑对（例如组上 SYNC 被本地实现成「整组对齐」）。
  assert_true(g.find("R.G.A").unwrap().is_synced)
  assert_true(g.find("R.G.B").unwrap().is_synced)
  assert_true(g.find("R.G.C").unwrap().is_synced)
  assert_true(g.find("R.G.D").unwrap().is_synced)
  // 样例 2：继承要穿过嵌套组（`10 H.` 本身没有 PIC）。
  //   A: X(1) @0 -> 光标 1；B: m=4，r = 1 mod 4 = 1 -> slack 3 -> @4，宽 4
  //   -> len = 8。
  let nested = sac_layout(
    "01  R.\n    05  G  SYNC.\n        10  H.\n            15  A  PIC X(1).\n            15  B  PIC S9(5) COMP.\n",
  )
  assert_eq(nested.find("R.G.H.A").unwrap().offset, 0)
  assert_eq(nested.find("R.G.H.B").unwrap().offset, 4)
  inspect(nested.byte_length, content="8")
}

///|
test "SYNC I: 组 OCCURS 含 SYNC —— 元素长度取整到组内最大 m，相位逐元素一致" {
  // IBM「Slack bytes within records」最后一段（组带 OCCURS 且含 SYNC）：
  //   1) 先算**含内部 slack** 的组元素长度 inner；
  //   2) inner 除以组内任一基本项要求的**最大 m**；余数非 0 就在**每个元素末尾**
  //      补 m - r；
  //   3) 于是第 2..n 个元素与第 1 个元素**相位相同**。
  //
  //   01  R.
  //       05  P  PIC X(2).
  //       05  T  OCCURS 3 TIMES.
  //           10  K  PIC X(1).
  //           10  V  PIC S9(5) COMP SYNC.
  //           10  N  PIC X(4).
  //
  // 元素 1（组基址 2）：
  //   K: X -> m=1                    rel 0    @2     占 1 -> 光标 3
  //   V: m=4，r = 3 mod 4 = 3 -> slack 1     @4..7  rel 2..5
  //   N: X(4)                                @8..11 rel 6..9 -> 光标 12
  //   inner = 12 - 2 = 10；组内最大 m = 4；10 mod 4 = 2 -> 元素尾部补 2 -> inner 12
  //   total = 12 x 3 = 36；len(R) = 2 + 36 = 38
  //
  // 三个元素基址 = 2 / 14 / 26（相邻差 12，不是 10）。少补那 2 字节的后果：
  // 记录只剩 32 字节，且第 2 个元素的 V 落在 @16（相对基址 rel 4），与第 1 个
  // 的 rel 2 相位不同 —— 「每个元素同相位」正是靠这段尾部 slack 成立的。
  let layout = sac_layout(
    "01  R.\n    05  P  PIC X(2).\n    05  T  OCCURS 3 TIMES.\n        10  K  PIC X(1).\n        10  V  PIC S9(5) COMP SYNC.\n        10  N  PIC X(4).\n",
  )
  let t = layout.find("R.T").unwrap()
  assert_eq(t.byte_length, 12)
  assert_eq(t.occurs, 3)
  assert_eq(t.total_length, 36)
  inspect(layout.byte_length, content="38")
  // 逐元素绝对偏移（rel 恒定 => 相位一致）
  assert_eq(sac_leaf(layout, "R.T.K(1)").offset, 2)
  assert_eq(sac_leaf(layout, "R.T.V(1)").offset, 4)
  assert_eq(sac_leaf(layout, "R.T.N(1)").offset, 8)
  assert_eq(sac_leaf(layout, "R.T.K(2)").offset, 14)
  assert_eq(sac_leaf(layout, "R.T.V(2)").offset, 16)
  assert_eq(sac_leaf(layout, "R.T.N(2)").offset, 20)
  assert_eq(sac_leaf(layout, "R.T.K(3)").offset, 26)
  assert_eq(sac_leaf(layout, "R.T.V(3)").offset, 28)
  assert_eq(sac_leaf(layout, "R.T.N(3)").offset, 32)
  // 相位：每个元素的 V 都落在 4 的倍数上，且相对元素基址恒为 rel 2。
  let mut k = 1
  while k <= 3 {
    let v = sac_leaf(layout, "R.T.V(\{k})")
    let base = sac_leaf(layout, "R.T.K(\{k})").offset
    assert_eq(v.offset % 4, 0)
    assert_eq(v.offset - base, 2)
    k = k + 1
  }
}

///|
test "SYNC J: REDEFINES 视图不被对齐 —— 视图必须落在目标偏移上" {
  // 规范（IBM 第 7 条 / Fujitsu「REDEFINES 视图由程序员保证对齐」）：视图
  // 重新描述的是**目标那一段存储**，编译器不替它补 slack；否则两段本该重叠
  // 的字节就被错开，视图读的是目标之外的数据。
  //
  // 用例 1：目标 A 在奇偏移 1 上，视图是 m=4 的 COMP —— 若按 SYNC 对齐，
  // 视图会被推到 @4；规范答案是留在 @1。
  //   01 R. 05 P PIC X(1). 05 A PIC X(6). 05 B REDEFINES A PIC S9(5) COMP SYNC.
  //   P@0；A@1..6；B@1（宽 4，落在 A 的跨度内）-> len(R) = 7
  // 用例 2：目标在 @1，视图 m=2 —— 若对齐会被推到 @2；答案仍是 @1。
  //   01 R. 05 P PIC X(1). 05 A PIC X(3). 05 B REDEFINES A PIC S9(4) COMP SYNC.
  //   P@0；A@1..3；B@1（宽 2）-> len(R) = 4
  let view4 = sac_layout(
    "01  R.\n    05  P  PIC X(1).\n    05  A  PIC X(6).\n    05  B  REDEFINES A PIC S9(5) COMP SYNC.\n",
  )
  let b = view4.find("R.B").unwrap()
  assert_true(b.is_redefining)
  // 声明被记录（警告面要报「这一处 SYNC 不产生 slack」），但偏移不动。
  assert_true(b.is_synced)
  assert_eq(b.offset, 1)
  assert_eq(b.byte_length, 4)
  inspect(view4.byte_length, content="7")
  let view2 = sac_layout(
    "01  R.\n    05  P  PIC X(1).\n    05  A  PIC X(3).\n    05  B  REDEFINES A PIC S9(4) COMP SYNC.\n",
  )
  let b2 = view2.find("R.B").unwrap()
  assert_true(b2.is_redefining)
  assert_eq(b2.offset, 1)
  assert_eq(view2.byte_length, 4)
}

///|
test "SYNC K: 没有 SYNC 的 copybook 布局逐字节不变（X / zoned / COMP-3 组合）" {
  // 反向判据：把对齐「无条件」接进来（丢掉 is_synced 检查）时，这张表就是
  // 第一道防线 —— 每个偏移必须等于前缀简单累加：
  //
  //   01  PLAIN.
  //       05  A  PIC X(3).              3        A@0  -> 光标 3
  //       05  B  PIC 9(5).      zoned  5        B@3  -> 光标 8
  //       05  C  PIC S9(7)V99 COMP-3    5        C@8  -> 光标 13  ceil((7+2+1)/2)
  //       05  D  PIC X(2).              2        D@13 -> 光标 15
  //       05  E  PIC S9(4) COMP.        2        E@15 -> 光标 17
  //   len(PLAIN) = 17，且没有任何一处 slack。
  //   若 E 被错误地对齐（m=2），E 会从 15 变成 16、len 变成 18。
  let layout = sac_layout(
    "01  PLAIN.\n    05  A  PIC X(3).\n    05  B  PIC 9(5).\n    05  C  PIC S9(7)V99 COMP-3.\n    05  D  PIC X(2).\n    05  E  PIC S9(4) COMP.\n",
  )
  assert_eq(layout.find("PLAIN.A").unwrap().offset, 0)
  assert_eq(layout.find("PLAIN.B").unwrap().offset, 3)
  assert_eq(layout.find("PLAIN.C").unwrap().offset, 8)
  assert_eq(layout.find("PLAIN.D").unwrap().offset, 13)
  assert_eq(layout.find("PLAIN.E").unwrap().offset, 15)
  inspect(layout.byte_length, content="17")
  // 三个面一起锁：字段标志、受影响的叶子数、报告文本。
  assert_false(layout.find("PLAIN.E").unwrap().is_synced)
  assert_eq(layout.sync_summary().affected_leaves, 0)
  assert_false(render_layout(layout).contains("SYNC"))
}

///|
test "SYNC L: IBM WORK-RECORD 例题 —— 记录 161 字节，逐字段偏移与规范一致" {
  // **别人给的标准答案**（IBM「Slack bytes within records」页内的完整例题）：
  //
  //   01  WORK-RECORD.
  //       05  WORK-CODE                 PICTURE X.
  //       05  COMP-TABLE OCCURS 10 TIMES.
  //           10  COMP-TYPE             PICTURE X.
  //           10  COMP-PAY              PICTURE S9(4)V99 COMP SYNC.
  //           10  COMP-HOURS            PICTURE S9(3) COMP SYNC.
  //           10  COMP-NAME             PICTURE X(5).
  //
  // 规范手算（元素 1 的基址 = 1，WORK-CODE 占 1 字节）：
  //   COMP-TYPE : X -> m=1                        rel 0    @1     -> 光标 2
  //   COMP-PAY  : 总位数 4+2 = **6** >= 5 -> m=4
  //               r = 2 mod 4 = 2 -> slack 2               @4..7  rel 3..6 -> 光标 8
  //   COMP-HOURS: 总位数 3 <= 4 -> m=2
  //               r = 8 mod 2 = 0 -> slack 0               @8..9  rel 7..8 -> 光标 10
  //   COMP-NAME : X(5)                             rel 9..13 @10..14 -> 光标 15
  //   inner = 15 - 1 = 14；组内最大 m = max(4, 2) = 4；14 mod 4 = 2
  //   -> 每个元素末尾补 2 -> inner = 16
  //   total(COMP-TABLE) = 16 x 10 = 160；len(WORK-RECORD) = 1 + 160 = **161**
  //
  // 三个必须同时成立的判定点：
  //   · 161 本身（少一层 slack 就是 121 或 141 之类）；
  //   · 元素 1 的绝对偏移 1 / 4 / 8 / 10（第一个 slack 在 @2 与 @3）；
  //   · 第 2 个元素基址 1 + 16 = 17（相位与第 1 个相同），第 10 个元素基址
  //     1 + 9*16 = 145。
  //
  // 若 COMP-PAY 按**整数位** 4 判成 m=2：COMP-PAY@2、COMP-HOURS@6、COMP-NAME@8、
  // inner = 12、total = 120、记录 121 —— 红。
  // 若 COMP 的边界按**存储宽度**判（6 位 -> 8）：COMP-PAY 被推到 @8，
  // 记录更长且 COMP-PAY 偏移 8 != 4 —— 红。
  let layout = sac_layout(
    "01  WORK-RECORD.\n" +
    "    05  WORK-CODE                 PICTURE X.\n" +
    "    05  COMP-TABLE OCCURS 10 TIMES.\n" +
    "        10  COMP-TYPE             PICTURE X.\n" +
    "        10  COMP-PAY              PICTURE S9(4)V99 COMP SYNC.\n" +
    "        10  COMP-HOURS            PICTURE S9(3) COMP SYNC.\n" +
    "        10  COMP-NAME             PICTURE X(5).\n",
  )
  inspect(layout.byte_length, content="161")
  assert_eq(layout.find("WORK-RECORD.WORK-CODE").unwrap().offset, 0)
  assert_eq(sac_leaf(layout, "WORK-RECORD.COMP-TABLE.COMP-TYPE(1)").offset, 1)
  assert_eq(sac_leaf(layout, "WORK-RECORD.COMP-TABLE.COMP-PAY(1)").offset, 4)
  assert_eq(sac_leaf(layout, "WORK-RECORD.COMP-TABLE.COMP-HOURS(1)").offset, 8)
  assert_eq(sac_leaf(layout, "WORK-RECORD.COMP-TABLE.COMP-NAME(1)").offset, 10)
  assert_eq(sac_leaf(layout, "WORK-RECORD.COMP-TABLE.COMP-TYPE(2)").offset, 17)
  // 组几何：单元素 16（含尾部 slack 2）、10 次、总 160。
  let table = layout.find("WORK-RECORD.COMP-TABLE").unwrap()
  assert_eq(table.byte_length, 16)
  assert_eq(table.occurs, 10)
  assert_eq(table.total_length, 160)
  // 字段宽度必须与 PIC 公式一致（14 + 2 slack + 1 = 16 的另一次核对）：
  //   1 + 4 + 2 + 5 = 12 内容字节 + 2 内部 slack + 2 尾部 slack = 16
  assert_eq(
    sac_leaf(layout, "WORK-RECORD.COMP-TABLE.COMP-TYPE(1)").byte_length,
    1,
  )
  assert_eq(
    sac_leaf(layout, "WORK-RECORD.COMP-TABLE.COMP-PAY(1)").byte_length,
    4,
  )
  assert_eq(
    sac_leaf(layout, "WORK-RECORD.COMP-TABLE.COMP-HOURS(1)").byte_length,
    2,
  )
  assert_eq(
    sac_leaf(layout, "WORK-RECORD.COMP-TABLE.COMP-NAME(1)").byte_length,
    5,
  )
  // 最后一个元素：基址 145，V@148（4 的倍数）、N@154，尾部 slack 在 159..160。
  assert_eq(sac_leaf(layout, "WORK-RECORD.COMP-TABLE.COMP-PAY(10)").offset, 148)
  assert_eq(
    sac_leaf(layout, "WORK-RECORD.COMP-TABLE.COMP-HOURS(10)").offset,
    152,
  )
  assert_eq(
    sac_leaf(layout, "WORK-RECORD.COMP-TABLE.COMP-NAME(10)").offset,
    154,
  )
}

///|
test "Fujitsu EXAMPLE 7-29：G@0 / H@8 / 记录 12（A、B 各 12 字节）" {
  // 期望值来自 Fujitsu COBOL2000 手册原句（本文件头引用的第二份规范）：
  // 「H is aligned on fullword boundary; H is therefore preceded by 3 slack
  //  bytes. As data item A as a whole occupies 12 bytes, data item B must
  //  also occupy 12 bytes.」
  // README 曾声明这道外部例题「已由本文件锁定」，但此前本文件并无该用例
  // （2026-12-09 复审补上，让声明属实）。
  let layout = compile_layout(
    parse_copybook(
      "01 RECORD.\n  02 A.\n    03 G PIC X(5).\n    03 H PIC S9(9) SYNC USAGE BINARY.\n  02 B REDEFINES A.\n    03 I PIC X(12).\n",
    ),
  )
  assert_eq(layout.byte_length, 12)
  assert_eq(sac_leaf(layout, "RECORD.A.G").offset, 0)
  assert_eq(sac_leaf(layout, "RECORD.A.G").byte_length, 5)
  assert_eq(sac_leaf(layout, "RECORD.A.H").offset, 8)
  assert_eq(sac_leaf(layout, "RECORD.A.H").byte_length, 4)
  assert_eq(sac_leaf(layout, "RECORD.B.I").offset, 0)
  assert_eq(sac_leaf(layout, "RECORD.B.I").byte_length, 12)
}
