///|
/// 定点十进制字面量的**有效数字位数**（`-?digits(.digits)?`，去前导零）。
///
/// 不是定点形态（指数写法的原文、非数字）返回 `None`。调用方只对 JSON 的
/// **原文**做这项判定：指数形态由 `expand_exponent_decimal` 展开后直接使用，
/// 展开结果不参与 38 位判定（float 字段的 `1e+300` 展开成 301 位是合法的）。
fn decimal_literal_digit_count(s : StringView) -> Int32? {
  let cs = s.to_array()
  let n = cs.length()
  if n == 0 {
    return None
  }
  let mut i = 0
  if cs[0] == '-' || cs[0] == '+' {
    i = 1
  }
  let digits : Array[Char] = []
  let mut seen_digit = false
  let mut seen_dot = false
  while i < n {
    let c = cs[i]
    if c == '.' {
      if seen_dot {
        return None
      }
      seen_dot = true
    } else if c >= '0' && c <= '9' {
      seen_digit = true
      digits.push(c)
    } else {
      return None
    }
    i = i + 1
  }
  if !seen_digit {
    return None
  }
  Some(strip_leading_zeros(String::from_array(digits)).length())
}

///|
/// 该键是否是 API.md §6 表格里文档化的保留键（C3，2026-11-17 审计）。
///
/// 白名单就是那张表的 6 行 —— 新增保留键必须先写进文档，否则手写 JSONL 的
/// 拼写错误会被静默吞掉。`__record_bytes` 不在此列：它是内存路径专用，
/// 不是 JSONL 键。
fn is_documented_reserved_key(k : String) -> Bool {
  k == "__nibbles" ||
  k == "__float_hex" ||
  k == "__tail_hex" ||
  k == "__tail_gap" ||
  k == "__filler_hex" ||
  k == "__filler_gap"
}

///|
/// 该字段是否会产出/消费 `__nibbles`（符号半字节与 packed 填充半字节）。
///
/// 只有 zoned（Numeric + Display）与 packed（Numeric + Comp3）在存储层有
/// 这两个半字节。文本 / NATIONAL / 编辑型 / COMP 二进制 / 浮点都没有这个
/// 位置；把 `__nibbles` 套到它们身上会把文本强行解析成 Decimal，静默改写
/// 内容（`PIC X(5)` 的 `"00012"` 会变成 `"12"`）—— 见 2026-11-11 审计。
fn field_accepts_nibbles(field : FieldLayout) -> Bool {
  match field.pic.category {
    Numeric =>
      match field.pic.usage {
        Display => true
        Comp3 => true
        _ => false
      }
    _ => false
  }
}

///|
/// 符号半字节是不是**负号**（IBM「Sign representation of zoned and
/// packed-decimal data」：正号 A/C/E/F，负号 **B 与 D**）。
///
/// C2（第十四轮评审）：这个判据在 jsonl 里被写成了三份 `== 0xD` ——
/// 无符号字段的守卫、`sn_negative`、没给值时的物化写回。于是 `sign: 11`
/// 在这三处全都「既不是负号、也不越界」：
///   - `{"R.B":0,"__nibbles":{"R.B":{"sign":11}}}` 在 `PIC 9(3)` 上 exit 0，
///     写 `F0 F0 F0`（声明被静默丢弃）；
///   - `{"__nibbles":{"R.N":{"sign":11}}}` 在 `PIC S9(3)` 上写 `F0 F0 C0`
///     （B 掉成正号 C），同一个 `sign: 13` 却写 `F0 F0 D0`。
/// 而本构建的 decode 自己把 B 算负号并写进 `sign`
/// （`decode.mbt` 的 `0xB | 0xD => embedded_negative = true`），三处判据
/// 必须与它同源。
fn sign_nibble_is_negative(nib : Int32) -> Bool {
  nib == 0xB || nib == 0xD
}

///|
/// RFC 8259 §2 的四个空白字符（按码点比较）。
fn jsonl_json_ws(ch : Int32) -> Bool {
  ch == 32 || ch == 9 || ch == 10 || ch == 13
}

///|
/// JSON 语法里的关键码点。
///
/// **为什么用 Int 码点而不是 `Char`**：`String::op_get` 返回 `UInt16`，热路径
/// （70 字段 × 5000 行的 JSONL）上每次转 `Char`、或先把整行复制成
/// `Array[Char]`，都会把这一趟 O(n) 扫描变成一次可观的额外分配。本模块只做
/// 结构识别，不关心字符的显示形态，码点比较足够。
let jsonl_c_quote : Int32 = 34 // '"'

///|
let jsonl_c_backslash : Int32 = 92 // '\'

///|
let jsonl_c_lbrace : Int32 = 123 // '{'

///|
let jsonl_c_rbrace : Int32 = 125 // '}'

///|
let jsonl_c_lbracket : Int32 = 91 // '['

///|
let jsonl_c_rbracket : Int32 = 93 // ']'

///|
let jsonl_c_colon : Int32 = 58 // ':'

///|
let jsonl_c_comma : Int32 = 44 // ','

///|
let jsonl_c_minus : Int32 = 45 // '-'

///|
/// 从 `start`（指向开引号）扫到闭引号，返回闭引号**之后**的位置。
///
/// `\` 之后的一个字符一律跳过：这让 `\"` 不再被当成键的结尾、`\\` 也被
/// 一次吃掉（`"a\\"` 的内容是 `a\`，闭引号是第 4 个字符）。
/// 未闭合返回 `None`（坏 JSON 交给 `@json.parse` 报）。
fn jsonl_json_string_end(line : String, start : Int32) -> Int32? {
  let n = line.length()
  let mut i = start + 1
  while i < n {
    let ch = line[i].to_int()
    if ch == jsonl_c_backslash {
      i = i + 2
    } else if ch == jsonl_c_quote {
      return Some(i + 1)
    } else {
      i = i + 1
    }
  }
  None
}

///|
/// 一行 JSONL 里**同一个对象内**重复的键 —— 返回可定位的错误详情，否则
/// `None`（silent-wrong 修复，2026-12-13 第十五轮评审，R1）。
///
/// ## 为什么要拒绝
///
/// `core/json` 把重复键解析成「后写覆盖先写」。于是
///
///     {"__nibbles":{"R.A":{"sign":99}},"__nibbles":{}}
///
/// 的第一份 `__nibbles` 整体消失：符号声明既不生效、也不报错，`encode` 按
/// 默认写法落字节，`exit 0`。这与「绝不静默修正」相反 —— 而本工具是这份
/// JSONL 的生产者与消费者，重复键只可能是输入损坏（RFC 8259 §4 明确说这类
/// 输入行为不可移植，实现可以任选一种或拒绝）。选择拒绝。
///
/// ## 它现在只跑在**错误路径**上（J3，2026-12-14 第十六轮评审）
///
/// 判重本身由 `@json.parse(reject_duplicate_keys=true)` 在解析时顺手做掉
/// （建对象 map 时一次 `map.contains`，零额外分配）。本函数负责的是**诊断**：
/// 键名、两处字符位置、按解码后名字比较的说明。因此它只在解析器真的报
/// `DuplicateKey` 时才被调用 —— 早期版本把它放在每行入口，正常行也要付
/// 「每个键一次 `to_owned` + 一次 Map 写」，实测 5000 行 × 20 键
/// +49.8%（见 `parse_jsonl_row_indexed` 里的注释）。
///
/// ## 判据
///
/// - **同一个对象内**同一个键出现两次即重复；嵌套对象/数组各自一张键表，
///   所以 `[{"k":1},{"k":2}]` 里两个 `k` 不算重复；
/// - 键名按**解码后**的名字比较（第十五轮复核 D1）：`\u0061` 与 `a` 是同一个
///   JSON member name，`core/json` 会归一化，诊断必须与它同源，否则
///   `{"a":1,"\u0061":2}` 的第二份会静默覆盖第一份；转义串按
///   `jsonl_unescape_key` 解开，非法转义原样返回（语法错误仍由
///   `@json.parse` 报）；
/// - 顶层不是对象时**直接返回 `None`，一个字符都不扫**：数组 / 标量 / 坏
///   JSON 一律照旧走既有错误路径（`invalid JSON` / `JSONL line must be an
///   object`），扫描器不许抢在它们前面报一个别的错；
/// - 遇到任何它不认识的结构（截断、坏字面量）同样返回 `None`，把裁决权交回
///   调用方（`parse_jsonl_row_indexed` 用解析器给的名字与位置兜底报错）。
///
/// ## 复杂度与分配
///
/// 单指针前移的状态机：每个字符最多被看一次，无回溯、无二次复杂度，每次
/// O(n)。每个键 `to_owned()` 后插进当前对象的键表 —— 正是这份分配让它在
/// 热路径上付不起，所以只在报错行上执行。

///|
/// 把 JSON 字符串里的转义按 RFC 8259 解开，供**键去重**用（第十五轮复核 D1）。
///
/// `core/json` 解析时会把 `\u0042` 归一成 `B`，而键扫描器原先只比源文本，
/// 于是 `{"__nibbles":{…},"__n\u0069bbles":{}}` 既不算重复、也不报错 ——
/// 后一份空对象把前一份的 `sign` 声明整体替换掉，`exit 0`、产物与「调用方
/// 根本没写 `__nibbles`」逐字节相同。
///
/// 遇到非法转义时原样返回（真正的语法错误由 `@json.parse` 报，这里不抢）。
fn jsonl_unescape_key(raw : StringView) -> String {
  let sb = StringBuilder()
  let n = raw.length()
  let mut i = 0
  while i < n {
    let c = raw[i].to_int()
    if c != 0x5C {
      sb.write_string(raw[i:i + 1].to_owned())
      i = i + 1
      continue
    }
    if i + 1 >= n {
      return raw.to_owned()
    }
    let e = Char::from_int(raw[i + 1].to_int())
    match e {
      '"' => {
        sb.write_char('"')
        i = i + 2
      }
      '\\' => {
        sb.write_char('\\')
        i = i + 2
      }
      '/' => {
        sb.write_char('/')
        i = i + 2
      }
      'b' => {
        sb.write_char(Char::from_int(8))
        i = i + 2
      }
      'f' => {
        sb.write_char(Char::from_int(12))
        i = i + 2
      }
      'n' => {
        sb.write_char('\n')
        i = i + 2
      }
      'r' => {
        sb.write_char('\r')
        i = i + 2
      }
      't' => {
        sb.write_char('\t')
        i = i + 2
      }
      'u' => {
        if i + 6 > n {
          return raw.to_owned()
        }
        let hi = jsonl_hex4(raw, i + 2)
        if hi < 0 {
          return raw.to_owned()
        }
        let mut unit = hi
        i = i + 6
        // 代理对：高代理后面紧跟 `\uDC00..\uDFFF` 时合成一个码点
        if unit >= 0xD800 &&
          unit <= 0xDBFF &&
          i + 6 <= n &&
          raw[i].to_int() == 0x5C &&
          raw[i + 1].to_int() == 0x75 {
          let lo = jsonl_hex4(raw, i + 2)
          if lo >= 0xDC00 && lo <= 0xDFFF {
            unit = 0x10000 + (unit - 0xD800) * 0x400 + (lo - 0xDC00)
            i = i + 6
          }
        }
        sb.write_char(Char::from_int(unit))
      }
      _ => return raw.to_owned()
    }
  }
  sb.to_string()
}

///|
/// `raw[at..at+4]` 的十六进制值；不是 4 位十六进制时返回 -1。
fn jsonl_hex4(raw : StringView, at : Int32) -> Int32 {
  let mut v = 0
  for k = 0; k < 4; k = k + 1 {
    let c = raw[at + k].to_int()
    let d = if c >= 0x30 && c <= 0x39 {
      c - 0x30
    } else if c >= 0x61 && c <= 0x66 {
      c - 0x61 + 10
    } else if c >= 0x41 && c <= 0x46 {
      c - 0x41 + 10
    } else {
      return -1
    }
    v = v * 16 + d
  }
  v
}

///|
/// 行首（跳过 RFC 8259 空白）是不是 `{` —— 重复键判据只对**顶层对象**生效。
///
/// 两处要用：`jsonl_duplicate_key_error` 的入口守卫，以及
/// `parse_jsonl_row_indexed` 决定要不要把 `reject_duplicate_keys` 交给
/// `@json.parse`（J3）。`[{"k":1,"k":2}]` 的既有裁决是
/// `JSONL line must be an object`，判重不许抢在它前面。
fn jsonl_top_level_is_object(line : String) -> Bool {
  let n = line.length()
  let mut i = 0
  while i < n && jsonl_json_ws(line[i].to_int()) {
    i = i + 1
  }
  i < n && line[i].to_int() == jsonl_c_lbrace
}

