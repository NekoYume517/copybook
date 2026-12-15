// 记录解码 —— EBCDIC 字节 → 类型化值
//
// ## 四条数字格式，四条互不相同的解码路径
//
// COBOL 的数值在存储层有四种完全不同的排布，任何一种读错都会得到
// "看起来合理但错误"的数字 —— 这正是大型机数据事故的典型形态：
//
// 1. **zoned decimal**（DISPLAY 数值）
//    每字节"一个完整数字"：低半字节是数字 0..9，高半字节是区号。
//    非末字节高半字节应为 0xF（`0xF1..0xF9` = 1..9）；
//    **末字节**高半字节是**符号**：0xC/0xF 正，0xD 负。
//    例：`S9(3)` 的 -123 是 `F1 F2 D3`。
//
// 2. **packed decimal**（COMP-3）
//    一字节两个数字；**末字节低半字节**是符号，高半字节是最后一个数字。
//    例：`S9(3)` 的 -123 是 `12 3D`（2 字节）。
//
// 3. **binary**（COMP / COMP-4 / BINARY）
//    大端定长整数（2/4/8 字节），有符号用补码。隐含小数由 scale 表达。
//
// 4. **浮点**（COMP-1 / COMP-2）
//    4 / 8 字节 IEEE 754 大端。
//
// ## 绝不静默修正
//
// 每个失败路径都返回带**绝对偏移**的 `DecodeError`：
//   - 记录短于 layout.byte_length → RecordTooShort
//   - zoned/packed 出现非 0..9 的半字节 → InvalidNumeric
//   - 文本字段出现非可打印 EBCDIC 字节 → InvalidEbcdic
//   - 字段区间越界（理论上不该发生，防御性检查）→ FieldOutOfBounds
//
// 不"猜"一个值、不跳过坏字段、不把非法字节当空格。

///|
/// 定点小数。
///
/// COBOL 数值的语义是 `coefficient × 10^-scale`，`negative` 单独存符号 ——
/// 不用 Double 承接，因为金额必须精确到分、且要能表示 -0（COBOL 区分 0 与 -0
/// 在某些比较场景下有意义）。
///
/// ## 为什么需要 `sign_nibble` / `pad_nibble`（字节保真）
///
/// 同一个数值在 COBOL 的 packed / zoned 存储里有**多种合法字节写法**：
///
/// | 值 | 合法字节（COMP-3, S9(4)） | 说明 |
/// |---|---|---|
/// | 1234 | `01 23 4C` | 正号 C（最常见） |
/// | 1234 | `01 23 4F` | 正号 F（IBM 对无符号字段写的，也被接受） |
/// | 1234 | `01 23 4D`？ | 否 —— D 是负号 |
/// | -1234 | `01 23 4D` | 负号 D（唯一写法） |
/// | 1234 | `01 23 4C` / `01 23 4F` | 4 位数字 + 填充 0 |
///
/// 若 decode 只留下"值是 1234、符号为正"，encode 就只能按**自己的偏好**
/// 写一个字节——原始记录里的 `F` 会被改成 `C`。数值对了，**字节不对**，
/// 于是 `decode → encode` 不再逐字节还原，「无损往返」就退化成「数值往返」。
///
/// 所以 decode 把**实际读到的**符号半字节与填充半字节一并带出来，
/// encode 优先沿用它们；调用方自己构造 `Decimal` 时才回落到默认写法。
/// `None` 表示"没有原始字节信息"（新建值 / 非十进制来源）。
///
/// ## 系数是任意精度十进制（2026-12-11 复审修订）
///
/// PACKED-DECIMAL 在 IBM `ARITH(EXTEND)` 下允许 1..31 位数字，
/// `PIC S9(31) COMP-3` 的合法值可以到 10^31 - 1 —— 远超 `Int64`（约 9.2e18）。
/// 旧实现把系数收在 `Int64` 里，于是 20..31 位的**合法数值**被拒收
/// （"packed decimal exceeds supported Int64 magnitude"），而同一份 copybook
/// 声明支持 31 位字段：声明与实现互相矛盾（复审意见 2）。
///
/// 现在系数有两条表示，由 `wide_digits` 二选一：
///
/// | 表示 | 何时使用 | 系数权威 |
/// |---|---|---|
/// | 窄：`coefficient : Int64` | 幅值能用 `Int64` 表示（含 `-2^63`，用 `Int64::MIN` + `negative`） | `wide_digits == None` |
/// | 宽：`wide_digits : String` | 幅值超出 `Int64`（20..38 位） | `wide_digits == Some` |
///
/// **不变式**（构造期保证，测试锁定）：
///   - `wide_digits` 为 `Some(s)` 时，`s` 只含 `'0'..'9'`、无前导零、
///     且不为 `"0"`；此时 `coefficient` 恒为 `0`（不是"忽略"，是**没有值**）。
///   - `wide_digits` 为 `None` 时，`coefficient` 是权威系数，允许为负
///     （兼容 `from_parts` 的旧用法：`negative` 是符号权威、系数是幅值载体）。
///
/// 读系数的公开入口是 `magnitude_digits()`（绝对值十进制串）与
/// `as_int64()`（窄表示才给 `Int64`）。直接读 `.coefficient` 的调用方必须先
/// 判 `wide_digits == None`；宽值上直接读会读到占位的 0，把 10^30 当成 0。
pub(all) struct Decimal {
  coefficient : Int64
  scale : Int32
  negative : Bool
  /// decode 读到的符号半字节（packed 的低半字节 / zoned 的高半字节）。
  /// 取值 C/D/F；`None` 表示没有原始信息，encode 用默认写法。
  sign_nibble : Int32?
  /// decode 读到的最左填充半字节（仅偶数位 packed，必须为 0）。
  pad_nibble : Int32?
  /// 宽系数：绝对值的十进制数字串（无前导零、不为 `"0"`）。
  /// `Some` 时 `coefficient` 恒为 0，本字段是唯一的系数权威。
  wide_digits : String?
}

///|
/// 系数幅值的位数上限：38。
///
/// 数据描述侧的位数上限是 31（IBM `ARITH(EXTEND)` 的 PACKED-DECIMAL /
/// numeric-edited 数字位上限）；38 是**值**（系数）的表示上限，与 GnuCOBOL 的
/// 38 位十进制算术同口径。scale 对齐后系数最多 38 位，超出报错，不截断。
let max_decimal_coefficient_digits : Int32 = 38

///|
/// 构造 Decimal（无原始字节信息；encode 会用默认符号写法 C / F）。
///
/// 窄构造：`coef` 是 `Int64`。超过 `Int64` 的系数走 `decimal_from_magnitude`。
pub fn Decimal::from_parts(coef : Int64, scale : Int32, neg : Bool) -> Decimal {
  {
    coefficient: coef,
    scale,
    negative: neg,
    sign_nibble: None,
    pad_nibble: None,
    wide_digits: None,
  }
}

///|
/// 构造 Decimal 并保留原始符号 / 填充半字节（decode 内部用，保证字节往返）。
fn decimal_with_nibbles(
  coef : Int64,
  scale : Int32,
  neg : Bool,
  sign_nibble : Int32?,
  pad_nibble : Int32?,
) -> Decimal {
  {
    coefficient: coef,
    scale,
    negative: neg,
    sign_nibble,
    pad_nibble,
    wide_digits: None,
  }
}

///|
/// 去掉十进制串的前导零；全零（或空串）返回 `"0"`。
fn strip_leading_zeros(s : StringView) -> String {
  let n = s.length()
  let mut i = 0
  while i < n && s[i] == '0' {
    i = i + 1
  }
  if i == n {
    "0"
  } else {
    s[i:].to_owned()
  }
}

///|
/// 十进制幅值串（可带前导零）→ 非负 `Int64`；超出 `Int64::MAX` 返回 `None`。
fn magnitude_to_int64(s : StringView) -> Int64? {
  let stripped = strip_leading_zeros(s)
  if stripped.length() > 19 {
    return None
  }
  let mut v : Int64 = 0L
  for ch in stripped {
    let digit = (ch.to_int() - '0'.to_int()).to_int64()
    if v > (9223372036854775807L - digit) / 10L {
      return None
    }
    v = v * 10L + digit
  }
  Some(v)
}

///|
/// 十进制幅值串（可带前导零）→ `UInt64`；超出 `2^64 - 1` 返回 `None`。
fn magnitude_to_uint64(s : StringView) -> UInt64? {
  let stripped = strip_leading_zeros(s)
  if stripped.length() > 20 {
    return None
  }
  let mut v : UInt64 = 0UL
  for ch in stripped {
    let digit = (ch.to_int() - '0'.to_int()).to_uint64()
    if v > (18446744073709551615UL - digit) / 10UL {
      return None
    }
    v = v * 10UL + digit
  }
  Some(v)
}

///|
/// 由十进制幅值串造 `Decimal`：装得进 `Int64` 就用窄表示，否则用宽表示。
///
/// `magnitude` 只允许 `'0'..'9'`（可带前导零）；位数上限由调用方在解析
/// 阶段把守（`max_decimal_coefficient_digits`）。
fn decimal_from_magnitude(
  magnitude : StringView,
  scale : Int32,
  negative : Bool,
  sign_nibble : Int32?,
  pad_nibble : Int32?,
) -> Decimal {
  let stripped = strip_leading_zeros(magnitude)
  match magnitude_to_int64(stripped) {
    Some(v) =>
      {
        coefficient: v,
        scale,
        negative,
        sign_nibble,
        pad_nibble,
        wide_digits: None,
      }
    None =>
      // `-2^63` 的幅值恰为 2^63，装不进 `Int64::MAX`，但 `Int64::MIN`
      // 这一个位模式能精确表达它（补码没有 +2^63，只有它）。
      if negative && stripped == "9223372036854775808" {
        {
          coefficient: -9223372036854775807L - 1L,
          scale,
          negative,
          sign_nibble,
          pad_nibble,
          wide_digits: None,
        }
      } else {
        {
          coefficient: 0L,
          scale,
          negative,
          sign_nibble,
          pad_nibble,
          wide_digits: Some(stripped),
        }
      }
  }
}

///|
/// 系数绝对值的十进制数字串（无前导零；零是 `"0"`）。
pub fn Decimal::magnitude_digits(self : Decimal) -> String {
  match self.wide_digits {
    Some(s) => s
    None => int64_abs_string(self.coefficient)
  }
}

///|
/// 系数是否走了宽表示（幅值超出 `Int64`）。
pub fn Decimal::is_wide(self : Decimal) -> Bool {
  match self.wide_digits {
    Some(_) => true
    None => false
  }
}

///|
/// 数值是否为零（`-0` 也是零）。
///
/// 宽表示不承载 0，但这里对 `"0"` 也认：判据是**幅值串**，不是字段状态。
pub fn Decimal::is_zero(self : Decimal) -> Bool {
  self.magnitude_digits() == "0"
}

///|
/// 窄表示的系数；宽表示返回 `None`。
///
/// 需要 `Int64` 的调用方（COMP 二进制、ODO 对象值、`CellValue::Int` 折叠）
/// 必须用它，而不是直接读 `.coefficient` —— 宽值的 `.coefficient` 是占位 0。
pub fn Decimal::as_int64(self : Decimal) -> Int64? {
  match self.wide_digits {
    Some(_) => None
    None => Some(self.coefficient)
  }
}

///|
/// Int64 的绝对值串。
///
/// `Int64::MIN` 的 `abs()` 回绕仍为负（二进制补码没有 +2^63），
/// `.abs().to_string()` 会输出负号、调用方再拼一个负号变成 "--..."。
/// 改用**先除后余**：|MIN| = 9223372036854775808 = (MIN/10) 的 abs × 10
/// + 8，两段都在 Int64 非负范围内。
fn int64_abs_string(v : Int64) -> String {
  if v == -9223372036854775807L - 1L {
    // MIN/10 = -922337203685477580，abs 后是高 18 位；余数 8 是末位。
    // 高位 × 10 会溢出，所以两段以字符串拼接而不是数值运算。
    "\{(-9223372036854775808L / 10L).abs()}8"
  } else {
    v.abs().to_string()
  }
}

