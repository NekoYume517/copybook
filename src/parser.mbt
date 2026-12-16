// Copybook 语法分析：PIC 子句解析 + 层级号建树
//
// ## COBOL 数据描述的整体形状
//
// 一份 copybook 就是一系列"数据描述项"（data description entry），每项以
// **层级号**（level number）开头，用句点收尾：
//
//     01  CUSTOMER-RECORD.
//         05  CUST-ID    PIC 9(8).
//         05  BALANCE    PIC S9(7)V99 COMP-3.
//         05  FLAGS.
//             10  ACTIVE PIC X(1).
//
// 层级号本身**不是**缩进、不是重复次数，而是**树深度的编码**：
//
//   - 层级号更大的项是"前面最近的、层级号更小的项"的子项；
//   - 层级号相同的项互为兄弟；
//   - 层级号更小的项回到上层。
//
// 这是 COBOL 唯一的结构表达方式 —— 缩进只是给人看的，编译器只看数字。
// 因此 `05` 之后出现 `10` 是子项，出现 `05` 是兄弟，出现 `01` 是新的记录。
//
// ## 组项 vs 基本项
//
// - 有 `PIC` 子句 → **基本项**（elementary item），有实际数据类型和长度；
// - 无 `PIC` 子句 → **组项**（group item），长度由子项求和决定。
//
// 基本项下面不能再挂子项，本实现对此**显式报错**（COBOL 也不允许）。
//
// ## 66 / 88 为什么不进树
//
// - `88` 是**条件名**（condition-name），挂在某个基本项下面，用 `VALUE`
//   列举该字段的合法取值，例如 `88 IS-ACTIVE VALUE 'Y'.`。它不占存储空间。
// - `66` 是 **RENAMES**，把一段连续字段重新命名成另一个视图，也不占空间。
//
// 二者都不是数据本身，混进 children 会让布局层把它们当成真实字段、
// 算出错误的字节偏移。所以本实现把它们**单独收集**
// （`parse_copybook_with_extras` / `parse_copybook_conditions`），
// 主树里只有 01..49 / 77 的数据项。
//
// ## 建树策略：先展平，再递归
//
// MoonBit 的 struct 是**值类型**：把节点 push 进父数组后再改 `node.children`
// 改不到数组里的那份副本。所以本实现不玩"压栈再回填"，而是两步走：
//
//   1. 扫描阶段把所有数据项解析成一个**扁平的** `Array[RawEntry]`（保持顺序）；
//   2. 建树阶段用 `level > parent_level` 做递归分界，纯函数式地组装出树。
//
// 第 2 步的判定很直接：一棵以 `parent_level` 为父的子树，就由「连续的、
// 层级号都 > parent_level 的项」组成；遇到第一个 `<= parent_level` 的项就收工。

///|
/// PIC 类别。`USAGE` 决定物理表示，`PIC` 类别决定逻辑含义。
pub(all) enum PicCategory {
  Numeric // PIC 9(...) / S9(...) / V / P
  Alphabetic // PIC A(...)
  Alphanumeric // PIC X(...)
  National // PIC N(...)，UTF-16BE，每码元 2 字节
  Edited // 含 Z * $ , . + - CR DB / B 0 的编辑型
}

///|
/// PIC 类别的规范名，用于布局报告
pub fn PicCategory::name(self : PicCategory) -> String {
  match self {
    Numeric => "NUMERIC"
    Alphabetic => "ALPHABETIC"
    Alphanumeric => "ALPHANUMERIC"
    National => "NATIONAL"
    Edited => "EDITED"
  }
}

///|
/// USAGE 子句：数据在存储里的物理形式。默认 `Display`。
pub(all) enum Usage {
  Display // 默认：zoned decimal 或字符
  Comp // COMP / COMP-4 / BINARY：二进制整数（COMP-5 是独立变体，见下）
  Comp3 // COMP-3 / PACKED-DECIMAL：打包十进制
  Comp1 // COMP-1 / FLOAT-SHORT：单精度浮点（4 字节）
  Comp2 // COMP-2 / FLOAT-LONG：双精度浮点（8 字节）
  /// COMP-5 / COMPUTATIONAL-5：**native binary**，与 COMP 存储宽度相同但
  /// 取值范围是容器满量程，而不是 PIC 声明的十进制位数（IBM「Computational
  /// items」COMPUTATIONAL-5 段：「can contain values up to the capacity of the
  /// native binary representation (2, 4, or 8 bytes), rather than being limited
  /// to the value implied by the number of nines in the picture」）。
  Comp5
}

///|
/// USAGE 的规范名，用于布局报告
pub fn Usage::name(self : Usage) -> String {
  match self {
    Display => "DISPLAY"
    Comp => "COMP"
    Comp3 => "COMP-3"
    Comp1 => "COMP-1"
    Comp2 => "COMP-2"
    Comp5 => "COMP-5"
  }
}

///|
/// PIC 子句解析结果。
///
/// `digits` 与 `scale` 的语义（与布局层对齐的契约）：
/// - `PIC S9(7)V99` → digits=7（整数位数）、scale=2，总位数 = digits + scale
/// - `PIC 9(8)` → digits=8、scale=0
/// - `PIC X(30)` → digits=30（字符数）、scale=0
/// - `PIC N(5)` → digits=5（字符数，字节数 = 5*2 由布局层算）
/// - `S` 前缀不进 digits，只置 `signed`
///
/// 编辑型（`ZZ,ZZ9.99`）的 `digits`/`scale` 与数字型同构：
/// 小数点左边的数字位计 `digits`，右边计 `scale`。插入字符（`$` `,` `.`
/// `CR` `DB` `+` `-`）不是数字位，但它们**确实占存储位置** ——
/// 编辑型字段的字节宽度由布局层的 `edited_storage_len` 算（去掉 `V` / `P` /
/// `S` 后的字符数），**不能**用 `pic_storage_len`（后者回答的是「模式串
/// 展开后有几个字符」，编辑型上会多算 `V` / `P`，见 PA9 的说明）。
pub(all) struct PicClause {
  category : PicCategory
  digits : Int32
  scale : Int32
  // 实际占存储的数字位数（C10）：P 缩放字符不占存储，所以
  // storage_digits = 整数位 + 小数位（不含 leading/trailing P）。
  // zoned/packed/COMP 的字节长度按它计算；`digits + scale` 仍是
  // 数值语义上的总位数（含 P 的隐含位），用于容量校验。
  storage_digits : Int32
  signed : Bool
  usage : Usage
  sign_separate : Bool
  sign_leading : Bool // SIGN SEPARATE 的位置：true = LEADING（符号字节在前），false = TRAILING
  /// 声明了 `JUSTIFIED RIGHT` / `JUST RIGHT`（CB-B5，2026-11-10 审计）。
  ///
  /// IBM 语义：字符项的值**右对齐、左侧补空格**。旧实现把子句整段吃掉、
  /// 编码恒左对齐，于是 `PIC X(5) JUSTIFIED RIGHT` 上写 `"AB"` 落盘是
  /// `C1 C2 40 40 40`，主机按右对齐读成 `"  AB"` —— 值被静默改变，而
  /// `verify` 因布局自洽仍报 byte-identical（同一条 copybook 上
  /// decode→encode 当然一致）。
  ///
  /// 只对字符类（X / A）有意义：数值与编辑型的 JUSTIFIED 在 COBOL 里
  /// 不产生对齐效果，编码路径按原样处理（见 encode_text 的调用方）。
  justified_right : Bool
  /// 声明了 `BLANK WHEN ZERO`（CB-B7，2026-11-10 审计）。
  ///
  /// IBM 语义：该 DISPLAY 数值项取值**为 0 时落盘是全空格**（`40 40 40`）。
  /// 旧实现把子句整段吃掉，于是 `_probe/p03_bz.dat`（3 个 0x40）这条完全
  /// 合法的记录被拒，报 "zoned zone nibble is 0x4, expected F" —— 错误内容
  /// 还与 copybook 的声明直接矛盾（copybook 说「零就是空格」）。
  ///
  /// 生效范围：只对 `usage == Display` 的数值项。COMP / COMP-3 / COMP-1 /
  /// COMP-2 上的 BWZ 按 IBM 规范是 no-op（既不报错也不改行为）——
  /// 二进制与打包格式的零有确定字节形态，没有「空格」概念。
  blank_when_zero : Bool
  pic_text : String // PIC 模式串原文（大写），供布局层兜底
}

///|
/// 数据描述项（语法树节点）。
///
/// `pic == None` 表示组项（group item），其长度由 `children` 求和。
pub(all) struct FieldSpec {
  level : Int32
  name : String
  pic : PicClause?
  redefines : String?
  occurs : Int32 // 默认 1；OCCURS 1 TO 5 取上界 5
  occurs_min : Int32 // OCCURS 1 TO 5 取下界 1；**省略最小值时也是 1**（IBM：a value of 1 is assumed）
  /// 本项**确实写了** OCCURS 子句（不区分上界是否为 1）。
  ///
  /// `occurs == 1` 与「没写 OCCURS」在数值上同形，但 IBM 的 SYNC 规则不同：
  /// 带 OCCURS 的组每个 occurrence 末尾都要补尾部 slack，即使只展开 1 份
  /// （review18 L1）。parser 如实置位；手建 FieldSpec 若写出 `occurs > 1`
  /// 或 `occurs_depending_on`，布局层仍按「带 OCCURS」处理。
  has_occurs : Bool
  occurs_depending_on : String?
  value_literal : String?
  /// VALUE 子句所在行/列（诊断定位用，不参与布局）。
  value_line : Int32
  value_col : Int32
  children : Array[FieldSpec]
  line : Int32
  group_usage : Usage? // 组项上写的 USAGE，供子项继承
  /// 声明了 SYNC / SYNCHRONIZED（NEW-4）。布局层**已实现** IBM 半字/全字/
  /// 双字对齐：slack 字节插在基本项之前并计入组长度；组级声明向下继承到
  /// 组内每个基本项。该标志供布局计算与诊断使用。
  is_synced : Bool
}

///|
/// 88 条件名（不占存储空间）
pub(all) struct ConditionName {
  name : String
  /// 所挂数据项的**完整路径**（`R.G` / `R.G.A`）。
  ///
  /// IBM「level-88」：条件名从属于**紧邻的前一个数据描述项**，而那一项
  /// 可以是组项。旧实现（PA3，第十五轮评审）这里只放「上一个基本项的名字」，
  /// 于是组项后面的 88 指到别组的字段、跨 01 时指到另一条记录、第一个 88
  /// 之前干脆是空串。现在按层级栈给出完整路径。
  parent : String
  values : Array[String] // VALUE 列举的取值（原始字面量文本）
  line : Int32
}

///|
/// 66 RENAMES 项（不占存储空间）
pub(all) struct RenamesEntry {
  name : String
  from : String
  thru : String? // RENAMES A THRU B 的 B
  line : Int32
}

///|
/// 扫描阶段的中间表示：一个已解析完子句的数据项，尚未建树
priv struct RawEntry {
  level : Int32
  name : String
  line : Int32
  /// 层级号 token 的列（1 起始）。诊断定位用：扁平表里原本只有行号，
  /// 于是「位数上限 / 字符项 SIGN」这类错误一律报 1 列（2026-12-10 评审）。
  col : Int32
  pic : PicClause?
  redefines : String?
  occurs : Int32
  occurs_min : Int32
  has_occurs : Bool
  occurs_depending_on : String?
  value_literal : String?
  /// VALUE 子句所在的行/列（诊断定位用，不参与布局）。
  value_line : Int32
  value_col : Int32
  /// 是否写了 JUSTIFIED / BLANK WHEN ZERO。无 PIC 的 COMP-1/2 既可能是
  /// 浮动基本项、也可能是组项，解析单条时无法判定；建树确认它有下级项后，
  /// 再按「组项专属子句」拒绝，避免把声明静默吞掉。
  justified_declared : Bool
  blank_when_zero : Bool
  group_usage : Usage?
  /// 组项上写的 SIGN 子句，`(leading, separate)`，供子项继承（CB-B6）。
  ///
  /// COBOL 规定组级 SIGN 作用于组内**全部带符号数值项**。解析期逐项互相
  /// 看不见，而 FieldSpec 是不可变值、构造后改不了，所以继承与 USAGE 走
  /// 同一条路：在 `build_children` **构造** FieldSpec 时自上而下传进去。
  ///
  /// 刻意**不**挂到公开的 `FieldSpec` 上：布局与数据面都不需要它（生效
  /// 结果是叶子 pic 上的 `sign_leading` / `sign_separate`），加公开字段会
  /// 迫使 7 处测试构造点跟着改，收益为零。
  group_sign : (Bool, Bool)?
  /// 本项**自己写了** SIGN 子句（CB-B6）：叶子显式声明优先于组级继承。
  /// 独立于 `group_sign`：后者只对组项（无 PIC）有意义，而叶子既要有
  /// 自己的 `sign_leading` 值，又要能被判断"是否该继承"。
  sign_declared : Bool
  // 本项**显式**声明的 USAGE（USAGE 子句或裸 COMP 族）。
  // 与 pic.usage 的区别：PIC 子句默认自带 Display，无法区分「写了
  // DISPLAY」与「默认 Display」——COBOL 标准规定子项显式声明优先于
  // 组级 USAGE，必须靠这个标志判别（R6）。
  explicit_usage : Usage?
  /// 声明了 `SYNC` / `SYNCHRONIZED`（NEW-4）。布局层按 IBM 规则补 slack；
  /// 这里只做语法标记，组级声明由 `build_children` 向下继承。
  is_synced : Bool
}

///|
/// 语法分析器的可变状态
priv struct ParserState {
  toks : Array[Token]
  mut pos : Int32
  conditions : Array[ConditionName]
  renames : Array[RenamesEntry]
}

///|
/// 当前 token（越界返回 Eof）
fn ParserState::peek(self : ParserState) -> Token {
  if self.pos < self.toks.length() {
    self.toks[self.pos]
  } else {
    { kind: Eof, line: 0, column: 0, }
  }
}

///|
/// 吃掉当前 token 并返回它
fn ParserState::advance(self : ParserState) -> Token {
  let t = self.peek()
  if self.pos < self.toks.length() {
    self.pos = self.pos + 1
  }
  t
}

///|
/// 当前是否 Eof
fn ParserState::at_eof(self : ParserState) -> Bool {
  match self.peek().kind {
    Eof => true
    _ => false
  }
}

///|
/// 当前是否是句点
fn ParserState::at_dot(self : ParserState) -> Bool {
  match self.peek().kind {
    Dot => true
    _ => false
  }
}

///|
/// 当前是否是某个关键字（大小写已在词法层统一为大写）
fn ParserState::at_keyword(self : ParserState, word : String) -> Bool {
  match self.peek().kind {
    Keyword(w) => w == word
    _ => false
  }
}

///|
/// 当前若是该关键字则吃掉，返回是否成功
fn ParserState::eat_keyword(self : ParserState, word : String) -> Bool {
  if self.at_keyword(word) {
    let _ = self.advance()
    true
  } else {
    false
  }
}

///|
/// 当前是否是某个**词**：关键字表里的词与普通标识符都算。
///
/// `CHARACTER` 这类 IBM 子句里的语法词不在本项目词法层的关键字表里，会被
/// 判成 Identifier；`eat_keyword` 只认 Keyword，于是 `SEPARATE CHARACTER`
/// 的 CHARACTER 被当成意外标识符（D7，2026-12-04 验收修复）。
fn ParserState::at_word(self : ParserState, word : String) -> Bool {
  match self.peek().kind {
    Keyword(w) => w == word
    Identifier(s) => s == word
    _ => false
  }
}

///|
fn ParserState::eat_word(self : ParserState, word : String) -> Bool {
  if self.at_word(word) {
    let _ = self.advance()
    true
  } else {
    false
  }
}

///|
/// 当前若是字段名则返回其文本（FILLER 视作名字）
fn ParserState::ident_here(self : ParserState) -> String? {
  match self.peek().kind {
    Identifier(s) => Some(s)
    Keyword(w) => if w == "FILLER" { Some("FILLER") } else { None }
    _ => None
  }
}

// ============================================================================
// 对外入口
// ============================================================================

///|
/// 语法分析主入口：把 copybook 源码解析成顶层记录数组。
///
/// 每个顶层数据项（通常是 `01`，也可能是 `77`）对应返回数组的一个元素。
/// 88 条件名与 66 RENAMES 不进树，需要时用 `parse_copybook_with_extras`。
///
/// 错误经过 `note_format_flip` 包装（CB-B8）：本函数是**唯一**的解析入口，
/// 在这里附注「文件被判定为定长格式及其依据」才能覆盖 parser 侧的
/// `SyntaxError`（p16 就是这类：词法没错，级别号被列切掉后语法报错）。
/// `tokenize` 内部也包了一层，覆盖只调用 `tokenize` 的调用方。
pub fn parse_copybook(source : StringView) -> Array[FieldSpec] raise ParseError {
  let (roots, _, _) = parse_with_format_fallback(source)
  roots
}

///|
/// 一次「按指定格式解析」的完整尝试：词法 + 语法，失败返回 `Err` 而不是抛。
///
/// 单独成函数是为了让「换格式重试」那条路能捕获第一次尝试的错误，再决定
/// 是报它、还是用第二种读法的结果（见 `parse_with_format_fallback`）。
fn parse_attempt(
  source : StringView,
  fixed : Bool,
) -> Result[
  (Array[FieldSpec], Array[ConditionName], Array[RenamesEntry]),
  ParseError,
] {
  try {
    let p = new_parser(tokenize_with_format(source, fixed))
    let roots = parse_program(p)
    Ok((roots, p.conditions, p.renames))
  } catch {
    e => Err(e)
  } noraise {
    v => v
  }
}

///|
/// 解析主入口（带「无序号定长」兜底，2026-12-13 第十一轮评审）。
///
/// ## 缺陷形态
///
/// 1-6 列空白的定长 copybook（无序号）、列 73-80 有标识号、又没有续行时，
/// `detect_fixed_format_ex` 的两个静态信号都不满足 —— 它回落自由格式，
/// 第 73 列起的标识号进了词法，报
/// `1:73: 期望级别号，得到数字 '100'`。同一内容只要把序号填进 1-6 列就正常。
///
/// ## 为什么不在 `detect_fixed_format_ex` 里加信号
///
/// 静态加「列 73 起是数字」会误伤自由格式的长数字字面量（`VALUE 1234…`
/// 跨过列 72）。所以改成**失败路径兜底**：先按主判定的格式解析，失败且
/// 文件形态像无序号定长（`unnumbered_fixed_plausible`，四条全满足）时，
/// 才按定长再读一次。成功路径（含 >72 列的自由格式长行）零影响。
fn parse_with_format_fallback(
  source : StringView,
) -> (Array[FieldSpec], Array[ConditionName], Array[RenamesEntry]) raise ParseError {
  let primary_fixed = primary_format_is_fixed(source)
  match parse_attempt(source, primary_fixed) {
    Ok(r) => r
    Err(e) =>
      if !primary_fixed && fixed_fallback_candidate(source, e) {
        match parse_attempt(source, true) {
          Ok(r2) => r2
          // 定长读法也失败：报**第一次**（自由格式）的错误 —— 那才是用户
          // 实际写法对应的诊断，不要拿一个「我们猜的格式」的错误顶替它。
          Err(_) => raise annotate_flip(e, source)
        }
      } else {
        raise annotate_flip(e, source)
      }
  }
}

///|
/// 按源码重新做一次格式判定，给错误附加「定长判定」说明（CB-B8）。
///
/// 判定是纯函数且代价极低（逐行看前 7 列），重算一次比把判定结果一路
/// 透传过 parser 更省事，也不会漏掉任何调用路径。
fn annotate_flip(err : ParseError, source : StringView) -> ParseError {
  let src = if source.length() > 0 && source[0] == 0xFEFF {
    source[1:]
  } else {
    source
  }
  let (fixed, has_sequence, dash_line) = detect_fixed_format_ex(
    split_lines(src),
  )
  note_format_flip(err, fixed, has_sequence, dash_line)
}

///|
/// 同 `parse_copybook`，但同时取出 88 条件名与 66 RENAMES。
pub fn parse_copybook_with_extras(
  source : StringView,
) -> (Array[FieldSpec], Array[ConditionName], Array[RenamesEntry]) raise ParseError {
  parse_with_format_fallback(source)
}

///|
/// 只取 88 条件名
pub fn parse_copybook_conditions(
  source : StringView,
) -> Array[ConditionName] raise ParseError {
  let (_, conds, _) = parse_copybook_with_extras(source)
  conds
}

///|
/// 只取 66 RENAMES
pub fn parse_copybook_renames(
  source : StringView,
) -> Array[RenamesEntry] raise ParseError {
  let (_, _, ren) = parse_copybook_with_extras(source)
  ren
}

///|
fn new_parser(toks : Array[Token]) -> ParserState {
  { toks, pos: 0, conditions: [], renames: [], }
}

// ============================================================================
// 第一遍：扫描成扁平表
// ============================================================================