///|
fn jsonl_duplicate_key_error(line : String) -> String? {
  let n = line.length()
  // 顶层必须是对象
  if !jsonl_top_level_is_object(line) {
    return None
  }
  let mut i = 0
  while i < n && jsonl_json_ws(line[i].to_int()) {
    i = i + 1
  }
  // 容器栈（码点：`{` 或 `[`）与每个容器的键表。数组也给一张空表，这样
  // 栈与表按下标对齐，出栈时不必分情况。
  let kinds : Array[Int32] = []
  let keysets : Array[Map[String, Int32]] = []
  let after_value = fn() -> Int32 {
    // 值的下一个期待态由**栈顶容器**决定
    if kinds.length() == 0 {
      -1 // 顶层对象已闭合
    } else if kinds[kinds.length() - 1] == jsonl_c_lbrace {
      3 // 对象里期待 ',' 或 '}'
    } else {
      5 // 数组里期待 ',' 或 ']'
    }
  }
  // 顶层对象入栈
  kinds.push(jsonl_c_lbrace)
  keysets.push(Map([]))
  i = i + 1
  // 状态：0 = 期待键或 '}'，1 = 期待 ':'，2 = 期待值，
  //       3 = 对象里期待 ',' 或 '}'，4 = 数组里期待值或 ']'，
  //       5 = 数组里期待 ',' 或 ']'
  let mut state = 0
  while i < n {
    while i < n && jsonl_json_ws(line[i].to_int()) {
      i = i + 1
    }
    if i >= n {
      return None
    }
    let c = line[i].to_int()
    if state == 0 {
      if c == jsonl_c_rbrace {
        let _ = kinds.remove(kinds.length() - 1)
        let _ = keysets.remove(keysets.length() - 1)
        i = i + 1
        state = after_value()
      } else if c == jsonl_c_quote {
        match jsonl_json_string_end(line, i) {
          None => return None
          Some(next) => {
            let raw = line[i + 1:next - 1]
            // **按解码后的名字比较**（第十五轮复核 D1）：JSON 的 member name 是
            // 字符串，`\u0042` 与 `B` 是同一个名字 —— `core/json` 会归一化，
            // 而只比源文本的扫描器判「不同键」，于是
            // `{"__nibbles":{…},"__n\u0069bbles":{}}` 静默丢掉声明（exit 0、
            // 与「整行没写 __nibbles」逐字节相同）。无转义时直接用源切片，
            // 不必复制。
            let key = if raw.contains("\\") {
              jsonl_unescape_key(raw)
            } else {
              raw.to_owned()
            }
            let set = keysets[keysets.length() - 1]
            match set.get(key) {
              Some(first) =>
                return Some(
                  "duplicate key '\{escape_control_string_for_message(key)}' at character \{i + 1}: the same key already appears at character \{first} of this JSON object (a JSONL row must not declare a key twice — the later value would silently replace the earlier one); JSON member names are compared after unescaping, so '\\u0042' and 'B' are the same key",
                )
              None => ()
            }
            set[key] = i + 1
            i = next
            state = 1
          }
        }
      } else {
        return None
      }
    } else if state == 1 {
      if c != jsonl_c_colon {
        return None
      }
      i = i + 1
      state = 2
    } else if state == 2 {
      if c == jsonl_c_lbrace {
        kinds.push(jsonl_c_lbrace)
        keysets.push(Map([]))
        i = i + 1
        state = 0
      } else if c == jsonl_c_lbracket {
        kinds.push(jsonl_c_lbracket)
        keysets.push(Map([]))
        i = i + 1
        state = 4
      } else if c == jsonl_c_quote {
        match jsonl_json_string_end(line, i) {
          None => return None
          Some(next) => {
            i = next
            state = after_value()
          }
        }
      } else if c == jsonl_c_minus ||
        (c >= 48 && c <= 57) ||
        c == 116 ||
        c == 102 ||
        c == 110 {
        // 数字 / true / false / null（'t' / 'f' / 'n'）：吃到分隔符为止
        // （坏字面量不管，`@json.parse` 会拒）
        let mut j = i
        while j < n &&
              line[j].to_int() != jsonl_c_comma &&
              line[j].to_int() != jsonl_c_rbracket &&
              line[j].to_int() != jsonl_c_rbrace &&
              !jsonl_json_ws(line[j].to_int()) {
          j = j + 1
        }
        i = j
        state = after_value()
      } else {
        return None
      }
    } else if state == 3 {
      if c == jsonl_c_comma {
        i = i + 1
        state = 0
      } else if c == jsonl_c_rbrace {
        let _ = kinds.remove(kinds.length() - 1)
        let _ = keysets.remove(keysets.length() - 1)
        i = i + 1
        state = after_value()
      } else {
        return None
      }
    } else if state == 4 {
      if c == jsonl_c_rbracket {
        let _ = kinds.remove(kinds.length() - 1)
        let _ = keysets.remove(keysets.length() - 1)
        i = i + 1
        state = after_value()
      } else {
        // 回到「期待值」，本次一个字符都不消费
        state = 2
      }
    } else if state == 5 {
      if c == jsonl_c_comma {
        i = i + 1
        state = 4
      } else if c == jsonl_c_rbracket {
        let _ = kinds.remove(kinds.length() - 1)
        let _ = keysets.remove(keysets.length() - 1)
        i = i + 1
        state = after_value()
      } else {
        return None
      }
    } else {
      // 顶层对象已闭合：后面的尾巴交给 `@json.parse`
      return None
    }
    if state < 0 {
      return None
    }
  }
  None
}

///|
fn int32_array_equals_bytes(xs : Array[Int32], bs : Bytes) -> Bool {
  if xs.length() != bs.length() {
    return false
  }
  let mut i = 0
  while i < xs.length() {
    if xs[i] != bs[i].to_int() {
      return false
    }
    i = i + 1
  }
  true
}

///|
/// HFP COMP-2 的 `__float_hex` 值感知：文本与旁路字节描述同一个值吗？
///
/// 先按 decode 的显示约定比一次（文本 == format_json_number(byte_value)），
/// 这覆盖 FloatRaw 的近似显示文本（"8" 表示 8+ulp 等）与 ±0。否则按
/// **精确十进制 → 56 位 HFP** 重算文本字节并与旁路比较——只用 Double
/// 相等会把 `8.0000000000000002` 误判成 8.0，让旧字节覆盖用户的精确编辑
/// （review20）。

///|
/// 十进制文本与 `d` 的显示文本是否数值等价（尾随零/指数写法差异不影响）。
/// `d` 的显示文本即 decode 写出的 `format_json_number(d)`。
fn float_decimal_text_equals_display(text : String, d : Double) -> Bool {
  let display = format_json_number(d)
  if text == display {
    return true
  }
  match parse_float_decimal_parts(text) {
    Some(parts) => {
      let (neg, digits, e10) = parts
      let (dn, en) = trim_decimal_trailing_zeros(digits, e10)
      match parse_float_decimal_parts(display) {
        Some(dp) => {
          let (dneg, dd, de) = dp
          let (ddn, den) = trim_decimal_trailing_zeros(dd, de)
          if dn == "0" && ddn == "0" {
            neg == dneg
          } else {
            neg == dneg && dn == ddn && en == den
          }
        }
        None => false
      }
    }
    None => false
  }
}

///|
fn hfp_comp2_text_matches_bytes(
  text : String,
  byte_value : Double,
  bs : Bytes,
) -> Bool {
  if text == "NaN" || text == "Infinity" || text == "-Infinity" {
    return false
  }
  if float_decimal_text_equals_display(text, byte_value) {
    return true
  }
  match parse_float_decimal_parts(text) {
    Some(parts) => {
      let (neg, digits, e10) = parts
      let (dn, en) = trim_decimal_trailing_zeros(digits, e10)
      if dn.length() > 10000 {
        return false
      }
      match encode_decimal_float_exact(0, neg, dn, en, true, Hfp) {
        Ok(xs) => int32_array_equals_bytes(xs, bs)
        Err(_) => false
      }
    }
    None => false
  }
}

///|
/// 把一个 JSON 值按**字段语义**折成 `CellValue`（`parse_jsonl_row` 的取值单元）。
///
/// 从取值循环里搬出来的唯一理由是 J1（2026-12-14 第十六轮评审）：手工未展开
/// 的 `occurs > 1` 布局要按 `PATH(i)` **逐元素**折值，而元素与普通字段的折算
/// 规则必须逐字相同（同一套十进制原文优先、同一套 `Infinity`/`NaN` 特例、
/// 同一套错误文案与 38 位溢出错）。复制一份是这类「同一语义两条路径」缺陷的
/// 温床，所以只留一份。
fn jsonl_cell_from_json(
  field : FieldLayout,
  j : Json,
) -> Result[CellValue, String] {
  match j {
    Json::String(s) => {
      // 非有限浮点的字符串表示（IEEE 754 文本约定）只对 COMP-1/COMP-2
      // 生效（review18 C2）：旧实现对任何字段都转换，PIC Z(8)（numeric-edited）
      // 的文本 "Infinity"/"NaN" 被改判成 Float 后 encode 报「只接受文本」，
      // verify 却报 byte-identical。非浮点字段保持文本原样。
      let is_float_usage = match field.pic.usage {
        Comp1 | Comp2 => true
        _ => false
      }
      if is_float_usage {
        if s == "Infinity" {
          Ok(Float(1.0 / 0.0))
        } else if s == "-Infinity" {
          Ok(Float(-1.0 / 0.0))
        } else if s == "NaN" {
          // 固定 canonical quiet NaN：native 的 0.0/0.0 会带符号位，
          // js 不带，同一 JSONL 跨后端字节不同（review19）。COMP-1 用
          // binary32 canonical，COMP-2 用 binary64 canonical。
          let d : Double = match field.pic.usage {
            Comp1 => Float::reinterpret_from_int(0x7FC00000).to_double()
            _ => 0x7FF8000000000000UL.to_int64().reinterpret_as_double()
          }
          Ok(Float(d))
        } else {
          Ok(Text(s))
        }
      } else {
        Ok(Text(s))
      }
    }
    Json::Number(d, repr~) => {
      // 编辑型是纯文本路径：JSON 数字不是显示文本，保留成数值单元格交给
      // encode_field 显式拒绝（TextNotEncodable），不能在这里先转成 Text
      // 后被当普通字符串左对齐补齐。
      match field.pic.category {
        Edited => return Ok(Float(d))
        _ => ()
      }
      // **原文优先，但不能收窄既有输入**（CB-44 配套）：解析器现在对
      // 每个数字都带 `repr`，于是指数写法（`1e7` / `1.5E+2`）也拿到
      // 原文。指数不是 COBOL 十进制字面量（`parse_decimal_text` 只认
      // `-?\d+(\.\d+)?`），直接当文本会把它从"可用"变成"encode 报
      // invalid numeric"——修复一个静默损坏，不能顺手打掉一条既有
      // 能力。判据因此是「这段原文是不是一个能解析的十进制字面量」：
      // 是就用它（无损，正是 `Decimal::to_string` 写出的形态），
      // 不是就回落到旧行为（double → `format_json_number`）。
      let text = match repr {
        Some(r) =>
          match parse_decimal_text(r) {
            Some(_) => r
            None => {
              // **只有走定点十进制编码的字段拒绝 38 位以上的字面量**
              // （E3；C3 把域收窄回它的本意）：
              //   - `Numeric` 类的 zoned / COMP-3 / COMP / COMP-5 走
              //     `as_decimal`，系数装不进 38 位就必须报错；
              //   - `Edited`（`encode_text` 展开模式串）同属定点显示，
              //     一并保护；
              //   - **字符类（X / A / N）不在域内**：它们的编码路径是
              //     `as_text` + `encode_text`，从不涉及 `Decimal`。
              //     「Decimal 装不下」这句话对 `PIC X(45)` 是假的，
              //     而 38 位对 45 字节的容量没有任何依据 —— 修复前
              //     `{"R.T":<41 位数字>}` 报错、`{"R.T":"<同一串>"}`
              //     通过，同一份值两个结论（C3，第十四轮评审）；
              //   - COMP-1 / COMP-2 的值本来就是 double，长十进制字面量
              //     的正确语义是 round-to-nearest（`1e+300` 这类指数
              //     形态也一样），保留旧回落，不把 float 输入变成错误。
              let is_float = match field.pic.usage {
                Comp1 => true
                Comp2 => true
                _ => false
              }
              let is_fixed_decimal = match field.pic.category {
                Numeric => !is_float
                Edited => true
                _ => false
              }
              // 38 位判定不在这里按原始位数做：`parse_decimal_text` 保留
              // 精确文本，encode 的 align_scale 会在丢弃/补入十进制位之后
              // 判定。多写的尾随零（1.000… 对齐后系数 1）因此合法，而真超过
              // 38 位有效数字的字面量仍在 encode 报同一句 "after scale
              // alignment" 错误，number/string 两入口结论与文案一致。
              // **超出 38 位但落在字符/浮点字段上：原文就是值**（C3）。
              //
              // `parse_decimal_text` 唯一的失败原因若是「位数超 38」，
              // 那对字符类字段毫无意义 —— 而落到下面的
              // `format_json_number(d)` 回落会把 41 位数字**静默舍入成
              // 17 位有效数字**（`12345678901234568` + 空格），与
              // `{"R.T":"<同一串>"}` 那条路径的逐字节原文再次分叉。
              // 浮点字段同理：`parse_double` 读同一个 double，经过
              // 十进制串不会更差。
              let is_plain_literal = match decimal_literal_digit_count(r) {
                Some(_) => true
                None => false
              }
              if is_float && json_number_literal(r, allow_exponent=true) {
                // 浮点字段保留 JSON number 原文（指数也要保留）：目标精度可能
                // 高于 binary64（HFP COMP-2），展开成定点虽精确但 render
                // 第二次导出的形态会与第一次不同（review19）。
                r
              } else if is_plain_literal && !is_fixed_decimal {
                r
              } else {
                match expand_exponent_decimal(r) {
                  // **展开后的串不再做 38 位判定**：指数形态 `1e+300`
                  // 展开成 301 位是 float 字段的合法输入（`parse_double`
                  // 读回同一个 double）；Decimal 字段若装不下，会在
                  // encode 侧显式报 "cannot parse"，同样不经过 Double。
                  Some(x) => x
                  None =>
                    // **展开失败时不许回落到 Double 的文本**（第四轮评审
                    // F1）：`1e-4096` 的指数超过 `max_expand_digits`，
                    // 旧回落把 `parse_double` 的 0.0 写成 `"0"` —— 一个
                    // 非零字面量静默变成 0，`exit 0`、落盘 `F0 F0 F0 F0 F0`，
                    // 而 `1e-4095` 反而被正确拒收（同一族输入两个结论）。
                    // 保原文交回 encode：定点字段会在 `parse_decimal_text`
                    // 报 "cannot parse"，浮点字段会命中 C1 的
                    // 「非零字面量塌成 0」守卫 —— 两条都是显式错误。
                    r
                }
              }
            }
          }
        None =>
          match expand_exponent_decimal(format_json_number(d)) {
            Some(x) => x
            None => format_json_number(d)
          }
      }
      Ok(Text(text))
    }
    Json::Null => Ok(Null)
    Json::True => Ok(Bool(true))
    Json::False => Ok(Bool(false))
    // **已知字段收到对象/数组：报错而不是静默跳过**（NEW-5，2026-11-04 审计）。
    //
    // 旧实现是 `Some(_) => ()`，于是 `{"R.NAME":{"evil":1}}` 让该字段
    // 从 map 里消失，`encode` 按「未赋值存储」写一整片 0x40 空格，
    // exit 0、零提示 —— 手写 JSON 的嵌套错误变成整字段空白，正是
    // 「绝不静默修正」要拒绝的形态。
    other =>
      Err(
        "field '\{field.path}': expected a string/number/null, got \{json_kind_name(other)}",
      )
  }
}

