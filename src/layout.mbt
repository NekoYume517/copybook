// 字节布局计算 —— 把 copybook 语法树编译成带绝对偏移的字段表
//
// ## 这一层为什么最容易错
//
// COBOL 记录的"长度"不是各字段 PIC 长度之和。有四个独立机制在改写偏移：
//
//   1. **层级号（01..49）**：数字越小层级越高。一个层级更低的项出现时，
//      当前组**闭合**，父组继续往后排。常见 bug：把 05 之后出现的 01 当成兄弟。
//
//   2. **REDEFINES**：被重定义的字段**从目标字段的起始偏移重新开始**，
//      并且**不推进**记录游标。等价于 C 的 `union`。常见 bug：把两块长度相加。
//
//   3. **OCCURS**：组出现 n 次，组内所有子项的偏移是**相对于组第 0 次出现**的。
//      单个元素长度 × n 才是占用空间。常见 bug：只算一次，或把子项偏移乘以 n。
//
//   4. **SYNC 对齐**：本实现按 IBM 规则在声明了 SYNC 的基本项前插入
//      slack 字节，并计入所属组/记录长度（详见 sync_alignment_boundary）。
//
// ## 长度公式的统一表达
//
// 所有数值类的字节数都能写成同一个式子，见 `pic_byte_length`：
//
//   Display 文本类（X/A）：       digits
//   Display 国家字符（N）：       digits * 2
//   Display 数值（zoned）：       digits + scale        （符号覆盖末位，不加字节）
//   COMP 二进制：                 <=4 → 2, <=9 → 4, <=18 → 8
//   COMP-3 打包：                 ceil((digits + scale + 1) / 2)
//   SIGN SEPARATE：               +1（只对 Display 数值类）
//
// `9(n)` 的 zoned 长度是 n 而不是 ceil(n/2)，因为**每位占一个完整字节**：
// 每字节低半字节是数字，高半字节是 0xF（未符号化）或符号（末字节）。

///|
/// 单个字段的布局结果。
///
/// `offset` 是**绝对**偏移（记录起点为 0），已经包含所有外层 OCCURS 的基址与
/// 所有外层组的起始位置。`byte_length` 是**单个元素**的长度（不含 OCCURS）；
/// `total_length == byte_length * occurs`。
/// `compile_layout` 返回的叶子项已展开为 `PATH(i)` 且 `occurs == 1`；
/// 记录编解码 API 也兼容调用方手工构造的 `occurs > 1` 叶子项。
///
/// 组项（中间层）也有 FieldLayout：`byte_length` 是组**单次出现**的总长，
/// 但它的 `pic` 是合成的（见 `group_pic`），这样 `render_layout` 与
/// `decode` 都能统一按 `pic.usage == Display && category == Alphanumeric` 处理。
pub(all) struct FieldLayout {
  name : String
  path : String
  offset : Int32
  byte_length : Int32
  occurs : Int32
  total_length : Int32
  pic : PicClause
  level : Int32
  redefine_group : Int32
  /// 自身声明了 REDEFINES（是重定义**视图**）。目标字段虽然也拿到非零
  /// `redefine_group`（与视图共享 id），但它是字节的原主，`false`。
  /// decode/encode 的「主视图优先、视图失败置 Null」判定用它，而不是
  /// `redefine_group == 0`——后者会把 REDEFINES 的目标也误判成视图。
  ///
  /// **会向下继承**：重定义组里的下属基本项也是 `true`（它们同样与被重定义
  /// 项的字节重叠，decode 需要同样的「失败置 Null」处理）。因此它**不能**
  /// 回答「这一项本身是不是一个视图」—— 那个问题由 `declares_redefines` 答。
  is_redefining : Bool
  /// 本项**自身**是否声明了 REDEFINES 子句（**不**向下继承）。
  ///
  /// 渲染层的 SYNC 标注靠它区分两件事（2026-12-13 第十一轮评审）：
  /// 「这一项是一个视图（起点由被重定义项决定，编译器不补 slack）」与
  /// 「这一项是视图里的普通基本项（照常按 m 补 slack）」。用继承的
  /// `is_redefining` 判会把视图的下属项全印成「视图自身、未插 slack」，
  /// 而实测那些项确实被对齐了 —— 报告与自己的 OFFSET 列自相矛盾。
  declares_redefines : Bool
  /// 该条目是**组项**（无 PIC、长度由子项求和）还是基本项。
  ///
  /// 布局层为了统一处理会给组项合成 `X(n) DISPLAY` 的 PIC，所以单看 `pic`
  /// 分不出「组」与「同宽的字符基本项」。SYNC 诊断要按 IBM 的「basic item」
  /// 口径数（FILLER 是基本项、空组不是），必须保留这个标志（2026-12-04
  /// D1 / D5 修复）。
  is_group : Bool
  /// 该字段声明了 `SYNC` / `SYNCHRONIZED`（NEW-4，2026-11-04 审计）。
  ///
  /// 布局层**已实现** IBM 半字/全字/双字对齐：slack 字节插在本项之前并计入
  /// 所属组长度；组级 OCCURS 含 SYNC 项时，每个元素末尾补到组内最大边界；
  /// 组级声明向下继承到每个基本项。REDEFINES 视图自身不补 slack（起点由
  /// 目标决定，IBM 把这件事交给程序员），DISPLAY / COMP-3 上的 SYNC 没有
  /// 效果（IBM 视为注释）。`sync_summary` 与 `layout` 报告据此描述**实际
  /// 生效**的边界。
  is_synced : Bool
}

///|
/// 整条记录的布局。
///
/// `fields` 只含**叶子**字段（真正承载数据、可以直接解码的项），按 offset 排序。
/// `all_fields` 含中间层，按 offset 稳定排序（同偏移时层级深的在后）。
///
/// **注意**：REDEFINES 的成员在 `fields` 里保留全部成员（同一偏移会有多条），
/// 因为解码时可能想同时看两种视图。`byte_length` 只按"最大并集"累计一次。
pub(all) struct RecordLayout {
  name : String
  byte_length : Int32
  fields : Array[FieldLayout]
  all_fields : Array[FieldLayout]
  /// COMP-1 / COMP-2 的字节解释方式。
  ///
  /// 这是**数据源属性**（同一份 copybook 在不同主机上落盘字节不同），
  /// 不是字段属性，所以挂在 layout 上而不是 `PicClause` 上。
  /// 默认 `Hfp`（IBM z/OS 主机）；GnuCOBOL / Micro Focus 产物用 `Ieee754`。
  float_mode : FloatMode
  /// 编译这份布局所用的原始语法树（2026-12-04 验收修复）。
  ///
  /// `OCCURS ... DEPENDING ON` 的元素个数要到运行期读对象字段才知道：静态
  /// 布局只能给出**上界**，后续字段偏移与记录长度都随实际个数变化。decode /
  /// encode / render 需要按实际 count 重新编译一次布局（`compile_layout_with_counts`），
  /// 所以把原始 spec 留在 RecordLayout 上。手建布局没有来源，留空数组 ——
  /// 行为与旧版一致（静态上界）。
  source_specs : Array[FieldSpec]
  /// `find` 的预存索引（review16 L5，2026-12-14）。
  ///
  /// `find` 是「每条记录 × 每个字段」的公共前缀，旧实现每趟都
  /// `f.path.to_lower()`（每字段一条新 String）、再对每字段
  /// `strip_all_subscripts`（又一次分配）、第 3 步再全扫 `fields`。这里把
  /// 三张表与四组小写串在**编译期**算一次，`find` 的第 1/2/3 步变成 O(1) 查表。
  ///
  /// 手建布局可以替换 `fields` / `all_fields`（`{ ..compiled, fields: [...] }`），
  /// 索引就过期了；`LayoutIndex::is_fresh` 用长度 + 首/中/末原始路径做 O(1)
  /// 新鲜度判据，过期时 `find` 退回逐字段实现（语义与旧版逐字相同）。
  index : LayoutIndex
}

///|
/// `RecordLayout::find` 的预存索引（review16 L5）。
///
/// 只读的加速表：由 `build_layout_index` 在编译期一次建好，`find` 只查不改。
/// 三张 Map 的键都是**小写**字符串（与 `find` 的 `needle` 同一套规范化）。
pub(all) struct LayoutIndex {
  /// 小写完整路径 → `fields` 下标（首次出现）。
  by_path : Map[String, Int32]
  /// 剥掉**全部**尾随下标的小写路径 → 偏移最小的那条 `fields` 下标
  /// （`fields` 按 offset 升序排序，所以「首次插入」就是「偏移最小」）。
  by_stripped : Map[String, Int32]
  /// 小写完整路径 → `all_fields` 下标。
  by_all_path : Map[String, Int32]
  /// 与 `fields` 同序的小写路径 / 小写裸名（第 4 步的扫描不再每次 `to_lower`）。
  fields_lower_path : Array[String]
  fields_lower_name : Array[String]
  /// 与 `all_fields` 同序的小写路径 / 小写裸名。
  all_lower_path : Array[String]
  all_lower_name : Array[String]
  /// **新鲜度指纹**：建索引时两个数组的长度与首/中/末**原始**路径。
  /// 手建布局替换数组后这些值会变（长度先变；同长度时首中末几乎必变），
  /// `find` 据此决定要不要退回逐字段实现。
  fields_len : Int32
  fields_first : String
  fields_mid : String
  fields_last : String
  all_len : Int32
  all_first : String
  all_last : String
}

///|
/// 这份布局里有多少**基本项**受 `SYNC` / `SYNCHRONIZED` 影响 ——
/// **唯一权威**（CB-21-2，2026-11-29 审计）。
///
/// ## 为什么必须收到这里
///
/// 此前的警告数字有两个来源：
///
///   · `render_layout`（`layout` 的 stdout 报告）数 `layout.fields` 里
///     `is_synced` 的**叶子**；
///   · CLI 的 `warn_sync_layout`（`decode` / `encode` / `verify` 的 stderr）
///     在 `cmd/copybook/main.mbt` 里**重新扫 copybook 源文本**数 `SYNC` 关键字。
///
/// 两者只在「一处 SYNC 恰好影响一个叶子」时相等。实跑反例（同一份 copybook
/// 在 `layout` 与 `verify` 上各自报的数字，见 `audit/2026-11-29/sync-counts.txt`）：
///
/// | copybook                            | layout | verify |
/// |---|---|------|
/// | `05 M SYNC.` + 2 个孩子              | 2 | 1 |
/// | `05 M1 SYNC.` + `05 M2 SYNC.`        | 3 | 2 |
/// | `05 G1 SYNC.` + 三层嵌套 2 叶子      | 2 | 1 |
/// | 组级 `SYNC`，组内**没有**叶子         | **不报** | 1 |
///
/// 最后一行最强：源文本里确实有 `SYNC`（CLI 因此报 1），但布局里没有任何字段
/// 受它影响（`render_layout` 一行都不标）。同一份 copybook 两句话互相矛盾。
///
/// ## 口径选择
///
/// 权威口径 = 「**被 SYNC 影响的基本项数**」：`fields` 里 `is_synced` 的叶子
/// **加** `all_fields` 里的 FILLER（FILLER 占字节但不是可解码叶子，不进
/// `fields` 是既有契约），两者都要求 `sync_alignment_boundary > 0` 且不是
/// REDEFINES 视图。FILLER 那半边要按**它所属组级 `OCCURS` 的展开倍数**计
/// （`all_fields` 里一条声明只有一份条目，而记录里有 n 个，见
/// `filler_occurs_multiple`）—— 否则组级 `OCCURS` 里的一个 FILLER 会报 1，
/// 而同一份报告的 `HOLES` 报 n 段。
///
/// 用 `fields` 而不是 `all_fields` 的理由（2026-12-13 第十四轮评审，L3）：
/// `fields` 是**摊平后的叶子**——组级 `OCCURS` 的每一次出现都在里面，也正是
/// `render_layout` 逐行标注的那些行。`all_fields` 里一条声明只有一份条目，
/// 拿它数会让 `05 T OCCURS 3 TIMES` 内的一个 SYNC 报「1 field(s)」而标注三行。
///
/// 理由：警告的用途是「这份偏移与 IBM 不同、别拿去读主机数据」，而**改变偏移
/// 的是叶子**；组上的 `SYNC` 影响几个叶子，与源文件里有几个关键字无关。
///
/// 组上声明、但一个叶子都没被点亮时，受影响数可以是 **0** —— 此时不能再报
/// 「N field(s) declare SYNC」却一行都不标。但也不能完全沉默（源文件里确实
/// 写了 `SYNC`），所以额外给出 `inert_groups`：声明在组项上、又没传达到任何
/// 叶子的那几处。调用方据此给一条**不同的**诊断（「这处 SYNC 没有作用对象」），
/// 而不是把它混进字段数。`inert_groups` 判「有没有点亮」时用**同一个集合**，
/// 不许两边各扫各的数组。
pub(all) struct SyncSummary {
  /// 真正**被 SYNC 改动偏移**的基本项数（`is_synced` 且该 USAGE 的
  /// 对齐边界 `sync_alignment_boundary > 0`）。DISPLAY / COMP-3 上的 SYNC
  /// 不产生 slack，不计入（2026-12-10 修正：此前把所有继承 SYNC 的叶子都
  /// 数进来，NOTE 因此谎称「slack bytes are inserted」）。
  affected_leaves : Int32
  /// review15 O5：**真的插了 slack 字节**的基本项数（判据与 `render_layout`
  /// 的逐行标注同源：起点前一字节有没有被非视图字段覆盖）。`affected_leaves`
  /// 是「受 SYNC 影响、偏移按 IBM 规则算」的项数，两者的差就是「本来就落在
  /// 边界上、一个字节都没挪」的那些。
  inserted_slack : Int32
  /// 声明了 SYNC 却**没有**影响任何基本项的组项路径（源文件里的「空声明」）
  inert_groups : Array[String]
}

///|
/// 计算 `SyncSummary`。**唯一权威**：`render_layout` 的逐行标注 + 汇总警告、
/// CLI 的 stderr 警告都必须读它，不许各算各的（CB-21-2）。
pub fn RecordLayout::sync_summary(self : RecordLayout) -> SyncSummary {
  // **受影响的基本项数**：FILLER 也是基本项（IBM 的 "any elementary item"），
  // 必须计入；组项（含空组）不是基本项，不能计入。旧实现只数 `fields`
  // （可解码叶子），FILLER 落在 `fields` 之外，于是 f12 这种「FILLER 上写
  // SYNC 且偏移确实变了」的布局反而报「空声明、无影响」—— 诊断与自己的
  // 输出矛盾（D5，2026-12-04 验收修复）。
  //
  // **只数真正被对齐的**（2026-12-10 修正）：`sync_alignment_boundary(pic) == 0`
  // 的叶子（DISPLAY / COMP-3）上写 SYNC 不产生任何 slack，旧实现照样计入，
  // 汇总 NOTE 于是对它们谎称「slack bytes are inserted」。
  //
  // **REDEFINES 视图同样不计入**（2026-12-13 第十二轮评审，O2）：视图自身
  // 的起点由被重定义项决定，布局层的判据是 `spec.redefines is None`
  // （见 `compile_field` 的 `sync_m`），一个字节 slack 都不会插。这里只判
  // `!is_group` 与边界，于是
  //   `05 A PIC X(4). 05 B REDEFINES A PIC S9(4) COMP SYNC. 05 C PIC X(1).`
  // 报 `affected_leaves = 1`：逐行标注说「REDEFINES view, no slack inserted」，
  // 汇总 NOTE 说「slack bytes are inserted」—— 同一份 5 字节、零 HOLES 的
  // 报告自相矛盾。判据必须与布局层同一个：`declares_redefines`（本项自身写了
  // REDEFINES，不向下继承；视图**里的**普通基本项照常计入）。
  //
  // **扫描集合必须与逐行标注同源**（2026-12-13 第十四轮评审，L3）：`all_fields`
  // 里每条声明只有**一份**条目 —— 组级 `OCCURS` 的摊平只重写 `fields`。于是
  //   `05 T OCCURS 3 TIMES. 10 A PIC X(1). 10 B PIC S9(4) COMP SYNC.`
  // 的 `all_fields` 里只有一个 `B`，`affected` 报 1，而报告有 3 行 SYNC 标注、
  // `HOLES: 3 segment(s)`。口径改成「`fields`（摊平后的叶子，正是被逐行标注
  // 的那些行）+ `all_fields` 里的 FILLER（FILLER 不进 `fields` 是既有契约）」，
  // 两侧就由构造保证相等，不可能再一处按声明数、一处按叶子数。
  // 判据三件事，缺一条就会与报告的另一半打架：
  //   1. **基本项**：组项（含空组）不是基本项；FILLER 是（IBM "any
  //      elementary item"），只是不进 `fields`，下面从 `all_fields` 补；
  //   2. **真的被对齐**：`sync_alignment_boundary > 0` —— DISPLAY / COMP-3 上的
  //      SYNC 不产生 slack，计入就会让 NOTE 谎称「slack bytes are inserted」；
  //   3. **不是 REDEFINES 视图**：视图起点由被重定义项决定，一个字节都不插。
  // 每条代表只存一份 + 它代表的 occurrence 倍数（review18 L3）：旧实现
  // 对组级 OCCURS 里的 FILLER 逐次 `lit.push(f)`，把全量 occurrence 物化
  // 进数组；`OCCURS 2000001 TIMES` 的 FILLER-only 组因此吃掉几百万份副本。
  let lit : Array[(FieldLayout, Int32)] = []
  let qualifies = fn(f : FieldLayout) -> Bool {
    f.is_synced &&
    !f.is_group &&
    !f.declares_redefines &&
    sync_alignment_boundary(f.pic) > 0
  }
  for f in self.fields {
    if qualifies(f) {
      lit.push((f, 1))
    }
  }
  // **组项在 `all_fields` 里保留 `occurs`**（组级摊平只重写 `fields`），所以
  // 「某个组级 OCCURS 展开了几次」可以从这张表直接读到。键是小写路径。
  let group_occurs : Map[String, Int32] = Map([])
  for g in self.all_fields {
    if g.is_group && g.occurs > 1 {
      let key = g.path.to_lower()
      match group_occurs.get(key) {
        Some(_) => ()
        None => group_occurs[key] = g.occurs
      }
    }
  }
  for f in self.all_fields {
    if f.name == "FILLER" && qualifies(f) {
      // **FILLER 要按所属组级 OCCURS 的展开倍数计**（2026-12-13 第十五轮
      // 评审，R2）：`all_fields` 里一条声明只有一份 FILLER 条目，而
      //   `05 T OCCURS 3 TIMES. 10 FILLER PIC S9(4) COMP SYNC. 10 A X(2).`
      // 的记录里有 **3 个**被对齐的 FILLER 区（`HOLES: 3 segment(s)`）。
      // 不乘倍数的后果就是本函数自己的两个数字打架：汇总说 1、报告标 3 段。
      //
      // 倍数沿 FILLER 路径的**祖先前缀**累乘：`R.T.U.FILLER` 查 `R`、
      // `R.T`、`R.T.U`，于是嵌套组级 OCCURS（2 × 3）自然得到 6。乘数是
      // 1 的情形（无 OCCURS / `OCCURS 1`）行为不变。
      //
      // 注意叶子级 FILLER 的 OCCURS：那种形态在**叶子分支**就已经摊平进
      // `all_fields`（`R.FILLER(1)..(n)`，各自 occurs=1），祖先前缀上没有
      // 组级 OCCURS，乘数恒为 1 —— 不会被乘两次。
      let times = filler_occurs_multiple(f.path, group_occurs)
      lit.push((f, times))
    }
  }
  let mut affected : Int32 = 0
  for pair in lit {
    affected = affected + pair.1
  }
  // **真的插了 slack 的项数**（2026-12-13 第十五轮评审，O5）：`affected` 只说
  // 「这些项的偏移按 IBM 规则算」，其中相当一部分本来就落在边界上、一个字节
  // 都没挪（`05 X PIC S9(4) COMP. 05 T OCCURS 3 TIMES. 10 Y X(2). 10 B S9(4)
  // COMP SYNC.` 里的三个 B 分别在 4/8/12，全是 already aligned、报告零 HOLES）。
  // 汇总 NOTE 若只看 `affected` 就会对它们谎称「slack bytes are inserted」。
  //
  // 判据**必须与逐行标注同源**：`sync_slack_precedes`（`output.mbt`，报告里
  // 决定 `slack bytes precede` / `already aligned` 的同一个函数）。两处各写
  // 一份判据就又是「一处按声明数、一处按叶子数」的半改形态。
  let mut inserted : Int32 = 0
  for pair in lit {
    if sync_slack_precedes(self, pair.0) {
      inserted = inserted + pair.1
    }
  }
  // 「空声明」：组项带 is_synced，但它的跨度内没有任何被点亮的**基本项**。
  // 只判组项 —— 叶子自己带标志的情形已经在 `affected` 里数过了。用
  // `is_group` 而不是「path 不在 fields 里」判组，FILLER 才不会被误判。
  //
  // 「点亮」用的是与 `affected` **同一个集合**（`lit`，2026-12-13 第十四轮
  // 评审，L3）：两边各自扫各自的数组，正是「一处按声明数、一处按叶子数」的
  // 半改形态。
  let inert : Array[String] = []
  for g in self.all_fields {
    if !g.is_synced || !g.is_group {
      continue
    }
    let lo = g.offset
    let hi = g.offset.to_int64() + g.total_length.to_int64()
    let mut covered = false
    for pair in lit {
      let l = pair.0
      let ls = l.offset
      let le = l.offset.to_int64() + l.total_length.to_int64()
      if ls >= lo && le <= hi {
        covered = true
        break
      }
    }
    if !covered {
      inert.push(g.path)
    }
  }
  { affected_leaves: affected, inserted_slack: inserted, inert_groups: inert, }
}