///|
fn parse_program(p : ParserState) -> Array[FieldSpec] raise ParseError {
  let flat : Array[RawEntry] = []
  // **88 条件名要挂到「紧邻前一项」上**，而那一项可以是**组项**（IBM
  // 「level-88」），所以这里维护的不是「上一个基本项的名字」，而是完整的
  // 层级路径（PA3，第十五轮评审）。
  //
  // 旧实现只有一个 `last_elementary: String`，且只在 `entry.pic is Some(_)`
  // （基本项）时更新：
  //   - 88 紧跟在**组项**后面时，parent 留在上一个基本项上（跨组，实测
  //     `05 A PIC X(1). 05 G. 88 GF VALUE 'Y'.` 得 parent = 'A'）；
  //   - 组项 / 01 都不重置它，跨 01 时指到另一条记录的字段；
  //   - 第一个 88 之前没有任何基本项时仍是初始空串。
  // 层级栈与 `flat_entry_paths` 同一套父子判据（层级号更大的项挂在前面
  // 最近的、层级号更小的项下面），因此 01 / 同级项会自然回退。
  let mut last_path : String = ""
  let path_levels : Array[Int32] = []
  let path_names : Array[String] = []

  while !p.at_eof() {
    // 多余的句点（空语句）直接跳过
    if p.at_dot() {
      let _ = p.advance()
      continue
    }

    let start = p.peek()
    let lvl = match start.kind {
      Level(n) => n
      Number(n) =>
        raise SyntaxError(
          start.line,
          start.column,
          "期望级别号，得到数字 '\{n}'（合法级别号：01..49、66、77、88）",
        )
      other =>
        raise SyntaxError(
          start.line,
          start.column,
          "期望数据描述项（以级别号开头），得到 \{other.describe()}",
        )
    }
    let _ = p.advance()

    // ---- 66 RENAMES ----
    if lvl == 66 {
      let entry = parse_renames(p, start.line)
      p.renames.push(entry)
      skip_to_dot(p, "66 级 RENAMES 项", entry.name)
      continue
    }

    // ---- 88 条件名 ----
    if lvl == 88 {
      let name = match p.ident_here() {
        Some(s) => {
          let _ = p.advance()
          s
        }
        None =>
          raise SyntaxError(
            p.peek().line,
            p.peek().column,
            "88 级条件名缺少名字，得到 \{p.peek().kind.describe()}",
          )
      }
      let values = parse_condition_values(p, name, start.line, start.column)
      p.conditions.push({ name, parent: last_path, values, line: start.line, })
      skip_to_dot(p, "88 级条件名", name)
      continue
    }

    // ---- 77 / 01..49 ----
    let name = match p.ident_here() {
      Some(s) => {
        let _ = p.advance()
        s
      }
      None => "FILLER"
    }

    let entry = parse_entry_clauses(p, name)
    // IBM《EXTERNAL clause》《GLOBAL clause》：两者都只能写在 level-01 的
    // 数据描述项上。旧实现把关键字在所有层级直接吃掉（不存储、不报错），
    // 05/07/10 项上的 EXTERNAL/GLOBAL 因此被静默接受。它们不改变记录布局，
    // 但仍是语法约束，不能靠「布局透明」掩盖层级错误。
    if (entry.is_external || entry.is_global) && lvl != 1 {
      let clause_name = if entry.is_external { "EXTERNAL" } else { "GLOBAL" }
      raise SyntaxError(
        start.line,
        start.column,
        "数据项 '\{name}' 的 \{clause_name} 子句只能用于 level-01 数据项（IBM《EXTERNAL clause》《GLOBAL clause》），level-\{lvl} 上不允许",
      )
    }
    // **OCCURS 不允许出现在 01 / 77 层**（2026-11-15 审计）：IBM Enterprise
    // COBOL 明确规定 OCCURS 不能用于 level-01（IGYDS1063-E「An "OCCURS"
    // clause was found in the definition of a level-1 item」），level-77
    // 同禁。旧实现静默接受并把记录展开成 n 份（长度 ×n、exit 0 零提示）
    // —— 那是凭空发明一个 COBOL 不存在的存储声明，且「多份记录」的
    // 选择语义在本实现里由「多个 01 并列拼接」承接，OCCURS 展开给出的是
    // 另一种完全不同的布局。GnuCOBOL 默认接受 level-01 OCCURS 属方言
    // 扩展（-std=ibm-strict 同拒）；本项目目标平台是 IBM z/OS，按 IBM
    // 规则显式报错（与其它按 IBM 规则显式拒绝的解析校验同族）。02..49 层的
    // OCCURS（组级 / 叶级 / ODO / 嵌套展开）不受影响。
    if (lvl == 1 || lvl == 77) && entry.saw_occurs {
      raise SyntaxError(
        start.line,
        // 列号取**级别号 token 自己的列**（第十四轮评审 P7）：这里原本硬写
        // 1，缩进的 copybook 报 `2:1`，指针落在行首空格上 —— 与同一文件里
        // 其余诊断（PIC / 子句 / 位数上限都是真列号）两个精度。
        start.column,
        "层级号 \{lvl} 的项 '\{name}' 不允许 OCCURS 子句：IBM COBOL 规定 OCCURS 不能用于 level-01 / level-77（IGYDS1063-E），表定义必须写在 02..49 层的数据项上",
      )
    }
    flat.push({
      level: lvl,
      name,
      line: start.line,
      col: start.column,
      pic: entry.pic,
      redefines: entry.redefines,
      occurs: entry.occurs,
      occurs_min: entry.occurs_min,
      has_occurs: entry.saw_occurs,
      occurs_depending_on: entry.occurs_depending_on,
      value_literal: entry.value_literal,
      value_line: entry.value_line,
      value_col: entry.value_col,
      justified_declared: entry.justified_declared,
      blank_when_zero: entry.blank_when_zero,
      group_usage: entry.group_usage,
      group_sign: entry.group_sign,
      sign_declared: entry.sign_declared,
      explicit_usage: entry.explicit_usage,
      is_synced: entry.is_synced,
    })
    // 更新「紧邻前一项的完整路径」：77 是独立项（不进任何组的路径），
    // 其余项按层级号维护栈 —— 与 `flat_entry_paths` 同一套判据。
    if lvl == 77 {
      last_path = name
    } else {
      while path_levels.length() > 0 &&
            path_levels[path_levels.length() - 1] >= lvl {
        let _ = path_levels.pop()
        let _ = path_names.pop()
      }
      path_levels.push(lvl)
      path_names.push(name)
      last_path = join_dotted_path(path_names)
    }
  }

  // **`OCCURS ... DEPENDING ON` 的目标名必须存在**（第十四轮评审 P2）。
  // 判据放在扫描之后、建树之前：目标可以是任何一个已声明的项（含别的组
  // 下面的），要看到整张扁平表才能判断；而建树只关心形状，不该替它兜底。
  validate_odo_targets(flat)

  // 第二遍：建树，同时传播组级 USAGE（C5）。
  // COBOL 允许把 USAGE 写在组项上（`05 G USAGE COMP-3.`），组内没有自己
  // USAGE 子句的基本项继承它。逐项解析时互相看不到，而 FieldSpec 是不可变
  // 值，构造完成后再改写不了 —— 所以继承必须在 build_children **构造**
  // FieldSpec 时完成，自上而下把 inherited usage 传进去。
  // 优先级：自身显式声明 > 上层继承；无法区分「显式 USAGE DISPLAY」与
  // 「默认 DISPLAY」时按 IBM 编译器的行为，组声明优先。
  let (roots, _) = build_children(flat, 0, 0, None, None, false)
  check_redefine_no_value(roots)
  roots
}

// ============================================================================
// `OCCURS ... DEPENDING ON` 的目标名校验（第十四轮评审 P2）
// ============================================================================

///|
/// `OCCURS ... DEPENDING ON` 的目标名校验与解析（第十四轮评审 P2 /
/// 第十五轮评审 PA6）。
///
/// ## P2：目标必须存在（修复前实测）
///
///     01 R.
///        05 CNT PIC 9(1).
///        05 ITEMS PIC X(2) OCCURS 1 TO 5 TIMES DEPENDING ON CNTT.
///        05 TAIL PIC X(1).
///
/// `CNTT` 是 `CNT` 的拼写错误。修复前 `layout` exit 0、按上界 5 展开；
/// 而 `decode` / `encode` 走到 `layout_with_odo_counts_from_bytes`，报
/// `... object 'R.CNTT' for 'R.ITEMS' is not present in the layout` ——
/// 偏移 0 还是**合法字段 CNT 的偏移**。同一份 copybook 上「layout 成功」
/// 与「目标不存在」自相矛盾。
///
/// ## PA6：目标必须**不可变址**（IBM《OCCURS DEPENDING ON clause》）
///
/// object（identifier-1）不能变址：它不能是含 `OCCURS DEPENDING ON` 的项的
/// 下属，也不能在声明序上跟在任何长度可变的项之后。两条被实测证明会
/// **写出 decode 读不回的字节**、或让 decode 报假错的形态：
///
///     05  CNT1 PIC 9(1).
///     05  T1 OCCURS 0 TO 5 TIMES DEPENDING ON CNT1.
///         10  A PIC X(1).
///     05  CNT2 PIC 9(1).      <- 偏移随 T1 的实际长度浮动
///     05  T2 OCCURS 0 TO 5 TIMES DEPENDING ON CNT2.
///
/// （`encode` 写出 6 字节 exit 0，`verify` / `decode` 报
/// `field 'CNT2' out of bounds`。）以及「计数器在 `OCCURS n>1` 组之内」：
/// 外层每个元素都有一份自己的计数器，而解码只有一条记录级的计数表。
///
/// ## PA6：写回**唯一的完整路径**
///
/// `FieldSpec.occurs_depending_on` 存解析出的绝对路径（`R.G.CNT`），而不是
/// 调用方写的裸名 —— decode 侧要用它定位计数项。同名对象（两个组下各有一个
/// `CNT`）无法唯一解析时，解析期报歧义并要求调用方写限定名；否则 decode
/// 只能挑一个，挑错就是静默读错元素数。
///
/// layout / decode 侧的同族兜底消息保留：手建 `FieldSpec`（公开 API）不走
/// parser，仍会从那里报出来。
fn validate_odo_targets(flat : Array[RawEntry]) -> Unit raise ParseError {
  let mut saw_ref = false
  for e in flat {
    if e.occurs_depending_on is Some(_) || e.redefines is Some(_) {
      saw_ref = true
    }
  }
  if !saw_ref {
    return
  }
  let (paths, parents, roots) = flat_entry_facts(flat)
  let names : Array[String] = []
  for e in flat {
    names.push(e.name)
  }
  for k = 0; k < flat.length(); k = k + 1 {
    let e = flat[k]
    // ---- REDEFINES 的限定名（PA4）----
    match e.redefines {
      Some(target_text) =>
        if target_text.contains(".") {
          match
            resolve_name_ref(
              paths,
              parents,
              k,
              target_text,
              e.name,
              e.line,
              e.col,
              "REDEFINES",
            ) {
            Some(idx) => {
              if parents[idx] != parents[k] {
                raise SyntaxError(
                  e.line,
                  e.col,
                  "项 '\{e.name}' 的 REDEFINES 目标 '\{target_text}'（= '\{paths[idx]}'）不是同级兄弟：COBOL 的 REDEFINES 是把**紧邻前项**的存储重新描述一遍，目标必须与本项同一个父项、同一层；跨 01 与跨组重定义不成立",
                )
              }
              // 布局层按「同一父项 + 名字」解析目标，所以限定前缀只用于
              // 消歧，写回的是尾段（`R.G.A` -> `A`）。
              flat[k] = {
                ..flat[k],
                redefines: Some(last_name_segment(paths[idx])),
              }
            }
            None =>
              raise SyntaxError(
                e.line,
                e.col,
                "项 '\{e.name}' 的 REDEFINES 目标 '\{target_text}' 在整份 copybook 里不存在：限定名必须精确指向一个已声明的数据项。最接近的可用名字：\{pick_nearest_names(last_name_segment(target_text.to_upper()), names, 3)}",
              )
          }
        }
      None => ()
    }
    // ---- OCCURS ... DEPENDING ON（P2 + PA6）----
    match e.occurs_depending_on {
      Some(target_text) => {
        let target = target_text.to_upper()
        // IBM：FILLER 不得被显式引用（包括作为限定名的一段）；多个
        // FILLER 时更不能静默取第一个（review20/21）。
        let mut has_filler_seg = false
        for seg in target.split(".") {
          if seg.to_string().to_upper() == "FILLER" {
            has_filler_seg = true
            break
          }
        }
        if has_filler_seg {
          raise SyntaxError(
            e.line,
            e.col,
            "项 '\{e.name}' 的 OCCURS ... DEPENDING ON 目标不能是 FILLER：IBM 规定 FILLER 不得显式引用，DEPENDING ON 对象必须是有 data-name 的整数基本项",
          )
        }
        let idx = match
          resolve_name_ref(
            paths,
            parents,
            k,
            target,
            e.name,
            e.line,
            e.col,
            "OCCURS ... DEPENDING ON",
          ) {
          Some(i) => i
          None =>
            raise SyntaxError(
              e.line,
              e.col,
              "项 '\{e.name}' 的 OCCURS ... DEPENDING ON 目标 '\{target}' 在整份 copybook 里不存在（找不到同名数据项）：DEPENDING ON 必须指向本 copybook 里已声明的另一个数据项（简单名或限定名均可），否则变长表的元素个数无从确定 —— layout 会按上界静默展开，而 decode / encode 在运行期找不到这个计数项。最接近的可用名字：\{pick_nearest_names(last_name_segment(target), names, 3)}",
            )
        }
        // (a0) **必须落在本记录内**：level-77 是 stand-alone 项，它的字节既
        // 不被 decode 读、也不被 encode 写（`layout` 的 77 NOTE 自己就这么写），
        // 所以「计数从每条记录里的运行期对象值重算」对它是空话 —— 而
        // `RecordLayout::find` 恰好在 `all_fields` 里能命中 77 项，于是
        // `record_length_for_data` 会拿偏移 0 上那个其实是表首元素的字节当
        // 计数（实测 `77 CNT` + ODO 表：`decode` 报 record 1 too short、
        // `verify` 报 decode 成功但 encode 失败，两个入口对同一件事给互斥
        // 结论；第十五轮复核 F2）。
        if flat[roots[idx]].level != 1 {
          raise SyntaxError(
            e.line,
            e.col,
            "项 '\{e.name}' 的 OCCURS ... DEPENDING ON 目标 '\{target}'（= '\{paths[idx]}'）是 level-77 stand-alone 项：77 级项不属于任何 01 记录，它的字节既不被 decode 读也不被 encode 写，元素个数也就无从从记录里得到。请把这个计数器放进记录（例如移到 01 之下、变长表之前）",
          )
        }
        // (a00) **不能是表项自身或它的下属项**（review18 L2）：IBM 要求
        // DEPENDING ON 的对象是独立的整数基本项。目标等于表项、或目标位于
        // 表项内部时，元素个数取决于表自己解出来的值（循环定义）。
        if idx == k {
          raise SyntaxError(
            e.line,
            e.col,
            "项 '\{e.name}' 的 OCCURS ... DEPENDING ON 目标 '\{target}' 就是 OCCURS 表项自身：IBM 规定 DEPENDING ON 的对象必须是另一个独立的整数基本项，不能是表项本身",
          )
        }
        let mut inner_anc = parents[idx]
        while inner_anc >= 0 {
          if inner_anc == k {
            raise SyntaxError(
              e.line,
              e.col,
              "项 '\{e.name}' 的 OCCURS ... DEPENDING ON 目标 '\{target}'（= '\{paths[idx]}'）位于 OCCURS 表项自身之内：IBM 规定 DEPENDING ON 的对象不能变址，不能是表项自己的下属项",
            )
          }
          inner_anc = parents[inner_anc]
        }
        // (a01) **对象必须是无小数的基本数值项**（review18 L2）。旧实现
        // 接受 PIC X 计数器 / 带自身 OCCURS 的表 / 自引用表：parse 与
        // layout 成功，decode 却把 EBCDIC 文本 "2" 当次数或到运行期才报
        // 不相干的类型错。
        if flat[idx].has_occurs ||
          flat[idx].occurs > 1 ||
          flat[idx].occurs_depending_on is Some(_) {
          raise SyntaxError(
            e.line,
            e.col,
            "项 '\{e.name}' 的 OCCURS ... DEPENDING ON 目标 '\{target}'（= '\{paths[idx]}'）是 OCCURS 表项（或含 ODO 的项）：IBM 规定 DEPENDING ON 的对象不能变址，必须是独立的标量数据项",
          )
        }
        match flat[idx].pic {
          Some(target_pic) => {
            let integer_ok = match target_pic.category {
              Numeric =>
                match target_pic.usage {
                  Comp1 | Comp2 => false
                  _ => target_pic.scale == 0
                }
              _ => false
            }
            if !integer_ok {
              raise SyntaxError(
                e.line,
                e.col,
                "项 '\{e.name}' 的 OCCURS ... DEPENDING ON 目标 '\{target}'（= '\{paths[idx]}'）的 PIC 不是整数数值项（类别 \{target_pic.category.name()}，scale \{target_pic.scale}）：IBM 规定 DEPENDING ON 的对象必须是整数基本项（例如 PIC 9(2) / S9(2) DISPLAY、COMP、COMP-3 或 COMP-5；不能是字符、编辑型、带小数位或 COMP-1/COMP-2）",
              )
            }
          }
          None =>
            raise SyntaxError(
              e.line,
              e.col,
              "项 '\{e.name}' 的 OCCURS ... DEPENDING ON 目标 '\{target}'（= '\{paths[idx]}'）是组项而不是基本项：IBM 规定 DEPENDING ON 的对象必须是整数基本项",
            )
        }
        // (a) **不能是变址项**：上溯路径里不能有 OCCURS n>1 的祖先。
        let mut anc = parents[idx]
        let mut bad_anc = -1
        while anc >= 0 {
          if flat[anc].occurs > 1 {
            bad_anc = anc
          }
          anc = parents[anc]
        }
        if bad_anc >= 0 {
          raise SyntaxError(
            e.line,
            e.col,
            "项 '\{e.name}' 的 OCCURS ... DEPENDING ON 目标 '\{target}' 位于组项 '\{paths[bad_anc]}' 之内，而该组声明了 OCCURS \{flat[bad_anc].occurs} TIMES：IBM 规定 DEPENDING ON 的对象不能变址 —— object 不能位于任何 OCCURS n>1（含 `0 TO n`）的组之内，因为外层每个元素都有一份自己的计数器，而解码只有一条记录级的计数表，元素个数无从确定",
          )
        }
        // (b) **不能跟在含 ODO 的项之后**：**同一条记录**里声明序上有更早的
        // ODO 项即拒绝。跨 01 不算 —— 多个 01 按 IBM 的隐式重定义共享同一
        // 存储起点（长度取 max），前一条记录的表长不会挪动这条记录的字段。
        let mut j = 0
        let mut bad_odo = -1
        while j < idx {
          if roots[j] == roots[idx] &&
            flat[j].occurs_depending_on is Some(_) &&
            bad_odo < 0 {
            bad_odo = j
          }
          j = j + 1
        }
        if bad_odo >= 0 {
          raise SyntaxError(
            e.line,
            e.col,
            "项 '\{e.name}' 的 OCCURS ... DEPENDING ON 目标 '\{target}' 在声明序上位于含 OCCURS DEPENDING ON 的项 '\{flat[bad_odo].name}' 之后：IBM 规定 DEPENDING ON 的对象不能变址 —— object 不能跟在任何长度可变的项之后，否则它自己的偏移会随前一张表的实际长度浮动，encode 写出的字节 decode 读不回（实测报 field '...' out of bounds）",
          )
        }
        // 写回唯一的完整路径（decode 侧据此定位计数项）。
        flat[k] = { ..flat[k], occurs_depending_on: Some(paths[idx]), }
      }
      None => ()
    }
  }
}

///|
/// 把名字引用（简单名 / 全限定名 / 部分限定名）解析成扁平表下标。
///
/// 返回 `None` 表示「一个都对不上」（由调用方给出带上下文的「不存在」
/// 诊断）；对不上多个则是**歧义**，在这里直接报错并要求写限定名。
///
/// ## 简单名按**最近的限定作用域**解析（COBOL 的限定名规则）
///
/// 不能一上来就按最后一段做全局匹配：多记录 copybook（`01 R1.` / `01 R2.`
/// 各带一张 ODO 表和一个计数项 `CNT`）是真实世界最常见的形态，全局匹配会
/// 给每个 `DEPENDING ON CNT` 找到两个候选、报出**假歧义**。COBOL 的规则是
/// 「简单名指最近的、包含它的限定作用域里的那个」：先看本组，再逐级向外，
/// 只有真的找不到才回落到全局匹配（此时同名多个才是真歧义）。
fn resolve_name_ref(
  paths : Array[String],
  parents : Array[Int32],
  site : Int32,
  raw : String,
  site_name : String,
  site_line : Int32,
  site_col : Int32,
  clause : String,
) -> Int32? raise ParseError {
  let target = raw.to_upper()
  let dotted = target.contains(".")
  let matches : Array[Int32] = []
  if dotted {
    // 全限定（`R.G.CNT`）优先；否则按后缀（`G.CNT`）容忍部分限定。
    for j = 0; j < paths.length(); j = j + 1 {
      if paths[j] == target {
        matches.push(j)
      }
    }
    if matches.length() == 0 {
      let suffix = "." + target
      for j = 0; j < paths.length(); j = j + 1 {
        if paths[j].has_suffix(suffix) {
          matches.push(j)
        }
      }
    }
  } else {
    // 1) 最近的限定作用域：`<本组路径>.<名字>`，逐级向外。
    let mut scope = parents[site]
    let mut hit = -1
    while scope >= 0 && hit < 0 {
      let wanted = paths[scope] + "." + target
      let mut j = 0
      while j < paths.length() && hit < 0 {
        if paths[j] == wanted {
          hit = j
        }
        j = j + 1
      }
      scope = parents[scope]
    }
    // 2) 顶层（无父项）的同名项。
    if hit < 0 {
      let mut j = 0
      while j < paths.length() && hit < 0 {
        if paths[j] == target {
          hit = j
        }
        j = j + 1
      }
    }
    if hit >= 0 {
      return Some(hit)
    }
    // 3) 全局按最后一段：只有唯一命中才接受，多个即真歧义。
    for j = 0; j < paths.length(); j = j + 1 {
      if last_name_segment(paths[j]) == target {
        matches.push(j)
      }
    }
  }
  if matches.length() == 0 {
    return None
  }
  if matches.length() > 1 {
    let shown : Array[String] = []
    for m in matches {
      shown.push(paths[m])
    }
    raise SyntaxError(
      site_line,
      site_col,
      "项 '\{site_name}' 的 \{clause} 目标 '\{target}' 在 copybook 里有 \{matches.length()} 个同名数据项（\{joined_names(shown, 8)}）：无法唯一确定它指的是哪一个，请写限定名（如 \{shown[0]}）—— 猜一个会让 decode 读错计数器，元素个数随之全错",
    )
  }
  Some(matches[0])
}