///|
/// 渲染成字符串：`-1234567.89`、`0.005`、`42`。
///
/// 规则：
///   - scale == 0 → 不带小数点
///   - 整数部分不足时补前导 0（`0.005`，不是 `.005`）
///   - 小数部分**不裁掉尾随 0**：`1.20` 的 scale=2 就输出 `1.20`，
///     因为 COBOL 里 1.20 和 1.2 的存储宽度不同，报告应当忠实反映
///   - coefficient 为 0 时符号仍按 negative 输出（`-0.00`），与存储一致
pub fn Decimal::to_string(self : Decimal) -> String {
  // **scale 域护栏**（第四轮评审 api-F3）：`Decimal::from_parts` 是公开入口，
  // `|scale|` 可以到 Int32 的两端。旧实现在这里按 `|scale|` 分配：
  //   · `scale == Int32::MIN`：`-self.scale` 回绕成负数，两条分支的循环都
  //     一次不执行 —— 静默返回错值（`123` 而不是 1.23e-2147483648）；
  //   · `scale == ±2147483647`：wasm 上 `unreachable`（trap）；
  //   · `scale == 2e6`：真的分配 200 万字符（`render_table` 6 MB、
  //     `render_jsonl` 2 MB），`2e9` 就是 2 GB。
  // 与 `PicClause` 那条护栏（`pic_type_name` 印 `<PIC out of range>`）同一天
  // 立的规矩：越域就印一个**不可能与任何合法值混淆**的标记，绝不按 |scale|
  // 分配，也绝不静默回绕。上限取 4096：`PicClause` 的合法 scale 由类别推导
  // 且不超过 31，`Decimal` 的文档域是 38 位有效数字，4096 只可能来自手建。
  let max_render_scale : Int32 = 4096
  if self.scale > max_render_scale || self.scale < -max_render_scale {
    return "<Decimal scale \{self.scale} out of range>"
  }
  let sign = if self.negative { "-" } else { "" }
  // 系数的绝对值串：窄表示走 Int64，宽表示直接是数字串（20..38 位）。
  // 两条路径产出同一个形状，渲染逻辑不再关心系数存在哪里。
  let digits = self.magnitude_digits()
  // 负 scale（尾随 P 缩放位）：值 = 系数 × 10^|scale|，十进制右移补零。
  // `9(3)PP` 存 123 → scale=-2 → "12300"。
  //
  // **系数为 0 时值恒为 0，不补零**（CB-31）：`9(3)P(2)` 存 000 是
  // `0 × 10^2 = 0`，旧实现在这里也照常补两个零，产出 `"00"` —— 那既不是
  // 合法 JSON 数字（`{"R.A":00}`），数值上也错。后果是 `decode --format
  // jsonl` 的输出连自己的 `encode` 都吃不下（`line 1: invalid JSON`），
  // 而 `verify` 仍然报 byte-identical —— 一条自洽的假绿通道。
  // 正 scale 的零值不走这里：`9(3)V99` 存 0 渲染成 `0.00` 是既有契约
  // （`Decimal::to_string 各种形态` 锁着 `-0.00`），小数位是存储宽度，
  // 尾随 P 只是隐式缩放，不占位。
  if self.scale < 0 {
    if digits == "0" {
      return "\{sign}0"
    }
    let sb = StringBuilder()
    sb.write_string(sign)
    sb.write_string(digits)
    for i = 0; i < -self.scale; i = i + 1 {
      sb.write_char('0')
    }
    return sb.to_string()
  }
  if self.scale == 0 {
    return "\{sign}\{digits}"
  }
  // 小数位数多于系数位数时，左侧补 0（0.005 需要 "0" + "." + "005"）
  let padded = if digits.length() <= self.scale {
    let sb = StringBuilder()
    for i = 0; i < self.scale - digits.length() + 1; i = i + 1 {
      sb.write_char('0')
    }
    sb.write_string(digits)
    sb.to_string()
  } else {
    digits
  }
  let split = padded.length() - self.scale
  let int_part = padded[:split]
  let frac_part = padded[split:]
  "\{sign}\{int_part}.\{frac_part}"
}

///|
/// 一个字段的解码结果。
///
/// `Bool` 预留给未来的条件名（88 层）求值；当前解码器不产出它。
/// `Bytes` 用于 `REDEFINES` 的原始视图（需要按字节对外暴露时）。
pub(all) enum CellValue {
  Null
  Text(String)
  Int(Int64)
  Decimal(Decimal)
  Bool(Bool)
  Bytes(Bytes)
  /// IEEE 754 浮点（COMP-1 / COMP-2 专用；定点路径不产出它）
  Float(Double)
  /// 浮点 + **原始记录字节**（COMP-1 / COMP-2 专用）。
  ///
  /// 存在的理由（CB-21）：IBM HFP 的 `COMP-2` 尾数是 **56 位**，比 `Double`
  /// 的 53 位多 3 位。低 3 位非零的值读进 `Double` 必然按最近偶数舍入，
  /// 于是「decode → encode」不再是字节恒等——`41 80 00 00 00 00 00 01`
  /// 会退化成 `41 80 00 00 00 00 00 00`。这与 L1「字节级往返」承诺直接冲突，
  /// 而 `verify` 只能如实报 mismatch，用户没有任何办法保住原字节。
  ///
  /// 解法与 `Decimal.sign_nibble` / `__nibbles` 完全同构：decode 在这类
  /// 字段上**额外挂一份原始字节**，encode 优先原样写回；JSONL 通过保留键
  /// `__float_hex` 携带。`f` 仍是可读的近似值，不改变任何既有 API 语义。
  FloatRaw(Double, Bytes)
}

///|
/// 解码错误。每个变体都带**绝对字节偏移**（相对记录起点），
/// 便于在十六进制编辑器里直接定位。
///
/// 只 `derive(Debug)`：`derive(Eq)` 会刷 deprecation 警告，而测试里
/// 需要比较时用 `match` 更清晰（见 CONTRACT-FIX.md 修正 2）。
#derive(Debug)
pub(all) suberror DecodeError {
  /// 记录字节数不足，无法按 layout 解码
  RecordTooShort(Int32, Int32)
  /// 数据长度不是记录长度的整数倍：尾部残留 `trailing` 字节
  /// （`total` 总长、`record_length` 记录长度）。必须与 `RecordTooShort`
  /// 区分：残缺尾记录不是「记录太短」，否则消息会把一条 4 字节记录说成
  /// 只有 1 字节（CB-5）。
  RecordRemainder(Int32, Int32, Int32)
  /// 数字字段出现非法半字节 / 符号位
  InvalidNumeric(Int32, String)
  /// 文本字段出现不可打印的 EBCDIC 字节
  InvalidEbcdic(Int32, Int32)
  /// **NATIONAL（UTF-16BE）文本字段的非法字节形态**（2026-12-12 评审）。
  ///
  /// NATIONAL 和 `PIC X/A` 是两条不同的解码路径：`PIC X/A` 用
  /// `ebcdic_is_printable` 逐字节校验（`InvalidEbcdic`），NATIONAL 校验的是
  /// UTF-16BE 的**码元结构**（奇数字节、孤立/错序代理对、码元容量）。
  /// 旧实现把这类错误塞进 `InvalidNumeric`，于是 CLI 把一个根本没有数字的
  /// `PIC N` 字段报成 `invalid numeric at offset N: truncated UTF-16BE surrogate
  /// pair` —— 类别和文案都把排查方向指错（去看数值半字节，而问题在代理对）。
  /// 现在 NATIONAL 有独立类别，文案是 `invalid national text at offset N: …`。
  ///
  /// 追加变体（与 `RecordRemainder` / `EncodeFailed` / `TextNotEncodable` 同类），
  /// 不属于签名变更。`(offset, detail)`。
  InvalidNational(Int32, String)
  /// 字段区间越界（防御性检查，正常 layout 不会触发）
  FieldOutOfBounds(String, Int32, Int32)
  /// `roundtrip_check` 的**编码阶段**失败（CB-19）。
  ///
  /// 自检先解码、再编码，两个阶段都可能失败，但失败的含义完全不同：
  /// decode 失败说明**数据坏**，encode 失败说明**数值解出来之后无法再用
  /// 声明格式写回**（例如 HFP 的 56 位尾数超出 double、或解出的值超过
  /// HFP 上界）。旧实现让两个阶段的错误都从同一个 `DecodeError` 通道返回，
  /// CLI 因此把编码失败说成 "decode failed"，把归因指错了方向。
  ///
  /// 这个变体是**对 API 的追加**（与 `RecordRemainder` 同类），不属于签名
  /// 变更：既有调用方按 `DecodeError` 匹配时，未覆盖该分支会显式报错而不是
  /// 静默走错路径；`to_display` 已给出对应文案。
  EncodeFailed(String)
  /// 旁路键（`__tail_hex` / `__filler_hex`）的字节数与布局的空洞区间
  /// 不符（CB-A2，2026-11-10 审计）。decode 写出的旁路恒为精确空洞
  /// 字节集，长度不对只可能是损坏或蓄意构造——短缺曾被静默写成 0x40、
  /// 超长曾被静默忽略，两者都让「无损往返」变成 exit 0 的静默改字节。
  InvalidBypass(String)
  /// 文本值**写不出去**（C5，2026-11-17 起；0.1.13 扩面）。
  ///
  /// 三条触发路径，都是「文本路径」而不是「数值路径」：
  /// 1. cp037 表内存在、但 decode 会拒收的码点（C0 / DEL / C1 / U+00AD）；
  /// 2. cp037 表里根本没有的字符（`PIC X` 写中文）；
  /// 3. `PIC X/A` 的**宽度越界**（`text length 7 exceeds field width 4`）。
  ///
  /// 第 2、3 条在 0.1.13 之前走 `InvalidNumeric`，于是 CLI 把一个纯文本字段报成
  /// `invalid numeric at offset 0: text length 7 exceeds field width 4` —— 类别
  /// 把排查方向指错，且与本变体在同一个函数里并存（自相矛盾）。判据同 0.1.12
  /// 拆出 `InvalidNational` 那一条：类别要指向真正的失败机制。
  ///
  /// `(offset, detail)`：detail 里带字段路径与具体原因。
  TextNotEncodable(Int32, String)
  /// **`record_length` 参数非法**（review16 D6）。
  ///
  /// `decode_records` 的第三个参数是调用方给的记录长度。0 或负数不是「记录
  /// 太短」，而是**参数本身不成立**，旧实现借用
  /// `RecordTooShort(layout.byte_length, 0)`，于是：
  ///
  /// ```text
  /// decode_records(l, b"", 0)  → Err(record too short: expected 4 bytes, got 0)
  /// ```
  ///
  /// 用户被指向「去查数据文件」，而真正的毛病是命令行把 `0` 当成了记录长度。
  /// 类别要指向真正的失败机制（判据同 0.1.12 拆出 `InvalidNational`、0.1.13
  /// 拆出 `TextNotEncodable` 的那两条）。`(record_length, layout_byte_length)`：
  /// 后一项让消息能说明「这布局至少需要这么多字节」。
  ///
  /// 追加变体（与 `RecordRemainder` / `InvalidNational` 同类），不属于签名
  /// 变更：既有调用方按 `DecodeError` 匹配时，未覆盖该分支会显式报错而不是
  /// 静默走错路径；`to_display` 已给出对应文案。
  InvalidRecordLength(Int32, Int32)
  /// **批量编码时各行长度不一致**（2026-12-10 评审修复）。
  ///
  /// `OCCURS DEPENDING ON` 让每条记录的字节数由行里的对象值决定；`encode`
  /// 逐行重编译布局后再拼接，于是各行长度可以不同。但本工具只产出**定长
  /// 记录流**（没有 RDW/BDW），拼出来的文件连自家的 `decode` / `verify`
  /// 都读不回：
  ///
  ///   两行 CNT=2 / CNT=3 → 写出 6 字节 + 7 字节 = 13 字节，
  ///   `verify` 报 `data length 13 is not a multiple of record length 6`，
  ///   `decode` 报 `2 complete record(s) plus 1 trailing byte(s)`，
  ///   而 `encode` 自己 exit 0。
  ///
  /// 记录的语义是「一份数据文件里所有记录等长」，所以这里显式失败，而不是
  /// 产出一个只能靠再猜才能读回的文件。`(row_index, first_length, this_length)`。
  VariableRecordLength(Int32, Int32, Int32)
  /// **JSONL 行解析失败**（2026-12-10 评审：错误面收口）。
  ///
  /// `parse_jsonl_row` / `parse_jsonl_rows` 此前返回 `Result[_, String]` ——
  /// 全库唯一一处用裸字符串当错误的地方，调用方没法按类别匹配，也拿不到
  /// `to_display` 的统一文案。现在包成 `DecodeError`，detail 仍是原来那句
  /// 具体原因（未知键、旁路键字节数不符、歧义裸名、`invalid JSON` 等）。
  InvalidJson(String)
}

///|
/// `Show` 与 `to_display` 同源（2026-12-10 评审）。
///
/// `parse_jsonl_row` 的错误面从裸 `String` 改成 `DecodeError` 之后，测试与
/// 调用方的 `.unwrap()` 在失败时要打印这个值，于是需要 `Show`。工具链已把
/// `derive(Show)` 标成弃用（`deprecated_syntax`），所以手写这一行；实现直接
/// 复用 `to_display`，避免两套文案漂移。
pub impl Show for DecodeError with fn output(self, logger) {
  logger.write_string(self.to_display())
}