///|
/// 一个 FILLER 条目（`all_fields` 里的那条声明）实际在记录里出现几次：
/// 沿它的路径祖先前缀累乘组级 `OCCURS`。
///
/// `R.T.U.FILLER` 查 `R`、`R.T`、`R.T.U` 三层的组项；最后一段（FILLER 自己
/// 的名字）后面没有 `.`，所以它自己的 `occurs` 不进来 —— 叶子级 `OCCURS`
/// 的 FILLER 是在布局层就摊平成 `FILLER(1)..(n)` 多条条目的，再乘一次
/// 就会重复计数（见 `sync_summary` 的注释）。
///
/// 查不到（普通叶子、没有组级 OCCURS、`OCCURS 1`）都返回 1。
fn filler_occurs_multiple(
  path : String,
  group_occurs : Map[String, Int32],
) -> Int32 {
  let cs = path.to_array()
  let n = cs.length()
  let mut m : Int32 = 1
  for j = 0; j < n; j = j + 1 {
    if cs[j] == '.' {
      match group_occurs.get(path[0:j].to_owned().to_lower()) {
        Some(k) => m = m * k
        None => ()
      }
    }
  }
  m
}

///|
/// 计算单个 PIC 子句占用的字节数。
///
/// 这是全项目最核心的一张表，逐项对应 API.md 第 3 节：
///
/// | PIC              | Usage   | 字节数                          |
/// |------------------|---------|---------------------------------|
/// | X(n) / A(n)      | Display | n                               |
/// | N(n)             | Display | n * 2                           |
/// | 9(n)             | Display | n        （zoned，一位一字节）   |
/// | S9(n)            | Display | n        （符号覆盖末位）        |
/// | 9(n)             | COMP    | n<=4→2, n<=9→4, n<=18→8         |
/// | 9(n)V9(m)        | COMP-3  | ceil((n+m+1)/2)                 |
/// | 9(n)             | COMP-3  | ceil((n+1)/2)                   |
/// | COMP-1 / COMP-2  | -       | 4 / 8                           |
/// | 任意 + SEPARATE  | Display | +1                              |
///
/// `digits` 对数值类是**整数位**，对字符类是**字符数**；总位数 = digits + scale。
fn checked_pic_width(width : Int64, pic : PicClause) -> Int32 raise ParseError {
  if width < 0L || width > 2147483647L {
    // 消息里给出 PIC 的形状（`pic_type_name` 不依赖宽度公式，手建 pic 也能印）
    raise InvalidLayout(
      "PIC \{pic_type_name(pic)}: storage width \{width} is outside the Int32 range",
    )
  }
  width.to_int()
}

///|
/// 数值 `PicClause` 的**自洽判据**（review16 L3，2026-12-14）。
///
/// `PicClause` 是 `pub(all)`，手建是项目承认的用法（见
/// `manual_pic_layout_overflow_test` 等）。此前 `pic_byte_length` 只读
/// `storage_digits`，`digits` / `scale` 完全不参与，于是
///
///     { category: Numeric, digits: 5, storage_digits: 0, usage: Display }
///
/// 被接受并给出 `byte_length = 0` —— 报告印 `9(5) DISPLAY` 却占 0 字节（COMP-3
/// 版更隐蔽：算成 1 字节，按 5 位应是 3）。三个数是同一个 PIC 的三种投影，
/// 不自洽就说明这份 `PicClause` 根本不是任何真实 copybook 能产出的形态。
///
/// 判据（`digits` = 整数位，`storage_digits` = 占存储的数字位数）：
///   - **有整数位、无/正 scale**（`9(n)` / `9(n)V9(m)`）：三者完全确定，
///     `storage_digits == digits + scale`；
///   - **尾随 P**（`scale < 0`）：小数点在数字位右边，全部数字位仍占存储，
///     所以 `storage_digits >= digits`（多出来的是 `V` 之后的小数位）；
///   - **前导 P**（`digits == 0 && scale > 0`）：`scale = 前导P数 + storage`，
///     所以 `1 <= storage_digits <= scale`；
///   - **COMP-1 / COMP-2**：固定 4 / 8 字节，不得带 PIC；`digits`、`scale`
///     与 `storage_digits` 必须是全 0 哨兵（parser 与组级继承都这样构造）。
///
/// parser 路径恒自洽（`parser.mbt` 用同一套规则算出这三个数），所以这条判据
/// 只拦手建 pic —— 它拦下的每一种形态都是「宽度由一个数决定、报告由另一个数
/// 印出」的自相矛盾布局。
fn check_numeric_pic_consistency(pic : PicClause) -> Unit raise ParseError {
  match pic.usage {
    Comp1 | Comp2 =>
      if pic.digits != 0 || pic.scale != 0 || pic.storage_digits != 0 {
        raise InvalidLayout(
          "COMP-1 / COMP-2 items must not specify a PICTURE clause: their width is fixed at 4 / 8 bytes and digits/scale have no storage meaning (got digits=\{pic.digits}, scale=\{pic.scale}, storage_digits=\{pic.storage_digits})",
        )
      }
    _ => {
      let digits = pic.digits.to_int64()
      let scale = pic.scale.to_int64()
      let storage = pic.storage_digits.to_int64()
      let label = if pic.pic_text == "" {
        "Numeric PIC"
      } else {
        "PIC \{pic.pic_text}"
      }
      let explain = "storage_digits \{pic.storage_digits} is inconsistent with digits \{pic.digits} / scale \{pic.scale}"
      if pic.digits < 0 || pic.storage_digits < 0 {
        raise InvalidLayout(
          "\{label}: \{explain}; digit counts cannot be negative",
        )
      }
      if digits > 0L {
        if scale >= 0L {
          let expected = digits + scale
          if storage != expected {
            raise InvalidLayout(
              "\{label}: \{explain}; expected \{expected} storage digit(s) for this category and scale",
            )
          }
        } else if storage < digits {
          raise InvalidLayout(
            "\{label}: \{explain}; expected at least \{digits} storage digit(s) (trailing P does not drop stored digits)",
          )
        }
      } else if pic.digits == 0 && scale > 0L {
        if storage < 1L || storage > scale {
          raise InvalidLayout(
            "\{label}: \{explain}; expected 1..\{scale} storage digit(s) (leading P keeps the scale larger than the stored digits)",
          )
        }
      } else if pic.digits == 0 && scale < 0L {
        // **零整数位 + 尾随 P**（review32 反打）：`V99PP` / `V9PP` 这类
        // 「V 之后全是小数位，再接尾随 P」的合法形态。IBM 规定尾随 P 时
        // 假定小数点移到 P 的右侧，于是 digits（整数位）=0、scale 为负，而
        // 存储位数是 V 之后的那几个数字位（>=1）。旧实现把它并进下面的
        // `scale<=0` 分支、要求 storage==0，于是 parse 成功、layout 必报
        // 「expected 0 storage digit(s)」—— parser 与 layout 自相矛盾。
        if storage < 1L {
          raise InvalidLayout(
            "\{label}: \{explain}; expected at least 1 storage digit for a zero-integer-digit trailing-P item",
          )
        }
      } else if pic.digits == 0 && scale == 0L {
        // review18 L5：digits=0、scale=0 的普通数值项（不是 COMP-1/2 哨兵）
        // 只有零存储位才自洽。旧实现直接跳过，手建 storage_digits=5 得到
        // 一个 5 字节的「9(0)」字段，报告与实际宽度打架。
        if storage != 0L {
          raise InvalidLayout(
            "\{label}: \{explain}; expected 0 storage digit(s) for a zero-digit, zero-scale numeric item",
          )
        }
      }
    }
  }
}

///|
/// PIC 数值项的位数上限按 **USAGE** 判（IBM ARITH(EXTEND)）：
///   - DISPLAY（zoned）与 PACKED-DECIMAL / COMP-3：31 位
///   - COMP / COMP-4 / BINARY / COMP-5 / COMP-1/2：18 位
///
/// 注意：这个判据落在 **parser 建树之后**（`build_children`，那里才知道最终
/// usage），不在这里。`pic_byte_length` 是公开 `PicClause` 的宽度公式入口，
/// 手建 PicClause 的位数没有 COBOL 语义约束（`manual_pic_layout_overflow_test`
/// 锁着「位数极大时宽度公式先提升到 Int64，不回绕」）。
fn pic_byte_length(pic : PicClause) -> Int32 raise ParseError {
  // C10：存储位数用 storage_digits（P 不占存储）；数值语义的总位数
  // （digits + scale，含 P 的隐含位）只用于容量校验。
  let total_digits = pic.storage_digits
  match pic.category {
    National => {
      // NATIONAL 是 UTF-16BE，PIC N(n) 分配 n 个码元，即 2n 字节。
      guard pic.scale == 0 else {
        raise InvalidLayout("PIC N: scale must be 0, got scale=\{pic.scale}")
      }
      checked_pic_width(pic.digits.to_int64() * 2L, pic)
    }
    Alphabetic | Alphanumeric => {
      guard pic.scale == 0 else {
        raise InvalidLayout("PIC X/A: scale must be 0, got scale=\{pic.scale}")
      }
      match pic.usage {
        // **字符项没有符号字节**（2026-11-13 审计）：旧实现在这里给
        // `sign_separate` 加了 1 字节，于是 `PIC X(5) SIGN IS SEPARATE` 报成
        // 6 字节、其后每个字段整体错位（而 N(3) / COMP 上又不加）。字符项
        // 根本没有符号位置，解析层现已拒绝该子句；这里不再「凭声明加字节」，
        // 保持「宽度只由字符数决定」这一条权威规则（手写 PicClause 亦然）。
        //
        // **宽度同样要走 `checked_pic_width`**（review16 L3）：旧实现直接返回
        // `pic.digits`，手建的 `{category: Alphanumeric, digits: -1}` 于是得到
        // `byte_length = -1` —— 同一个函数里 Numeric 的负宽度会被拒，字符类
        // 却放行，一份自相矛盾的布局就这样流到 decode/encode。
        Display => checked_pic_width(pic.digits.to_int64(), pic)
        _ =>
          raise InvalidLayout(
            "PIC X/A cannot use numeric USAGE (COMP/COMP-3/COMP-1/COMP-2)",
          )
      }
    }
    // 编辑型 PIC（ZZ,ZZ9.99 / $9,999.99 / 9(5)CR）的存储宽度 = **模式串里
    // 真正占字符位置的符号数**：插入字符（$ , . CR/DB + - / B 0）各占一位，
    // 但 `V` / `P` / `S` 按 IBM 规则**不占**（2026-11-11 审计：旧实现用
    // `pic_storage_len` 直接数字符，`PIC ZZ9V99` 被算成 6 而不是 5、
    // `PIC ZZ9PP` 被算成 5 而不是 3，其后的字段全部错位）。
    //
    // 不能用 `digits + scale`：`ZZ,ZZ9.99` 的 digits=5 scale=2 → 7，但实际
    // 宽度是 9（多了逗号和小数点）。`edited_storage_len` 把「展开后字符数」
    // 减去 V/P/S，正是两部分之和。
    // 编辑型的宽度**由模式串逐字符决定**，`digits` 完全不参与，所以负宽度
    // 只可能来自 Int32 回绕/异常输入；仍过一遍 `checked_pic_width`，与其余
    // 分支同一个闸门（review16 L3）。
    Edited => {
      if pic.pic_text == "" {
        raise InvalidLayout(
          "PIC Edited: empty PIC pattern has no storage width (an edited picture needs at least one character position)",
        )
      }
      checked_pic_width(edited_storage_len(pic.pic_text).to_int64(), pic)
    }
    Numeric => {
      // **三个投影必须自洽**（review16 L3）：`storage_digits` 决定字节数，
      // `digits`/`scale` 决定值域与报告印刷。手建的
      // `{digits: 5, storage_digits: 0}` 会得到 0 字节的 `9(5) DISPLAY`。
      check_numeric_pic_consistency(pic)
      match pic.usage {
        Display => {
          // zoned decimal：每一位一个字节，符号盖在最后一字节的高半字节上。
          // 手工 PicClause 的 storage_digits 可以接近 Int32 上限，必须先提升
          // 再加独立符号字节，否则负宽度会逃过 OCCURS 的乘法上界检查。
          let width = if pic.sign_separate {
            total_digits.to_int64() + 1L
          } else {
            total_digits.to_int64()
          }
          checked_pic_width(width, pic)
        }
        Comp => {
          let width = comp_byte_width(total_digits)
          if width == 0 {
            raise InvalidLayout(
              "COMP supports 1..18 digits, got \{total_digits}",
            )
          }
          width
        }
        // COMP-5：存储宽度与 COMP 相同，但取值是容器满量程（见 parser.mbt
        // 的 `Usage::Comp5` 注释）。宽度公式一致，容量校验在 decode/encode 侧
        // 跳过。
        Comp5 => {
          let width = comp_byte_width(total_digits)
          if width == 0 {
            raise InvalidLayout(
              "COMP-5 supports 1..18 digits, got \{total_digits}",
            )
          }
          width
        }
        // 打包十进制：两个数字挤一字节，末尾半字节放符号 →
        // 需要 total_digits + 1 个半字节，向上取整到字节。
        // ARITH(EXTEND) 下 19..31 位也走这条公式（最多 16 字节）。
        Comp3 => checked_pic_width((total_digits.to_int64() + 2L) / 2L, pic)
        Comp1 => 4
        Comp2 => 8
      }
    }
  }
}

///|
/// 为组项合成一个"伪 PIC"。
///
/// 组项本身没有 PIC，但 `FieldLayout.pic` 是非可空的。合成一个
/// `X(byte_length) DISPLAY` 让上层（render_layout / decode）不必对组特判：
/// 组的字节数已经算好，按字符字段处理即可（组不直接解码）。
fn group_pic(byte_length : Int32) -> PicClause {
  let sb = StringBuilder()
  sb.write_string("X(")
  sb.write_string(byte_length.to_string())
  sb.write_string(")")
  {
    category: Alphanumeric,
    digits: byte_length,
    scale: 0,
    storage_digits: byte_length,
    signed: false,
    usage: Display,
    sign_separate: false,
    sign_leading: false,
    justified_right: false,
    blank_when_zero: false,
    pic_text: sb.to_string(),
  }
}

///|
/// 把 PIC 子句渲染成人类可读的类型串（用于 layout 报告）。
///
/// 输出格式必须与 API.md 一致：
///   `9(8) DISPLAY`、`X(30) DISPLAY`、`S9(7)V99 COMP-3`
///
/// 规则：
///   - Numeric: `S`? `9(digits)` (`V` + 9^scale)? 空格 usage；**P 缩放位
///     必须显形**（CB-B9）：尾随 P 追加在数字位之后，前导 P 追加在之前
///   - X/A:     `X(n)` 空格 DISPLAY（A 也渲染成 A(n)，保留可读差异）
///   - N:       `N(n)` 空格 DISPLAY
///   - Edited:  原样 digits 位占位，附 EDIT
///
/// **P 为什么不能省**（CB-B9，2026-11-10 审计）：`PIC 9(3)PP` 的
/// digits=3 / scale=-2（值 = 系数 × 10^2），旧渲染只打印 `9(3)`，与真正的
/// `PIC 9(3)` **报告完全同形**，而两者差 100 倍。`PIC PP9(2)` 更糟：打的是
/// `9(0)V9999`，把一个"小数点在最左、乘 10^-4"的字段说成"9 位小数"。
/// 数值与字节往返都是对的，错的只有报告 —— 但拿布局报告复核数据字典的人
/// 会直接读错量级，所以 TYPE 列必须能看见 P 的形态。
///
/// 渲染不直接回放 `pic_text`：既有输出是把 `999` 归一化成 `9(3)` 的形式，
/// 回放原文会让 `PIC 999V9` 从 `9(3)V9` 变成 `999V9`（无关的格式漂移）。
/// 这里按 digits/scale/storage_digits 反推 P 的位置，归一化风格保持不变。
///
/// **数值域守卫**（2026-11-21 审计）：`pic_type_name` 是 `pub`，手建
/// `PicClause` 是本项目真实存在的入口 —— C11 的 scale 守卫落在
/// `decode_field` / `encode_field` 两个数据面入口，报告面漏了。同一个
/// PicClause 在报告面会：
///
/// - `scale = 2_000_000_000`：按位展开 P/9 → 十亿次 append，实测 28 秒后
///   访问越界崩进程（`0xc0000005`），`copybook layout` 类清单直接死；
/// - `scale = Int32::MIN`：`-scale` 回绕成负数 → 循环零次 → 尾随 P 静默
///   消失，打印得和 `scale = 0` 一模一样（"看起来正常"的谎报）；
/// - `storage_digits` 为负且 `digits = 0`：`scale - storage_digits` 溢出成
///   巨量 P，同样炸。
///
/// 越域时不再逐位展开，直接回一行说明（同时 `render_layout` 会追加 WARNING）；
/// 域与数据面同源：**按类别与 USAGE 推导**（见 `pic_is_reportable`：
/// `Numeric` 18 位、`Numeric + COMP-3` 31 位、非 `Numeric` 不展开 scale），
/// 外加「位数非负」。
///
/// **域必须与数据面同一个推导，不能写死 18**（第十二轮评审 E5 的连带收口）。
/// `check_pic_scale`（`decode.mbt`）按类别与 USAGE 推导上界：非 `Numeric`
/// 根本不产出 `Decimal`（编辑型走纯文本路径），`Numeric + COMP-3` 是
/// ARITH(EXTEND) 的 31 位，其余 `Numeric` 才是 18 位。报告面此前写死
/// `|scale| <= 18`，于是 `PIC S9(10)V9(21) COMP-3`（合法、能解码、能编码）
/// 被印成 `<PIC out of range: …>`，末尾还警告「decode/encode reject such a
/// layout with InvalidNumeric」—— 数据面放行、报告面断言拒绝，同一份布局两
/// 个结论。现在两边用同一条推导，越域判据只剩「真的会让渲染循环炸掉」的那些。
///
/// 非 `Numeric` 类别不展开 scale（`Edited` 回放源模式串 `pic_text`，见
/// `pic_type_name` 的编辑型分支），所以
/// 手建的荒谬 scale 在那里不会造成任何循环 —— 与数据面「不产出 `Decimal`
/// 就跳过守卫」保持同一口径。
fn pic_is_reportable(pic : PicClause) -> Bool {
  if pic.digits < 0 || pic.storage_digits < 0 {
    return false
  }
  match pic.category {
    Numeric => {
      let limit = match pic.usage {
        Comp3 | Display => 31
        _ => MAX_DECIMAL_SCALE
      }
      pic.scale >= -limit && pic.scale <= limit
    }
    _ => true
  }
}