///|
/// 扁平表里每一项的完整路径（`R.G.CNT` 形态）、**父项下标**（-1 = 顶层）与
/// **所属顶层项下标**（所属 01 / 77）。
///
/// 与 `build_children` 同一套父子判据：层级号更大的项挂到前面最近的、
/// 层级号更小的项下面。`77` 是独立项（stand-alone item），路径就是它自己、
/// 父项为 -1，也不当任何组的父。
///
/// 父项下标供 PA6 的「目标不能是变址项」判据上溯用（`OCCURS n>1` 的祖先）；
/// 顶层项下标把判据**限定在同一条记录里** —— `01 R1.` 与 `01 R2.` 各自带一张
/// ODO 表时，R1 的表长不会挪动 R2 里任何字段（多个 01 按 IBM 的隐式重定义
/// 共享同一存储起点、长度取 max），把跨 01 的 ODO 也算进「声明序之前」
/// 就会误拒合法的多记录 copybook。
fn flat_entry_facts(
  flat : Array[RawEntry],
) -> (Array[String], Array[Int32], Array[Int32]) {
  let out : Array[String] = []
  let parents : Array[Int32] = []
  let roots : Array[Int32] = []
  let levels : Array[Int32] = []
  let idxs : Array[Int32] = []
  let names : Array[String] = []
  for i = 0; i < flat.length(); i = i + 1 {
    let e = flat[i]
    let standalone = e.level == 77
    while levels.length() > 0 && levels[levels.length() - 1] >= e.level {
      let _ = levels.pop()
      let _ = idxs.pop()
      let _ = names.pop()
    }
    let parts : Array[String] = []
    if !standalone {
      for n in names {
        parts.push(n)
      }
    }
    parts.push(e.name)
    out.push(join_dotted_path(parts))
    if standalone {
      parents.push(-1)
      roots.push(i)
    } else {
      parents.push(if idxs.length() > 0 { idxs[idxs.length() - 1] } else { -1 })
      roots.push(if idxs.length() > 0 { idxs[0] } else { i })
      levels.push(e.level)
      idxs.push(i)
      names.push(e.name)
    }
  }
  (out, parents, roots)
}

///|
/// 用 `.` 把路径段连起来。
fn join_dotted_path(parts : Array[String]) -> String {
  let mut s = ""
  let mut first = true
  for p in parts {
    if first {
      s = p
      first = false
    } else {
      s = s + "." + p
    }
  }
  s
}

///|
/// 名字的最后一段（`R.G.CNT` → `CNT`；简单名原样返回）。
fn last_name_segment(s : String) -> String {
  let cs = s.to_array()
  let mut start = 0
  for i, c in cs {
    if c == '.' {
      start = i + 1
    }
  }
  chars_sub(cs, start, cs.length())
}

///|
/// 把前 k 个名字用 `、` 连成一句（歧义诊断里列出候选路径用）。
///
/// 与 `pick_nearest_names` 的区别：这里**保持原顺序**（声明序），不按编辑
/// 距离重排 —— 同名候选之间没有「更接近」可言，声明序才是用户能对照的。
fn joined_names(names : Array[String], k : Int32) -> String {
  let mut s = ""
  let mut i = 0
  while i < names.length() && i < k {
    if i == 0 {
      s = names[i]
    } else {
      s = s + "、" + names[i]
    }
    i = i + 1
  }
  s
}

///|
/// 编辑距离（Levenshtein），给「最接近的可用名字」排序用。
///
/// 名字都很短（COBOL 名字 ≤ 30 字符、copybook 条目数有限），朴素动态规划
/// 足够；不引第三方依赖。
fn name_edit_distance(a : String, b : String) -> Int32 {
  let ca = a.to_array()
  let cb = b.to_array()
  let m = cb.length()
  let mut prev : Array[Int32] = []
  let mut j0 = 0
  while j0 <= m {
    prev.push(j0)
    j0 = j0 + 1
  }
  let mut i = 0
  while i < ca.length() {
    let cur : Array[Int32] = []
    cur.push(i + 1)
    let mut j = 1
    while j <= m {
      let cost = if ca[i] == cb[j - 1] { 0 } else { 1 }
      let del = prev[j] + 1
      let ins = cur[j - 1] + 1
      let sub = prev[j - 1] + cost
      let mut best = del
      if ins < best {
        best = ins
      }
      if sub < best {
        best = sub
      }
      cur.push(best)
      j = j + 1
    }
    prev = cur
    i = i + 1
  }
  prev[m]
}

///|
/// 从可用名字里挑 k 个离 `target` 最近的（编辑距离升序，同距离按字典序），
/// 用 `、` 连成一句 —— 拼写错误的那个目标名应该一眼就能对上正确名字。
fn pick_nearest_names(
  target : String,
  names : Array[String],
  k : Int32,
) -> String {
  let cand : Array[String] = []
  let dists : Array[Int32] = []
  for n in names {
    let mut dup = false
    for c in cand {
      if c == n {
        dup = true
      }
    }
    if !dup {
      cand.push(n)
      dists.push(name_edit_distance(target, n))
    }
  }
  let picked : Array[String] = []
  while picked.length() < k && cand.length() > 0 {
    let mut bi = 0
    let mut j = 1
    while j < cand.length() {
      if dists[j] < dists[bi] || (dists[j] == dists[bi] && cand[j] < cand[bi]) {
        bi = j
      }
      j = j + 1
    }
    picked.push(cand[bi])
    // 用「末项覆盖 bi 再 pop」删除，避免依赖 Array::remove
    let last = cand.length() - 1
    cand[bi] = cand[last]
    dists[bi] = dists[last]
    let _ = cand.pop()
    let _ = dists.pop()
  }
  let mut s = ""
  let mut first = true
  for p in picked {
    if first {
      s = p
      first = false
    } else {
      s = s + "、" + p
    }
  }
  s
}

///|
/// 递归建树。
///
/// 从 `start` 开始，收集所有 `level > parent_level` 的连续项作为兄弟，
/// 每项再递归收集自己的子项。返回 `(本层子树, 下一个未消费的下标)`。
///
/// 这个判定之所以成立，是因为 COBOL 的层级号保证了：
/// 一棵子树的全部后代层级号都严格大于子树根的层级号，
/// 而子树结束后遇到的下一个项的层级号一定 `<= 子树根层级`。

///|
/// 是否数值类别（`PicCategory` 未实现 Eq，用模式匹配）。
///
/// CB-B6 的组级 SIGN 只作用于数值项：字符类与编辑型不吃 SIGN 子句。
fn is_numeric_category(c : PicCategory) -> Bool {
  match c {
    Numeric => true
    _ => false
  }
}

///|
/// 数值项的**位数上限**（D7，2026-12-04 验收修复）。
///
/// IBM Enterprise COBOL ARITH(EXTEND)：DISPLAY（zoned）与 PACKED-DECIMAL /
/// COMP-3 最多 31 位；COMP / COMP-4 / BINARY / COMP-5 仍受 8 字节二进制
/// 容器限制为 18 位。判据必须放在**建树之后**：`PIC 9(25) COMP-3` 的
/// USAGE 写在 PIC 之后，组级继承（`05 G USAGE COMP-3. 10 X PIC 9(25).`）
/// 更是要等 `build_children` 把 usage 下传后才知道。
///
/// `PicClause` 是公开可手建的（`manual_pic_layout_overflow_test` 锁着
/// 「位数极大时宽度公式仍用 Int64 算，不回绕」），所以这条只作用于 parser
/// 自己产出的 spec，不放进 `pic_byte_length`。

///|
/// numeric-edited 项的 digit-position 数（IBM「Symbols used in the PICTURE
/// clause」：digit position 是 9 / Z / * / P；`0` 是 zero insertion character，
/// **不计**）。不能用 `storage_digits`：它把 `0` 也算进去、把 `P` 排除
/// （review19）。
fn edited_digit_position_count(
  text : String,
  line : Int32,
  column : Int32,
) -> Int32 {
  let chars = expand_pic(text, line, column) catch { _ => text.to_array() }
  let mut n = 0
  for c in chars {
    match c {
      '9' | 'Z' | '*' | 'P' => n = n + 1
      _ => ()
    }
  }
  n
}

///|
fn check_pic_digit_limit(
  pic : PicClause,
  line : Int32,
  col : Int32,
) -> Unit raise ParseError {
  // **numeric-edited 也有 digit positions 上限**（2026-12-10 修正）：
  // IBM「Numeric-edited items」规定 digit positions 最多 18（ARITH(COMPAT)）
  // / 31（ARITH(EXTEND)）。本实现整体按 ARITH(EXTEND) 口径，故取 31。
  // 旧实现对 Edited 直接 return，`PIC 9(40).99`（42 位）被静默接受。
  // review19：0 是插入字符、P 计 digit position，不能沿用 storage_digits。
  match pic.category {
    Edited => {
      let digit_positions = edited_digit_position_count(pic.pic_text, line, col)
      if digit_positions > 31 {
        raise SyntaxError(
          line,
          col,
          "PIC '\{pic.pic_text}' 有 \{digit_positions} 位数字位，超过 numeric-edited 的上限 31 位（ARITH(EXTEND)）；注意 0 是插入字符、P 计入 digit position",
        )
      }
      return
    }
    Numeric => ()
    _ => return
  }
  match pic.usage {
    Comp1 | Comp2 => return
    _ => ()
  }
  let total = if pic.scale < 0 {
    pic.storage_digits - pic.scale
  } else if pic.digits == 0 && pic.scale > pic.storage_digits {
    pic.scale
  } else {
    pic.digits + pic.scale
  }
  match pic.usage {
    Comp3 =>
      if total > 31 {
        raise SyntaxError(
          line,
          col,
          "PIC '\{pic.pic_text}' 共 \{total} 位数字，超过 PACKED-DECIMAL 在 ARITH(EXTEND) 下的上限 31 位",
        )
      }
    Display =>
      if total > 31 {
        raise SyntaxError(
          line,
          col,
          "PIC '\{pic.pic_text}' 共 \{total} 位数字，超过 DISPLAY 在 ARITH(EXTEND) 下的上限 31 位",
        )
      }
    _ =>
      if total > 18 {
        raise SyntaxError(
          line,
          col,
          "PIC '\{pic.pic_text}' 共 \{total} 位数字，超过上限 18 位（只有 DISPLAY 与 PACKED-DECIMAL 在 ARITH(EXTEND) 下允许到 31 位）",
        )
      }
  }
}

///|
/// Usage 的结构相等比较（enum 无参数变体；类型未实现 Eq trait）。
fn usage_same(a : Usage, b : Usage) -> Bool {
  match (a, b) {
    (Display, Display) => true
    (Comp, Comp) => true
    (Comp3, Comp3) => true
    (Comp1, Comp1) => true
    (Comp2, Comp2) => true
    (Comp5, Comp5) => true
    _ => false
  }
}

///|
/// 在数据项及其后代里找第一个带 VALUE 字面量的项（用于 REDEFINES 子树检查）。
fn find_value_spec(spec : FieldSpec) -> FieldSpec? {
  if spec.value_literal is Some(_) {
    return Some(spec)
  }
  for child in spec.children {
    match find_value_spec(child) {
      Some(v) => return Some(v)
      None => ()
    }
  }
  None
}

///|
/// IBM《REDEFINES clause》：重定义项（data-name-1）及其所有从属项都不得包含
/// VALUE 子句。VALUE 在 REDEFINES 视图上不会影响存储/默认值语义，却会被
/// 解析器照收；这属于 accepted-invalid，应当在解析期拒绝。
fn check_redefine_no_value(specs : Array[FieldSpec]) -> Unit raise ParseError {
  for spec in specs {
    if spec.redefines is Some(_) {
      match find_value_spec(spec) {
        Some(v) =>
          raise SyntaxError(
            v.line,
            1,
            "REDEFINES 项 '\{spec.name}' 及其从属项不得包含 VALUE 子句，但 '\{v.name}' 写了 VALUE（IBM《REDEFINES clause》）；请删掉该 VALUE",
          )
        None => ()
      }
    }
    check_redefine_no_value(spec.children)
  }
}

///|
/// 组级 SIGN 的语法前提：组内至少有一个带 `S` 的 DISPLAY 数值基本项
/// （IBM《SIGN clause》）。否则 SIGN 是一个没有任何作用对象的声明，
/// 旧实现照收并静默忽略。
fn has_signed_display_leaf(specs : Array[FieldSpec]) -> Bool {
  for s in specs {
    match s.pic {
      Some(pc) =>
        match pc.category {
          Numeric =>
            if pc.signed && usage_same(pc.usage, Display) {
              return true
            }
          _ => ()
        }
      None => if has_signed_display_leaf(s.children) { return true }
    }
  }
  false
}

///|
fn build_children(
  flat : Array[RawEntry],
  start : Int32,
  parent_level : Int32,
  inherited_usage : Usage?,
  inherited_sign : (Bool, Bool)?,
  inherited_sync : Bool,
) -> (Array[FieldSpec], Int32) raise ParseError {
  let out : Array[FieldSpec] = []
  let mut i = start
  // **level-77 永不作为子项**（2026-12-10 修正）：77 是 standalone item，不属于
  // 任何组。旧的 `level > parent_level` 会把 `01 R. 05 G. 77 C` 里的 77 收成
  // G 的子项（造出 `R.G.C`）。根层（parent_level == 0）照常收它当顶层项；
  // 非根层遇到 77 就停下，交回根层处理。
  while i < flat.length() &&
        flat[i].level > parent_level &&
        (parent_level == 0 || flat[i].level != 77) {
    let e = flat[i]
    i = i + 1
    // USAGE 继承（R6）分两件事：
    //   1. **下传给子项**（组项的角色）：组项自身显式声明的 USAGE
    //      （group_usage）仍是最优先的继承来源，其次上层继承 —— 这条
    //      不能因为「本项自己显式声明了」而失效。
    //   2. **落到本项**（基本项的角色）：仅当本项**未显式声明** USAGE
    //      时才接受 down 覆盖 pic.usage；显式声明（USAGE 子句或裸
    //      COMP 族）按 COBOL 标准优先，parse_entry_clauses 已合并进
    //      pic.usage，这里不再改写。
    let down : Usage? = match e.group_usage {
      Some(u) => Some(u)
      None => inherited_usage
    }
    // 组级 SIGN 继承（CB-B6，2026-11-10 审计）：COBOL 规定组项上的 SIGN
    // 子句作用于组内**全部**带符号数值项。旧实现只把 SIGN 合并进叶子自己
    // 的 PIC，组项（pic == None）上那份被原地丢弃 —— 真实 IBM 记录
    // （`C1 F2 F3` = +123，`05 G SIGN IS LEADING.`）因此解不出，
    // `SIGN ... SEPARATE` 还会少算那个符号字节、记录长度错位。
    let down_sign : (Bool, Bool)? = match e.group_sign {
      Some(s) => Some(s)
      None => inherited_sign
    }
    // 组级 SYNC 下传（2026-11-13 审计）：IBM 的 `SYNCHRONIZED` 写在组项上时
    // **等价于写在组内每个基本项上**。旧实现只把标志留在组项自己身上（组项
    // 不进 `layout.fields`），叶子因此拿不到任何信号：`05 G SYNC. + 10 A
    // PIC S9(4) COMP.` 的 `layout` 报告一个字都不提，而同一份 copybook 把
    // SYNC 写在叶子上就会逐行标注 —— README 承诺「对每个 SYNC 字段逐行标注，
    // 并在末尾汇总警告」，组级写法落空。与组级 USAGE/SIGN 同一手法向下 OR。
    let down_sync = e.is_synced || inherited_sync
    let (kids, next_i) = build_children(
      flat,
      i,
      e.level,
      down,
      down_sign,
      down_sync,
    )
    i = next_i
    // 77 是**独立项**（stand-alone item）：COBOL 规定它只能是顶层项，不参与
    // 层级号建树、不能挂在任何组里。`build_children` 的非根层循环已在遇到
    // 77 时停下（见该函数 while 条件），所以 77 永远不会以 `parent_level != 0`
    // 的身份进入这里 —— 它只会由根层当作顶层项消费。此处不再需要「组内 77
    // 报错」的分支（2026-12-10 修正：IBM 层面 `01` 之后写 77 合法）。
    // 组级 SIGN 只能作用于带 S 的 DISPLAY 数值基本项；组内一个都没有时
    // 该子句是空声明，按 IBM 语法直接拒绝（而不是照收后静默忽略）。
    match e.group_sign {
      Some(_) =>
        if !has_signed_display_leaf(kids) {
          raise SyntaxError(
            e.line,
            e.col,
            "组项 '\{e.name}' 的 SIGN 子句没有可作用的子项：IBM 规定 SIGN 只能用于 PIC 含 S 的 DISPLAY/NATIONAL 数值基本项（或至少包含一个这种基本项的组项）；该组内没有带 S 的 DISPLAY 数值基本项（COMP / COMP-3 / COMP-1 / COMP-2 的符号在表示内部）。请删掉组级 SIGN 或给子项改用 DISPLAY + PIC S9(...)",
          )
        }
      None => ()
    }
    // **无 PIC 的 COMP-1/2 既可能是基本项，也可能是组项的 USAGE 继承源**。
    // 解析单条时无法预知后面有没有更深层级，所以 `parse_entry_clauses` 先
    // 按基本项合成一个浮动 PIC；建树一旦发现它有下级项，就必须把这个合成
    // PIC 撤掉，否则会误报「基本项不能有下级项」，同时丢掉合法的组级继承
    // （`05 G USAGE COMP-1. 10 A. 10 B.`）。
    let synthetic_float = match e.pic {
      Some(pc) =>
        (usage_same(pc.usage, Comp1) || usage_same(pc.usage, Comp2)) &&
        pc.digits == 0 &&
        pc.storage_digits == 0
      None => false
    }
    let parsed_pic : PicClause? = if kids.length() > 0 && synthetic_float {
      None
    } else {
      e.pic
    }
    // 基本项（有 PIC）不能再挂子项
    if kids.length() > 0 {
      match parsed_pic {
        Some(_) =>
          raise SyntaxError(
            e.line,
            // 列号取该条目的级别号列（第十四轮评审 P7）：原写法
            // `e.level * 0 + 1` 是「扁平表里没有列号」时期的占位，而
            // `RawEntry.col` 早就在了 —— 缩进文件里报 2:1 指到空格上。
            e.col,
            "基本项 '\{e.name}' 带 PIC 子句，不能有下级项（COBOL 不允许）",
          )
        None => ()
      }
      // 组级 COMP-1/2 在解析单条时被当作可能的浮动基本项，跳过了
      // 「基本项专属子句」的拒绝；确认它是组项后补上同一判据。
      if synthetic_float {
        match e.value_literal {
          Some(_) =>
            raise SyntaxError(
              e.line,
              e.col,
              "VALUE 只能用于基本项，不能用在组项 '\{e.name}' 上（IBM 规则）：组项的字节完全由子项决定，没有位置承载这个值",
            )
          None => ()
        }
        if e.justified_declared {
          raise SyntaxError(
            e.line,
            e.col,
            "JUSTIFIED 只能用于基本字符项（alphabetic / alphanumeric / national），不能用在组项 '\{e.name}' 上（IBM 规则）",
          )
        }
        if e.blank_when_zero {
          raise SyntaxError(
            e.line,
            e.col,
            "BLANK WHEN ZERO 只能用于基本数值项（numeric / numeric-edited），不能用在组项 '\{e.name}' 上（IBM 规则）",
          )
        }
      }
    }
    // 组级 USAGE 落到基本项：仅有 PIC、**未显式声明 USAGE**、且继承到的
    // usage 与自身不同时改写。显式声明过的一律保留 parse_entry_clauses
    // 合并后的结果（那里已把 explicit_usage 覆盖进 pic.usage）。
    let final_pic : PicClause? = match parsed_pic {
      Some(pc) => {
        let base = if e.explicit_usage is Some(_) {
          pc
        } else {
          match down {
            Some(u) =>
              if usage_same(pc.usage, u) {
                pc
              } else {
                { ..pc, usage: u, }
              }
            None => pc
          }
        }
        // 组级 SIGN 落到基本项（CB-B6）：**叶子自己没写** SIGN、且是带有
        // 符号的数值项时才继承。三条边界按 IBM 规则：
        //   1. 叶子显式写了 SIGN → 叶子优先（用 `e.sign_declared` 判，
        //      **不能**用 `sign_leading == false` —— TRAILING 与「没写」同值，
        //      否则 `SIGN IS TRAILING` 的叶子会被组里的 LEADING 覆盖）；
        //   2. 组级 SIGN 不把无符号字段变成有符号 —— PIC 必须自带 `S`；
        //   3. 只作用于数值项（编辑型的符号由模式串表达，`SIGN SEPARATE`
        //      在编辑型上已由 CB-B12 在 parse_entry_clauses 里拒绝）。
        // SEPARATE 的 +1 符号字节由既有叶子级 `sign_separate` 的布局规则
        // 自然带上（layout.mbt 的 pic_byte_length，只有 Display 数值吃 +1）。
        match inherited_sign {
          Some((leading, separate)) =>
            if !e.sign_declared &&
              base.signed &&
              is_numeric_category(base.category) &&
              usage_same(base.usage, Display) {
              Some({ ..base, sign_leading: leading, sign_separate: separate, })
            } else {
              Some(base)
            }
          None => Some(base)
        }
      }
      None => None
    }
    // **无 PIC 的叶子必须靠 USAGE 决定是否有固定宽度**（CB-46 的扩展）。
    // COMP-1/2 宽度固定 4 / 8，合法；COMP / COMP-3 的宽度完全由 PIC 位数
    // 决定，没有 PIC 就没有宽度可言。旧判据只看本项自己声明的 group_usage，
    // 漏掉了**从组项继承**的形态：
    //
    //     01 R.
    //       05 G USAGE COMP-3.
    //         10 A.                 <- 无 PIC、无子项，继承 COMP-3
    //         10 B PIC 9(2).
    //
    // A 被静默当成零宽度空组丢弃，记录长度只剩 B 的 2 字节，其后字段全部
    // 前移；`verify` 仍按错布局自洽往返。COMP 同理。现在用 `down`
    // （本项显式 USAGE 或祖先继承）对叶子统一判据，宁可显式拒绝。
    let leaf_pic : PicClause? = match final_pic {
      Some(_) => final_pic
      None =>
        if kids.length() == 0 {
          match down {
            Some(Comp1) => Some(float_pic(Comp1))
            Some(Comp2) => Some(float_pic(Comp2))
            Some(u) =>
              match u {
                Comp | Comp3 =>
                  raise SyntaxError(
                    e.line,
                    e.col,
                    "项 '\{e.name}' 没有 PIC 子句、也没有下级项，但（自身声明或从组项继承的）USAGE 是 \{u.name()}：\{u.name()} 的字节宽度由 PIC 的位数决定（COMP-3 是 ceil((位数+1)/2)，COMP 按位数取 2/4/8），没有 PIC 就没有宽度可言。补上 PIC（如 PIC 9(5)），或删掉这条声明（只有 COMP-1 / COMP-2 可以不写 PIC，其宽度固定为 4 / 8）",
                  )
                _ => None
              }
            None => None
          }
        } else {
          None
        }
    }
    // **数值位数上限按最终 USAGE 判**（D7，2026-12-04 验收修复）：
    // 到这里 `leaf_pic` 已经合并了显式 USAGE 与组级继承，是唯一权威的
    // 最终 shape。`PIC 9(25) COMP-3` 合法；`PIC 9(19)`（Display）仍拒绝。
    match leaf_pic {
      Some(pc) => check_pic_digit_limit(pc, e.line, e.col)
      None => ()
    }
    // **字符类 / 编辑型 PIC 不能配数值 USAGE**（2026-12-10 评审上移到解析期；
    // 第十四轮评审 P5 把 Edited 补进判据）。
    //
    // 旧实现在 `pic_byte_length` 里报 `PIC X/A cannot use numeric USAGE (...)`，
    // 那条消息里**没有字段名、没有行号、没有列号**：一百个字段的 copybook 里
    // 只能二分寻找；组级继承的形态（`05 G USAGE COMP-3.` + `10 A PIC X(2).`）
    // 连 PIC 文本都看不出来。这里 `final_pic` 已经把显式 USAGE 与组级继承
    // 合并完，`e.name` / `e.line` / `e.col` 又都在手上，是唯一能定位的位置。
    //
    // **P5（accept-invalid + report-lies）**：判据原先只列了
    // Alphabetic / Alphanumeric / National，`Edited` 落进 `_ => ()` 被静默
    // 放过 —— `05 A PIC Z(3) COMP-3.` 的 layout 报告印 `EDITED(3) COMP-3`、
    // 宽度 3（文本），encode 写 EBCDIC 文本，一个打包字节都没有：USAGE 声明
    // 与实现彻底分离，报告还把它当成生效的。edited item 的每个字符位置由
    // 模式串（Z * $ , . + - CR DB）固定，没有数字位可编码成二进制/打包格式。
    //
    // `layout.mbt` 的同名守卫保留：手建 `PicClause`（公开 API）不走这里。
    match leaf_pic {
      Some(pc) =>
        match pc.usage {
          Display => ()
          u =>
            match pc.category {
              Alphabetic | Alphanumeric | National =>
                raise SyntaxError(
                  e.line,
                  e.col,
                  "基本项 '\{e.name}' 的 PIC '\{pc.pic_text}' 不能配 USAGE \{u.name()}：字符类 PIC（X / A / N）没有数字位，字节宽度只由字符数决定，数值 USAGE（COMP / COMP-3 / COMP-1 / COMP-2 / COMP-5）在这里没有意义。组级 USAGE 继承到字符项也算（IBM 规则）",
                )
              Edited =>
                raise SyntaxError(
                  e.line,
                  e.col,
                  "基本项 '\{e.name}' 的 PIC '\{pc.pic_text}' 不能配 USAGE \{u.name()}：numeric-edited PIC（Z * 美元符 , . + - CR DB）的每个字符位置由模式串固定，宽度是「模式串占多少位」而不是「多少数字位」，没有数字位可编码成二进制/打包格式，数值 USAGE（COMP / COMP-3 / COMP-1 / COMP-2 / COMP-5）在这里没有意义（IBM 规则）",
                )
              Numeric => ()
            }
        }
      None => ()
    }
    // **VALUE 字面量必须与 PIC 声明相容**（IBM《VALUE clause》Format 1：
    // 初始值按数据项的类型与长度解释）。旧实现只把字面量原样存进
    // `value_literal`，`PIC 9(3) VALUE 12345`（5 位进 3 位）、
    // `PIC X(2) VALUE "ABCDE"`（5 字符进 2 字符）都 exit 0 —— 声明了一个
    // 编码路径根本写不进去的初值，`decode` 时按 PIC 读回的是别的字节。
    // 这里在解析期按类别检查容量与小数位，超限即拒绝（不截断、不四舍五入）。
    if leaf_pic is Some(pc) {
      match e.value_literal {
        Some(lit) =>
          check_value_fits_pic(lit, pc, e.name, e.value_line, e.value_col)
        None => ()
      }
    }
    out.push({
      level: e.level,
      name: e.name,
      pic: leaf_pic,
      redefines: e.redefines,
      occurs: e.occurs,
      occurs_min: e.occurs_min,
      has_occurs: e.has_occurs,
      occurs_depending_on: e.occurs_depending_on,
      value_literal: e.value_literal,
      value_line: e.value_line,
      value_col: e.value_col,
      children: kids,
      line: e.line,
      // 只有组项才对外暴露继承源；无 PIC 的 COMP-1/2 叶子在解析期曾被
      // 当作可能的组项保留 group_usage，合成叶 PIC 后必须清掉，保持
      // `FieldSpec.group_usage` 的公开契约（组项上的 USAGE）。
      group_usage: if leaf_pic is None {
        e.group_usage
      } else {
        None
      },
      // 组级 SYNC 已向下 OR 进本项（见上面的 down_sync），两者取并。
      is_synced: e.is_synced || inherited_sync,
    })
  }
  (out, i)
}

