// Copybook 词法分析
//
// ## COBOL 的固定列格式 vs 自由格式
//
// 经典 COBOL 源文件是 80 列的穿孔卡格式：
//
//    列  1-6   序号区（sequence area），现代代码通常留空
//    列  7     指示符（indicator）：空格=语句，`*`=注释，`/`=换页，`-`=续行
//    列  8-11  区 A（division / section / 01 级 / 77 级）
//    列  12-72 区 B（普通语句）
//    列  73-80 标识区（identification area），编译器忽略
//
// **列 73-80 只在行真的写到第 73 列时才存在。** 本词法器在固定格式下把
// 代码区截到第 72 列（`hi = 72`），因此：
//
//   - 行长 ≥ 73 的固定格式行：第 73 列起的标识号被丢弃，不参与词法；
//   - 行长 < 73 的固定格式行：根本没有标识区，行尾字符**全部属于代码区**；
//   - 自由格式：整行都是代码区，不做任何截断（自由格式没有标识区）。
//
// 这条边界容易被误读成"截断失效"：`000300   05 B PIC X(2).000400` 只有
// 29 列，前 6 列虽是序号，但行尾的 `000400` 落在列 24-29，属于代码区 ——
// 它会被拼进 PIC 模式串并报错，这是正确行为（见 lexer_test.mbt 的两条
// 锁定测试：80 列的标识区被忽略、29 列的行尾数字仍是代码）。
// 要真正忽略标识号，行必须按 80 列写满。
//
// 而现代 copybook 往往直接写成自由格式（`01  RECORD.` 从第 1 列开始）。
// 本词法器**两种都支持**，判定方式是**整文件级**的：
//
//   若任意一行的前 6 列全是数字 → 判定为定长格式（有真实序号区），
//   此后每行按列 7 取指示符、列 8 起取代码区、到第 72 列为止（行长不足
//   72 列就到行尾；列 73-80 的标识区只在行足够长时才被丢弃）。
//   否则判定为自由格式，整行都是代码区。
//
// 为什么不做逐行判定：像 `    05  LINES OCCURS 5 TIMES.` 这种行，前 6 列
// 是「4 空格 + 05」，逐行判定会误判成定长格式并从第 8 列开始切，把级别号
// 的十位切掉。整文件判定没有这个歧义。
//
// 注释在两种格式下都识别：
//   - 定长：第 7 列（索引 6）是 `*` 或 `/`
//   - 通用：代码区第一个非空白字符是 `*`
//
// ## 续行（列 7 `-`）
//
// 固定格式下第 7 列的 `-` 是**续行**：该行代码区（列 8..72）接到上一条
// 逻辑行后面再统一做词法，长 `PIC` / `VALUE` 因此可以跨行书写。实现见
// `collect_code_lines`；拼接时两端空白被剥掉，所以 `'ABC` + `DEF'` 得到
// `'ABCDEF'`、`X(` + `5)` 得到 `X(5)`。
//
// 自由格式没有续行符：行首 `-` 明确报错（静默跳过会让内容凭空消失）。
// 列 7 的 `-` 前面没有可续接的逻辑行时同样报错。
//
// ## 级别号 vs 普通数字
//
// `01`..`49`、`66`、`77`、`88` 是级别号，但 `OCCURS 5 TIMES` 里的 `5`
// 不是。区分依据是 **语句起点**：只有出现在语句开头（文件开头，或前一个
// token 是 `.`）的 1-2 位数字才是级别号，其它一律是 `Number`。
//
// ## PIC 模式串的边界
//
// `PIC S9(7)V99.` 里，`S9(7)V99` 要整体作为一个模式串，末尾的 `.` 是
// 语句终止符。判别方法：把 PIC 之后到空白的整段非空白串当作候选，
// 若它以 `.` 结尾就弹掉最后那个 `.`（作为 Dot token 单独发射）。
// 这样 `PIC ZZ,ZZ9.99.` 也能正确切成模式串 `ZZ,ZZ9.99` + Dot。
//
// 另有一个少见的写法是 PIC 模式里带空格（`PIC S9(7) V99`），
// 处理办法是：若下一个非空白段以 `V` 开头且其余字符都是数字/括号/`P`，
// 就把它拼回模式串。`VALUE` 不会被误吞（`ALUE` 含非 PIC 字符）。

///|
/// 词法与语法错误统一用这个类型。
///
/// MoonBit 实测限制：`suberror` 的变体**只能用位置参数**，不能写具名字段
/// （`V(Line : Int)` 会报 "Expected upper case identifier for type name"）。
///
/// - `LexError(line, column, message)`  词法错误
/// - `SyntaxError(line, column, message)` 语法错误
/// - `InvalidLayout(message)` 布局层的错误（无行列号），供 layout/decode 复用
pub(all) suberror ParseError {
  LexError(Int32, Int32, String)
  SyntaxError(Int32, Int32, String)
  InvalidLayout(String)
}

///|
/// 构造词法错误（行列号 1-based）
pub fn ParseError::at(
  line : Int32,
  column : Int32,
  message : String,
) -> ParseError {
  LexError(line, column, message)
}

///|
/// 构造布局错误（无行列号）
pub fn ParseError::invalid_layout(message : String) -> ParseError {
  InvalidLayout(message)
}

///|
/// 该错误的行号；`InvalidLayout` 无位置概念，返回 0
pub fn ParseError::line(self : ParseError) -> Int32 {
  match self {
    LexError(l, _, _) => l
    SyntaxError(l, _, _) => l
    InvalidLayout(_) => 0
  }
}

///|
/// 该错误的列号（1-based）；`InvalidLayout` 无位置概念，返回 0
pub fn ParseError::column(self : ParseError) -> Int32 {
  match self {
    LexError(_, c, _) => c
    SyntaxError(_, c, _) => c
    InvalidLayout(_) => 0
  }
}

///|
/// 错误正文（不含位置前缀）
pub fn ParseError::message(self : ParseError) -> String {
  match self {
    LexError(_, _, m) => m
    SyntaxError(_, _, m) => m
    InvalidLayout(m) => m
  }
}

///|
/// 可直接打印的错误描述：`行:列: 正文`；`InvalidLayout` 只有正文
pub fn ParseError::to_display(self : ParseError) -> String {
  match self {
    LexError(l, c, m) => "\{l}:\{c}: \{m}"
    SyntaxError(l, c, m) => "\{l}:\{c}: \{m}"
    InvalidLayout(m) => m
  }
}

///|
/// 词法单元类型。
///
/// 注意 `StringLiteral` 是对 API.md 的**追加**（原契约缺少 VALUE 字面量
/// 的承载方式），属于超集，不影响既有变体。
pub(all) enum TokenKind {
  Identifier(String) // CUST-ID（已转大写）
  Level(Int32) // 01, 05, 88
  PicString(String) // PIC 9(8) 里的 9(8)，已剥离 PIC 关键字、已转大写
  PicX // PIC X（不带长度）
  PicN // PIC N（不带长度）
  Number(Int32) // OCCURS 5 里的 5
  StringLiteral(String) // VALUE 'A' 里的 'A'（含引号原样保留）
  LParen
  RParen
  Dot
  Keyword(String) // VALUE REDEFINES OCCURS TIMES COMP COMP-3 USAGE SIGN SEPARATE ...
  Eof
}

///|
/// 带位置信息的词法单元
pub(all) struct Token {
  kind : TokenKind
  line : Int32
  column : Int32
}