///|
pub fn pic_type_name(pic : PicClause) -> String {
  let sb = StringBuilder()
  if !pic_is_reportable(pic) {
    return "<PIC out of range: digits=\{pic.digits} scale=\{pic.scale} storage=\{pic.storage_digits}>"
  }
  // **源里没有 PIC 的 COMP-1 / COMP-2**（2026-12-13 第十二轮评审，O4）：
  // 解析层给这种「裸浮点」合成一个占位 Numeric PIC（digits / scale /
  // storage_digits 全 0、pic_text 就是 `COMP-1` / `COMP-2`，见 `parser.mbt`
  // 的 `None => match explicit_usage { Some(Comp1) | Some(Comp2) => … }`）。
  // 照常规展开 `9(digits)` 会印出 `9(0) COMP-1` —— 那句图画在源文件里不存在，
  // 也不是合法的 COBOL 图画。
  //
  // 判据只认「位数全 0 且 usage 是 COMP-1/COMP-2」这一支：带 PIC 的
  // `PIC 9(4) COMP-1` 有自己的位数，输出逐字不变。位数全 0 的 DISPLAY 空组
  // （渲染成 `9(0) DISPLAY`，`pic_domain_edges_test.mbt` 锁着）也照旧。
  if pic.digits == 0 && pic.scale == 0 && pic.storage_digits == 0 {
    match pic.usage {
      Comp1 => return "COMP-1"
      Comp2 => return "COMP-2"
      _ => ()
    }
  }
  match pic.category {
    Alphanumeric => {
      sb.write_string("X(")
      sb.write_string(pic.digits.to_string())
      sb.write_string(")")
    }
    Alphabetic => {
      sb.write_string("A(")
      sb.write_string(pic.digits.to_string())
      sb.write_string(")")
    }
    National => {
      sb.write_string("N(")
      sb.write_string(pic.digits.to_string())
      sb.write_string(")")
    }
    Edited =>
      // **编辑型的 TYPE 必须能区分形状**（2026-12-13 第十五轮评审，O6）。
      // 旧实现印 `EDITED(digits)`，而 `digits` 只是整数位数：
      //
      //     PIC ZZ9        (3 字节)  → EDITED(3)
      //     PIC ZZ9.99-    (7 字节)  → EDITED(3)
      //     PIC 9(3)CR     (5 字节)  → EDITED(3)
      //     PIC $$,$$9.99  (9 字节)  → EDITED(1)
      //
      // 两个宽度、模式都不同的字段印出同一串，报告就没法回答「这条记录的
      // 那几个字节到底是什么形状」。编辑型的宽度由**模式串的每个字符位置**
      // 决定（数字位 + 小数点 + 货币符 + 逗号 + 符号 CR/DB），没有「位数」
      // 这个中间量可用，所以直接回放源模式串（`pic_text`，解析层按大写保存，
      // 含 `9(3)` 这种重复写法）。
      //
      // `pic_text` 为空只可能来自手建的 `PicClause`（`pic_type_name` 是 pub，
      // 手建是本项目承认的用法）：那种情况没有形状可回放，保持旧串。
      if pic.pic_text != "" {
        sb.write_string(pic.pic_text)
      } else {
        sb.write_string("EDITED(")
        sb.write_string(pic.digits.to_string())
        sb.write_string(")")
      }
    Numeric => {
      // P 的形态由 digits / scale / storage_digits 三者反推（CB-B9）：
      //   - 前导 P：digits == 0，scale > storage_digits（多出来的是 P 位）
      //   - 尾随 P：scale < 0，其绝对值就是尾随 P 个数
      //   - 其余：既无 P，按 `S9(digits)` + 可选 `V9^scale` 渲染（原样）
      let leading_p = if pic.digits == 0 && pic.scale > pic.storage_digits {
        pic.scale - pic.storage_digits
      } else {
        0
      }
      let trailing_p = if pic.scale < 0 { -pic.scale } else { 0 }
      if pic.signed {
        sb.write_string("S")
      }
      for i = 0; i < leading_p; i = i + 1 {
        sb.write_string("P")
      }
      sb.write_string("9(")
      sb.write_string(
        if leading_p > 0 {
          // 前导 P 时全部存储位都是小数位，digits 为 0 不具可读性，
          // 报告里给真实存储宽度（`PP9(2)` 而不是 `PP9(0)`）。
          pic.storage_digits.to_string()
        } else {
          pic.digits.to_string()
        },
      )
      sb.write_string(")")
      for i = 0; i < trailing_p; i = i + 1 {
        sb.write_string("P")
      }
      if pic.scale > 0 && leading_p == 0 {
        sb.write_string("V")
        for i = 0; i < pic.scale; i = i + 1 {
          sb.write_string("9")
        }
      }
    }
  }
  sb.write_string(" ")
  sb.write_string(
    match pic.usage {
      Display => "DISPLAY"
      Comp => "COMP"
      Comp3 => "COMP-3"
      Comp1 => "COMP-1"
      Comp2 => "COMP-2"
      Comp5 => "COMP-5"
    },
  )
  sb.to_string()
}

///|
/// REDEFINES 形态校验第 1 条：**同层同父**（CB-B10，2026-11-10 审计）。
///
/// COBOL 的 `REDEFINES` 语义是「把**紧邻前项**的存储重新描述一遍」，所以
/// 目标必须是**同一父项下的兄弟项**。跨父项重定义（`01 A` 下的 `X` 被
/// `01 B` 下的 `Y` 重定义）在 COBOL 里根本不存在这种写法，而旧实现只按
/// 全局名字表 `by_name` 找偏移，于是跨 01、跨组一律照做，exit 0。
///
/// `01` 之间按 IBM 的隐式重定义共享同一存储起点（长度取 max，见
/// `compile_layout` 的说明），因此跨 01 重定义会被本检查拒绝，不会让视图
/// 指回前一条记录的字节。
///
/// 只查「目标存在且同父」；视图长度按 D3 不再强制（见
/// `check_redefine_overlap`：普通记录的视图允许与后续字段重叠）。
///
/// **复杂度**（CB-2026-11-24-2）：旧实现对每个带 `REDEFINES` 的项重扫整个
/// 兄弟数组，并且内层每次迭代都重新 `to_lower()` 一次（每次一条新字符串）。
/// k 个兄弟、其中一半带 `REDEFINES` 就是 k²/2 次分配 + 比较：实测 2500 条
/// 0.8 s、5000 条 3.0 s、10000 条 13.9 s、20000 条 **121 s**，而同样 20000
/// 个兄弟**不带** `REDEFINES` 只要 0.7 s —— 纯二次，且触发量（2 万条子句
/// ≈ 500 KB copybook）远低于任何摊平/字节上限。
///
/// 修法：兄弟层只建两张计数表（小写名、原始名），查「有没有别的兄弟」变成
/// 两次 O(1) 查询。判据逐字保持原样：`found` 仍然排掉**原始名与本项相同**的
/// 那些兄弟，所以 `to_lower` 相等但大小写不同的兄弟照样算命中。
fn check_redefine_parentage(
  siblings : Array[FieldSpec],
) -> Unit raise ParseError {
  // 相邻性与同父性用同一次线性扫描完成（O(n)）：
  //   - 每个非 REDEFINES 兄弟开启一个新的 storage block（block 递增）；
  //   - REDEFINES 只能指向**当前 block** 中的名字；指向旧 block = 中间
  //     夹了定义新字符位置的项，指向父外/不存在 = 不同父项；
  //   - REDEFINES 自身也登记进当前 block，所以 C REDEFINES B 的链式写法
  //     与多个视图连续重定义 A 都是合法的；
  //   - 被重定义项自己的描述项不得包含 OCCURS（它可以有带 OCCURS 的子项）。
  let block_of : Map[String, Int32] = Map([])
  let spec_of : Map[String, FieldSpec] = Map([])
  let mut block = 0
  for spec in siblings {
    match spec.redefines {
      Some(target_name) => {
        let want = target_name.to_lower()
        match block_of.get(want) {
          Some(target_block) =>
            if target_block != block {
              raise InvalidLayout(
                "'\{spec.name}' REDEFINES '\{target_name}', but the redefining entry must immediately follow the redefined storage without intervening entries that define new character positions (line \{spec.line}): COBOL requires contiguous REDEFINES views of the same storage area",
              )
            } else {
              match spec_of.get(want) {
                Some(target) =>
                  if target.has_occurs {
                    raise InvalidLayout(
                      "'\{spec.name}' REDEFINES '\{target_name}', but '\{target_name}' itself contains an OCCURS clause (line \{target.line}): IBM requires the redefined item's data description entry to be free of OCCURS; a redefining item may have OCCURS. Wrap the table in a group and redefine the group instead",
                    )
                  }
                None => ()
              }
              let low = spec.name.to_lower()
              block_of[low] = block
              spec_of[low] = spec
            }
          None =>
            raise InvalidLayout(
              "'\{spec.name}' REDEFINES '\{target_name}', but '\{target_name}' is not a sibling under the same parent item (line \{spec.line}): COBOL requires the redefined item to be in the same group (same level, same parent); cross-01 and cross-group REDEFINES are invalid",
            )
        }
      }
      None => {
        block = block + 1
        let low = spec.name.to_lower()
        block_of[low] = block
        spec_of[low] = spec
      }
    }
    check_redefine_parentage(spec.children)
  }
}

///|
/// REDEFINES 视图的跨度检查（D3，2026-12-04 验收）。
///
/// IBM「REDEFINES clause」：被重定义项（非 EXTERNAL）没有长度上限；重定义
/// 项可以比目标更长，超出部分与后续字段物理重叠是规格允许的。因此本函数
/// 对普通记录**不再拒绝**重叠：视图与后续字段各按自己的类型解释同一段
/// 字节，编码按存储顺序写回（后写覆盖先写）。视图单独覆盖的尾部空洞由
/// `__tail_hex` 保真。
///
/// 保留签名与 `exempt_spans` 参数，供未来 EXTERNAL 记录的长度约束使用。
fn check_redefine_overlap(
  leaves : Array[FieldLayout],
  exempt_spans : Array[(Int32, Int32, Int32)],
) -> Unit {
  // **D3（2026-12-04 验收修复）：视图向后越出目标不是错误。**
  //
  // IBM「REDEFINES clause」：非 external 的被重定义项**没有长度约束**，
  // 重定义不分配新存储；后续字段从被重定义项末端开始，视图的超出部分与
  // 后续字段（甚至更后面的视图）物理重叠是规格允许的。旧实现用「视图不得
  // 与不同重定义组的叶子重叠」拒绝它，把 `A X(4) / B REDEFINES A X(6) /
  // C X(1)` 这种 IBM 例题直接判成 InvalidLayout —— 误拒合法主机 copybook。
  //
  // 保留签名与参数（`exempt_spans` 仍由 Builder 维护，供未来 external 记录
  // 的长度约束使用），判据本身收敛为 no-op；字段起点/记录长度的正确性由
  // `cursor` + `max_end` 两套游标保证（见 `compile_field` / `compile_layout`）。
  ignore(leaves)
  ignore(exempt_spans)
}

///|
/// 累加器：编译过程中的可写状态。
///
/// 用结构体而不是多个局部变量，是因为 REDEFINES 需要"回退游标到目标字段的起点"，
/// 需要同时访问：当前游标、已产出的叶子列表、名字→偏移索引。
priv struct Builder {
  mut cursor : Int32
  leaves : Array[FieldLayout]
  all : Array[FieldLayout]
  by_name : Map[String, Int32]
  /// 字段路径 → 该字段（含 OCCURS 与组内全部子项）占用的字节跨度。
  /// 与 `by_name` 同一套登记点：REDEFINES 解析要同时拿到目标的**偏移**与
  /// **跨度**（跨度用来登记 `exempt_spans`）。
  by_span : Map[String, Int32]
  /// `(重定义组 id, 目标起始偏移, 目标结束偏移)`：视图可以重新描述的存储区间。
  /// 由 `compile_field` 在遇到 REDEFINES 子句时登记；`check_redefine_overlap`
  /// 目前是 D3 的 no-op（普通记录的视图允许与后续字段重叠）。
  exempt_spans : Array[(Int32, Int32, Int32)]
  /// `OCCURS ... DEPENDING ON` 的**运行时实际次数**，键是小写完整路径。
  /// 空 map = 静态编译（按声明的上界展开；`layout` 子命令就是这种）。
  counts : Map[String, Int32]
  /// 本趟编译的原始语法树（只读引用，不复制）。
  ///
  /// 只为 **报错措辞** 服务：ODO 计数越界时要把对象自己的声明行（`FieldSpec.line`）
  /// 印出来，而对象与表项是两个不同的 `FieldSpec`（review16 L4）。放在这里而不
  /// 预建名字→行号表，是因为这条路径只会在报错时走到：热路径上一个字段都不多查。
  specs : Array[FieldSpec]
  /// 记录末尾的**高水位**（绝对偏移，Int64 防回绕）。
  ///
  /// REDEFINES 视图不推进 `cursor`，但视图可能比目标更长 —— 记录长度必须取
  /// `max(目标 + 后续字段, 视图末端)`（IBM「REDEFINES clause」：重定义不分配
  /// 新存储，但视图可以占用更多字节）。`cursor` 管字段起点，`max_end` 管记录
  /// 终点，两者分开之后 D3（视图后字段被推后）才根治。
  mut max_end : Int64
  /// 已物化的基本项条目总数（含 FILLER、已按实际 OCCURS 展开）——第十八轮
  /// 补的预算只看叶子，FILLER 叶子绕过并在循环里物化；这里在每次摊平前累计。
  mut flattened : Int64
  /// 表项（声明了 OCCURS / ODO 的项）的绝对存储区间（小写路径 → 多个 [起, 止)，
  /// 含外层 OCCURS 展开后的每份 occurrence）。
  table_spans : Map[String, Array[(Int32, Int32)]]
}

///|
/// 预扫描：为每个 REDEFINES 组分配统一 id。
///
/// **目标字段和重定义视图拿到同一个 id**（组 id 描述的是"这段字节被复用"这件事，
/// 不是"谁是原主"）。这样调用方按 `redefine_group != 0` 就能找出所有共享视图，
/// 而不需要知道谁先谁后。
///
/// 若 A REDEFINES B、C 也 REDEFINES B，则 A/B/C 三个字段共享同一个 id。
/// 若 D REDEFINES A（嵌套重定义），同样归入该 id。
///
/// **组键必须是字段路径，不是裸字段名**（2026-11-11 审计）。旧实现用
/// `Map[小写名字, id]`，于是任何同名但无关的字段（不同组下的 `Y`、嵌套组
/// 里的 `A`）都会被算进同一个重定义组：
///   - 诊断与未来的 EXTERNAL 检查会把无关字段当成同一段存储；
///   - REDEFINES 目标解析也按裸名查（见 `Builder.by_name`），会指到别处的
///     同名项上。`R.G.Y` 与 `R.Y` 是两个字段，`R.G1.A` 与 `R.G2.A` 也是。
///
/// 返回：小写字段路径 → 组 id（从 1 开始）。
fn collect_redefine_groups(specs : Array[FieldSpec]) -> Map[String, Int32] {
  let entries : Array[(String, String?)] = []
  collect_redefine_entries(specs, "", entries)
  // **多个 `01` 的隐式重定义也要进这张表**（review16 L2，2026-12-14）。
  //
  // IBM「REDEFINES clause」：When more than one level-01 entry is written
  // subordinate to an FD entry, a condition known as implicit redefinition
  // occurs. 第 2 个及以后的 01 与第 1 个共享同一段存储 —— 与显式
  // `REDEFINES` 是同一件事，只差写法。旧实现只让 `cursor = 0`，**不登记**
  // 共享组 id，于是 decode/encode 把它们当「并列的普通字段」：
  // `encode_record(lay, {"R1.A":"AB"})` 会给 R2 的字段写默认值、覆盖主视图
  // 的字节（C1 C2 → F0 F0，exit 0），`decode_record` 又把解不出的视图当主
  // 视图整条报错（显式形态是置 Null）。
  //
  // 登记进同一张表之后，`compile_field` 的 `groups.get(path)` 自动给它们
  // 同一个组 id，`is_redefining = true` 也随之生效 —— decode/encode 的
  // 「视图失败置 Null / 视图缺值跳过」判据**不需要改**就覆盖了它们。
  //
  // 只登记 **level-01** 顶层项：`05 A. 05 B.`（没有 01 的顶层项）是顺序
  // 拼接，不是隐式重定义；77 是 WORKING-STORAGE 的独立项，同样不参与。
  let mut implicit_base : String? = None
  for spec in specs {
    if spec.level != 1 {
      continue
    }
    match implicit_base {
      None => implicit_base = Some(spec.name)
      Some(base) => entries.push((spec.name, Some(base)))
    }
  }
  let groups : Map[String, Int32] = Map([])
  let mut next_id = 1
  // 反复扫描直到不再新增，以处理"重定义链"（D→A→B）的顺序无关性。
  let mut changed = true
  while changed {
    changed = false
    for (path, target) in entries {
      match target {
        Some(target_path) => {
          let s = path.to_lower()
          let t = target_path.to_lower()
          if !groups.contains(t) && !groups.contains(s) {
            // 全新的一组：目标与视图同时登记。
            groups[t] = next_id
            groups[s] = next_id
            next_id = next_id + 1
            changed = true
          } else if groups.contains(t) && !groups.contains(s) {
            groups[s] = groups[t]
            changed = true
          } else if !groups.contains(t) && groups.contains(s) {
            groups[t] = groups[s]
            changed = true
          }
        }
        None => ()
      }
    }
  }
  groups
}

///|
/// 把（可能嵌套的）spec 树摊平成 `(字段路径, 重定义目标路径?)` 数组。
///
/// 目标路径按**同一个父项**拼：`05 C REDEFINES A` 在 `R.G` 下时目标是
/// `R.G.A`，而不是全局的某个 `A`。顶层（多个 `01`）的目标就是裸名。
fn collect_redefine_entries(
  specs : Array[FieldSpec],
  prefix : String,
  out : Array[(String, String?)],
) -> Unit {
  for spec in specs {
    let path = if prefix == "" { spec.name } else { prefix + "." + spec.name }
    let target : String? = match spec.redefines {
      Some(t) => Some(if prefix == "" { t } else { prefix + "." + t })
      None => None
    }
    out.push((path, target))
    collect_redefine_entries(spec.children, path, out)
  }
}