// ============================================================================
// 子句解析
// ============================================================================

///|
/// 一个数据项上各子句的临时结果
priv struct EntryClauses {
  pic : PicClause?
  redefines : String?
  occurs : Int32
  occurs_min : Int32
  occurs_depending_on : String?
  value_literal : String?
  value_line : Int32
  value_col : Int32
  justified_declared : Bool
  blank_when_zero : Bool
  group_usage : Usage?
  /// 组项上写的 SIGN 子句 `(leading, separate)`（CB-B6）：无 PIC 的项上
  /// 那两个标志原本被原地丢弃，导致组级 SIGN 完全失效。
  group_sign : (Bool, Bool)?
  sign_declared : Bool
  explicit_usage : Usage?
  is_synced : Bool
  is_external : Bool
  is_global : Bool
  /// 是否写出了 OCCURS 子句（2026-11-15 审计）：默认值 occurs=1 与
  /// 「显式 OCCURS 1 TIMES」在数值上不可区分，而 01/77 层的 OCCURS
  /// 校验约束的是**子句本身**（IBM IGYDS1063-E），不是次数，所以需要
  /// 独立标志。
  saw_occurs : Bool
}

///|
/// 同一数据项上重复出现的子句（2026-12-10 评审）。
///
/// 旧实现让后者原地覆盖前者，exit 0、stderr 零字节：
/// `05 A PIC 9(3) PIC X(5).` 的 `PIC 9(3)` 凭空消失，`A` 变成 5 字节，
/// **其后每个字段的偏移整体后移**（同一形态见 OCCURS / SIGN / USAGE /
/// REDEFINES / VALUE）。COBOL 句法里每个子句至多出现一次，重复即语法错误，
/// 所以这里显式拒绝，并指出首次声明的行以便定位。
fn reject_duplicate_clause(
  name : String,
  clause : String,
  line : Int32,
  col : Int32,
  first_line : Int32,
) -> Unit raise ParseError {
  raise SyntaxError(
    line,
    col,
    "数据项 '\{name}' 有重复的 \{clause} 子句（第 \{first_line} 行已声明）：同一个数据项上每个子句只允许出现一次；静默采用后者会让前一份声明凭空消失，其后所有字段的偏移整体错位",
  )
}

///|
/// VALUE 字面量能否装进 PIC 声明（IBM《VALUE clause》Format 1）。
///
/// 只做**容量**检查，不做数值转换：字面量原样保留在 `value_literal` 上，
/// 由调用方按需解释。判据：
///   - 字符类（X / A / N）：去掉引号后的字符数不得超过 PIC 的字符数
///     （N 按 UTF-16 码元计）；
///   - 数值类（Numeric）：整数位不得超过 PIC 的整数位，小数位不得超过
///     PIC 的 scale；带小数点的字面量写进整数 PIC 直接拒绝；
///   - 编辑型：按字符位置数比较（编辑型走文本往返，不做数值解释）。
/// 比喻常量（SPACE / ZERO / HIGH-VALUE …）与 ALL 形式不做容量检查。
fn check_value_fits_pic(
  lit : String,
  pic : PicClause,
  name : String,
  line : Int32,
  col : Int32,
) -> Unit raise ParseError {
  // 比喻常量与 ALL 形式：容量由 PIC 决定，字面量本身没有长度含义。
  let upper = lit.to_upper()
  let is_figurative = upper.contains("SPACE") ||
    upper.contains("ZERO") ||
    upper.contains("HIGH-VALUE") ||
    upper.contains("LOW-VALUE") ||
    upper.contains("QUOTE") ||
    upper.contains("NULL") ||
    upper.contains("ALL ")
  if is_figurative {
    return
  }
  // 去掉引号（解析层把字符串字面量存成带引号的原文）。
  let unquoted = if lit.length() >= 2 &&
    (lit.has_prefix("'") || lit.has_prefix("\"")) {
    lit[1:lit.length() - 1]
  } else {
    lit
  }
  match pic.category {
    Alphabetic | Alphanumeric => {
      let chars = unquoted.to_array()
      if chars.length() > pic.digits {
        raise SyntaxError(
          line,
          col,
          "项 '\{name}' 的 VALUE 字面量 '\{lit}' 有 \{chars.length()} 个字符，超过 PIC '\{pic.pic_text}' 的 \{pic.digits} 个字符位置：初值装不进字段，编码路径会截断或写错字节（IBM《VALUE clause》要求初值与数据项长度相容）",
        )
      }
    }
    National => {
      // N(n) 按 UTF-16 码元计；用字符数做下界检查（代理对占 2 个码元）。
      let chars = unquoted.to_array()
      let mut units = 0
      for c in chars {
        units = units + (if c.to_int() > 0xFFFF { 2 } else { 1 })
      }
      if units > pic.digits {
        raise SyntaxError(
          line,
          col,
          "项 '\{name}' 的 VALUE 字面量 '\{lit}' 有 \{units} 个 UTF-16 码元，超过 PIC '\{pic.pic_text}' 的 \{pic.digits} 个码元位置",
        )
      }
    }
    Edited => {
      let chars = unquoted.to_array()
      if chars.length() > pic.storage_digits {
        raise SyntaxError(
          line,
          col,
          "项 '\{name}' 的 VALUE 字面量 '\{lit}' 有 \{chars.length()} 个字符，超过编辑型 PIC '\{pic.pic_text}' 的 \{pic.storage_digits} 个存储位置",
        )
      }
    }
    Numeric => {
      // 数值字面量：拆整数位/小数位（去掉前导符号）。
      let body = if unquoted.has_prefix("-") || unquoted.has_prefix("+") {
        unquoted[1:unquoted.length()]
      } else {
        unquoted
      }
      let dot = body.find(".")
      let (int_part, frac_part) = match dot {
        Some(i) => (body[:i], body[i + 1:])
        None => (body, "")
      }
      // 去掉前导零后计整数位（`000123` 是 3 位）。
      let int_digits = {
        let mut k = 0
        while k < int_part.length() && int_part[k] == '0' {
          k = k + 1
        }
        int_part.length() - k
      }
      // 去掉尾随零后计小数位（`1.50` 是 1 位有效小数，`1.00` 是 0 位）。
      let mut frac_end = frac_part.length()
      while frac_end > 0 && frac_part[frac_end - 1] == '0' {
        frac_end = frac_end - 1
      }
      let frac_digits = frac_end
      let pic_scale = if pic.scale < 0 { 0 } else { pic.scale }
      if int_digits > pic.digits {
        raise SyntaxError(
          line,
          col,
          "项 '\{name}' 的 VALUE 字面量 '\{lit}' 有 \{int_digits} 位整数，超过 PIC '\{pic.pic_text}' 的 \{pic.digits} 位整数位：初值装不进字段（IBM《VALUE clause》要求初值与数据项长度相容，不截断）",
        )
      }
      if frac_digits > pic_scale {
        raise SyntaxError(
          line,
          col,
          "项 '\{name}' 的 VALUE 字面量 '\{lit}' 有 \{frac_digits} 位小数，超过 PIC '\{pic.pic_text}' 声明的 \{pic_scale} 位小数：初值装不进字段（IBM《VALUE clause》要求初值与数据项长度相容，不四舍五入）",
        )
      }
    }
  }
}

///|
/// 无 PIC 的内部浮点项的合成 shape。COMP-1/2 的宽度固定为 4 / 8 字节，
/// IBM 规定其基本项不得写 PICTURE；这里用 digits=0 的 Numeric 哨兵承载
/// usage，供布局/编解码识别。
fn float_pic(usage : Usage) -> PicClause {
  let (u, text) = match usage {
    Comp1 => (Comp1, "COMP-1")
    _ => (Comp2, "COMP-2")
  }
  {
    category: Numeric,
    digits: 0,
    scale: 0,
    storage_digits: 0,
    signed: false,
    usage: u,
    sign_separate: false,
    sign_leading: false,
    justified_right: false,
    blank_when_zero: false,
    pic_text: text,
  }
}