///|
/// 从 JSONL 行解析出一个记录的值映射。
///
/// 接受两种数值形态：
///   - `Json::Number` 带 `repr`（`render_jsonl` 写出的原文）→ 直接当十进制串
///   - `Json::Number` 无 `repr`（手写 JSON，如 `42`）→ 用 Double 的字符串形式
///
/// **`repr` 必须由解析器保留下来**（CB-44，2026-12-03 第四十三轮审计）：
/// core/json 的 `preserve_number_repr` 默认 `false`，只在数值超出 double 的
/// 精确整数范围（2^53）时才顺手带一份原文。于是带小数点的 16 位以上十进制
/// —— `S9(8)V9(9)` 写出的 `60131688.376183908` —— 解析后 `repr` 是 `None`，
/// 下面的 `None => format_json_number(d)` 分支只能拿 double 重新渲染，
/// **换出一串不同的数字**；encode 按新数字写字节，`decode → JSONL → encode`
/// 的逐字节往返在合法的 17/18 位 PIC 上静默失效（exit 0、零提示），而
/// `verify`（内存路径）照旧报 `byte-identical roundtrip`。
///
/// 这正是 `render_jsonl` 侧已经做对、解析侧漏掉的一半：`cell_to_json` 用
/// `Decimal::to_string()` 写出精确原文（`Json::number(repr=)`），解析时必须
/// 原样拿回那串文本，而不是经 double 中转。`preserve_number_repr=true` 让
/// core/json 对**每个**数字都保留源文本，语义与写入侧对称。
///
/// 其他值：
///   - `String` → Text（数值字段在 encode 层会被解析成 Decimal；
///     但 `"Infinity"` / `"-Infinity"` / `"NaN"` 是 render_jsonl 为
///     COMP-1/2 非有限值写出的**专用表示**，解回 Float 而不是 Text）
///   - `null`   → Null（编码时按 0/空格补齐）
///   - `true/false` → Bool
///   - 数组/对象 → 该字段跳过（不猜含义）
///
/// **错误面是 `DecodeError`，不是裸 `String`**（2026-12-10 评审）。此前这里
/// 返回 `Result[_, String]`，是全库唯一一处用字符串当错误的地方：调用方只能
/// 拼字符串判断，也拿不到统一的 `to_display`。内部实现仍按「消息文本」组织
/// （每一处 `Err` 都带具体原因），边界上统一包成 `InvalidJson(detail)`。

///|
/// 行里的 ODO 对象值决定实际布局时，在键校验前用模板布局重编译一份
/// 该行的实际布局（review20）。
fn layout_with_odo_counts_from_json_line(
  layout : RecordLayout,
  line : String,
) -> Result[RecordLayout?, String] {
  if !layout_has_odo(layout) {
    return Ok(None)
  }
  let parsed = try @json.parse(line, preserve_number_repr=true) catch {
    _ => return Ok(None)
  } noraise {
    v => v
  }
  match parsed {
    Object(obj) => {
      let pairs : Array[(String, String)] = []
      collect_odo_pairs(layout.source_specs, "", pairs)
      if pairs.length() == 0 {
        return Ok(None)
      }
      let tmp : Map[String, CellValue] = Map([])
      let exact_paths = layout_exact_paths(layout)
      for pair in pairs {
        let (_, dep_ref) = pair
        let dep = match layout.find(dep_ref) {
          Some(f) => f
          None => return Ok(None)
        }
        let jv = match obj.get(dep.path) {
          Some(j) => Some(j)
          None =>
            if exact_paths.contains(dep.name) {
              None
            } else {
              obj.get(dep.name)
            }
        }
        match jv {
          Some(j) =>
            match jsonl_cell_from_json(dep, j) {
              Ok(cell) => tmp[dep.path] = cell
              Err(msg) => return Err(msg)
            }
          None =>
            return Err(
              "OCCURS DEPENDING ON object '\{dep_ref}' is missing from the row; the actual table extent cannot be determined",
            )
        }
      }
      match layout_with_odo_counts_from_values(layout, tmp) {
        Ok(l) => Ok(Some(l))
        Err(e) => Err(e.to_display())
      }
    }
    _ => Ok(None)
  }
}

///|
pub fn parse_jsonl_row(
  layout : RecordLayout,
  line : String,
) -> Result[Map[String, CellValue], DecodeError] {
  // 模板/缩小布局先按行内 ODO 对象值重编译到实际 count 再解析：否则先在
  // min count 布局上成功解析，会丢掉裸名/裸路径映射到第一项的值
  // （review22）。正常静态布局保留原有「先解析、失败才按实际 count 重试」
  // 语义（surplus / 坏计数由此前测试锁定的路径处理）。
  if layout_is_odo_template(layout) {
    let effective = match layout_with_odo_counts_from_json_line(layout, line) {
      Ok(Some(l)) => l
      Ok(None) => layout
      Err(msg) => return Err(InvalidJson(msg))
    }
    return match
      parse_jsonl_row_indexed(effective, row_key_index(effective), line) {
      Ok(m) => Ok(m)
      Err(detail) => Err(InvalidJson(detail))
    }
  }
  match parse_jsonl_row_indexed(layout, row_key_index(layout), line) {
    Ok(m) => Ok(m)
    Err(detail) =>
      match layout_with_odo_counts_from_json_line(layout, line) {
        Ok(Some(effective)) =>
          match
            parse_jsonl_row_indexed(effective, row_key_index(effective), line) {
            Ok(m) => Ok(m)
            Err(detail2) => Err(InvalidJson(detail2))
          }
        Ok(None) => Err(InvalidJson(detail))
        Err(odo_msg) => Err(InvalidJson(odo_msg))
      }
  }
}

///|
/// 批量解析：**键索引只建一次**（2026-12-03 性能轮）。
///
/// `parse_jsonl_row` 每行都要建三张只依赖布局的表（精确路径集合、
/// 裸名 → 归属基路径、基路径集合），建一次的成本是
/// `字段数 × (一次 split_index_suffix + 三次 map 插入)`。`encode` 是逐行调用
/// 它，于是同一份索引被重建了「行数」遍 —— 实测在 70 字段 × 5000 行的输入上
/// 占 `parse_jsonl_row` 自身时间的近一半，全是重复劳动。
///
/// 语义与逐行调用 `parse_jsonl_row` **逐字节相同**：单行入口走的还是同一条
/// `parse_jsonl_row_indexed`，只是索引从外面传进来。
///
/// 返回值与输入行一一对应（含 `Err`），由调用方决定遇到错误时是否继续。
pub fn parse_jsonl_rows(
  layout : RecordLayout,
  lines : Array[String],
) -> Array[Result[Map[String, CellValue], DecodeError]] {
  let out : Array[Result[Map[String, CellValue], DecodeError]] = []
  if layout_has_odo(layout) {
    // ODO 行可能各自重编译布局；逐行走单行入口（同样自带键索引）。
    for line in lines {
      out.push(parse_jsonl_row(layout, line))
    }
    return out
  }
  let index = row_key_index(layout)
  for line in lines {
    match parse_jsonl_row_indexed(layout, index, line) {
      Ok(m) => out.push(Ok(m))
      Err(detail) => out.push(Err(InvalidJson(detail)))
    }
  }
  out
}

///|
/// 只依赖布局的键索引 —— 「这一行允许出现哪些键」的权威判据。
///
/// 三张表的含义见 `parse_jsonl_row_indexed` 里的注释。它是 `priv`，因为它是
/// 实现细节：调用方要么用单行入口（自己建），要么用批量入口（建一次）。
priv struct RowKeyIndex {
  /// 精确的完整字段路径集合（`R.A(1)`；手工未展开的 `occurs > 1` 里
  /// 每个元素各占一个键，`R.A` 自己也在集合里 —— 它是第一项的后备）
  field_paths : Map[String, Bool]
  /// 裸名 → 它归属的**基路径**（去下标），多于一个即歧义
  name_owners : Map[String, Array[String]]
  /// 基路径集合（`R.A`，某个字段完整路径去掉下标后的形态）
  base_paths : Map[String, Bool]
}