///|
/// 带溢出检查的乘法（C9 配套）：跨度 = 单元素长度 × 出现次数。
/// 乘法必须先于加法受保护：10^10 在乘法处就已回绕，checked_offset
/// 看到的已是垃圾值。
fn checked_mul(
  len : Int32,
  occurs : Int32,
  what : String,
) -> Int32 raise ParseError {
  let total = len.to_int64() * occurs.to_int64()
  if total > 2147483647L {
    raise InvalidLayout(
      "\{what}: length \{len} x OCCURS \{occurs} exceeds Int32 (\{total}); reduce field sizes or OCCURS counts",
    )
  }
  total.to_int()
}

///|
/// 带溢出检查的偏移加法（C9）。
///
/// \`PIC X(100000) OCCURS 100000\` 的真实跨度是 10^10，Int32 装不下，
/// 静默回绕成 1410065408 —— 一个看起来正常但完全错误的记录长度。
/// 偏移运算必须显式检查：布局是后续一切解码的基线，这里的错误
/// 传播到每一条记录。
fn checked_offset(
  base : Int32,
  span : Int32,
  what : String,
) -> Int32 raise ParseError {
  let total = base.to_int64() + span.to_int64()
  if total > 2147483647L {
    raise InvalidLayout(
      "\{what} exceeds Int32 offset range (\{base} + \{span}); reduce field sizes or OCCURS counts",
    )
  }
  total.to_int()
}

///|
/// OCCURS 摊平**条数**上限（CB-2026-11-23-1，2026-11-23 审计）。
///
/// `checked_mul` 的字节闸门只挡「总字节数超过 Int32」，挡不住摊平后的
/// 叶子**条数**：`PIC X OCCURS 999999999` 总字节 1e9 < 2^31 能过闸，
/// 但布局层会把 ~10 亿个 FieldLayout 逐条物化 —— CLI 实测 12 秒吃
/// 3.85 GB 峰值内存被杀（嵌套 `OCCURS 31623 x OCCURS 31623` 总字节
/// ≈2e9 同样过闸、同样挂死）。摊平循环物化之前必须先验条数预算。
///
/// 上限取 2,000,000：放行 `PIC X(2) OCCURS 999999`（约 2 MB 记录、近百万
/// 叶子，已远超真实 COBOL 表的常见规模）与恰为两百万条的组合；挡住
/// 1e9 条目级别的物化（任何真实机器都装不下，这类输入毫无业务含义）。
const OCCURS_EXPANSION_LIMIT : Int64 = 2000000L

///|
/// 摊平预算检查（CB-2026-11-23-1 配套）：当前叶子数组长度加上本层
/// 摊平即将新增的条数不得超过 `OCCURS_EXPANSION_LIMIT`。
///
/// **必须先验后摊**：守卫放在物化循环之前，一个条目都不多分配。
/// 嵌套组逐层累加 —— 预算按当前叶子总数（已含外层摊平结果）计算，
/// 所以 `OCCURS 31623 x OCCURS 31623` 这类「单层看着不大、乘积爆炸」
/// 的形态也会在第一处超限的层被拦下。
///
/// `new_entries` 是本层摊平的**净增**条数（Int64 运算，避免
/// source_count x occurs 的 Int32 回绕）。
fn check_expansion_budget(
  b : Builder,
  new_entries : Int64,
  what : String,
) -> Unit raise ParseError {
  let count = b.leaves.length().to_int64() + new_entries
  if count > OCCURS_EXPANSION_LIMIT {
    raise InvalidLayout(
      "\{what}: OCCURS would flatten to \{count} leaf entries, exceeding the flattening limit \{OCCURS_EXPANSION_LIMIT}; reduce OCCURS counts or field sizes",
    )
  }
}