///|
/// 解析级别号与名字之后的全部子句，直到句点。
fn parse_entry_clauses(
  p : ParserState,
  name : String,
) -> EntryClauses raise ParseError {
  let mut pic : PicClause? = None
  let mut redefines : String? = None
  let mut occurs = 1
  let mut occurs_min = 1
  let mut occurs_depending_on : String? = None
  let mut value_literal : String? = None
  // 显式写的 USAGE；None 表示没写（由 PIC 子句自带或默认 Display）
  let mut explicit_usage : Usage? = None
  let mut sign_separate = false
  // SIGN SEPARATE 的位置；默认 TRAILING（COBOL 默认对带符号数值是 TRAILING）
  let mut sign_leading = false
  // 是否声明了 SYNC / SYNCHRONIZED（NEW-4：布局层据此补 slack 并给诊断）
  let mut is_synced = false
  // SYNC 子句首次出现的行（重复检测用）。
  let mut sync_line = 0
  // 是否写出了 OCCURS 子句（01/77 层校验约束子句本身，见 parse_program）
  let mut saw_occurs = false
  // OCCURS 的表处理子句（INDEXED BY / ASCENDING KEY / DESCENDING KEY）：
  // 解析并校验非空、不重复、必须依附 OCCURS；索引名/键名不改变存储布局，
  // 按 IBM 的 table-processing 语义留给过程部（本项目不做索引访问）。
  let mut indexed_declared = false
  let mut indexed_line = 0
  let mut ascending_declared = false
  let mut ascending_line = 0
  let mut descending_declared = false
  let mut descending_line = 0
  // PIC 子句所在行（CB-B12 的报错定位用）。parse_entry_clauses 没有行号
  // 参数，这里就地记下唯一需要的那个位置。
  let mut pic_line = 0
  // PIC 模式串的列号（2026-12-10 评审）：旧实现只存行号，编辑型 / 位数上限
  // 这两条报错因此一律写 1 列，而同一份文件里 `parse_pic_clause` 报的是真列号
  // —— 同一类错误两个精度。
  let mut pic_col = 0
  // 各子句首次出现的行，用于「重复子句」的定位（2026-12-10 评审）。
  let mut usage_line = 0
  let mut sign_line = 0
  let mut sign_col = 0
  let mut occurs_line = 0
  let mut redefines_line = 0
  let mut value_line = 0
  // VALUE 子句的列号（PA5）：组项上的 VALUE 要报出真列号，不写 1。
  let mut value_col = 0
  // 本项**自己写了** SIGN 子句（CB-B6）：组级 SIGN 只在叶子未声明时继承。
  // 必须独立记标志 —— `sign_leading = false`（TRAILING）与「没写」同值。
  let mut sign_declared = false
  // 声明了 JUSTIFIED RIGHT（CB-B5）：编码时右对齐、左侧补 0x40。
  let mut is_justified_right = false
  let mut justified_line = 0
  let mut justified_col = 0
  // 本项**自己写了** JUSTIFIED / BLANK WHEN ZERO（第十四轮评审 P1）：
  // 这两个子句此前没有重复判据，后者原地覆盖前者 —— `JUSTIFIED RIGHT
  // JUSTIFIED LEFT` 落成左对齐、与完全不写子句逐字节相同，`BLANK WHEN
  // ZERO BLANK WHEN ZERO` 同理。判据与 PIC / USAGE / SIGN / OCCURS /
  // REDEFINES / VALUE 同口径（reject_duplicate_clause）。
  let mut justified_declared = false
  let mut blank_declared = false
  // 声明了 BLANK WHEN ZERO（CB-B7）：DISPLAY 数值为 0 时落盘为全空格。
  let mut is_blank_when_zero = false
  let mut blank_line = 0
  let mut blank_col = 0
  // EXTERNAL / GLOBAL 只影响程序间存储属性，不改变记录布局；但它们是合法
  // 的 level-01 子句，不能在任何层级都静默吞掉（IBM 只允许 level 01）。
  let mut is_external = false
  let mut is_global = false
  // 解析器当前 token 下标（名字之后）。IBM：REDEFINES 必须是数据项名后的
  // **第一个子句**；用位置比较判定，避免每个分支都维护一个 seen 标志。
  let clause_start = p.pos

  while !p.at_eof() && !p.at_dot() {
    let tok = p.peek()

    // ---- PIC / PICTURE ----
    if p.at_keyword("PIC") {
      match pic {
        Some(_) =>
          reject_duplicate_clause(name, "PIC", tok.line, tok.column, pic_line)
        None => ()
      }
      let _ = p.advance()
      let (text, text_tok) = match p.peek().kind {
        PicString(s) => (s, p.advance())
        PicX => ("X", p.advance())
        PicN => ("N", p.advance())
        other =>
          raise SyntaxError(
            tok.line,
            tok.column,
            "PIC 子句缺少模式串，得到 \{other.describe()}",
          )
      }
      pic = Some(parse_pic_clause(text, text_tok.line, text_tok.column))
      pic_line = text_tok.line
      pic_col = text_tok.column
      continue
    }

    // ---- USAGE [IS] ... ----
    if p.at_keyword("USAGE") {
      match explicit_usage {
        Some(_) =>
          reject_duplicate_clause(
            name,
            "USAGE",
            tok.line,
            tok.column,
            usage_line,
          )
        None => ()
      }
      usage_line = tok.line
      let _ = p.advance()
      let _ = p.eat_keyword("IS")
      explicit_usage = Some(parse_usage_word(p))
      continue
    }

    // ---- 裸的 COMP 族（USAGE 省略的标准写法）----
    match tok.kind {
      Keyword(w) =>
        match usage_from_word(w) {
          Some(u) => {
            match explicit_usage {
              Some(_) =>
                reject_duplicate_clause(
                  name,
                  "USAGE",
                  tok.line,
                  tok.column,
                  usage_line,
                )
              None => ()
            }
            usage_line = tok.line
            let _ = p.advance()
            explicit_usage = Some(u)
            continue
          }
          None => ()
        }
      _ => ()
    }

    // ---- SIGN [IS] {LEADING|TRAILING} [SEPARATE [CHARACTER]] ----
    //
    // **语法按 IBM 收窄**（2026-12-13 第十五轮评审，R3）。IBM「SIGN
    // clause」的语法是
    //
    //     SIGN [IS] {LEADING | TRAILING} [SEPARATE [CHARACTER]]
    //
    // `LEADING` / `TRAILING` 是**必需词**：`SEPARATE` 只说明符号独占一个
    // 字节，不说明它在哪一头。旧实现接受裸 `SIGN SEPARATE` 并悄悄按
    // TRAILING 处理（+1 字节、`sign_leading = false`），同时把
    // `SIGN IS SEPARATE LEADING` 当成「意料之外的关键字」拒掉 —— 同一子句
    // 族一处放松一处收紧，两边都没有依据（accepted-invalid，REVIEW 里记着
    // 的那条）。现在三种不合法形态一律在解析期点名：
    //
    //   - `SIGN SEPARATE` / `SIGN IS SEPARATE`（没写位置词）→ 缺 LEADING/
    //     TRAILING，文案给两种正确写法；
    //   - `SIGN SEPARATE LEADING` / `SIGN IS SEPARATE TRAILING`（词序）→
    //     词序错误，文案给 `SIGN IS LEADING SEPARATE` 这条规范形态；
    //   - 裸 `SEPARATE`（连 SIGN 关键字都不写，见下面那个分支）。
    //
    // 收窄的只有「没写 LEADING/TRAILING」这一类；四种规范写法
    // （`LEADING` / `TRAILING` / `LEADING SEPARATE` /
    // `TRAILING SEPARATE [CHARACTER]`）与组级继承一个字都不动。
    if p.at_keyword("SIGN") {
      if sign_declared {
        reject_duplicate_clause(name, "SIGN", tok.line, tok.column, sign_line)
      }
      sign_line = tok.line
      sign_col = tok.column
      let _ = p.advance()
      let _ = p.eat_keyword("IS")
      // 叶子自己写了 SIGN：这决定组级 SIGN 能否被继承（CB-B6）。
      // 必须单独记一个标志 —— `sign_leading = false` 与「没写」在值上
      // 无法区分，靠它判「叶子优先」会让 `SIGN IS TRAILING` 的叶子
      // 仍被组里的 LEADING 覆盖（实测 F1F2C3 解不出）。
      sign_declared = true
      let mut saw_where = false
      let mut saw_separate = false
      // `SEPARATE CHARACTER` 是 IBM 的规范写法。CHARACTER 只是 SEPARATE
      // 的语法后缀，不影响布局（+1 字节仍由 sign_separate 表达）。
      let mut saw_character = false
      // `SEPARATE` 先出现、位置词后出现 = **词序错误**（不是「缺位置词」）：
      // 两种错的修法不同，文案必须分开，所以单独记一个标志。
      let mut where_after_separate = false
      let mut keep_going = true
      while keep_going {
        if !saw_where && p.eat_keyword("LEADING") {
          sign_leading = true
          saw_where = true
          if saw_separate {
            where_after_separate = true
          }
        } else if !saw_where && p.eat_keyword("TRAILING") {
          sign_leading = false
          saw_where = true
          if saw_separate {
            where_after_separate = true
          }
        } else if !saw_separate && p.eat_keyword("SEPARATE") {
          sign_separate = true
          saw_separate = true
        } else if saw_separate && !saw_character && p.eat_word("CHARACTER") {
          saw_character = true
        } else {
          keep_going = false
        }
      }
      if where_after_separate {
        raise SyntaxError(
          tok.line,
          tok.column,
          "'SEPARATE' 写在 LEADING/TRAILING 之前：SIGN 子句的词序是 SIGN [IS] {LEADING|TRAILING} [SEPARATE [CHARACTER]]，SEPARATE 只能跟在位置词后面。正确写法是 SIGN IS LEADING SEPARATE（符号字节在数字之前）或 SIGN IS TRAILING SEPARATE（符号字节在数字之后）",
        )
      }
      if saw_separate && !saw_where {
        raise SyntaxError(
          tok.line,
          tok.column,
          "SIGN 子句缺少 LEADING 或 TRAILING：IBM 的语法是 SIGN [IS] {LEADING|TRAILING} [SEPARATE [CHARACTER]]，LEADING/TRAILING 是必需词（SEPARATE 只说明符号独占一个字节、不说明它在哪一头）。请写成 SIGN IS LEADING SEPARATE（符号字节在数字之前）或 SIGN IS TRAILING SEPARATE（符号字节在数字之后）",
        )
      }
      if !saw_where {
        raise SyntaxError(
          tok.line,
          tok.column,
          "SIGN 子句缺少 LEADING 或 TRAILING：IBM 的语法是 SIGN [IS] {LEADING|TRAILING} [SEPARATE [CHARACTER]]，位置词必需。请写成 SIGN IS LEADING、SIGN IS TRAILING、SIGN IS LEADING SEPARATE 或 SIGN IS TRAILING SEPARATE",
        )
      }
      continue
    }
    // **裸 `SEPARATE`（连 SIGN 关键字都不写）不再接受**（R3）：IBM 的 SIGN
    // 子句必须写 SIGN 关键字，而位置词是必需词 —— 只写 SEPARATE 既没有
    // 关键字、也没有位置，旧实现给它一个隐式 TRAILING 符号字节，属于
    // 「凭空发明存储」。与上面同一句文案（同一个违例、同一句修法）。
    if p.at_keyword("SEPARATE") {
      // 已经写过一份完整的 SIGN（LEADING/TRAILING [+ SEPARATE]）时，第二个
      // SEPARATE 是**重复子句**而不是「缺位置词」：`SIGN LEADING SEPARATE
      // CHARACTER SEPARATE` 第 13 列就写着 LEADING，报「请补 LEADING」并给出
      // 用户已经写过的写法，是把一句正确的诊断换成错的（第十五轮复核 F6；
      // 同族 JUSTIFIED / BLANK WHEN ZERO 走的就是 reject_duplicate_clause）。
      let sep = p.peek()
      if sign_declared {
        reject_duplicate_clause(name, "SIGN", sep.line, sep.column, tok.line)
      }
      raise SyntaxError(
        tok.line,
        tok.column,
        "SIGN 子句缺少 LEADING 或 TRAILING：IBM 的语法是 SIGN [IS] {LEADING|TRAILING} [SEPARATE [CHARACTER]]，LEADING/TRAILING 是必需词（SEPARATE 只说明符号独占一个字节、不说明它在哪一头）。请写成 SIGN IS LEADING SEPARATE（符号字节在数字之前）或 SIGN IS TRAILING SEPARATE（符号字节在数字之后）",
      )
    }

    // ---- REDEFINES ----
    if p.at_keyword("REDEFINES") {
      if p.pos != clause_start {
        raise SyntaxError(
          tok.line,
          tok.column,
          "数据项 '\{name}' 的 REDEFINES 必须是名字后的第一个子句（IBM《REDEFINES clause》）：请把它写在 PIC / USAGE / VALUE / OCCURS 等任何其他子句之前，例如 `05 B REDEFINES A PIC X(2).`",
        )
      }
      match redefines {
        Some(_) =>
          reject_duplicate_clause(
            name,
            "REDEFINES",
            tok.line,
            tok.column,
            redefines_line,
          )
        None => ()
      }
      redefines_line = tok.line
      let _ = p.advance()
      redefines = Some(expect_ident(p, "REDEFINES 缺少目标字段名"))
      continue
    }

    // ---- OCCURS n [TO m] TIMES [DEPENDING ON x] ----
    if p.at_keyword("OCCURS") {
      if saw_occurs {
        reject_duplicate_clause(
          name,
          "OCCURS",
          tok.line,
          tok.column,
          occurs_line,
        )
      }
      occurs_line = tok.line
      let occ_tok = p.advance()
      saw_occurs = true
      let first = expect_number(p, "OCCURS")
      occurs = first
      // **省略最小值的默认值是 1，不是 first**（ODO-1，2026-12-06 审计）。
      // IBM「OCCURS clause」variable-length tables：
      //   "If integer-1 is omitted, a value of 1 is assumed and the keyword TO
      //    must also be omitted."
      // 旧实现把 `OCCURS 5 TIMES DEPENDING ON x` 记成 `5 TO 5`，于是运行期
      // count=2 被 layout 的区间检查拒绝（`outside the declared range 5 TO 5`）：
      // 一份合法的 IBM copybook 既解不出正确偏移、也解不出记录长度。
      occurs_min = 1
      let mut saw_to = false
      if p.at_keyword("TO") {
        let _ = p.advance()
        let upper = expect_number(p, "OCCURS ... TO")
        occurs_min = first
        occurs = upper
        saw_to = true
        // **`OCCURS n TO m TIMES` 不写 `DEPENDING ON` 时按「定长上界」
        // 接受**（2026-12-13 第十五轮评审，R4 —— 维持接受，把口径写在这里
        // 免得下一轮又当缺陷重开）。
        //
        // 两种读法都真实存在：
        //   - IBM「OCCURS clause」的**变长表格**语法里 `TO integer-2` 与
        //     `DEPENDING ON` 成对出现（`OCCURS integer-1 TO integer-2 TIMES
        //     DEPENDING ON x`）：只写 `TO` 在 IBM 的语法图上没有位置；
        //   - GnuCOBOL / Micro Focus 的**定长上界**读法：没有 ODO 对象，
        //     表按 `integer-2` 个元素分配存储。
        //
        // 取舍：主机侧流通的 copybook 里两种写法都有，而这类输入携带的信息
        // 就是「最多 m 个元素」—— 按上界展开既不丢字节、也不会读错偏移
        // （真正的变长表只要写了 `DEPENDING ON` 就走运行期重算，
        // `compile_layout_with_counts`），而且结果**可见**：`layout` 报告的
        // LENGTH / OFFSET / OCCURS 就是这个上界布局，不存在「静默按错的
        // 元素数读」。拒绝它只会把一份能正确读的数据挡在门外，所以维持
        // 接受。判据锁在 `src/review15_r4_occurs_to_upper_bound_test.mbt`
        // （上界展开 + 无运行期重算 + 短记录照旧被拒）。
      }
      let _ = p.eat_keyword("TIMES")
      if p.at_keyword("DEPENDING") {
        let _ = p.advance()
        let _ = p.eat_keyword("ON")
        // **缺目标名不能静默放过**（第十二轮评审 P2）：旧实现的
        // `match p.ident_here() { Some(s) => ... None => () }` 会把整条
        // ODO 声明丢掉，退化成定长 OCCURS —— exit 0、stderr 空、按上界
        // 展开，用户写的变长表被静默当成定长表。与 REDEFINES 缺目标名
        // 同一口径，用 expect_ident 在解析期报带行列的 SyntaxError。
        occurs_depending_on = Some(
          expect_ident(p, "OCCURS ... DEPENDING ON 缺少目标字段名"),
        )
      }
      // **`OCCURS 0 TO n` 合法**（2026-12-10 修正）：IBM「OCCURS clause」允许
      // 下界 integer-1 为 0（此时必须同时给出上界 integer-2，即可变长表）。
      // 旧实现一刀切 `occurs_min < 1` 拒绝，把合法的 `OCCURS 0 TO 5 TIMES
      // DEPENDING ON x` 在解析期挡下。上界仍必须 >= 1；单独 `OCCURS 0 TIMES`
      //（无 TO）仍报错，因为上界是 0。
      if occurs < 1 || occurs_min < 0 {
        raise SyntaxError(
          occ_tok.line,
          occ_tok.column,
          "OCCURS 次数非法，得到 \{occurs_min} TO \{occurs}（上界必须 >= 1；下界可为 0 但必须同时给出上界）",
        )
      }
      if saw_to && occurs_min > occurs {
        raise SyntaxError(
          occ_tok.line,
          occ_tok.column,
          "OCCURS 下界 \{occurs_min} 大于上界 \{occurs}",
        )
      }
      continue
    }

    // ---- OCCURS table-processing clauses: INDEXED BY / ASCENDING|DESCENDING KEY ----
    if p.at_keyword("INDEXED") {
      if indexed_declared {
        reject_duplicate_clause(
          name,
          "INDEXED BY",
          tok.line,
          tok.column,
          indexed_line,
        )
      }
      if !saw_occurs {
        raise SyntaxError(
          tok.line,
          tok.column,
          "项 '\{name}' 的 INDEXED BY 只能用于带 OCCURS 的表项：索引名本身不改变存储布局，但没有 OCCURS 就没有表可以索引",
        )
      }
      let idx_tok = p.advance()
      if !p.eat_keyword("BY") {
        raise SyntaxError(
          idx_tok.line,
          idx_tok.column,
          "INDEXED 子句缺少 BY：IBM 语法是 INDEXED BY index-name-1 [index-name-2 ...]",
        )
      }
      let mut count = 0
      let mut more = true
      while more {
        match p.ident_here() {
          Some(_) => {
            let _ = p.advance()
            count = count + 1
          }
          None => more = false
        }
      }
      if count == 0 {
        raise SyntaxError(
          idx_tok.line,
          idx_tok.column,
          "INDEXED BY 缺少 index-name：IBM 语法要求至少一个索引名（如 INDEXED BY IDX-1）",
        )
      }
      indexed_declared = true
      indexed_line = idx_tok.line
      continue
    }
    if p.at_keyword("ASCENDING") || p.at_keyword("DESCENDING") {
      let is_asc = p.at_keyword("ASCENDING")
      if is_asc && ascending_declared {
        reject_duplicate_clause(
          name,
          "ASCENDING KEY",
          tok.line,
          tok.column,
          ascending_line,
        )
      }
      if !is_asc && descending_declared {
        reject_duplicate_clause(
          name,
          "DESCENDING KEY",
          tok.line,
          tok.column,
          descending_line,
        )
      }
      if !saw_occurs {
        let kw = if is_asc { "ASCENDING KEY" } else { "DESCENDING KEY" }
        raise SyntaxError(
          tok.line,
          tok.column,
          "项 '\{name}' 的 \{kw} 只能用于带 OCCURS 的表项：键名属于表处理元数据，不改变存储布局，但没有 OCCURS 就没有表可排序",
        )
      }
      let key_tok = p.advance()
      if !p.eat_keyword("KEY") {
        raise SyntaxError(
          key_tok.line,
          key_tok.column,
          "\{key_tok.kind.describe()} 子句缺少 KEY：IBM 语法是 ASCENDING|DESCENDING KEY [IS] data-name-1 [data-name-2 ...]",
        )
      }
      let _ = p.eat_keyword("IS")
      let mut count = 0
      let mut more = true
      while more {
        match p.ident_here() {
          Some(_) => {
            let _ = p.advance()
            count = count + 1
          }
          None => more = false
        }
      }
      if count == 0 {
        let kw = if is_asc { "ASCENDING" } else { "DESCENDING" }
        raise SyntaxError(
          key_tok.line,
          key_tok.column,
          "\{kw} KEY 子句缺少键数据名：IBM 语法要求至少一个 data-name（如 \{kw} KEY IS T.KEY）",
        )
      }
      if is_asc {
        ascending_declared = true
        ascending_line = key_tok.line
      } else {
        descending_declared = true
        descending_line = key_tok.line
      }
      continue
    }

    // ---- VALUE [IS] literal ----
    if p.at_keyword("VALUE") || p.at_keyword("VALUES") {
      match value_literal {
        Some(_) =>
          reject_duplicate_clause(
            name,
            "VALUE",
            tok.line,
            tok.column,
            value_line,
          )
        None => ()
      }
      value_line = tok.line
      value_col = tok.column
      let _ = p.advance()
      let _ = p.eat_keyword("IS")
      value_literal = Some(parse_value_literal(p))
      continue
    }

    // ---- JUSTIFIED / JUST [RIGHT|LEFT] ----
    if p.at_keyword("JUSTIFIED") || p.at_keyword("JUST") {
      // **重复的 JUSTIFIED 必须拒绝**（第十四轮评审 P1）：旧实现无条件
      // 覆盖 `is_justified_right`，于是 `JUSTIFIED RIGHT JUSTIFIED LEFT`
      // 被接受、落成左对齐，与完全不写子句逐字节相同 —— 第一份声明
      // 凭空消失，而 verify 按这份自洽的布局仍报 byte-identical。
      // 与 PIC / USAGE / SIGN / OCCURS / REDEFINES / VALUE 同一个判据。
      if justified_declared {
        reject_duplicate_clause(
          name,
          "JUSTIFIED",
          tok.line,
          tok.column,
          justified_line,
        )
      }
      justified_declared = true
      let _ = p.advance()
      // IBM《JUSTIFIED clause》的语法是 `JUSTIFIED [RIGHT]`（缩写字 JUST），
      // 没有 LEFT；left 对齐就是省略该子句的默认行为。旧实现接受
      // `JUSTIFIED LEFT` 并把它当作“显式默认”，属于 accepted-invalid ——
      // 目标标准是 IBM Enterprise COBOL，不能把方言扩展当标准语法。
      match p.ident_here() {
        Some(w) =>
          if w == "RIGHT" {
            let _ = p.advance()
          } else if w == "LEFT" {
            let left_tok = p.peek()
            raise SyntaxError(
              left_tok.line,
              left_tok.column,
              "JUSTIFIED LEFT 不是 IBM 语法：IBM《JUSTIFIED clause》的格式是 `JUSTIFIED [RIGHT]` / `JUST [RIGHT]`，LEFT 是默认对齐行为，省略 JUSTIFIED 即可。请删掉 LEFT（要右对齐则写 `JUSTIFIED RIGHT`）",
            )
          }
        None => ()
      }
      // 记录标志（CB-B5）：旧实现整段吃掉、编码恒左对齐，IBM 的右对齐
      // 语义因此完全失效（详见 PicClause.justified_right）。
      is_justified_right = true
      justified_line = tok.line
      justified_col = tok.column
      continue
    }
    if p.at_keyword("SYNC") || p.at_keyword("SYNCHRONIZED") {
      if is_synced {
        reject_duplicate_clause(name, "SYNC", tok.line, tok.column, sync_line)
      }
      sync_line = tok.line
      let _ = p.advance()
      // 记录标志：布局层按 IBM 的半字/全字/双字边界为基本项补 slack
      // （组级声明向下继承，见 FieldLayout.is_synced 与 SyncSummary）。
      // 静默丢弃是本轮审计的 P1：真实 IBM copybook 的 COMP 字段会全部错位，
      // 而布局自洽、verify 也抓不到。这里至少让 layout 输出能警告使用者。
      is_synced = true
      // 可选的 LEFT / RIGHT（IBM：syntax-checked，无执行效果）。写错成别的词
      // （`SYNC MIDDLE`）时，那个标识符会落到「意料之外的标识符」—— 这里
      // 只接受这两个词，其余留待统一诊断。
      match p.ident_here() {
        Some(w) => if w == "RIGHT" || w == "LEFT" { let _ = p.advance() }
        None => ()
      }
      continue
    }
    if p.at_keyword("EXTERNAL") || p.at_keyword("GLOBAL") {
      let is_ext = p.at_keyword("EXTERNAL")
      let kw_tok = p.advance()
      if is_ext {
        if is_external {
          raise SyntaxError(
            kw_tok.line,
            kw_tok.column,
            "数据项 '\{name}' 有重复的 EXTERNAL 子句：每个数据描述项至多写一次",
          )
        }
        is_external = true
      } else {
        if is_global {
          raise SyntaxError(
            kw_tok.line,
            kw_tok.column,
            "数据项 '\{name}' 有重复的 GLOBAL 子句：每个数据描述项至多写一次",
          )
        }
        is_global = true
      }
      continue
    }
    if p.at_keyword("BLANK") {
      // **残缺的 BLANK 子句必须拒绝**（第十四轮评审 P4）：旧实现把
      // `eat_keyword("WHEN")` 与 `eat_keyword("ZEROS"/"ZEROES"/"ZERO")` 的
      // 返回值全丢掉，于是 `05 B PIC 9(3) BLANK.` 与完整的
      // `BLANK WHEN ZERO` 同效 —— 零值落盘从 `F0 F0 F0` 静默变成
      // `40 40 40`（**改变落盘字节**），而 copybook 里根本没有这个声明。
      // IBM：BLANK WHEN ZERO 是完整子句，WHEN 与 ZERO 都不可省。
      if blank_declared {
        reject_duplicate_clause(
          name,
          "BLANK WHEN ZERO",
          tok.line,
          tok.column,
          blank_line,
        )
      }
      blank_declared = true
      blank_line = tok.line
      blank_col = tok.column
      let _ = p.advance()
      if !p.eat_keyword("WHEN") {
        raise SyntaxError(
          tok.line,
          tok.column,
          "BLANK 子句不完整：只写了 BLANK，缺少 WHEN ZERO（IBM 的完整写法是 `BLANK WHEN ZERO`，ZERO / ZEROS / ZEROES 三种拼写等价）。残缺的子句不能被当成完整的 BLANK WHEN ZERO —— 那样零值落盘会静默从 F0 F0 F0 变成全空格 40 40 40，与 copybook 的声明相反",
        )
      }
      // ZERO / ZEROS / ZEROES 三种拼写都是同一子句；一个都不在就是残缺。
      let ztok = p.peek()
      if !(p.eat_keyword("ZEROS") ||
        p.eat_keyword("ZEROES") ||
        p.eat_keyword("ZERO")) {
        raise SyntaxError(
          ztok.line,
          ztok.column,
          "BLANK 子句不完整：`BLANK WHEN` 之后缺少 ZERO / ZEROS / ZEROES（IBM：BLANK WHEN ZERO 是完整子句，WHEN 与 ZERO 都不可省）",
        )
      }
      // 记录标志（CB-B7）：旧实现整段吃掉，于是「零落盘为全空格」的语义
      // 完全失效 —— 合法 IBM 记录被拒（详见 PicClause.blank_when_zero）。
      is_blank_when_zero = true
      continue
    }

    raise SyntaxError(
      tok.line,
      tok.column,
      "数据项 '\{name}' 的子句里出现意料之外的 \{tok.kind.describe()}",
    )
  }

  // 收尾：吃掉句点
  if p.at_dot() {
    let _ = p.advance()
  }

  // 合并 USAGE 与 SIGN SEPARATE 进 PIC 子句。
  // 优先级：显式 USAGE 子句 > PIC 里自带的（几乎总是 Display）> 默认。
  //
  // **无 PIC 的浮动项**（裸 `COMP-1`/`COMP-2`、`USAGE COMP-1/COMP-2`）：
  // COBOL 标准里浮动项本就不需要 PIC 子句，USAGE 本身就决定了物理格式
  // （4/8 字节 IEEE 754）。旧实现对 `pic == None` 一律返回 None，让
  // `compile_field` 把这类基本项当成**零长度空组**递归 —— 字段被静默
  // 丢弃、记录长度算错、退出码仍为 0，直接违背「拒绝静默修正」契约，
  // 且 `pic_byte_length` 里的 `Comp1 => 4` / `Comp2 => 8` 分支因此成为
  // 永远走不到的死代码。这里在解析期就为这种情形合成一个 Numeric 浮动
  // PIC，让它走叶子分支、正常占字节。真正的空组项（无 PIC 且无
  // COMP-1/2 usage）保持原样当组项处理。
  let final_pic = match pic {
    Some(pc) => {
      // 编辑型（numeric-edited）不允许 SIGN SEPARATE（CB-B12，2026-11-10
      // 审计）。IBM 的编辑型 PIC 自带符号位置：`+` `-` 浮动插入字符、
      // `CR` / `DB` 后缀、`S` 前缀都在**模式串内部**表达符号，独立符号
      // 字节没有归属。旧实现照收声明、照旧不写那个字节：copybook 说 7
      // 字节、实际写 6 字节，与真实 IBM 布局不一致，而 verify 两侧用同一份
      // 错布局仍报 byte-identical —— 静默修正的典型形态。
      //
      // 只拒绝 SEPARATE：`SIGN IS LEADING` / `TRAILING`（非独立）对编辑型
      // 不产生额外字节，本实现按模式串语义处理，不算静默丢弃。
      //
      // **`JUSTIFIED RIGHT` 在编辑型上同样必须拒绝**（CB-19-2，2026-11-27
      // 审计）：IBM 的 `JUSTIFIED` 只改变字符类基本项的填充方向；编辑型的每个
      // 字符位置由 PICTURE 模式串（`ZZ9V99` / `$$$$9.99` / `CR` / `DB`）固定，
      // 右对齐会破坏小数点与符号位置。旧实现照收声明、编码恒左对齐 ——
      // copybook 声明了一个编码器完全不理会、也不告诉调用者的属性，而
      // `verify` 因两侧用同一份被忽略的布局仍报 byte-identical（与 CB-B12
      // 同形）。组项上的 JUSTIFIED 早已被拒绝，这里把判据补齐到叶项。
      match pc.category {
        Edited => {
          // **判据从 `sign_separate` 扩成「写了 SIGN 子句」即拒**（PA7，
          // 第十五轮评审）。旧实现只拒 `SIGN ... SEPARATE`，`SIGN IS
          // LEADING` / `SIGN IS TRAILING` 照收后原地丢弃：`05 A PIC 9(3)-
          // SIGN IS TRAILING.` 的 exit 0、宽度 4、**落盘与不写 SIGN 逐字节
          // 相同** —— copybook 声明了一个编码器完全不理会、也不告诉调用者
          // 的属性，而 `verify` 因两侧用同一份被忽略的布局仍报 byte-identical。
          // SCOPE.md 与 docs/implementation.md 两处文档都写「编辑型上写 SIGN
          // 解析期拒绝」，实现只做到了一半。
          //
          // 编辑型的符号位置**完全由模式串自身表达**（`+` / `-` 浮动插入、
          // `CR` / `DB` 后缀），独立的 SIGN [IS] {LEADING|TRAILING|SEPARATE}
          // 在模式串里没有任何落点 —— 既不能加字节，也不能改对齐。
          if sign_declared {
            raise SyntaxError(
              pic_line,
              pic_col,
              "编辑型 PIC '\{pc.pic_text}' 不允许 SIGN 子句：edited item 的符号位置由模式串自身表达（+ / - 浮动插入符号、CR / DB 后缀），独立的 SIGN [IS] {LEADING | TRAILING | SEPARATE} 在模式串里没有落点 —— 加了不会多一个字节、也不会改变符号处理，声明会被静默忽略。请把符号写进 PIC（如 `PIC 9(3)-` 或 `PIC 9(3)CR`），或去掉 SIGN 子句（IBM 规则）",
            )
          }
          if justified_declared {
            raise SyntaxError(
              justified_line,
              justified_col,
              "编辑型 PIC '\{pc.pic_text}' 不允许 JUSTIFIED 子句（无论 RIGHT 还是 LEFT）：edited item 的每个字符位置由模式串（Z 9 美元符 + - CR DB 与插入字符）固定，右对齐会破坏小数点与符号位置；JUSTIFIED 只对基本字符项（alphabetic / alphanumeric / national）有意义（IBM 规则）",
            )
          }
        }
        // 数值项（zoned / COMP / COMP-3 / COMP-1 / COMP-2）没有「填充方向」：
        // 存储是数字位与符号半字节。照收后编码按左对齐意味着子句被静默丢弃。
        Numeric =>
          if justified_declared {
            raise SyntaxError(
              justified_line,
              justified_col,
              "数值项 PIC '\{pc.pic_text}' 不允许 JUSTIFIED 子句（无论 RIGHT 还是 LEFT）：数值的存储是数字位与符号半字节，没有字符类的填充方向；JUSTIFIED 只对基本字符项（alphabetic / alphanumeric / national）有意义（IBM 规则）",
            )
          }
        // **字符项上不能写 SIGN**（2026-11-13 审计）：COBOL 的 SIGN 子句只能
        // 用于数值项 —— 符号要么覆盖末位区号、要么独占一个字节，字符项两者
        // 都没有。旧实现照收，且 `pic_byte_length` 的 X/A 分支给
        // `SIGN ... SEPARATE` 白加一个字节：`05 A PIC X(5) SIGN IS SEPARATE.`
        // 报成 6 字节、其后每个字段整体推后一位（exit 0、零提示）。同一份
        // 声明在 `N(3)` / `COMP` 上又不加，说明那个分支本身没有依据。
        // 加字节是凭空发明存储、不加是声明被吞 —— 按「绝不静默修正」在
        // 解析期点名拒绝（同 CB-B12 与组级 JUSTIFIED / BLANK WHEN ZERO）。
        Alphabetic | Alphanumeric | National => {
          if sign_declared {
            raise SyntaxError(
              pic_line,
              pic_col,
              "字符项 PIC '\{pc.pic_text}' 不允许 SIGN 子句：SIGN 只能用于数值项（zoned 的符号覆盖末位区号，SIGN ... SEPARATE 独占一个符号字节）；字符项没有任何符号位置（IBM 规则）",
            )
          }
          // **字符项上不能写 BLANK WHEN ZERO**（第十二轮评审 P4）：
          // 该子句只对 DISPLAY 数值（zoned）有「零 → 全空格」的语义，
          // 字符项的零字节形态就是文本本身，标志在编码/解码路径恒
          // no-op。旧实现照收，用户以为声明生效，实际一个字节都不看它。
          // 与同一分支的 SIGN、组项的 JUSTIFIED / BLANK WHEN ZERO 同口径：
          // 解析期点名拒绝。编辑型与 COMP 族上的 no-op 是 SCOPE.md §3.2
          // 已声明的限制，保持不动。
          if is_blank_when_zero {
            raise SyntaxError(
              blank_line,
              blank_col,
              "字符项 '\{name}' 的 PIC '\{pc.pic_text}' 不允许 BLANK WHEN ZERO：该子句只能用于基本数值项（numeric / numeric-edited），字符项的存储就是文本本身，没有「零 → 全空格」的数值语义（IBM 规则）",
            )
          }
        }
      }
      let u = match explicit_usage {
        Some(u) => u
        None => pc.usage
      }
      // IBM《USAGE clause》/《Computational items》：COMP-1 / COMP-2 是
      // 固定 4 / 8 字节的内部浮点项，**不得带 PICTURE 子句**。旧实现照收
      // `PIC S9(4) COMP-1`，报告印成 `S9(4) COMP-1`、宽度却由浮点决定，
      // 位数与 scale 全是摆设 —— 与「声明的属性必须生效，否则拒绝」冲突。
      // 必须在 PIC 分支内拒绝：无 PIC 的 COMP-1/2 仍合法（浮动项或组级继承）。
      if usage_same(u, Comp1) || usage_same(u, Comp2) {
        raise SyntaxError(
          pic_line,
          pic_col,
          "PIC 子句 '\{pc.pic_text}' 不能与 USAGE \{u.name()} 一起使用：COMP-1 / COMP-2 是固定 4 / 8 字节的内部浮点项，IBM 明确规定不得写 PICTURE 字符串（位数与小数位没有存储落点）。删掉 PIC 子句，例如 `05 A \{u.name()}.`",
        )
      }
      // IBM《SIGN clause》：SIGN 只能用于（1）PIC 含 S 的 DISPLAY/NATIONAL
      // 数值基本项，或（2）至少含一个这种基本项的组项。内部表示自带符号的
      // COMP / COMP-3 / COMP-5 / COMP-1 / COMP-2 上写 SIGN 是语法错误，不是
      // 「照 IBM 忽略」。旧实现照收并忽略，用户以为 SIGN IS SEPARATE 生效，
      // 实际字节一个都没变。
      if sign_declared && !usage_same(u, Display) {
        raise SyntaxError(
          sign_line,
          sign_col,
          "USAGE \{u.name()} 上不允许 SIGN 子句：IBM 规定 SIGN 只能用于 PIC 含 S 的 DISPLAY/NATIONAL 数值基本项（或包含至少一个这种基本项的组项）；\{u.name()} 的符号在内部表示里，写 SIGN 不会生效。请删掉 SIGN 子句",
        )
      }
      // **无符号 DISPLAY 数值项不许写 SIGN**（2026-12-10 修正）。IBM：SIGN
      // 子句只能用于 PICTURE 含 `S` 的项。旧实现对 `PIC 9(3) SIGN IS SEPARATE`
      // 凭空加 1 个符号字节（4 字节，其后所有字段整体错位），对 `SIGN IS
      // LEADING/TRAILING` 又静默吞掉声明 —— 两种都是「凭空发明存储」。
      // 只收紧 DISPLAY（zoned）这一条会改字节的形态；COMP 族的 SIGN 在表示
      // 内部，本实现已声明「照 IBM 忽略、+0 字节」并有 C2 回归锁着，保持不动。
      if sign_declared &&
        !pc.signed &&
        is_numeric_category(pc.category) &&
        usage_same(u, Display) {
        raise SyntaxError(
          pic_line,
          pic_col,
          "无符号数值项 PIC '\{pc.pic_text}' 不允许 SIGN 子句：SIGN 只能用于 PICTURE 含 S 的有符号项；无符号项写 SIGN 要么凭空加一个符号字节（SIGN ... SEPARATE），要么静默丢弃声明（LEADING/TRAILING）。请改成 S\{pc.pic_text} 或去掉 SIGN（IBM 规则）",
        )
      }
      // **`SIGN ... SEPARATE` 只对 zoned（DISPLAY 数值）改变符号性**
      // （C2，2026-11-17 审计）。API.md §3 的表、README「特性」表、
      // docs/implementation.md 的 PICTURE 符号表三处都写「COMP 族把符号编在
      // 表示内部，子句照 IBM 忽略、+0 字节」——「忽略」的字面含义就是解析结果
      // 不变。旧写法 `pc.signed || sign_separate` 只保证"不加字节"，却把无符号
      // 字段翻成有符号，于是同一段字节的数值解释被静默改掉：
      //
      //   PIC 9(2) COMP SIGN IS SEPARATE   喂 FF FF
      //     声明是无符号 2 位（容量 99）→ 本应 InvalidNumeric
      //     旧实现解出 -1（补码最高位被当成符号位）
      //   PIC 9(3) COMP-3 SIGN IS SEPARATE  喂 12 3D
      //     无符号 packed 的负号 → 本应 "unsigned packed decimal has negative sign"
      //     旧实现解出 -123
      //
      // 这与 2026-11-13「字符项写 SIGN 在解析期拒绝」同族：加字节是凭空发明
      // 存储，翻符号是凭空发明符号位。zoned 上该子句**确实**让字段带符号
      // （符号独占一个字节，`F0 F0 F0 60` 是 -0），所以 Display 分支保持原样；
      // 显式写了 `S` 的字段由于 `pc.signed` 仍是有符号，不受影响。
      // COMP-1/COMP-2 没有符号位也没有十进制容量，`signed` 对它们本无意义，
      // 这条收紧后它们连标志位都不再被点亮（解码结果不变，见回归第 4 条）。
      let sign_separate_applies = sign_separate && usage_same(u, Display)
      Some({
        category: pc.category,
        digits: pc.digits,
        scale: pc.scale,
        storage_digits: pc.storage_digits,
        signed: pc.signed || sign_separate_applies,
        usage: u,
        sign_separate,
        sign_leading,
        // 右对齐标志（CB-B5）：只对字符类生效，其余类别按原样透传、
        // 由编码路径忽略（数值 / 编辑型的 JUSTIFIED 在 COBOL 里无效果）。
        justified_right: is_justified_right,
        blank_when_zero: is_blank_when_zero,
        pic_text: pc.pic_text,
      })
    }
    None =>
      match explicit_usage {
        Some(Comp1) | Some(Comp2) => {
          // IBM：SIGN 不得出现在内部浮点项上（COMP-1/2 没有分离式符号位置）。
          if sign_declared {
            raise SyntaxError(
              sign_line, sign_col, "COMP-1 / COMP-2 不允许 SIGN 子句：IBM 规定 SIGN 只能用于 PIC 含 S 的 DISPLAY/NATIONAL 数值基本项（或包含至少一个这种基本项的组项）；内部浮点的符号位在 IEEE/HFP 位模式里，写 SIGN 不会生效。请删掉 SIGN 子句",
            )
          }
          // **COMP-1 / COMP-2 上写 JUSTIFIED 也必须拒绝**（CB-20-2，
          // 2026-11-28 审计）：这两个 USAGE 走的是「没有 PIC 的浮动项」这条
          // 分支，CB-19-2 把 JUSTIFIED 的判据补到了 `pc.category` 两条支路上，
          // 而这里根本不经过 `pc` —— 于是 `05 A COMP-1 JUSTIFIED RIGHT.` 被
          // 照收、`justified_right: false` 硬写死，声明与实现又一次分离：
          // 用户以为右对齐生效，编码器一个字节都不看它（实测与非 JUSTIFIED
          // 版本的输出逐字节相同）。COMP-1/COMP-2 存的是浮点位模式，更没有
          // 「填充方向」可言（理由同 Numeric 支路）。
          if justified_declared {
            raise SyntaxError(
              justified_line, justified_col, "COMP-1 / COMP-2 不允许 JUSTIFIED 子句（无论 RIGHT 还是 LEFT）：浮点字段存储的是位模式，没有字符类的填充方向；JUSTIFIED 只对基本字符项（alphabetic / alphanumeric / national）有意义（IBM 规则）",
            )
          }
          Some(
            float_pic(
              match explicit_usage {
                Some(Comp1) => Comp1
                _ => Comp2
              },
            ),
          )
        }
        // `COMP` / `COMP-3` 没有 PIC 时**不能在这里判**：组级 USAGE 是合法的
        // 继承源（`05 G USAGE COMP-3.` 下面挂 `10 X PIC 9(3).`，子项继承
        // 那个 USAGE），只有真的没有子项的**叶子**才无宽度可言。判据因此放
        // 在建树之后，见 `reject_picless_comp_leaf`（CB-46）。
        Some(_) => None
        None => None
      }
  }

  // 组项上的 USAGE 单独记下来供子项继承（组项自己没有 PIC）。
  // 无 PIC 的浮动项已合成 PIC 走叶子分支，不再作为组项继承源。
  //
  // **JUSTIFIED / BLANK WHEN ZERO 是基本项专属子句**（2026-11-11 审计）：
  //   - IBM：JUSTIFIED 只能用于 alphabetic / alphanumeric / national 基本项；
  //   - BLANK WHEN ZERO 只能用于 numeric / numeric-edited 基本项。
  // 旧实现照收后原地丢弃（组项没有 PicClause 承载），用户以为声明生效、
  // 实际布局与编码完全不变。按「绝不静默修正」在解析期点名拒绝。
  // 组级 USAGE / SIGN 是合法继承，不受影响。
  if final_pic is None {
    if justified_declared {
      raise SyntaxError(
        justified_line,
        justified_col,
        "JUSTIFIED 只能用于基本字符项（alphabetic / alphanumeric / national），不能用在组项 '\{name}' 上（IBM 规则）",
      )
    }
    if is_blank_when_zero {
      raise SyntaxError(
        blank_line,
        blank_col,
        "BLANK WHEN ZERO 只能用于基本数值项（numeric / numeric-edited），不能用在组项 '\{name}' 上（IBM 规则）",
      )
    }
    // **VALUE 同样是基本项专属子句**（PA5，第十五轮评审）：旧实现照收后
    // 原地留在 `FieldSpec.value_literal` 上，而编码 / 解码路径从不读组项的
    // value_literal —— 用户以为组有了默认值，实际一个字节都不受它影响
    // （`05 G VALUE 'ABC'.` + 子项实测 exit 0、value_literal = Some(...)）。
    // 与同一分支的 JUSTIFIED / BLANK WHEN ZERO 同口径、同风格：
    // IBM「VALUE clause」只允许 VALUE 用于基本项（level-88 的条件值走
    // `parse_condition_values`，不经过这里）。
    match value_literal {
      Some(_) =>
        raise SyntaxError(
          value_line,
          value_col,
          "VALUE 只能用于基本项，不能用在组项 '\{name}' 上（IBM 规则）：组项不占存储 —— 它的字节完全由子项决定，没有位置承载这个值，编码 / 解码路径也不会读它。要给出默认值请写到具体的基本项上（如 `10 A PIC X(3) VALUE 'ABC'.`）",
        )
      None => ()
    }
  }
  let group_usage = match pic {
    Some(_) => None
    // 无 PIC 的 COMP-1/2 既可能是浮动基本项，也可能是组项（IBM 允许在
    // 组级写 USAGE COMP-1/2 并要求子项继承）。这里必须保留继承源；
    // 建树后若发现它有子项，再把解析期合成的浮点 PIC 撤掉当组项。
    None => explicit_usage
  }

  // 组项上的 SIGN 子句单独记下来供子项继承（CB-B6）：无 PIC 的项上
  // sign_leading / sign_separate 原本被原地丢弃。有 PIC 的项已在上面的
  // final_pic 里合并，不再作为继承源。
  let group_sign : (Bool, Bool)? = match pic {
    Some(_) => None
    None =>
      if sign_declared {
        Some((sign_leading, sign_separate))
      } else {
        None
      }
  }

  {
    pic: final_pic,
    redefines,
    occurs,
    occurs_min,
    occurs_depending_on,
    value_literal,
    value_line,
    value_col,
    justified_declared,
    blank_when_zero: is_blank_when_zero,
    group_usage,
    group_sign,
    is_external,
    is_global,
    sign_declared,
    explicit_usage,
    is_synced,
    saw_occurs,
  }
}