///|
pub fn DecodeError::to_display(self : DecodeError) -> String {
  match self {
    RecordTooShort(expected, actual) =>
      "record too short: expected \{expected} bytes, got \{actual}"
    RecordRemainder(total, record_length, trailing) =>
      if record_length <= 0 {
        // **`record_length == 0` 不许做除法**（review16 D1）。
        //
        // 这个变体此前无条件是 `total / record_length`：`DecodeError` 是
        // `pub(all) suberror`，任何调用方都能构造 `RecordRemainder(5, 0, 1)`，
        // 而 Int32 整除零点是 trap（整个过程 abort）。`Show` 直接复用本函数，
        // 于是**打印一个错误对象**就能把进程打死 —— 而那恰恰是已经出错、
        // 最需要看到文案的场合（`.unwrap()` 失败、日志、CLI 的 diag 路径）。
        //
        // 计数在数学上无定义，这里只说「不是整数倍」＋尾随字节数：
        // 后者是调用方唯一能据以行动的数。负的 `record_length` 同一条路
        // （`total / -1` 不崩，但会印出负数个「完整记录」，同样是编的）。
        "data length \{total} is not a multiple of record length \{record_length}: \{trailing} trailing byte(s)"
      } else {
        "data length \{total} is not a multiple of record length \{record_length}: \{total / record_length} complete record(s) plus \{trailing} trailing byte(s)"
      }
    InvalidNumeric(offset, detail) =>
      "invalid numeric at offset \{offset}: \{detail}"
    InvalidEbcdic(offset, byte) =>
      "invalid EBCDIC byte 0x\{hex2(byte)} at offset \{offset}"
    InvalidNational(offset, detail) =>
      "invalid national text at offset \{offset}: \{detail}"
    FieldOutOfBounds(field, offset, length) =>
      "field '\{field}' out of bounds: offset \{offset}, length \{length}"
    EncodeFailed(detail) => "encode failed after a successful decode: \{detail}"
    InvalidBypass(detail) => "invalid bypass key: \{detail}"
    TextNotEncodable(offset, detail) =>
      "text is not encodable at offset \{offset}: \{detail}"
    VariableRecordLength(row, first_length, this_length) =>
      "record \{row} is \{this_length} bytes but record 0 is \{first_length}: this tool writes fixed-length record streams only (OCCURS DEPENDING ON made the rows differ; RDW/BDW variable records are not supported)"
    InvalidJson(detail) => "invalid JSONL row: \{detail}"
    InvalidRecordLength(record_length, layout_length) =>
      "invalid record length \{record_length}: the record length must be a positive number of bytes, and this layout needs \{layout_length} byte(s) per record"
  }
}

///|
/// 两位数十六进制（大写、补零）—— 错误消息用。
fn hex2(v : Int32) -> String {
  let sb = StringBuilder()
  let hi = (v >> 4) & 0xF
  let lo = v & 0xF
  sb.write_string(hex_digit(hi))
  sb.write_string(hex_digit(lo))
  sb.to_string()
}

///|
/// 四位数十六进制（大写、补零）—— 错误消息里报码点用（C5）。
fn hex4(v : Int32) -> String {
  let sb = StringBuilder()
  sb.write_string(hex2((v >> 8) & 0xFF))
  sb.write_string(hex2(v & 0xFF))
  sb.to_string()
}

///|
fn hex_digit(v : Int32) -> String {
  if v < 10 {
    v.to_string()
  } else {
    match v {
      10 => "A"
      11 => "B"
      12 => "C"
      13 => "D"
      14 => "E"
      _ => "F"
    }
  }
}

///|
/// 十进制 `scale` 的合理上限（C11，2026-11-17 审计；2026-12-13 第十二轮修订）。
///
/// **依据**：普通数值 PIC（DISPLAY / COMP / COMP-5 / COMP-1/2）的存储位数上限
/// 是 18，所以任何 parser 可达的此类 pic 都满足 `|scale| <= 18`。PACKED-DECIMAL
/// / COMP-3 在 IBM `ARITH(EXTEND)` 下允许 1..31 位存储，scale（含前导 `P` 的
/// 隐含零位）也可以到 31 —— `PIC S9(10)V9(21) COMP-3` 是合法声明，旧的
/// `|scale| <= 18` 一刀切把 parser 自己读出来的 PIC 拒了。
///
/// `PicClause` / `FieldLayout` / `RecordLayout` 都是 `pub(all)`，手写 `scale`
/// 没有任何约束，而 `Decimal::to_string` 按 scale 逐位补零
/// （`for i < scale - digits.length() + 1`）：
///   - `scale = 2_000_000_000` → 十亿次字符串追加（挂死形态，无错误可循）；
///   - `scale = Int32::MIN`   → `-self.scale` 自身回绕成负数，循环一次不跑，
///     静默输出一个**没有小数部分**的错误字符串（比挂死更坏：看起来正常）。
///
/// **守卫位置**：放在「从 `PicClause` 产出 / 消费 `Decimal`」的入口
/// （`decode_field` / `encode_field`），不放进 `to_string`（它返回 `String`，
/// 无法报错）。手写 `Decimal`（不经 PicClause）直接调 `to_string` 的路径见
/// REPORT 的遗留一节。
const MAX_DECIMAL_SCALE : Int32 = 18

///|
/// PIC 的 scale 是否落在可支持区间（C11）。越界返回带位置的 `InvalidNumeric`。
///
/// **按类别与存储位数推导上界**（第十二轮评审 E5）：
///   - `Edited` / 字符类根本不产出 `Decimal`（编辑型走纯文本路径），scale 只是
///     显示元数据，不参与任何数值循环 → 完全跳过；
///   - `Numeric + Comp3`：ARITH(EXTEND) 的 31 位存储上限 → 上界 31；
///   - 其余 `Numeric`：COBOL 普通数值上限 18 位 → 上界 18。
/// 这样 parser 可达的每一种 PIC 都放行，而手建的 `scale = 2_000_000_000`
/// 仍在守卫内被拒。错误文案只说 PIC 声明，不再把 parser 的输出诬称为
/// 「hand-built PicClause」。
fn check_pic_scale(offset : Int32, pic : PicClause) -> DecodeError? {
  match pic.category {
    Numeric => ()
    _ => return None
  }
  let limit = match pic.usage {
    Comp3 | Display => 31
    _ => MAX_DECIMAL_SCALE
  }
  if pic.scale > limit || pic.scale < -limit {
    return Some(
      InvalidNumeric(
        offset,
        "PIC scale \{pic.scale} is outside the supported range [-\{limit}, \{limit}] for a \{pic.usage.name()} numeric item with \{pic.storage_digits} storage digit(s): decimal rendering would expand the scale unboundedly (DISPLAY / COMP-3 allow 31 digits under ARITH(EXTEND), other numeric PICTUREs 18)",
      ),
    )
  }
  None
}

///|
/// 从 `BytesView` 里取一段，越界返回 `None`（调用方转 FieldOutOfBounds）。
fn slice_at(record : BytesView, offset : Int32, length : Int32) -> BytesView? {
  if offset < 0 || length < 0 {
    return None
  }
  // 公开 RecordLayout 允许调用方手工给 offset/length；先 widening 再加，
  // 避免 Int32 最大值附近的 end 回绕后绕过越界检查并切出错误区间。
  let end = offset.to_int64() + length.to_int64()
  if end > record.length().to_int64() {
    return None
  }
  Some(record[offset:end.to_int()])
}

///|
/// 解码 zoned decimal（DISPLAY 数值）。
///
/// 默认符号在最后一字节的高半字节；SIGN LEADING 则在第一字节：
///   `F1 F2 F3` → +123    `F1 F2 D3` → -123    `F1 F2 C3` → +123
///
/// **SIGN SEPARATE** 时末尾（LEADING 则开头）还有一个独立的 EBCDIC 符号字节：
///   EBCDIC '+' = 0x4E，EBCDIC '-' = 0x60。数字部分全是 0xF 区号。
///
/// 校验：
///   - 所有数字字节的低半字节必须 ≤ 9
///   - 内嵌符号位置的高半字节必须是 0xC/0xD/0xF
///   - 其余数字字节的高半字节必须是 0xF，不接受重复写入的符号区号
///   - SIGN SEPARATE 的所有数字字节均必须是 0xF 区号
///
/// 无符号字段（`signed == false`）仍要接受 0xF，因为未符号化的 zoned 就是 0xF。
fn decode_zoned(
  bytes : BytesView,
  base_offset : Int32,
  signed : Bool,
  scale : Int32,
  sign_separate : Bool,
  sign_leading : Bool,
  blank_when_zero : Bool,
) -> Result[Decimal, DecodeError] {
  let n = bytes.length()
  if n == 0 {
    return Err(InvalidNumeric(base_offset, "empty zoned decimal field"))
  }
  // BLANK WHEN ZERO（CB-B7，2026-11-10 审计）：该字段取值 0 时主机落盘是
  // **全空格**（0x40），不是 `F0 F0 F0`。不认这一形态，一条完全合法的
  // IBM 记录会被拒，而报错内容（"zoned zone nibble is 0x4, expected F"）
  // 与 copybook 的声明直接矛盾（copybook 说「零就是空格」）。
  //
  // 判定放在数字解析之前：0x40 的低半字节是 0、高半字节 4 既非 F 区也非
  // 符号位，在正常 zoned 里本就非法 —— 全 0x40 只可能是 BWZ 的零。
  // 只对 Display 数值生效：调用方（decode_field 的 Numeric/Display 分支）
  // 已保证这一点，COMP / COMP-3 / COMP-1/2 不走这里（IBM 上 BWZ 对它们
  // 是 no-op）。
  //
  // **`all_blank` 要留到函数末尾**（2026-11-11 审计）：非空格写法的零
  // （`F0 F0 F0` / `F0 F0 C0` / `F0 F0 F0 4E`）decode 也接受；encode 若
  // 只看「系数为 0」就写全空格，这些记录会被静默改字节（L1 违约，且
  // verify 报 mismatch 而 JSONL 路径无声）。`all_blank` 用来区分
  // 「真的是全空格零」与「只是数值为 0」。
  let mut all_blank = blank_when_zero
  if blank_when_zero {
    for i = 0; i < n; i = i + 1 {
      if bytes[i].to_int() != 0x40 {
        all_blank = false
        break
      }
    }
    if all_blank {
      // 正零。sign_nibble 留 None：encode 侧据此写回全空格。
      return Ok(decimal_with_nibbles(0L, scale, false, None, None))
    }
  }
  // 独立符号字节：LEADING 在开头，TRAILING 在结尾。
  // LEADING 时数字是 [1..n)——首字节是符号，其余全是数字。曾经写成
  // `bytes[1:n-1]`，把最后一个数字字节也切掉了，`+123` 解出 12。
  let digit_bytes : BytesView = if sign_separate {
    if sign_leading {
      bytes[1:n]
    } else {
      bytes[:n - 1]
    }
  } else {
    bytes
  }
  let mut separate_negative = false
  if sign_separate {
    let sb = if sign_leading { bytes[0] } else { bytes[n - 1] }
    match sb.to_int() {
      0x4E => separate_negative = false // EBCDIC '+'
      0x60 => separate_negative = true // EBCDIC '-'
      other =>
        return Err(
          InvalidNumeric(
            if sign_leading {
              base_offset
            } else {
              base_offset + n - 1
            },
            "separate sign byte is 0x\{hex2(other)}, expected 0x4E (+) or 0x60 (-)",
          ),
        )
    }
  }
  let dn = digit_bytes.length()
  if dn == 0 {
    return Err(
      InvalidNumeric(base_offset, "empty zoned decimal digits (sign only)"),
    )
  }
  /// `PIC 9(31)`（ARITH(EXTEND)）与手建 PicClause 都可声明更宽的 DISPLAY 数值。
  /// 表示层承诺到 38 位（`max_decimal_coefficient_digits`），更宽的声明必须
  // 在这里显式失败 —— 否则 decode 会产出一个 JSONL 读不回来的值
  // （`parse_decimal_text` 只认 38 位），往返在文本路径上静默退化。
  if dn > max_decimal_coefficient_digits {
    return Err(
      InvalidNumeric(
        base_offset,
        "zoned decimal field declares \{dn} digits, at most \{max_decimal_coefficient_digits} are supported",
      ),
    )
  }
  // 数字累计到**字符串**而不是 Int64：19 位以上（手工 PicClause 可以声明
  // 更宽的 DISPLAY 数值）放不进 Int64，旧实现在这里报 "exceeds supported
  // Int64 magnitude"，把合法声明变成一个实现限制（复审意见 2 同型）。
  let digits_buf = StringBuilder()
  let mut embedded_negative = false
  // 记录实际读到的符号半字节，供 encode 原样写回（0xC 与 0xF 同为正号但字节不同）
  let mut sign_nib : Int32? = None
  // 独立前导符号占 offset 0；digit_bytes[0] 对应原记录的 offset 1。
  // 其余形态保持原偏移，避免数字半字节错误指到前一个字节。
  let digit_offset = if sign_separate && sign_leading {
    base_offset + 1
  } else {
    base_offset
  }
  for i = 0; i < dn; i = i + 1 {
    let b = digit_bytes[i].to_int()
    let lo = b & 0xF
    let hi = (b >> 4) & 0xF
    if lo > 9 {
      return Err(
        InvalidNumeric(
          digit_offset + i,
          "zoned digit nibble is 0x\{hex_digit(lo)}, expected 0..9 (byte 0x\{hex2(b)})",
        ),
      )
    }
    // 符号半字节的位置由 SIGN 子句决定：
    //   - TRAILING（默认）→ 末字节高半字节
    //   - LEADING（内嵌，非 SEPARATE）→ 首字节高半字节，其余字节必须 F 区
    let is_sign_pos = if sign_separate {
      false // 独立符号：数字字节全是 F 区
    } else if sign_leading {
      i == 0
    } else {
      i == dn - 1
    }
    if is_sign_pos {
      match hi {
        // **IBM「Sign representation of zoned and packed-decimal data」**：
        // 正号是 A / C / E / F，负号是 B / D。旧实现只收 C/F/D，把 0xA、
        // 0xE（正）与 0xB（负）这些主机侧完全合法的字节报成 InvalidNumeric
        // （D2，2026-12-04 验收修复）。
        0xA | 0xC | 0xE | 0xF => embedded_negative = false
        0xB | 0xD => embedded_negative = true
        _ =>
          return Err(
            InvalidNumeric(
              digit_offset + i,
              "zoned sign nibble is 0x\{hex_digit(hi)}, expected A/B/C/D/E/F (byte 0x\{hex2(b)})",
            ),
          )
      }
      sign_nib = Some(hi)
    } else if hi != 0xF {
      return Err(
        InvalidNumeric(
          digit_offset + i,
          "zoned zone nibble is 0x\{hex_digit(hi)}, expected F (byte 0x\{hex2(b)})",
        ),
      )
    }
    digits_buf.write_char((0x30 + lo).unsafe_to_char())
  }
  // 无符号字段不接受负号 —— 存储说"我不带符号"，出现 0xD 就是数据错了。
  let negative = if sign_separate {
    separate_negative
  } else {
    embedded_negative
  }
  if !signed && negative {
    // **报错必须指向真正带负号的字节**（2026-11-17-b 审计）：符号位置的判据
    // 在上面用 `sign_leading` 分了三档，这里却恒报 `n - 1` 与
    // `digit_bytes[dn - 1]`。于是 `05 A PIC 9(3) SIGN IS LEADING.` 喂
    // `D1 F2 F3` 报的是 "offset 2 … (byte 0xF3)" —— 0xF3 是合法的 F 区号，
    // 真正越界的是 offset 0 的 0xD1；`SIGN ... SEPARATE` 的 LEADING 形态
    // （符号字节在 offset 0）同样指错，TRAILING 形态则报了正确的偏移但
    // 错误的字节（0x60 被说成末位数字）。
    // 逐字节定位是 `InvalidNumeric` 唯一的用处，指错等于没有。
    let pos = if sign_separate {
      if sign_leading {
        0
      } else {
        n - 1
      }
    } else if sign_leading {
      0
    } else {
      n - 1
    }
    return Err(
      InvalidNumeric(
        base_offset + pos,
        "unsigned zoned decimal has negative sign (byte 0x\{hex2(bytes[pos].to_int())})",
      ),
    )
  }
  let magnitude = digits_buf.to_string()
  let zero = strip_leading_zeros(magnitude) == "0"
  // SIGN SEPARATE 的零：独立符号字节不含符号半字节，`sign_nib` 恒 None。
  // 非空格写法（`F0 F0 F0 4E` / `F0 F0 F0 60`）必须与全空格零区分，否则
  // encode 会把它改写成全空格。用 F 作标记（"数字区确实写出来了"），
  // 正负零都设：负零的原始形态（含 0x60 符号字节）同样需要原样写回；
  // encode 的空格分支只看「有没有原始零形态」，不看 negative。
  if blank_when_zero && sign_separate && zero {
    sign_nib = Some(0xF)
  }
  Ok(decimal_from_magnitude(magnitude, scale, negative, sign_nib, None))
}