///|
/// 编译一个字段（递归）。
///
/// **偏移完全由 `b.cursor` 驱动**，不使用"父组累加子项长度"的写法 ——
/// 后者一旦遇到 REDEFINES 就会把共享字节重复计入（开发时真实踩到的 bug：
/// `redefines.cpy` 算成 35 而非 29）。
///
/// 规则（**与实现逐条对应**，2026-12-13 第十四轮评审 L4 订正）：
///   - 普通字段：起点 = 当前 cursor，结束后 cursor = 起点 + 跨度。
///   - REDEFINES 字段：先存 `save = cursor`，把 cursor 挪到**目标字段的偏移**，
///     编译自身得到跨度；**结束后无条件恢复 `cursor = save`** —— 视图是
///     「同一段存储的另一种描述」，**不分配、也不推进存储**，所以目标之后的
///     兄弟仍从目标的末端开始，而不是从视图末端开始。
///   - 视图可能比目标更长，记录末端因此**另有高水位** `b.max_end`（每次
///     `field_base + span` 取 max），不由 cursor 兼职。
///   - 组：起点 = cursor，递归子项，组单次跨度 = 递归后的 cursor - 起点。
///
/// 旧版这段注释（原来悬空在 `checked_mul` 之前）写的是
/// `cursor = max(save, target + span)`，那是 D3（2026-12-04）**修掉**的行为：
/// `05 A PIC X(4). 05 B REDEFINES A PIC X(6). 05 C PIC X(1).` 里 A 之后的 C
/// 会被视图推到 @6、记录 7，而 IBM 是 C@4、记录 6。照旧注释改代码正好把修好
/// 的行为改回去。
///
/// `group_id` 由 `collect_redefine_groups` 预先分配好；0 表示不参与重定义。
///
/// `view_declared`：本项**自身**就是一个重定义视图，但语法上没有 `REDEFINES`
/// 子句 —— 只有「多个 `01` 的隐式重定义」这一种来源（review16 L2）。它只传给
/// 顶层的那一项，向下继承由 `inherited_redefining` 负责（子项是视图、但不是
/// 视图的声明者）。
///
/// 返回值是该字段**单次出现**占用的字节数。
fn compile_field(
  b : Builder,
  spec : FieldSpec,
  path_prefix : String,
  groups : Map[String, Int32],
  inherited_group : Int32,
  inherited_redefining : Bool,
  view_declared : Bool,
) -> Int32 raise ParseError {
  let save = b.cursor
  let path = if path_prefix == "" {
    spec.name
  } else {
    path_prefix + "." + spec.name
  }
  // 自身被登记为重定义成员则用自身 id，否则继承父组 id（REDEFINES 组的子项
  // 与组本身共享同一段字节，必须标同一个组）。
  //
  // **按路径查，不能按裸名**（2026-11-11 审计）：不同组下的 `A` / `Y` 是
  // 不同字段；按名字查会把无关的同名字段算进同一个组，让重叠检查失效。
  let group_id = match groups.get(path.to_lower()) {
    Some(id) => id
    None => inherited_group
  }
  // 视图身份同样继承：REDEFINES 组的子项与组共享同一段字节，都是视图。
  // 目标字段的子项保持 false（目标是字节的原主）。
  //
  // `view_declared` 是「多个 01 的隐式重定义」里第 2 个及以后的顶层项
  // （review16 L2）：它自己就是视图（declares_redefines 亦为 true），但没有
  // `REDEFINES` 子句可读。
  let declares = spec.redefines is Some(_) || view_declared
  let is_redefining = declares || inherited_redefining
  // REDEFINES：把游标挪回目标字段的偏移，让两者共享同一段字节。
  //
  // **目标按"同父路径"查，不能按裸名**（2026-11-11 审计）：COBOL 的
  // REDEFINES 目标是同一父项下的兄弟。旧实现查全局 `by_name[裸名]`，
  // 而该表被后定义的任何同名字段覆盖：
  //
  //     05 G.
  //        10 A PIC X(2).
  //        10 B.
  //           15 A PIC X(2).       <- 覆盖 by_name["a"]
  //        10 C REDEFINES A PIC X(2).   <- 指到 B.A（offset 2）而不是 G.A
  //
  // 视图因此落在错误偏移：相邻字段被覆盖、合法 copybook 还会被布局层的
  // 重叠检查误判。`check_redefine_parentage` 已保证目标兄弟存在，这里按
  // `path_prefix + "." + target` 精确取那一个。
  match spec.redefines {
    Some(target_name) => {
      let target_path = if path_prefix == "" {
        target_name
      } else {
        path_prefix + "." + target_name
      }
      match b.by_name.get(target_path.to_lower()) {
        Some(target_offset) => {
          b.cursor = target_offset
          // 目标的跨度必须在**同一次**解析里拿到：视图有权重新描述的是
          // 「目标项那一段存储」，不是「目标这个名字」。组视图（目标是一个
          // 含多个叶子、甚至自身内部还有 REDEFINES 的组）能否通过重叠检查，
          // 全靠这个区间（2026-11-12 审计）。
          match b.by_span.get(target_path.to_lower()) {
            Some(target_span) =>
              b.exempt_spans.push(
                (
                  group_id,
                  target_offset,
                  checked_offset(
                    target_offset, target_span, "REDEFINES target span",
                  ),
                ),
              )
            None =>
              raise InvalidLayout(
                "REDEFINES target '\{target_name}' has no storage span (line \{spec.line})",
              )
          }
        }
        None =>
          raise InvalidLayout(
            "REDEFINES target '\{target_name}' not found (line \{spec.line})",
          )
      }
    }
    None => ()
  }
  // **SYNC 对齐（2026-12-04 验收修复）**：slack 字节插在本项**之前**，
  // 并计入所属组的长度（IBM「Slack bytes within records」第 1、8 条）。
  //
  // 边界 m 来自 `sync_alignment_boundary`；**REDEFINES 视图不参与对齐** ——
  // IBM 第 7 条把这件事交给程序员：视图必须落在目标字段的偏移上，
  // 视图自己再对齐就是把两段本该重叠的字节错开。
  let mut field_base = b.cursor
  let declared_occurs = if spec.occurs <= 0 { 1 } else { spec.occurs }
  // **OCCURS ... DEPENDING ON 按运行时实际 count 展开**（2026-12-04 验收
  // 修复）。静态编译（counts 为空）用声明的上界，供 `layout` 报告最大布局；
  // decode/encode/render 用对象字段的当前值重新编译（`compile_layout_with_counts`），
  // 后续字段偏移与记录长度都按实际元素数走。
  //
  // 旧实现无条件取上界：`CNT = 2` + `TAIL X(2)` 被算成 5 个元素、TAIL@7、
  // 记录 9；IBM 上实际只占 2 个元素，TAIL@4、记录 6。错误是**静默**的
  // （exit 0，第 3..5 个元素的字节其实是 TAIL 和尾部空洞）。
  let occurs = match spec.occurs_depending_on {
    Some(dep) =>
      match b.counts.get(path.to_lower()) {
        Some(n) => {
          if n < spec.occurs_min || n > declared_occurs {
            // **行号必须是对象自己的**（review16 L4，2026-12-14）：`spec` 是
            // **含 ODO 的表项**，`dep` 是对象名。旧实现把表项的 `spec.line`
            // 挂在对象名后面 —— 对象在第 2 行、表项在第 4 行时，用户按
            // 「line 4」回 copybook 只会看到 `10 T OCCURS ... DEPENDING ON CNT.`，
            // 那行没有对象，只有引用。
            //
            // 找不到对象时（手建 spec 可以写出「DEPENDING ON 一个不存在的
            // 名字」）退回表项行号，但措辞改成 `table item on line N`：
            // 报告不再声称那是对象的行。
            let origin = match odo_object_line(b.specs, dep) {
              Some(line) => "(object '\{dep}', line \{line})"
              None => "(object '\{dep}', table item on line \{spec.line})"
            }
            raise InvalidLayout(
              "OCCURS DEPENDING ON '\{path}' has runtime count \{n}, outside the declared range \{spec.occurs_min} TO \{declared_occurs} \{origin}",
            )
          }
          n
        }
        None => declared_occurs
      }
    None => declared_occurs
  }
  // **ODO 表的下标键必须与静态布局同一套**（2026-12-09 审查）。
  //
  // 静态编译按上界展开 → 叶子键是 `R.T.A(1)..R.T.A(n)`；运行期按实际 count
  // 重编译。旧实现只在 `occurs > 1` 时展开，于是 count == 1 的 ODO 表拿到
  // **裸路径** `R.T.A`：
  //
  //   `CNT PIC 9(1). T OCCURS 1 TO 5 DEPENDING ON CNT. 10 A PIC 9(3).`
  //   CNT=1, A=123  → decode {"R.CNT":1,"R.T.A":123,...}
  //   静态索引把该值存到 `R.T.A(1)`，encode 用实际布局按 `R.T.A` 查不到
  //   → 按 Null 写默认值 → 记录变成 `F1 F0 F0 F0`，**静默 exit 0**，
  //   而 `verify` 走内存路径仍报 byte-identical。
  //
  // 判据：声明上界 > 1 的 ODO 表，即使运行时 count 是 1，也按展开形态给
  // `(1)` 下标 —— 键空间由**声明**决定，与静态布局一致；非 ODO 的
  // `OCCURS 1` 仍然走裸路径（现有行为不变）。
  //
  // **2026-12-10 评审修复：判据不能带 `spec.occurs > 1`（声明上界）。**
  // 旧判据是 `occurs > 1 || (spec.occurs > 1 && ODO)`：声明上界为 1 的
  // ODO（`OCCURS 0 TO 1` / `1 TO 1`）两条都为假，于是运行期 count=0 的
  // 条目既不被抑制也不被移除：
  //   - 组形态把 TAIL 的字节当成表元素输出（`{"R.T.A":"AB"}` 而记录里
  //     没有元素，exit 0，`verify` 仍报 byte-identical）；
  //   - 叶形态把 `occurs=0、length=0` 的条目推进 leaves，命中 encode 的
  //     `occurs < 1` 守卫，一条合法 3 字节记录被报成假越界。
  // 键空间由**声明**决定（与静态报告一致），所以只要写了 DEPENDING ON
  // 就展开；count=0 时展开 0 份 = 这些键缺席。
  let is_odo = spec.occurs_depending_on is Some(_)
  let expand_slots = occurs > 1 || is_odo
  let sync_m = match spec.pic {
    Some(pic) =>
      // **只有「自身带 REDEFINES 子句」的那一项不参与对齐**（IBM
      // 「SYNCHRONIZED clause」Table 1：REDEFINES 时「the data item that is
      // redefined must have the proper boundary alignment for the data item
      // that redefines it」——视图起点由目标决定，编译器不补 slack）。
      //
      // **不能**用继承来的 `is_redefining` 判：REDEFINES **组的下属基本项**
      // 仍然是普通基本项，IBM「Slack bytes within records」的算法是「该项
      // 之前所有基本项字节数之和 / m」，对它们照常补 slack。旧实现把
      // `is_redefining`（会向下继承）当判据，把整个重定义组的子项都跳过
      // 对齐：`05 F PIC S9(1) COMP-3. 05 V REDEFINES F. 10 K PIC S9(1)
      // COMP-3. 10 B PIC S9(4) COMP SYNC.` 里 B 被放在 @1（应为 @2），
      // 记录长度不变（9）、decode 静默读成 256（应为 42），三后端一致。
      if spec.is_synced && spec.redefines is None {
        sync_alignment_boundary(pic)
      } else {
        0
      }
    None => 0
  }
  if sync_m > 0 {
    let r = field_base % sync_m
    if r != 0 {
      field_base = checked_offset(
        field_base,
        sync_m - r,
        "SYNC slack before '\{spec.name}'",
      )
    }
  }
  // FILLER：COBOL 语义是「占字节但不进输出」——必须推进游标、参与布局，
  // 但不能进入 fields（否则它会出现在解码结果里，且多个 FILLER 会撞同一个
  // map 键）。把它登记进 all_fields（render_layout 的中间层视图仍可见其占位
  // 结构）但不进 leaves，组项转发逻辑不受影响。
  let is_filler = spec.name == "FILLER"
  let span = match spec.pic {
    Some(pic) => {
      // 叶子字段：按 PIC 公式算单元素长度。
      //
      // **叶子自带 OCCURS 也在这里摊平**（与组级摊平同一机制，回归修复）。
      // C1 修复只摊平了组级 OCCURS：组内叶子拿到 PATH(i) 键，而带自身
      // OCCURS 的叶子保留 path=R.A、occurs=3。decode_record_impl 看见
      // occurs>1 在运行时展开成 R.A(1..3)，但 render_jsonl / render_table
      // / encode 查的是裸 R.A —— 输出 {"R.A":null}、verify 字节不匹配、
      // encode 写空格。摊平必须只有一个权威实现，且发生在布局层：
      // 数据面四条路径（decode/render/jsonl/encode）就全部自动一致。
      let len = pic_byte_length(pic)
      // 叶子自带 OCCURS + SYNC：**每个元素**都要落在 m 的同相位上，
      // 因此步长向上取整到 m 的倍数（slack 追加在每元素末尾，
      // 与组级 OCCURS 同一条规则）。
      let stride = if sync_m > 0 && occurs > 1 {
        let r = len % sync_m
        if r != 0 {
          len + (sync_m - r)
        } else {
          len
        }
      } else {
        len
      }
      let total = checked_mul(stride, occurs, "field '\{spec.name}'")
      // 摊平条数守卫（CB-2026-11-23-1）：**先验后摊**。叶子自带 OCCURS
      // 的摊平循环（下方 `while k <= occurs`）物化 occurs 份叶子，物化前
      // 先验预算；超限时一个条目都不分配，微秒级拒绝。
      if occurs > 1 {
        // 叶子分支：摊平前数组里还没有本字段的任何条目，occurs 份全部
        // 即将物化，预算按 occurs 全额计。
        check_expansion_budget(b, occurs.to_int64(), "field '\{spec.name}'")
      }
      // 全量预算（含 FILLER）：旧检查只看 b.leaves，FILLER 不进 leaves，
      // 多个 `FILLER ... OCCURS 2000000` 会在循环里物化数千万条后才由末尾
      // 汇总拒绝（review19）。这里在物化前按实际将产生的条目累计。
      let predicted = b.flattened + occurs.to_int64()
      if predicted > OCCURS_EXPANSION_LIMIT {
        raise InvalidLayout(
          "field '\{spec.name}': OCCURS would flatten to at least \{predicted} field entries (including FILLER), exceeding the flattening limit \{OCCURS_EXPANSION_LIMIT}; reduce OCCURS counts or field sizes",
        )
      }
      let fl = FieldLayout::{
        name: spec.name,
        path,
        offset: field_base,
        byte_length: len,
        occurs,
        total_length: total,
        pic,
        level: spec.level,
        redefine_group: group_id,
        is_redefining,
        declares_redefines: declares,
        is_synced: spec.is_synced,
        is_group: false,
      }
      if expand_slots {
        // 展开成 occurs 份独立叶子：offset 逐元素推进，键带 1 起始下标，
        // occurs 归 1（数据面不再看到任何展开语义）。第 1 份同时登记
        // 裸路径别名（by_name），手写 JSON 用裸路径仍能命中第一个元素。
        let mut k = 1
        while k <= occurs {
          let expanded : FieldLayout = {
            ..fl,
            offset: field_base + (k - 1) * stride,
            path: "\{path}(\{k})",
            occurs: 1,
            total_length: len,
          }
          if !is_filler {
            b.leaves.push(expanded)
          }
          b.all.push(expanded)
          k = k + 1
        }
      } else {
        if !is_filler {
          b.leaves.push(fl)
        }
        b.all.push(fl)
      }
      b.flattened = predicted
      if spec.has_occurs || is_odo {
        let spans = match b.table_spans.get(path.to_lower()) {
          Some(xs) => xs
          None => {
            let xs : Array[(Int32, Int32)] = []
            b.table_spans[path.to_lower()] = xs
            xs
          }
        }
        spans.push(
          (
            field_base,
            checked_offset(field_base, total, "table span of '\{spec.name}'"),
          ),
        )
      }
      if !is_filler {
        b.by_name[path.to_lower()] = field_base
        b.by_span[path.to_lower()] = total
      }
      b.cursor = checked_offset(field_base, total, "field '\{spec.name}' span")
      total
    }
    None => {
      // **运行期 count=0 的 ODO 组：不递归/不物化子项**（review20）。
      // 旧实现先完整编译内部（可能含 2,000,000 个固定 OCCURS），再在外层
      // 预算乘法里乘 0；内部预算已经先误拒，且大内表会被物化。
      if occurs == 0 {
        let fl = FieldLayout::{
          name: spec.name,
          path,
          offset: field_base,
          byte_length: 0,
          occurs: 0,
          total_length: 0,
          pic: group_pic(0),
          level: spec.level,
          redefine_group: group_id,
          is_redefining,
          declares_redefines: declares,
          is_synced: spec.is_synced,
          is_group: true,
        }
        b.all.push(fl)
        if spec.has_occurs || is_odo {
          let xs : Array[(Int32, Int32)] = [(field_base, field_base)]
          b.table_spans[path.to_lower()] = xs
        }
        b.by_name[path.to_lower()] = field_base
        b.by_span[path.to_lower()] = 0
        b.cursor = if spec.redefines is Some(_) { save } else { field_base }
        return 0
      }
      // 组项：递归子项，组单次跨度 = 组内游标推进量。
      //
      // **OCCURS n>1 的组必须把组内叶子展开成 n 份**（C1）。
      // 旧实现只在布局层算对总长度，数据面（decode/encode）面对的
      // leaves 里每组字段只有第 0 次出现的条目 —— `OCCURS 5` 的记录
      // 有 4/5 的数据被静默丢弃。
      //
      // 展开方法：记下递归前的叶子数，递归后得到单元素跨度 inner，
      // 把这批新叶子重写为 occurs 份 —— 第 i 份的 offset 加 i*inner，
      // 路径加 `(i)` 后缀（1 起始），occurs 归 1（下游不再需要展开）。
      // FieldLayout 是不可变值，但 Builder.leaves 是可变数组，可以
      // 在编译期整体替换。
      //
      // **下标序列**（R2）：嵌套 OCCURS 摊平必须把外层下标也带上。
      // 递归期间组内叶子已经携带了**内层**已拼好的下标后缀
      // （`...X(1)`、`...X(2)`，由更深的组写入），本层展开时要把
      // 本层下标拼在**最前**：leaf 的新后缀 = "(i)" + leaf 原后缀。
      // 展开顺序 = 存储顺序（外层先行、内层跟随），所以 offset 为
      // base + rel + (k-1)*inner。唯一权威实现收敛在布局层这里，
      // decode/render/encode 拿到的键名自动一致。
      let leaf_mark = b.leaves.length()
      let all_mark = b.all.length()
      let flat_mark = b.flattened
      let table_keys_before : Map[String, Bool] = Map([])
      for k in b.table_spans.keys() {
        table_keys_before[k] = true
      }
      // 递归期间新增的 REDEFINES 豁免区间（2026-11-17-b 审计）：豁免是在
      // `compile_field` 处理 REDEFINES 时按**当前元素**的绝对偏移登记的，
      // 而组级 OCCURS 的摊平发生在递归之后 —— 不把这份区间一起按元素复制，
      // 第 2..n 个元素的视图就会落进「不同组、重叠、无豁免」的判据里，
      // 一份合法 copybook 被整个拒收（同一结构去掉 OCCURS 却能通过）。
      let span_mark = b.exempt_spans.length()
      // 组内子项编译会把 `max_end` 推到「单个元素」的末端。当运行时
      // `occurs == 0`（`OCCURS 0 TO n` 的 count=0）时，这个组占 **0** 字节，
      // 单元素末端的那些字节不属于本记录 —— 不撤回就会把记录长度撑成
      // `field_base + inner`（2026-12-10 修正：`OCCURS 0 TO 5` count=0 记录
      // 本该 2 字节，却被算成 4 字节，decode 直接 RecordTooShort）。
      let save_max_before = b.max_end
      for child in spec.children {
        let _ = compile_field(
          b, child, path, groups, group_id, is_redefining, false,
        )
      }
      let mut inner = b.cursor - field_base
      // **OCCURS 组的元素尺寸取「目标跨度」与「视图末端」的较大者**
      // （D3，2026-12-04 验收修复；IBM「REDEFINES clause」+「Slack bytes
      // within records」）。
      //
      // 视图在**同一个组元素内部**不让后续兄弟前移（cursor 不动）；但
      // `OCCURS n` 的每个 occurrence 是一块独立存储，元素尺寸必须容得下
      // 组内最长的重定义视图，否则第 2..n 个元素会从视图中间开始、和上一个
      // 元素的视图字节重叠。所以只在 `occurs > 1` 时把元素尺寸抬到
      // `max(cursor 跨度, 组内字段末端)`；`occurs == 1` 时组不重复，后续
      // 兄弟仍从目标末端开始（D3 的 C@4）。
      if occurs > 1 {
        let mut hi = field_base.to_int64()
        let mut j = all_mark
        while j < b.all.length() {
          let lf = b.all[j]
          let e = lf.offset.to_int64() + lf.total_length.to_int64()
          if e > hi {
            hi = e
          }
          j = j + 1
        }
        let hi_rel = hi - field_base.to_int64()
        if hi_rel > inner.to_int64() {
          inner = hi_rel.to_int()
        }
      }
      // **组级 OCCURS + 组内含 SYNC 项：组元素长度向上取整到组内最大 m**
      // （IBM「Slack bytes within records」最后一段：先算含内部 slack 的组
      // 长度，再除以组内任一基本项要求的**最大** m；余数非 0 就补 m-r 字节，
      // 追加在**每个组元素末尾**）。
      //
      // 不补这一段的后果：第 2 个元素的 SYNC 字段落在与第 1 个不同的相位上，
      // 于是「只有第一份 OCCURS 能解、其余全错位」—— 单个元素看起来完全正常，
      // 这也是它比元素内部的 slack 更难发现的原因。
      // 判据不只 `occurs > 1`（review18 L1）：ODO 的运行期 count=1 与显式
      // `OCCURS 1 TIMES` 的组仍然「带 OCCURS」，每个 occurrence 末尾都要补
      // 尾部 slack；只看运行时份数会把 count=1 的 SYNC 组算短、后续字段前移。
      let group_has_occurs = occurs > 0 &&
        (occurs > 1 || spec.has_occurs || is_odo)
      if group_has_occurs {
        let mut max_m = 0
        // **D1（2026-12-04 验收修复）**：最大 m 必须取「组内**任一**基本项」，
        // FILLER 也是基本项（有 PIC、占字节）—— IBM「Slack bytes within
        // records」原文是 "the largest m required by **any elementary item**
        // within the group"。旧实现只扫 `leaves`（可解码叶子），FILLER 不进
        // `leaves`，于是组内唯一/最大的 SYNC 项是 FILLER 时 max_m = 0，尾部
        // slack 不补：`05 T OCCURS 2 TIMES. 10 X1 X(1). 10 FILLER S9(5) COMP
        // SYNC.` 实测 15 字节、X1(2)@8，而 IBM 是 17、X1(2)@9。
        //
        // `all` 含组项与 FILLER；组项的合成 PIC 是 `X(n) DISPLAY`，m=0 不会
        // 污染最大值，所以这里扫 `all` 的本次递归新增区间即可。重复的展开
        // 条目来自内层 OCCURS，只可能重复同一个 m —— max 幂等，不会像之前
        // 担心的那样把步长撑大。
        let mut i = all_mark
        while i < b.all.length() {
          let lf = b.all[i]
          // **只取基本项**（review32）：IBM「Slack bytes within records」原文是
          // "the largest m required by **any elementary item** within the group"。
          // 组项不是基本项，即使它被声明 SYNC 也不参与尾部 slack 的 m 计算。
          // 旧实现只判 `is_synced`，靠「组项合成 PIC 恒为 X(n) DISPLAY、m=0」
          // 这一巧合兜底；显式排除 `is_group` 与 sync_summary 的 `qualifies`
          // 同源，不再依赖合成 PIC 的 usage。
          if lf.is_synced && !lf.is_group {
            let m = sync_alignment_boundary(lf.pic)
            if m > max_m {
              max_m = m
            }
          }
          i = i + 1
        }
        if max_m > 0 {
          let r = inner % max_m
          if r != 0 {
            inner = checked_offset(
              inner,
              max_m - r,
              "OCCURS group trailing slack of '\{spec.name}'",
            )
          }
        }
      }
      let total = checked_mul(inner, occurs, "group '\{spec.name}'")
      // 外层 OCCURS 的每份 occurrence 里，内层表项也各有自己的绝对区间：
      // 把本次递归新增的 table_spans 整体平移 `(k-1)*inner` 复制（与
      // exempt_spans 同款）。只保留这一处区间会让嵌套表的第二份起的对象
      // 相交漏检（review20）。
      if occurs > 1 {
        let new_keys : Array[String] = []
        for k in b.table_spans.keys() {
          if !table_keys_before.contains(k) {
            new_keys.push(k)
          }
        }
        for key in new_keys {
          match b.table_spans.get(key) {
            Some(spans) => {
              let original = spans.length()
              let mut occ = 2
              while occ <= occurs {
                let shift = (occ - 1) * inner
                let mut j = 0
                while j < original {
                  let (ts, te) = spans[j]
                  spans.push(
                    (
                      checked_offset(ts, shift, "table span of '\{spec.name}'"),
                      checked_offset(te, shift, "table span of '\{spec.name}'"),
                    ),
                  )
                  j = j + 1
                }
                occ = occ + 1
              }
            }
            None => ()
          }
        }
      }
      if occurs == 0 {
        // 组占 0 字节：丢弃子项编译推进的高水位，记录末端回到进组之前。
        b.max_end = save_max_before
      }

      // 摊平组级 OCCURS：把递归期间新增的每个叶子重写为 occurs 份。
      // 叶子分支已保证新叶子 occurs==1（叶子自带 OCCURS 同样在叶子分支
      // 摊平），所以这里的展开总是安全的。
      // 摊平条数守卫（CB-2026-11-23-1）：**先验后摊**。组级摊平把递归
      // 期间新增的每个叶子重写为 occurs 份，物化前先验预算；嵌套组逐层
      // 累加（预算按当前叶子总数计），`31623 x 31623` 这类乘积爆炸形态
      // 在第一处超限的层被拦下。
      if occurs > 1 {
        let src_count = b.leaves.length() - leaf_mark
        check_expansion_budget(
          b,
          src_count.to_int64() * (occurs - 1).to_int64(),
          "group '\{spec.name}'",
        )
      }
      // 全量预算（含 FILLER、按实际 occurs 计）：递归已为单份 occurrence
      // 累计了基本项条目数，这里按实际份数放大并在任何组展开之前核验。
      let single_flat = b.flattened - flat_mark
      let predicted = flat_mark + single_flat * occurs.to_int64()
      if predicted > OCCURS_EXPANSION_LIMIT {
        raise InvalidLayout(
          "group '\{spec.name}': OCCURS would flatten to at least \{predicted} field entries (including FILLER), exceeding the flattening limit \{OCCURS_EXPANSION_LIMIT}; reduce OCCURS counts or field sizes",
        )
      }
      b.flattened = predicted
      if expand_slots {
        if occurs == 1 {
          // count=1（ODO 1 TO n 运行期 1、0 TO 1 等）：只需把路径改成 `(1)`
          // 后缀，不能逐叶 remove+insert（那会把整个子树重写 O(k²)，4 万
          // 个子叶实测 19s，review20）。
          let mut i = leaf_mark
          while i < b.leaves.length() {
            let leaf = b.leaves[i]
            let (base_path, inner_suffix) = split_index_suffix(leaf.path)
            b.leaves[i] = {
              ..leaf,
              path: "\{base_path}(1)\{inner_suffix}",
              occurs: 1,
              total_length: leaf.byte_length,
            }
            i = i + 1
          }
        } else if occurs > 1 {
          // 先把本次组新增的源叶子弹出，再按原顺序展开追加（review21）。
          // 旧实现对每个叶子 remove+insert，搬移尾部剩余源叶子 O(L²×N)。
          let source : Array[FieldLayout] = []
          while b.leaves.length() > leaf_mark {
            match b.leaves.pop() {
              Some(x) => source.push(x)
              None => break
            }
          }
          let mut idx = source.length()
          while idx > 0 {
            idx = idx - 1
            let leaf = source[idx]
            if leaf.occurs > 1 {
              // 防御：不应到达；保留原样避免错位
              b.leaves.push(leaf)
              continue
            }
            let rel = leaf.offset - field_base
            let (base_path, inner_suffix) = split_index_suffix(leaf.path)
            let mut k = 1
            while k <= occurs {
              let expanded : FieldLayout = {
                ..leaf,
                offset: field_base + rel + (k - 1) * inner,
                path: "\{base_path}(\{k})\{inner_suffix}",
                occurs: 1,
                total_length: leaf.byte_length,
              }
              let expanded_end = expanded.offset.to_int64() +
                expanded.byte_length.to_int64()
              if expanded_end > b.max_end {
                b.max_end = expanded_end
              }
              b.leaves.push(expanded)
              k = k + 1
            }
          }
          // 豁免区间同样按元素复制（2026-11-17-b 审计）：递归期间登记的
          // `(组 id, 目标起点, 目标终点)` 只对第 1 个元素成立，第 k 个元素的
          // 同一段存储整体平移 `(k-1)*inner`。
          let added = b.exempt_spans.length() - span_mark
          if added > 0 {
            let mut k = 2
            while k <= occurs {
              let shift = (k - 1) * inner
              let mut j = 0
              while j < added {
                let (g, ts, te) = b.exempt_spans[span_mark + j]
                b.exempt_spans.push(
                  (
                    g,
                    checked_offset(ts, shift, "REDEFINES exempt span"),
                    checked_offset(te, shift, "REDEFINES exempt span"),
                  ),
                )
                j = j + 1
              }
              k = k + 1
            }
          }
        }
      }

      let fl = FieldLayout::{
        name: spec.name,
        path,
        offset: field_base,
        byte_length: inner,
        occurs,
        total_length: total,
        pic: group_pic(inner),
        level: spec.level,
        redefine_group: group_id,
        is_redefining,
        declares_redefines: declares,
        is_synced: spec.is_synced,
        is_group: true,
      }
      b.all.push(fl)
      if spec.has_occurs || is_odo {
        let spans = match b.table_spans.get(path.to_lower()) {
          Some(xs) => xs
          None => {
            let xs : Array[(Int32, Int32)] = []
            b.table_spans[path.to_lower()] = xs
            xs
          }
        }
        spans.push(
          (
            field_base,
            checked_offset(field_base, total, "table span of '\{spec.name}'"),
          ),
        )
      }
      b.by_name[path.to_lower()] = field_base
      b.by_span[path.to_lower()] = total
      b.cursor = checked_offset(field_base, total, "group '\{spec.name}' span")
      // all_mark 之后新增的子项条目保持原样（渲染组结构用），
      // 但数据面只看 leaves，已经展开完毕。
      ignore(all_mark)
      total
    }
  }
  // **记录末端取高水位**（D3，2026-12-04 验收修复）：视图不推进 cursor，
  // 但它可能比目标更长；记录长度必须是 max(目标+后续, 视图末端)。
  let field_end = field_base.to_int64() + span.to_int64()
  if field_end > b.max_end {
    b.max_end = field_end
  }
  // **REDEFINES 视图不得推进游标**（D3，2026-12-04 验收修复）：IBM 的
  // REDEFINES 是「同一段存储的另一种描述」，不分配新存储。目标 A 之后出现的
  // C 从 A 的末端开始（不是视图末端）。旧实现取 `max(save, 视图末端)`，
  // 于是视图更长时 C 被静默推到视图之后：
  //
  //     05 A PIC X(4). 05 B REDEFINES A PIC X(6). 05 C PIC X(1).
  //     IBM: C@4、记录 max(4+1, 6) = 6；旧实现 C@6、记录 7。
  //
  // 记录末端已经由 `max_end` 单独记住，所以这里无条件恢复 `save`。
  if spec.redefines is Some(_) {
    b.cursor = save
  }
  span
}

///|
/// 收集所有声明的基本叶子（非 FILLER、非 77）的 `(名字, 无下标完整路径)`。
/// 不按 OCCURS 展开——条目数与声明数同阶，供模板布局恢复名字/歧义/富余键
/// 判定（review21）。
fn collect_declared_leaf_names(
  specs : Array[FieldSpec],
  prefix : String,
  out : Array[(String, String)],
) -> Unit {
  for s in specs {
    if s.level == 77 {
      continue
    }
    let path = if prefix == "" { s.name } else { prefix + "." + s.name }
    if s.children.length() == 0 {
      if s.pic is Some(_) && s.name.to_lower() != "filler" {
        out.push((s.name, path))
      }
    } else {
      collect_declared_leaf_names(s.children, path, out)
    }
  }
}

///|
/// 不依赖运行期 count 的重复路径检查：在编译前发现同一父项下会产出同路径
/// 的声明（review21）。补上 count=0 早退会跳过的结构校验。
fn check_unique_declared_leaf_paths(
  specs : Array[FieldSpec],
) -> Unit raise ParseError {
  let entries : Array[(String, String)] = []
  collect_declared_leaf_names(specs, "", entries)
  let seen : Map[String, Bool] = Map([])
  for e in entries {
    let key = e.1.to_lower()
    if seen.contains(key) {
      raise InvalidLayout(
        "duplicate field path '\{e.1}': a record layout must give every decodable leaf a unique path",
      )
    }
    seen[key] = true
  }
}

///|
fn parse_subscript_list(suffix : String) -> Array[Int32]? {
  let cs = suffix.to_array()
  let n = cs.length()
  let out : Array[Int32] = []
  let mut i = 0
  while i < n {
    if cs[i] != '(' {
      return None
    }
    i = i + 1
    let start = i
    // 规范下标：十进制正整数且无前导零（`(01)` 不是合法键拼写）。
    if i < n && cs[i] == '0' {
      return None
    }
    let mut v : Int64 = 0L
    while i < n && is_digit_char(cs[i]) {
      v = v * 10L + (cs[i].to_int() - '0'.to_int()).to_int64()
      if v > 2147483647L {
        return None
      }
      i = i + 1
    }
    if i == start || i >= n || cs[i] != ')' || v <= 0L {
      return None
    }
    out.push(v.to_int())
    i = i + 1
  }
  Some(out)
}

///|
fn find_declared_leaf_info(
  specs : Array[FieldSpec],
  prefix : String,
  want : String,
  dims : Array[Int32],
) -> (PicClause, Array[Int32])? {
  for s in specs {
    if s.level == 77 {
      continue
    }
    let path = if prefix == "" { s.name } else { prefix + "." + s.name }
    let dims2 : Array[Int32] = []
    for d in dims {
      dims2.push(d)
    }
    // 与 compile_field 的 expand_slots 同源：只有 occurs>1 或 ODO 才产出
    // 下标维度；显式 OCCURS 1 不产。
    if s.occurs > 1 || s.occurs_depending_on is Some(_) {
      dims2.push(if s.occurs <= 0 { 1 } else { s.occurs })
    }
    if s.children.length() == 0 {
      if s.pic is Some(pic) && s.name.to_lower() != "filler" && path == want {
        return Some((pic, dims2))
      }
    } else {
      match find_declared_leaf_info(s.children, path, want, dims2) {
        Some(found) => return Some(found)
        None => ()
      }
    }
  }
  None
}