///|
/// 便于错误信息与测试断言的 TokenKind 文本形式
pub fn TokenKind::describe(self : TokenKind) -> String {
  match self {
    Identifier(s) => "标识符 '\{s}'"
    Level(n) => "级别号 '\{n}'"
    PicString(s) => "PIC 模式串 '\{s}'"
    PicX => "PIC X"
    PicN => "PIC N"
    Number(n) => "数字 '\{n}'"
    StringLiteral(s) => "字面量 \{s}"
    LParen => "'('"
    RParen => "')'"
    Dot => "'.'"
    Keyword(s) => "关键字 '\{s}'"
    Eof => "文件结束"
  }
}

///|
/// 便于错误信息与测试断言的 Token 文本形式
pub fn Token::describe(self : Token) -> String {
  "\{self.kind.describe()}（第 \{self.line} 行第 \{self.column} 列）"
}

///|
/// COBOL copybook 里出现的关键字（全部大写）。
/// 用 Map 而不是长 match，便于后续扩充且没有分支数上限问题。
let copybook_keywords : Map[String, Bool] = {
  let m : Map[String, Bool] = Map([])
  let words : Array[String] = [
    // PIC 子句
    "PIC", "PICTURE",
    // 数据描述子句
     "VALUE", "VALUES", "REDEFINES", "OCCURS", "TIMES", "TO", "DEPENDING", "ON",
    "USAGE", "IS", "SIGN", "SEPARATE", "LEADING", "TRAILING", "JUSTIFIED", "JUST",
    "SYNC", "SYNCHRONIZED", "EXTERNAL", "GLOBAL", "BLANK", "WHEN", "ZERO",
    // USAGE 取值
     "DISPLAY", "COMP", "COMPUTATIONAL", "COMP-1", "COMPUTATIONAL-1", "COMP-2", "COMPUTATIONAL-2",
    "COMP-3", "COMPUTATIONAL-3", "COMP-4", "COMPUTATIONAL-4", "COMP-5", "COMPUTATIONAL-5",
    "BINARY", "PACKED-DECIMAL", "FLOAT-SHORT", "FLOAT-LONG", "NATIONAL", "INDEX",
    "POINTER",
    // 66 / 88
     "RENAMES", "THRU", "THROUGH", "ALL", "FILLER",
    // VALUE 的特殊字面量
     "SPACE", "SPACES", "ZEROS", "ZEROES", "HIGH-VALUE", "HIGH-VALUES", "LOW-VALUE",
    "LOW-VALUES", "QUOTE", "QUOTES", "NULL", "NULLS",
    // 表定义
     "ASCENDING", "DESCENDING", "KEY", "INDEXED", "BY",
  ]
  for w in words {
    m[w] = true
  }
  m
}

///|
/// 可见字符判定：空格与制表符视为分隔
fn is_blank(c : Char) -> Bool {
  c == ' ' || c == '\t'
}

///|
/// 把错误消息里**回显的用户输入字符**转义成可打印形式（CB-19-3，2026-11-27
/// 审计）。
///
/// ## 为什么需要
///
/// 诊断消息里内插的字符来自**不可信的 copybook 文本**。`PIC X<ESC>(2)` 这类
/// 输入修复前会让 stderr 直接带上 `0x1B`：
///
///     PIC 模式串中出现非法字符 '<ESC>'
///
/// 终端收到 ESC 后把后续字节当转义序列，用户看到的是被吞掉/擦掉的一行；
/// `0x07`（BEL）会响铃，`0x7F`（DEL）会删掉前一个字符。用户既看不到「哪个
/// 字符非法」，日志/CI 输出也被控制序列污染。
///
/// ## 规则
///
/// C0 控制字符（`0x00`-`0x1F`）与 `0x7F` 写成 `\xNN`（两位小写十六进制）；
/// 其余字符原样返回 —— 净化只针对控制字符，既有消息文本不变。
fn escape_control_for_message(c : Char) -> String {
  let code = c.to_int()
  if code < 0x20 || (code >= 0x7F && code <= 0x9F) {
    let digits = [
      "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e",
      "f",
    ]
    let hi = digits[(code >> 4) & 0xF]
    let lo = digits[code & 0xF]
    return "\\x\{hi}\{lo}"
  }
  c.to_string()
}

///|
/// 把整段用户输入里的控制字符（C0/DEL/C1）转义成 `\xNN`，用于错误消息回显。
///
/// review18 F2：JSONL 的重复键 / 未知键 / 非法数值原文会把 ESC 与换行原样
/// 拼进诊断，stderr 因此可被数据注入（伪造第二条 `encode: ...` 行）。
fn escape_control_string_for_message(s : String) -> String {
  let mut has_control = false
  for c in s {
    let code = c.to_int()
    if code < 0x20 || (code >= 0x7F && code <= 0x9F) {
      has_control = true
      break
    }
  }
  if !has_control {
    return s
  }
  let sb = StringBuilder()
  for c in s {
    sb.write_string(escape_control_for_message(c))
  }
  sb.to_string()
}

///|
/// COBOL 名字字符：字母、数字、连字符（COBOL 2014 起允许下划线）
fn is_name_char(c : Char) -> Bool {
  (c >= 'A' && c <= 'Z') ||
  (c >= 'a' && c <= 'z') ||
  (c >= '0' && c <= '9') ||
  c == '-' ||
  c == '_'
}

///|
fn is_digit_char(c : Char) -> Bool {
  c >= '0' && c <= '9'
}