///|
/// 建键索引。遍历一次 `layout.fields`，与旧实现逐行做的那件事同源。
fn row_key_index(layout : RecordLayout) -> RowKeyIndex {
  let name_owners : Map[String, Array[String]] = Map([])
  let field_paths : Map[String, Bool] = Map([])
  let base_paths : Map[String, Bool] = Map([])
  for field in layout.fields {
    field_paths[field.path] = true
    // **手工未展开 OCCURS 的逐元素键**（J1，2026-12-14 第十六轮评审）：
    // `decode` 对 `occurs > 1` 写出的键是 `PATH(i)`（见 decode 的同名分支），
    // `encode` 也只认这一套（`occurs_element_values`）。键集合里没有它们，
    // 等于「decode 的输出被 parse 自己拒收」，而报错文案推荐的
    // `G.A(1)` 正是它拒收的写法。`field.path` 本身保留为合法键：它是
    // **第一个元素的后备**（既有兼容形态，见 `field_value`）。
    if field.occurs > 1 {
      let mut k = 1
      while k <= field.occurs {
        field_paths["\{field.path}(\{k})"] = true
        k = k + 1
      }
    }
    let (base, _) = split_index_suffix(field.path)
    if field.path != base {
      base_paths[base] = true
    }
    let owners = match name_owners.get(field.name) {
      Some(a) => a
      None => {
        let a : Array[String] = []
        name_owners[field.name] = a
        a
      }
    }
    if !owners.contains(base) {
      owners.push(base)
    }
  }
  // 模板布局（最小 ODO count）的 fields 只含已物化元素；名字/歧义判定必须
  // 看完整声明，否则表内同名项被漏掉、裸键绕过歧义检查（review21）。
  if layout.source_specs.length() > 0 {
    let declared : Array[(String, String)] = []
    collect_declared_leaf_names(layout.source_specs, "", declared)
    for pair in declared {
      let (name, base) = pair
      base_paths[base] = true
      let owners = match name_owners.get(name) {
        Some(a) => a
        None => {
          let a : Array[String] = []
          name_owners[name] = a
          a
        }
      }
      if !owners.contains(base) {
        owners.push(base)
      }
    }
  }
  { field_paths, name_owners, base_paths, }
}

///|
/// 单行解析的实体：索引由调用方提供（单行入口自己建，批量入口建一次）。

///|
/// **手建 `occurs > 1` 的逐元素展开**（第五轮评审）：`decode_record` 对这类
/// 布局产出 `R.A(1)…R.A(n)` 键；`__nibbles` / `__float_hex` 旁路键与末尾
/// 的键对账也都按这个形态走。第一项保留裸名（`R.A`/`A` 仍可命中它）。
fn jsonl_expanded_fields(layout : RecordLayout) -> Array[FieldLayout] {
  let out : Array[FieldLayout] = []
  for f in layout.fields {
    if f.occurs > 1 {
      let mut k = 1
      while k <= f.occurs {
        let key = "\{f.path}(\{k})"
        let name = if k == 1 { f.name } else { f.name + "(\{k})" }
        out.push({
          ..f,
          path: key,
          name,
          occurs: 1,
          total_length: f.byte_length,
        })
        k = k + 1
      }
    } else {
      out.push(f)
    }
  }
  out
}