///|
/// 解码 packed decimal（COMP-3）。
///
/// 布局：`[d1 d2] [d3 d4] ... [dn sign]`，**末字节低半字节是符号**。
///   `12 34 5D` → -12345（5 位数字，3 字节）
///
/// 总数位 = storage_digits。末字节高半字节恒为最后一位数字。
/// 偶数位数时，最左半字节必须填充 0；奇数位数没有填充。
fn decode_packed(
  bytes : BytesView,
  base_offset : Int32,
  signed : Bool,
  scale : Int32,
  total_digits : Int32,
) -> Result[Decimal, DecodeError] {
  let n = bytes.length()
  if n == 0 || n != (total_digits + 2) / 2 {
    return Err(InvalidNumeric(base_offset, "invalid packed decimal width"))
  }
  let has_pad = total_digits % 2 == 0
  // 与 zoned 同一条表示上限：parser 声明上限是 31 位（ARITH(EXTEND)），
  // 手工布局再宽也只能到表示层承诺的 38 位，超出显式失败。
  if total_digits > max_decimal_coefficient_digits {
    return Err(
      InvalidNumeric(
        base_offset,
        "packed decimal field declares \{total_digits} digits, at most \{max_decimal_coefficient_digits} are supported",
      ),
    )
  }
  if has_pad && bytes[0].to_int() >> 4 != 0 {
    return Err(
      InvalidNumeric(base_offset, "packed leading pad nibble must be zero"),
    )
  }
  // 系数按**十进制串**收集：31 位的 ARITH(EXTEND) 字段合法值可达 10^31-1，
  // 19 位以上就超出 Int64。旧实现在 19 位处报 "exceeds supported Int64
  // magnitude"，把 declared-supported 的 20..31 位字段整段否掉（复审意见 2）。
  let digits_buf = StringBuilder()
  let first_digit = if has_pad { 1 } else { 0 }
  for k = first_digit; k < n * 2 - 1; k = k + 1 {
    let byte = bytes[k / 2].to_int()
    let digit = if k % 2 == 0 { byte >> 4 } else { byte & 0xF }
    if digit > 9 {
      return Err(
        InvalidNumeric(base_offset + k / 2, "packed digit nibble must be 0..9"),
      )
    }
    digits_buf.write_char((0x30 + digit).unsafe_to_char())
  }
  let sign = bytes[n - 1].to_int() & 0xF
  let negative = match sign {
    // 与 zoned 同一张 IBM 符号表（packed 的符号 "uses the same bit
    // configuration as the 4-bit sign representation in zoned decimal fields"）：
    // 正 A/C/E/F，负 B/D（D2，2026-12-04 验收修复）。
    0xA | 0xC | 0xE | 0xF => false
    0xB | 0xD => true
    _ =>
      return Err(
        InvalidNumeric(
          base_offset + n - 1,
          "packed sign nibble must be A/B/C/D/E/F",
        ),
      )
  }
  if !signed && negative {
    return Err(
      InvalidNumeric(
        base_offset + n - 1,
        "unsigned packed decimal has negative sign",
      ),
    )
  }
  Ok(
    decimal_from_magnitude(
      digits_buf.to_string(),
      scale,
      negative,
      Some(sign),
      if has_pad {
        Some(0)
      } else {
        None
      },
    ),
  )
}

///|
/// 解码二进制整数（COMP）：大端、有符号用补码。
///
/// **十进制容量与 encode 对称强制**（CB-1）。`storage_digits` 来自 PIC 声明，
/// 是字段「最多几位十进制数」的权威约束：`PIC S9(4) COMP` 的 2 字节容器
/// 能装 -32768..32767，但能装 ≠ 允许装。encode 一侧早已按同一上限拒绝
/// （issue #28），decode 若只校验容器宽度，同一份 `7F FF` 就会
/// 「decode 成功、verify 失败」，两个方向给出互相矛盾的结论。
fn decode_binary(
  bytes : BytesView,
  base_offset : Int32,
  signed : Bool,
  scale : Int32,
  storage_digits : Int32,
  native : Bool,
) -> Result[Decimal, DecodeError] {
  let n = bytes.length()
  if n == 0 || n > 8 {
    return Err(
      InvalidNumeric(base_offset, "COMP width must be 1..8 bytes, got \{n}"),
    )
  }
  // 与 comp_byte_width 的上界同源：>18 位没有合法容器，也保证 10^18 不溢出。
  if storage_digits < 1 || storage_digits > 18 {
    return Err(
      InvalidNumeric(
        base_offset,
        "COMP supports at most 18 digits, got \{storage_digits}",
      ),
    )
  }
  // 先按**无符号位模式**读满 n 字节：8 字节容器能到 2^64-1
  // （`PIC 9(18) COMP-5` 的上半段就是 2^63..2^64-1），Int64 装不下。
  let mut raw : UInt64 = 0UL
  for i = 0; i < n; i = i + 1 {
    raw = (raw << 8) | bytes[i].to_int().to_uint64()
  }
  let mut negative = false
  let mut magnitude = raw
  if signed {
    // 补码：最高位置 1 则为负；幅值 = 取反加一（在 n 字节宽度内）
    let sign_bit = 1UL << (n * 8 - 1)
    if (raw & sign_bit) != 0UL {
      negative = true
      let mask : UInt64 = if n == 8 {
        18446744073709551615UL
      } else {
        (1UL << (n * 8)) - 1UL
      }
      // `(raw ^ mask) + 1` 就是 n 字节内的取反加一：`raw ^ mask` 是补码
      // 的按位取反，加 1 后得到幅值（`raw` 非零，所以不会溢出回 0）。
      magnitude = ((raw ^ mask) & mask) + 1UL
    }
  }
  // 幅值的十进制串是唯一权威：容量判定、错误消息、宽/窄表示的选取都看它，
  // 不再经过 Int64 中转（`|2^63|` 与 2^64-1 都在这条路径上不再回绕）。
  let digits = magnitude.to_string()
  // 十进制容量：声明的位数是权威，容器放得下不算数（与 encode_binary 同源）。
  // **COMP-5 例外**（2026-12-04 验收修复）：IBM「Computational items」明确
  // COMP-5 「can contain values up to the capacity of the native binary
  // representation (2, 4, or 8 bytes), rather than being limited to the value
  // implied by the number of nines in the picture」。`PIC S9(4) COMP-5` 的
  // 0x7FFF（32767）与 `PIC 9(4) COMP-5` 的 0xFFFF（65535）都合法。
  if !native {
    let mut dec_limit : Int64 = 1L
    for i = 0; i < storage_digits; i = i + 1 {
      dec_limit = dec_limit * 10L
    }
    // **两侧必须对称**（CB-18）：`PIC S9(9)/S9(18) COMP` 的容器比声明的十进制
    // 位数宽（4 字节能存 -2147483648 的 10 位、8 字节能存 -2^63 的 19 位）。
    // 判据是**幅值的位数**，不是容器宽度：19 位的 2^63 与 20 位的
    // 2^64-1 都在这里被拒，且报的是同一个「声明的十进制容量」口径。
    if digits.length() > storage_digits {
      let shown = if negative { "-" + digits } else { digits }
      return Err(
        InvalidNumeric(
          base_offset,
          "decoded value \{shown} exceeds \{storage_digits} decimal digits declared by PIC (field holds at most \{dec_limit - 1})",
        ),
      )
    }
  }
  Ok(decimal_from_magnitude(digits, scale, negative, None, None))
}

///|
/// 解码文本字段：EBCDIC → String，然后 `trim_end` 掉尾部空格（0x40）。
///
/// **校验**：每个字节必须可打印（`ebcdic_is_printable`）。控制字节出现在
/// 字符字段里几乎总是"字段边界算错了"的信号 —— 静默解码成字符串会让
/// 错位问题一路传到下游，所以这里直接报错。
///
/// 只 trim **尾部**空格；前导空格是有效内容（COBOL 字符字段左对齐）。
///
/// **JUSTIFIED RIGHT 字段不 trim**（2026-11-21 审计）：右对齐字段的补齐在
/// **左侧**，尾随 0x40 是被存下来的数据。若照左对齐惯例 trim，`encode`
/// 会按右对齐重排 —— `40 C1 C2 40 40` 变成 `40 40 40 C1 C2`，L1（逐字节）
/// 当场破功。全空白字段仍返回 `""`（"没有值"语义不变，两种形态 encode 后
/// 字节相同）。
fn decode_text(
  bytes : BytesView,
  base_offset : Int32,
  justified_right : Bool,
) -> Result[String, DecodeError] {
  let n = bytes.length()
  // 先校验字节，再解码 —— 避免把非法字节解码成 FFFD 之后无法定位
  for i = 0; i < n; i = i + 1 {
    let b = bytes[i].to_int()
    if !ebcdic_is_printable(b) {
      return Err(InvalidEbcdic(base_offset + i, b))
    }
  }
  let s = ebcdic_decode(bytes)
  // trim_end：去掉尾部 0x40（EBCDIC 空格）
  let mut end = n
  if justified_right {
    let mut all_blank = true
    for i = 0; i < n; i = i + 1 {
      if bytes[i].to_int() != 0x40 {
        all_blank = false
        break
      }
    }
    if all_blank {
      end = 0
    }
  } else {
    while end > 0 && bytes[end - 1].to_int() == 0x40 {
      end = end - 1
    }
  }
  if end == n {
    Ok(s)
  } else {
    // 按字节数裁切，保持与 EBCDIC 字节一一对应（cp037 单字节映射）
    Ok(s[:end].to_owned())
  }
}