///|
/// 一个带下标的完整字段路径是否在声明的 COPYBOOK 结构里存在（不依赖模板
/// 布局是否物化了该 count 的元素）。仅用于 ODO 富余键/渲染对账（review21）。
fn declared_indexed_path_pic(layout : RecordLayout, key : String) -> PicClause? {
  if layout.source_specs.length() == 0 {
    return None
  }
  let (base, suffix) = split_index_suffix(key)
  if suffix == "" {
    return None
  }
  let want = base
  match find_declared_leaf_info(layout.source_specs, "", want, []) {
    Some(found) => {
      let (pic, dims) = found
      match parse_subscript_list(suffix) {
        Some(idxs) =>
          if idxs.length() != dims.length() {
            None
          } else {
            let mut ok = true
            for i, idx in idxs {
              if idx < 1 || idx > dims[i] {
                ok = false
              }
            }
            if ok {
              Some(pic)
            } else {
              None
            }
          }
        None => None
      }
    }
    None => None
  }
}

///|
/// 声明的只读查询索引：一次递归收集全部叶子（O(声明数)），之后下标键/裸别名
/// 查询都是 O(1)（review25 性能）。
priv struct DeclaredIndex {
  leaves : Map[String, (PicClause, Array[Int32])]
  aliases : Map[String, (String, PicClause)]
}

///|
fn collect_declared_leaf_full(
  specs : Array[FieldSpec],
  prefix : String,
  dims : Array[Int32],
  out : Array[(String, String, PicClause, Array[Int32])],
) -> Unit {
  for s in specs {
    if s.level == 77 {
      continue
    }
    let path = if prefix == "" { s.name } else { prefix + "." + s.name }
    let dims2 : Array[Int32] = []
    for d in dims {
      dims2.push(d)
    }
    if s.occurs > 1 || s.occurs_depending_on is Some(_) {
      dims2.push(if s.occurs <= 0 { 1 } else { s.occurs })
    }
    if s.children.length() == 0 {
      match s.pic {
        Some(pic) =>
          if s.name.to_lower() != "filler" {
            out.push((s.name, path, pic, dims2))
          }
        None => ()
      }
    } else {
      collect_declared_leaf_full(s.children, path, dims2, out)
    }
  }
}

///|
fn build_declared_index(layout : RecordLayout) -> DeclaredIndex {
  let leaves : Map[String, (PicClause, Array[Int32])] = Map([])
  let aliases : Map[String, (String, PicClause)] = Map([])
  let name_info : Map[String, (String, PicClause)] = Map([])
  let name_count : Map[String, Int32] = Map([])
  let entries : Array[(String, String, PicClause, Array[Int32])] = []
  collect_declared_leaf_full(layout.source_specs, "", [], entries)
  for e in entries {
    let (name, path, pic, dims) = e
    leaves[path] = (pic, dims)
    let mut target = path
    let mut i = 0
    while i < dims.length() {
      target = target + "(1)"
      i = i + 1
    }
    aliases[path] = (target, pic)
    match name_info.get(name) {
      None => {
        name_info[name] = (target, pic)
        name_count[name] = 1
      }
      Some(_) => name_count[name] = name_count.get(name).unwrap_or(0) + 1
    }
  }
  for name in name_count.keys() {
    if name_count.get(name) == Some(1) {
      match name_info.get(name) {
        Some(info) => aliases[name] = info
        None => ()
      }
    }
  }
  { leaves, aliases, }
}

///|
fn declared_index_target(
  index : DeclaredIndex,
  key : String,
) -> (String, PicClause)? {
  let (base, suffix) = split_index_suffix(key)
  if suffix == "" {
    return index.aliases.get(key)
  }
  match index.leaves.get(base) {
    Some(pair) => {
      let (pic, dims) = pair
      match parse_subscript_list(suffix) {
        Some(idxs) =>
          if idxs.length() != dims.length() {
            None
          } else {
            let mut ok = true
            for i, idx in idxs {
              if idx < 1 || idx > dims[i] {
                ok = false
              }
            }
            if ok {
              Some((key, pic))
            } else {
              None
            }
          }
        None => None
      }
    }
    None => None
  }
}

///|
///  - 带下标且在声明域内 → 原键；
///  - 裸完整路径 / 裸名且唯一 → 该边界的第一个元素路径（补 `(1)`×维度）；
///  - 其它 → None。
fn declared_key_target(
  layout : RecordLayout,
  key : String,
) -> (String, PicClause)? {
  match declared_indexed_path_pic(layout, key) {
    Some(pic) => return Some((key, pic))
    None => ()
  }
  let (base, suffix) = split_index_suffix(key)
  if suffix != "" || layout.source_specs.length() == 0 {
    return None
  }
  let entries : Array[(String, String)] = []
  collect_declared_leaf_names(layout.source_specs, "", entries)
  let want = base
  let has_dot = base.contains(".")
  let bases : Array[String] = []
  for e in entries {
    let (name, path) = e
    if path == want || (!has_dot && name == want) {
      if !bases.contains(path) {
        bases.push(path)
      }
    }
  }
  if bases.length() != 1 {
    return None
  }
  let bpath = bases[0]
  match find_declared_leaf_info(layout.source_specs, "", bpath, []) {
    Some(found) => {
      let (pic, dims) = found
      let mut target = bpath
      let mut i = 0
      while i < dims.length() {
        target = target + "(1)"
        i = i + 1
      }
      Some((target, pic))
    }
    None => None
  }
}

///|
/// 一次递归收集所有非 FILLER 声明叶子的 `(路径, 各维 OCCURS 上界)`。
fn collect_declared_leaf_dims(
  specs : Array[FieldSpec],
  prefix : String,
  dims : Array[Int32],
  out : Array[(String, Array[Int32])],
) -> Unit {
  for s in specs {
    if s.level == 77 {
      continue
    }
    let path = if prefix == "" { s.name } else { prefix + "." + s.name }
    let dims2 : Array[Int32] = []
    for d in dims {
      dims2.push(d)
    }
    if s.occurs > 1 || s.occurs_depending_on is Some(_) {
      dims2.push(if s.occurs <= 0 { 1 } else { s.occurs })
    }
    if s.children.length() == 0 {
      if s.pic is Some(_) && s.name.to_lower() != "filler" {
        out.push((path, dims2))
      }
    } else {
      collect_declared_leaf_dims(s.children, path, dims2, out)
    }
  }
}

///|
/// 这份布局是否是「ODO 模板布局」：有 ODO 但至少一个声明叶子的最大下标
/// 路径没有出现在 layout.fields 里（声明上界未物化，例如最小 count 模板或
/// 运行期缩小的布局）。正常静态布局所有声明上界路径齐全，返回 false
/// （review22）。O(n) 单趟：每叶只遍历一次声明树（review24 性能修复）。
fn layout_is_odo_template(layout : RecordLayout) -> Bool {
  if !layout_has_odo(layout) || layout.source_specs.length() == 0 {
    return false
  }
  let present : Map[String, Bool] = Map([])
  for f in layout.fields {
    present[f.path] = true
  }
  let leaves : Array[(String, Array[Int32])] = []
  collect_declared_leaf_dims(layout.source_specs, "", [], leaves)
  // FILLER-only 的 ODO 表没有可解码叶子，按 ODO 项本身判定（review23）。
  // 叶子路径的前缀集合一次建成 O(总路径长度)，避免 #ODO × #叶子 扫描
  // （review25）。
  let leaf_set : Map[String, Bool] = Map([])
  let under : Map[String, Bool] = Map([])
  for e in leaves {
    leaf_set[e.0] = true
    let sb = StringBuilder()
    for ch in e.0.to_array() {
      if ch == '.' {
        under[sb.to_string()] = true
      }
      sb.write_char(ch)
    }
  }
  let pairs : Array[(String, String)] = []
  collect_odo_spec_pairs(layout.source_specs, "", pairs)
  for pair in pairs {
    if !leaf_set.contains(pair.0) && !under.contains(pair.0) {
      return true
    }
  }
  for e in leaves {
    let (path, dims) = e
    if dims.length() > 0 {
      let mut max_path = path
      for d in dims {
        max_path = max_path + "(" + d.to_string() + ")"
      }
      if !present.contains(max_path) {
        return true
      }
    }
  }
  false
}

///|
/// 由一个 PIC 与路径构造只用于渲染/解析的最小字段布局（无存储位置语义）。
fn synthetic_field_layout(path : String, pic : PicClause) -> FieldLayout {
  let (base, _) = split_index_suffix(path)
  {
    name: last_name_segment(base),
    path,
    offset: 0,
    byte_length: 0,
    occurs: 1,
    total_length: 0,
    pic,
    level: 0,
    redefine_group: 0,
    is_redefining: false,
    declares_redefines: false,
    is_group: false,
    is_synced: false,
  }
}

///|
/// 校验叶子路径唯一（CB-20）。
///
/// 解码结果是以 `FieldLayout.path` 为键的 map，`encode` / `render_jsonl` /
/// `render_table` 也都按同一份 path 查找。**两个叶子拿到相同 path 时它们
/// 在数据面上不可区分**：map 后写覆盖先写，于是 decode 静默丢字段、
/// encode 把同一个值写进两个偏移。
///
/// 触发形态（两处都是 README/API 声明要支持的输入形态，因此必须在编译期
/// 拦下而不是运行期去重）：
///   - 多个 `01` 同名（隐式重定义：每个 01 都从偏移 0 开始，各自的 `05 A`
///     都编译成 `R.A`）；
///   - 同名兄弟组（`05 G. 10 X.` 出现两次）→ `R.G.X` 重复。
///
/// 按项目第一原则「绝不静默修正」，这**不是**加后缀去重，而是显式报错：
/// 一份自相矛盾的 copybook 应当是编译错误，而不是"看起来能用"的数据。
///
/// 不误杀的情形：不同组下的同名字段（`G1.A` / `G2.A`）、OCCURS 展开后的
/// `A(1)` / `A(2)`、REDEFINES 视图与目标的各自路径 —— 它们的 path 互不相同。
fn check_unique_leaf_paths(
  leaves : Array[FieldLayout],
) -> Unit raise ParseError {
  let seen : Map[String, Int32] = Map([])
  for f in leaves {
    let key = f.path.to_lower()
    match seen.get(key) {
      None => seen[key] = f.offset
      Some(first_offset) =>
        raise InvalidLayout(
          "duplicate field path '\{f.path}' (offsets \{first_offset} and \{f.offset}): a record layout must give every decodable leaf a unique path",
        )
    }
  }
}

///|
/// 把一整个 copybook（`Array[FieldSpec]`，每个 01 一项）编译成 `RecordLayout`。
///
/// 记录名取**第一个** 01；**多个 01 是 IBM 的"隐式重定义"**
/// （IBM「REDEFINES clause」：When more than one level-01 entry is written
/// subordinate to an FD entry, a condition known as implicit redefinition
/// occurs. That is, the second level-01 entry implicitly redefines the storage
/// allotted for the first entry.）：**每个 01 都从偏移 0 开始**，记录长度取
/// 各 01 的**最大值**，`all_fields` 里保留全部项。
///
/// 因此它们**不是并列拼接**（偏移连续、长度相加）—— 那是 2026-12-04（D4）
/// 之前的行为，会把第二个 01 的所有字段与记录长度都算错。`fields` 里同偏移
/// 会有多条（两个 01 各自的叶子），这与 REDEFINES 视图的呈现一致。
///
/// `level-77` 项是 stand-alone item（IBM 把它分配在 WORKING-STORAGE），同样
/// 从 0 开始，且在有 01 时**不属于**这条记录：不进 `fields`、不参与记录长度
/// （详见 `compile_layout_with_counts` 里的说明）。
///
/// 一条记录一份布局是这个 API 的契约；多记录型文件请按记录型分别建布局。
pub fn compile_layout(
  specs : Array[FieldSpec],
) -> RecordLayout raise ParseError {
  compile_layout_with_counts(specs, Map([]))
}

///|
/// 按运行时 `OCCURS ... DEPENDING ON` 实际次数重新编译布局。
///
/// `counts` 的键是**小写完整路径**（与 `FieldLayout.path` 同一套名字），值是
/// 该 ODO 项的当前元素数。没有列出的 ODO 项按声明的上界处理 —— 这是
/// `layout` 子命令的静态报告口径（最大布局）。
///
/// 调用方：decode / encode / render_jsonl 在解析出对象字段后重新编译一次，
/// 使 ODO 后续字段的偏移与记录长度按实际 count 走（IBM「OCCURS DEPENDING
/// ON clause」：超出对象当前值的occurrence 内容未定义，实际参与操作的只有
/// `integer-1 .. 对象值` 这一段）。不再是「按上界静默展开」。
///
/// **这只是 `compile_layout_with_counts_mode(specs, counts, Hfp)` 的薄包装**
/// （2026-12-14 第十六轮评审 L1）：重编译同样要带浮点模式，否则含 ODO 的
/// copybook 上 `--float-mode ieee` 会被这一趟悄悄换回 HFP（见新函数的说明）。
/// 保留旧签名是为了不让既有调用点在一个版本里编译失败；它现在是 `pub`，
/// 语义固定为 `Hfp`（IBM 主机默认），需要别的模式请直接调 `_mode` 变体。
pub fn compile_layout_with_counts(
  specs : Array[FieldSpec],
  counts : Map[String, Int32],
) -> RecordLayout raise ParseError {
  compile_layout_with_counts_mode(specs, counts, Hfp)
}

///|
/// 将手建 `FieldSpec` 树的组级 `SYNC` 向下补齐（review17 L1）。
///
/// parser 的 `build_children` 已把组级 `SYNC` 用 OR 下传到每个子项
/// （parser.mbt 的 `down_sync = e.is_synced || inherited_sync`），所以对
/// parse 出来的树重复做是恒等的（OR 幂等）。手建树只把组项的 `is_synced`
/// 置真、子项保持 false 时，compile_field 只看 `spec.is_synced`，组级声明
/// 会被静默吞掉，导致对齐后的偏移/长度与 parse 版不同。
///
/// 规则与 parser 同形：每一层的下传值 = 本项声明 OR 上层下传；子项拿到它。
/// 返回归一化后的新数组，不修改调用方传入的 specs（`FieldSpec` 不可变，
/// 但 `children` 数组是共享引用）。
fn inherit_group_sync(
  specs : Array[FieldSpec],
  inherited : Bool,
) -> Array[FieldSpec] {
  let out : Array[FieldSpec] = []
  for s in specs {
    let sync = s.is_synced || inherited
    let kids = if s.children.length() > 0 {
      inherit_group_sync(s.children, sync)
    } else {
      s.children
    }
    out.push({ ..s, children: kids, is_synced: sync, })
  }
  out
}