///|
fn parse_jsonl_row_indexed(
  layout : RecordLayout,
  index : RowKeyIndex,
  line : String,
) -> Result[Map[String, CellValue], String] {
  // 模板布局的声明别名/下标查询一次建表，之后每键 O(1)（review25 性能）。
  let template_idx = if layout_is_odo_template(layout) {
    Some(build_declared_index(layout))
  } else {
    None
  }
  // **重复键必须拒绝**（2026-12-13 第十五轮评审 R1）：`@json.parse` 对同一
  // 对象里的重复键取「后写覆盖先写」，损坏的声明会凭空消失、exit 0。
  //
  // **判据交给解析器自己**（J3，2026-12-14 第十六轮评审）：R1 的修法是在入口前
  // 对整行做一遍 `jsonl_duplicate_key_error`，正常（无重复键）行也要付
  // 「每个键一次 `to_owned` + 一次 Map 写」—— 第十六轮的量化是 5000 行 × 20
  // 字段（220 B/行）124.5 ms → 186.5 ms（+49.8%），成本随「行数 × 键数」而
  // 不是字节数增长，说明它付的是分配，不是扫描。`reject_duplicate_keys=true` 让
  // core/json 在建对象 map 时顺手 `map.contains(name)`：一次哈希查询、零额外
  // 分配，判重融进解析器本来就要走的那一趟。
  //
  // **只有**它真报 `DuplicateKey` 时才回头跑带位置与解码后键名的诊断扫描，
  // 因此 R1 的消息（键名 + 两处字符位置 + 按解码后名字比较）逐字不变。
  //
  // 顶层不是对象时不启用判重：R1 的契约是「数组 / 标量 / 坏 JSON 照旧走既有
  // 错误路径」，`[{"k":1,"k":2}]` 必须报 `JSONL line must be an object`，
  // 判重不许抢在它前面。
  let top_is_object = jsonl_top_level_is_object(line)
  let parsed = try
    @json.parse(
      line,
      preserve_number_repr=true,
      reject_duplicate_keys=top_is_object,
    )
  catch {
    // **位置信息不许扔**（J2，2026-12-14 第十六轮评审）：三种坏 JSON（缺逗号
    // / 未闭合 / 前导零）曾输出逐字相同的 `invalid JSON`，而底层 `ParseError`
    // 自带 `Invalid character '…' at line 1, column 7` / `Unexpected end of
    // file` / `Invalid number 012 at line 1, column N` —— 信息本来就有，被
    // 这里的 catch 扔了。CLI 的前缀仍是 `encode: line N:`。
    DuplicateKey(_, key) =>
      match jsonl_duplicate_key_error(line) {
        Some(detail) => return Err(detail)
        // 诊断扫描器不认识的形态（R1 里它主动放权给 `@json.parse`）：判重是
        // 解析器给的结论，仍然要报错，只是位置改由解析器提供。
        None =>
          return Err(
            "duplicate key '\{escape_control_string_for_message(key)}': the same key is declared twice in one JSON object of this row (the later value would silently replace the earlier one)",
          )
      }
    e => return Err("invalid JSON: \{e.to_string()}")
  } noraise {
    v => v
  }
  match parsed {
    Object(obj) => {
      // **保留键白名单**（C3，2026-11-17 审计）：NEW-6 / CB-A4 承诺「`__` 键
      // 损坏必须报错，没有误伤面」，但此前只校验了**已认识的键的内容**，键名
      // 拼错（`__nibble` / `__tail_hexx`）会落进「未知字段」的宽容分支，旁路
      // 信息被静默丢弃、exit 0 —— 比内容损坏更隐蔽：字节悄悄换成默认写法。
      //
      // 误伤面为零有据：`lexer.mbt` 只让标识符以字母开头，COBOL 字段名不可能
      // 以 `_` 开头，所以「以 `__` 开头且不在白名单」只可能是损坏。
      // `__record_bytes` 是内存路径专用（decode 挂在结果 map 上、由
      // encode_record 消费），出现在 JSONL 里同样是损坏 —— JSONL 的原始字节
      // 载体是 `__tail_hex` / `__filler_hex` 加配套几何。
      for k in obj.keys() {
        if k.length() >= 2 &&
          k[0] == '_' &&
          k[1] == '_' &&
          !is_documented_reserved_key(k) {
          return Err(
            "unknown reserved key '\{escape_control_string_for_message(k)}' (documented keys: __nibbles, __float_hex, __tail_hex, __tail_gap, __filler_hex, __filler_gap)",
          )
        }
      }
      // **裸名歧义**（C9，2026-11-17 审计）：同一个裸名指向**多个不同字段**时，
      // 旧实现把值写进每一个（实测 `{"A":5}` 同时改写 R.G1.A 与 R.G2.A），
      // 而旁路键族（`__nibbles` / `__float_hex`）是「命中即 remove、先到先得」。
      // 两种口径都不对：前者把便利做成了批量赋值，后者让第二个字段的字节声明
      // 被无声丢弃。统一成「单命中照写、多命中报歧义」，文案点名歧义路径。
      //
      // 与 OCCURS 的区别：`05 A OCCURS 3` 的 `{"A":5}` **不是**歧义 —— 那是同一个
      // 字段的三个元素，语义是「后备第一项」（`field_value` / `only_first_indices`）。
      // 判定按「基路径」（`split_index_suffix` 去掉下标）去重，所以同一字段的
      // 多个展开元素只算一个 owner。
      let name_owners = index.name_owners
      let field_paths = index.field_paths
      // 去下标后的**基路径集合**（CB-33）：`R.A` 本身不是任何字段的完整
      // 路径（展开出来的键是 `R.A(1)`），但它作为「裸路径」是合法的取值
      // 写法（`field_value` 的第 2 条路径，`occurs_bare_path_test` 锁着）。
      // 认键时要认它，否则 `{"R.A":5}` 会被当成笔误。
      let base_paths = index.base_paths
      let ambiguity_of = fn(k : String) -> String? {
        // 完整路径是精确键，永远不算歧义
        if field_paths.contains(k) {
          return None
        }
        match name_owners.get(k) {
          Some(owners) =>
            if owners.length() > 1 {
              Some(
                "field name '\{k}' is ambiguous: it matches \{owners.length()} different fields (\{owners.join(", ")}); use the full field path",
              )
            } else {
              None
            }
          None => None
        }
      }
      for k in obj.keys() {
        if k.length() >= 2 && k[0] == '_' && k[1] == '_' {
          // 保留键已由上面的白名单单独校验
          continue
        }
        match ambiguity_of(k) {
          Some(msg) => return Err(msg)
          None => ()
        }
        // **认不出的普通键必须报错**（CB-33，2026-11-30 第三十七轮）。
        //
        // 旧实现在这里只挡「歧义」，认不出的键走宽容分支：encode 只按
        // `layout.fields` 逐字段取值，多余键从头到尾没人读，于是
        //   {"T.A":"AB","T.G(1).A":"CD"}
        // 里的第二项被**无声丢弃**，exit 0，对应字节落成 0x40 —— 一个
        // 看起来完全合法的 EBCDIC 空格。这不是虚构的场景，而是本仓自己
        // 两套命名约定撞出来的日常事故：嵌套 OCCURS 写 `G(1).A`、组级
        // OCCURS 写 `G.A(1)`；用户按前一种直觉写组级 OCCURS 的键时，
        // 一份写错的 JSONL 会被当成「字段为空」的正常记录落盘。
        //
        // 与 README「绝不静默修正」同族，也与同一文件里 CB-A4 已做过一次
        // 的裁决同族：`__nibbles['X']` 指向不存在的字段要报错，凭的是
        // 「decode 写出的键恒为布局内字段」。普通键同理 —— 只是它还要
        // 容纳三条**合法**的宽容路径（都已在 `field_value` 里实现并被
        // `occurs_bare_path_test` 锁着），所以判据是「三条路径一条也指不到
        // 字段」：
        //   1. 完整路径 `R.A(1)`；
        //   2. 裸名 `{"A": ...}` —— COBOL 惯用写法；
        //   3. 裸路径 `{"R.A": ...}` —— 只服务第一项（`only_first_indices`），
        //      对应 `base_paths`（某个字段完整路径去掉下标后的形态）。
        // 三个都不在内的键，encode 从头到尾不会读它，只可能是笔误或用错
        // 了 OCCURS 的命名约定。
        let known = field_paths.contains(k) ||
          name_owners.contains(k) ||
          base_paths.contains(k) ||
          (match template_idx {
            Some(idx) => declared_index_target(idx, k) is Some(_)
            None => declared_key_target(layout, k) is Some(_)
          })
        if !known {
          return Err(
            "unknown field key '\{escape_control_string_for_message(k)}': this copybook has no field with that path or name (check OCCURS naming: every OCCURS dimension appends one canonical (i) subscript in declaration order to the full leaf path, e.g. G.A(1) for a leaf OCCURS and G.H.A(1)(1) for nested OCCURS)",
          )
        }
      }
      // 字节保真的旁路信息：`{"__nibbles": {"字段路径": {"sign": 12, "pad": 15}}}`
      // 见 render_jsonl / FIDELITY.md。没有这个键时行为与旧版完全一致。
      //
      // **内容损坏必须报错，不能静默降级**（NEW-6b，2026-11-08 审计）。
      // NEW-6 对 `__` 保留键的承诺是「损坏必须报错，没有误伤面」，
      // __tail_hex/__filler_hex/__float_hex 都照做，唯独这里的三种损坏
      // 形态曾被静默吞掉：整键非对象、条目非对象、半字节超出 0..15
      // （超域值会落进 encode 的默认分支丢掉符号 —— 与 __filler_hex
      // 损坏后静默写 0x40 完全同型）。这些键只可能来自 decode 的输出
      // 或蓄意构造，报错没有误伤面。
      let nibbles : Map[String, (Int32?, Int32?)] = Map([])
      match obj.get("__nibbles") {
        Some(Json::Object(nobj)) =>
          for k, jv in nobj {
            // 旁路键的裸名同样按 C9 的裁决收敛：多命中报歧义，不再先到先得。
            match ambiguity_of(k) {
              Some(msg) => return Err(msg)
              None => ()
            }
            match jv {
              Object(entry) => {
                // **条目里的子键只允许 sign / pad**（2026-12-09 审查）：
                // 旧实现只读这两个键，其余一律不管；于是把 `sign` 拼成
                // `Sign`/`sgin` 时，那半字节声明被静默吃掉、encode 落默认
                // 区号，字节改了而 exit 0。与同族的「整键非对象 / 条目非对象
                // / sign 超域 / sign 非数字」四类显式报错口径不一致。
                for ek, _ in entry {
                  if ek != "sign" && ek != "pad" {
                    return Err(
                      "__nibbles['\{escape_control_string_for_message(k)}'] has unknown key '\{escape_control_string_for_message(ek)}' (only 'sign' and 'pad' are accepted); a misspelled key would silently drop the nibble declaration",
                    )
                  }
                }
                let nib_val = fn(key : String) -> Result[Int32?, String] {
                  match entry.get(key) {
                    Some(Json::Number(v, repr~)) =>
                      // 半字节值域 0..=15：超域值（256、1e20 的饱和/回绕）
                      // 必须报错而不是静默落默认分支丢符号。
                      // 大数用 repr 原文报错；无 repr 的按 Double 形式。
                      if v != v.to_int64().to_double() ||
                        v.to_int64() < 0L ||
                        v.to_int64() > 15L {
                        let shown = match repr {
                          Some(r) => r
                          None => v.to_string()
                        }
                        Err(
                          "__nibbles['\{escape_control_string_for_message(k)}'].\{key} must be an integer in 0..=15, got \{escape_control_string_for_message(shown)}",
                        )
                      } else if key == "sign" &&
                        v.to_int64() != 10L &&
                        v.to_int64() != 11L &&
                        v.to_int64() != 12L &&
                        v.to_int64() != 13L &&
                        v.to_int64() != 14L &&
                        v.to_int64() != 15L {
                        // **sign 认 A/B/C/D/E/F**（2026-12-09 审查）：
                        // decode 的 zoned/packed 侧从 D2（2026-12-04）起
                        // 接受 IBM 的完整符号表 —— 正号 A/C/E/F、负号 B/D
                        // （IBM「Sign representation of zoned and
                        // packed-decimal data」），并把实际读到的半字节写进
                        // `__nibbles.sign`。旧白名单只放 C/D/F，于是
                        //     PIC S9(3) 喂 `F1 F2 A3`
                        //     → decode {"R.A":123,"__nibbles":{...,"sign":10}}
                        //     → encode 报 "must be one of 12/13/15"，exit 1
                        // 而同一份数据 `verify` 报 byte-identical：主工作流
                        // 对 IBM 合法数据直接拒收，两个入口结论相反。
                        let shown = match repr {
                          Some(r) => r
                          None => v.to_string()
                        }
                        Err(
                          "__nibbles['\{escape_control_string_for_message(k)}'].sign must be one of 10 (A), 11 (B), 12 (C), 13 (D), 14 (E), 15 (F); positives are A/C/E/F, negatives are B/D; got \{escape_control_string_for_message(shown)}",
                        )
                      } else {
                        Ok(Some(v.to_int()))
                      }
                    Some(Json::Null) | None => Ok(None)
                    Some(other) =>
                      Err(
                        "__nibbles['\{escape_control_string_for_message(k)}'].\{key} must be a number, got \{json_kind_name(other)}",
                      )
                  }
                }
                let sn = match nib_val("sign") {
                  Err(e) => return Err(e)
                  Ok(v) => v
                }
                let pn = match nib_val("pad") {
                  Err(e) => return Err(e)
                  Ok(v) => v
                }
                nibbles[k] = (sn, pn)
              }
              other =>
                return Err(
                  "__nibbles['\{escape_control_string_for_message(k)}'] must be an object of {sign?, pad?}, got \{json_kind_name(other)}",
                )
            }
          }
        Some(other) =>
          return Err(
            "__nibbles must be an object of {field: {sign?, pad?}}, got \{json_kind_name(other)}",
          )
        None => ()
      }
      // 取值顺序收敛在 `field_value`（C4）：完整路径 → 裸路径 → 裸名，且裸键
      // 只服务第一个元素。节编码 / 渲染 / 空洞判定共用同一个函数。
      let out : Map[String, CellValue] = Map([])
      for field in layout.fields {
        // **手工未展开的 OCCURS 按元素取键**（J1，2026-12-14 第十六轮评审）：
        // 与 `encode` 的 `occurs_element_values` **同一套键** —— `PATH(i)` 逐
        // 元素，裸路径 / 裸名只后备第一个元素。修复前这里只查 `field.path`
        // （`R.A`），于是 `decode` 写出的 `R.A(1..3)` 一个都读不到，三个元素
        // 静默落成空格（`C1 C2 C3` → `40 40 40`），而 `parse` 的键集合里也
        // 没有 `R.A(1)`，同一行先被自己拒收（"check OCCURS naming"，推荐的
        // 正是它拒收的写法）。
        if field.occurs > 1 {
          let mut k = 1
          while k <= field.occurs {
            let key = "\{field.path}(\{k})"
            let raw = match obj.get(key) {
              Some(v) => Some(v)
              None =>
                // 第一项的后备与 `occurs_element_values` 同源：都走
                // `field_value`（显式下标 → 裸路径 → 裸名）
                if k == 1 {
                  field_value(field, obj, field_paths)
                } else {
                  None
                }
            }
            match raw {
              None => ()
              Some(v) => {
                let elem : FieldLayout = { ..field, path: key, occurs: 1, }
                match jsonl_cell_from_json(elem, v) {
                  Ok(cv) => out[key] = cv
                  Err(e) => return Err(e)
                }
              }
            }
            k = k + 1
          }
          continue
        }
        match field_value(field, obj, field_paths) {
          None => ()
          Some(v) =>
            match jsonl_cell_from_json(field, v) {
              Ok(cv) => out[field.path] = cv
              Err(e) => return Err(e)
            }
        }
      }
      // 只在模板/缩小布局里补声明域键；普通布局字段循环已通过 field_value
      // 处理别名与全部上界键，补循环对每个裸键重复整树查找会平方退化
      // （review24 性能）。模板内先精确下标键、后裸别名，按 field_value
      // 优先级取值。
      if template_idx is Some(idx) {
        for k, jv in obj {
          if out.contains(k) || (k.length() >= 2 && k[0] == '_' && k[1] == '_') {
            continue
          }
          if split_index_suffix(k).1 != "" {
            match declared_index_target(idx, k) {
              Some(pair) => {
                let (target, pic) = pair
                let elem = synthetic_field_layout(target, pic)
                match jsonl_cell_from_json(elem, jv) {
                  Ok(cv) => out[target] = cv
                  Err(e) => return Err(e)
                }
              }
              None => ()
            }
          }
        }
        for k, _jv in obj {
          if out.contains(k) || (k.length() >= 2 && k[0] == '_' && k[1] == '_') {
            continue
          }
          match declared_index_target(idx, k) {
            Some(pair) => {
              let (target, pic) = pair
              if !out.contains(target) {
                let (base, _) = split_index_suffix(target)
                let picked = match obj.get(target) {
                  Some(j) => Some(j)
                  None =>
                    match obj.get(base) {
                      Some(j) => Some(j)
                      None => obj.get(last_name_segment(base))
                    }
                }
                match picked {
                  Some(jv) => {
                    let elem = synthetic_field_layout(target, pic)
                    match jsonl_cell_from_json(elem, jv) {
                      Ok(cv) => out[target] = cv
                      Err(e) => return Err(e)
                    }
                  }
                  None => ()
                }
              }
            }
            None => ()
          }
        }
      }
      // **超精度浮点旁路**（CB-21）：render_jsonl 在 HFP `COMP-2` 尾数低 3 位
      // 非零时写出 `{"字段路径": "<hex>"}`。这里还原成 `FloatRaw(数值, 原字节)`，
      // 让 encode 原样写回——否则「导出 JSON、编辑、导回」这条工作流会把
      // `41 80 00 00 00 00 00 01` 悄悄改成 `...00`。
      //
      // 数值取自同一行已解析的文本（字段值本身仍是近似 double），
      // 这样 `FloatRaw` 的 `f` 与 JSON 里看到的数字始终一致。
      let float_raw : Map[String, Bytes] = Map([])
      match obj.get("__float_hex") {
        Some(Json::Object(fobj)) =>
          for k, jv in fobj {
            // 与 __nibbles 同一口径（C9）：旁路键的裸名多命中即报歧义。
            match ambiguity_of(k) {
              Some(msg) => return Err(msg)
              None => ()
            }
            match jv {
              Json::String(h) =>
                match hex_to_bytes(h) {
                  Some(bs) => float_raw[k] = bs
                  None =>
                    return Err(
                      "__float_hex['\{escape_control_string_for_message(k)}'] is not valid hex (odd length or non-hex character): '\{escape_control_string_for_message(h)}'",
                    )
                }
              _ =>
                return Err(
                  "__float_hex['\{escape_control_string_for_message(k)}'] must be a hex string",
                )
            }
          }
        Some(other) =>
          return Err(
            "__float_hex must be an object of {field: hex}, got \{json_kind_name(other)}",
          )
        None => ()
      }
      for field in jsonl_expanded_fields(layout) {
        // __float_hex 只服务浮点字段：decode 只为 COMP-1/COMP-2 写这个键
        // （output.mbt 只在 FloatRaw 时发出）。其他字段上的条目保持未消费，
        // 由键对账统一报错，而不是给一条误导性的长度报错。
        let is_float_usage = match field.pic.usage {
          Comp1 => true
          Comp2 => true
          _ => false
        }
        if !is_float_usage {
          continue
        }
        let is_comp2 = match field.pic.usage {
          Comp2 => true
          _ => false
        }
        // 旁路键查找与字段值查询同款宽容度（CB-5）：先完整路径，失败
        // 回退裸名 —— 且裸名只服务摊平后的**第一项**（review18 F1：旧实现
        // 让同一个裸名被每个 OCCURS 元素各命中一次，首元素已给出下标键后
        // 裸值还会悄悄落到第二项）。
        let first_only = only_first_indices(split_index_suffix(field.path).1)
        let float_bypass = match float_raw.get(field.path) {
          Some(bs) => Some((field.path, bs))
          None =>
            if first_only &&
              (
                field.name == split_index_suffix(field.path).0 ||
                !field_paths.contains(field.name)
              ) {
              match float_raw.get(field.name) {
                Some(bs) => Some((field.name, bs))
                None => None
              }
            } else {
              None
            }
        }
        match float_bypass {
          Some((bkey, bs)) => {
            // **长度必须精确**（CB-A1，2026-11-10 审计）：decode 写出的
            // 旁路恒为 COMP-2 8 字节 / COMP-1 4 字节。短了会让下面的 HFP
            // 解码固定读 8/4 字节而越界 panic（没有任何业务错误信息的
            // 契约外第六态）；长了会被静默截断、按截断值重编码 exit 0
            // （`4180000000000001` + 8 字节零尾 → 写出 `4180000000000000`）。
            // 两种都是「损坏必须报错」要拒绝的形态，与奇数长度 / 非法
            // hex 字符的既有报错同一哲学。
            let want = if is_comp2 { 8 } else { 4 }
            if bs.length() != want {
              let kind = if is_comp2 { "COMP-2" } else { "COMP-1" }
              return Err(
                "__float_hex['\{bkey}'] must be exactly \{want} bytes for \{kind}, got \{bs.length()}",
              )
            }
            // 记账：该键已被布局内的浮点字段消费（CB-A4 对账用）。
            float_raw.remove(bkey)
            // 字段文本：Text 单元格直接用；**Float 单元格**是 57-68 行把
            // "NaN"/"±Infinity" 字符串解回的特殊值 —— 渲染回它的文本形式，
            // 让下面的非有限值分支能识别（否则 NaN 会被 parse_double 的
            // catch 兜底成 0.0，误判成「编辑成 0」而丢旁路）。
            //
            // **None 与「空文本」必须分开**（2026-11-12 审计）：只有这一行
            // 真的给出了字段值才算「有值」。旧实现用 `_ => ""` 把「没有这个
            // 键」和「值是一串解析不出数字的文本」合并成同一个空串，再被
            // parse_double 的 catch 兜成 0.0，于是
            // `{"__float_hex":{"R.D":"4180000000000001"}}` 被判成「用户把值
            // 编辑成了 0」，旁路当陈旧快照丢弃，encode 写出整片 0x00 ——
            // 声明的字节事实被静默换成 0.0，退出码 0、零提示。
            // **空串 = 没有值**（契约 A2，2026-11-12）：数值/浮点字段上的
            // `""` 表示「本行没有给这个字段值」，与 `null` / 缺键同义，
            // 绝不等于 0.0。文本字段的空串在 encode 侧另有语义（若干空格），
            // 但它不会走到这里 —— 本循环只处理 COMP-1/COMP-2。
            //
            // 旧实现把 `""` 交给 `parse_double`，异常被下面的
            // `catch { _ => 0.0 }` 兜成 0.0，于是与旁路字节解出的值比较时
            // 判成「用户把值编辑成了 0」，旁路当陈旧快照丢弃 → 整片 0x00。
            // **「真的没值」与「非法单元格」必须分开**（C4，第十四轮评审）。
            //
            // 旧实现的 `_ => None` 把两者合成同一个 `None`：
            //     {"R.F":true}                                  → exit 1（正确）
            //     {"R.F":true,"__float_hex":{"R.F":"4180…01"}} → exit 0，写旁路字节，
            //                                                    true 无声消失
            // 同一条 `true`，只因为多了一个旁路键就变成「通过」。`__nibbles`
            // 分支对同样的 `true` 保持不动、交给 encode 报错（`_ => ()`），
            // 两条旁路键的口径必须一致。
            //
            // 三档语义：
            //   - 缺键 / null / 空串 → `cell_absent`：本行没给值，旁路是唯一
            //     的字节事实（`__float_hex` 的既有契约，见上面那段注释）；
            //   - 文本 / Float → 有值，走「值感知」一致性判定；
            //   - 其它（Bool，以及理论上可能出现的 Int / Decimal / Bytes）→
            //     `cell_invalid`：**保留原单元格、不物化旁路**，让 encode 用
            //     既有的 "expected a numeric value, got a non-numeric cell"
            //     报错 —— 非法值不能因为旁边有一条字节声明就被放过。
            let mut cell_absent = false
            let mut cell_invalid = false
            let value_text : String? = match out.get(field.path) {
              None | Some(Null) => {
                cell_absent = true
                None
              }
              Some(Text(s)) =>
                if s.length() == 0 {
                  cell_absent = true
                  None
                } else {
                  Some(s)
                }
              Some(Float(f)) =>
                Some(
                  if f.is_nan() {
                    "NaN"
                  } else if f == 1.0 / 0.0 {
                    "Infinity"
                  } else if f == -1.0 / 0.0 {
                    "-Infinity"
                  } else {
                    format_json_number(f)
                  },
                )
              // 非法标量单元格：不是「这一行没有值」。
              Some(_) => {
                cell_invalid = true
                None
              }
            }
            // 非有限值先于 parse_double：`parse_double("NaN")` 抛异常，catch
            // 兜底给 0.0 会让 NaN 误判成「编辑成 0」而丢掉整条旁路。
            let mut valid_float_text = true
            let f : Double = match value_text {
              None => 0.0
              Some(text) =>
                if text == "NaN" {
                  0.0 / 0.0
                } else if text == "Infinity" {
                  1.0 / 0.0
                } else if text == "-Infinity" {
                  -1.0 / 0.0
                } else {
                  try @string.parse_double(text) catch {
                    _ => {
                      valid_float_text = false
                      0.0
                    }
                  } noraise {
                    x => x
                  }
                }
            }
            // **值感知**（RJ-3b，2026-11-06 组委会验收意见）：
            // `__float_hex` 只在它与字段值**一致**时才生效 —— 即原始字节
            // reinterpret 回来的数与文本描述的是同一个值。不一致说明用户
            // **编辑了值**而旁路是 decode 时的旧快照：`{"R.D":9,
            // "__float_hex":{"R.D":"4180000000000001"}}`（原值 8.0+ulp 改成 9）
            // 必须按 9 编码，而不是被旧字节静默覆盖成 8.0+ulp —— 那是
            // 「编辑不生效」，与 CB-16 在视图通道上的教训同族。
            //
            // 一致性判定不能比 double 相等：8.0+ulp 的原始字节解出的 f 就是
            // 文本 "8" 的 double（文本本来就是这个近似值），比 double 会把
            // 真 CB-21 场景误判成"一致"从而失效。
            //
            // **一致性判据**（RJ-3b）：旁路字节 reinterpret 回来的 double，
            // 与字段文本解析出的 double，是否描述同一个数值。
            //
            // 为什么不比「文本重编码出的字节 vs 旁路字节」：CB-21 的旁路
            // 存在的理由恰恰是**字节 ≠ 数值**（56 位尾数塞不进 53 位 double，
            // 文本 "8" 是 `41 80 …01` 的近似）——按字节比会让真正的旁路场景
            // 全部失效。比数值则两边都是 double：CB-21 场景文本 "8" 与字节
            // 解出的 8.0 相等（旁路生效）；用户把值改成 9 后 8.0+ulp ≠ 9.0
            // （旁路过时，编辑生效）。
            //
            // NaN 特判：文本 "NaN" 解析不出数值，但 decode 写 "NaN" 的前提
            // 就是字节本身非有限 —— 文本与字节都不有限即视为一致（符号位与
            // payload 仍由旁路字节保真）。
            let mut raw : UInt64 = 0UL
            // 长度已在入口精确校验为 want（CB-A1），这里不会越界。
            for i = 0; i < want; i = i + 1 {
              raw = (raw << 8) | bs[i].to_int().to_uint64()
            }
            // **用与 decode 相同的解释函数**读旁路字节：HFP 字节必须按 HFP
            // 解（`41 80 …01` 按 HFP 是 8.0+ulp → 舍入 8.0；按 IEEE double
            // 解则是 ~1e-309 的垃圾，两个世界不能混）。IEEE 字节按位模式
            // reinterpret（NaN 场景 payload 也原样保留）。
            let byte_value : Double = if layout.float_mode == Hfp {
              // HFP 字节走 decode 同款解释（`41 80 …01` 按 HFP ≈ 8.0；
              // 按 IEEE double 解释则是 ~1e-309 的垃圾，两个世界不能混）
              if is_comp2 {
                hfp_decode_long(Bytes::from_array(bs.to_array()))
              } else {
                hfp_decode_short(Bytes::from_array(bs.to_array()))
              }
            } else if is_comp2 {
              raw.to_int64().reinterpret_as_double()
            } else {
              Float::reinterpret_from_int(raw.to_int()).to_double()
            }
            // ±Inf 的文本与字节都是 Inf，走 equal_values 自然成立；
            // NaN 的 payload 与符号位文本表示不了，`both_nan` 视作一致。
            //
            // **没有值就没有竞争的编辑**（2026-11-12 审计）：旁路键是字节层的
            // 真值，行里既然没给数值，就按声明的字节原样写回 —— 与
            // `__tail_hex` / `__filler_hex` 无条件还原同一规则。有值时才走
            // 「值一致保留旁路、值被编辑则编辑生效」的判定。
            let consistent = valid_float_text &&
              (if is_comp2 && layout.float_mode == Hfp {
                match value_text {
                  Some(text) =>
                    hfp_comp2_text_matches_bytes(text, byte_value, bs)
                  None => false
                }
              } else if f.is_nan() && byte_value.is_nan() {
                true
              } else if f == 0.0 && byte_value == 0.0 {
                // +0 与 -0 数值相等但字节身份不同：文本显式改符号时必须
                // 让编辑生效，否则旁路把用户的 -0 → 0（或反向）静默盖回去
                // （review19）。
                (f.reinterpret_as_int64() < 0L) ==
                (byte_value.reinterpret_as_int64() < 0L)
              } else {
                f == byte_value
              })
            if cell_invalid {
              // **非法单元格不物化旁路**（C4）：保留原单元格（Bool / Bytes…），
              // 交给 `encode_float_bytes` 报既有的
              // "expected a numeric value, got a non-numeric cell"。
              // 旁路键在这里已经 `remove` 过，不会掉进末尾的键对账。
              ()
            } else if cell_absent {
              // **重定义视图的「没有值」不物化**（第十二轮评审 E2，与
              // `__nibbles` 的 null 守卫同一条规则）：视图的 null / 缺键 /
              // 空串在契约里都是「这一段我不写，字节由主视图决定」（API.md §6
              // 的视图跳过 / A2 的 null 语义）。旧实现无条件
              // `out[field.path] = FloatRaw(byte_value, bs)`，于是
              // `{"R.M":"ZZZZZZZZ","R.V.F":null,"__float_hex":{…}}` 用 decode
              // 的旧字节把 M 的编辑整段覆盖，exit 0、零提示。
              //
              // 非视图浮点字段保持原行为：旁路键是字节真值，行里没给值就按
              // 声明的字节写回（`jsonl_float_hex_absent_value_test` 锁着）。
              // 视图跳过写入后若暴露了无载体空洞，`encode_record` 的
              // `report.open_gaps` 会按 InvalidBypass 报出来，不会静默补 0x40。
              if !field.is_redefining {
                out[field.path] = FloatRaw(byte_value, bs)
              }
            } else if consistent {
              if is_comp2 && layout.float_mode == Hfp {
                match value_text {
                  Some(text) =>
                    if float_decimal_text_equals_display(text, byte_value) {
                      // 显示值的等价写法：旁路字节是唯一能还原非 canonical
                      // HFP 精度的载体，保留 FloatRaw。
                      out[field.path] = FloatRaw(f, bs)
                    } else {
                      // 精确十进制文本与旁路字节一致但不是 decode 的近似
                      // 显示文本：保留 Text，render/encode 才能原文保真
                      // （review21）。
                      out[field.path] = Text(text)
                    }
                  None => out[field.path] = FloatRaw(f, bs)
                }
              } else {
                out[field.path] = FloatRaw(f, bs)
              }
            } else if !valid_float_text {
              // 非法文本没有可与旁路比较的数值。保留 Text，让 encode_float
              // 走既有的显式错误；catch 用的占位 0.0 绝不能取得字节真值。
              match value_text {
                Some(text) => out[field.path] = Text(text)
                None => ()
              }
            } else {
              // 编辑后的值：丢弃过时旁路，按文本数值走普通编码。保留原始
              // Text（而非重新 parse 成 Double）：HFP COMP-2 / binary32 的
              // 精确十进制编辑需要一次舍入（review20）。
              match value_text {
                Some(text) => out[field.path] = Text(text)
                None => out[field.path] = Float(f)
              }
            }
          }
          None => ()
        }
      }
      // 把旁路 nibble 附回到对应字段：能解析成十进制的，直接产出带 nibble
      // 的 Decimal（scale 已按字段对齐），这样编码器拿到的就是带原始
      // 半字节的值，「decode → JSONL → encode」也能逐字节还原。
      // 解析不出来（例如浮点字段的 "Infinity"）就保持原 CellValue。
      //
      // **值感知**（RJ-3a，2026-11-06 组委会验收意见）：`__nibbles` 只在
      // 它与字段文本**一致**时才生效。不一致说明用户编辑了值 ——
      // `{"R.N":25,"__nibbles":{"R.N":{"sign":13}}}`（原值 -25 改成 +25）
      // 必须编出 `F0 F2 C5`（正号），而不是被旧符号半字节压成 `F0 F2 D5`
      // —— 那是「改正数仍写负数」，与 CB-16 在视图通道上的教训同族。
      //
      // 一致性判定：符号半字节若为 0xD（负），文本必须也描述负数；
      // 0xC/0xF（正）时文本必须非负。**零的豁免（CB-2）只保护 `"-0"`**：
      // decode 对负零写出的文本恒为 `"-0"`（CLI 实测），JSON 词法吞负号
      // 只发生在「读取」侧；因此文本 `"-0"` + sign 13 是原样往返，保持
      // 旁路优先。而文本 `"0"` + sign 13 **不可能是 decode 的输出** ——
      // 它只能是编辑（用户把 -0 改成 +0 而行尾旁路键被文本编辑器原样
      // 保留）或下游系统的显式规范化，编辑必须生效（RJ-3a 补遗，
      // 2026-11-08 审计：旧豁免把 `"-0"` 与 `"0"` 一起豁免，编辑后的
      // 正零被静默翻回负零 `00 0D`）。
      for field in jsonl_expanded_fields(layout) {
        // 只有 zoned / packed 十进制有符号半字节与填充半字节。其它字段上的
        // `__nibbles` 保持未消费，交给末尾的键对账报错 —— 否则文本会被
        // 强行解析成 Decimal 并改写（2026-11-11 审计）。
        if !field_accepts_nibbles(field) {
          continue
        }
        // 旁路键查找与字段值查询同款宽容度（CB-5）：先完整路径，失败
        // 回退裸名 —— 裸名只服务第一项（review18 F1，与 field_value /
        // only_first_indices 同一判据）。命中即从 map 里移除（CB-A4 对账用：
        // 剩下来的键就是没有命中任何字段的损坏键）。
        let first_only = only_first_indices(split_index_suffix(field.path).1)
        let nib = match nibbles.get(field.path) {
          Some(np) => {
            nibbles.remove(field.path)
            Some(np)
          }
          None =>
            if first_only &&
              (
                field.name == split_index_suffix(field.path).0 ||
                !field_paths.contains(field.name)
              ) {
              match nibbles.get(field.name) {
                Some(np) => {
                  nibbles.remove(field.name)
                  Some(np)
                }
                None => None
              }
            } else {
              None
            }
        }
        match nib {
          Some((sn, pn)) => {
            // **pad 只在 COMP-3 有意义**（CB-A3，2026-11-10 审计）：非零
            // pad 是 packed 尾字节的高半字节，zoned 等其他用法根本没有
            // 这个位置——decode 从不为它们写 pad，非零 pad 只可能是损坏，
            // 静默忽略会让损坏的 JSONL 悄悄编出「看起来正常」的字节。
            // pad=0 是恒等值，任何用法都无害。
            match pn {
              Some(p) =>
                if p != 0 {
                  let is_comp3 = match field.pic.usage {
                    Comp3 => true
                    _ => false
                  }
                  if !is_comp3 {
                    return Err(
                      "__nibbles['\{field.path}'].pad applies only to COMP-3 fields, got \{p}",
                    )
                  }
                }
              None => ()
            }
            // **sign 13（D，负号）只能落在带符号字段上**（2026-11-15 审计）：
            // 无符号字段的 decode 恒拒负号（decode_zoned / decode_packed 的
            // unsigned 分支直接报 InvalidNumeric），sign=13 永远不是 decode
            // 的输出。静默收下的两条下游都不对：无符号 zoned 会被 encode 的
            // 「-0 归零」分支静默翻回 F（旁路声明的字节事实被吞，exit 0），
            // 无符号 COMP-3 会写出 decode 自己拒收的 `00 0D`（verify exit 1）
            // —— encode 的输出脱离 decode 可能的输出集合。sign=12 / 15
            // 保留：无符号 zoned 的 C 区号（P1-3：同一份数据按 S9 与 9 两种
            // copybook 解释）与未符号化的 F 都是 decode 的合法输出。
            // **B 与 D 都是负号**（C2，第十四轮评审）：判据收在
            // `sign_nibble_is_negative`，与 decode 的符号表同源。修复前这里
            // 只认 0xD，`sign: 11` 于是既不触发拒收、也不参与符号判定，
            // 无符号字段上 exit 0 写 `F0 F0 F0`（声明被静默丢弃）。
            //
            // 文案里的合法集合必须是 decode 真能产出的那些：无符号 zoned
            // 的内嵌符号位收 A/C/E/F，packed 收 C/F，因此合法集合是
            // 10/12/14/15 —— 旧文案的「12 (C) and 15 (F)」把 A 与 E 说成
            // 非法（decode 对无符号 `PIC 9(3)` 喂 `F1 F2 A3` 就产出 `sign:10`）。
            match sn {
              Some(nib) =>
                if sign_nibble_is_negative(nib) && !field.pic.signed {
                  return Err(
                    "__nibbles['\{field.path}'].sign \{nib} (\{if nib == 0xB { "B" } else { "D" }}, negative) applies only to signed fields: decode never writes a negative sign nibble for PIC 9 / unsigned COMP-3 (legal signs there are 10 (A), 12 (C), 14 (E) and 15 (F))",
                  )
                }
              None => ()
            }
            match out.get(field.path) {
              Some(Text(s)) =>
                match parse_decimal_with_scale(s, field.pic) {
                  Some(d) => {
                    // **符号以符号半字节为准**：0xB / 0xD 都是字节层的负号
                    // 事实（C2：判据与无符号守卫、物化写回同源）。文本 "-0"
                    // 在系数为 0 时是唯一能把符号带进 JSON 的形态（CB-2）；
                    // 只有它享受豁免。非零值仍由文本与半字节共同决定
                    // （文本写 `-123`，半字节写 D）。
                    let sn_negative = match sn {
                      Some(nib) => sign_nibble_is_negative(nib)
                      None => false
                    }
                    let zero = d.is_zero()
                    // 编辑检测：半字节说负、文本说正，两者矛盾 → 文本是
                    // 用户的编辑，旁路过时。零值上：文本 "0"（非 "-0"）
                    // + 0xD 同样矛盾 —— decode 原文不会是裸 "0"。
                    let zero_exempt = zero && s == "-0"
                    let edited = sn_negative && !d.negative && !zero_exempt
                    if edited {
                      // 编辑后的正数（含 -0 → +0）：sign_nibble 给 0xC
                      // （zoned/packed 正号的最常见形态）。给 None 会让
                      // encode 写 F 区号 —— 也合法（CB-12），但 C 是
                      // 「有符号字段的正号」，与字段声明 PIC S9 的语义更贴。
                      out[field.path] = Decimal(Decimal::{
                        coefficient: d.coefficient,
                        scale: d.scale,
                        negative: false,
                        sign_nibble: Some(0xC),
                        pad_nibble: pn,
                        wide_digits: d.wide_digits,
                      })
                    } else {
                      let negative = d.negative || sn_negative
                      out[field.path] = Decimal(Decimal::{
                        coefficient: d.coefficient,
                        scale: d.scale,
                        negative,
                        sign_nibble: sn,
                        pad_nibble: pn,
                        wide_digits: d.wide_digits,
                      })
                    }
                  }
                  None => ()
                }
              // **没有值 = 没有竞争的编辑**（2026-11-12 审计）：与
              // `__float_hex` / `__tail_hex` / `__filler_hex` 统一，旁路键
              // 就是字节真值。旧实现在这里 `_ => ()` 走掉，于是
              // `{"__nibbles":{"R.N":{"sign":13}}}`（行里没给 R.N 的值）
              // 声明的 0xD 被静默丢弃，encode 写出 `F0 F0 F0` / `00 0C`
              // —— 负号变成正号，exit 0、零提示。
              //
              // 系数按「未赋值存储 = 0」取零，符号与填充半字节按声明写回
              // （`PIC S9(3)` 的负零 = `F0 F0 D0`，COMP-3 的负零 = `00 0D`）。
              // 只处理 None/Null：其它非文本单元格（Int/Decimal/…）保持
              // 既有行为不动 —— 那才可能带着用户的编辑。
              //
              // **重定义视图的「没有值」不物化**（2026-11-13 审计）：视图的
              // `null` 在契约里是「这一段我不写，字节由主视图决定」（API.md §6
              // 的视图跳过 / A2 的 null 语义）。物化成一个负零数字就是**以视图
              // 身份覆盖主视图的字节** —— `{"R.M":123,"R.V":null,
              // "__nibbles":{"R.V":{"sign":13}}}` 修复前写出 `F0 F0 D0`，
              // 主视图的 123 被静默改成 −0，exit 0、零提示。
              //
              // 旁路键在查找阶段已被 `nibbles.remove` 消费，因此这里跳过
              // 不会落进末尾的键对账（不会报 "does not match any field"）。
              Some(Null) | None =>
                if !field.is_redefining {
                  out[field.path] = Decimal(Decimal::{
                    coefficient: 0L,
                    scale: field.pic.scale,
                    // **B 与 D 都是负号**（C2）：修复前这里只认 13，
                    // `sign: 11` 被当成正号，encode 走默认分支写 0xC ——
                    // 声明的 0xB 静默变成 C（`F0 F0 B0` → `F0 F0 C0`）。
                    negative: match sn {
                      Some(nib) => sign_nibble_is_negative(nib)
                      None => false
                    },
                    sign_nibble: sn,
                    pad_nibble: pn,
                    wide_digits: None,
                  })
                }
              _ => ()
            }
          }
          None => ()
        }
      }
      // **键对账**（CB-A4，2026-11-10 审计）：上面两轮按字段消费时把命中
      // 的键从 map 里移除，这里还剩着的键要分两类：
      //   - 指向**不存在字段**（或浮点键落在非浮点字段上）→ 损坏，报错。
      //     decode 写出的键恒为布局内字段，静默忽略会让符号/原始字节
      //     信息无声丢失。
      //   - 指向**真实字段**但被同字段的路径键遮蔽（CB-5：裸名与路径
      //     同时出现时路径优先）→ 合法冗余，沿用字段值同键双写的宽容。
      let nib_known = fn(k : String) -> Bool {
        for f in jsonl_expanded_fields(layout) {
          let name_ok = f.name == k &&
            only_first_indices(split_index_suffix(f.path).1)
          if (f.path == k || name_ok) && field_accepts_nibbles(f) {
            return true
          }
        }
        false
      }
      let float_known = fn(k : String) -> Bool {
        for f in jsonl_expanded_fields(layout) {
          let is_float = match f.pic.usage {
            Comp1 => true
            Comp2 => true
            _ => false
          }
          let name_ok = f.name == k &&
            only_first_indices(split_index_suffix(f.path).1)
          if (f.path == k || name_ok) && is_float {
            return true
          }
        }
        false
      }
      for k in nibbles.keys() {
        if !nib_known(k) {
          return Err(
            "__nibbles['\{escape_control_string_for_message(k)}'] does not match any field in this copybook",
          )
        }
      }
      for k in float_raw.keys() {
        if !float_known(k) {
          return Err(
            "__float_hex['\{escape_control_string_for_message(k)}'] does not match any COMP-1/COMP-2 field in this copybook",
          )
        }
      }
      // 尾部字节旁路（CB-9）：render_jsonl 写出的 `__tail_hex` 在这里还原成
      // Bytes，键名不变，由 encode_record 在写完全部字段后原样回填到
      // 「只有重定义视图覆盖」的空洞区间。没有这个键时行为与旧版完全一致。
      match obj.get("__tail_hex") {
        Some(Json::String(h)) =>
          match hex_to_bytes(h) {
            Some(bs) => out["__tail_hex"] = Bytes(bs)
            None =>
              return Err(
                "__tail_hex is not valid hex (odd length or non-hex character): '\{escape_control_string_for_message(h)}'",
              )
          }
        Some(_) => return Err("__tail_hex must be a hex string")
        None => ()
      }
      // **空洞几何旁路**（B1，2026-11-12）：`__tail_gap` / `__filler_gap`
      // 写出空洞的**区间**，让 encode 能按绝对位置映射快照（只带字节序列时
      // 长度只能证明字节数对，证明不了位置对）。规范成 `"6:10;4:6"` 存进
      // 行映射 —— `CellValue` 没有区间变体，encode 端按同一格式还原。
      for key in ["__tail_gap", "__filler_gap"] {
        match obj.get(key) {
          None => ()
          Some(j) =>
            match parse_gap_intervals(key, j, layout.byte_length) {
              Ok(spec) => out[key] = Text(spec)
              Err(e) => return Err(e)
            }
        }
      }
      // 中部空洞旁路（P1-2）：render_jsonl 写出的 `__filler_hex` 在这里
      // 还原成 Bytes，由 encode_record 在写完全部字段后回填 FILLER 区。
      // 没有这个键时行为与旧版完全一致。
      //
      // **内容损坏必须报错，不能静默降级**（NEW-6，2026-11-04 审计）。
      // 旧实现解析失败走 `None => ()`，于是把 `__filler_hex` 改成奇数长度的
      // "e" 之后 encode 仍 exit 0，对应字节被写成 0x40 —— 文件截断/传输损坏
      // 之后，「无损往返」变成静默改字节，用户毫无信号。
      // 这些键都以 `__` 开头：它们只可能来自 decode 的输出或蓄意构造，
      // 报错没有误伤面（不像未知字段那样要容忍手写 JSON 的额外键）。
      match obj.get("__filler_hex") {
        Some(Json::String(h)) =>
          match hex_to_bytes(h) {
            Some(bs) => out["__filler_hex"] = Bytes(bs)
            None =>
              return Err(
                "__filler_hex is not valid hex (odd length or non-hex character): '\{escape_control_string_for_message(h)}'",
              )
          }
        Some(_) => return Err("__filler_hex must be a hex string")
        None => ()
      }
      Ok(out)
    }
    _ => Err("JSONL line must be an object")
  }
}