///|
/// 期待一个标识符（字段名），支持**点分限定名**（`R.G.CNT`）。
///
/// ## 名字里的点 vs 终止句点（PA4，第十五轮评审）
///
/// 词法层把 `.` 一律发成 `Dot`（语句终止符），于是旧实现只吃掉 `R` 就返回，
/// `parse_entry_clauses` 的循环看到 `Dot` 便以为本项结束（顺手把句点吃掉），
/// 回到 `parse_program` 时下一个 token 是 `G`：
///
///     05  ARR PIC X(2) OCCURS 0 TO 3 TIMES DEPENDING ON R.G.CNT.
///       -> 4:57: 期望数据描述项（以级别号开头），得到 标识符 'G'
///
/// 报的位置落在 `G` 上，与真实原因（限定名里的点被当成句点）无关。
///
/// COBOL 的语句终止句点**后面必须是空白或行尾**，所以「紧贴着前一个名字的
/// 点」按定义是限定名的分隔符。判据就用这条：`Dot` 与紧随其后的名字段
/// 同一行、且列号连续（`R.G` 里 `G` 的列 = 点的列 + 1）才续接成
/// `R.G.CNT`；`... 'Y'.` 后面跟行尾 / 空格，永远不会被误续接。
///
/// 不做「限定名拆成多段再回头核对」的额外工作：写回的值由调用方决定
/// （`occurs_depending_on` 存解析后的绝对路径，`redefines` 存兄弟名）。
fn expect_ident(p : ParserState, what : String) -> String raise ParseError {
  let t = p.peek()
  let first = match p.ident_here() {
    Some(s) => {
      let _ = p.advance()
      s
    }
    None =>
      raise SyntaxError(
        t.line,
        t.column,
        "\{what}，得到 \{t.kind.describe()}",
      )
  }
  let mut name = first
  while true {
    let dot = p.peek()
    let is_dot = match dot.kind {
      Dot => true
      _ => false
    }
    if !is_dot || p.pos + 1 >= p.toks.length() {
      break
    }
    let next = p.toks[p.pos + 1]
    // 限定名的点必须**紧贴**下一个名字段：同一行 + 列号连续
    if next.line != dot.line || next.column != dot.column + 1 {
      break
    }
    let seg = match name_of_token(next.kind) {
      Some(s) => s
      None => break
    }
    p.pos = p.pos + 2
    name = name + "." + seg
  }
  name
}

///|
/// token 能否充当名字（标识符 / FILLER），限定名的续接段用它判定。
fn name_of_token(k : TokenKind) -> String? {
  match k {
    Identifier(s) => Some(s)
    Keyword(w) => if w == "FILLER" { Some("FILLER") } else { None }
    _ => None
  }
}

///|
/// 期待一个数字
fn expect_number(p : ParserState, what : String) -> Int32 raise ParseError {
  let t = p.peek()
  match t.kind {
    Number(n) => {
      let _ = p.advance()
      n
    }
    // 语句起点处的 `5` 可能被词法层判成 Level（极少见），这里照样接受
    Level(n) => {
      let _ = p.advance()
      n
    }
    other =>
      raise SyntaxError(
        t.line,
        t.column,
        "\{what} 缺少次数，得到 \{other.describe()}",
      )
  }
}

///|
/// 解析 USAGE 关键字之后的取值
fn parse_usage_word(p : ParserState) -> Usage raise ParseError {
  let t = p.peek()
  match t.kind {
    Keyword(w) =>
      match usage_from_word(w) {
        Some(u) => {
          let _ = p.advance()
          u
        }
        None =>
          raise SyntaxError(t.line, t.column, "USAGE 的取值不认识：\{w}")
      }
    other =>
      raise SyntaxError(
        t.line,
        t.column,
        "USAGE 后面期望 USAGE 名（COMP / COMP-3 / DISPLAY 等），得到 \{other.describe()}",
      )
  }
}

///|
/// USAGE 关键字 -> Usage
///
/// 注意 COMP-1/COMP-2 在 COBOL-74 里不存在，且浮点不是定点小数，
/// 本项目的 Decimal 表示覆盖不到它们，因此仅作为布局信息保留。
fn usage_from_word(w : String) -> Usage? {
  match w {
    "DISPLAY" => Some(Display)
    "COMP" | "COMPUTATIONAL" | "COMP-4" | "COMPUTATIONAL-4" | "BINARY" =>
      Some(Comp)
    // **COMP-5 不是 COMP 的别名**（2026-12-04 验收修复）：存储宽度相同，
    // 但取值范围是容器满量程，decode/encode 必须跳过「PIC 十进制位数」
    // 容量校验。旧实现把它并进 Comp，于是 9(4) COMP-5 的 65535、S9(4)
    // COMP-5 的 32767 在 IBM 上合法，本工具却报 InvalidNumeric。
    "COMP-5" | "COMPUTATIONAL-5" => Some(Comp5)
    "COMP-3" | "COMPUTATIONAL-3" | "PACKED-DECIMAL" => Some(Comp3)
    "COMP-1" | "COMPUTATIONAL-1" | "FLOAT-SHORT" => Some(Comp1)
    "COMP-2" | "COMPUTATIONAL-2" | "FLOAT-LONG" => Some(Comp2)
    _ => None
  }
}

///|
/// 解析 VALUE 后面的字面量。
///
/// 覆盖：`'A'` 引号串、数字、`SPACE`/`ZERO`/`HIGH-VALUE` 等比喻常量、
/// 以及 `ALL 'x'` 前缀（`ALL` 会被吃掉，只返回后面的字面量）。
fn parse_value_literal(p : ParserState) -> String raise ParseError {
  let _ = p.eat_keyword("ALL")
  let t = p.peek()
  match t.kind {
    StringLiteral(s) => {
      let _ = p.advance()
      s
    }
    Number(n) => {
      let _ = p.advance()
      n.to_string()
    }
    Level(n) => {
      let _ = p.advance()
      n.to_string()
    }
    Keyword(w) =>
      match w {
        "SPACE"
        | "SPACES"
        | "ZERO"
        | "ZEROS"
        | "ZEROES"
        | "HIGH-VALUE"
        | "HIGH-VALUES"
        | "LOW-VALUE"
        | "LOW-VALUES"
        | "QUOTE"
        | "QUOTES"
        | "NULL"
        | "NULLS" => {
          let _ = p.advance()
          w
        }
        _ =>
          raise SyntaxError(
            t.line,
            t.column,
            "VALUE 后面期望字面量，得到 \{t.kind.describe()}",
          )
      }
    other =>
      raise SyntaxError(
        t.line,
        t.column,
        "VALUE 后面期望字面量，得到 \{other.describe()}",
      )
  }
}