///|
/// 取 COMP-1 的 24 位尾数（不含符号与指数），供规格化检查用。
fn hfp_raw_short_frac(bytes : BytesView) -> Int32 {
  (bytes[1].to_int() << 16) | (bytes[2].to_int() << 8) | bytes[3].to_int()
}

///|
/// 取 COMP-2 的 56 位尾数（不含符号与指数），供规格化检查用。
fn hfp_raw_long(bytes : BytesView) -> UInt64 {
  let mut raw : UInt64 = 0UL
  for i = 0; i < 8; i = i + 1 {
    raw = (raw << 8) | bytes[i].to_int().to_uint64()
  }
  raw & 0x00FFFFFFFFFFFFFFUL
}

///|
/// 解码 COMP-1 / COMP-2。
///
/// `mode` 决定字节解释方式，两者**完全互不兼容**：
///   - `Hfp`：IBM 主机十六进制浮点（1 符号 + 7 位 excess-64 指数 + 24/56 位尾数）
///   - `Ieee754`：IEEE 754 binary32 / binary64（1 符号 + 8 位 excess-127/1023 指数）
///
/// 同一份 4 字节 `41 18 00 00` 在 HFP 下是 1.5、在 IEEE 下是 9.5 ——
/// 所以必须先由数据源确定模式，不允许猜。
fn decode_float_bytes(
  bytes : BytesView,
  base_offset : Int32,
  double_precision : Bool,
  mode : FloatMode,
) -> Result[CellValue, DecodeError] {
  let want = if double_precision { 8 } else { 4 }
  if bytes.length() != want {
    return Err(
      InvalidNumeric(
        base_offset,
        "float field must be \{want} bytes, got \{bytes.length()}",
      ),
    )
  }
  match mode {
    Hfp =>
      // **未规格化尾数是合法数据**（2026-12-07 复审修正）。
      //
      // IBM z/Architecture 第 18 章：尾数最高十六进制位为 0 时称
      // unnormalized —— 精度较低，但格式合法；运算可以产生未规格化结果，
      // 主机导出数据也可能直接含这种形态。其值同样落在 `Double` 范围内
      // （最小 2^-280），没有理由解不出。
      //
      // 问题只在写回：`hfp_encode_*` 对新值只能产出**规格化**形态，且
      // |v| < 2^-260 时按 underflow 报错。所以未规格化、尾数低 3 位非零、
      // 非规范零这三种「Double/文本表达不出原始字节身份」的形态一律挂
      // `FloatRaw` 旁路，encode 原样写回；L1 由此覆盖它们。
      //
      // `exp7 == 0` 不是条件：非规格化由**尾数**决定，`exp7 > 0` 而 F
      // 偏小时同样是未规格化形态（实测 `7F 00 00 01`）。
      if double_precision {
        let raw = hfp_raw_long(bytes)
        let frac = raw & 0x00FFFFFFFFFFFFFFUL
        let unnormalized = frac != 0UL && frac < 0x0010000000000000UL
        // **保真判定**（CB-21）：`Double` 只有 53 位尾数，HFP COMP-2 有 56 位。
        // 尾数低 3 位全零时 `Double` 能精确承载；**零**（RJ-1）由尾数为 0
        // 定义，特征值不属于数值 —— 两种「字节身份 ≠ Double 身份」的形态
        // 都挂原始字节旁路，encode 原样写回，L1 承诺才真正覆盖 COMP-2。
        let val = hfp_decode_long(bytes)
        let low3_nonzero = frac != 0UL && (frac & 0x07UL) != 0UL
        // 零 = frac == 0。**规范零**只有两种字节形态：`00 00 00 00`（+0）
        // 与 `80 00 00 00`（-0，CB-17 承诺不挂旁路、数值列直接写 -0）；
        // 其余（如 `41 00 00 00`，特征值 65 的 +0）都挂旁路保字节（RJ-1）。
        let noncanonical_zero = frac == 0UL &&
          bytes[0].to_int() != 0x00 &&
          bytes[0].to_int() != 0x80
        if unnormalized || low3_nonzero || noncanonical_zero {
          Ok(FloatRaw(val, bytes.to_bytes()))
        } else {
          Ok(Float(val))
        }
      } else {
        let frac = hfp_raw_short_frac(bytes)
        // COMP-1 的 24 位尾数 < 53 位，`Double` 双向精确；未规格化只是精度
        // 低（最小 2^-280），同样由 `FloatRaw` 保留原始字节。**零同上**（RJ-1）：
        // `41 00 00 00`（特征值 65 的 +0）也挂旁路保住字节。
        let unnormalized = frac != 0 && frac < 0x100000
        let val = hfp_decode_short(bytes)
        let noncanonical_zero = frac == 0 &&
          bytes[0].to_int() != 0x00 &&
          bytes[0].to_int() != 0x80
        if unnormalized || noncanonical_zero {
          Ok(FloatRaw(val, bytes.to_bytes()))
        } else {
          Ok(Float(val))
        }
      }
    Ieee754 => {
      let mut raw : UInt64 = 0UL
      for i = 0; i < want; i = i + 1 {
        raw = (raw << 8) | bytes[i].to_int().to_uint64()
      }
      if double_precision {
        let v = raw.to_int64().reinterpret_as_double()
        // **非有限值的位级保真**（NEW-2，2026-11-04 审计）：
        // NaN/±Inf 的符号位与 payload 是位级身份的一部分，`Double` 能承载
        // （binary64 的 NaN payload 有 52 位），但 JSON 数字没有地方放它们：
        // `output.mbt` 只能渲染成字符串 "NaN"/"Infinity"，
        // `jsonl.mbt` 再把 "NaN" 解回**规范** quiet NaN `0x7FF8…`。
        // 于是 `7F F8 00 00 00 00 00 01`（带 payload 的 quiet NaN）经
        // `decode → JSONL → encode` 变成 `FF F8 00 00 00 00 00 00`
        // （符号位翻转、payload 清零），exit 0 —— 而**同一份数据**上
        // `verify` 走的还是内存路径（reinterpret 保真），报 byte-identical。
        // 两条路径对同一输入给出相反结论，正是 FIDELITY §1「L1 对所有支持
        // 的字段类型成立」被证伪之处，也是「verify 掩盖文本往返缺陷」这个
        // 形态的第三次复发（前两次：CB-2 负零、AUD-3 浮点负零）。
        //
        // 修法与 CB-21（HFP 超精度尾数）完全同构：非有限值挂原始字节旁路
        // `FloatRaw`，`output.mbt` 据此写 `__float_hex`，encode 优先写回。
        // 只在非有限值上挂——普通有限值的 JSONL 输出保持不变。
        if v.is_nan() || v == 1.0 / 0.0 || v == -1.0 / 0.0 {
          Ok(FloatRaw(v, bytes.to_bytes()))
        } else {
          Ok(Float(v))
        }
      } else {
        // 单精度：低 32 位就是 binary32 位模式（raw 只有 4 字节，右移 32 恒为 0）
        let bits : Int32 = raw.to_int()
        let f = Float::reinterpret_from_int(bits).to_double()
        // 同上的保真判定：binary32 的 NaN payload 有 23 位，`Double` 装得下
        // 但文本表示装不下。非有限值一律挂旁路。
        if f.is_nan() || f == 1.0 / 0.0 || f == -1.0 / 0.0 {
          Ok(FloatRaw(f, bytes.to_bytes()))
        } else {
          Ok(Float(f))
        }
      }
    }
  }
}

///|
/// 解码单个字段。
///
/// 分派依据是 `pic.category` + `pic.usage`，顺序有讲究：
///   - National → 双字节 UTF-16（本子集按 EBCDIC 双字节对解码为文本）
///   - Edited / Alphanumeric / Alphabetic → 文本路径
///   - Numeric → 按 usage 分派到 zoned / packed / binary / float
fn decode_field(
  field : FieldLayout,
  record : BytesView,
  float_mode : FloatMode,
) -> Result[CellValue, DecodeError] {
  let offset = field.offset
  let length = field.byte_length
  // PIC 的 scale 合理域（C11）：手工 PicClause 的荒谬 scale 会让十进制渲染
  // 十亿级空转（或 Int32::MIN 取负回绕后静默出错值），在产出 Decimal 之前拦住。
  match check_pic_scale(offset, field.pic) {
    Some(e) => return Err(e)
    None => ()
  }
  let bytes = match slice_at(record, offset, length) {
    Some(v) => v
    None => return Err(FieldOutOfBounds(field.name, offset, length))
  }
  let pic = field.pic
  // RecordLayout 可公开手工构造。数值解码与 encode 必须使用同一份 PIC
  // 存储宽度，而不能按 slot 全长读出另一个 encode 会拒绝的布局。
  match pic_write_width(pic) {
    Some(w) =>
      if w != length.to_int64() {
        return Err(FieldOutOfBounds(field.name, offset, length))
      }
    None => ()
  }
  match pic.category {
    National => {
      if length % 2 != 0 {
        return Err(InvalidNational(offset, "NATIONAL byte length must be even"))
      }
      let out = StringBuilder()
      let mut i = 0
      while i < length {
        let unit = (bytes[i].to_int() << 8) | bytes[i + 1].to_int()
        if unit >= 0xD800 && unit <= 0xDBFF {
          if i + 3 >= length {
            return Err(
              InvalidNational(offset + i, "truncated UTF-16BE surrogate pair"),
            )
          }
          let low = (bytes[i + 2].to_int() << 8) | bytes[i + 3].to_int()
          if low < 0xDC00 || low > 0xDFFF {
            return Err(
              InvalidNational(offset + i, "invalid UTF-16BE surrogate pair"),
            )
          }
          let scalar = 0x10000 + ((unit - 0xD800) << 10) + low - 0xDC00
          out.write_char(scalar.unsafe_to_char())
          i = i + 4
        } else if unit >= 0xDC00 && unit <= 0xDFFF {
          return Err(
            InvalidNational(offset + i, "unpaired UTF-16BE low surrogate"),
          )
        } else {
          out.write_char(unit.unsafe_to_char())
          i = i + 2
        }
      }
      let text = out.to_string()
      let mut end = text.length()
      if pic.justified_right {
        // 同 decode_text：右对齐字段的尾随 0x0020 是数据。全空白仍给 ""。
        let mut all_blank = true
        for i = 0; i < end; i = i + 1 {
          if text[i] != ' ' {
            all_blank = false
            break
          }
        }
        if all_blank {
          end = 0
        }
      } else {
        while end > 0 && text[end - 1] == ' ' {
          end = end - 1
        }
      }
      Ok(Text(text[:end].to_owned()))
    }
    // 编辑型在存储层是**显示字符**，与 X(n) 一样按文本读。
    Edited | Alphanumeric | Alphabetic =>
      match decode_text(bytes, offset, pic.justified_right) {
        Ok(s) => Ok(Text(s))
        Err(e) => Err(e)
      }
    Numeric =>
      match pic.usage {
        Display => {
          let r = decode_zoned(
            bytes,
            offset,
            pic.signed,
            pic.scale,
            pic.sign_separate,
            pic.sign_leading,
            pic.blank_when_zero,
          )
          match r {
            Ok(d) =>
              // scale == 0 的无符号整数用 Int 表示，避免下游把整数当小数
              // 处理。但**只有「未符号化」的 F 区号（以及 SIGN SEPARATE 的
              // 无 sign_nibble 形态）可以折成 Int**：Int 承载会丢 sign_nibble，
              // encode 只能默认写 F。
              //
              // **旧判据是 `d.sign_nibble != Some(0xC)`，只给 C 开了后门**
              // （2026-12-09 审查）：decode_zoned 从 D2 起把 A/C/E/F 都当正号
              // 接受（IBM「Sign representation of zoned and packed-decimal
              // data」），但折叠判据只排除 C，于是
              //     PIC 9(3) 喂 `F1 F2 A3` → {"R.A":123} → encode 写回 `F1 F2 F3`
              // 数值没变、字节静默改了，exit 0；`verify` 只在内存路径报
              // `byte mismatch`，JSONL 路径连提示都没有。E 同理。判据改成
              // 「sign_nibble 是 F 或没有（SEPARATE）」才折叠，A/C/E 一律保留
              // Decimal 让它走 __nibbles 旁路。
              if pic.scale == 0 &&
                !pic.signed &&
                (match d.sign_nibble {
                  Some(nib) => nib == 0xF
                  None => true
                }) &&
                // BWZ 的数值 0 必须保留 Decimal：全空格零（sign=None）与
                // 非空格零（sign=F/C）要被 encode 区分，collapse 成 Int
                // 会丢掉字节身份（2026-11-11 审计）。
                !(pic.blank_when_zero && d.is_zero()) {
                // 只有窄系数能折成 Int：宽系数（20..38 位）没有 Int64
                // 表示，折过去就是静默截断。手工布局可以声明更宽的
                // DISPLAY 数值，这里必须原样保留 Decimal。
                match d.as_int64() {
                  Some(v) => Ok(Int(v))
                  None => Ok(Decimal(d))
                }
              } else {
                Ok(Decimal(d))
              }
            Err(e) => Err(e)
          }
        }
        Comp3 => {
          // 与布局层 pic_byte_length 同源：存储位数用 storage_digits
          // （P 缩放位不占存储）；P 的数值语义已折进 pic.scale，
          // 解出的系数配上该 scale 即还原真实值。
          let total = pic.storage_digits
          match decode_packed(bytes, offset, pic.signed, pic.scale, total) {
            Ok(d) => Ok(Decimal(d))
            Err(e) => Err(e)
          }
        }
        Comp =>
          // 容量校验需要 PIC 声明的存储位数，与 encode_binary 用同一个上限。
          match
            decode_binary(
              bytes,
              offset,
              pic.signed,
              pic.scale,
              pic.storage_digits,
              false,
            ) {
            Ok(d) => Ok(Decimal(d))
            Err(e) => Err(e)
          }
        // COMP-5：同一容器宽度，但取值是 native binary 满量程，跳过十进制
        // 容量校验（D8，2026-12-04 验收修复）。
        Comp5 =>
          match
            decode_binary(
              bytes,
              offset,
              pic.signed,
              pic.scale,
              pic.storage_digits,
              true,
            ) {
            Ok(d) => Ok(Decimal(d))
            Err(e) => Err(e)
          }
        Comp1 => decode_float_bytes(bytes, offset, false, float_mode)
        Comp2 => decode_float_bytes(bytes, offset, true, float_mode)
      }
  }
}