///|
fn is_ascii_letter(c : Char) -> Bool {
  (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
}

///|
/// 按 `\n` / `\r\n` / `\r` 切行，保留空行（行号必须与源文件一致，
/// 否则报错位置会错位）。
///
/// Windows 编辑器存 CRLF、Unix 存 LF、老 Mac 存裸 CR，混合换行也真实存在
/// （多人协作的老仓库）。把三种都当换行处理，而不是只认 `\n` 再补剥 `\r`。
fn split_lines(src : StringView) -> Array[String] {
  let out : Array[String] = []
  let n = src.length()
  let mut cur : Array[Char] = []
  let mut i = 0
  while i < n {
    // **坏槽位不能 unwrap**（2026-11-26 审计，P0）：`@fs.read_file_to_string`
    // 宽松解码 UTF-8，非法字节序列（UTF-16 文件被改名成 .cpy、
    // 「UTF-8 里塞 UTF-16 码元」的孤立代理项 ED A0 80）在 String 里留下
    // 「长度算 1、get_char 返 None」的槽位。旧实现 `.unwrap()` 直接
    // `moonbit_panic`，进程以 0xC0000409 退出 —— 既不是 1（数据错误）
    // 也不是 2（用法错误），脚本只能当成「被系统杀了」，报错里也没有文件名。
    //
    // 换成 U+FFFD 占位：词法层的「无法识别的字符」分支本来就处理它，
    // 于是非法输入走正常的 ParseError（带行号列号）。位置信息不丢，
    // 也不会多出一条崩溃路径。
    let c = match src.get_char(i) {
      Some(ch) => ch
      None => '\u{FFFD}'
    }
    if c == '\n' {
      out.push(String::from_array(cur))
      cur = []
      i = i + 1
    } else if c == '\r' {
      out.push(String::from_array(cur))
      cur = []
      // \r\n 算一个换行
      if i + 1 < n && src[i + 1] == '\n' {
        i = i + 2
      } else {
        i = i + 1
      }
    } else {
      cur.push(c)
      i = i + 1
    }
  }
  out.push(String::from_array(cur))
  out
}

///|
/// 取字符数组的一段构造新 String（避免依赖 Array 切片语法）
fn chars_sub(cs : Array[Char], start : Int32, stop : Int32) -> String {
  let out : Array[Char] = []
  let mut i = start
  while i < stop && i < cs.length() {
    out.push(cs[i])
    i = i + 1
  }
  String::from_array(out)
}

///|
/// 固定格式代码区是否像一条真正的数据描述项：`级别号 空白+ 名字起始字母`。
/// 排除自由格式数值字面量行（`123456 05.` 的 `05.` 没有名字）；
/// `123456 05 NAME.` 这种形状本质上与固定格式不可区分，但更少见。
fn fixed_area_starts_with_level(
  cs : Array[Char],
  from : Int32,
  hi : Int32,
) -> Bool {
  let start = first_non_blank(cs, from)
  if start >= hi || !is_digit_char(cs[start]) {
    return false
  }
  let mut i = start
  while i < hi && is_digit_char(cs[i]) && i - start < 3 {
    i = i + 1
  }
  let dlen = i - start
  if dlen < 1 || dlen > 2 || i >= hi || !is_blank(cs[i]) {
    return false
  }
  let mut k = i
  while k < hi && is_blank(cs[k]) {
    k = k + 1
  }
  if k >= hi {
    return false
  }
  let c = cs[k]
  if !((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) {
    return false
  }
  let mut n = 0
  let mut j = start
  while j < i {
    n = n * 10 + (cs[j].to_int() - '0'.to_int())
    j = j + 1
  }
  is_level_number(n)
}

///|
/// 整文件判定：前 6 列全是数字的行存在 → 定长格式。
///
/// **追加判定**（RJ-2，2026-11-06 组委会验收意见）：存在「1-6 列全空白、
/// 第 7 列是 `-`」的行 → 也按定长格式。无序号固定格式（IBM 手写、教学
/// 样例的常见形态）与自由格式在 1-6 列上**不可区分**（都是空白/空），
/// 旧判定对它返回 false，于是列 7 的续行符被自由格式分支当成
/// 「行首 `-`」直接报错 —— 续行能力对最需要它的文件形态失效。
/// 而「列 7 恰好是 `-`」在自由格式里没有合法含义（自由格式的连字符只
/// 出现在标识符中间，不会顶在第七列的行首），它是定长格式的**强信号**，
/// 拿它补判不会误伤自由格式。
/// 追加判定的细节记录（CB-4）：文件是否**只靠**「列 7 '-'」翻成定长
/// （无任何序号行），以及命中的物理行号 —— 用于在次生报错里提示判定
/// 原因。`fixed_has_sequence = false && fixed_dash_line = Some(n)` 表示
/// 翻转唯一依据是第 n 行的 '-'，此时自由格式长行被列 72 截断的次生
/// 错误（如「字符串字面量缺少结束引号」）极易误导排查方向。
fn detect_fixed_format_ex(lines : Array[String]) -> (Bool, Bool, Int32?) {
  let mut dash_line : Int32? = None
  for i, line in lines {
    let cs = line.to_array()
    if cs.length() >= 6 {
      let mut all_digits = true
      let mut i2 = 0
      while i2 < 6 {
        if !is_digit_char(cs[i2]) {
          all_digits = false
          i2 = 6
        } else {
          i2 = i2 + 1
        }
      }
      if all_digits && cs.length() >= 7 {
        // 只有非空白的第 7 列指示符（续行/注释/调试）才可作为主判定的强
        // 定长信号。空白指示符 + 代码区可能只是自由格式数值字面量
        // （`123456 05.` 等）；真正的定长副本走自由格式失败后的
        // numbered_fixed_plausible 兜底。
        let ind = cs[6]
        if ind == '-' || ind == '*' || ind == '/' || ind == 'D' || ind == 'd' {
          return (true, true, None)
        }
        if is_blank(ind) && fixed_area_starts_with_level(cs, 7, cs.length()) {
          return (true, true, None)
        }
      }
    }
    // 无序号定长格式的续行信号：1-6 列全空白 + 第 7 列是 `-`
    if cs.length() >= 7 && cs[6] == '-' {
      let mut all_blank = true
      let mut i2 = 0
      while i2 < 6 {
        if !is_blank(cs[i2]) {
          all_blank = false
          i2 = 6
        } else {
          i2 = i2 + 1
        }
      }
      if all_blank && dash_line is None {
        dash_line = Some(i + 1)
      }
    }
  }
  match dash_line {
    Some(_) => (true, false, dash_line)
    None => (false, false, None)
  }
}

///|
/// 当前位置是否是「后面跟空白/行尾」的 separator comma / semicolon。
/// PIC 扫描等按空白切词的循环也要在它前面停下（review19）。
fn separator_at(cs : Array[Char], i : Int32, hi : Int32) -> Bool {
  (cs[i] == ',' || cs[i] == ';') && (i + 1 >= hi || is_blank(cs[i + 1]))
}

///|
/// 从 `from` 开始找第一个非空白字符的下标
fn first_non_blank(cs : Array[Char], from : Int32) -> Int32 {
  let mut i = from
  while i < cs.length() && is_blank(cs[i]) {
    i = i + 1
  }
  i
}

///|
/// 逻辑行：物理行按列切出代码区、并按续行规则拼接之后的结果。
///
/// `base_col` 是 `text` 第 0 个字符对应的 1-based 源列号（固定格式的代码区
/// 从列 8 开始 → base_col = 7；自由格式从列 1 开始 → 0），保证既有报错的
/// 行列号不变。续行拼进来的内容列号按拼接后的位置递增（合成列号），
/// 因为它在源码里位于另一行 —— 报错会指到被续接的那一行。
priv struct CodeLine {
  line_no : Int32
  text : String
  base_col : Int32
}

///|
/// 代码区尾部：去掉尾部空白（空格/TAB）。
///
/// 续接时行尾空白会把 80 列填充的空格拼进 `VALUE` 字面量，所以每段都按
/// 「两端去空白」参与拼接。普通语句尾部本来就没有 token，去掉不影响词法。
fn trim_end_blank(cs : Array[Char], start : Int32, stop : Int32) -> Int32 {
  let mut end = stop
  while end > start && is_blank(cs[end - 1]) {
    end = end - 1
  }
  end
}

///|
/// 把物理行切成逻辑行（CB-4 的续行实现）。
///
/// 列 7 是 `-` 的行是**续行**：它的代码区（列 8..72）接到上一条逻辑行后面，
/// 再统一做词法。这样长 `PIC` / `VALUE` 可以跨行书写：
///
/// ```
/// 000200    05 A PIC X(10) VALUE 'ABC
/// 000300-        DEF'.
/// ```
///
/// 拼接规则：续接段先去掉两端空白再直接相接，于是 `'ABC` + `DEF'` 得到
/// `'ABCDEF'`、`X(` + `5)` 得到 `X(5)`。这是对 COBOL「续行从区 B 起、
/// 字面量要重开引号」的宽松简化：不需要重开引号，也不需要恰好从列 12 开始。
///
/// 边界：
///   - 自由格式**没有**续行符：行首 `-` 明确报错（不静默当标识符/跳过）；
///   - 列 7 的 `-` 前面没有可续接的逻辑行 → 报错（否则内容会凭空消失）；
///   - 注释行与空行结束当前逻辑行（注释不能夹在续行中间）；
///   - 行尾空白先剥掉，避免把 80 列填充的空格拼进字面量。
fn collect_code_lines(
  lines : Array[String],
  fixed : Bool,
) -> Array[CodeLine] raise ParseError {
  let out : Array[CodeLine] = []
  // 累积中的逻辑行（acc 为空表示没有 pending）
  let mut acc : Array[Char] = []
  let mut acc_line = 0
  let mut acc_base = 0
  let mut pending = false
  for idx, raw in lines {
    let line_no = idx + 1
    let cs = raw.to_array()
    let len = cs.length()
    let mut lo = 0
    let mut hi = len
    let mut is_comment = false
    let mut continuation = false
    if fixed {
      if len > 6 &&
        (cs[6] == '*' || cs[6] == '/' || cs[6] == 'D' || cs[6] == 'd') {
        // 列 7 的 D/d 是调试行指示符。本工具不解析 SOURCE-COMPUTER /
        // WITH DEBUGGING MODE，按 IBM 默认（NODEBUG）把调试行整行当注释，
        // 否则调试行里的字段会被静默编进布局（review19）。
        is_comment = true
      } else {
        if len > 6 && cs[6] == '-' {
          continuation = true
        }
        lo = 7
        if hi > 72 {
          hi = 72
        }
      }
    }
    // 代码区为空 / 注释行 → 结束当前逻辑行
    let mut empty = is_comment || lo >= hi
    if !empty {
      let fnb = first_non_blank(cs, lo)
      if fnb >= hi {
        empty = true
      } else if cs[fnb] == '*' {
        // 通用注释：代码区第一个非空白字符是 `*`
        empty = true
      } else if !fixed && cs[fnb] == '-' {
        // 自由格式没有续行符。静默跳过会让内容凭空消失，明确报错。
        //
        // **但 `-` 后面紧跟数字时它不是续行标记，而是负数 VALUE 字面量**
        // （第十四轮评审 P3）。`VALUE` 的负数/正数字面量是合法 COBOL，
        // 断行只是排版：
        //
        //     01 R.
        //         05 A PIC S9(3) VALUE
        //             -5.
        //
        // 旧实现无条件报「续行符 '-' 只在固定格式的列 7 有效」，一份完全
        // 合法的 copybook 读不了（reject-valid）。判据收窄到「`-` 后面
        // 仍是数字」→ 交回下面的字面量词法（`-5` / `-0.01`）；
        // `- `（后面是空格或行尾）仍按续行标记报错 —— 行首孤立的 `-` 在
        // 自由格式里没有任何合法含义。
        let signed_literal = fnb + 1 < hi &&
          (
            is_digit_char(cs[fnb + 1]) ||
            (cs[fnb + 1] == '.' && fnb + 2 < hi && is_digit_char(cs[fnb + 2]))
          )
        if !signed_literal {
          raise LexError(
            line_no,
            fnb + 1,
            "续行符 '-' 只在固定格式的列 7 有效（本文件按自由格式解析）；自由格式请把续接内容写在同一行",
          )
        }
      }
    }
    if empty {
      if pending {
        out.push({
          line_no: acc_line,
          text: String::from_array(acc),
          base_col: acc_base,
        })
        acc = []
        pending = false
      }
      continue
    }
    // 续行从第一个非空白字符开始（列 8 之后的前导空格不进字面量）；
    // 首行保持 lo 不变，报错列号才是真实源码列。
    let start = if continuation { first_non_blank(cs, lo) } else { lo }
    let stop = trim_end_blank(cs, start, hi)
    if stop <= start {
      // 整段空白（例如只写了续行符）—— 不改变当前逻辑行
      continue
    }
    if continuation {
      if !pending {
        raise LexError(
          line_no, 7, "续行符 '-' 前面没有可续接的逻辑行",
        )
      }
      // **拼接 = 直接相接，不补空格**（RJ-2b，2026-11-06 组委会验收意见；
      // 撤销 P2-3 的「词间断行补空格」）。
      //
      // IBM 标准：列 7 的 `-` 表示「把本行区 B 的内容**无空格地**接到上一条
      // 逻辑行尾」——这是分裂词续行（`CUST` + `OUNTER` → `CUSTOMER`）的
      // **唯一**实现手段，`PIC 9(3)` 断成 `PIC 9(3` + `V99` 也靠它。P2-3
      // 加的「字母×字母补空格」把这个语义破坏了：
      //   `05 CUST` + `-    OUNTER PIC 9(3).` 被拆成 `CUST OUNTER` 两个词，
      //   报「数据项 'CUST' 的子句里出现意料之外的 标识符 'OUNTER'」——
      //   组委会验收正是栽在这里。
      //
      // P2-3 想防的「`PIC` + `X(10)` 粘成 `PICX`」在 IBM 语义下**本来就
      // 应该粘**（那确实是用户的断行错误，粘出来的报错才指向真问题——
      // 断行位置），补空格把错误输入洗成了另一个错误。
      //
      // 字面量内拼接（`'ABC` + `DEF'` → `'ABCDEF'`）与零相接行为与此一致，
      // continuation_test 锁定的既有契约全部不变。
      for i = start; i < stop; i = i + 1 {
        acc.push(cs[i])
      }
    } else {
      if pending {
        out.push({
          line_no: acc_line,
          text: String::from_array(acc),
          base_col: acc_base,
        })
      }
      acc = []
      acc_line = line_no
      acc_base = if fixed { 7 } else { 0 }
      for i = start; i < stop; i = i + 1 {
        acc.push(cs[i])
      }
      pending = true
    }
  }
  if pending {
    out.push({
      line_no: acc_line,
      text: String::from_array(acc),
      base_col: acc_base,
    })
  }
  out
}

///|
/// 判断某个字符是否允许出现在 PIC 模式串里。
///
/// 覆盖：数字位 `9`/`Z`/`*`、字符位 `X`/`A`、国家字符 `N`、
/// 符号 `S`（前导/尾随）、隐含小数点 `V`、缩放位 `P`、
/// 编辑字符 `,` `.` `$` `+` `-` `/` `B` `0`、以及 `CR`/`DB` 的首字母 `C`/`D`、
/// 以及括号。
fn is_pic_char(c : Char) -> Bool {
  match c {
    '9'
    | '0'
    | '1'
    | '2'
    | '3'
    | '4'
    | '5'
    | '6'
    | '7'
    | '8'
    | 'X'
    | 'A'
    | 'N'
    | 'S'
    | 'V'
    | 'P'
    | 'Z'
    | '*'
    | 'B'
    | 'C'
    | 'D'
    | 'R'
    | 'E'
    | 'G'
    | '$'
    | '+'
    | '-'
    | ','
    | '.'
    | '/'
    | '('
    | ')' => true
    _ => false
  }
}

///|
/// PIC 模式串续接段的判定：`V99`、`V9(3)`、`P(2)`
/// 用于处理 `PIC S9(7) V99` 这种在模式中间带空格的写法。
fn is_pic_continuation(run : Array[Char]) -> Bool {
  if run.length() == 0 {
    return false
  }
  let head = run[0]
  if head != 'V' && head != 'P' {
    return false
  }
  if run.length() == 1 {
    return true
  }
  let mut i = 1
  while i < run.length() {
    let c = run[i]
    if !(is_digit_char(c) || c == 'P' || c == '(' || c == ')') {
      return false
    }
    i = i + 1
  }
  true
}

///|
/// 给任意 Lex / Syntax 错误附加「本文件被判定为定长格式的原因」（CB-B8）。
///
/// CB-4 只把判定原因写进**一条**错误路径（`tokenize` 里「字符串字面量缺少
/// 结束引号」）。实测 `_probe/p16_flip.cpy` 走的是完全不同的路径：
///
///     01 R.
///       05 A PIC S9(4)V99 VALUE
///           -123.45.        <- 6 空格 + '-'，命中追加判定
///
/// 整文件翻成定长后每行前 7 列被切掉，级别号消失，parser 报
/// `2:8: 期望数据描述项（以级别号开头），得到 关键字 'PIC'` —— 既没指向
/// 真正的第 3 行，也没说「格式被判成定长」这个根因。
///
/// 修法不是收窄翻转信号（那会回退 RJ-2 的无序号续行能力，`continuation_test`
/// 与 `format_detect_guard_test` 都锁定了它），而是把判定原因**统一附注**到
/// 所有会因翻转而失真的错误上。`InvalidLayout` 是布局层错误、与格式判定
/// 无关，不附注。
fn note_format_flip(
  err : ParseError,
  fixed : Bool,
  has_sequence : Bool,
  dash_line : Int32?,
) -> ParseError {
  // 只在本文件**仅凭**「列 7 '-'」翻转时附注：有真实序号区的定长文件
  // 是用户明确声明的格式，语法错误不该被疑似格式问题带偏。
  if fixed && !has_sequence && dash_line is Some(ln) {
    let note = "（本文件因第 \{ln} 行列 7 为 '-' 被判定为定长格式：每行前 7 列被当作序号区/指示符丢弃、长行在列 72 被截断；若这是自由格式文件，请改掉第 \{ln} 行或给文件加序号）"
    match err {
      LexError(l, c, m) => LexError(l, c, m + note)
      SyntaxError(l, c, m) => SyntaxError(l, c, m + note)
      InvalidLayout(m) => InvalidLayout(m)
    }
  } else {
    err
  }
}

///|
/// 词法分析主入口。
///
/// 返回的 token 数组**总是**以 `Eof` 结尾（不抛异常时）。
/// 出错时抛 `ParseError::LexError(line, column, message)`。
///
/// 先由 `collect_code_lines` 把物理行切成逻辑行（固定格式：列 7 指示符、
/// 列 73-80 忽略、列 7 `-` 续行；自由格式：整行都是代码区），再逐逻辑行
/// 扫描。续行内容按拼接后的位置递增列号，报错指到被续接的那一行。
///
/// 格式判定只做一次，判定结果供 `note_format_flip` 给错误附加根因说明
/// （CB-B8）—— 所以真正的扫描在 `tokenize_lines` 里。
pub fn tokenize(source : StringView) -> Array[Token] raise ParseError {
  // 剥掉 UTF-8 BOM（U+FEFF）。Windows 上的编辑器/PowerShell 重定向经常
  // 把它写进文件头，词法层不处理的话整份 copybook 直接报「无法识别的字符」。
  let src = if source.length() > 0 && source[0] == 0xFEFF {
    source[1:]
  } else {
    source
  }
  let lines = split_lines(src)
  let (fixed, has_sequence, dash_line) = detect_fixed_format_ex(lines)
  try tokenize_lines(lines, fixed) catch {
    e => raise note_format_flip(e, fixed, has_sequence, dash_line)
  } noraise {
    toks => toks
  }
}

///|
/// 剥 BOM + 切行（`tokenize` 与其格式可指定版本共用）。
fn source_lines(source : StringView) -> Array[String] {
  let src = if source.length() > 0 && source[0] == 0xFEFF {
    source[1:]
  } else {
    source
  }
  split_lines(src)
}

///|
/// 按**指定**格式词法分析。
///
/// 供解析层在「自由格式解析失败、但文件形态像无序号定长」时做第二次尝试
/// （2026-12-13 第十一轮评审）。公开的 `tokenize` 仍只做一次静态判定 ——
/// 这条入口改变的是「谁来选格式」，不是格式判定规则本身。
fn tokenize_with_format(
  source : StringView,
  fixed : Bool,
) -> Array[Token] raise ParseError {
  tokenize_lines(source_lines(source), fixed)
}

///|
/// 主判定的结果：这份文件是否被 `detect_fixed_format_ex` 判成定长格式。
fn primary_format_is_fixed(source : StringView) -> Bool {
  let (fixed, _, _) = detect_fixed_format_ex(source_lines(source))
  fixed
}

///|
/// 源文本版本：这份文件是否**看起来**是一份「无序号定长」copybook。
///
/// 只在自由格式解析**已经失败**之后调用（见 `parse_copybook`），用来决定要不要
/// 再按定长读一次。判据刻意收窄到四条**全部满足**，因为误判的代价是把自由格式
/// 长行静默截断在列 72：
///
/// 1. 每一非空行 1-6 列全空白（有序号区就不是「无序号」形态）；
/// 2. 每一非空行第 7 列是定长格式的合法指示符（空白 / `-` / `*` / `/` / `D`）；
/// 3. 8-72 列里确实有代码（不是整份空文件）；
/// 4. **至少一行**超过 72 列，且这些行 73 列之后**只有数字或空白** —— 典型
///    的标识区（`000100`）。带字母/引号的 73+ 列几乎一定是被当成「标识区」
///    的自由格式代码，不许翻。
fn unnumbered_fixed_plausible(source : StringView) -> Bool {
  let lines = source_lines(source)
  let mut saw_code = false
  let mut saw_ident = false
  for line in lines {
    let cs = line.to_array()
    let n = cs.length()
    // 空行 / 全空白行：中性，不参与判据
    if trim_end_blank(cs, 0, n) == 0 {
      continue
    }
    // 1. 1-6 列必须全空白
    let mut i = 0
    while i < 6 && i < n {
      if !is_blank(cs[i]) {
        return false
      }
      i = i + 1
    }
    // 2. 第 7 列必须是定长格式合法指示符
    if n >= 7 {
      let ind = cs[6]
      if !(is_blank(ind) ||
        ind == '-' ||
        ind == '*' ||
        ind == '/' ||
        ind == 'D' ||
        ind == 'd') {
        return false
      }
    }
    // 3. 8-72 列有代码
    if first_non_blank(cs, 7) < n {
      saw_code = true
    }
    // 4. 超过 72 列的行：73 列起只能是数字或空白
    if n > 72 {
      let mut k = 72
      while k < n {
        let c = cs[k]
        if !(is_digit_char(c) || is_blank(c)) {
          return false
        }
        k = k + 1
      }
      saw_ident = true
    }
    // 5. 定长格式的标识区是**列 73-80**；第 81 列起还有内容说明这不是标识区，
    //    而是被误当成标识区的长行（例如一个跨过列 72 的超长数字字面量）。
    if n > 80 {
      let mut k = 80
      while k < n {
        if !is_blank(cs[k]) {
          return false
        }
        k = k + 1
      }
    }
  }
  saw_code && saw_ident
}

///|
/// 当前数字是否处在 VALUE / VALUES 字面量位置（允许中间夹 `IS` / `ALL`
/// 以及 88 条件名列表里的其它字面量 / `THRU`）。
///
/// 第十二轮评审 P1：`VALUE 1000000000` / `88 C VALUE 1234567890` 的整数
/// 字面量有 10 位，而 `parse_digits` 的 9 位上限本来是给 OCCURS 计数 /
/// 级别号 / PIC 重复次数用的。带符号分支与小数分支都把原文装进
/// `StringLiteral` 绕开了那个上限，漏的只有无符号整数这一支。
///
/// 这里只对 VALUE 上下文放行：`OCCURS 99999999999` 仍然走 `parse_digits`
/// 报「超出 Int32 范围」（review_test 的 R7/R8 锁着），不会因为 VALUE
/// 的修复而被放宽。向后跳过 Number / Level / StringLiteral 是为了让
/// `88 X VALUE 1 2000000000` 这种多值列表里的每个整数都按字面量处理。
fn value_literal_context(toks : Array[Token]) -> Bool {
  let mut k = toks.length() - 1
  while k >= 0 {
    match toks[k].kind {
      Keyword("IS")
      | Keyword("ALL")
      | Keyword("THRU")
      | Keyword("THROUGH")
      | Keyword("SPACE")
      | Keyword("SPACES")
      | Keyword("ZERO")
      | Keyword("ZEROS")
      | Keyword("ZEROES")
      | Keyword("HIGH-VALUE")
      | Keyword("HIGH-VALUES")
      | Keyword("LOW-VALUE")
      | Keyword("LOW-VALUES")
      | Keyword("QUOTE")
      | Keyword("QUOTES")
      | Keyword("NULL")
      | Keyword("NULLS") => k = k - 1
      Number(_) | Level(_) | StringLiteral(_) => k = k - 1
      Keyword("VALUE") | Keyword("VALUES") => return true
      _ => return false
    }
  }
  false
}

///|
/// 列 7 的合法固定格式指示符（空白 / `-` / `*` / `/` / `D`）。
fn is_fixed_indicator_char(c : Char) -> Bool {
  is_blank(c) || c == '-' || c == '*' || c == '/' || c == 'D' || c == 'd'
}

///|
/// 5 位 / 右对齐序号区的定长候选（第十二轮评审 P3）。
///
/// 静态判定 `detect_fixed_format_ex` 只认「前 6 列全数字」的序号区，
/// 于是 `00100 `（5 位 + 列 6 空白）与 `  0100`（右对齐 4 位）都不满足，
/// 整份文件先按自由格式解析，报「期望级别号，得到数字 '100'」。
///
/// 本函数只在**自由格式解析已失败**后作为兜底判据使用，条件与
/// `unnumbered_fixed_plausible` 同源的防误翻边界：
///   - 每非空行 1-6 列只含空格或数字（序号区样式），且至少一行真有数字；
///   - 第 7 列是合法定长指示符；
///   - 8-72 列确实有代码；
///   - 超过 72 列的行，73 列起只能是数字或空白（标识区）；81 列起必须空白。
///
/// 任一不满足就拒绝翻转 —— 自由格式的缩进代码（1-6 列会有字母）与
/// 73 列后带字母的长行都不会被误判。
fn numbered_fixed_plausible(source : StringView) -> Bool {
  let lines = source_lines(source)
  let mut saw_seq = false
  let mut saw_code = false
  for line in lines {
    let cs = line.to_array()
    let n = cs.length()
    if trim_end_blank(cs, 0, n) == 0 {
      continue
    }
    let mut i = 0
    while i < 6 && i < n {
      let c = cs[i]
      if !(is_blank(c) || is_digit_char(c)) {
        return false
      }
      if is_digit_char(c) {
        saw_seq = true
      }
      i = i + 1
    }
    if n < 7 {
      // 只有序号区、没有代码的物理行（定长格式里合法的空行）：
      // 前 6 列已确认只含空格/数字，直接跳过。
      continue
    }
    if !is_fixed_indicator_char(cs[6]) {
      return false
    }
    if first_non_blank(cs, 7) < n {
      saw_code = true
    }
    if n > 72 {
      let mut k = 72
      while k < n {
        if !(is_digit_char(cs[k]) || is_blank(cs[k])) {
          return false
        }
        k = k + 1
      }
    }
    if n > 80 {
      let mut k = 80
      while k < n {
        if !is_blank(cs[k]) {
          return false
        }
        k = k + 1
      }
    }
  }
  saw_seq && saw_code
}

///|
/// 无序号 + 列 7 `/` 注释的定长候选（第十二轮评审 P3）。
///
/// `unnumbered_fixed_plausible` 的第 4 条要求「至少一行 >72 列且有
/// 数字标识区」，但教学样例里的 `/ PAGE` 翻页注释文件往往没有标识区：
///
///          / PAGE
///          01 R.
///             05 A PIC X(3).
///
/// 自由格式下第一行的 `/` 报「无法识别的字符 '/'」（列 7）；按定长读则
/// 是合法注释。本判据要求至少一行第 7 列是 `/`、8-72 列有代码，且同样
/// 检查 73+ 列防误翻（字母不许当标识区）。
fn slash_comment_fixed_plausible(source : StringView) -> Bool {
  let lines = source_lines(source)
  let mut saw_slash = false
  let mut saw_code = false
  for line in lines {
    let cs = line.to_array()
    let n = cs.length()
    if trim_end_blank(cs, 0, n) == 0 {
      continue
    }
    let mut i = 0
    while i < 6 && i < n {
      if !(is_blank(cs[i]) || is_digit_char(cs[i])) {
        return false
      }
      i = i + 1
    }
    if n >= 7 && cs[6] == '/' {
      saw_slash = true
    }
    if first_non_blank(cs, 7) < n {
      saw_code = true
    }
    if n > 72 {
      let mut k = 72
      while k < n {
        if !(is_digit_char(cs[k]) || is_blank(cs[k])) {
          return false
        }
        k = k + 1
      }
    }
    if n > 80 {
      let mut k = 80
      while k < n {
        if !is_blank(cs[k]) {
          return false
        }
        k = k + 1
      }
    }
  }
  saw_slash && saw_code
}

///|
/// 自由格式解析失败后，判定是否值得按定长再读一次（第十二轮评审 P3）。
///
/// 第十一轮的兜底只覆盖「无序号 + 73-80 标识区」。本轮补两类：
///   - 错误是「期望级别号，得到数字 N」，且文件形如 5 位 / 右对齐序号区；
///   - 错误是列 7 的 `/`（定长格式的合法注释指示符），且文件形如
///     无序号 + `/` 注释行。
///
/// 其它错误一律不翻转：报错质量优先，不能因为「猜格式」把自由格式的
/// 真实语法错误替换成一个被截断的假布局。
fn fixed_fallback_candidate(source : StringView, err : ParseError) -> Bool {
  if unnumbered_fixed_plausible(source) {
    return true
  }
  match err {
    SyntaxError(_, _, message) =>
      if message.has_prefix("期望级别号，得到数字") {
        numbered_fixed_plausible(source)
      } else {
        false
      }
    LexError(_, column, message) =>
      if column == 7 && message.contains("无法识别的字符 '/'") {
        slash_comment_fixed_plausible(source)
      } else {
        false
      }
    InvalidLayout(_) => false
  }
}

///|
/// 真正的逐行扫描（格式判定由 `tokenize` 决定后传入）。
fn tokenize_lines(
  lines : Array[String],
  fixed : Bool,
) -> Array[Token] raise ParseError {
  let code_lines = collect_code_lines(lines, fixed)
  let toks : Array[Token] = []
  // 语句起点标记：只有这里的 1-2 位数字才当级别号
  let mut stmt_start = true
  let mut last_line = 1
  let mut last_col = 1

  for code in code_lines {
    let line_no = code.line_no
    let cs = code.text.to_array()
    let hi = cs.length()
    let base_col = code.base_col
    if hi == 0 {
      continue
    }

    // ----- 逐字符扫描 -----
    let mut i = 0
    while i < hi {
      let c = cs[i]
      let col = base_col + i + 1

      if is_blank(c) {
        i = i + 1
        continue
      }

      // 分隔符逗号 / 分号（IBM《Rules for separators》：separator comma /
      // semicolon 等价于 separator space）。只在后面是空白或行尾时跳过；
      // 紧跟非空白不是合法 separator，保持原判据报无法识别的字符。
      // 字符串字面量、PIC 模式串由各自的分支先处理（review19）。
      if (c == ',' || c == ';') && (i + 1 >= hi || is_blank(cs[i + 1])) {
        i = i + 1
        continue
      }

      // 句点：语句终止
      if c == '.' {
        // 以小数点开头的无符号数字字面量（`.5`、`-.5`）：COBOL 的语句
        // 终止符 `.` 后面必须是空白或行尾，所以「点后紧跟数字」只可能是
        // 小数点。旧实现把 `.` 无条件发成 Dot，`VALUE .5` 被当成空 VALUE
        // 后接语句终止，解析期报「VALUE 后面期望字面量」（review18 P3）。
        if i + 1 < hi && is_digit_char(cs[i + 1]) {
          let mut j = i + 1
          while j < hi && is_digit_char(cs[j]) {
            j = j + 1
          }
          toks.push({
            kind: StringLiteral(chars_sub(cs, i, j)),
            line: line_no,
            column: col,
          })
          stmt_start = false
          i = j
          last_line = line_no
          last_col = col
          continue
        }
        toks.push({ kind: Dot, line: line_no, column: col, })
        stmt_start = true
        i = i + 1
        last_line = line_no
        last_col = col
        continue
      }

      if c == '(' {
        toks.push({ kind: LParen, line: line_no, column: col, })
        stmt_start = false
        i = i + 1
        last_line = line_no
        last_col = col
        continue
      }

      if c == ')' {
        toks.push({ kind: RParen, line: line_no, column: col, })
        stmt_start = false
        i = i + 1
        last_line = line_no
        last_col = col
        continue
      }

      // 引号字面量：'A' / "A" / 'O''Brien'（双写引号转义）
      if c == '\'' || c == '"' {
        let quote = c
        let raw_chars : Array[Char] = [quote]
        let mut j = i + 1
        let mut closed = false
        while j < hi {
          let d = cs[j]
          if d == quote {
            raw_chars.push(d)
            if j + 1 < hi && cs[j + 1] == quote {
              // 双写 = 转义的引号本身
              raw_chars.push(quote)
              j = j + 2
            } else {
              j = j + 1
              closed = true
              j = j
              break
            }
          } else {
            raw_chars.push(d)
            j = j + 1
          }
        }
        if !closed {
          // CB-4 曾在这里内联拼「定长判定」说明；CB-B8 改为由
          // `note_format_flip` 在 `tokenize` 外层**对所有** Lex/SyntaxError
          // 统一附注（本路径也要覆盖，否则同一条根因在两处维护、措辞会漂）。
          raise LexError(
            line_no,
            col,
            "字符串字面量缺少结束引号 \{quote}",
          )
        }
        toks.push({
          kind: StringLiteral(String::from_array(raw_chars)),
          line: line_no,
          column: col,
        })
        stmt_start = false
        i = j
        last_line = line_no
        last_col = col
        continue
      }

      // 带符号数字字面量（VALUE -1 / +1 / -0.01 等，2026-12-10 修正）。
      // 旧实现把 '-' / '+' 当「无法识别的字符」：`VALUE -1` 整份 copybook
      // 直接报词法错。这里把「符号 + 数字[.数字]」收成一个字面量 token
      // （用 StringLiteral 承载原文，parse_value_literal / 88 条件值都接受它）。
      if (c == '-' || c == '+') &&
        i + 1 < hi &&
        (
          is_digit_char(cs[i + 1]) ||
          (cs[i + 1] == '.' && i + 2 < hi && is_digit_char(cs[i + 2]))
        ) {
        let mut j = i + 1
        if cs[j] == '.' {
          j = j + 1
          while j < hi && is_digit_char(cs[j]) {
            j = j + 1
          }
        } else {
          while j < hi && is_digit_char(cs[j]) {
            j = j + 1
          }
          if j + 1 < hi && cs[j] == '.' && is_digit_char(cs[j + 1]) {
            j = j + 1
            while j < hi && is_digit_char(cs[j]) {
              j = j + 1
            }
          }
        }
        toks.push({
          kind: StringLiteral(chars_sub(cs, i, j)),
          line: line_no,
          column: col,
        })
        stmt_start = false
        i = j
        last_line = line_no
        last_col = col
        continue
      }

      // 数字：语句起点处 1-2 位且属合法级别 → Level，否则 Number。
      //
      // **紧跟数字的 `.` 且其后还是数字 = 小数点**（2026-12-12 第十轮评审）。
      // COBOL 的语句终止符 `.` 后面必须是空白或行尾，所以 `1.01` 在词法上只有
      // 一个合法读法。旧实现不认这条路，于是：
      //   - `VALUE 0.00`（金额默认值最常见的写法）在 `.` 处收尾，`00` 被当
      //     语句起点的级别号 → 整份 copybook 报「期望级别号，得到数字 '0'」；
      //   - `VALUE 1.01` 更糟：`1` 收尾、`.01` 被当 `01` 级 → 后续字段落进
      //     另一个 01 的隐式重定义里，`layout` 静默报出错误的 LENGTH（4 而非 7）
      //     与偏移（`B` 变成覆盖 `A` 的 `FILLER.B@0`），exit 0、零提示。
      // 带符号分支（下面的 `-1.5`）早就吃了小数点，漏的只有无符号这一支。
      if is_digit_char(c) {
        let mut j = i
        while j < hi && is_digit_char(cs[j]) {
          j = j + 1
        }
        if j + 1 < hi && cs[j] == '.' && is_digit_char(cs[j + 1]) {
          let mut k = j + 1
          while k < hi && is_digit_char(cs[k]) {
            k = k + 1
          }
          // 用 StringLiteral 承载原文，与带符号分支同一形态：
          // `parse_value_literal` / 88 条件值都接受它，值不做数值化，
          // 因此小数位的精度在词法层不可能被丢掉。
          toks.push({
            kind: StringLiteral(chars_sub(cs, i, k)),
            line: line_no,
            column: col,
          })
          stmt_start = false
          i = k
          last_line = line_no
          last_col = col
          continue
        }
        let text = chars_sub(cs, i, j)
        // VALUE / 88 条件值的纯整数字面量按 COBOL 数值字面量承载：
        // 超过 9 位也不受 parse_digits 的计数上限约束，原文进
        // StringLiteral（与带符号分支、小数分支同形）。`OCCURS` 等
        // 非 VALUE 位置的长数字仍由 parse_digits 报错。
        if j - i > 9 && value_literal_context(toks) {
          toks.push({ kind: StringLiteral(text), line: line_no, column: col, })
          stmt_start = false
          i = j
          last_line = line_no
          last_col = col
          continue
        }
        let n = parse_digits(text, line_no, col)
        let is_level = stmt_start && is_level_number(n) && j - i <= 2
        if is_level {
          toks.push({ kind: Level(n), line: line_no, column: col, })
        } else {
          toks.push({ kind: Number(n), line: line_no, column: col, })
        }
        stmt_start = false
        i = j
        last_line = line_no
        last_col = col
        continue
      }

      // 标识符 / 关键字 / PIC
      if is_ascii_letter(c) {
        let mut j = i
        while j < hi && is_name_char(cs[j]) {
          j = j + 1
        }
        let word = chars_sub(cs, i, j).to_upper()
        // COBOL 名字不能以连字符结尾
        if word.length() > 0 {
          match word.get_char(word.length() - 1) {
            Some(last) =>
              if last == '-' {
                raise LexError(
                  line_no,
                  col,
                  "标识符 '\{word}' 不能以连字符结尾",
                )
              }
            None => ()
          }
        }
        if word == "PIC" || word == "PICTURE" {
          toks.push({ kind: Keyword("PIC"), line: line_no, column: col, })
          stmt_start = false
          // 扫描 PIC 模式串
          let (pat, next, pat_col) = scan_pic(cs, j, hi, line_no, col, base_col)
          if pat.length() == 0 {
            raise LexError(line_no, pat_col, "PIC 子句缺少模式串")
          }
          let kind = if pat == "X" {
            PicX
          } else if pat == "N" {
            PicN
          } else {
            PicString(pat)
          }
          toks.push({ kind, line: line_no, column: pat_col, })
          i = next
          last_line = line_no
          last_col = pat_col
          continue
        }
        match copybook_keywords.get(word) {
          Some(_) =>
            toks.push({ kind: Keyword(word), line: line_no, column: col, })
          None =>
            toks.push({ kind: Identifier(word), line: line_no, column: col, })
        }
        stmt_start = false
        i = j
        last_line = line_no
        last_col = col
        continue
      }

      // 其它字符（如 `,` `;` 在语句层面出现）→ 明确报错，不静默跳过
      raise LexError(
        line_no,
        col,
        "无法识别的字符 '\{escape_control_for_message(c)}'",
      )
    }
  }

  toks.push({ kind: Eof, line: last_line, column: last_col, })
  toks
}

///|
/// 纯数字文本转 Int，带溢出防护。
///
/// 照抄 parser 侧 digits_to_int 的限长：超过 9 位（Int32 十进制安全
/// 上限 2,147,483,647）报 LexError —— `OCCURS 99999999999` 这类输入
/// 曾经静默回绕成一个看似正常的值，进入布局层后产生完全错误的
/// 偏移。9 位上限已覆盖一切合法用途（OCCURS/级别号/PIC 重复次数
/// 都远小于此）。
///
/// `line`/`column` 由调用方传入**该数字 token 自己的位置**：本函数
/// 看不到扫描状态，2026-11-22 之前这里硬写 `0,0`，于是 CLI 只打印
/// `0:0: 数字 '…' 超出 Int32 范围`，整条诊断丢掉了唯一能定位的坐标
/// （同一份 copybook 里 10 个 OCCURS 时无从判断是哪一行）。
fn parse_digits(
  text : String,
  line : Int32,
  column : Int32,
) -> Int32 raise ParseError {
  let cs = text.to_array()
  if cs.length() == 0 || cs.length() > 9 {
    raise LexError(
      line,
      column,
      "数字 '\{text}' 超出 Int32 范围（最多 9 位）",
    )
  }
  let mut n = 0
  let mut i = 0
  while i < cs.length() {
    n = n * 10 + (cs[i].to_int() - 48)
    i = i + 1
  }
  n
}

///|
/// 合法级别号：01..49、66、77、88
fn is_level_number(n : Int32) -> Bool {
  (n >= 1 && n <= 49) || n == 66 || n == 77 || n == 88
}

///|
/// 从 PIC 关键字之后扫描模式串。
///
/// 返回 `(模式串, 恢复扫描的下标, 模式串起始列)`。
///
/// 规则：
/// 1. 跳过空白，取一段连续非空白字符；
/// 2. 若该段以 `.` 结尾，弹掉最后那个 `.`（它属于语句终止符）；
/// 3. 若下一段是 PIC 续接形式（`V99` / `V9(3)` / `P(2)`），拼回来；
/// 4. 转大写。
fn scan_pic(
  cs : Array[Char],
  start : Int32,
  hi : Int32,
  line_no : Int32,
  pic_col : Int32,
  base_col : Int32,
) -> (String, Int32, Int32) raise ParseError {
  let mut i = start
  while i < hi && is_blank(cs[i]) {
    i = i + 1
  }
  // `PIC[TURE] [IS] picture` —— `IS` 是可选保留字（IBM z/OS 与 GnuCOBOL 同一
  // 语法：`PIC[TURE] [IS] picture-string`）。旧实现把它当模式串的第一段，
  // 于是 `PIC IS 9(8)` 报「PIC 模式串中出现非法字符 'I'」—— 一份合法 copybook
  // 读不了（2026-12-12 第十轮评审）。只有独立成词的 `IS` 才吞，`ISOMETHING`
  // 这种仍按模式串处理（虽然它本身也是非法 PIC，但错要报在正确的位置）。
  if i + 1 < hi &&
    (cs[i] == 'I' || cs[i] == 'i') &&
    (cs[i + 1] == 'S' || cs[i + 1] == 's') &&
    (i + 2 >= hi || is_blank(cs[i + 2])) {
    i = i + 2
    while i < hi && is_blank(cs[i]) {
      i = i + 1
    }
  }
  if i >= hi {
    raise LexError(line_no, pic_col, "PIC 关键字后面没有模式串")
  }
  // 列号必须加 `base_col`：定长格式下 `cs` 是**逻辑行**（已剥掉 1-7 列），
  // 直接 `i + 1` 会让所有 PIC 报错列号系统性偏小 7，把用户指到空格上。
  // 自由格式 `base_col == 0`，逐字符与旧行为相同。
  let pat_col = base_col + i + 1
  let pat : Array[Char] = []

  // 第一段
  let mut j = i
  while j < hi && !is_blank(cs[j]) && !separator_at(cs, j, hi) {
    pat.push(cs[j])
    j = j + 1
  }
  i = j

  // 语句终止符 `.` 不属于模式串。注意这里必须把扫描位置**退回**到该 `.`，
  // 否则外层扫描从 `j` 继续，会把句点一起跳过去，Dot token 就丢了。
  if pat.length() > 0 {
    let last = pat[pat.length() - 1]
    if last == '.' {
      let _ = pat.pop()
      i = j - 1
    }
  }

  // 续接段
  let mut more = true
  while more {
    let mut k = i
    while k < hi && is_blank(cs[k]) {
      k = k + 1
    }
    if k >= hi {
      break
    }
    let seg : Array[Char] = []
    let mut m = k
    while m < hi && !is_blank(cs[m]) && !separator_at(cs, m, hi) {
      seg.push(cs[m])
      m = m + 1
    }
    // **续接段尾随的 `.` 是语句终止符，不是模式内容**（NEW-7，2026-11-04 审计）。
    //
    // 缺陷形态：`05 N PIC S9(3) V99.` —— V 段是 PIC 的最后一段、后面紧跟
    // 语句终止符。旧判定 `is_pic_continuation` 要求段内每个字符都是
    // 数字/`P`/括号，于是 `V99.` 因末尾那个 `.` 被判「不是续接段」，
    // 整个段被当成普通标识符 → `parse error: 数据项 'N' 的子句里出现
    // 意料之外的 标识符 'V99'`。而 `lexer.mbt` 的注释第 65-67 行明确
    // 声称支持 `PIC S9(7) V99` 写法 —— 它自己举的例子作为语句末尾即失败。
    // `PIC S9(3) V99 COMP-3.`（句点在更后面）反而是好的，所以这是
    // 「只有 V/P 段恰好收尾」的退化形态。
    //
    // 修法：判定前剥掉尾随的单句点，并入模式串后把扫描位置退回一格，
    // 让外层照常发 Dot token。只剥**一个**句点：`V99..` 这种双点仍是
    // 语法错误（第二个点由外层处理）。
    let mut seg_len = seg.length()
    let mut trailing_dot = false
    if seg_len > 0 && seg[seg_len - 1] == '.' {
      seg_len = seg_len - 1
      trailing_dot = true
    }
    let core : Array[Char] = []
    for idx = 0; idx < seg_len; idx = idx + 1 {
      core.push(seg[idx])
    }
    // 续接段判定前先做大小写折叠：`PIC 9(3) v99` 的 `v99` 与 `V99` 同义
    let core = String::from_array(core).to_upper().to_array()
    if is_pic_continuation(core) {
      for ch in core {
        pat.push(ch)
      }
      if trailing_dot {
        // 句点留给外层：扫描位置停在它上面（-1 后再由 i = m 前进）
        i = m - 1
      } else {
        i = m
      }
      // 尾随句点意味着语句结束，续接循环就此收尾
      if trailing_dot {
        more = false
      }
    } else {
      more = false
    }
  }

  // **PIC 模式串大小写不敏感**（2026-12-12 第十轮评审）：COBOL 的关键字与
  // PIC 字符都不区分大小写，`pic 9(3)` / `pic x(3)` 是最常见的写法。旧实现
  // 在**校验字符集之前**没做折叠（`is_pic_char` 只认大写），而最后的
  // `to_upper()` 已经在校验之后了 —— 于是 `PIC X(3)` 通过、`PIC x(3)` 报
  // 「PIC 模式串中出现非法字符 'x'」，一个字母的大小写就能让整份 copybook
  // 读不了。折到前面来，校验与返回用同一份文本。
  let pat_text = String::from_array(pat).to_upper()
  // 校验字符集，避免把 `PIC 9-5` 之类的笔误当成模式串静默接受
  for ch in pat_text {
    if !is_pic_char(ch) {
      raise LexError(
        line_no,
        pat_col,
        "PIC 模式串中出现非法字符 '\{escape_control_for_message(ch)}'",
      )
    }
  }

  (pat_text, i, pat_col)
}