///|
/// 解析 88 条件名的 VALUE 列表（可多个，空格或逗号分隔）。
///
/// ## `{VALUE | VALUES} [IS | ARE]` 归一（PA2，第十五轮评审）
///
/// 旧实现把三个前缀词按**固定顺序**贪吃：
///
///     eat_keyword("VALUE") → eat_keyword("IS") → eat_keyword("VALUES")
///
/// `VALUES` 不在第一位就吃不到 `IS`/`ARE`；而 `ARE` 不在词法层的关键字表里，
/// 是一个普通标识符，落进取值循环的 `_ => break` —— 整个 `'Y' 'N'` 被
/// `skip_to_dot` 扫进垃圾桶，`values = []`、exit 0、零诊断：
///
///     88  F  VALUES ARE 'Y' 'N'.     -> values = []   （应为 2 个）
///     88  F  VALUES IS  'Y' 'N'.     -> 同上
///
/// IBM 的语法是 `VALUE [IS|ARE] | VALUES [IS|ARE]`，IS 与 ARE 同义、顺序
/// 固定为「VALUE(S) 在前」但实现允许任意顺序（两种前缀都认）。
///
/// ## 至少一个取值（PA2）
///
/// IBM「level-88」：条件名必须列举至少一个取值。旧实现对 `88 F.`（连 VALUE
/// 都不写）与 `88 F VALUE.`（VALUE 后零字面量）都给出 0 值 + exit 0 ——
/// 条件名存在、却什么也不代表。这里两条都在解析期报错。
fn parse_condition_values(
  p : ParserState,
  cond_name : String,
  line : Int32,
  column : Int32,
) -> Array[String] raise ParseError {
  let out : Array[String] = []
  // 前缀：`VALUE`/`VALUES` 任选其一（必需），`IS`/`ARE` 任选其一（可省）。
  let mut saw_value_word = false
  let mut saw_is_are = false
  let mut scanning = true
  while scanning {
    if (p.at_keyword("VALUE") || p.at_keyword("VALUES")) && !saw_value_word {
      let _ = p.advance()
      saw_value_word = true
    } else if (p.at_keyword("IS") || p.at_word("ARE")) && !saw_is_are {
      let _ = p.advance()
      saw_is_are = true
    } else {
      scanning = false
    }
  }
  if !saw_value_word {
    raise SyntaxError(
      line,
      column,
      "88 级条件名 '\{cond_name}' 缺少 VALUE 子句：IBM 规定 level-88 必须用 VALUE / VALUES 列举至少一个取值（`88 \{cond_name} VALUE 'Y'.`），否则这个条件名什么也不代表",
    )
  }
  while !p.at_eof() && !p.at_dot() {
    // **下一个数据描述项已经开始了**（PA1）：上一句缺句点。不在这里消费它，
    // 交给 `skip_to_dot` 统一报「条目缺少句点」。
    if looks_like_entry_start(p) {
      break
    }
    if p.at_keyword("VALUE") || p.at_keyword("VALUES") {
      let _ = p.advance()
      continue
    }
    if p.at_keyword("THRU") || p.at_keyword("THROUGH") {
      let _ = p.advance()
      let hi = parse_value_literal(p)
      out.push("THRU " + hi)
      continue
    }
    let t = p.peek()
    match t.kind {
      // **级别号不是取值**（PA1）：它只出现在语句起点，能走到这里就说明
      // 上一句缺了句点（取值循环不替 `skip_to_dot` 兜底，交给它报错）。
      Number(_) | StringLiteral(_) => out.push(parse_value_literal(p))
      Keyword(w) =>
        // 88 里也允许 SPACE/ZERO 之类的比喻常量
        match w {
          "SPACE"
          | "SPACES"
          | "ZERO"
          | "ZEROS"
          | "ZEROES"
          | "HIGH-VALUE"
          | "HIGH-VALUES"
          | "LOW-VALUE"
          | "LOW-VALUES"
          | "QUOTE"
          | "QUOTES" => {
            out.push(w)
            let _ = p.advance()
          }
          _ => break
        }
      _ => break
    }
  }
  // 没走到句点/EOF，也不是下一条数据项（那是缺句点的另一分支，交给
  // skip_to_dot 报）：说明 88 的 VALUE 列表里出现了不认识的 token。
  // 旧实现 `_ => break` 后由 skip_to_dot 静默吞掉剩余内容，拼错的
  // `THRU`（如 `THUR 'Z'`）让 ConditionName.values 静默变窄、exit 0。
  if !p.at_eof() && !p.at_dot() && !looks_like_entry_start(p) {
    let t = p.peek()
    raise SyntaxError(
      t.line,
      t.column,
      "88 级条件名 '\{cond_name}' 的 VALUE 列表里出现意料之外的 \{t.kind.describe()}：取值只能是字面量、比喻常量或 THRU 范围；请检查拼写（例如 THRU）或补齐句点",
    )
  }
  if out.length() == 0 {
    raise SyntaxError(
      line,
      column,
      "88 级条件名 '\{cond_name}' 的 VALUE 子句没有任何取值：IBM 规定 level-88 至少列举一个取值（`88 \{cond_name} VALUE 'Y'.`；多个取值用 `'Y' 'N'` 或 `VALUES ARE 'Y' 'N'`），零取值的条件名既不匹配任何数据、也不会被编码或解码",
    )
  }
  out
}

///|
/// 解析 66 RENAMES
fn parse_renames(
  p : ParserState,
  line : Int32,
) -> RenamesEntry raise ParseError {
  let name = expect_ident(p, "66 级 RENAMES 缺少名字")
  if !p.eat_keyword("RENAMES") {
    raise SyntaxError(
      p.peek().line,
      p.peek().column,
      "66 级项必须跟 RENAMES 子句",
    )
  }
  let from = expect_ident(p, "RENAMES 缺少起始字段名")
  let mut thru : String? = None
  if p.at_keyword("THRU") || p.at_keyword("THROUGH") {
    let _ = p.advance()
    thru = Some(expect_ident(p, "THRU 缺少结束字段名"))
  }
  { name, from, thru, line, }
}

///|
/// 当前 token 是否像一个**新数据描述项的起点**（PA1，第十五轮评审）。
///
/// 缺句点的 66 / 88 后面，下一项的级别号**未必**是 `Level` token：词法层只在
/// `stmt_start`（语句起点，通常是上一个句点之后）才把 1-2 位数字判成级别号。
/// 上一句没句点 → 新一行的 `05` 落成 `Number(5)`，于是
///
///     05  A PIC X(2).
///     88  FLAG VALUE 'Y'      <- 少了句点
///     05  B PIC X(2).
///
/// 里的 `5` 被当成 88 的一个取值。判据因此要同时认两种形态：`Level(_)`
/// 一定是（它只出现在语句起点）；`Number(n)` 则需要「n 是合法级别号」
/// **且**「紧跟一个名字段」—— 两者合起来不可能是 88 的取值（取值只能是
/// 字面量 / 比喻常量 / `THRU 字面量`），而在数据描述项里正是
/// `级别号 名字 ...` 的固定形状。
fn looks_like_entry_start(p : ParserState) -> Bool {
  match p.peek().kind {
    Level(_) => true
    Number(n) =>
      if !is_level_number(n) || p.pos + 1 >= p.toks.length() {
        false
      } else {
        match name_of_token(p.toks[p.pos + 1].kind) {
          Some(_) => true
          None => false
        }
      }
    _ => false
  }
}

///|
/// 跳到下一个句点（用于 88 / 66 这类"整条语句可忽略"的场合）。
///
/// **遇到下一个数据描述项（级别号）就停，并报「条目缺少句点」**（PA1，
/// 第十五轮评审）。
///
/// ## 缺陷形态（修复前实测）
///
///     01  R.
///         05  A PIC X(2).
///         88  FLAG VALUE 'Y'        <- 少了句点
///         05  B PIC X(2).
///         05  C PIC X(1).
///
/// `layout` exit 0、stderr 空、LENGTH **3**（正确 5），字段表里只有 `R.A` 与
/// `R.C`：**B 整条消失**，C 的偏移从 4 挪到 2；`encode` 照写 3 字节、exit 0。
/// 旧实现一路吃到**下一个**句点，把 B 的整条子句当成 88 的残留 —— 而同样的
/// 缺句点写在普通数据项上是硬拒（`数据项 'B' 的子句里出现意料之外的
/// 级别号`），只有 66 / 88 这一对走了这里。
///
/// 一个级别号 token 只可能出现在**语句起点**（词法层的 `stmt_start`），所以
/// 在 66 / 88 的条目内部看到它就是「上一句没结束、下一句已经开始」。
fn skip_to_dot(
  p : ParserState,
  what : String,
  name : String,
) -> Unit raise ParseError {
  while !p.at_eof() && !p.at_dot() {
    if looks_like_entry_start(p) {
      let t = p.peek()
      let lvl_text = match t.kind {
        Level(n) => n.to_string()
        Number(n) => n.to_string()
        _ => ""
      }
      raise SyntaxError(
        t.line,
        t.column,
        "\{what} '\{name}' 的条目缺少句点：这里出现了级别号 \{lvl_text}（后面紧跟数据项名），说明上一句没有用句点收尾，而下一个数据描述项已经开始了。COBOL 用句点终止每个数据描述项（`... VALUE 'Y'.`），缺句点时后面的整条子句会被当成上一条的残留 —— 字段整条消失、其后每个字段的偏移整体前移",
      )
    }
    let _ = p.advance()
  }
  if p.at_dot() {
    let _ = p.advance()
  }
}

// ============================================================================
// PIC 子句解析
// ============================================================================

///|
/// **字符类 PIC 里出现 S / V / P 必须拒绝**（第十四轮评审 P6）。
///
/// ## 缺陷形态
///
/// `parse_pic_clause` 的字符类两条支路（National、X/A）在 return 之前
/// 只数占位符，`is_pic_char` 又允许 `S` / `V` / `P`（它们对数值类是合法的），
/// 于是这三个字符在字符项上被**静默丢弃**：
///
///     05 A PIC A(2)P(3).   -> 只占 2 字节（P(3) 无痕）
///     05 B PIC X(3)V.      -> V 不见
///     05 C PIC SX(2).      -> S 不见
///
/// 危害不是「少了一条诊断」，而是**错几何**：字段比声明窄，其后每个字段的
/// 偏移整体前移，而 verify 按这份自洽的错布局仍报 byte-identical。
///
/// ## 判据
///
/// IBM「Symbols used in the PICTURE clause」：`S`（符号位）只用于 numeric、
/// `V`（隐含小数点）与 `P`（缩放位）只用于 numeric 的 PICTURE。字符类
/// （A / X / N）没有这三个位置 —— 与同一文件里 `SIGN 子句只能用于数值项`、
/// `BLANK WHEN ZERO 只能用于数值项` 同一口径：解析期点名拒绝，不静默丢弃。
fn reject_char_class_scale_symbols(
  chars : Array[Char],
  text : String,
  line : Int32,
  column : Int32,
  how : String,
) -> Unit raise ParseError {
  let seen_s = array_has(chars, 'S')
  let seen_v = array_has(chars, 'V')
  let seen_p = array_has(chars, 'P')
  if !(seen_s || seen_v || seen_p) {
    return
  }
  let parts : Array[String] = []
  if seen_s {
    parts.push("S（符号位）")
  }
  if seen_v {
    parts.push("V（隐含小数点）")
  }
  if seen_p {
    parts.push("P（缩放位）")
  }
  let mut which = ""
  for i, p in parts {
    if i == 0 {
      which = p
    } else {
      which = which + "、" + p
    }
  }
  raise SyntaxError(
    line,
    column,
    "PIC '\{text}' 是 \{how} 项，里面出现了 \{which}：S / V / P 只能出现在数值类 PICTURE（9 / S / V / P 的组合）里 —— 字符类（A / X / N）没有符号位、隐含小数点与缩放位这三个位置。旧实现会把它们静默丢弃，字段宽度比声明窄、其后每个字段整体前移（IBM 规则）",
  )
}

///|
/// 仅把 ASCII 小写字母 `a`..`z` 转成大写，非 ASCII 字符原样保留。
/// `parse_copybook` 的词法层已把 PIC 串转大写；公开的 `parse_pic_clause`
/// 必须给出同一结论（大小写不敏感），同时不能顺手改写非 ASCII 字母。
fn ascii_upper(text : String) -> String {
  let out : Array[Char] = []
  for c in text {
    if c >= 'a' && c <= 'z' {
      out.push(Char::from_int(c.to_int() - 32))
    } else {
      out.push(c)
    }
  }
  String::from_array(out)
}

///|
/// 解析 PIC 模式串，得到类别、位数、scale、符号。
///
/// 算法：先展开 `(n)` 重复，再逐字符分类统计。
///
/// 判断顺序有讲究：
/// 1. 先看是否含**编辑字符**（`Z` `*` `$` `,` `.` `+` `-` `/` `B` `0` `CR` `DB`），
///    含则整体是 Edited —— 因为 `.` 在编辑型里是**插入字符**（占位），
///    在数字型里却根本不是合法字符。
/// 2. `S` 只置 signed，不计数（且只认首位）。
/// 3. `V` 划分小数点：V 之前的数字位计入整数位，之后的计入 scale。
/// 4. `P` 是缩放位（隐含 10 的幂），按 COBOL 规则折算。
/// 5. `X` / `A` / `N` 是字符位，一个字符算一位。
pub fn parse_pic_clause(
  text : String,
  line : Int32,
  column : Int32,
) -> PicClause raise ParseError {
  let text = ascii_upper(text)
  let chars = expand_pic(text, line, column)
  if chars.length() == 0 {
    raise SyntaxError(line, column, "PIC 模式串为空")
  }

  // ---- 第一步：判定是否编辑型 ----
  let has_z = array_has(chars, 'Z')
  let has_star = array_has(chars, '*')
  let has_dollar = array_has(chars, '$')
  let has_comma = array_has(chars, ',')
  let has_plus = array_has(chars, '+')
  let has_minus = array_has(chars, '-')
  let has_slash = array_has(chars, '/')
  let has_b = array_has(chars, 'B')
  let has_zero = array_has(chars, '0')
  // `.` 只有在数字型里不合法，所以出现即编辑型；但要注意
  // 数字型合法的 `V` 才是隐含小数点。
  let has_dot = array_has(chars, '.')
  // CR / DB 是两个字母的组合，必须成对
  let joined = String::from_array(chars)
  let has_cr_db = joined.contains("CR") || joined.contains("DB")

  let has_edit = has_z ||
    has_star ||
    has_dollar ||
    has_comma ||
    has_plus ||
    has_minus ||
    has_slash ||
    has_b ||
    has_zero ||
    has_dot ||
    has_cr_db

  if has_edit {
    return parse_edited(text, chars, line, column)
  }

  // ---- 第二步：非编辑型，判定字符类 ----
  let has_x = array_has(chars, 'X')
  let has_a = array_has(chars, 'A')
  let has_n = array_has(chars, 'N')
  let has_9 = array_has(chars, '9')

  // NATIONAL（`N`）是独立类别，不能与 X/A/9 混用（IBM「Data categories and
  // PICTURE rules → National items」：NATIONAL 只能由 N 组成）。
  if has_n {
    if has_x || has_a || has_9 {
      raise SyntaxError(
        line,
        column,
        "PIC '\{text}' 把 N 与其它占位符混用：NATIONAL 项只能是纯 N（IBM 规定 N 不能与 X/A/9 组合）",
      )
    }
    // S / V / P 在 NATIONAL 项上同样没有位置（第十四轮评审 P6）：
    // `PIC N(2)V` 的 V 此前被静默丢弃，字段比声明少一位/两位。
    reject_char_class_scale_symbols(chars, text, line, column, "NATIONAL")
    return {
      category: National,
      digits: count_placeholder(chars),
      scale: 0,
      storage_digits: count_placeholder(chars),
      signed: false,
      usage: Display,
      sign_separate: false,
      sign_leading: false,
      justified_right: false,
      blank_when_zero: false,
      pic_text: text,
    }
  }

  // **A / X / 9 的组合是 alphanumeric**（2026-12-09 审查）：IBM「Data
  // categories and PICTURE rules → Alphanumeric items」逐字 —— "Combinations
  // of the symbols A, X, and 9. (A character-string containing all As or all
  // 9s does not define an alphanumeric item.) The item is treated as if the
  // character-string contained only the symbol X."
  //
  // 旧实现只要出现 X/A 又带 9、或 X/A 互相组合，就报「混用了多种占位符」，
  // 把一整类合法 copybook（如「3 位字母 + 2 位数字」的代码型字段 `PIC X(3)9(2)`、
  // `PIC A9`）在解析期拒收。判据改为：
  //   - 只有 A（且无 X、无 9）→ Alphabetic
  //   - 出现 X，或 A 与 9 组合 → Alphanumeric（宽度 = 全部字符位置）
  if has_x || has_a {
    let category = if has_x || has_9 { Alphanumeric } else { Alphabetic }
    // S / V / P 在字符项上没有位置（第十四轮评审 P6）：旧实现只数占位符，
    // 三个字符被静默丢弃 —— `PIC A(2)P(3)` 只占 2 字节、`PIC X(3)V` 的 V
    // 不见、`PIC SX(2)` 的 S 不见，其后每个字段整体前移。
    reject_char_class_scale_symbols(
      chars,
      text,
      line,
      column,
      if has_x || has_9 {
        "alphanumeric"
      } else {
        "alphabetic"
      },
    )
    return {
      category,
      digits: count_placeholder(chars),
      scale: 0,
      storage_digits: count_placeholder(chars),
      signed: false,
      usage: Display,
      sign_separate: false,
      sign_leading: false,
      justified_right: false,
      blank_when_zero: false,
      pic_text: text,
    }
  }

  // ---- 第三步：纯数字型 ----
  let mut signed = false
  let mut int_digits = 0
  let mut frac_digits = 0
  let mut after_point = false
  let mut trailing_p = 0
  let mut leading_p = 0
  // P 的位置校验（2026-11-11 审计）：IBM 要求 P 是**连续的一段**，且只能
  // 占据数字位的最左或最右端。旧实现只按「P 出现在第一个 9 之前/之后」
  // 折算 leading/trailing，于是 `9(3)PPV99`（P 夹在整数与小数位之间）
  // 被当成尾随 P，scale 取 -2，值域静默变成 ×100。
  let mut first_p = -1
  let mut last_p = -1
  let mut p_count = 0
  let mut first_digit = -1
  let mut last_digit = -1

  for i, c in chars {
    match c {
      'S' => {
        if i != 0 {
          raise SyntaxError(
            line,
            column,
            "PIC '\{text}' 的符号 S 只能出现在首位",
          )
        }
        signed = true
      }
      'V' => {
        // 一个小数点只能有一个（CB-47，2026-12-03 审计）。
        //
        // 修前实测：`PIC 9VV9` 被静默接受成 `9(1)V9`（LENGTH 2），第二个 V
        // 无声消失；同族还有 `9V99V9` / `S9VV9` / `9(2)VV9`。`VV` 没有对应的
        // COBOL 语义 —— 两个小数点之间没有数字位，第二个 V 想让小数点落在哪
        // 是调用方没写的东西。静默取第一个等于替它猜一个布局，之后每个字段
        // 偏移都可能错，而 `verify` 按猜出来的布局自洽往返、报 byte-identical。
        //
        // **不能顺手收紧的**：`PIC V99`（`parser_test.mbt:75` 锁着
        // `NUMERIC/0/2/-`）是合法的「纯小数」，整数位为 0 但只有一个 V。
        // 所以判据是**个数**，不是「整数位是不是 0」。
        if after_point {
          raise SyntaxError(
            line,
            column,
            "PIC '\{text}' 里有多个小数点：一个 PIC 只能有一个 V（隐含小数点），第二个 V 之前没有数字位，无法确定小数点位置",
          )
        }
        after_point = true
      }
      '9' => {
        if first_digit < 0 {
          first_digit = i
        }
        last_digit = i
        if after_point {
          frac_digits = frac_digits + 1
        } else {
          int_digits = int_digits + 1
        }
      }
      'P' => {
        if p_count == 0 {
          first_p = i
        } else if i != last_p + 1 {
          raise SyntaxError(
            line,
            column,
            "PIC '\{text}' 的缩放位 P 必须是连续的一段（IBM：P 只能出现在数字位的最左或最右端）",
          )
        }
        last_p = i
        p_count = p_count + 1
        // P 只能出现在两端：第一个 9 之前是前导缩放位，其后是尾随缩放位。
        // 注意 `VPP9` 这类写法：V 之后、9 之前仍是前导（小数点在最左），
        // 所以判定依据是「是否已出现数字位」，不是 after_point。
        if int_digits == 0 && frac_digits == 0 {
          leading_p = leading_p + 1
        } else {
          trailing_p = trailing_p + 1
        }
      }
      other =>
        raise SyntaxError(
          line,
          column,
          "PIC '\{text}' 里出现非法字符 '\{escape_control_for_message(other)}'",
        )
    }
  }

  // P 不能夹在数字位之间（`9PP9` / `9(3)PPV99`）：两端都还有真实数字位
  // 时，P 既不是前导也不是尾随，COBOL 没有这种写法。
  if p_count > 0 {
    let digits_before = first_digit >= 0 && first_digit < first_p
    let digits_after = last_digit >= 0 && last_digit > last_p
    if digits_before && digits_after {
      raise SyntaxError(
        line,
        column,
        "PIC '\{text}' 的缩放位 P 不能夹在数字位之间（IBM：P 只能出现在数字位的最左或最右端）",
      )
    }
  }

  // 至少要有一个真实数字位 9：纯 P 的 PIC（`PPP`）存储宽度为 0，没有意义。
  if int_digits == 0 && frac_digits == 0 {
    raise SyntaxError(line, column, "PIC '\{text}' 里没有任何数字位 9")
  }

  // COBOL 数值项的位数上限**取决于 USAGE**（IBM「Computational items」）：
  //   · COMP / COMP-4 / BINARY / COMP-5：1..18 位
  //   · PACKED-DECIMAL / COMP-3：ARITH(COMPAT) 下 18 位，ARITH(EXTEND) 下 31 位
  //   · DISPLAY（zoned）：ARITH(EXTEND) 下 1..31 位
  // 解析 PIC 的时候 USAGE 可能还没读到（`PIC 9(25) COMP-3` 的 USAGE 在 PIC
  // 之后），也可能来自上层组项的 USAGE 继承 —— 所以这里 **只挡绝对不可能合法
  // 的 >31**，真正的 18/31 分界放到布局层（`check_pic_digit_limit`）按最终
  // usage 判。
  let total_digits = int_digits + frac_digits + leading_p + trailing_p
  if total_digits > 31 {
    raise SyntaxError(
      line,
      column,
      "PIC '\{text}' 共 \{total_digits} 位数字，超过 COBOL 上限 31 位（DISPLAY / PACKED-DECIMAL 在 ARITH(EXTEND) 下的最大值）",
    )
  }

  // P（缩放位）的折算 —— 唯一权威实现就在这里，下游只看 digits/scale。
  //
  // COBOL 标准语义：P 表示「小数点移位」，本身**不占存储**，
  // 值 = 存储系数 × 10^(-scale)。两条规则（IBM LR, PICTURE clause: P）：
  //   - 前导 P（`PPP999` ≡ `VPPP999`）：小数点在最左，P 与其后的全部
  //     数字位都是小数位 → digits（整数位）= 0，
  //     scale = leading_p + frac_digits + int_digits。
  //   - 尾随 P（`999PPP`）：小数点右移 |k| 位 → scale = -trailing_p
  //     （V 之后隐含；此时全部数字位都在系数里）。
  // 存储位数恒为 storage_digits = int_digits + frac_digits：
  // 布局层的 zoned/packed/COMP 宽度、encode/decode 读写的字节数都由它
  // 驱动，绝不被 P 拉宽；数值语义由 Decimal 的 scale（可正可负）表达。
  let eff_digits = if leading_p > 0 { 0 } else { int_digits }
  let eff_scale = if trailing_p > 0 {
    -trailing_p
  } else {
    frac_digits + leading_p + (if leading_p > 0 { int_digits } else { 0 })
  }
  {
    category: Numeric,
    // digits 只表示**整数位数**（契约），总位数 = digits + scale。
    // 前导 P 时 digits=0、scale 增大；尾随 P 时 scale 为负。
    digits: eff_digits,
    scale: eff_scale,
    storage_digits: int_digits + frac_digits,
    signed,
    usage: Display,
    sign_separate: false,
    sign_leading: false,
    justified_right: false,
    blank_when_zero: false,
    pic_text: text,
  }
}