///|
/// 解码一条记录为 `Map[字段路径, 值]`。
///
/// 键是 `FieldLayout.path`（如 `CUSTOMER-RECORD.FLAGS.ACTIVE`），
/// 因为 COBOL 允许不同组下有同名字段，裸名会撞。
///
/// **REDEFINES 的每个视图都会出现在 map 里**（同一段字节解两次），
/// 这是刻意的：调用方可能想同时看数值视图和原始字节视图。
/// ## REDEFINES 视图解码失败不报错
///
/// 这是关键设计决定。`REDEFINES` 的语义是"同一段字节的另一种解释"，而
/// **不同解释未必都自洽**：`redefines.cpy` 里 `LIMIT-AMT` 是 packed 数值，
/// `ALT-VIEW.RAW-BYTE` 是 `X(6)` 文本 —— 同一段字节读成 packed 是正确的
/// 数字，读成文本却会撞上 `0x12` 这种不可打印字节。
///
/// 若对重定义视图也强校验，任何 `REDEFINES` 都会让整条记录解码失败，
/// 这与 COBOL 的实际用法（"这份数据有两种读法，我只看其中一种"）矛盾。
///
/// 因此：
///   - **主视图**（`redefine_group == 0`）失败 → 整条报错，绝不静默修正
///   - **重定义视图**（`redefine_group != 0`）失败 → 该键置为 `Null`，
///     map 里仍保留键本身（调用方能看出"有这个视图但没解出来"）
///
/// 需要区分"真值"与"解不出"时用 `decode_record_strict`：它对所有视图
/// 一律报错，供 `verify` 这类自检命令使用。
pub fn decode_record(
  layout : RecordLayout,
  record : BytesView,
) -> Result[Map[String, CellValue], DecodeError] {
  decode_record_impl(layout, record, false)
}

///|
/// 严格版 `decode_record`：**任何**视图解码失败都报错。
///
/// 供 `copybook verify` 与单元测试使用 —— 想证明"整条记录每个字节都自洽"
/// 时应当用这个，而不是宽容版。
pub fn decode_record_strict(
  layout : RecordLayout,
  record : BytesView,
) -> Result[Map[String, CellValue], DecodeError] {
  decode_record_impl(layout, record, true)
}

///|
fn decode_record_impl(
  layout : RecordLayout,
  record : BytesView,
  strict : Bool,
) -> Result[Map[String, CellValue], DecodeError] {
  decode_record_with(layout, layout_facts(layout), record, strict)
}

///|
/// `decode_record_impl` 的批量形态：布局事实由调用方算一次。
///
/// 语义与单记录入口**逐字节相同** —— 区别只是那三项只依赖布局的工作
/// （边界校验、尾部空洞、中部空洞）不再按记录重算。详见 `LayoutFacts`。

///|
/// 收集 copybook 里所有 `OCCURS ... DEPENDING ON` 项：`(ODO 项完整路径,
/// 对象表达式原样)`。
///
/// 第 1 项（ODO 项路径）按语法树拼、不带 OCCURS 下标 —— 布局层 `compile_field`
/// 也正是在同一层前缀下编译 ODO 项本身，所以两边的路径必须一致（它是
/// `compile_layout_with_counts` 里 `counts` 的键）。
///
/// 第 2 项**不再拼前缀**（2026-12-13 第十五轮评审 D1）。旧实现用「ODO 项自己
/// 的父前缀 + 对象名」拼对象路径，只在「计数器是表的同级兄弟」时成立：
///
///     01 R.
///         05 CNT PIC 9(1).
///         05 G.
///             10 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.
///                 15 A PIC X(1).
///         05 TAIL PIC X(1).
///
/// 这里会拼出 `R.G.CNT` —— 记录里根本没有这个路径（真实路径是 `R.CNT`），
/// 于是 `layout` exit 0，而 `decode` / `encode` / `verify` 全报
/// `OCCURS DEPENDING ON object 'R.G.CNT' … is not present in the layout`：
/// 一条指向**不存在的字段**的诊断。IBM 的约束是「对象不能被 ODO 变址」，
/// 并不要求同父 —— 计数器在外层组、在另一个组、在表之前都是合法 copybook。
///
/// 现在把 `occurs_depending_on` 原样交给 `RecordLayout::find`（它按
/// 完整路径 → 裸名 → `.后缀` 三段匹配）。两种形态都能命中：
///   - 解析期写成裸名（`DEPENDING ON CNT`）→ 裸名匹配；
///   - 解析期把目标改写成唯一完整路径（`DEPENDING ON R.HDR.CNT`）→ 精确匹配。
fn collect_odo_pairs(
  specs : Array[FieldSpec],
  prefix : String,
  out : Array[(String, String)],
) -> Unit {
  for spec in specs {
    let path = if prefix == "" { spec.name } else { prefix + "." + spec.name }
    match spec.occurs_depending_on {
      Some(dep) => out.push((path, dep))
      None => ()
    }
    collect_odo_pairs(spec.children, path, out)
  }
}

///|
/// 布局里是否存在 ODO 项（没有则所有热路径保持旧行为）。
fn layout_has_odo(layout : RecordLayout) -> Bool {
  let out : Array[(String, String)] = []
  collect_odo_pairs(layout.source_specs, "", out)
  out.length() > 0
}

///|
/// 公开给 CLI 的 ODO 判定（`verify` 需要知道默认 record length 不能取静态
/// 上界）。
pub fn RecordLayout::has_odo(self : RecordLayout) -> Bool {
  layout_has_odo(self)
}

///|
/// 给定数据流的前缀，返回**实际记录长度**（ODO 按记录里的对象值重编译；
/// 非 ODO 恒等于 `byte_length`）。
///
/// `verify` / `decode` 没给 `--record-length` 时用它代替静态上界。边界与
/// `decode_records` 相同：按第一条记录的对象值确定长度，同一文件各记录
/// count 不同时请显式给 `--record-length`。
pub fn RecordLayout::record_length_for_data(
  self : RecordLayout,
  data : BytesView,
) -> Result[Int32, DecodeError] {
  if !layout_has_odo(self) {
    return Ok(self.byte_length)
  }
  let probe_len = if data.length() < self.byte_length {
    data.length()
  } else {
    self.byte_length
  }
  if probe_len == 0 {
    return Ok(self.byte_length)
  }
  match layout_with_odo_counts_from_bytes(self, data[:probe_len]) {
    Ok(actual) => Ok(actual.byte_length)
    Err(e) => Err(e)
  }
}

///|
/// ODO 对象字段的值 → 元素个数。IBM 要求对象是整数项；带 scale 的小数或
/// 浮点都不合法。负值 / 越界由 `compile_layout_with_counts` 按声明的
/// `OCCURS min TO max` 再判一次。
fn odo_count_value(offset : Int32, v : CellValue) -> Result[Int32, DecodeError] {
  match v {
    Int(n) =>
      if n < 0L || n > 2147483647L {
        Err(
          InvalidNumeric(
            offset,
            "OCCURS DEPENDING ON object value \{n} is outside Int32 range",
          ),
        )
      } else {
        Ok(n.to_int())
      }
    Decimal(d) =>
      if d.scale != 0 || (d.negative && !d.is_zero()) {
        Err(
          InvalidNumeric(
            offset,
            "OCCURS DEPENDING ON object must be an unsigned integer, got \{d.to_string()}",
          ),
        )
      } else {
        // 宽系数（20..38 位）不可能落进 Int32；`as_int64` 给 None 就是
        // 「越界」，与窄值越过 2^31 同一条报错口径，而不是读占位 0。
        match d.as_int64() {
          None =>
            Err(
              InvalidNumeric(
                offset,
                "OCCURS DEPENDING ON object value \{d.to_string()} is outside Int32 range",
              ),
            )
          Some(v) =>
            if v > 2147483647L {
              Err(
                InvalidNumeric(
                  offset,
                  "OCCURS DEPENDING ON object value \{v} is outside Int32 range",
                ),
              )
            } else {
              Ok(v.to_int())
            }
        }
      }
    // **JSONL 数字是 `Text`，不是 `Int`**（2026-12-04 ODO 闭环）：
    // `parse_jsonl_row` 对 JSON 数字统一落 `Text`，由 encode_field 按字段 PIC
    // 再解析；旧判据只认 Int/Decimal，于是 decode 的原样输出
    // `{"R.CNT":2,...}` 被 encode 读回时对象值成了 Text → 报
    // "OCCURS DEPENDING ON object must decode to an integer"。
    Text(s) =>
      match parse_decimal_text(s) {
        Some(d) => odo_count_value(offset, Decimal(d))
        None =>
          Err(
            InvalidNumeric(
              offset,
              "OCCURS DEPENDING ON object text '\{s}' is not a decimal integer",
            ),
          )
      }
    _ =>
      Err(
        InvalidNumeric(
          offset, "OCCURS DEPENDING ON object must decode to an integer",
        ),
      )
  }
}

///|
/// 按**记录字节里**的 ODO 对象值重新编译布局。
///
/// 这一步是 D3（2026-12-04 验收修复）的核心：静态布局只能按上界展开，而
/// IBM 的 ODO 实际只占对象值那么多个元素，后续字段（TAIL 等）紧跟在
/// **实际末端**之后。旧实现无条件按上界读，`CNT=2 + TAIL X(2)` 被算成
/// 9 字节 / TAIL@7，而 IBM 是 6 字节 / TAIL@4，且 `exit 0` 零提示。
fn layout_with_odo_counts_from_bytes(
  layout : RecordLayout,
  record : BytesView,
) -> Result[RecordLayout, DecodeError] {
  let pairs : Array[(String, String)] = []
  collect_odo_pairs(layout.source_specs, "", pairs)
  if pairs.length() == 0 {
    return Ok(layout)
  }
  let counts : Map[String, Int32] = Map([])
  // **报告偏移要用对象字段自己的偏移**（2026-12-12 第九轮评审）：
  // 下面 `compile_layout_with_counts` 的 raised 错误（典型是
  // 「runtime count 5 超出声明范围 0 TO 3」）此前被包成 `InvalidNumeric(0, …)`，
  // 于是偏移恒为 0 —— 而记录里第 0 字节往往跟那个计数项毫无关系
  // （`05 HEADER PIC X(20). 05 CNT PIC 9(1). 05 ARR … OCCURS 0 TO 3
  // DEPENDING ON CNT.` 会报 offset 0，指针指到 HEADER 去）。计数项已知，
  // 直接用它。
  let mut count_offset : Int32 = 0
  for pair in pairs {
    let (odo_path, dep_ref) = pair
    // **对象按 `dep_ref` 去布局里查，不再拼父前缀**（第十五轮评审 D1）。
    // `find` 依次试：完整路径 `R.HDR.CNT` → 裸名 `CNT` → `.cnt` 后缀。
    // 计数器是表的同级兄弟、在外层组里、在另一个组里都能命中，报错里给出的
    // 也是 copybook 里真实写着的那个引用，而不是一个拼出来的假路径。
    let dep = match layout.find(dep_ref) {
      Some(f) => f
      None =>
        return Err(
          InvalidNumeric(
            0,
            "OCCURS DEPENDING ON object '\{dep_ref}' for '\{odo_path}' is not present in the layout",
          ),
        )
    }
    count_offset = dep.offset
    let v = match decode_field(dep, record, layout.float_mode) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let n = match odo_count_value(dep.offset, v) {
      Ok(n) => n
      Err(e) => return Err(e)
    }
    counts[odo_path.to_lower()] = n
  }
  try
    Ok(
      compile_layout_with_counts_mode(
        layout.source_specs,
        counts,
        layout.float_mode,
      ),
    )
  catch {
    e => Err(InvalidNumeric(count_offset, e.to_display()))
  } noraise {
    v => v
  }
}