///|
/// 解析并校验空洞几何旁路键（B1，2026-11-12）：`"__tail_gap":[[6,10]]`。
///
/// 返回规范串 `"6:10"` / `"4:6;8:10"`，encode 端按同一格式还原区间。
///
/// 校验三条：每项必须是 `[start, end]` 二元数组、两个偏移都是
/// `0..=byte_length` 内的整数、`start < end`。损坏必须报错而不是静默丢弃 ——
/// 与 `__tail_hex` / `__filler_hex` 同族（NEW-6）：这些键只来自 decode 的
/// 输出或蓄意构造，报错没有误伤面。**没有这个键时行为与旧版完全一致**，
/// 这是旧 JSONL 迁移的前提。
fn parse_gap_intervals(
  key : String,
  j : Json,
  byte_length : Int32,
) -> Result[String, String] {
  match j {
    Json::Array(items) => {
      let parts : Array[String] = []
      // 上一区间的 end，用于校验升序且不重叠（与 encode 的 gap_spec_canonical
      // 同源判据）。乱序/重叠几何若被接受，render 会静默丢弃整条载体 —— 与
      // encode 明确拒绝相反，故在解析期就拒绝（review32）。
      let mut prev_end = -1
      for it in items {
        match it {
          Json::Array(pair) => {
            if pair.length() != 2 {
              return Err(
                "\{key} entries must be [start, end] pairs, got \{pair.length()} element(s)",
              )
            }
            let vals : Array[Int32] = []
            for p in pair {
              match p {
                Json::Number(v, repr~) => {
                  let vi = v.to_int64()
                  if vi.to_double() != v ||
                    vi < 0L ||
                    vi > byte_length.to_int64() {
                    let shown = match repr {
                      Some(r) => r
                      None => v.to_string()
                    }
                    return Err(
                      "\{key} offsets must be integers in 0..=\{byte_length}, got \{shown}",
                    )
                  }
                  vals.push(vi.to_int())
                }
                other =>
                  return Err(
                    "\{key} offsets must be numbers, got \{json_kind_name(other)}",
                  )
              }
            }
            let s = vals[0]
            let e = vals[1]
            if s >= e {
              return Err(
                "\{key} interval [\{s}, \{e}) must be non-empty (start < end)",
              )
            }
            // 与 encode 的 gap_spec_canonical 同源：只挡**重叠**（s < prev_end）。
            // 首尾相接（s == prev_end）由 parse 放行、留给 encode 的语义判据
            // （gap_spec_maximal 的「相邻必合并」与「几何不能覆盖已写字节」）
            // 处理 —— 这是本项目既定的两阶段校验（见 jsonl_tail_gap_occurs_view_test
            // 的「多区间带中洞」用例：parse 接受、encode 拒收）。旧判据只挡
            // s < prev_end 之外的乱序，这里补上乱序（s < prev_end 已含乱序与重叠）。
            if s < prev_end {
              return Err(
                "\{key} intervals must be strictly ascending and non-overlapping, got [\{s}, \{e}) after ending at \{prev_end}",
              )
            }
            prev_end = e
            parts.push(s.to_string() + ":" + e.to_string())
          }
          other =>
            return Err(
              "\{key} must be an array of [start, end] pairs, got \{json_kind_name(other)}",
            )
        }
      }
      Ok(parts.join(";"))
    }
    other =>
      Err(
        "\{key} must be an array of [start, end] pairs, got \{json_kind_name(other)}",
      )
  }
}