///|
/// 数组是否含某字符
fn array_has(cs : Array[Char], c : Char) -> Bool {
  for x in cs {
    if x == c {
      return true
    }
  }
  false
}

///|
/// 编辑型 PIC：统计有效数字位与小数位，类别固定为 Edited。
///
/// 插入字符（`$` `,` `.` `+` `-` `/` `B` `CR` `DB`）在 COBOL 里确实占存储位置，
/// 但它们不是数字位。布局层需要「存储长度」时应数 `pic_text` 的字符数
/// （`(n)` 展开后），本函数给出的 `digits` 只表示**有效数字位**。
fn parse_edited(
  text : String,
  chars : Array[Char],
  line : Int32,
  column : Int32,
) -> PicClause raise ParseError {
  // **CR / DB 只能是模式串最右端的单个两位后缀**（第十二轮评审 P5）。
  //
  // 旧实现把编辑符号里的 `C` / `D` / `R` / `B` 一律当「不占数字位的
  // 插入字符」跳过，于是：
  //   - `PIC 9(5)CRCR` 被接受，宽度按 5+4=9 字节算（正确 CR 后缀是
  //     5+2=7），其后所有字段整体后移；
  //   - `PIC 9(3)BD` 的 D 不成对也照收；
  //   - `PIC 9(3)DB9` 的 DB 不在最右端也照收。
  // IBM 的 PICTURE 符号表规定 CR / DB 各占两个字符位置、只能作为
  // 整个 PICTURE 的结尾，且各自至多一次。这里在统计数字位之前
  // 完整校验，违反即解析期报错（不静默改宽度）。
  let mut crdb_i = 0
  let mut saw_cr = false
  let mut saw_db = false
  while crdb_i < chars.length() {
    let c = chars[crdb_i]
    if c == 'C' {
      if saw_cr || crdb_i + 1 >= chars.length() || chars[crdb_i + 1] != 'R' {
        raise SyntaxError(
          line,
          column,
          "numeric-edited PIC '\{text}' 的 CR 必须成对写成 C+R 且只能出现一次（IBM：CR / DB 是两位符号，只能作为整个 PICTURE 的结尾）",
        )
      }
      if crdb_i + 2 != chars.length() {
        raise SyntaxError(
          line,
          column,
          "numeric-edited PIC '\{text}' 的 CR 只能出现在模式串最右端（IBM：CR / DB 后缀必须紧贴 PICTURE 结尾）",
        )
      }
      saw_cr = true
      crdb_i = crdb_i + 2
      continue
    }
    if c == 'D' {
      if saw_db || crdb_i + 1 >= chars.length() || chars[crdb_i + 1] != 'B' {
        raise SyntaxError(
          line,
          column,
          "numeric-edited PIC '\{text}' 的 DB 必须成对写成 D+B 且只能出现一次（IBM：CR / DB 是两位符号，只能作为整个 PICTURE 的结尾）",
        )
      }
      if crdb_i + 2 != chars.length() {
        raise SyntaxError(
          line,
          column,
          "numeric-edited PIC '\{text}' 的 DB 只能出现在模式串最右端（IBM：CR / DB 后缀必须紧贴 PICTURE 结尾）",
        )
      }
      saw_db = true
      crdb_i = crdb_i + 2
      continue
    }
    if c == 'R' {
      raise SyntaxError(
        line,
        column,
        "numeric-edited PIC '\{text}' 的 R 不能单独出现：CR 必须成对（C+R）且位于模式串最右端（C/D/R 不成对即非法）",
      )
    }
    crdb_i = crdb_i + 1
  }
  let mut digit_int = 0
  let mut digit_frac = 0
  let mut after_point = false
  for c in chars {
    match c {
      // **numeric-edited 的符号集里没有 S**（2026-11-11 审计）。
      // IBM「Data categories and PICTURE rules / Numeric-edited items」：
      //   B P V Z 9 0 / , . + - CR DB * cs
      // S 只用于 numeric 项（9/P/S/V），符号在 numeric-edited 里由
      // `+` `-` `CR` `DB` 表达。旧实现照收 S 且不产生任何符号位置，
      // 等于把非法 copybook 静默当成无符号显示文本 —— 与「绝不静默修正」
      // 冲突，这里显式拒绝并点名正确的符号集。
      'S' =>
        raise SyntaxError(
          line,
          column,
          "numeric-edited PIC '\{text}' 不允许 S：numeric-edited 的符号集是 B P V Z 9 0 / , . + - CR DB * cs（符号由 + / - / CR / DB 表达）；S 只能用在 numeric 项（9/P/S/V）上",
        )
      'V' => {
        // 同 CB-47：numeric-edited 里的 V 也是隐含小数点，只能有一个。
        // `.` 那一条走下面同一个判据，所以 `9V.9` / `9.V9` / `9.9.9` 一并拒绝。
        if after_point {
          raise SyntaxError(
            line,
            column,
            "PIC '\{text}' 里有多个小数点：numeric-edited 只能有一个 V 或 .（第二个之前没有数字位，无法确定小数点位置）",
          )
        }
        after_point = true
      }
      // 编辑型里的 `.` 是**真实的**小数点（占一个存储位），
      // 它同时是整数位与小数位的分界。
      '.' => {
        if after_point {
          raise SyntaxError(
            line,
            column,
            "PIC '\{text}' 里有多个小数点：numeric-edited 只能有一个 V 或 .（第二个之前没有数字位，无法确定小数点位置）",
          )
        }
        after_point = true
      }
      // `0` 是**零插入字符**（zero-insertion），占存储但**不是**数字位；
      // 只有 9 / Z / * / P 才是 digit position（见 edited_digit_position_count）。
      // 旧实现把 `0` 与数字位一起计入，于是 `PIC 0` / `PIC 00` / `PIC 0B` 这类
      // 「没有任何真实数字位」的非法 COBOL 被整份接受，且公开字段 digits 被 0
      // 的个数虚增（`PIC 9(3)0` → digits=4）。存储宽度由 edited_storage_len 从
      // pic_text 逐字符算（含 0），这里只统计真正的数字位。
      '9' | 'Z' | '*' =>
        if after_point {
          digit_frac = digit_frac + 1
        } else {
          digit_int = digit_int + 1
        }
      // 零插入字符：占一个存储位，不占数字位。
      '0' => ()
      // 缩放位 P：是 digit position（占数字位计数），但**不占存储**。
      // 它的位置决定小数点落点（前导 P → 整项是小数；尾随 P → 整数放大）。
      'P' =>
        if after_point {
          digit_frac = digit_frac + 1
        } else {
          digit_int = digit_int + 1
        }
      // 插入字符与 CR/DB 的字母，不占数字位
      'C' | 'D' | 'R' | 'B' | '+' | '-' | '$' | ',' | '/' => ()
      other =>
        raise SyntaxError(
          line,
          column,
          "PIC '\{text}' 里出现非法字符 '\{escape_control_for_message(other)}'",
        )
    }
  }
  // ==========================================================================
  // 位置判据（PA8，第十五轮评审）
  // ==========================================================================
  //
  // 数值分支早就为同一族问题立了判据（`99P9` 被拒、`里没有任何数字位 9`、
  // `P 不能夹在数字位之间`），编辑型分支此前**只**校验了 CR / DB，于是下面
  // 这些形态全部 exit 0：
  //
  //     PIC Z9P9      P 夹在数字位之间
  //     PIC $$        0 个数字位、2 字节（报告里出现 EDITED(0)）
  //     PIC .         1 字节、0 个数字位
  //     PIC 9.99,99   逗号在小数点右侧
  //     PIC P9Z       前导 P 与浮动插入 Z 混用
  //
  // 修法取**最小必要**的位置判据，逐条对应 IBM「Symbols used in the
  // PICTURE clause」：
  //   1) P 必须是数字位最左或最右的连续一段；
  //   2) 数字位（9 / Z / * / 0）至少一个；
  //   3) 小数点至多一个（已有），逗号只能在小数点左侧；
  //   4) CR / DB 各至多一次且在最右端（已有，不动）；
  //   5) `+` / `-` 只能是一段、同一种字符、且必须在模式串最左或最右端。
  //
  // **不能误伤浮动插入串**（`$$$9.99` / `***9` / `+++9` / `---9` / `ZZZ-` /
  // `9(3)PP`）：它们的整段符号 / 插入字符本身就是「最左或最右的连续一段」，
  // 判据逐条都放过。
  let p_pos : Array[Int32] = []
  let sign_pos : Array[Int32] = []
  let mut dec_pos = -1
  let mut comma_after_dec = false
  let mut saw_z_or_star = false
  for i, c in chars {
    match c {
      '9' | 'Z' | '*' | '0' => if c == 'Z' || c == '*' { saw_z_or_star = true }
      'P' => p_pos.push(i)
      '+' | '-' => sign_pos.push(i)
      '.' | 'V' => if dec_pos < 0 { dec_pos = i }
      ',' => if dec_pos >= 0 { comma_after_dec = true }
      _ => ()
    }
  }
  // 2) 至少一个数字位：`$$` / `PIC .` / `PIC B` / `PIC 0` 只有插入字符与符号，
  //    没有任何位置能装数字（`0` 是零插入字符，不是数字位）。
  if digit_int + digit_frac == 0 {
    raise SyntaxError(
      line,
      column,
      "numeric-edited PIC '\{text}' 里没有任何数字位（9 / Z / * / P）：只有插入字符（$ 0 , . / B）或符号（+ - CR DB）的模式串没有位置能装数字，宽度有意义而值永远是空的 —— IBM 的 numeric-edited 至少需要一个数字位",
    )
  }
  // 3) 逗号只能在小数点左侧。
  if comma_after_dec {
    raise SyntaxError(
      line,
      column,
      "numeric-edited PIC '\{text}' 的逗号出现在小数点右侧：编辑型的 `,` 是**整数部分**的千位分隔插入字符，只能在小数点（`.` 或隐含小数点 `V`）左边；右侧的逗号既不是千位分隔、也不占小数位",
    )
  }
  // 1) P 的位置。
  if p_pos.length() > 0 {
    let mut contiguous = true
    let mut i = 1
    while i < p_pos.length() {
      if p_pos[i] != p_pos[i - 1] + 1 {
        contiguous = false
      }
      i = i + 1
    }
    if !contiguous {
      raise SyntaxError(
        line,
        column,
        "numeric-edited PIC '\{text}' 的缩放位 P 必须是连续的一段（IBM：P 只能出现在模式串的最左端或最右端，且同一串里只能有一段）",
      )
    }
    let at_left = p_pos[0] == 0
    let at_right = p_pos[p_pos.length() - 1] == chars.length() - 1
    if !at_left && !at_right {
      raise SyntaxError(
        line,
        column,
        "numeric-edited PIC '\{text}' 的缩放位 P 夹在其它字符之间：IBM 规定 P 只能出现在模式串的**最左端或最右端**（`P99` / `9(3)PP`），不能夹在数字位中间（`Z9P9`）。P 不占存储，它的位置决定小数点落点，夹在中间无法确定",
      )
    }
    if at_left && saw_z_or_star {
      raise SyntaxError(
        line,
        column,
        "numeric-edited PIC '\{text}' 把前导缩放位 P 与浮动插入字符（Z / *）混用：前导 P 表示「整项都是小数位」，而 Z / * 的浮动插入是整数部分的零抑制，两者语义冲突（IBM：`P99` 与 `Z99` 不能合写）",
      )
    }
  }
  // 5) `+` / `-` 的位置。
  if sign_pos.length() > 0 {
    let mut contiguous = true
    let mut same_char = true
    let mut i = 1
    while i < sign_pos.length() {
      if sign_pos[i] != sign_pos[i - 1] + 1 {
        contiguous = false
      }
      if chars[sign_pos[i]] != chars[sign_pos[0]] {
        same_char = false
      }
      i = i + 1
    }
    let at_left = sign_pos[0] == 0
    let at_right = sign_pos[sign_pos.length() - 1] == chars.length() - 1
    if !contiguous || !same_char || (!at_left && !at_right) {
      raise SyntaxError(
        line,
        column,
        "numeric-edited PIC '\{text}' 的符号位 + / - 只能是一段、同一种字符、且位于模式串的最左端或最右端（`+++9` / `---9` / `ZZZ-` / `9(3)+`）：夹在数字位之间（`9-9`）、两端各一个（`-9-`）或混用 `+` 与 `-` 都无法确定符号落在哪一位",
      )
    }
  }
  // P（缩放位）折算：与数值分支同一套语义（见 parse_numeric 的注释）。
  // 编辑型的 P 是 digit position，但不占存储；位置决定小数点落点：
  //   - 前导 P（`PP9`）：整项是小数位 → digits=0，scale 增大；
  //   - 尾随 P（`9PP`）：小数点右移 → scale 为负。
  // 旧实现把 P 当普通插入字符丢弃，`PIC ZZ9PP` 的 scale 恒为 0（应为 -2）。
  let mut leading_p = 0
  let mut trailing_p = 0
  if p_pos.length() > 0 {
    // 前导：从下标 0 起连续 P
    while leading_p < chars.length() && chars[leading_p] == 'P' {
      leading_p = leading_p + 1
    }
    // 尾随：从末尾向前连续 P
    let mut k = chars.length() - 1
    while k >= 0 && chars[k] == 'P' {
      trailing_p = trailing_p + 1
      k = k - 1
    }
  }
  let eff_digits = if leading_p > 0 { 0 } else { digit_int }
  let eff_scale = if trailing_p > 0 {
    -trailing_p
  } else {
    digit_frac + leading_p + (if leading_p > 0 { digit_int } else { 0 })
  }
  {
    category: Edited,
    // 与数字型保持同一契约：digits 是整数位（数字位，不含零插入 0），
    // scale 是小数位（P 折算后可为负）。
    digits: eff_digits,
    scale: eff_scale,
    // 存储位数 = 占字节的字符数（9/Z/*/0 与插入字符，不含 V/P/S），
    // 与 layout 的 edited_storage_len 同源，供 pic_type_name 报告。
    storage_digits: edited_storage_len(text),
    // numeric-edited 没有 S（见上面的拒绝分支），符号由编辑符号表达。
    signed: false,
    usage: Display,
    sign_separate: false,
    sign_leading: false,
    justified_right: false,
    blank_when_zero: false,
    pic_text: text,
  }
}

///|
/// 统计字符占位符个数（X/A/N/9，已展开）。
fn count_placeholder(chars : Array[Char]) -> Int32 {
  let mut n = 0
  for c in chars {
    match c {
      // `9` 计入：alphanumeric 项允许 A/X/9 组合，宽度是**全部字符位置**
      // （`PIC X(3)9(2)` = 5）。纯数字型不会走到这个函数（无 X/A 时直接进
      // 第三步），所以这里多算 9 不污染数值路径。
      'X' | 'A' | 'N' | '9' => n = n + 1
      _ => ()
    }
  }
  n
}

///|
/// 把 `9(7)` 这类展开成 7 个 `9`。
///
/// 括号里必须是纯数字；括号必须匹配。`(n)` 可以跟在任意单位字符后面，
/// 包括编辑型的 `Z` `X` `*` `$`。
fn expand_pic(
  text : String,
  line : Int32,
  column : Int32,
) -> Array[Char] raise ParseError {
  let src = text.to_array()
  let out : Array[Char] = []
  let mut i = 0
  while i < src.length() {
    let c = src[i]
    if c == '(' {
      // A repetition group applies once to the immediately preceding symbol.
      // Reject a second group attached to an already expanded symbol rather
      // than silently replacing the previous repetition count.
      if i > 0 && src[i - 1] == ')' {
        raise SyntaxError(
          line,
          column,
          "PIC '\{text}' has adjacent repetition groups; COBOL repetition may follow only one symbol",
        )
      }
      if out.length() == 0 {
        raise SyntaxError(
          line,
          column,
          "PIC '\{text}' 的 '(' 前面没有可重复的字符",
        )
      }
      let unit = out[out.length() - 1]
      let _ = out.pop()
      let mut j = i + 1
      let num : Array[Char] = []
      while j < src.length() && src[j] != ')' {
        if !(src[j] >= '0' && src[j] <= '9') {
          raise SyntaxError(
            line,
            column,
            "PIC '\{text}' 的括号里出现非数字 '\{src[j]}'",
          )
        }
        num.push(src[j])
        j = j + 1
      }
      if j >= src.length() {
        raise SyntaxError(
          line,
          column,
          "PIC '\{text}' 的 '(' 没有匹配的 ')'",
        )
      }
      if num.length() == 0 {
        raise SyntaxError(
          line,
          column,
          "PIC '\{text}' 的 '()' 里没有数字",
        )
      }
      let count = digits_to_int(String::from_array(num))
      match count {
        Some(n) =>
          if n <= 0 {
            raise SyntaxError(
              line,
              column,
              "PIC '\{text}' 的重复次数必须 >= 1，得到 \{n}",
            )
          } else {
            let mut k = 0
            while k < n {
              out.push(unit)
              k = k + 1
            }
          }
        None =>
          raise SyntaxError(
            line,
            column,
            "PIC '\{text}' 的重复次数无法解析",
          )
      }
      i = j + 1
    } else if c == ')' {
      raise SyntaxError(line, column, "PIC '\{text}' 有多余的 ')'")
    } else {
      out.push(c)
      i = i + 1
    }
  }
  out
}

///|
/// 纯数字文本 -> Int；超过 6 位视为非法（PIC 长度不会那么大）
fn digits_to_int(text : String) -> Int32? {
  let cs = text.to_array()
  if cs.length() == 0 || cs.length() > 6 {
    return None
  }
  let mut n = 0
  let mut i = 0
  while i < cs.length() {
    let c = cs[i]
    if c < '0' || c > '9' {
      return None
    }
    n = n * 10 + (c.to_int() - 48)
    i = i + 1
  }
  Some(n)
}

///|
/// 展开 `(n)` 后的 PIC **模式串字符数**。
///
/// 例：`X(30)` → 30，`9(5)CR` → 7，`ZZ,ZZ9.99` → 9。
///
/// ## 适用范围（PA9，第十五轮评审：这里原先的说法是错的）
///
/// 这个函数回答的是「模式串展开后有几个字符」，它**只对数值类与字符类**
/// 等于存储宽度：
///
///   - 数值类（`9` / `S` / `V` / `P` 组合）：`S` 覆盖末位区号、`V` / `P`
///     不占存储，所以 `S9(7)V99` 的 11 是**字符数**而不是字节数（zoned
///     实际占 9 字节）—— 数值字段的宽度请用布局层的 `pic_byte_length`；
///   - 字符类（`X` / `A` / `N`）：一个字符一位，字符数即存储宽度
///     （`N` 的字节数还要 ×2，由布局层算）。
///
/// **编辑型（`Z` `*` `$` `,` `.` `+` `-` `CR` `DB`）不能用它当宽度**：
/// `V` 与 `P` 在编辑型模式串里也不占存储，所以 `ZZ9V99` 这里给 6 而布局
/// 层给 5、`ZZ9PP` 这里给 5 而布局层给 3。编辑型的字节宽度以布局层
/// （`layout.mbt` 的 `edited_storage_len`，去掉 `V` / `P` / `S` 后的字符数）
/// 为准 —— docs/implementation.md 记着早期实现拿本函数当宽度、导致其后每个
/// 字段整体错位的那次修复。
pub fn pic_storage_len(text : String) -> Int32 {
  // 展开失败时退化为原串长度（不 raise：这是给布局层兜底用的）
  let chars = expand_pic(text, 0, 0) catch { _ => text.to_array() }
  chars.length()
}

///|
/// numeric-edited（`Edited`）的**实际存储字节数**：展开后去掉不占字符位置的
/// 符号 `V` / `P` / `S`。
///
/// IBM Enterprise COBOL「Symbols used in the PICTURE clause」：
///   - `V`（隐含小数点）: Not counted in the size of the elementary item.
///   - `P`（缩放位）:     Not counted in the size of the data item.
///   - `S`（符号指示）:   Not counted ... unless SIGN SEPARATE.
///
/// 不能用 `pic_storage_len`（它回答的是"模式串展开后有几个字符"，数字型的
/// 测试也依赖这个语义）：`PIC ZZ9V99` 的字符数是 6，但存储里只有
/// `Z Z 9 9 9` 五个位置。多算一位会让**它后面的每个字段整体错位**。
fn edited_storage_len(text : String) -> Int32 {
  let chars = expand_pic(text, 0, 0) catch { _ => text.to_array() }
  let mut n = 0
  for c in chars {
    match c {
      'V' | 'P' | 'S' => ()
      _ => n = n + 1
    }
  }
  n
}
