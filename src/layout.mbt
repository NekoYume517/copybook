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
//   4. **冗余的隐式填充**：本实现**不做**隐式对齐填充（COBOL 也没有；
//      对齐靠 SYNCHRONIZED 子句显式声明，本子集不支持）。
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
  is_redefining : Bool
  /// 该字段声明了 `SYNC` / `SYNCHRONIZED`（NEW-4，2026-11-04 审计）。
  ///
  /// **本子集不实现 IBM 半字/全字对齐**：`SYNC` 子句在解析层被接受并丢弃
  /// （见 `parser.mbt` 的注释），布局按无填充计算，因此带 `SYNC` 的 copybook
  /// 与真实 IBM 布局**不一致**——`05 A PIC X(1). 05 B PIC S9(4) COMP SYNC.
  /// 05 C PIC X(1).` 在 IBM 上是 A@0、**B@2**、C@4、记录 5 字节（B 对齐到
  /// 偶偏移），本实现给 A@0、B@1、C@3、记录 4 字节。
  ///
  /// 危害不是"布局算错了一点"，而是**从真实主机数据里读出的每个 COMP 数值
  /// 都是错位的错误值**，且 verify 抓不到（布局自洽，decode→encode 当然
  /// 往返一致）。所以这个标志存在的唯一目的是：让 `layout` 输出和文档能
  /// 明确告诉使用者"这份 copybook 有 SYNC，本工具不解对齐，别拿它读主机
  /// 数据"，而不是静默给出一份看起来权威的错布局。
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
/// 权威口径 = 「**被 SYNC 影响的基本项数**」（`fields` 里 `is_synced` 的叶子）。
/// 理由：警告的用途是「这份偏移与 IBM 不同、别拿去读主机数据」，而**改变偏移
/// 的是叶子**；组上的 `SYNC` 影响几个叶子，与源文件里有几个关键字无关。
///
/// 组上声明、但一个叶子都没被点亮时，受影响数可以是 **0** —— 此时不能再报
/// 「N field(s) declare SYNC」却一行都不标。但也不能完全沉默（源文件里确实
/// 写了 `SYNC`），所以额外给出 `inert_groups`：声明在组项上、又没传达到任何
/// 叶子的那几处。调用方据此给一条**不同的**诊断（「这处 SYNC 没有作用对象」），
/// 而不是把它混进字段数。
pub(all) struct SyncSummary {
  /// 受 SYNC 影响的基本项数（= `fields` 里 `is_synced` 的叶子数）
  affected_leaves : Int32
  /// 声明了 SYNC 却**没有**影响任何基本项的组项路径（源文件里的「空声明」）
  inert_groups : Array[String]
}