///|
/// 行值里的 ODO 实际次数（键为小写 ODO 完整路径）＋ compile 报错要用的
/// 计数项偏移。
///
/// 从 `layout_with_odo_counts_from_values` 拆出来（第十二轮评审 E4）：encode
/// 需要同一份次数来对账「静态布局里有、实际布局里没有」的普通键；两处必须
/// 同源，否则又变成「同一语义两处实现」。
priv struct OdoValueCounts {
  counts : Map[String, Int32]
  count_offset : Int32
}

///|
/// 按**行值里**的 ODO 对象值求实际次数。
fn odo_counts_from_values(
  layout : RecordLayout,
  values : Map[String, CellValue],
) -> Result[OdoValueCounts, DecodeError] {
  let pairs : Array[(String, String)] = []
  collect_odo_pairs(layout.source_specs, "", pairs)
  let counts : Map[String, Int32] = Map([])
  let exact_paths = layout_exact_paths(layout)
  // 与 `layout_with_odo_counts_from_bytes` 同一条：raised 的计数越界
  // 错误要带**计数项自己的偏移**，而不是恒定的 0；对象同样按 `dep_ref`
  // 交给 `find` 解析（裸名 / 完整路径都行，见该函数顶部 D1 的说明）。
  let mut count_offset : Int32 = 0
  for pair in pairs {
    let (odo_path, dep_ref) = pair
    let dep = match layout.find(dep_ref) {
      Some(f) => f
      None =>
        return Err(
          InvalidNumeric(
            0,
            "OCCURS DEPENDING ON object '\{dep_ref}' for '\{odo_path}' is not present in the layout",
          ),
        )
    }
    count_offset = dep.offset
    let v = match field_value(dep, values, exact_paths) {
      Some(v) => v
      None =>
        return Err(
          InvalidNumeric(
            dep.offset,
            "OCCURS DEPENDING ON object '\{dep_ref}' is missing from the row; the actual table extent cannot be determined",
          ),
        )
    }
    let n = match odo_count_value(dep.offset, v) {
      Ok(n) => n
      Err(e) => return Err(e)
    }
    counts[odo_path.to_lower()] = n
  }
  Ok({ counts, count_offset, })
}

///|
/// 按**行值里**的 ODO 对象值重新编译布局（encode / render_jsonl 用）。
fn layout_with_odo_counts_from_values(
  layout : RecordLayout,
  values : Map[String, CellValue],
) -> Result[RecordLayout, DecodeError] {
  if !layout_has_odo(layout) {
    return Ok(layout)
  }
  let resolved = match odo_counts_from_values(layout, values) {
    Ok(r) => r
    Err(e) => return Err(e)
  }
  try
    Ok(
      compile_layout_with_counts_mode(
        layout.source_specs,
        resolved.counts,
        layout.float_mode,
      ),
    )
  catch {
    e => Err(InvalidNumeric(resolved.count_offset, e.to_display()))
  } noraise {
    v => v
  }
}

///|
/// decode 在布局有静态空洞时挂**哪种字节载体**（review16 D7）。
///
/// 两种都是既有的公开契约，区别只在「占多少内存」：
///
/// - `WholeRecord`：`__record_bytes` = 整条记录（绝对偏移）。`decode_record` /
///   `decode_record_strict`（单条，内存有界）与 `roundtrip_check` 用它，语义
///   与历史版本逐字节相同。
/// - `HolesOnly`：`__tail_hex` / `__filler_hex` + 配套几何
///   （`__tail_gap` / `__filler_gap`），只携带**静态空洞区间**的字节。
///   这正是 `render_jsonl` 一直在写、`parse_jsonl_row` / `encode_record`
///   一直在读的那套 JSONL 载体 —— 语义与 `__record_bytes` 等价（见
///   `decode_records` 的 doc），但一条 40004 字节记录的副本从 40004 字节
///   降到「空洞字节数」。
priv enum GapCarrierMode {
  WholeRecord
  HolesOnly
}

///|
/// 把一段区间集的字节按偏移序拼成一个 `Bytes`（review16 D7）。
fn record_bytes_at(record : BytesView, gaps : Array[(Int32, Int32)]) -> Bytes {
  let arr : Array[Byte] = []
  for (s, e) in gaps {
    for i = s; i < e; i = i + 1 {
      arr.push(record[i])
    }
  }
  Bytes::from_array(arr)
}

///|
/// 把**静态空洞**（最宽口径：所有重定义视图都算「不写」）的字节挂成
/// JSONL 载体（review16 D7）。
///
/// 为什么是**静态**而不是「这条行值下的实际空洞」：实际空洞只会比静态空洞
/// **小**（视图解得出值时它自己写那段字节），而一个视图在 decode 之后被改成
/// `Null` 会把那段重新暴露成空洞 —— 那时需要的就是这里多带的字节。带静态
/// 空洞等价于 `__record_bytes` 的「任何时刻都可回填」能力，代价只有空洞
/// 字节数。
fn attach_hole_carriers(
  out : Map[String, CellValue],
  layout : RecordLayout,
  record : BytesView,
) -> Unit {
  let tail = primary_tail_gaps(layout, None)
  if tail.length() > 0 {
    out["__tail_hex"] = Bytes(record_bytes_at(record, tail))
    out["__tail_gap"] = Text(gap_ranges_to_spec(tail))
  }
  let filler = filler_gaps(layout, None)
  if filler.length() > 0 {
    out["__filler_hex"] = Bytes(record_bytes_at(record, filler))
    out["__filler_gap"] = Text(gap_ranges_to_spec(filler))
  }
}

///|
fn decode_record_with(
  layout : RecordLayout,
  facts : LayoutFacts,
  record : BytesView,
  strict : Bool,
  carrier~ : GapCarrierMode = WholeRecord,
) -> Result[Map[String, CellValue], DecodeError] {
  // **ODO 运行期重编译**（D3，2026-12-04 验收修复）：静态布局按上界展开，
  // 实际元素数由记录里的对象字段决定；这里先读对象、重编译，再用实际布局
  // 做边界检查与解码。非 ODO 布局完全走旧路径（facts 由调用方复用）。
  let has_odo = layout_has_odo(layout)
  let actual_layout = if has_odo {
    match layout_with_odo_counts_from_bytes(layout, record) {
      Ok(l) => l
      Err(e) => return Err(e)
    }
  } else {
    layout
  }
  let facts = if has_odo { layout_facts(actual_layout) } else { facts }
  // 两个方向共享同一份公开布局边界与 OCCURS 跨度校验。特别是
  // total_length < byte_length 不能让 decode 成功而 encode 才失败。
  match facts.bounds_error {
    Some(e) => return Err(e)
    None => ()
  }
  if record.length() < actual_layout.byte_length {
    return Err(RecordTooShort(actual_layout.byte_length, record.length()))
  }
  let out : Map[String, CellValue] = Map([])
  // 宽容解码在布局存在字节空洞时，把原始记录字节挂在保留键上：
  //   - 「尾部空洞」（只有重定义视图覆盖的区间，见 primary_tail_gaps）
  //     → render_jsonl 据此带出 __tail_hex，encode_record 据此在内存路径
  //     回填空洞（CB-9）；
  //   - 「中部空洞」（主视图字段之间的 FILLER 区，见 filler_gaps，P1-2）
  //     → render_jsonl 据此带出 __filler_hex，encode_record 同样回填。
  // 没有空洞的布局不附加——decode 结果的键集合与旧版完全一致。
  // 严格解码也挂载体（review20）：strict 只改变「重定义视图解不出时是否
  // 报错」，FILLER/SYNC 空洞与视图无关；不带载体时成功解码的 strict 行
  // 无法被 encode_record 接受，与 API/FIDELITY 的「strict 输出可往返」矛盾。
  if facts.has_static_gaps() {
    match carrier {
      // 整条记录（绝对偏移）：单条入口与 `roundtrip_check` 的既有语义。
      WholeRecord => out["__record_bytes"] = Bytes(record.to_bytes())
      // 只挂空洞字节（review16 D7）：批量入口用它，一条 40004 字节记录
      // 的副本降到「空洞字节数」。语义等价的论证见 `decode_records` 的 doc。
      HolesOnly => attach_hole_carriers(out, actual_layout, record)
    }
  }
  for field in actual_layout.fields {
    // compile_layout 已展开 OCCURS；此分支兼容公开结构体手工构造的未展开布局。
    // OCCURS n>1：数据面按元素逐个展开，键带 1 起始下标 `PATH(i)`。
    // 布局层的 `byte_length` 是单元素长度，`total_length` 才是全部存储；
    // 曾经只解第 0 个元素，`OCCURS 5` 的记录有 4/5 的数据被静默丢掉。
    if field.occurs > 1 {
      let mut k = 1
      while k <= field.occurs {
        let elem : FieldLayout = {
          ..field,
          offset: field.offset + (k - 1) * field.byte_length,
        }
        let key = "\{field.path}(\{k})"
        match decode_field(elem, record, actual_layout.float_mode) {
          Ok(v) => out[key] = v
          Err(e) =>
            if strict || !field.is_redefining {
              return Err(e)
            } else {
              out[key] = Null
            }
        }
        k = k + 1
      }
      continue
    }
    let r = decode_field(field, record, actual_layout.float_mode)
    match r {
      Ok(v) => out[field.path] = v
      Err(e) =>
        if strict || !field.is_redefining {
          return Err(e)
        } else {
          // 重定义视图解不出：保留键，值为 Null
          out[field.path] = Null
        }
    }
  }
  Ok(out)
}