///|
/// 按运行时 `OCCURS ... DEPENDING ON` 实际次数 + 指定浮点表示重新编译布局。
///
/// **为什么 mode 必须进来**（第十六轮评审 L1，静默错值）：旧的重编译收尾
/// 写死 `float_mode: Hfp`，于是
///
///     01 R. / 05 N PIC 9(1). / 05 T OCCURS 0 TO 3 TIMES DEPENDING ON N.
///     / 10 F1 COMP-1.        +  --float-mode ieee
///
/// 上写出 `41 18 00 00`（HFP 1.5）并读回 `0.046875` —— 同一条 copybook 去掉
/// ODO 却是 `3F C0 00 00`（IEEE）。`verify` 因为两侧同错还报 byte-identical。
/// COMP-1/COMP-2 的字节是**数据源属性**（`RecordLayout.float_mode`），重编译
/// 不是「换一份数据源」，所以必须沿用调用方声明的模式。
///
/// `counts` 的键与语义同 `compile_layout_with_counts`（小写完整路径 → 该 ODO
/// 项当前元素数；缺项按声明上界）。
pub fn compile_layout_with_counts_mode(
  specs : Array[FieldSpec],
  counts : Map[String, Int32],
  float_mode : FloatMode,
) -> RecordLayout raise ParseError {
  if specs.length() == 0 {
    raise InvalidLayout("empty copybook: no fields")
  }
  // review17 L1：手建树的组级 SYNC 也要向下继承（与 parser 幂等）。
  let specs = inherit_group_sync(specs, false)
  let groups = collect_redefine_groups(specs)
  // REDEFINES 形态校验（CB-B10）：父项约束在编译前就能判（纯结构问题），
  // 长度/重叠约束要等偏移算完才判。两者都报 InvalidLayout，与既有的
  // 「REDEFINES target not found」同一错误类，CLI 文案一致。
  check_redefine_parentage(specs)
  // 同名 level-01 记录会让隐式重定义的视图身份失效（按名字判视图 vs 按位置），
  // 并由默认值覆盖主视图的值；数据名在唯一父项下必须唯一（review19）。
  let seen_01 : Map[String, Bool] = Map([])
  for s in specs {
    if s.level == 1 {
      let k = s.name.to_lower()
      if seen_01.contains(k) {
        raise InvalidLayout(
          "duplicate level-01 data name '\{s.name}' (line \{s.line}): two level-01 records must have distinct names; a same-named second record is neither a qualified field nor an implicit-redefinition view",
        )
      }
      seen_01[k] = true
    }
  }
  check_unique_declared_leaf_paths(specs)
  let b = Builder::{
    cursor: 0,
    leaves: [],
    all: [],
    by_name: Map([]),
    by_span: Map([]),
    exempt_spans: [],
    counts,
    specs,
    max_end: 0L,
    flattened: 0L,
    table_spans: Map([]),
  }
  let mut record_name = ""
  // **记录长度只由「主项」决定，77 不参与**（2026-12-10 评审）。
  //
  // IBM 的 level-77 是 stand-alone item，分配在 WORKING-STORAGE，从不属于文件
  // 记录；它出现在本实现的布局里只是为了支持「只写 77 的 copybook」。旧实现
  // 把 01 与 77 混在同一个高水位里取 max，于是
  //
  //     01 R. 05 A PIC X(4). 77 WS-FLAG PIC X(200).
  //
  // 报 `LENGTH: 200`，真实 4 字节记录被 `decode` 拒收（expected 200, got 4）：
  // 只要 copybook 里带一个比记录长的 77 常量，这份 copybook 就读不了任何真实
  // 数据。现在：有主项（level-01，或没有 01 时的任一非 77 顶层项）时记录长度
  // **全 77 时按声明顺序连续分配**：77 是 Working-Storage 的独立项，
  // 彼此没有任何 REDEFINES 关系。旧实现把每个 77 的游标都重置到 0、
  // 记录长度取最大值，于是 `77 A PIC X(3). 77 B PIC X(5).` 把 B 的
  // 偏移也报成 0、长度报 5 —— B 的前 3 个字节被 A 覆盖，属于发明存储。
  // 现在只有作为主记录的 01 才重置到 0（多个 01 是隐式重定义）；全 77
  // 的记录是各独立项的顺序拼接。有主项时 77 仍从 0 起供查询，但
  // 不进 `fields`/数据面，也不撑大记录长度（见下）。
  //
  // 有主项（level-01，或没有 01 时的任一非 77 顶层项）时记录长度只由
  // 主项决定；全 77 copybook 的记录长度是各独立项长度之和。
  let mut record_len_primary : Int64 = 0L
  let mut record_len_77 : Int64 = 0L
  let mut saw_primary = false
  let mut name_77 = ""
  // 有主项时，77 只是**可查询的独立项**，不进数据面（见下）。
  let has_primary = specs.any(fn(s) { s.level != 77 })
  // 隐式重定义的「原主」= 第一个 level-01 顶层项（review16 L2）。它的名字就是
  // `collect_redefine_groups` 里那批隐式视图的共同目标；其余 01 都是视图。
  let mut implicit_base = ""
  for s in specs {
    if s.level == 1 {
      implicit_base = s.name
      break
    }
  }
  for spec in specs {
    let is_77 = spec.level == 77
    if !is_77 {
      if !saw_primary {
        record_name = spec.name
        saw_primary = true
      }
    } else if name_77 == "" {
      name_77 = spec.name
    }
    // **多个 01 是隐式重定义**（D4，2026-12-04 验收修复；IBM「REDEFINES
    // clause」：「When more than one level-01 entry is written subordinate to
    // an FD entry, a condition known as implicit redefinition occurs. That is,
    // the second level-01 entry implicitly redefines the storage allotted for
    // the first entry.」）。每个 01 都从**同一存储起点** 0 开始，记录长度取
    // 各 01 的最大值；旧实现把它们并列拼接（偏移连续、长度相加），第二个 01
    // 的所有字段与记录长度都错。
    //
    // **level-77 同起点**（有主项时）：77 是独立项，与 01 不属于同一条
    // 记录的存储，查询视图从 0 开始，偏移与写在 01 之前还是之后无关。
    // 全 77 copybook 没有主项：各独立项顺序分配，不能互相覆盖。
    if spec.level == 1 || (is_77 && has_primary) {
      b.cursor = 0
      // 高水位也要按顶层项重置：`max_end` 是「视图末端」的全局高水位，
      // 不重置就不会有「本项自己的长度」这个概念——77 比 01 长时会把它的
      // 长度带进 01 的那一份（这正是那条缺陷的第二条泄露路径）。
      b.max_end = 0
    }
    let leaf_mark = b.leaves.length()
    // **隐式重定义的视图身份**（review16 L2）：`collect_redefine_groups` 已经
    // 把第 2 个及以后的 01 与第 1 个登记进同一个组，这里再把「本项自身就是
    // 视图」这件事告诉 `compile_field` —— `spec.redefines` 上没有子句可读，
    // 但语义与显式 `REDEFINES` 完全相同（整棵子树 is_redefining = true）。
    let implicit_view = spec.level == 1 && spec.name != implicit_base
    let _ = compile_field(b, spec, "", groups, 0, implicit_view, implicit_view)
    // **77 不进数据面**（2026-12-10 评审）：它是 WORKING-STORAGE 的独立项，
    // 不属于文件记录。留着它会让 decode/encode 把 77 的字节当成记录的一部分
    // （`field 'WS-FLAG' out of bounds` 就是这么来的），也让「记录长度只由
    // 01 决定」在数据面上自相矛盾。它仍在 `all_fields` 里：`layout` 报告、
    // `RecordLayout::find` 都看得见（报告另有 NOTE 说明它不属于记录）。
    if is_77 && has_primary {
      while b.leaves.length() > leaf_mark {
        let _ = b.leaves.pop()
      }
    }
    let end = if b.cursor.to_int64() > b.max_end {
      b.cursor.to_int64()
    } else {
      b.max_end
    }
    if is_77 {
      if end > record_len_77 {
        record_len_77 = end
      }
    } else if end > record_len_primary {
      record_len_primary = end
    }
  }
  let record_len = if saw_primary { record_len_primary } else { record_len_77 }
  // 没有主项（全 77 copybook）时，报告名取第一个 77 的名字。
  if record_name == "" {
    record_name = name_77
  }
  // 叶子按偏移排序（稳定：同偏移保持定义顺序，便于 REDEFINES 可预测）
  let leaves = b.leaves
  let sorted_leaves : Array[FieldLayout] = []
  for f in leaves {
    sorted_leaves.push(f)
  }
  sorted_leaves.sort_by(fn(x, y) {
    if x.offset != y.offset {
      x.offset - y.offset
    } else {
      0
    }
  })
  let sorted_all : Array[FieldLayout] = []
  for f in b.all {
    sorted_all.push(f)
  }
  sorted_all.sort_by(fn(x, y) {
    if x.offset != y.offset {
      x.offset - y.offset
    } else {
      x.level - y.level
    }
  })
  // 叶子路径必须唯一（CB-20）：重复 path 会让 decode/encode 在数据面上
  // 无法区分两个字段（map 键撞车），是静默丢数据的前置条件。
  check_unique_leaf_paths(sorted_leaves)
  check_odo_object_outside_table(
    specs,
    sorted_leaves,
    sorted_all,
    b.table_spans,
  )
  // REDEFINES 视图不得吞掉其他字段的字节（CB-B10）：需要真实偏移，
  // 只能在布局算完之后判。放在路径唯一性之后，报错顺序更贴近根因。
  check_redefine_overlap(sorted_leaves, b.exempt_spans)
  RecordLayout::{
    name: record_name,
    byte_length: record_len.to_int(),
    fields: sorted_leaves,
    all_fields: sorted_all,
    float_mode,
    source_specs: specs,
    index: build_layout_index(sorted_leaves, sorted_all),
  }
}

///|
fn collect_odo_spec_pairs(
  specs : Array[FieldSpec],
  prefix : String,
  out : Array[(String, String)],
) -> Unit {
  for s in specs {
    let path = if prefix == "" { s.name } else { prefix + "." + s.name }
    match s.occurs_depending_on {
      Some(dep) => out.push((path, dep))
      None => ()
    }
    collect_odo_spec_pairs(s.children, path, out)
  }
}

///|
/// IBM《OCCURS DEPENDING ON clause》：对象不得占据表的任何存储位置
/// （从第一个 occurrence 的首字节到最后一个 occurrence 的末字节）。
///
/// 解析期的层次检查只覆盖「目标是表的祖先/后辈」；多个 01 共享记录起点时
/// 目标可以通过隐式重定义落在表的区间里（review19），必须在带偏移的布局
/// 上再按区间判一次。
fn check_odo_object_outside_table(
  specs : Array[FieldSpec],
  fields : Array[FieldLayout],
  all_fields : Array[FieldLayout],
  table_spans : Map[String, Array[(Int32, Int32)]],
) -> Unit raise ParseError {
  let pairs : Array[(String, String)] = []
  collect_odo_spec_pairs(specs, "", pairs)
  for pair in pairs {
    let (table_path, dep) = pair
    match table_spans.get(table_path.to_lower()) {
      Some(spans) => {
        let mut t_off = -1
        let mut t_len = 0
        let want = dep.to_lower()
        for f in fields {
          if f.path.to_lower() == want {
            t_off = f.offset
            t_len = f.byte_length
            break
          }
        }
        if t_off < 0 {
          for f in all_fields {
            if f.path.to_lower() == want && !f.is_group {
              t_off = f.offset
              t_len = f.total_length
              break
            }
          }
        }
        if t_off >= 0 {
          let t_end = t_off.to_int64() + t_len.to_int64()
          for span in spans {
            let (ts, te) = span
            if te > ts &&
              t_off.to_int64() < te.to_int64() &&
              t_end > ts.to_int64() {
              raise InvalidLayout(
                "OCCURS DEPENDING ON object '\{dep}' occupies storage [\{t_off}, \{t_end}) within table '\{table_path}' range [\{ts}, \{te}): IBM requires the object to be outside the table's storage range",
              )
            }
          }
        }
      }
      None => ()
    }
  }
}

///|
/// 指定浮点表示编译布局。
///
/// `COMP-1` / `COMP-2` 在 IBM 主机上是 HFP、在 GnuCOBOL / Micro Focus 上
/// 是 IEEE 754 —— 字节布局完全互不兼容（见 `hfp.mbt` 文件头对照表）。
/// 解码前必须先声明数据源属于哪一种，否则浮点字段会解出毫无意义的数。
pub fn compile_layout_with_float_mode(
  specs : Array[FieldSpec],
  float_mode : FloatMode,
) -> RecordLayout raise ParseError {
  compile_layout_with_counts_mode(specs, Map([]), float_mode)
}

///|
/// 按名字查字段，大小写不敏感，支持 `RECORD.FIELD.SUB` 点分路径。
///
/// ## 查找规则（2026-12-13 第十五轮评审，O4：四个有序步骤）
///
/// 1. **精确命中 `fields`** —— 摊平展开后的**叶子**（组级 `OCCURS` 的每一次
///    出现都在里面，带下标：`R.T.A(1)`、`R.T.N(2)`）→ 返回它；
/// 2. **不带下标的路径**：若 `fields` 里存在 `name(1)` → 返回**第一个元素**
///    （`R.T.A` → `R.T.A(1)`、`R.A` → `R.A(1)`）。裸路径的后备语义是「第一项」
///    （与 `field_value` / API §5 一致），不是「所有元素都命中」；
/// 3. **精确命中 `all_fields`** —— 未展开的声明路径、FILLER、组项（`R.T`、
///    `R.FILLER`、`R.G`）→ 返回它。它们不是可解码叶子，但仍是合法查询目标
///    （`--field` 是查询辅助，不是数据入口）；
/// 4. **名字 / 后缀匹配**：`NAME` 能命中 `RECORD.GROUP.NAME`。多条命中时返回
///    **第一个**（按偏移排序），不做歧义报错。
///
/// ## 为什么这四条要写死
///
/// 旧实现**只扫 `all_fields`**，于是同一个 `OCCURS` 在两个方向各错一次：
///
/// ```text
/// 05 T OCCURS 3 TIMES. 10 A PIC X(1).
///   find("R.T.A(1)") → None        （展开的叶子只进 fields）
///   find("R.T.A")    → Some        （未展开的声明路径）
/// 05 A PIC X(1) OCCURS 3 TIMES.
///   find("R.A(1)")   → Some
///   find("R.A")      → None        （摊平后 fields / all_fields 都只有 A(1..3)）
/// ```
///
/// 反向的组级 OCCURS 与正向的叶级 OCCURS 各说各话，调用方无法预测
/// `find("X")` 会不会命中。第 2 步不只是对称性：**decode / encode 侧的 ODO
/// 目标解析依赖它** —— 源文件写 `DEPENDING ON N`（未展开路径 `R.T.N`），而
/// 记录里的键是 `R.T.N(1)`；返回未展开条目会让按值求次数直接报
/// `OCCURS DEPENDING ON object 'R.T.N' is missing from the row`。
///
/// ## 性能（review16 L5，2026-12-14）
///
/// 四步的**判据**一个字没变，但第 1/2/3 步改成查 `LayoutIndex` 里编译期建好的
/// 表，第 4 步改用预存的小写串：不再「每字段一条新 String」。手建布局替换了
/// `fields` / `all_fields` 时索引会过期，`LayoutIndex::is_fresh` 判出来后退回
/// `find_linear`（0.1.17 的逐字段实现，语义逐字相同）。
pub fn RecordLayout::find(
  self : RecordLayout,
  name : StringView,
) -> FieldLayout? {
  let needle = name.to_owned().to_lower()
  let idx = self.index
  if !idx.is_fresh(self) {
    return find_linear(self, needle)
  }
  let nf = self.fields.length()
  // 1) 展开后的叶子：精确路径（含下标）
  match idx.by_path.get(needle) {
    Some(i) => {
      if i >= 0 && i < nf {
        let f = self.fields[i]
        if f.path.to_lower() == needle {
          return Some(f)
        }
      }
      // 索引与数组对不上（新鲜度指纹没抓到的极端替换）→ 逐字段实现兜底
      return find_linear(self, needle)
    }
    None => ()
  }
  // 2) 不带下标的路径 → 第一个元素（裸路径 = 第一项）
  //
  // **嵌套 OCCURS 要把每层的下标都剥掉再比**（第十五轮复核 fuzz2-F1）：
  // `05 G OCCURS 3. 10 F OCCURS 2. 15 X PIC X(1).` 的叶子路径是
  // `R.G.F(k)(j)`，只补一个 `(1)` 会让 `find("R.G.F")` 返回 None，而
  // `encode_record` 对同一个裸路径是认的（写到第一个元素）—— 同一条路径
  // 两个入口一个认一个不认。
  //
  // `by_stripped` 的「首次插入 = 偏移最小」由 `build_layout_index` 保证
  // （`fields` 已按 offset 升序），与旧实现挑 `f.offset < cur.offset` 等价。
  if !has_open_paren(needle) {
    match idx.by_stripped.get(needle) {
      Some(i) => {
        if i >= 0 && i < nf {
          let f = self.fields[i]
          if strip_all_subscripts(f.path.to_lower()) == needle {
            return Some(f)
          }
        }
        return find_linear(self, needle)
      }
      None => ()
    }
  }
  // 3) 未展开的声明路径 / FILLER / 组项
  //
  // **但「部分下标链」的残片不算**（同上）：叶级 OCCURS 摊平时会在
  // `all_fields` 留下 `R.G.F(1)` 这种既不是记录键、也不是声明路径的中间形态，
  // 把它当命中会让调用方拿到一个 `encode_record` 根本不认的路径。
  //
  // 「同一条路径是否真的在 `fields` 里」用 `by_path` 判（等价于旧实现的
  // `fields_have_path` 全扫，键用已小写的 `all_lower_path[i]`，零分配）。
  match idx.by_all_path.get(needle) {
    Some(i) =>
      if i >= 0 && i < idx.all_lower_path.length() {
        let f = self.all_fields[i]
        if f.path.to_lower() != needle {
          return find_linear(self, needle)
        }
        if !(has_open_paren(f.path) &&
          !idx.by_path.contains(idx.all_lower_path[i])) {
          return Some(f)
        }
        // 残片：落到第 4 步（`all_fields` 的路径唯一，与旧实现的 `continue` 同效）
      } else {
        return find_linear(self, needle)
      }
    None => ()
  }
  // 4) 裸名与后缀匹配
  //
  // 扫描保留（名字/后缀是宽容匹配，建索引反而要 n 个键），但改成读预存的
  // 小写串：每字段一次 `to_lower()` 的分配才是 0.1.17 的主要开销。
  let mut i = 0
  while i < idx.all_lower_name.length() {
    if idx.all_lower_name[i] == needle {
      let f = self.all_fields[i]
      if f.name.to_lower() == needle {
        return Some(f)
      }
      return find_linear(self, needle)
    }
    i = i + 1
  }
  i = 0
  while i < idx.fields_lower_name.length() {
    if idx.fields_lower_name[i] == needle {
      let f = self.fields[i]
      if f.name.to_lower() == needle {
        return Some(f)
      }
      return find_linear(self, needle)
    }
    i = i + 1
  }
  let suffix = "." + needle
  i = 0
  while i < idx.all_lower_path.length() {
    if idx.all_lower_path[i].has_suffix(suffix) {
      let f = self.all_fields[i]
      if f.path.to_lower().has_suffix(suffix) {
        return Some(f)
      }
      return find_linear(self, needle)
    }
    i = i + 1
  }
  i = 0
  while i < idx.fields_lower_path.length() {
    if idx.fields_lower_path[i].has_suffix(suffix) {
      let f = self.fields[i]
      if f.path.to_lower().has_suffix(suffix) {
        return Some(f)
      }
      return find_linear(self, needle)
    }
    i = i + 1
  }
  // **过期索引的兜底**（review17 L2）：`is_fresh` 只比长度 + 首/中/末原始路径，
  // 手建布局替换数组里的**中间字段**（改 path / 改 name）时指纹仍可能判「新鲜」，
  // 于是上面所有查表都 miss，而新名字根本没进任何表 —— 返回假 None。
  // 查表全部 miss 是冷路径，再走一次逐字段实现确认；命中路径仍 O(1)。
  find_linear(self, needle)
}

///|
/// `find` 的**逐字段**实现（0.1.17 的原始四步，逐字保留）。
///
/// 两条路径会用到它：`(a)` 手建布局替换了 `fields` / `all_fields`（索引过期，
/// `LayoutIndex::is_fresh` 判出来）；`(b)` 索引命中后与数组内容对不上（防御
/// 分支，正常不会发生）。判据必须与加速路径**逐条等价** —— 保留原实现而不是
/// 「在加速路径里写一份近似的」，就是为了让等价性一眼可查。
fn find_linear(layout : RecordLayout, needle : String) -> FieldLayout? {
  // 1) 展开后的叶子：精确路径（含下标）
  for f in layout.fields {
    if f.path.to_lower() == needle {
      return Some(f)
    }
  }
  // 2) 不带下标的路径 → 第一个元素（裸路径 = 第一项）
  if !has_open_paren(needle) {
    let mut best : FieldLayout? = None
    for f in layout.fields {
      let p = f.path.to_lower()
      if strip_all_subscripts(p) == needle {
        match best {
          None => best = Some(f)
          Some(cur) => if f.offset < cur.offset { best = Some(f) }
        }
      }
    }
    match best {
      Some(_) as hit => return hit
      None => ()
    }
  }
  // 3) 未展开的声明路径 / FILLER / 组项
  for f in layout.all_fields {
    if f.path.to_lower() == needle {
      // 摊平留下的「部分下标链」（`R.G.F(1)` 之于 `R.G.F(1)(1)`）不是记录键，
      // 也不在声明里 —— 只有当同一条路径真的出现在 `fields` 里才算命中。
      if has_open_paren(f.path) && !fields_have_path(layout, f.path) {
        continue
      }
      return Some(f)
    }
  }
  // 4) 裸名与后缀匹配
  for f in layout.all_fields {
    if f.name.to_lower() == needle {
      return Some(f)
    }
  }
  for f in layout.fields {
    if f.name.to_lower() == needle {
      return Some(f)
    }
  }
  let suffix = "." + needle
  for f in layout.all_fields {
    if f.path.to_lower().has_suffix(suffix) {
      return Some(f)
    }
  }
  for f in layout.fields {
    if f.path.to_lower().has_suffix(suffix) {
      return Some(f)
    }
  }
  None
}