///|
/// 小写/大写十六进制串 → Bytes。长度非偶或含非十六进制字符返回 None。
fn hex_to_bytes(h : String) -> Bytes? {
  let cs = h.to_array()
  if cs.length() % 2 != 0 {
    return None
  }
  fn nib(c : Char) -> Int32? {
    if c >= '0' && c <= '9' {
      Some(c.to_int() - '0'.to_int())
    } else if c >= 'a' && c <= 'f' {
      Some(c.to_int() - 'a'.to_int() + 10)
    } else if c >= 'A' && c <= 'F' {
      Some(c.to_int() - 'A'.to_int() + 10)
    } else {
      None
    }
  }
  let out : Array[Byte] = []
  let mut i = 0
  while i < cs.length() {
    let hi = nib(cs[i])
    let lo = nib(cs[i + 1])
    match (hi, lo) {
      (Some(a), Some(b)) => out.push(((a << 4) | b).to_byte())
      _ => return None
    }
    i = i + 2
  }
  Some(Bytes::from_array(out))
}

///|
/// JSON 值的种类名，用于「已知字段收到错误类型的值」的报错。
///
/// 只在报错路径调用，所以实现可以是简单的 match —— 目的不是给调用方
/// 一个可编程分类，而是让错误消息能说清「你给的是对象，这里要字符串」，
/// 而不是只丢一句 invalid。
fn json_kind_name(j : Json) -> String {
  match j {
    Object(_) => "an object"
    Array(_) => "an array"
    String(_) => "a string"
    Number(_, ..) => "a number"
    True => "true"
    False => "false"
    Null => "null"
  }
}