///|
/// 计算 `SyncSummary`。**唯一权威**：`render_layout` 的逐行标注 + 汇总警告、
/// CLI 的 stderr 警告都必须读它，不许各算各的（CB-21-2）。
pub fn RecordLayout::sync_summary(self : RecordLayout) -> SyncSummary {
  let mut affected = 0
  for f in self.fields {
    if f.is_synced {
      affected = affected + 1
    }
  }
  // 「空声明」：组项带 is_synced，但它的跨度内没有任何 is_synced 的叶子。
  // 只看**组**（在 `all_fields` 里但不在 `fields` 里）—— 叶子自己带标志的
  // 情形已经在 `affected` 里数过了。
  let inert : Array[String] = []
  for g in self.all_fields {
    if !g.is_synced {
      continue
    }
    let mut is_leaf = false
    for l in self.fields {
      if l.path == g.path {
        is_leaf = true
        break
      }
    }
    if is_leaf {
      continue
    }
    let lo = g.offset
    let hi = g.offset.to_int64() + g.total_length.to_int64()
    let mut covered = false
    for l in self.fields {
      if !l.is_synced {
        continue
      }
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
  { affected_leaves: affected, inert_groups: inert, }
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
    raise InvalidLayout(
      "PIC \{pic.pic_text}: storage width \{width} is outside the Int32 range",
    )
  }
  width.to_int()
}

///|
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
        Display => pic.digits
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
    Edited => edited_storage_len(pic.pic_text)
    Numeric =>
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
        // 打包十进制：两个数字挤一字节，末尾半字节放符号 →
        // 需要 total_digits + 1 个半字节，向上取整到字节。
        Comp3 => checked_pic_width((total_digits.to_int64() + 2L) / 2L, pic)
        Comp1 => 4
        Comp2 => 8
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
/// 域与数据面同源：`|scale| <= MAX_DECIMAL_SCALE`（C11）+ 位数非负。
fn pic_is_reportable(pic : PicClause) -> Bool {
  pic.scale >= -MAX_DECIMAL_SCALE &&
  pic.scale <= MAX_DECIMAL_SCALE &&
  pic.digits >= 0 &&
  pic.storage_digits >= 0
}

///|
pub fn pic_type_name(pic : PicClause) -> String {
  let sb = StringBuilder()
  if !pic_is_reportable(pic) {
    return "<PIC out of range: digits=\{pic.digits} scale=\{pic.scale} storage=\{pic.storage_digits}>"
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
    Edited => {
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
/// 危害：`01` 之间本可按记录型态复用字节，但本实现把它们**并列拼接**
/// （见 `compile_layout` 的说明），跨 01 重定义会让视图指回前一条记录的
/// 字节 —— 布局自洽、verify 报 byte-identical，而记录语义已经错了。
///
/// 只查「目标存在且同父」，长度约束在 `check_redefine_overlap`（需要偏移，
/// 布局算完之后才能判）。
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
  let lower_count : Map[String, Int32] = Map([])
  let raw_count : Map[String, Int32] = Map([])
  for other in siblings {
    let low = other.name.to_lower()
    lower_count[low] = lower_count.get(low).unwrap_or(0) + 1
    raw_count[other.name] = raw_count.get(other.name).unwrap_or(0) + 1
  }
  for spec in siblings {
    match spec.redefines {
      Some(target_name) => {
        let want = target_name.to_lower()
        let hits = lower_count.get(want).unwrap_or(0)
        // 原实现用 `other.name != spec.name` 排掉「本项自己」（以及任何
        // 原始名完全相同的兄弟），这里减掉同样的量。
        let self_and_twins = if spec.name.to_lower() == want {
          raw_count.get(spec.name).unwrap_or(0)
        } else {
          0
        }
        if hits - self_and_twins <= 0 {
          raise InvalidLayout(
            "'\{spec.name}' REDEFINES '\{target_name}', but '\{target_name}' is not a sibling under the same parent item (line \{spec.line}): COBOL requires the redefined item to be in the same group (same level, same parent); cross-01 and cross-group REDEFINES are invalid",
          )
        }
      }
      None => ()
    }
    check_redefine_parentage(spec.children)
  }
}

///|
/// REDEFINES 形态校验第 2 条：**视图不得吞掉其他字段的字节**（CB-B10）。
///
/// 审计要求的原始措辞是「视图长度 ≤ 目标长度（01 层除外）」。字面实现会
/// 打掉 6 条既有锁定测试，它们正是 CB-9 / CB-15 / CB-16 建立的尾部保真
/// 机制（视图比主视图长、超出部分落在**没有其他字段**的区间，字节由
/// `__tail_hex` / `__filler_hex` 保真）。两者要拦的缺陷并不相同：
///
///   - `05 A X(2). 05 B X(2). 05 C REDEFINES A X(4).`
///     → C 的 4 字节覆盖 A(0..2) **和 B(2..4)**：B 的数据被 C 无声吃掉，
///     decode 解两遍、encode 后写的视图盖掉 B 的值。
///   - `05 M COMP-3(3). 05 A REDEFINES M { RAW X(4) }`
///     → RAW 的超出部分（2..4）没有任何其他字段，是纯尾部空洞。
///
/// 所以判据取「视图跨度不得与**不同重定义组**的叶子重叠」，它精确命中
/// 前者、放过后者，语义上就是「REDEFINES 只能重新描述它自己的那段存储」。
///
/// `01` 层不豁免：本实现把多个 01 并列拼接成一条记录，跨 01 的字节重叠
/// 同样是数据损坏 —— 跨 01 的**父项**问题已由 `check_redefine_parentage`
/// 拦下，能走到这里的 01 视图必然是顶层兄弟，长度超限仍应报错。
///
/// **目标项的整棵子树也豁免**（2026-11-12 审计，嵌套 REDEFINES）。组 id 只表达
/// 「这两个字段共享同一段字节」的**直接**父子关系，不表达「目标组内部的每个
/// 叶子都在这段存储之内」：
///
///     01 R.
///        05 M.                         <- 跨度 2
///           10 A PIC X(2).
///           10 B REDEFINES A PIC X(2).  <- A←B 是组 1
///        05 V REDEFINES M PIC X(4).     <- M←V 是组 2
///
/// 于是「V 的跨度 vs A/B 的跨度」被当成两个无关字段抢字节，合法形态被拒。
/// `exempt_spans`（由 `compile_field` 在遇到 REDEFINES 时登记「目标存储区间」）
/// 就是补上这条语义：视图可以覆盖**它目标跨度之内**的任何叶子。
///
/// 不是放宽成「同组或同子树就放过」：豁免区间只到目标跨度为止，
/// `05 M { A, B REDEFINES A }` 之后再来 `05 W X(2)`，视图 `V X(6)` 溢出到 W
/// 身上仍然报错（B10 原意）。判据按**双向**查：`A` 与 `V` 分属两组，
/// 「V 是视图、A 在 V 的目标区间内」与「A 是某视图的目标、V 在 A 的区间内」
/// 必须同样成立，否则检查顺序会决定结论。
///
/// **复杂度**（CB-2026-11-24-1）：判据只需要「与 `[vs, ve)` 相交的叶子」，
/// 但朴素写法对每个视图叶子全表扫描，于是 `REDEFINES` 视图里带 `OCCURS n`
/// 就是 n 个视图叶子 × (n+1) 个叶子 = O(n²)。n 在摊平上限
/// （`OCCURS_EXPANSION_LIMIT` = 2e6，CB-2026-11-23-1 定）之内时也能把
/// `layout` / `decode` / `verify` / `encode` 拖到小时级：实测视图内
/// `OCCURS 50000` 3.9 s、两个视图各 50000 共 **20.5 s**，而同等规模的
/// 非视图 OCCURS 只要 0.28 s。
///
/// 修法只改**枚举方式**，不改判据：`leaves` 由 `compile_layout` 按 offset
/// 升序排好（同偏移保持定义顺序），于是
///
///   1. 起点用二分（`lower_bound(vs)`）：offset < vs 的叶子只可能通过
///      「从左侧跨过 vs」相交，用前缀最大结束偏移一次性判断有没有这种叶子，
///      没有就一个都不看；
///   2. 从起点向后扫，`offset >= ve` 立即停。
///
/// 候选集仍是 `{other | other.offset < ve 且 other.end > vs}`，与全表扫描
/// 逐例等价；每个视图的代价降到 O(log n + 命中数)。
fn check_redefine_overlap(
  leaves : Array[FieldLayout],
  exempt_spans : Array[(Int32, Int32, Int32)],
) -> Unit raise ParseError {
  let n = leaves.length()
  if n == 0 {
    return
  }
  // 前缀最大结束偏移（Int64：offset + total_length 在 Int32 边缘会回绕，
  // 与 `RecordLayout::covered_bytes` 的口径一致）
  let premax_end : Array[Int64] = []
  let mut best = 0L
  for f in leaves {
    let e = f.offset.to_int64() + f.total_length.to_int64()
    if e > best {
      best = e
    }
    premax_end.push(best)
  }
  // **同组连跑区间**（2026-12-03 性能轮）：`run_end[i]` 是从 i 开始、与
  // `leaves[i]` 同一个 `redefine_group` 的连续段的下一个下标（不含）。
  //
  // 判据里 `other.redefine_group == view.redefine_group` 一律 `continue`
  // —— 也就是「同组的一个都不看」。而 REDEFINES 链
  // (`V1 REDEFINES V0`, `V2 REDEFINES V1`, …) 把**全部**叶子放进同一个组、
  // 落在同一个偏移上，于是每个视图都要扫完 n 个叶子、再逐个跳过：
  // 零发现的 O(n²)。实测 4000 条 0.77 s、8000 条 2.03 s、16000 条 7.73 s，
  // 而同样规模不带 REDEFINES 的布局只要 0.2 s。
  //
  // 叶子已按 offset 升序（`compile_layout` 保证），同组叶子在同一偏移附近，
  // 因此一段同组叶子是**连续下标**。预计算之后，跳过一整段是 O(1)，
  // 候选集合与遍历顺序都不变（报错指向的字段与旧实现相同）。
  let run_end : Array[Int32] = []
  let mut i = 0
  while i < n {
    let mut k = i + 1
    while k < n && leaves[k].redefine_group == leaves[i].redefine_group {
      k = k + 1
    }
    let mut j = i
    while j < k {
      run_end.push(k)
      j = j + 1
    }
    i = k
  }
  for view in leaves {
    if view.redefine_group == 0 {
      continue
    }
    let vs = view.offset
    let ve = view.offset + view.total_length
    // 起点：第一个 offset >= vs 的叶子
    let mut lo = 0
    let mut hi = n
    while lo < hi {
      let mid = (lo + hi) / 2
      if leaves[mid].offset < vs {
        lo = mid + 1
      } else {
        hi = mid
      }
    }
    // 从左侧跨过 vs 的叶子：`premax_end` 单调不减，二分找**最早**一个
    // 「结束偏移 > vs」的叶子；它之前的叶子全在 vs 左侧结束，不可能相交。
    let vs64 = vs.to_int64()
    let mut start = lo
    let mut bl = 0
    let mut bh = lo
    while bl < bh {
      let mid = (bl + bh) / 2
      if premax_end[mid] > vs64 {
        bh = mid
      } else {
        bl = mid + 1
      }
    }
    if bl < lo {
      start = bl
    }
    let mut j = start
    while j < n {
      let other = leaves[j]
      if other.offset >= ve {
        break
      }
      if other.redefine_group == view.redefine_group {
        // 跳过整段同组叶子，而不是一个一个 continue（见 run_end 的说明）
        j = run_end[j]
        continue
      }
      j = j + 1
      let os_ = other.offset
      let oe = other.offset + other.total_length
      if vs < oe && os_ < ve {
        // 目标跨度之内的一切都属于「视图有权重新描述的存储」
        if span_within_exempt(exempt_spans, view.redefine_group, os_, oe) ||
          span_within_exempt(exempt_spans, other.redefine_group, vs, ve) {
          continue
        }
        raise InvalidLayout(
          "REDEFINES view '\{view.path}' (offset \{vs}, length \{view.total_length}) overlaps field '\{other.path}' (offset \{os_}, length \{other.total_length}): a redefining view may only re-describe its target's storage — shorten the view or move the following field (IBM: REDEFINES must not span other items)",
        )
      }
    }
  }
}

///|
/// `[start, end)` 是否完整落在该重定义组的某个「目标存储区间」里。
///
/// 只判**完整包含**：部分重叠说明视图已经伸到目标之外，那部分字节不归它，
/// 交给 B10 报错。`group_id == 0`（主视图）没有豁免区间。
fn span_within_exempt(
  exempt_spans : Array[(Int32, Int32, Int32)],
  group_id : Int32,
  start : Int32,
  end : Int32,
) -> Bool {
  if group_id == 0 {
    return false
  }
  for (g, ts, te) in exempt_spans {
    if g == group_id && start >= ts && end <= te {
      return true
    }
  }
  false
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
  /// 由 `compile_field` 在遇到 REDEFINES 子句时登记，`check_redefine_overlap`
  /// 用它豁免目标组内部的叶子（2026-11-12 审计，嵌套 REDEFINES）。
  exempt_spans : Array[(Int32, Int32, Int32)]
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
///   - `check_redefine_overlap` 看到同组就跳过，视图吞掉别的字段也能过；
///   - REDEFINES 目标解析也按裸名查（见 `Builder.by_name`），会指到别处的
///     同名项上。`R.G.Y` 与 `R.Y` 是两个字段，`R.G1.A` 与 `R.G2.A` 也是。
///
/// 返回：小写字段路径 → 组 id（从 1 开始）。
fn collect_redefine_groups(specs : Array[FieldSpec]) -> Map[String, Int32] {
  let entries : Array[(String, String?)] = []
  collect_redefine_entries(specs, "", entries)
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
/// 编译一个字段（递归）。
///
/// **偏移完全由 `b.cursor` 驱动**，不使用"父组累加子项长度"的写法 ——
/// 后者一旦遇到 REDEFINES 就会把共享字节重复计入（开发时真实踩到的 bug：
/// `redefines.cpy` 算成 35 而非 29）。
///
/// 规则：
///   - 普通字段：起点 = 当前 cursor，结束后 cursor = 起点 + 跨度。
///   - REDEFINES 字段：先存 `save = cursor`，把 cursor 挪到目标字段偏移，
///     编译自身得到跨度，最后 `cursor = max(save, target + span)`。
///     这样"重定义视图比原字段更长"时记录会正确延长，短则不变。
///   - 组：起点 = cursor，递归子项，组单次跨度 = 递归后的 cursor - 起点。
///
/// `group_id` 由 `collect_redefine_groups` 预先分配好；0 表示不参与重定义。
///
/// 返回值是该字段**单次出现**占用的字节数。

///|
/// 带溢出检查的偏移加法（C9）。
///
/// \`PIC X(100000) OCCURS 100000\` 的真实跨度是 10^10，Int32 装不下，
/// 静默回绕成 1410065408 —— 一个看起来正常但完全错误的记录长度。
/// 偏移运算必须显式检查：布局是后续一切解码的基线，这里的错误
/// 传播到每一条记录。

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
fn compile_field(
  b : Builder,
  spec : FieldSpec,
  path_prefix : String,
  groups : Map[String, Int32],
  inherited_group : Int32,
  inherited_redefining : Bool,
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
  let is_redefining = spec.redefines is Some(_) || inherited_redefining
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
  let occurs = if spec.occurs <= 0 { 1 } else { spec.occurs }
  let sync_m = match spec.pic {
    Some(pic) =>
      if spec.is_synced && !is_redefining {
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
        is_synced: spec.is_synced,
      }
      if occurs > 1 {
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
      if !is_filler {
        b.by_name[path.to_lower()] = field_base
        b.by_span[path.to_lower()] = total
      }
      b.cursor = checked_offset(field_base, total, "field '\{spec.name}' span")
      total
    }
    None => {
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
      // 递归期间新增的 REDEFINES 豁免区间（2026-11-17-b 审计）：豁免是在
      // `compile_field` 处理 REDEFINES 时按**当前元素**的绝对偏移登记的，
      // 而组级 OCCURS 的摊平发生在递归之后 —— 不把这份区间一起按元素复制，
      // 第 2..n 个元素的视图就会落进「不同组、重叠、无豁免」的判据里，
      // 一份合法 copybook 被整个拒收（同一结构去掉 OCCURS 却能通过）。
      let span_mark = b.exempt_spans.length()
      for child in spec.children {
        let _ = compile_field(b, child, path, groups, group_id, is_redefining)
      }
      let mut inner = b.cursor - field_base
      // **组级 OCCURS + 组内含 SYNC 项：组元素长度向上取整到组内最大 m**
      // （IBM「Slack bytes within records」最后一段：先算含内部 slack 的组
      // 长度，再除以组内任一基本项要求的**最大** m；余数非 0 就补 m-r 字节，
      // 追加在**每个组元素末尾**）。
      //
      // 不补这一段的后果：第 2 个元素的 SYNC 字段落在与第 1 个不同的相位上，
      // 于是「只有第一份 OCCURS 能解、其余全错位」—— 单个元素看起来完全正常，
      // 这也是它比元素内部的 slack 更难发现的原因。
      if occurs > 1 {
        let mut max_m = 0
        // **D1（未修）**：这里扫 `all` 才对（FILLER 不在 `leaves` 里），但
        // 改成 `all` 会把 f11 的形状从 15 推到 33 —— 因为 `all` 里的叶子已被
        // 内层 OCCURS 展开过，同一个 m 被重复计入。正确修法要按「未展开的
        // 基本项集合」判最大 m，是结构性改动，本轮没有做完，故保留原样。
        // 证据与手算见 `D:\code\moonbit\audit\IBM_DIVERGENCE.md` D1。
        let mut i = leaf_mark
        while i < b.leaves.length() {
          let lf = b.leaves[i]
          if lf.is_synced {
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
      if occurs > 1 {
        let mut i = leaf_mark
        while i < b.leaves.length() {
          let leaf = b.leaves[i]
          if leaf.occurs > 1 {
            // 防御：不应到达；保留原样避免错位
            i = i + 1
            continue
          }
          // 该叶子在单元素组内的相对偏移
          let rel = leaf.offset - field_base
          // 剥出叶子既有的下标后缀（内层摊平写入的 "(j)(k)..."），
          // 本层下标插在最前：X(j) 展开为 X(k)(j) —— 外层→内层顺序。
          let (base_path, inner_suffix) = split_index_suffix(leaf.path)
          // 先移除原条目，再按出现序插入展开副本
          let _removed = b.leaves.remove(i)
          let mut k = 1
          while k <= occurs {
            let expanded : FieldLayout = {
              ..leaf,
              offset: field_base + rel + (k - 1) * inner,
              path: "\{base_path}(\{k})\{inner_suffix}",
              occurs: 1,
              total_length: leaf.byte_length,
            }
            b.leaves.insert(i + (k - 1), expanded)
            k = k + 1
          }
          // 数组增长了 occurs-1；下一个源条目位置相应后移
          i = i + occurs
        }
        // 豁免区间同样按元素复制（2026-11-17-b 审计）：递归期间登记的
        // `(组 id, 目标起点, 目标终点)` 只对第 1 个元素成立，第 k 个元素的
        // 同一段存储整体平移 `(k-1)*inner`。只复制本次递归新增的条目
        // （`span_mark` 之后），外层已登记的区间由外层自己负责平移。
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
        is_synced: spec.is_synced,
      }
      b.all.push(fl)
      b.by_name[path.to_lower()] = field_base
      b.by_span[path.to_lower()] = total
      b.cursor = checked_offset(field_base, total, "group '\{spec.name}' span")
      // all_mark 之后新增的子项条目保持原样（渲染组结构用），
      // 但数据面只看 leaves，已经展开完毕。
      ignore(all_mark)
      total
    }
  }
  // REDEFINES 成员不延长记录：只有当自身跨度超出原字段时才延长。
  if group_id != 0 && spec.redefines is Some(_) {
    let end = field_base + span
    b.cursor = if end > save { end } else { save }
  }
  span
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
///   - 多个 `01` 同名（README 把「多个 01 并列拼接」列为已声明的简化），
///     各自的 `05 A` 都编译成 `R.A`；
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
/// 取**第一个** 01 作为记录名与主体；若存在多个 01，其余 01 视为独立的记录，
/// 但 `RecordLayout` 只能容纳一条 —— 因此本实现把后续 01 当作**并列拼接**
/// （偏移连续），并在 `all_fields` 里保留全部。这与 COBOL 一个文件多记录型的
/// 语义不同，是刻意的简化：`compile_layout` 的契约是"一条记录一份布局"。
pub fn compile_layout(
  specs : Array[FieldSpec],
) -> RecordLayout raise ParseError {
  if specs.length() == 0 {
    raise InvalidLayout("empty copybook: no fields")
  }
  let groups = collect_redefine_groups(specs)
  // REDEFINES 形态校验（CB-B10）：父项约束在编译前就能判（纯结构问题），
  // 长度/重叠约束要等偏移算完才判。两者都报 InvalidLayout，与既有的
  // 「REDEFINES target not found」同一错误类，CLI 文案一致。
  check_redefine_parentage(specs)
  let b = Builder::{
    cursor: 0,
    leaves: [],
    all: [],
    by_name: Map([]),
    by_span: Map([]),
    exempt_spans: [],
  }
  let mut record_name = ""
  for spec in specs {
    if record_name == "" {
      record_name = spec.name
    }
    let _ = compile_field(b, spec, "", groups, 0, false)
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
  // REDEFINES 视图不得吞掉其他字段的字节（CB-B10）：需要真实偏移，
  // 只能在布局算完之后判。放在路径唯一性之后，报错顺序更贴近根因。
  check_redefine_overlap(sorted_leaves, b.exempt_spans)
  RecordLayout::{
    name: record_name,
    byte_length: b.cursor,
    fields: sorted_leaves,
    all_fields: sorted_all,
    float_mode: Hfp,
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
  let base = compile_layout(specs)
  { ..base, float_mode, }
}

///|
/// 按名字查字段，大小写不敏感，支持 `RECORD.FIELD.SUB` 点分路径。
///
/// 查找顺序：
///   1. 完全匹配 path（大小写不敏感）
///   2. 完全匹配 name（大小写不敏感）
///   3. 后缀匹配：`NAME` 能命中 `RECORD.GROUP.NAME`
///
/// 后缀匹配是为了让 CLI 的 `--field CUST-ID` 这类简写可用，同时不牺牲精确性：
/// 若后缀命中多个，返回**第一个**（按 offset 排序），不做歧义报错 —— 这是
/// 查询辅助函数，不是数据入口。
pub fn RecordLayout::find(
  self : RecordLayout,
  name : StringView,
) -> FieldLayout? {
  let needle = name.to_owned().to_lower()
  for f in self.all_fields {
    if f.path.to_lower() == needle {
      return Some(f)
    }
  }
  for f in self.all_fields {
    if f.name.to_lower() == needle {
      return Some(f)
    }
  }
  let suffix = "." + needle
  for f in self.all_fields {
    if f.path.to_lower().has_suffix(suffix) {
      return Some(f)
    }
  }
  None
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
fn[T] field_value(field : FieldLayout, values : Map[String, T]) -> T? {
  match values.get(field.path) {
    Some(v) => Some(v)
    None => {
      let (base, suffix) = split_index_suffix(field.path)
      if only_first_indices(suffix) {
        match values.get(base) {
          Some(v) => Some(v)
          None => values.get(field.name)
        }
      } else {
        None
      }
    }
  }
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
    Comp1 => 4
    Comp2 => 8
    Comp3 => 0
    Display => 0
  }
}