///|
/// 在编译期一次建好 `find` 的加速表（review16 L5，2026-12-14）。
///
/// ## 为什么必须有这张表
///
/// 0.1.17 的 `find` 每趟都做三件极贵的分配，且全部与字段数成正比：
///
///   1. 第 1 步逐字段 `f.path.to_lower()` —— 每字段一条新 `String`；
///   2. 第 2 步再逐字段 `strip_all_subscripts` —— 又一次分配；
///   3. 第 3 步用 `fields_have_path` 再全扫一遍 `fields`。
///
/// 实测（2000 字段、wasm release、200 次调用中位数）：裸名命中首字段
/// 39 ms → 179 ms（+359%）、未命中 150 ms → 415 ms（+177%）。而这份索引
/// 是**随布局编译一次**的固定成本，四条读值路径共用。
///
/// ## 三张表的语义
///
/// 与 `RecordLayout::find` 的四步一一对应（判据逐条保持原样）：
///   - `by_path`：第 1 步（展开后叶子的精确路径）；
///   - `by_stripped`：第 2 步（裸路径 = 第一个元素）。`fields` 按 offset
///     升序，所以**首次插入**就是旧实现用 `f.offset < cur.offset` 挑出的那条；
///   - `by_all_path`：第 3 步（未展开路径 / FILLER / 组项）。
///
/// 第 4 步（裸名与后缀匹配）保留扫描 —— 它是「宽容匹配」，用 Map 反而要
/// 建 n 个名字键；但它改用这里预存的 `*_lower_name` / `*_lower_path`，
/// 不再每字段 `to_lower()`。
fn build_layout_index(
  fields : Array[FieldLayout],
  all : Array[FieldLayout],
) -> LayoutIndex {
  let by_path : Map[String, Int32] = Map([])
  let by_stripped : Map[String, Int32] = Map([])
  let fields_lower_path : Array[String] = []
  let fields_lower_name : Array[String] = []
  let mut i = 0
  for f in fields {
    let low = f.path.to_lower()
    if !by_path.contains(low) {
      by_path[low] = i.to_int()
    }
    // 第 2 步的键：剥掉**全部**尾随下标（嵌套 OCCURS 会把每层下标堆在尾部，
    // `R.G.F(2)(2)` → `R.G.F`）。已存在就不覆盖：保持「偏移最小」。
    let stripped = strip_all_subscripts(low)
    if !by_stripped.contains(stripped) {
      by_stripped[stripped] = i.to_int()
    }
    fields_lower_path.push(low)
    fields_lower_name.push(f.name.to_lower())
    i = i + 1
  }
  let by_all_path : Map[String, Int32] = Map([])
  let all_lower_path : Array[String] = []
  let all_lower_name : Array[String] = []
  let mut j = 0
  for f in all {
    let low = f.path.to_lower()
    if !by_all_path.contains(low) {
      by_all_path[low] = j.to_int()
    }
    all_lower_path.push(low)
    all_lower_name.push(f.name.to_lower())
    j = j + 1
  }
  let nf = fields.length()
  let na = all.length()
  LayoutIndex::{
    by_path,
    by_stripped,
    by_all_path,
    fields_lower_path,
    fields_lower_name,
    all_lower_path,
    all_lower_name,
    fields_len: nf,
    fields_first: if nf > 0 {
      fields[0].path
    } else {
      ""
    },
    fields_mid: if nf > 0 {
      fields[nf / 2].path
    } else {
      ""
    },
    fields_last: if nf > 0 {
      fields[nf - 1].path
    } else {
      ""
    },
    all_len: na,
    all_first: if na > 0 {
      all[0].path
    } else {
      ""
    },
    all_last: if na > 0 {
      all[na - 1].path
    } else {
      ""
    },
  }
}

///|
/// 索引是否仍然描述 `layout` 当前的 `fields` / `all_fields`。
///
/// `RecordLayout` / `FieldLayout` 都是 `pub(all)`，手建布局普遍写成
/// `{ ..compiled, fields: [...], all_fields: [...] }` —— 那是一次**整体替换**，
/// 编译期建好的索引指向的是旧数组。判据取 O(1) 的三件事：
///
///   1. 长度（替换几乎必然改变长度）；
///   2. 首 / 中 / 末**原始路径**（同长度替换也几乎必然改变其中之一）；
///   3. `all_fields` 的长度与首末路径。
///
/// 比较的是**原始**路径（索引里存的也是原始路径），所以零分配。
/// 判据保守的好处：**过期就退回逐字段实现**，语义与 0.1.17 逐字相同 ——
/// 手建布局永远不会拿到「索引说没有、其实有」的假 None。
fn LayoutIndex::is_fresh(self : LayoutIndex, layout : RecordLayout) -> Bool {
  let nf = layout.fields.length()
  let na = layout.all_fields.length()
  if nf != self.fields_len || na != self.all_len {
    return false
  }
  if nf > 0 {
    let f = layout.fields
    if f[0].path != self.fields_first ||
      f[nf / 2].path != self.fields_mid ||
      f[nf - 1].path != self.fields_last {
      return false
    }
  }
  if na > 0 {
    let a = layout.all_fields
    if a[0].path != self.all_first || a[na - 1].path != self.all_last {
      return false
    }
  }
  true
}

///|
/// 把路径尾部的**全部**下标组剥掉：`R.G.F(2)(3)` → `R.G.F`，`R.T.A(1)` → `R.T.A`。
///
/// 只服务 `RecordLayout::find` 的第 2 步与 `build_layout_index`：嵌套
/// `OCCURS` 把每层下标都堆在尾部
/// （`R.G.F(k)(j)`），只剥一层会让裸路径查不到。
fn strip_all_subscripts(s : StringView) -> String {
  let mut out = s.to_owned()
  while out.has_suffix(")") {
    let n = out.length()
    let mut depth = 0
    let mut cut = -1
    let mut i = n - 1
    while i >= 0 {
      let c = out[i].to_int()
      if c == 0x29 {
        depth = depth + 1
      } else if c == 0x28 {
        depth = depth - 1
        if depth == 0 {
          cut = i
          break
        }
      }
      i = i - 1
    }
    if cut <= 0 {
      break
    }
    out = out[0:cut].to_owned()
  }
  out
}

///|
/// 在 `specs` 扁平表里找 `OCCURS ... DEPENDING ON` **对象**的声明行
/// （review16 L4，2026-12-14）。
///
/// `DEPENDING ON` 写的是**同一个 copybook 里另一个数据项的名字**（IBM
/// 「OCCURS clause」：`identifier-1` 是包含该 OCCURS 的那个记录里的整型项）。
/// 报错要指向对象的声明，不是表项的声明 —— 后者只写了「DEPENDING ON CNT」，
/// 用户按那行回 copybook 看不到任何值域信息。
///
/// 匹配顺序：**先精确完整路径**（parser 把 `DEPENDING ON CNT` 归一成
/// `R.CNT`，手写的全路径也走这条），**再裸名**（手建 spec 写裸名时的兜底）。
/// 裸名按文档顺序取**第一处**同名项 —— 与 `find` 第 4 步「名字匹配取第一个」
/// 同一口径。
///
/// 找不到返回 `None`（手建 spec 可以写一个不存在的名字）；调用方退回表项行号，
/// 并把措辞改成 `table item on line N`。
fn odo_object_line(specs : Array[FieldSpec], dep : StringView) -> Int32? {
  let needle = dep.to_owned().to_lower()
  match odo_object_line_scan(specs, "", needle, true) {
    Some(line) => Some(line)
    None => odo_object_line_scan(specs, "", needle, false)
  }
}

///|
/// `odo_object_line` 的递归扫描：`want_path = false` 比较裸名，
/// `true` 比较完整路径。两条都只认**第一个**命中（文档顺序）。
fn odo_object_line_scan(
  specs : Array[FieldSpec],
  prefix : String,
  needle : String,
  want_path : Bool,
) -> Int32? {
  for spec in specs {
    let path = if prefix == "" { spec.name } else { prefix + "." + spec.name }
    let key = if want_path { path } else { spec.name }
    if key.to_lower() == needle {
      return Some(spec.line)
    }
    match odo_object_line_scan(spec.children, path, needle, want_path) {
      Some(line) => return Some(line)
      None => ()
    }
  }
  None
}

///|
/// `fields` 里有没有这条精确路径（大小写不敏感）。
fn fields_have_path(layout : RecordLayout, path : StringView) -> Bool {
  let needle : String = path.to_lower().to_owned()
  for f in layout.fields {
    if f.path.to_lower() == needle {
      return true
    }
  }
  false
}

///|
/// 路径里有没有下标括号（`R.T.N(1)` → true，`R.T.N` → false）。
///
/// 只服务 `RecordLayout::find` 的第 2 步：带下标的查询一律走精确匹配，
/// 不给它补一个 `(1)`。
fn has_open_paren(s : StringView) -> Bool {
  for i = 0; i < s.length(); i = i + 1 {
    if s[i] == '(' {
      return true
    }
  }
  false
}

///|
/// 把路径尾部的 `(n)(m)...` 下标序列从名字里剥出来。
///
/// 返回 `(去掉下标后缀的主体, 原样的下标后缀)`。
/// `R.G1.G2.X(1)` → `("R.G1.G2.X", "(1)")`；`R.A` → `("R.A", "")`。
///
/// COBOL 字段名不可能含 `(`（词法层拒绝），所以路径里出现的所有
/// `(...)` 都来自摊平展开，从最后一个字符向前扫到第一个 `(` 即可。
/// COBOL 名也不能含 `.`，主体里不会再有歧义。
///
/// **先看末字符再决定要不要转数组**（2026-12-03 性能轮）：本函数是四条读值
/// 路径（`field_value` / `parse_jsonl_row` / `render_jsonl` / `encode_field`）
/// 的公共前缀，被「每条记录 × 每个字段」调用。旧实现无条件
/// `path.to_array()`，把一个**没有任何下标**的普通路径也整条复制成
/// `Array[Char]`。实测 70 字段 × 5000 记录 = 35 万次纯分配，其中绝大多数
/// 的末字符不是 `)`（不需要下标剥离），分配全白费。
/// 末字符不是 `)` 时直接返回入参 —— 结果与旧实现逐字节相同。
fn split_index_suffix(path : String) -> (String, String) {
  let n = path.length()
  if n == 0 || path.get_char(n - 1) != Some(')') {
    return (path, "")
  }
  let cs = path.to_array()
  // 从尾向前：最后一段必须是 `(...)` 才算下标后缀
  if cs.length() == 0 || cs[cs.length() - 1] != ')' {
    return (path, "")
  }
  // 找与之配对的 `(`：后缀里不会再有嵌套括号（下标是纯数字）
  let mut j = cs.length() - 1
  let mut depth = 0
  let mut open = -1
  while j >= 0 {
    let c = cs[j]
    if c == ')' {
      depth = depth + 1
    } else if c == '(' {
      depth = depth - 1
      if depth == 0 {
        open = j
        break
      }
    }
    j = j - 1
  }
  if open < 0 {
    return (path, "")
  }
  // 继续向前：如果 `(` 之前紧跟 `)`，说明还有更多层下标（嵌套 OCCURS）
  let mut end = open
  while end > 0 && cs[end - 1] == ')' {
    // 向前找这一层的 `(`
    let mut d2 = 0
    let mut o2 = -1
    let mut k = end - 1
    while k >= 0 {
      let c = cs[k]
      if c == ')' {
        d2 = d2 + 1
      } else if c == '(' {
        d2 = d2 - 1
        if d2 == 0 {
          o2 = k
          break
        }
      }
      k = k - 1
    }
    if o2 < 0 {
      break
    }
    end = o2
  }
  let suffix = String::from_array(cs[end:cs.length()])
  let base = String::from_array(cs[:end])
  (base, suffix)
}

///|
/// 下标后缀是否全是「第一个元素」，即 `""` / `"(1)"` / `"(1)(1)"`（嵌套 OCCURS）。
///
/// 只有这种字段才接受「裸路径 / 裸名」后备 —— 后备的定义是**第一项**，不是
/// 「所有元素都拿同一个值」。
fn only_first_indices(suffix : StringView) -> Bool {
  let n = suffix.length()
  if n % 3 != 0 {
    return false
  }
  let mut i = 0
  while i < n {
    if suffix[i] != '(' || suffix[i + 1] != '1' || suffix[i + 2] != ')' {
      return false
    }
    i = i + 3
  }
  true
}

///|
/// 按「完整路径 → 裸路径（去下标）→ 裸名」取字段的值（C4，2026-11-17 审计）。
///
/// `API.md` §5 声明：「未给第一项下标键时，裸路径和裸名**仅作为第一项的后备
/// 值**，显式下标键优先」。旧实现只兑现了裸名那一半，而且兑现错了：
/// `compile_layout` 把 `05 A OCCURS 3` 摊平成 `R.A(1..3)`、`occurs == 1` 之后，
/// 取值只查 `field.path` 与 `field.name` ——
///   - `{"R.A":5}` 三个元素一个都查不到 → 全写 0、exit 0（用户以为改了值）；
///   - `{"A":5}` 三个元素**都**拿到 5（同一个裸名被遍历的每个元素各命中一次，
///     等于把便利做成了批量赋值）。
/// 只有手工构造的 `occurs > 1` 布局走 `occurs_element_values` 才有裸路径后备，
/// 也就是说「公开手工结构承诺过的行为，parser 可达的常规形态反而没有」。
///
/// 四条读值路径（`parse_jsonl_row` 取值 / `render_jsonl` 渲染 / `encode_field`
/// 编码 / `field_will_write` 空洞判定）**共用本函数**：前两次漏镜像的 P2
/// （A2 的空串、2026-11-15 的空洞判定）都是"同一语义在一个方向写了、另一个
/// 方向没写"。裸键只服务第一个元素（`only_first_indices`），`A(2)` 不会去碰 `A`。
fn[T] field_value(
  field : FieldLayout,
  values : Map[String, T],
  exact_paths : Map[String, Bool],
) -> T? {
  match values.get(field.path) {
    Some(v) => Some(v)
    None => {
      let (base, suffix) = split_index_suffix(field.path)
      if only_first_indices(suffix) {
        match values.get(base) {
          Some(v) => if exact_paths.contains(base) { None } else { Some(v) }
          None =>
            // 裸名候选若同时是另一个字段的精确完整路径（例如顶层基本项 A
            // 与另一个 01 的 B.A 同名），不得把该键再消费给 B.A；但本字段
            // 自身的基路径（手建 occurs>1 的 PATH==name）仍可作为首项后备。
            if exact_paths.contains(field.name) && field.name != base {
              None
            } else {
              values.get(field.name)
            }
        }
      } else {
        None
      }
    }
  }
}

///|
/// 一份布局全部字段的精确路径集合（传给 field_value 判定裸名/裸路径是否
/// 与另一个字段的完整路径重合）。
fn layout_exact_paths(layout : RecordLayout) -> Map[String, Bool] {
  let m : Map[String, Bool] = Map([])
  for f in layout.fields {
    // 原始声明 path 也记为精确路径（用于挡住另一字段的裸名/裸路径后备）。
    // 手建 occurs>1 的元素精确键另加 PATH(k)；对这类字段自身的裸路径首项
    // 后备由调用方（render_jsonl k=1 用原字段取值、table 用列集合）负责，
    // field_value 的裸路径回退不再为它放行（review28）。
    m[f.path] = true
    if f.occurs > 1 {
      let mut k = 1
      while k <= f.occurs {
        m["\{f.path}(\{k})"] = true
        k = k + 1
      }
    }
  }
  m
}

///|
/// 记录内所有**可解码叶子**的字节区间总数（用于校验"无空隙、无重叠"）。
///
/// 仅供测试与 `verify` 自检使用：正常情况下它应当等于 `byte_length`。
/// REDEFINES 会让总和大于 byte_length（共享字节被数了两次），因此本函数
/// 按**偏移并集**计算。
///
/// **区间先钳在 `[0, byte_length]` 再用 Int64 累加**（C8，2026-11-17 审计）：
/// 本类型是 `pub(all)`，手工构造的 `offset + total_length` 会在 Int32 里回绕，
/// 把记录之外的字段算进并集 —— 实测「一个界内 2 字节字段 + 一个
/// `offset = Int32::MAX` 的字段」的 `byte_length = 0` 布局返回 **2**，与
/// 「记录内叶子区间并集」的定义直接矛盾（decode/encode 侧同一条加法已在
/// `b3d2e81` / C1 里改成 widening）。记录之外的字节不属于该并集，钳掉是定义，
/// 不是宽容。
pub fn RecordLayout::covered_bytes(self : RecordLayout) -> Int32 {
  let limit = self.byte_length.to_int64()
  let ivs : Array[(Int64, Int64)] = []
  for f in self.fields {
    let s = f.offset.to_int64()
    let e = s + f.total_length.to_int64()
    let cs = if s < 0L { 0L } else { s }
    let ce = if e > limit { limit } else { e }
    if ce > cs {
      ivs.push((cs, ce))
    }
  }
  ivs.sort_by(fn(x, y) {
    if x.0 < y.0 {
      -1
    } else if x.0 > y.0 {
      1
    } else {
      0
    }
  })
  let mut covered : Int64 = 0L
  let mut cur_start : Int64 = -1L
  let mut cur_end : Int64 = -1L
  for iv in ivs {
    let (s, e) = iv
    if s > cur_end {
      if cur_end > cur_start {
        covered = covered + (cur_end - cur_start)
      }
      cur_start = s
      cur_end = e
    } else if e > cur_end {
      cur_end = e
    }
  }
  if cur_end > cur_start {
    covered = covered + (cur_end - cur_start)
  }
  // 返回值类型是 Int32：钳过 [0, byte_length] 之后仍可能超过 Int32 上界
  // （byte_length 本身就是 Int32），这里饱和而不是回绕。
  if covered > 2147483647L {
    2147483647
  } else {
    covered.to_int()
  }
}

///|
/// IBM BINARY / COMP / COMP-4 storage width by decimal precision.
fn comp_byte_width(digits : Int32) -> Int32 {
  if digits < 1 || digits > 18 {
    0
  } else if digits <= 4 {
    2
  } else if digits <= 9 {
    4
  } else {
    8
  }
}

///|
/// **SYNC 对齐边界 m（字节）。0 = 该 PIC/USAGE 不参与对齐。**
///
/// ## 权威口径
///
/// IBM Enterprise COBOL for z/OS "Slack bytes within records" 与
/// Fujitsu COBOL2000 "SYNCHRONIZED clause" 的表 16 逐字一致：
///
/// | USAGE | SYNC 后边界 |
/// |---|---|
/// | BINARY / COMP / COMP-4 / COMP-5 | 1-4 位 -> 半字(2)；**>= 5 位 -> 字(4)** |
/// | COMP-1 | 字(4) |
/// | COMP-2 | 双字(8) |
/// | DISPLAY / COMP-3 / PACKED-DECIMAL | 字节(1)，即 SYNC 当注释 |
/// | INDEX / POINTER / PROCEDURE-POINTER | 字(4) |
///
/// ## `>= 5 位是 4，不是 8` —— 本轮验收缺陷的根因
///
/// 10-18 位的 COMP 项**存储宽度**是 8 字节，但对齐**边界**仍是 4。
/// 把「宽度当边界」是这类实现最自然的写法（`comp_byte_width` 正好返回
/// 2/4/8，照抄就错），代价是每条记录里 5 位以上的 COMP 字段全部被推到
/// 8 的倍数偏移上：记录里第一处的 slack 从 0/1/2/3 变成 4-7 字节，
/// 之后每个字段的 offset 整体平移，**记录长度对不上，主机数据解不出来**。
///
/// 这也是为什么这条不能靠「抽几个例子试试」发现：`PIC S9(4) COMP SYNC`
/// （边界 2）在两版实现下完全一致，只有 5 位以上才分叉。
fn sync_alignment_boundary(pic : PicClause) -> Int32 {
  match pic.usage {
    // **用 `storage_digits`（PIC 里数字位的总个数），不是 `digits`。**
    // `digits` 只数整数位：`PIC S9(4)V99` 的 digits=4、storage_digits=6，
    // 而 IBM 说的 "five-digit length or more" 指的是 **6 位** -> m=4。
    // 用 digits 会把这条判成 m=2，正是我第一版写错的地方（用 IBM 文档里
    // 那道 WORK-RECORD 例题当场打出来的：COMP-PAY 落在 @2 而不是 @4，
    // 记录长度 121 而不是 161）。
    Comp => if pic.storage_digits <= 4 { 2 } else { 4 }
    // COMP-5 与 COMP 存储宽度、对齐边界都相同（IBM 表：BINARY / COMP /
    // COMP-5 同一行）；区别只在取值容量。
    Comp5 => if pic.storage_digits <= 4 { 2 } else { 4 }
    Comp1 => 4
    Comp2 => 8
    Comp3 => 0
    Display => 0
  }
}