///|
/// 把十进制文本解析成 `Decimal`，scale 按字段的 PIC 对齐，
/// 并（由调用方）挂上原始半字节。
///
/// 只在 JSONL 旁路 nibble 存在时使用；解析失败返回 `None`，
/// 由调用方保持原有的宽容行为（把错误留给编码层报）。
fn parse_decimal_with_scale(s : String, pic : PicClause) -> Decimal? {
  match parse_decimal_text(s) {
    // 与 encode 的 Decimal 入口共用同一套恒等、零系数及溢出处理。
    // 这里不能复制一份按目标 scale 迭代的循环：PicClause 可手工构造，
    // 巨大 scale 配零系数会让 JSONL 解析在 encode 的 PIC 守卫前挂死。
    Some(d) =>
      match align_scale(d, pic.scale, 0) {
        Ok(aligned) => Some(aligned)
        Err(_) => None
      }
    None => None
  }
}

///|
/// 把 Double 渲染成 JSON number 的 `repr`（JSONL 导出与"手写 JSON 无 repr"
/// 两条路径共用）。
///
/// `42.0` → `"42"`，`12345.67` → `"12345.67"`（整数值折叠成不带小数点的形态）。
/// **非整数**值走 `Double::to_string()`，量级很大/很小时会是科学计数法
/// （`1e-7` → `"1e-7"`、`1e300` → `"1e+300"`）—— JSON number 允许这种写法，
/// 解析回来是同一个 double，字节往返不受影响；早期注释写的"不带科学计数法"
/// 只对整数值成立（2026-11-21 审计更正）。
///
/// **负零必须写成 `-0`**：`(-0.0).to_int()` 是 0，走整数折叠就把符号丢了，
/// 而 `Decimal{coefficient:0, negative:true}` 编码出的字节与正零不同
/// （zoned `F0 F0 D0` vs `F0 F0 F0`，packed `00 0D` vs `00 0C`）。CB-2 正是
/// 在这一步把负零变成正零，于是 verify（内存路径）与 JSONL 路径互相矛盾。
fn format_json_number(d : Double) -> String {
  // Double 的符号位是 ±0 唯一的区别；reinterpret 成 Int64 后最高位即符号位。
  if d == 0.0 {
    return if d.reinterpret_as_int64() < 0L { "-0" } else { "0" }
  }
  // 整数值直接去掉小数点
  if d == d.to_int().to_double() {
    return d.to_int().to_string()
  }
  d.to_string()
}

///|
/// 把**指数记法**的十进制字面量展开成定点十进制串（无损、纯字符串搬移）。
///
/// RFC 8259 允许 `1.5E+2` / `1e-7` / `1.234567890123456789e20` 这些写法，而
/// 本仓的定点路径（`parse_decimal_text`）只认 `-?\d+(\.\d+)?`。旧代码在
/// 「原文不是定点形态」时回落到 `Double`，于是 19 位有效数字的金额经一次
/// 浮点中转被改成 17 位（`…678900` → `…680000`），exit 0、零提示 ——
/// 「定点数永远不经过 Double」的声明就这样被一条回落证伪。
///
/// 这里只做拆位与移位：符号 + 尾数数字 + 指数 → 按指数挪小数点。
/// 不做任何浮点运算，因此展开结果与原字面量**逐位相同**。
///
/// 返回 `None` 的三种情况（都由调用方回落到旧行为，不改变既有能力）：
/// 1. 文本不是指数形态（没有 `e` / `E`）——不是本条要管的事；
/// 2. 形态不合法（尾数缺整数位、指数缺数字、尾部有多余字符）；
/// 3. 展开后长度超过 `max_expand_digits`：一份手写 JSONL 里的 `1e999999`
///    会把内存吃光，这种输入拒绝展开（宁可回落，也不让解析变成 DoS 面）。
let max_expand_digits : Int32 = 4096

///|
fn expand_exponent_decimal(s : String) -> String? {
  let cs = s.to_array()
  let n = cs.length()
  let mut i = 0
  let mut neg = false
  if i < n && (cs[i] == '-' || cs[i] == '+') {
    neg = cs[i] == '-'
    i = i + 1
  }
  let mant : Array[Char] = []
  let mut int_digits = 0
  let mut frac_digits = 0
  let mut seen_dot = false
  while i < n {
    let c = cs[i]
    if c >= '0' && c <= '9' {
      mant.push(c)
      if seen_dot {
        frac_digits = frac_digits + 1
      } else {
        int_digits = int_digits + 1
      }
      i = i + 1
    } else if c == '.' && !seen_dot {
      seen_dot = true
      i = i + 1
    } else {
      break
    }
  }
  // 尾数必须有整数位（JSON 的 `number` 语法要求小数点前至少一位）
  if int_digits == 0 {
    return None
  }
  // 没有指数部分：不归本函数管
  if i >= n || (cs[i] != 'e' && cs[i] != 'E') {
    return None
  }
  i = i + 1
  let mut exp_neg = false
  if i < n && (cs[i] == '-' || cs[i] == '+') {
    exp_neg = cs[i] == '-'
    i = i + 1
  }
  let mut exp = 0
  let mut exp_digits = 0
  while i < n && cs[i] >= '0' && cs[i] <= '9' {
    exp = exp * 10 + (cs[i].to_int() - 48)
    exp_digits = exp_digits + 1
    // 早退：`max_expand_digits` 之上再大的指数反正也展开不了，
    // 不要先把它算成一个荒谬的大数
    if exp > max_expand_digits * 2 {
      return None
    }
    i = i + 1
  }
  if exp_digits == 0 || i != n {
    return None
  }
  let total = mant.length()
  // 小数点应落在「从左端数第 point 位」（可 <= 0 或 >= total）
  let point : Int32 = if exp_neg {
    total - frac_digits - exp
  } else {
    total - frac_digits + exp
  }
  let out = StringBuilder()
  if neg {
    out.write_char('-')
  }
  if point <= 0 {
    // 0.000…digits
    if -point + 1 + total > max_expand_digits {
      return None
    }
    out.write_string("0.")
    for z = 0; z < -point; z = z + 1 {
      out.write_char('0')
    }
    for c in mant {
      out.write_char(c)
    }
  } else if point >= total {
    // digits000…
    if point > max_expand_digits {
      return None
    }
    for c in mant {
      out.write_char(c)
    }
    for z = total; z < point; z = z + 1 {
      out.write_char('0')
    }
  } else {
    let mut k = 0
    for c in mant {
      if k == point {
        out.write_char('.')
      }
      out.write_char(c)
      k = k + 1
    }
  }
  Some(out.to_string())
}