///|
/// 解码为有序数组，**列数与列序都恒等于静态 `layout.fields`**。
///
/// 适合 `render_table` 这类需要稳定列序的场合 —— `Map` 的迭代序是插入序，
/// 但显式数组更不容易被后续改动破坏。
///
/// **宽容语义与 `decode_record` 逐值一致**（第十五轮评审 D2）。分工是：
///   - **主视图**（`redefine_group == 0`）失败 → 整条报错；
///   - **重定义视图**（`is_redefining`）失败 → 该列置 `Null`，列数不变；
///   - **运行期不存在的元素**（`OCCURS DEPENDING ON` 收缩掉的）→ 该列置
///     `Null`，列数不变（review16 D2）。
///
/// 修复前这里复刻的是**严格**那条路（`Err(e) => return Err(e)`），于是同一份
/// 数据上两个入口互相矛盾：
///
///     01 R.
///         05 A PIC S9(4) COMP-3.
///         05 B REDEFINES A PIC X(3).
///         05 C PIC X(1).
///
/// 记录 `01 23 4F C1` 的文本视图 `R.B` 必然撞上 packed 字节里的 `0x01`：
/// `decode_record` → `Ok`（`R.B` 为 `Null`），`decode_record_ordered` → `Err
/// invalid EBCDIC byte 0x01 at offset 0`。`examples/redefines.cpy` 同样命中。
/// 「同一段字节的两种解释，其中一种不自洽」是 REDEFINES 的正常用法，不该因为
/// 换了入口就变成立即失败。要「每个视图都必须自洽」的严格语义请用名字就写明
/// 了的那一个入口：`decode_record_strict`。
///
/// ## 列数为什么必须按**静态**布局（review16 D2）
///
/// 本函数与 API.md 都承诺「列数恒等于 `layout.fields`、顺序同
/// `layout.fields`」，而旧实现遍历的是 `actual_layout.fields`（ODO 重编译后
/// 的运行期布局）。静态 5 列、运行期 3 列时：
///
///     CNT=1，记录 [F1][A][T]
///     decode_record_ordered → [1][A][T]                 ← 3 列
///     按下标 zip 静态 fields → R.T.X(2) 拿到 "T"，R.TAIL 什么都没有
///
/// 「中间元素缺失」于是让后续所有列**整体前移**：靠下标对齐的消费者（表格、
/// 导出器）把 TAIL 的值读成别的字段、末字段凭空丢失，且没有任何错误通道。
/// 现在按静态位置回填、运行期不存在的元素置 `Null`（与「视图解不出」同一
/// 口径），于是 `length() == layout.fields.length()` 恒成立。
pub fn decode_record_ordered(
  layout : RecordLayout,
  record : BytesView,
) -> Result[Array[CellValue], DecodeError] {
  // 与 decode_record / decode_record_strict / encode_record 共享**同一份**
  // 公开布局边界（C1 + 2026-11-21 审计）：手建布局的跨度不变量
  // （`total_length == byte_length * occurs`）、非负偏移、PIC 写入宽度与
  // 槽位一致，五条入口必须是同一个域。旧实现漏了这一道，于是
  // `occurs=3, total_length=0` 的布局：map/strict/encode/roundtrip 全报
  // FieldOutOfBounds，只有 `decode_record_ordered` 返回 3 个值。
  //
  // 顺带：这一道也让下面 `offset + (k-1) * byte_length` 的 Int32 累乘安全
  // （跨度不变量成立时 k < occurs，元素偏移必在布局内）。
  // ODO：按记录字节里的对象值重编译，实际元素数决定后续字段偏移。
  let actual_layout = if layout_has_odo(layout) {
    match layout_with_odo_counts_from_bytes(layout, record) {
      Ok(l) => l
      Err(e) => return Err(e)
    }
  } else {
    layout
  }
  match check_layout_encode_bounds(actual_layout) {
    Some(e) => return Err(e)
    None => ()
  }
  if record.length() < actual_layout.byte_length {
    return Err(RecordTooShort(actual_layout.byte_length, record.length()))
  }
  // 运行期字段按 path 建索引：**偏移与 PIC 仍取运行期的**（ODO 收缩后
  // TAIL 的位置会变），只借静态布局决定「有哪些列、哪个顺序」。
  let actual_by_path : Map[String, FieldLayout] = Map([])
  for f in actual_layout.fields {
    actual_by_path[f.path] = f
  }
  let out : Array[CellValue] = []
  for field in layout.fields {
    // 与 decode_record_impl 的 OCCURS 展开保持一致：每个元素各占一列
    if field.occurs > 1 {
      let src : FieldLayout? = actual_by_path.get(field.path)
      let mut k = 1
      while k <= field.occurs {
        match src {
          Some(af) =>
            // 运行期元素数可能小于静态声明（组级 ODO）：多出来的列给 Null
            if k > af.occurs {
              out.push(Null)
            } else {
              let elem : FieldLayout = {
                ..af,
                offset: af.offset + (k - 1) * af.byte_length,
              }
              match decode_field(elem, record, actual_layout.float_mode) {
                Ok(v) => out.push(v)
                // 与 decode_record_with 同一条分支：重定义视图解不出 → Null，
                // 主视图解不出 → 报错。列数不变（D2）。
                Err(e) =>
                  if af.is_redefining {
                    out.push(Null)
                  } else {
                    return Err(e)
                  }
              }
            }
          None => out.push(Null)
        }
        k = k + 1
      }
      continue
    }
    match actual_by_path.get(field.path) {
      Some(af) =>
        match decode_field(af, record, actual_layout.float_mode) {
          Ok(v) => out.push(v)
          Err(e) =>
            if af.is_redefining {
              out.push(Null)
            } else {
              return Err(e)
            }
        }
      // **静态有、运行期没有**（ODO 收缩掉的元素，或视图被整段裁掉）：
      // 显式 Null 占住这一列，绝不把后面的值前移过来（review16 D2）。
      None => out.push(Null)
    }
  }
  Ok(out)
}

///|
/// 批量解码定长记录流。
///
/// `record_length` 由调用方给出（因为真实文件里记录之间可能有 RDW/BDW 头、
/// 或记录长度由文件头声明，不一定等于 layout 的字节数）。
///
/// 规则：
///   - `record_length <= 0` → `InvalidRecordLength`（**参数非法**，不是数据坏）
///   - `record_length < layout.byte_length` → RecordTooShort（无法解码）
///   - 数据为空（`total == 0`）→ RecordTooShort（连一条记录都装不满）
///   - 数据连一条记录都装不满（`total < record_length`）→ RecordTooShort
///   - `total % record_length != 0`（且至少一条记录）→ RecordRemainder
///     （残缺尾记录，**不**静默丢弃；消息说明尾随多少字节 / 共多少字节 /
///     记录长度多少，而不是把它当成「记录太短」）
///   - 记录之间**不**做任何对齐填充跳过
///
/// ## 空数据为什么必须报错（review16 D6）
///
/// `total % record_length == 0` 对 0 字节恒成立，于是空缓冲曾经绕过整条残缺
/// 判据，返回 `Ok([])`：
///
/// ```text
/// decode_record(l, b"")   → Err(record too short: expected 5 bytes, got 0)
/// decode_records(l, b"", 5) → Ok(len=0)                      ← 两个入口相反
/// ```
///
/// 而 API.md 的残缺口径表要求 `total < record_length → RecordTooShort`，
/// CLI 对空数据文件也 exit 1（「空文件不是成功解码了 0 条记录」）。库里放行
/// 会让每个调用方各自补一次这个判断，漏掉的那个就把坏输入当成了成功。
///
/// ## 内存：批量入口只带空洞字节（review16 D7）
///
/// 布局有静态空洞时，宽容解码需要把「没有字段承载的字节」带出 decode。旧实现
/// 在**每一行**挂 `__record_bytes` = 整条记录：40004 字节记录 × 5000 行
/// 就是 200 MB 的副本（输入本身才 200 MB，进程峰值 403 MB），而真正用到的
/// 只有空洞那几个字节（`__record_bytes` 只服务 `gap_carrier_report` 的
/// 空洞位置）。
///
/// 现在批量入口挂 `__tail_hex` / `__filler_hex` + 配套几何：字节数等于
/// **静态空洞**的字节数，语义与整条副本等价 ——
///   - `render_jsonl` 本来就按空洞区间从载体取字节，取到的字节逐字相同；
///   - `encode_record` 的 JSONL 分支按几何做绝对位置回填，与
///     `__record_bytes` 共用同一份 `gap_carrier_report`；
///   - 带的是**静态**（最宽）空洞：一个视图在 decode 之后被改成 `Null` 时
///     新暴露的字节仍由这份载体提供，不会落回 0x40。
///
/// 单条入口 `decode_record` / `decode_record_strict`（内存有界）保持整条
/// `__record_bytes`，既有语义与既有测试不变；确实需要整条副本的批量调用方
/// 传 `whole_record_bytes=true` 回到旧行为（代价就是上面那 200 MB）。
pub fn decode_records(
  layout : RecordLayout,
  data : BytesView,
  record_length : Int32,
  whole_record_bytes~ : Bool = false,
) -> Result[Array[Map[String, CellValue]], DecodeError] {
  if record_length <= 0 {
    // **参数非法自成一类**（review16 D6）：旧实现借用 `RecordTooShort`，
    // 于是 `--record-length 0` 被说成「记录太短：expected 4 bytes, got 0」，
    // 把用户指向数据文件，而毛病在参数。
    return Err(InvalidRecordLength(record_length, layout.byte_length))
  }
  // **`record_length` 是权威，不再被 ODO 探测覆盖**（2026-12-10 评审修复）。
  //
  // 旧实现在 `has_odo && record_length == layout.byte_length` 时用首条记录的
  // 对象值重算长度，本意是「调用方没给长度时别拿静态上界切」。但它无法区分
  // 「调用方没给」与「调用方显式给的正好等于上界」，于是：
  //
  //   `decode --record-length 9`（ODO 静态布局 9、18 字节数据）
  //     → 被悄悄按 6 切，输出 3 条记录，exit 0；
  //   `verify   --record-length 9` → 按 9 切，报 byte mismatch，exit 1。
  //
  // 同一份输入、同一个显式长度，两个子命令给出相反结论，且静默的那条是
  // decode。现在默认长度由调用方（CLI 用 `RecordLayout::record_length_for_data`）
  // 显式算好再传进来；这里对传入值不做二次猜测 —— 「不猜」是本库的第一原则。
  let rec_len = record_length
  let has_odo = layout_has_odo(layout)
  if rec_len < layout.byte_length && !has_odo {
    return Err(RecordTooShort(layout.byte_length, rec_len))
  }
  let total = data.length()
  // **空缓冲显式分叉**（review16 D6）：`0 % rec_len == 0` 会让空数据绕过下面
  // 整条残缺判据，返回 `Ok([])` —— 与 `decode_record(l, b"")` 的
  // `RecordTooShort(rec_len, 0)` 直接相反，也与 CLI（空数据文件 exit 1）
  // 相反。「一条记录都装不满」是残缺，不是「成功解码了 0 条记录」。
  if total == 0 {
    return Err(RecordTooShort(rec_len, 0))
  }
  if total % rec_len != 0 {
    // 两种残缺形态含义不同：连一条记录都不够 vs 有完整记录 + 尾部残留字节。
    // 曾经统一报 RecordTooShort(record_length, total % record_length)，
    // 于是 5 字节 / 记录长 4 被说成「expected 4 bytes, got 1」。
    if total < rec_len {
      return Err(RecordTooShort(rec_len, total))
    }
    return Err(RecordRemainder(total, rec_len, total % rec_len))
  }
  // **布局事实算一次**（2026-12-03 性能轮）：边界校验与静态空洞判定都只依赖
  // 布局，而记录数是文件长度的函数。旧实现每条记录重算一遍（一次 O(字段数)
  // 遍历 + 两趟 written_intervals 的排序），在 5000 条记录上占掉 decode 的
  // 三成以上，且算的是**同一份答案**。语义零变化：decode_record_with 与
  // decode_record 走同一段解码逻辑。
  let facts = layout_facts(layout)
  let out : Array[Map[String, CellValue]] = []
  let mut pos = 0
  while pos < total {
    let rec = data[pos:pos + rec_len]
    match
      decode_record_with(
        layout,
        facts,
        rec,
        false,
        carrier=if whole_record_bytes { WholeRecord } else { HolesOnly },
      ) {
      Ok(m) => out.push(m)
      Err(e) => return Err(e)
    }
    pos = pos + rec_len
  }
  Ok(out)
}

///|
/// **`CellValue` 必须能直接打印**（2026-12-12 第十轮评审）。
///
/// `decode_record` 的返回类型是 `Map[String, CellValue]`，而 `Map` 的 `Show`
/// 要求元素也实现 `Show`。旧实现只有 `to_display` 这个**方法**，没有 trait
/// 实现，于是消费者最自然的第一步 ——
///
///     let row = @copybook.decode_record(layout, bytes)
///     println(row)                             // error [4018]: CellValue does not implement Show
///
/// —— 编译不过，且错误信息只提 `Map` 的约束，看不出该调什么。README 的库
/// 用法示例因此在真实消费者工程里逐字复制是跑不通的（第十轮实测）。
///
/// 语义直接复用 `to_display`：`Map` / 数组打印出来的就是表格上看的文本，
/// 不再引入第三套格式。浮点那一支同样与 `cell_to_json` 同源
/// （`format_json_number`），所以 `Show` 也保住 `-0` 的符号位。
pub impl Show for CellValue with fn to_string(self) {
  self.to_display()
}

///|
/// 单元格的字符串形式。
///
/// **表格走这里；JSONL 走 `output.mbt` 的 `cell_to_json`** —— 两条路不是
/// 同一个函数，所以「共用」这句话必须逐分支核对，不能当成理所当然：
///   - `Int` / `Decimal` / `Text` / `Bool` / `Bytes`：两边文本一致；
///   - **浮点**：`cell_to_json` 在 CB-17 就改用了 `format_json_number`
///     （reinterpret 成 Int64 取符号位），这里曾继续用 `f.to_string()`，
///     而 `Double::to_string()` 对 ±0 都返回 `"0"` —— 于是同一条 COMP-1 记录
///     `80 00 00 00` 的 JSONL 是 `{"R.A":-0}`、`--format table` 的单元格是
///     `0`（第十五轮评审 D3）。现在两边同源，浮点也一致。
///
/// `Null` 渲染成空串（表格里显示为空白；JSONL 里由 `cell_to_json` 转 `null`）。
pub fn CellValue::to_display(self : CellValue) -> String {
  match self {
    Null => ""
    Text(s) => s
    Int(i) => i.to_string()
    Decimal(d) => d.to_string()
    // **不能用 `f.to_string()`**（第十五轮评审 D3）：`Double::to_string()`
    // 丢掉 ±0 的符号位（两边都印 `"0"`），而 HFP 的 ±0 字节不同
    // （`80 00 00 00` vs `00 00 00 00`），FIDELITY.md §2.3/§3 承诺各自往返。
    // `format_json_number`（jsonl.mbt）按符号位判负零，与 `cell_to_json`
    // 同一份实现；NaN / ±Infinity / 指数记法的文本与旧输出逐字相同。
    Float(f) => format_json_number(f)
    FloatRaw(f, _) => format_json_number(f)
    Bool(b) => if b { "true" } else { "false" }
    Bytes(bs) => {
      let sb = StringBuilder()
      for i = 0; i < bs.length(); i = i + 1 {
        if i > 0 {
          sb.write_char(' ')
        }
        sb.write_string(hex2(bs[i].to_int()))
      }
      sb.to_string()
    }
  }
}
