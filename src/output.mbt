// 输出渲染 —— JSONL / 定宽表格 / 布局报告
//
// 三个 `render_*` 都返回 `String`，不直接打印：这样调用方可以写文件、
// 可以做测试断言、可以在 CLI 里加前缀，也可以组合成流式输出。
//
// 全部用 `StringBuilder` 累积，不做字符串 `+=`（那会造成 O(n²) 拷贝）。

///|
/// 把 `CellValue` 转成 JSON 值。
///
/// 映射规则：
///   - `Null`    → `null`
///   - `Text`    → JSON string（`Json::string` 负责转义 `"` `\` 与控制字符）
///   - `Int`     → JSON number（**用 `repr` 传十进制原文**，避免 Int64 被
///                 Double 截断：`123456789012345678` 转 Double 会丢精度）
///   - `Decimal` → JSON number，按 `to_string()` 的十进制原文
///   - `Float`   → 有限值输出 JSON number（`repr` 原文）；**±Inf/NaN 不是
///                 合法 JSON 字面量**，按 IEEE 754 文本约定输出带引号的
///                 字符串 `"Infinity"` / `"-Infinity"` / `"NaN"`。
///                 `parse_jsonl_row` 能把这三个串解回 Float（R4 契约）。
///   - `Bool`    → JSON boolean
///   - `Bytes`   → 十六进制小写字符串（`"0102AB"`），因为 JSON 没有字节类型
///
/// **不使用 `Json::number(d)` + 自动格式化**：那会把 `1234567.89` 变成
/// `1234567.8900000001` 这类浮点噪声。COBOL 数值必须原样呈现。
fn cell_to_json(v : CellValue) -> Json {
  match v {
    Null => Json::null()
    Text(s) => Json::string(s)
    Int(i) => Json::number(0.0, repr=i.to_string())
    Decimal(d) => {
      // **越域的 Decimal 必须以 JSON 字符串输出**（第四轮评审 api-F3）：
      // `Decimal::to_string` 对 |scale| 超界返回 `"<Decimal scale N out of
      // range>"`，把它塞进 `Json::number(repr=…)` 会写出一份**语法非法的
      // JSON**（未加引号的 `<`）。手建 Decimal 才到得了这里，但输出仍必须
      // 可解析 —— 标记字符串是唯一既保真又可解析的形态。
      let text = d.to_string()
      if text.has_prefix("<") {
        Json::string(text)
      } else {
        Json::number(0.0, repr=text)
      }
    }
    Bool(b) => Json::boolean(b)
    Float(f) =>
      if f != f {
        // NaN：自反不等是 NaN 的唯一可靠判定
        Json::string("NaN")
      } else if f == 1.0 / 0.0 {
        Json::string("Infinity")
      } else if f == -1.0 / 0.0 {
        Json::string("-Infinity")
      } else {
        // **用 format_json_number，不用 f.to_string()**（CB-17）：
        // `Double::to_string()` 对 -0.0 与 +0.0 都返回 "0"，符号位在文本
        // 这一环丢失 —— 而 HFP 的 ±0 字节不同（`80 00 00 00` vs
        // `00 00 00 00`），FIDELITY.md §2.3/§3 明确承诺两者各自往返。
        // `format_json_number` 已经用 reinterpret 的符号位正确处理负零
        // （jsonl.mbt），这里与它统一，避免同一语义两处实现漂移。
        Json::number(f, repr=format_json_number(f))
      }
    // COMP-2 超 `Double` 精度的值（CB-21）：数值列与 `Float` 完全一致，
    // 原始字节由 `__float_hex` 旁路单独携带（见 render_jsonl 末尾）。
    FloatRaw(f, _) =>
      if f != f {
        Json::string("NaN")
      } else if f == 1.0 / 0.0 {
        Json::string("Infinity")
      } else if f == -1.0 / 0.0 {
        Json::string("-Infinity")
      } else {
        Json::number(f, repr=format_json_number(f))
      }
    Bytes(bs) => {
      let sb = StringBuilder()
      for i = 0; i < bs.length(); i = i + 1 {
        write_hex_byte(sb, bs[i].to_int())
      }
      Json::string(sb.to_string())
    }
  }
}

///|
/// 这个 PIC 是不是**二进制浮点**（COMP-1 / COMP-2）。
///
/// 「某单元格印成什么」的唯一判据点：`numeric_text_json`（JSONL 侧）与
/// `cell_text`（表格侧）都问这一处，避免同一语义两处漂移。
fn pic_is_binary_float(pic : PicClause) -> Bool {
  let is_numeric = match pic.category {
    Numeric => true
    _ => false
  }
  if !is_numeric {
    return false
  }
  match pic.usage {
    Comp1 => true
    Comp2 => true
    _ => false
  }
}

///|
/// **某个 `CellValue` 在某个 PIC 上印成什么文本** —— 表格与 `to_display`
/// 的唯一口径（review16 D3）。
///
/// 修复前的自相矛盾：
///
/// ```text
/// render_jsonl(decode(rec))       → {"R.A":2.0848244276918748e-16}
/// render_table(decode(rec))       → 2.0848244276918748e-16
/// render_table(parse(第一行))      → 0.00000000000000020848244276918748
/// ```
///
/// 根因：`to_display` 只对 `Float` / `FloatRaw` 走 `format_json_number`，
/// `Text` 原串直出；而 `parse_jsonl_row` 把每个 JSON number 存成 `Text`
/// （原文优先，指数形式被展开成定点串）。于是「同一份数据两次导出可逐字节
/// 比较」在 COMP-1/COMP-2 上失效，列宽也跟着从 22 撑到 34。
///
/// 现在按 PIC 决定文本分支：
///   - COMP-1 / COMP-2 上的 `Text`：先 `parse_double` 再 `format_json_number`
///     （与 `numeric_text_json` 的浮点分支同一条），解析失败退回原串
///     （手写的坏字面量不该被印成 `0`）；
///   - 其余一律 `to_display()`：`Int` / `Decimal` / `Bytes` / `Bool` 的文本
///     与 JSONL 一致，浮点分支也走同一个 `format_json_number`。
fn cell_text(pic : PicClause, v : CellValue) -> String {
  ignore(pic)
  match v {
    // 表格文本与 JSONL 的数值文本同源（review19 C2 / review20）：float 字段
    // 的合法文本（含指数/精确十进制）原样显示，不再经 parse_double 缩成
    // binary64 最短表示。
    Text(s) => s
    _ => v.to_display()
  }
}

///|
/// **数值类 PIC 上的 `Text` 单元格怎么写回 JSON number**（review15 O2）。
///
/// `parse_jsonl_row` 把 `Json::Number` 一律存成 `Text`（原文优先，见 CB-44），
/// 于是「`render` → `parse` → `render`」的第二次导出会把数值字段写成
/// JSON **字符串**：
///
/// ```text
/// render(decode(x))         → {"R.N":123,"R.C":10}
/// render(parse(那一行))      → {"R.N":"123","R.C":"10"}
/// ```
///
/// 与 `cell_to_json` 的契约（Int / Decimal / 有限 Float 输出 JSON number、
/// API §6）直接冲突，也让「同一份数据两次导出可逐字节比较」失效。
///
/// 判据分三支：
///
///   · **字符 / 编辑型**（`X` `A` `N` / numeric-edited）：值本来就是文本，
///     一个字符串 `"123"` 不是数字 —— 保持字符串；
///   · **COMP-1 / COMP-2**：值是 double，按 `format_json_number` 写回
///     （指数记法 `1e-7` 与 `-0` 都按同一套规则，与 decode 侧逐字节一致）；
///   · **定点数值**（zoned / COMP / COMP-3 / COMP-5）：原文就是精确十进制
///     （`Decimal::to_string` 的形态），用 `repr` 原样写回，**不经过 Double**
///     （19 位金额过一遍浮点就变 17 位）。
///
/// `repr` 原样写出的前提是它本身是合法 JSON number 字面量：手写的
/// `{"R.A":"007"}` 里那个前导零不是合法字面量，照抄会产出一行谁都读不了的
/// JSON —— 这时退回字符串，宁可少一次 type 收敛，也不写出坏 JSON。
fn numeric_text_json(pic : PicClause, s : String) -> Json {
  let is_numeric = match pic.category {
    Numeric => true
    _ => false
  }
  if !is_numeric {
    return Json::string(s)
  }
  // 「是不是浮点」与表格的 `cell_text` 同源判据（review16 D3）。
  if pic_is_binary_float(pic) {
    // 浮点字段上用户给出的十进制原文若本身就是合法 JSON number（含指数），
    // 必须原样保留全部有效位：先 parse_double 再 format 会把 56 位 HFP
    // 可表达的 `8 + 2^-52` 缩成 `8`（review19）。
    if json_number_literal(s, allow_exponent=true) {
      // 保留用户/上游给出的 JSON number 原文（含指数形态）：第二次导出
      // 与第一次逐字节相同，且不会把 56 位 HFP 可表达的值缩成 binary64
      // 的最短文本（review19）。
      return Json::number(0.0, repr=s)
    }
    // 非 JSON number 文本（"inf"/"nan"/"1_000"/".5" 等）不得经 parse_double
    // 写成裸 Infinity/NaN 或改写成别的数字：render_jsonl 必须始终输出
    // 合法 JSON（review20）。
    return Json::string(s)
  }
  if json_number_literal(s) {
    return Json::number(0.0, repr=s)
  }
  Json::string(s)
}

///|
/// HFP COMP-2 的 `Float` 值需要不需要附带 `__float_hex`？
///
/// HFP long 的尾数在首十六进制位 ≥ 2 时有 54..56 位精度，比 binary64 多
/// 3 位。decode 对「低 3 位为 0、恰好能被 Double 表示」的值不产 FloatRaw，
/// 但 render 写出的 Double 最短十进制只保证还原 Double：同一个十进制再按
/// 56 位 HFP 精确舍入时可能落到相邻的 HFP 网格点（如 2^-253 →
/// `0180000000000000` 的文本重编码变成 `...02`，review19）。
/// 这里直接算出该值编码后的字节，并按 render 将要写出的文本走一遍精确
/// 舍入；不一致时返回原字节以挂 `__float_hex`。
fn hfp_comp2_render_hex(d : Double, layout : RecordLayout) -> Bytes? {
  if layout.float_mode != Hfp || !(d == d) {
    return None
  }
  if d == 1.0 / 0.0 || d == -1.0 / 0.0 || d == 0.0 {
    return None
  }
  let actual = match hfp_encode_long(d, 0) {
    Ok(b) => b
    Err(_) => return None
  }
  // 首十六进制位为 1 时 HFP 的精度就是 53 位（与 Double 相同），无需旁路。
  if actual.length() < 2 || ((actual[1] >> 4) & 0xF) <= 1 {
    return None
  }
  let text = format_json_number(d)
  let parts = match parse_float_decimal_parts(text) {
    Some(p) => p
    None => return Some(int_array_to_bytes(actual))
  }
  let again = match
    encode_decimal_float_exact(0, parts.0, parts.1, parts.2, true, Hfp) {
    Ok(b) => b
    Err(_) => return Some(int_array_to_bytes(actual))
  }
  if actual.length() != again.length() {
    return Some(int_array_to_bytes(actual))
  }
  let mut same = true
  for i, b in actual {
    if again[i] != b {
      same = false
      break
    }
  }
  if same {
    None
  } else {
    Some(int_array_to_bytes(actual))
  }
}

///|
fn int_array_to_bytes(xs : Array[Int32]) -> Bytes {
  let out : Array[Byte] = []
  for x in xs {
    out.push(x.to_byte())
  }
  Bytes::from_array(out)
}

///|
/// `s` 是不是一个**合法 JSON number 字面量**（RFC 8259 的定点形态：可选
/// `-`、无前导零、可选小数部分；不含指数 —— 指数由 `parse_jsonl_row` 展开
/// 成定点串，不会出现在这里）。
///
/// 只服务 `numeric_text_json` 的 `repr` 直写：`Json::number(repr=…)` 会把
/// 这段文本原样拼进 JSON，任何偏差（`+1`、`007`、`.5`、空串）都会产出一行
/// 解析不回来的 JSON。
fn json_number_literal(s : String, allow_exponent~ : Bool = false) -> Bool {
  let n = s.length()
  if n == 0 {
    return false
  }
  let mut i = 0
  if s[0] == '-' {
    i = 1
    if i == n {
      return false
    }
  }
  // 整数部分：单个 0，或非 0 开头的数字串
  let int_start = i
  while i < n && s[i] >= '0' && s[i] <= '9' {
    i = i + 1
  }
  if i == int_start {
    return false
  }
  if i - int_start > 1 && s[int_start] == '0' {
    return false
  }
  if i < n && s[i] == '.' {
    i = i + 1
    let frac_start = i
    while i < n && s[i] >= '0' && s[i] <= '9' {
      i = i + 1
    }
    if i == frac_start {
      return false
    }
  }
  if allow_exponent && i < n && (s[i] == 'e' || s[i] == 'E') {
    i = i + 1
    if i < n && (s[i] == '+' || s[i] == '-') {
      i = i + 1
    }
    let exp_start = i
    while i < n && s[i] >= '0' && s[i] <= '9' {
      i = i + 1
    }
    if i == exp_start {
      return false
    }
  }
  i == n
}

///|
/// 字节串 → 小写十六进制（`__float_hex` / `__filler_hex` / `__tail_hex`
/// 三个旁路键共用同一表示，避免同一格式三处实现）。
fn bytes_to_hex_lower(bs : Bytes) -> String {
  let sb = StringBuilder()
  for i = 0; i < bs.length(); i = i + 1 {
    write_hex_byte(sb, bs[i].to_int())
  }
  sb.to_string()
}

///|
/// 把一个小写十六进制数字直接写进 `StringBuilder`。
///
/// **不返回 String**（2026-12-03 性能轮）：旧实现 `hex_lower(v) -> String`
/// 每调用一次就产出一个新字符串（0..9 走 `to_string()`，每次都是分配），
/// 而所有渲染点都是「每字节调两次」。一个 2000 字节的空洞因此要分配约
/// 4000 个短字符串 —— `__filler_hex` / `__tail_hex` 携带大 FILLER 区时，
/// 这是解码那类布局的主要常数开销。写出字符与旧实现逐字节相同。
fn write_hex_digit(sb : StringBuilder, v : Int32) -> Unit {
  let d = if v < 10 { 0x30 + v } else { 0x57 + v }
  sb.write_char(d.unsafe_to_char())
}

///|
/// 把一个字节写成两位小写十六进制。
fn write_hex_byte(sb : StringBuilder, v : Int32) -> Unit {
  write_hex_digit(sb, (v >> 4) & 0xF)
  write_hex_digit(sb, v & 0xF)
}

///|
/// 空洞区间 → JSON 数组 `[[start, end], ...]`（B1，2026-11-12）。
///
/// 与 `__tail_hex` / `__filler_hex` 成对写出：字节序列本身说明「是什么」，
/// 区间说明「在哪里」。encode 端按区间做绝对位置映射，才能处理「部分视图
/// 解出 + 编辑」的任意形态——只带字节序列时，长度只能证明字节数对，证明
/// 不了位置对；快照长度恰好等于超集长度时会静默写到错误偏移上。
fn gap_intervals_json(gaps : Array[(Int32, Int32)]) -> Json {
  let arr : Array[Json] = []
  for (s, e) in gaps {
    arr.push(
      Json::array([
        Json::number(s.to_double(), repr=s.to_string()),
        Json::number(e.to_double(), repr=e.to_string()),
      ]),
    )
  }
  Json::array(arr)
}

///|
/// 计算一条记录里「只有重定义视图覆盖」的**尾部**字节区间（所有主视图字段
/// 结束之后、记录长度之前的部分，见 encode 层 `primary_tail_gaps`），并从
/// `row` 携带的原始记录字节（`__record_bytes`，由宽容解码在布局存在尾部
/// 空洞时写入）中取出这段字节，渲染为小写十六进制串。
///
/// **同时返回区间几何**（B1）：只有字节序列时 encode 无法把快照映射回原偏移。
///
/// 返回 `None` 的情形：没有尾部空洞 / 没有原始字节信息（手写 JSON、非 decode
/// 来源）。
///
/// **全 0x40 也带出**（CB-27，2026-11-29 第三十五轮）：此前的「未赋值工作存储
/// 区惯例，不携带」与本项目自己的 encode 判据（CB-20-3：空洞无载体 → 报错）
/// 直接冲突 —— `render_jsonl` 不发的键，`parse_jsonl_row` + `encode_record`
/// 一律当成「被人为删掉」，于是 **decode 自己的输出无法被 encode 吃回去**：
///
/// ```text
/// $ copybook decode --copybook fill.cpy --data fill.dat     # 05 FILLER PIC X(2)，数据 C1 C2 40 40 C5 C6
/// {"R.A":"AB","R.B":"EF"}
/// $ copybook encode --copybook fill.cpy --json out.jsonl --out rt.dat
/// encode: invalid bypass key: hole bytes have no carrier: 2 byte(s) at [2,4) ...   exit 1
/// ```
///
/// 同一份数据 `verify` 却报 `byte-identical roundtrip`（内存路径有
/// `__record_bytes`）—— 两条路径互相矛盾。而 FILLER 区填空格是真实 copybook
/// 的常态，所以「JSONL 路径的 L1」在实际数据上从来就不成立。
///
/// 现在空洞字节一律带出（含全 0x40），于是「JSONL 里缺这个键」重新变回一个
/// **确定**的信号：只可能来自删键/手写/过滤，而不是 decode 的合法输出。
fn layout_tail_gap_bytes(
  layout : RecordLayout,
  row : Map[String, CellValue],
) -> (String, Array[(Int32, Int32)])? {
  // 用真实行值判定空洞（CB-16）：值为非 Null 的视图会把自己那段字节写好，
  // 那段就**不是**空洞，不能把原始字节当旁路信息带出去（否则编码时回填会
  // 覆盖视图的值，编辑被静默丢弃）。
  let gaps = primary_tail_gaps(layout, Some(row))
  if gaps.length() == 0 {
    return None
  }
  gap_bytes_from_row(row, "__tail_hex", gaps)
}

///|
/// 中部空洞旁路（P1-2）：FILLER 占据的区间（或手工布局的裂缝）不属于
/// 任何字段，decode 结果里没有承载，JSONL 必须把它带出去才能字节保真。
/// 与 layout_tail_gap_bytes 同一手法：区间并集 → 从 `__record_bytes`
/// 取字节 → 小写十六进制。
/// **同时返回区间几何**（B1），理由同上。
///
/// 全 0x40 也带出，理由与 `layout_tail_gap_bytes` 同一段（CB-27）。
fn layout_filler_gap_bytes(
  layout : RecordLayout,
  row : Map[String, CellValue],
) -> (String, Array[(Int32, Int32)])? {
  // 同上（CB-16）：按真实行值算空洞 —— 视图非 Null 时它那段不是空洞。
  let gaps = filler_gaps(layout, Some(row))
  if gaps.length() == 0 {
    return None
  }
  gap_bytes_from_row(row, "__filler_hex", gaps)
}

///|
/// 从一行里取**空洞字节**（`gaps` 按偏移升序，字节按同一顺序拼成十六进制）。
///
/// 两个来源，优先第一个：
///
/// 1. `__record_bytes` —— 内存路径（decode / verify）挂的原始记录字节，是
///    字节的**真值**；
/// 2. 行自身的旁路单元格 `__filler_hex` / `__tail_hex`（`parse_jsonl_row`
///    把它们还原成 `Bytes`）。
///
/// 第 2 条是 review15 O1 的修复点：`parse_jsonl_row` **不产生**
/// `__record_bytes`（它只还原 JSONL 里存在的键），于是旧实现在
/// 「`render` → `parse` → `render`」这条链上第二个 `render` 拿不到任何字节、
/// 整套旁路键静默消失：
///
/// ```text
/// decode → render:  {"R.A":"AB","R.B":"CD","__filler_hex":"f1f2f3","__filler_gap":[[2,5]]}
/// parse  → render:  {"R.A":"AB","R.B":"CD"}      ← 空洞字节没有载体了
/// ```
///
/// 同一份数据连续导出两次不再逐字节相同（`render_jsonl` 的 docstring 与
/// API §6 都承诺过），第二次的输出喂回 `encode` 还会被 CB-20-3 拒绝。
///
/// **长度必须与几何一致**：字节序列只证明「有几个字节」，位置由 `gaps` 决定；
/// 长度对不上就退回「没有载体」（`None`），让 encode 显式拒绝，而不是写一段
/// 错位的十六进制。
fn gap_bytes_from_row(
  row : Map[String, CellValue],
  key : String,
  gaps : Array[(Int32, Int32)],
) -> (String, Array[(Int32, Int32)])? {
  match row.get("__record_bytes") {
    Some(Bytes(record)) => {
      // 空洞必须完整落在原始记录内
      for (_, e) in gaps {
        if e > record.length() {
          return None
        }
      }
      let sb = StringBuilder()
      let mut any = false
      for (s, e) in gaps {
        for i = s; i < e; i = i + 1 {
          any = true
          write_hex_byte(sb, record[i].to_int())
        }
      }
      if !any {
        return None
      }
      Some((sb.to_string(), gaps))
    }
    _ =>
      // **紧凑载体带几何**（review16 D7）：`decode_records` 不再给每行复制
      // 整条记录，只挂空洞字节 —— 而且是**静态**（最宽）空洞的字节，因为
      // 一个视图在 decode 之后被改成 `Null` 会把那段重新暴露成空洞。
      //
      // 于是「载体字节对应的区间」可以比「此刻的空洞」更宽：这里按存储几何
      // 定位字节、再与当前空洞求交，取到的字节与从整条记录里切出来的逐字节
      // 相同。没有几何时退回旧的长度匹配（手写 `__tail_hex` / JSONL 老文件）。
      match row.get(key) {
        Some(Bytes(bs)) =>
          match stored_gap_spec(row, key) {
            Some(stored) =>
              match gap_bytes_through_spec(stored, gaps, bs) {
                Some(hex) => Some((hex, gaps))
                None => {
                  // 几何与字节对不上（被编辑过 / 损坏）：退回长度匹配，
                  // 长度也不对就明确「没有载体」，让 encode 报错而不是写坏字节。
                  let mut want : Int32 = 0
                  for (s, e) in gaps {
                    want = want + (e - s)
                  }
                  if stored.length() == 0 && bs.length() == want {
                    Some((bytes_to_hex_lower(bs), gaps))
                  } else {
                    None
                  }
                }
              }
            None => {
              let mut want : Int32 = 0
              for (s, e) in gaps {
                want = want + (e - s)
              }
              if bs.length() == want {
                Some((bytes_to_hex_lower(bs), gaps))
              } else {
                None
              }
            }
          }
        _ => None
      }
  }
}

///|
/// 载体键对应的几何键（`__tail_hex` → `__tail_gap`，`__filler_hex` →
/// `__filler_gap`）。
fn gap_key_for(hex_key : String) -> String {
  if hex_key == "__tail_hex" {
    "__tail_gap"
  } else {
    "__filler_gap"
  }
}

///|
/// 行里该载体自带的几何（`parse_jsonl_row` / decode 都把它存成规范串
/// `"2:4"` / `"6:10;4:6"`）。没有几何返回 `None`。
fn stored_gap_spec(
  row : Map[String, CellValue],
  hex_key : String,
) -> Array[(Int32, Int32)]? {
  match row.get(gap_key_for(hex_key)) {
    Some(Text(s)) => gap_spec_ranges(s)
    _ => None
  }
}

///|
/// 按**存储几何**把载体字节映射到当前空洞上（review16 D7）。
///
/// `stored` 是载体字节对应的区间（升序、互不重叠，可能比 `gaps` 宽），
/// `gaps` 是此刻真正的空洞（它的子集）。返回的十六进制串只含 `gaps` 的
/// 字节，顺序与 `gaps` 一致。
///
/// 任一当前空洞不能完整落在某个存储区间内时返回 `None`（几何与字节不再
/// 对应），由调用方退回长度匹配 / 报「没有载体」。
fn gap_bytes_through_spec(
  stored : Array[(Int32, Int32)],
  gaps : Array[(Int32, Int32)],
  bs : Bytes,
) -> String? {
  if stored.length() == 0 {
    return None
  }
  // **载体长度必须等于几何总长**（review32）：字节序列只证明「有几个字节」，
  // 位置由 stored 决定。长度对不上就退回 None（让 encode 显式拒绝），而不是
  // 按几何前缀读出、把多余的字节静默丢弃 —— 那违反「绝不静默修正」。
  let mut want : Int32 = 0
  for (s, e) in stored {
    want = want + (e - s)
  }
  if bs.length() != want {
    return None
  }
  let sb = StringBuilder()
  let mut si = 0
  // 存储区间起点的字节下标（每个区间在 bs 里按顺序占 `e - s` 个字节）
  let mut base = 0
  for (s, e) in gaps {
    while si < stored.length() && stored[si].1 <= s {
      base = base + (stored[si].1 - stored[si].0)
      si = si + 1
    }
    if si >= stored.length() {
      return None
    }
    let (ss, se) = stored[si]
    if s < ss || e > se {
      return None
    }
    for i = s; i < e; i = i + 1 {
      let idx = base + (i - ss)
      if idx < 0 || idx >= bs.length() {
        return None
      }
      write_hex_byte(sb, bs[idx].to_int())
    }
  }
  Some(sb.to_string())
}

///|
/// 单个 `FieldLayout` 在 `record_length` 内是否可渲染（review17 L3）。
///
/// 判据与 `check_layout_encode_bounds`（encode.mbt）逐条同源：
///   - 记录长度非负；
///   - `offset` / `byte_length` 非负，`offset + byte_length <= record_length`；
///   - 数值类按 PIC 算出的写入宽度（`pic_write_width`）等于槽位 `byte_length`；
///   - `occurs >= 1` 且 `total_length == byte_length * occurs`，
///     `offset + total_length <= record_length`。
///
/// render_jsonl / render_table 返回 `String`、没有错误通道，所以越界的字段
/// 在渲染时被跳过（不写它的 JSONL 键、不生成它的表格列）。同一条布局在
/// 五个 codec 入口（decode / decode_strict / decode_ordered / encode /
/// roundtrip_check）的结论仍是 `FieldOutOfBounds`。
fn render_field_in_bounds(f : FieldLayout, record_length : Int64) -> Bool {
  if record_length < 0L {
    return false
  }
  let start = f.offset.to_int64()
  let elem = f.byte_length.to_int64()
  if start < 0L || elem < 0L || start + elem > record_length {
    return false
  }
  match pic_write_width(f.pic) {
    Some(w) => if w != elem { return false }
    None => ()
  }
  let span = f.total_length.to_int64()
  let expanded = f.occurs.to_int64() * elem
  if f.occurs < 1 || span != expanded || start + span > record_length {
    return false
  }
  true
}

///|
/// JSONL：每行一个 JSON 对象，键是字段路径。
///
/// 每行以 `\n` 结尾（包括最后一行）—— 这是 JSONL 的通行约定，也是
/// `wc -l` 与流式读取器预期的行为。
///
/// **键的顺序**按 `layout.fields` 的偏移顺序，而不是 `Map` 的插入序：
/// 稳定顺序让 diff 有意义，也让"同一份数据两次导出"可逐字节比较。
///
/// **render 无错误通道：越界字段被跳过；调用方应以 decode/encode 的
/// FieldOutOfBounds 为准**（review17 L3）。判据与 codec 入口同源
/// （`render_field_in_bounds`），越界的字段不写出它的键。
pub fn render_jsonl(
  layout : RecordLayout,
  rows : Array[Map[String, CellValue]],
) -> String {
  let sb = StringBuilder()
  // **没有静态空洞 = 没有动态空洞**（2026-12-03 性能轮）：
  // `written_intervals(layout, Some(row))` 只会比 `written_intervals(layout,
  // None)` 多（值为非 Null 的重定义视图会写，而 `None` 一律按「不写」估），
  // 所以 `complement_gaps` 的动态结果只能是静态结果的**子集**。静态洞集为
  // 空时，逐行再算两遍空洞是纯浪费 —— 而且那两遍各带一次排序。
  // 绝大多数真实布局没有洞，这条短路把每条记录省下两次 O(字段数 log 字段数)。
  let static_has_odo = layout_has_odo(layout)
  // 声明别名/下标查询一次建表，之后每键 O(1)（review25 性能）。
  let declared_idx = if static_has_odo {
    Some(build_declared_index(layout))
  } else {
    None
  }
  let static_exact = layout_exact_paths(layout)
  for row in rows {
    // **ODO：每条行按对象值重编译布局**（D3，2026-12-04 验收修复）：
    // 静态 layout 按上界展开，会把不存在的 X(3..5) 也渲染成 null、并把
    // TAIL 的偏移算错。这里按行值里的 CNT 得到实际布局。
    //
    // **重编译失败时不能拿静态布局照常渲染**（review15 O3）：静态布局含
    // 记录里根本不存在的元素（上界展开），渲染出来就是
    // `"R.T.ARR.V(1)(2)":null` 这类凭空键；把这一行喂回 encode 会报
    // `OCCURS DEPENDING ON object 'R.T.N' is missing from the row`。于是
    // 失败时只写**这一行真有的键**（见下面 `odo_resolved` 分支），不编造 null，
    // 也不发空洞旁路（几何本身就没定下来）。
    let (actual_layout, odo_resolved) = if static_has_odo {
      match layout_with_odo_counts_from_values(layout, row) {
        Ok(l) => (l, true)
        Err(_) => (layout, false)
      }
    } else {
      (layout, true)
    }
    let has_gaps = odo_resolved &&
      layout_static_gaps(actual_layout).length() > 0
    let exact_paths = layout_exact_paths(actual_layout)
    let obj : Map[String, Json] = Map([])
    let nib : Map[String, Json] = Map([])
    let floats : Map[String, Json] = Map([])
    // **一遍遍历产出三份旁路信息**（2026-12-03 性能轮）：此前这里对
    // `layout.fields` 走了三趟，每趟都为每个字段调一次 `field_value`
    // （一次 map 查找 + 可能一次下标剥离）。值是同一个值，查三遍没有意义。
    // 键的插入顺序保持不变（先全部字段，再按 __nibbles / __float_hex /
    // __tail_hex / __tail_gap / __filler_hex / __filler_gap 追加），
    // 输出与旧实现逐字节相同。
    // **手建 `occurs > 1` 的元素按 `PATH(i)` 逐项写出**（第五轮评审）：
    // `decode_record` 对这类布局产出 `R.A(1)…R.A(n)` 键，而旧实现只查
    // `field.path`（`R.A`）—— 一次导出就把值换成 `{"R.A":null}`，再喂回
    // `encode` 写出一堆空格（`C1 C2 C3` → `40 40 40`）。解析侧已经按
    // `PATH(i)` 收（0.1.19 J1），导出侧没跟。
    let emit = fn(key : String, f : FieldLayout, v : CellValue) -> Unit {
      // **数值字段写回 JSON number**（review15 O2）：`parse_jsonl_row` 把
      // JSON number 存成 `Text`，若这里一律按单元格类型输出，第二次导出会把
      // `123` 变成 `"123"`。判据在 `numeric_text_json`。
      obj[key] = match v {
        Text(s) => numeric_text_json(f.pic, s)
        _ => cell_to_json(v)
      }
      match v {
        Decimal(d) => {
          // 只有接受半字节的字段（zoned / COMP-3）才能写 __nibbles；否则
          // render 产出的 JSONL 会被同一库的 parse_jsonl_row 拒绝（review19）。
          // 无符号字段的负零会被 encode 归一成正零：sign_nibble 若为 B/D
          // （或 negative），render 不能再把它写出去，否则 parse 会拒绝
          // （review20）。
          let negative_nibble = match d.sign_nibble {
            Some(11) | Some(13) => true
            _ => false
          }
          // encode 对无符号字段会归一负零、以及「值非负但 sign_nibble 为负」
          // 的半字节到默认正号；render 必须与 encode 同源，不把这枚会被
          // parse 拒绝的半字节写出去（review20/21）。
          let unsigned_bad_sign = !f.pic.signed &&
            (
              (d.is_zero() && d.negative) ||
              (negative_nibble && (d.is_zero() || !d.negative))
            )
          if field_accepts_nibbles(f) && !unsigned_bad_sign {
            match (d.sign_nibble, d.pad_nibble) {
              (None, None) => ()
              (sn, pn) => {
                let entry : Map[String, Json] = Map([])
                match sn {
                  Some(n) => entry["sign"] = Json::number(n.to_double())
                  None => ()
                }
                match pn {
                  Some(n) => entry["pad"] = Json::number(n.to_double())
                  None => ()
                }
                nib[key] = Json::object(entry)
              }
            }
          }
        }
        FloatRaw(_, raw) => {
          let is_float = match f.pic.usage {
            Comp1 | Comp2 => true
            _ => false
          }
          if is_float {
            floats[key] = Json::string(bytes_to_hex_lower(raw))
          }
        }
        Float(fv) => {
          let is_comp2 = match f.pic.usage {
            Comp2 => true
            _ => false
          }
          if is_comp2 && actual_layout.float_mode == Hfp {
            match hfp_comp2_render_hex(fv, actual_layout) {
              Some(raw) => floats[key] = Json::string(bytes_to_hex_lower(raw))
              None => ()
            }
          }
        }
        _ => ()
      }
    }
    for field in actual_layout.fields {
      // review17 L3：越界字段跳过（render 无错误通道；与 codec 的
      // FieldOutOfBounds 同一份判据）。
      if !render_field_in_bounds(field, actual_layout.byte_length.to_int64()) {
        continue
      }
      if field.occurs > 1 {
        let mut k = 1
        while k <= field.occurs {
          let key = "\{field.path}(\{k})"
          let elem : FieldLayout = {
            ..field,
            path: key,
            occurs: 1,
            total_length: field.byte_length,
          }
          // k==1 先看显式 PATH(1)，缺失时用原字段（未展开 path）取裸路径/
          // 裸名后备；layout_exact_paths 含原字段 path，不能拿展开后的
          // elem 调 field_value，否则自身裸路径被误判为另一字段的精确路径
          // （review27/28）。
          let raw = match row.get(key) {
            Some(v) => Some(v)
            None =>
              if k == 1 {
                field_value(field, row, exact_paths)
              } else {
                None
              }
          }
          match raw {
            Some(v) => emit(key, elem, v)
            None => if odo_resolved { emit(key, elem, Null) }
          }
          k = k + 1
        }
        continue
      }
      // 取值口径与 encode_field / parse_jsonl_row / field_will_write 同一个
      // `field_value`（C4）：完整路径 → 裸路径 → 裸名，裸键只服务第一项。
      let v = match field_value(field, row, exact_paths) {
        Some(x) => x
        None => {
          // **不编造 null**（review15 O3）：ODO 重编译失败时 `actual_layout`
          // 是静态上界布局，它多出来的元素在这一行里根本不存在。写成 null
          // 会让「记录里没有的键」出现在导出结果里，并且把这一行喂回
          // `encode` 时直接报错（`OCCURS DEPENDING ON … missing from the row`）。
          // 只写这一行真有的键，其余跳过。
          if !odo_resolved {
            continue
          }
          Null
        }
      }
      emit(field.path, field, v)
    }
    // **ODO 富余元素键必须显式带出**（review16 D5）。
    //
    // `actual_layout` 只到运行期 count，于是「静态有、运行期没有」的键
    // （CNT=0 时的 `R.T.X(1)`）根本不进上面那个循环 —— 值被**静默丢掉**：
    //
    //     render_jsonl  → {"R.CNT":0,"R.TAIL":"T"}      ← Q 消失，无错误通道
    //     render_table  → 仍印 Q                        ← 两个渲染器相反
    //     encode_record → Err(… 'R.T.X(1)' lies outside the runtime OCCURS
    //                          DEPENDING ON count 0 … surplus ones are REFUSED)
    //
    // 仓库自己的判据（`check_odo_surplus_keys`，第十二轮 E4）是「静态有、
    // 运行期没有的键必须显式失败」。导出器把它删掉，等于把一条会被拒绝的行
    // 洗成一条能被接受的行 —— 数据静默改变且不带错。
    //
    // 所以这里做一次**同源的普通键对账**：只在静态布局里存在的键，按原值
    // 写进输出，把判决留给 encode 已有的报错。判据与 `check_odo_surplus_keys`
    // 同形（静态有 && 运行期没有 && 不是保留键），不在这里另立一套。
    if static_has_odo && odo_resolved {
      let actual_paths : Map[String, Bool] = Map([])
      for f in actual_layout.fields {
        actual_paths[f.path] = true
      }
      let static_pics : Map[String, PicClause] = Map([])
      for f in layout.fields {
        // 越界字段连旁路（ODO 富余键）也不产出，保持「越界字段跳过」一致。
        if render_field_in_bounds(f, layout.byte_length.to_int64()) {
          static_pics[f.path] = f.pic
        }
      }
      for k in row.keys() {
        // 保留键（`__tail_hex` 等）由空洞逻辑自己处理。
        if k.length() >= 2 && k[0] == '_' && k[1] == '_' {
          continue
        }
        if actual_paths.contains(k) {
          continue
        }
        match static_pics.get(k) {
          Some(pic) =>
            match row.get(k) {
              Some(v) =>
                obj[k] = match v {
                  Text(s) => numeric_text_json(pic, s)
                  _ => cell_to_json(v)
                }
              None => ()
            }
          // 模板布局没有物化达到声明上界的 ODO 键：按完整声明的路径/
          // 下标域判定，保留富余键让 encode 报 surplus（review21/22）。
          // 裸路径/裸名别名映射到声明里的第一个元素键。
          None => {
            let target_info = match declared_idx {
              Some(idx) => declared_index_target(idx, k)
              None => None
            }
            match target_info {
              Some(pair) => {
                let (target, pic) = pair
                if !obj.contains(target) {
                  match row_value_for_target(row, target, static_exact) {
                    Some(v) =>
                      obj[target] = match v {
                        Text(s) => numeric_text_json(pic, s)
                        _ => cell_to_json(v)
                      }
                    None => ()
                  }
                }
              }
              None => ()
            }
          }
        }
      }
    }
    // ODO 重编译失败时保留声明域内的非保留键：不能把行里已有的元素值
    // 静默从 JSONL 删除（review22 API §6.1）。
    if static_has_odo && !odo_resolved {
      for k in row.keys() {
        if k.length() >= 2 && k[0] == '_' && k[1] == '_' {
          continue
        }
        let target_info = match declared_idx {
          Some(idx) => declared_index_target(idx, k)
          None => None
        }
        match target_info {
          Some(pair) => {
            let (target, pic) = pair
            if !obj.contains(target) {
              match row_value_for_target(row, target, static_exact) {
                Some(v) =>
                  obj[target] = match v {
                    Text(s) => numeric_text_json(pic, s)
                    _ => cell_to_json(v)
                  }
                None => ()
              }
            }
          }
          None => ()
        }
      }
    }
    // **字节保真的旁路信息**：decoded 值里可能带着原始符号 / 填充半字节
    // （见 FIDELITY.md）。JSON 数字没有地方放这些位，若不单独带出来，
    // 「decode → JSONL → encode」这条路径就只能按默认写法重编码，
    // 结果是 `01 23 4F` 变成 `01 23 4C`、`F1 F2 C3` 变成 `F1 F2 F3`。
    //
    // 用 `__nibbles` 这个保留键承载：`{"字段路径": {"sign": 12, "pad": 15}}`。
    // 键名以双下划线开头，不会与 COBOL 字段名冲突（COBOL 标识符不允许
    // 下划线开头）。只有真的存在 nibble 信息时才写这个键，
    // 普通记录（无十进制字段）的 JSONL 输出保持不变。
    if nib.size() > 0 {
      obj["__nibbles"] = Json::object(nib)
    }
    // **超精度浮点旁路**（CB-21）：IBM HFP `COMP-2` 的尾数是 56 位，
    // `Double` 只有 53 位。低 3 位非零的值读进 `Double` 会被舍入，重新
    // 编码就写不回原字节（`41 80 00 00 00 00 00 01` → `...00`），
    // 「L1 字节级往返」在这类字段上不成立。
    //
    // 与 `__nibbles` 同一手法：`{"字段路径": "<hex 原始字节>"}`。
    // encode 前由 parse_jsonl_row 还原成 `FloatRaw`，encode 优先写回原字节。
    // 只有真的超出 `Double` 精度的字段才写这个键——绝大多数记录的 JSONL
    // 输出保持不变。
    if floats.size() > 0 {
      obj["__float_hex"] = Json::object(floats)
    }
    // **尾部字节旁路**（CB-9）：REDEFINES 视图可以比主视图长（布局层把记录
    // 延长到 max(主, 视图)），而宽容解码对解不出的重定义视图置 Null、encode
    // 又跳过 Null 视图——于是「只有重定义视图覆盖」的尾部字节没有任何载体。
    // 不管它的话，重编码要么把它们写成 Writer 初值 0x40（`12 3C FF EE` →
    // `12 3C 40 40`），要么在 CB-20-3 之后**直接拒绝**（缺载体的行不再被
    // 静默修补）；两条都不是保真。与 __nibbles 同一手法：用保留键
    // `__tail_hex` 把这段字节以十六进制带出，encode 前由 parse_jsonl_row 还原。
    // 全 0x40 的形态**也带出**（CB-27）：不带的话 decode 自己的输出会被
    // encode 当成「被人删了键」而拒收。
    let tail = if has_gaps {
      layout_tail_gap_bytes(actual_layout, row)
    } else {
      None
    }
    if tail is Some((hex, gaps)) {
      obj["__tail_hex"] = Json::string(hex)
      // **几何旁路**（B1，2026-11-12）：光有字节序列，encode 只能比长度，比
      // 不了位置——快照长度恰好等于超集长度时会被摊到错误偏移上（静默错位），
      // 落在两者之间时又直接报错。区间把「在哪里」一起带出去。
      obj["__tail_gap"] = gap_intervals_json(gaps)
    }
    // **中部空洞旁路**（P1-2）：FILLER 占字节但不进输出（布局层契约），
    // 这段字节在字段值里没有载体。不管它的话，重编码要么写成 Writer 初值
    // 0x40（C1 C2 C3 C4 C5 C6 → C1 C2 40 40 C5 C6，verify 自身 exit 1），
    // 要么在 CB-20-3 之后直接拒绝。与 __tail_hex 同一手法：`__filler_hex`
    // 按偏移序携带空洞字节，parse_jsonl_row / encode_record 回填。
    // 全 0x40 的形态**也带出**（CB-27），理由同上一条。
    let filler = if has_gaps {
      layout_filler_gap_bytes(actual_layout, row)
    } else {
      None
    }
    if filler is Some((hex, gaps)) {
      obj["__filler_hex"] = Json::string(hex)
      obj["__filler_gap"] = gap_intervals_json(gaps)
    }
    sb.write_string(Json::object(obj).stringify())
    sb.write_char('\n')
  }
  sb.to_string()
}

///|
/// 定宽文本表格：给人看的对齐输出。
///
/// 列宽按**所有行 + 表头**的最大显示宽度决定，最少 1。数值右对齐、
/// 文本左对齐 —— 这是数据表的通行约定，也让大数字容易读。
///
/// 表格结构：
/// ```
/// CUST-ID    CUST-NAME   BALANCE
/// ---------  ----------  ----------
///        42  ALICE       1234567.89
/// ```
///
/// 结尾不带多余空行（最后一行的 `\n` 保留）。
///
/// **render 无错误通道：越界字段被跳过；调用方应以 decode/encode 的
/// FieldOutOfBounds 为准**（review17 L3）。判据与 codec 入口同源
/// （`render_field_in_bounds`），越界字段不生成列。
///
/// 手建 `FieldLayout` 的 `occurs > 1` 按元素展开为一列一个元素
/// （review17 L4）：第 k 列取 `PATH(k)` 键、列头带下标、值用
/// `field_value(elem, row)`，与 `decode_record` 的键集一致。
fn append_table_columns(
  layout : RecordLayout,
  seen_opt : Map[String, Bool]?,
  col_fields : Array[FieldLayout],
  col_headers : Array[String],
) -> Unit {
  let record_length = layout.byte_length.to_int64()
  for field in layout.fields {
    if !render_field_in_bounds(field, record_length) {
      continue
    }
    if field.occurs > 1 {
      let mut k = 1
      while k <= field.occurs {
        let elem : FieldLayout = {
          ..field,
          path: "\{field.path}(\{k})",
          offset: field.offset + (k - 1) * field.byte_length,
          occurs: 1,
          total_length: field.byte_length,
        }
        let key = elem.path
        let allowed = match seen_opt {
          Some(seen) =>
            if seen.contains(key) {
              false
            } else {
              seen[key] = true
              true
            }
          None => true
        }
        if allowed {
          col_fields.push(elem)
          col_headers.push(key)
        }
        k = k + 1
      }
    } else {
      let key = field.path
      let allowed = match seen_opt {
        Some(seen) =>
          if seen.contains(key) {
            false
          } else {
            seen[key] = true
            true
          }
        None => true
      }
      if allowed {
        col_fields.push(field)
        col_headers.push(field.name)
      }
    }
  }
}

///|
/// 按 field_value 同一优先级（完整路径 → 裸路径 → 裸名）从行里取目标值。
fn row_value_for_target(
  row : Map[String, CellValue],
  target : String,
  exact_paths : Map[String, Bool],
) -> CellValue? {
  match row.get(target) {
    Some(v) => Some(v)
    None => {
      let (base, _) = split_index_suffix(target)
      if exact_paths.contains(base) {
        None
      } else {
        match row.get(base) {
          Some(v) => Some(v)
          None => {
            let name = last_name_segment(base)
            if exact_paths.contains(name) {
              None
            } else {
              row.get(name)
            }
          }
        }
      }
    }
  }
}

///|
fn split_dotted_path(path : String) -> Array[String] {
  let out : Array[String] = []
  let mut sb = StringBuilder()
  for ch in path.to_array() {
    if ch == '.' {
      out.push(sb.to_string())
      sb = StringBuilder()
    } else {
      sb.write_char(ch)
    }
  }
  out.push(sb.to_string())
  out
}

///|
/// 按声明树计算列的存储序键：进入每个兄弟列表时记兄弟序号，若该项带
/// OCCURS 维度（编译摊平会产生下标的维度）则紧随其后记该层的元素下标。
/// 这给出 occurrence-major 顺序：T.A(1),T.B(1),T.A(2),T.B(2)，而不是
/// 叶主序 T.A(1),T.A(2),T.B(1),T.B(2)（review31）。
fn table_order_key_find(
  specs : Array[FieldSpec],
  segs : Array[String],
  seg_i : Int32,
  indices : Array[Int32],
  idx_pos : Int32,
  out : Array[Int32],
) -> Bool {
  let want = segs[seg_i]
  let mut sib = 0
  for s in specs {
    if s.name == want {
      out.push(sib)
      let mut next_pos = idx_pos
      if s.occurs > 1 || s.occurs_depending_on is Some(_) {
        if next_pos >= indices.length() {
          return false
        }
        out.push(indices[next_pos])
        next_pos = next_pos + 1
      }
      if seg_i == segs.length() - 1 {
        return true
      }
      return table_order_key_find(
        s.children,
        segs,
        seg_i + 1,
        indices,
        next_pos,
        out,
      )
    }
    sib = sib + 1
  }
  false
}

///|
fn table_order_key(layout : RecordLayout, path : String) -> Array[Int32] {
  if layout.source_specs.length() == 0 {
    return []
  }
  let (base, suffix) = split_index_suffix(path)
  let indices = match parse_subscript_list(suffix) {
    Some(x) => x
    None => []
  }
  let segs = split_dotted_path(base)
  let out : Array[Int32] = []
  if segs.length() > 0 &&
    table_order_key_find(layout.source_specs, segs, 0, indices, 0, out) {
    out
  } else {
    []
  }
}

///|
fn compare_order_keys(a : Array[Int32], b : Array[Int32]) -> Int32 {
  let mut i = 0
  while i < a.length() && i < b.length() {
    if a[i] != b[i] {
      return a[i] - b[i]
    }
    i = i + 1
  }
  a.length() - b.length()
}

///|
pub fn render_table(
  layout : RecordLayout,
  rows : Array[Map[String, CellValue]],
) -> String {
  // 越界字段跳过；手建 occurs>1 按元素展开成列。ODO：按每行实际 count
  // 重编译布局，列取所有行实际元素路径的并集（review21；模板布局只含
  // min count 时尤其必要），缺失列渲染 <null>。
  let col_fields : Array[FieldLayout] = []
  let col_headers : Array[String] = []
  if layout_has_odo(layout) && rows.length() > 0 {
    let seen : Map[String, Bool] = Map([])
    let declared_idx = build_declared_index(layout)
    // 静态布局的列先保留（既有表格列序与富余列行为）；再补每行实际
    // recompile 出来、静态布局没有的列（模板布局）；最后补行里声明域内
    // 但未物化的富余键列。
    append_table_columns(layout, Some(seen), col_fields, col_headers)
    for row in rows {
      let actual = match layout_with_odo_counts_from_values(layout, row) {
        Ok(l) => l
        Err(_) => layout
      }
      append_table_columns(actual, Some(seen), col_fields, col_headers)
    }
    for row in rows {
      for k, _ in row {
        if k.length() >= 2 && k[0] == '_' && k[1] == '_' {
          continue
        }
        if seen.contains(k) {
          continue
        }
        match declared_index_target(declared_idx, k) {
          Some(pair) => {
            let (target, pic) = pair
            if !seen.contains(target) {
              seen[target] = true
              let (base, _) = split_index_suffix(target)
              col_fields.push(synthetic_field_layout(target, pic))
              col_headers.push(last_name_segment(base))
            }
          }
          None => ()
        }
      }
    }
  } else {
    append_table_columns(layout, None, col_fields, col_headers)
  }
  let ncol = col_fields.length()
  // ODO 表格列序：按声明树的 occurrence-major 存储序排序（兄弟项序号 +
  // 各层 OCCURS 下标），修复模板列序错乱，同时保证多叶 OCCURS 组是
  // A(1),B(1),A(2),B(2) 而不是叶主序（review30/31）。
  if layout_has_odo(layout) && layout.source_specs.length() > 0 && ncol > 1 {
    let entries : Array[(FieldLayout, String, Array[Int32])] = []
    for i = 0; i < ncol; i = i + 1 {
      entries.push(
        (
          col_fields[i],
          col_headers[i],
          table_order_key(layout, col_fields[i].path),
        ),
      )
    }
    entries.sort_by(fn(x, y) {
      let c = compare_order_keys(x.2, y.2)
      if c != 0 {
        c
      } else if x.0.path < y.0.path {
        -1
      } else if x.0.path > y.0.path {
        1
      } else {
        0
      }
    })
    for i = 0; i < ncol; i = i + 1 {
      col_fields[i] = entries[i].0
      col_headers[i] = entries[i].1
    }
  }
  if ncol == 0 {
    // **全 FILLER 布局要能辨识**（C12，2026-11-17 审计）：`01 R. 05 FILLER
    // PIC X(4).` 是合法布局（`byte_length = 4`、`fields` 为空），JSONL 路径由
    // `__filler_hex` 承载（`all_filler_test.mbt` 已锁）。表格是给人看的输出，
    // 返回空串会让 CLI 打印一个空行、exit 0 —— 与「没有记录 / 命令没生效」
    // 不可区分。给一行说明并保留 exit 0（布局合法、解码成功，不是错误）。
    return "(no value fields; \{layout.byte_length} byte(s) of FILLER)\n"
  }
  // 与 layout_exact_paths 同源（含手建 occurs>1 的原字段 PATH），再并入
  // 渲染列路径（模板 ODO 的实际/声明列）。只从列路径构造会漏原 PATH，
  // 使另一字段的裸名消费该键（review29）。
  let table_exact = layout_exact_paths(layout)
  for f in col_fields {
    table_exact[f.path] = true
  }
  // 手建 occurs>1 的第一列：显式 PATH(1) 优先，缺失时用原字段取裸路径/
  // 裸名后备（与 render_jsonl 的 k==1 分支同源）。
  let occurs_originals : Map[String, FieldLayout] = Map([])
  for f in layout.fields {
    if f.occurs > 1 {
      occurs_originals["\{f.path}(1)"] = f
    }
  }
  let sb = StringBuilder()
  // 列宽：表头 vs 所有单元格
  let widths : Array[Int32] = []
  for i = 0; i < ncol; i = i + 1 {
    widths.push(display_width(col_headers[i]))
  }
  // 先算每列内容最大宽度
  let cell_texts : Array[Array[String]] = []
  for row in rows {
    let texts : Array[String] = []
    for i = 0; i < ncol; i = i + 1 {
      let field = col_fields[i]
      // 取值口径与 encode_field / parse_jsonl_row / render_jsonl /
      // field_will_write 同一个 `field_value`（C4 + 2026-11-17-b 审计）：
      // 完整路径 → 裸路径 → 裸名，且裸键只服务第一项。
      //
      // 这里是 C4 的**第五份拷贝**：旧实现自己写了一段
      // `row.get(field.path)` → `row.get(field.name)`，于是同一行数据在
      // 表格与 JSONL 上给出互相矛盾的结论 —— `{"A":"5"}` 让 `A OCCURS 3`
      // 的三个元素全显示 5（JSONL 是 5/null/null），而 `{"R.A":"7"}`
      // （裸路径，同样是第一项的后备）在表格里完全不认、三列全空。
      // 手建 occurs>1 第一列：显式 PATH(1) 优先；缺失时用原字段取裸路径/
      // 裸名后备（与 render_jsonl k==1 完全同源）。不能先对拼出的 elem 调
      // field_value——PATH 自带 (1) 时 split_index_suffix 会再剥一层下标，
      // 让裸路径/裸名先于显式 PATH 命中（review29/30）。
      let v = match occurs_originals.get(field.path) {
        Some(orig) =>
          match row.get(field.path) {
            Some(x) => x
            None =>
              match field_value(orig, row, table_exact) {
                Some(x) => x
                None => Null
              }
          }
        None =>
          match field_value(field, row, table_exact) {
            Some(x) => x
            None => Null
          }
      }
      // **单元格必须净化控制字符**（2026-12-12 第十轮评审）。
      //
      // `PIC N` 的一个 `U+000A` 会把一行表格撕成两行（后续所有列错位），
      // 一个 `U+001B` 原样进终端（ANSI 序列注入）—— 同一份数据的 JSONL 侧
      // 输出的是 `\n` / `\u001b`。本仓为**错误消息**做过一整轮终端注入治理，
      // 唯独「给人看的表格正文」漏了。转义形态与错误消息同一约定（`\xHH`），
      // 宽度也按转义后的文本算，所以列对齐不会因为转义而错。
      // **表格必须区分 `Null` 与 `Text("")`**（review16 D4）。
      //
      // `to_display(Null) = ""`、`to_display(Text("")) = ""`，两格长得一模一样，
      // 而 encode 侧结论**相反**：`null` / 缺键写默认零（exit 0），数值字段上的
      // `""` 是「本行没有给值」→ 数据错误（exit 1）。表格是给人看的输出，人在
      // 表上看到两个相同的空格，却对应两种结局，无法判断这一行能不能编码。
      //
      // 记号只加在表格里：`to_display` 有别的消费者（`Show`、JSONL 的 `null`
      // 分支、`field_value` 的回退），它们要的是空串而不是 `<null>`。
      let t = match v {
        Null => "<null>"
        _ => escape_cell_controls(cell_text(field.pic, v))
      }
      texts.push(t)
      // **判据与赋值必须是同一把尺子**（2026-12-13 第十二轮评审，O1）。
      //
      // 第十一轮把表格排版改成按显示宽度（`pad_left` / `pad_right` /
      // 表头 / 分隔线全部走 `display_width`），只有这一行漏了：判据用
      // `display_width`、赋值用 `String::length()`（码点数）。`PIC N(3)` 解出
      // 来的 `中文中` 显示 6 列、码点 3 个，于是该列宽被写成 3 —— 比表头
      // `NAME1`(5) 还窄，表头/分隔线/数据行各按各的尺子补空格：
      //
      //     NAME1  C2      ← 宽 9
      //     ---  --        ← 宽 7（分隔线比表头短！）
      //     中文中  BB      ← 宽 10
      //     abc  DD        ← 宽 7
      //
      // 三行三种相位。宽 3 的列配上宽 6 的内容，`pad_right` 直接原样输出，
      // 所以错位是**逐行漂移**的，不是固定偏移。
      let w = display_width(t)
      if w > widths[i] {
        widths[i] = w
      }
    }
    cell_texts.push(texts)
  }
  // 表头
  for i = 0; i < ncol; i = i + 1 {
    if i > 0 {
      sb.write_string("  ")
    }
    sb.write_string(pad_right(col_headers[i], widths[i]))
  }
  sb.write_char('\n')
  // 分隔线
  for i = 0; i < ncol; i = i + 1 {
    if i > 0 {
      sb.write_string("  ")
    }
    for j = 0; j < widths[i]; j = j + 1 {
      sb.write_char('-')
    }
  }
  sb.write_char('\n')
  // 数据行：数值右对齐，文本左对齐
  for r = 0; r < cell_texts.length(); r = r + 1 {
    let texts = cell_texts[r]
    for i = 0; i < ncol; i = i + 1 {
      if i > 0 {
        sb.write_string("  ")
      }
      let field = col_fields[i]
      let numeric = match field.pic.category {
        Numeric => true
        _ => false
      }
      if numeric {
        sb.write_string(pad_left(texts[i], widths[i]))
      } else {
        sb.write_string(pad_right(texts[i], widths[i]))
      }
    }
    sb.write_char('\n')
  }
  sb.to_string()
}

///|
/// 把表格单元格里的控制字符转义成 `\xHH`（小写十六进制，与
/// `escape_control_for_message` 同一约定）。
///
/// 表格是**给人看的**，一条记录的字段值里出现 `U+000A` 就该显示成 `\x0a`
/// 而不是真的换行：否则一个坏字节就能把整张表撕成两半，而 `U+001B` 之类
/// 会直接变成终端控制序列。JSONL 侧本来就转义（`\n` / `\u001b`），两边
/// 对同一份数据给出不同的可见性是不可解释的。
///
/// 只动控制字符：可打印字符（含 CJK）原样保留，宽度按字符数算的口径不变。
fn escape_cell_controls(s : String) -> String {
  let mut has_control = false
  for ch in s {
    let code = ch.to_int()
    if code < 0x20 || (code >= 0x7F && code <= 0x9F) {
      has_control = true
      break
    }
  }
  if !has_control {
    return s
  }
  let digits = [
    "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f",
  ]
  let sb = StringBuilder()
  for ch in s {
    let code = ch.to_int()
    if code < 0x20 || (code >= 0x7F && code <= 0x9F) {
      sb.write_string("\\x")
      sb.write_string(digits[(code >> 4) & 0xF])
      sb.write_string(digits[code & 0xF])
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn pad_right(s : StringView, width : Int32) -> String {
  let n = display_width(s)
  if n >= width {
    return s.to_owned()
  }
  let sb = StringBuilder()
  sb.write_string(s.to_owned())
  for i = n; i < width; i = i + 1 {
    sb.write_char(' ')
  }
  sb.to_string()
}

///|
fn pad_left(s : StringView, width : Int32) -> String {
  let n = display_width(s)
  if n >= width {
    return s.to_owned()
  }
  let sb = StringBuilder()
  for i = n; i < width; i = i + 1 {
    sb.write_char(' ')
  }
  sb.write_string(s.to_owned())
  sb.to_string()
}

///|
/// 字符的**显示宽度**（终端列数）：East Asian Wide / Fullwidth = 2，
/// 组合符 / 零宽 = 0，其余 = 1。
///
/// 表格排版必须按显示宽度而不是码点数（2026-12-13 第十一轮评审）：
/// `PIC N(4)` 里的 `中文` 是两个码点、四个显示列，按码点补 2 个空格后
/// 整列右移两格，和表头、和下一行全都对不齐。`moonbitlang/x/unicode`
/// 只有大小写/UTF-16 转换，没有宽度表，所以这里自带一份 wcwidth 口径的
/// 区间表（Wide/Fullwidth 取 2、Mn/Me/Cf 与零宽取 0）。
///
/// 表只做「常用区间」，未命中即 1 —— 这与 wcwidth 的默认一致，宁可少判宽
/// 也不要误判：把一列 ASCII 判成 0 会让整张表反向错位。
///
/// **非 BMP 的宽字符必须在表里**（2026-12-13 第十四轮评审，L7）：emoji 与
/// 交通/补充符号（`1F300–1F5FF`、`1F680–1F6FF`、`1F900–1F9FF`、
/// `1FA70–1FAFF`）、区域指示符（`1F1E6–1F1FF`）以及 `1F004` / `1F0CF` 这类
/// 单点都是 East_Asian_Width = W。漏掉的后果不是「差一点」：`PIC N(2)` 里一个
/// 🚀 让数据行比表头多 1 列，整张表的第三列起全部右移。
///
/// 宽度按**码点**算，不按码元：MoonBit 的 `for ch in s` 迭代的是 `Char`
/// （Unicode 码点，`'\u{1F680}'.to_int() == 0x1F680`），所以代理对天然是一个
/// 码点、只乘一次 2。若将来有人把 `display_width` 改成逐 UTF-16 码元遍历，
/// `review14_table_width_wbtest.mbt` 会当场变红（`"🚀"` 的码元数是 2、显示
/// 宽度也必须是 2，逐码元会算成 4）。
fn char_display_width(c : Char) -> Int32 {
  let u = c.to_int()
  // —— 零宽 / 组合符 ——
  let zero = (u >= 0x0300 && u <= 0x036F) ||
    (u >= 0x0483 && u <= 0x0489) ||
    (u >= 0x0591 && u <= 0x05BD) ||
    (u >= 0x0610 && u <= 0x061A) ||
    (u >= 0x064B && u <= 0x065F) ||
    (u >= 0x0670 && u <= 0x0670) ||
    (u >= 0x06D6 && u <= 0x06DC) ||
    (u >= 0x0E31 && u <= 0x0E31) ||
    (u >= 0x0E34 && u <= 0x0E3A) ||
    (u >= 0x0EB1 && u <= 0x0EB1) ||
    (u >= 0x0EB4 && u <= 0x0EBC) ||
    (u >= 0x0F71 && u <= 0x0F84) ||
    (u >= 0x1160 && u <= 0x11FF) ||
    (u >= 0x1AB0 && u <= 0x1AFF) ||
    (u >= 0x1CD0 && u <= 0x1CFF) ||
    (u >= 0x1DC0 && u <= 0x1DFF) ||
    (u >= 0x3099 && u <= 0x309A) ||
    (u >= 0x200B && u <= 0x200F) ||
    (u >= 0x202A && u <= 0x202E) ||
    (u >= 0x2060 && u <= 0x206F) ||
    (u >= 0x20D0 && u <= 0x20FF) ||
    (u >= 0xFE00 && u <= 0xFE0F) ||
    (u >= 0xFE20 && u <= 0xFE2F) ||
    (u >= 0xFEFF && u <= 0xFEFF) ||
    (u >= 0xE0100 && u <= 0xE01EF)
  if zero {
    return 0
  }
  // —— 全宽 / 宽 ——
  let wide = (u >= 0x1100 && u <= 0x115F) ||
    (u >= 0x2E80 && u <= 0x303E) ||
    (u >= 0x3041 && u <= 0x33FF) ||
    (u >= 0x3400 && u <= 0x4DBF) ||
    (u >= 0x4E00 && u <= 0x9FFF) ||
    (u >= 0xA000 && u <= 0xA4CF) ||
    (u >= 0xA960 && u <= 0xA97F) ||
    (u >= 0xAC00 && u <= 0xD7A3) ||
    (u >= 0xF900 && u <= 0xFAFF) ||
    (u >= 0xFE10 && u <= 0xFE19) ||
    (u >= 0xFE30 && u <= 0xFE6F) ||
    (u >= 0xFF00 && u <= 0xFF60) ||
    (u >= 0xFFE0 && u <= 0xFFE6) ||
    (u >= 0x1B000 && u <= 0x1B2FF) ||
    // **非 BMP 的宽字符**（2026-12-13 第十四轮评审，L7）：此前只有
    // `1F300–1F64F` 与 `1F900–1F9FF`，于是 U+1F680（🚀）落在 1F64F–1F900
    // 的空档里被算成 1 列 —— `PIC N(2)` 的表格数据行比表头/分隔线多 1 列。
    (u >= 0x1F004 && u <= 0x1F004) || // 🀄 mahjong red dragon（单点）
    (u >= 0x1F0CF && u <= 0x1F0CF) || // 🃏 joker（单点）
    (u >= 0x1F1E6 && u <= 0x1F1FF) || // 🇦–🇿 regional indicator（"W"）
    (u >= 0x1F200 && u <= 0x1F2FF) || // 🈀 enclosed ideographic supplement
    (u >= 0x1F300 && u <= 0x1F5FF) || // 🌀–🗿 weather / map / office
    (u >= 0x1F600 && u <= 0x1F64F) || // 😀–🙏 emoticons
    (u >= 0x1F680 && u <= 0x1F6FF) || // 🚀–🛿 transport / map symbols
    (u >= 0x1F900 && u <= 0x1F9FF) || // 🤀–🧿 supplemental symbols
    (u >= 0x1FA70 && u <= 0x1FAFF) || // 🩰–🫿 symbols & pictographs extended-A
    (u >= 0x20000 && u <= 0x2FFFD) ||
    (u >= 0x30000 && u <= 0x3FFFD)
  if wide {
    return 2
  }
  1
}

///|
/// 字符串的显示宽度 = 各字符显示宽度之和。
fn display_width(s : StringView) -> Int32 {
  let mut w = 0
  for ch in s {
    w = w + char_display_width(ch)
  }
  w
}

///|

///|
/// 有 `count` 个字段声明了 `SYNC` / `SYNCHRONIZED` 时的**唯一**警告文案。
///
/// 这句话此前只长在 `render_layout` 里，于是**只有 `layout` 子命令会出声**
/// （CB-20-1，2026-11-28 审计）：`verify` / `decode` / `encode` 读到同一份
/// 带 SYNC 的布局时一个字都不提。2026-12-04 验收修复后，布局层已按 IBM
/// 规则补 slack；这条汇总仍然必要，因为 slack 是**没有字段覆盖的空洞**，
/// 离开 `__filler_hex` / `__record_bytes` 旁路就写不回去。
///
/// ## 这个入口只知道「有多少项受影响」（review15 O5）
///
/// 它拿不到「其中几项**真的**插了 slack」，因此按最坏情况（有插入）措辞 ——
/// 保留它是为了**不改变既有调用点的行为**（CLI 的 `warn_sync_layout` 传的
/// 就是 `sync.affected_leaves`）。要按真实情况分流用
/// `layout_sync_warning_for(summary)`：`render_layout` 已经改用它。
///
/// 返回**不带**结尾换行的单行文本；`count == 0` 时返回空串（调用方据此
/// 决定是否打印）。
pub fn layout_sync_warning(count : Int32) -> String {
  if count <= 0 {
    return ""
  }
  "NOTE: \{count} field(s) declare SYNC/SYNCHRONIZED. IBM half-word/full-word/double-word alignment is applied: slack bytes are inserted immediately before each such item and are included in the containing group length; a group with OCCURS that contains a SYNC item also carries trailing slack at the end of every occurrence. Record lengths and offsets therefore match a real z/OS compiler for these clauses. The slack bytes themselves are uncovered storage: they surface as hole segment(s) in the warning below, and their content on the host is undefined. Pin them with __filler_hex if you need to write records back."
}

///|
/// 按 `SyncSummary` 的真实计数分流的两支 NOTE（review15 O5）。
///
/// `SyncSummary.affected_leaves` 只说「这些基本项的偏移按 IBM 规则算」，
/// 其中可以**一项都没挪过**：
///
/// ```text
/// 01 R.
///    05 X PIC S9(4) COMP.          X@0..2
///    05 T OCCURS 3 TIMES.
///       10 Y PIC X(2).             Y@2..4 / 6..8 / 10..12
///       10 B PIC S9(4) COMP SYNC.   B@4..6 / 8..10 / 12..14
/// ```
///
/// 三个 `B` 本来就在半字边界上：逐行标注全是 `already aligned … no slack
/// bytes needed`，报告零个 HOLES。而旧 NOTE 是**每份报告都印**的固定句，
/// 对它照样宣称 `slack bytes are inserted …`、`they surface as hole
/// segment(s) in the warning below` 并让用户 `Pin them with __filler_hex` ——
/// 同一份报告的两半互相打脸。
///
/// 判据用 `SyncSummary.inserted_slack`（与逐行标注同一个
/// `sync_slack_precedes`）：大于 0 走插入措辞，等于 0 走「本来就在边界上」
/// 措辞。`affected_leaves == 0` 时返回空串，理由同旧入口。
pub fn layout_sync_warning_for(summary : SyncSummary) -> String {
  if summary.affected_leaves <= 0 {
    return ""
  }
  if summary.inserted_slack <= 0 {
    return "NOTE: \{summary.affected_leaves} field(s) declare SYNC/SYNCHRONIZED. Each of them was already on the boundary IBM alignment requires, so no slack bytes were inserted immediately before them (see each field's annotation above). Record lengths and offsets still match a real z/OS compiler for these clauses."
  }
  if summary.inserted_slack >= summary.affected_leaves {
    return layout_sync_warning(summary.affected_leaves)
  }
  // **中间态**：一部分项真的要插 slack、另一部分本来就落在 IBM 要求的边界上。
  // 走「each such item」那支会让同一份报告的逐行标注当众反驳它
  // （`R.B … slack bytes precede` / `R.C … already aligned`，而 NOTE 说
  // 「每个这样的项前面都插了 slack」；第十五轮复核 F4 / fuzz2-f2）。
  let aligned = summary.affected_leaves - summary.inserted_slack
  "NOTE: \{summary.affected_leaves} field(s) declare SYNC/SYNCHRONIZED. IBM half-word/full-word/double-word alignment is applied: \{summary.inserted_slack} of them needed slack bytes inserted immediately before the item (included in the containing group length; see the per-field annotations above), while the remaining \{aligned} item(s) were already on the boundary IBM requires and were not moved. The inserted slack bytes are uncovered storage: they surface as hole segment(s) in the warning below, and their content on the host is undefined. Pin them with __filler_hex if you need to write records back."
}

///|
/// 组上声明了 `SYNC` / `SYNCHRONIZED`、但组内一个基本项都没被点亮的警告
/// （CB-21-2，2026-11-29）。
///
/// 与 `layout_sync_warning` 分开是有意的：那条说的是「N 个字段受影响，偏移
/// 与 IBM 不同，别拿去读主机数据」；这条说的是「你写了 SYNC，但它什么也没
/// 影响」。合成一句会让 `affected_leaves == 0` 的情形报出「0 field(s)
/// declare ...」，比不说更糟。文案只有一个实现：CLI 的 stderr 与

///|
/// 「布局里有空洞」的**汇总告警文案** —— 只有一个实现（CB-21-3，2026-11-29）。
///
/// 空洞指记录里没有任何字段承载、只能靠旁路键保真的字节（FILLER 中部区，
/// 或只有重定义视图覆盖、而该视图解不出的尾部区）。本工具内部可以逐字节往返
/// （`verify` 的 `__record_bytes` 会回填），但**离开 `decode → JSONL → encode`
/// 这条侧道**（手写 JSONL、外部工具过滤 `__` 键、把值喂给下游系统），这几个
/// 字节就没有来源、会落回 `0x40`。四个子命令此前没有一处提过这件事。
///

///|
/// 布局**静态**空洞：无论行值如何、都不会被任何字段写到的字节区间
/// （CB-21-3，2026-11-29）。
///
/// 两种来源：
///   · **FILLER 区 / 叶子之间的裂缝**（`filler_gaps(layout, None)`）；
///   · **主视图末端之外的区间**（`primary_tail_gaps(layout, None)`）。
///
/// 与 `gap_carrier_report` 的关系：那个函数按**具体行值**算「某个视图这次
/// 有没有写」，本函数拿不到行值，所以问的是「全视图都不写时的洞」= 上界。
/// 两者共用同一对底层函数（`filler_gaps` / `primary_tail_gaps`），不重复实现
/// 区间逻辑；区别只在 `values` 传 `None` 还是 `Some(row)`。
pub fn layout_static_gaps(layout : RecordLayout) -> Array[(Int32, Int32)] {
  let out : Array[(Int32, Int32)] = []
  for iv in primary_tail_gaps(layout, None) {
    out.push(iv)
  }
  for iv in filler_gaps(layout, None) {
    out.push(iv)
  }
  out.sort_by(fn(x, y) { x.0 - y.0 })
  out
}

///|
/// `gaps` 为空时返回空串（调用方据此决定是否打印）。
pub fn layout_hole_warning(gaps : Array[(Int32, Int32)]) -> String {
  if gaps.length() == 0 {
    return ""
  }
  let mut total = 0
  let sb = StringBuilder()
  sb.write_string("warning: this layout has \{gaps.length()} hole segment(s), ")
  let mut first = true
  for (s, e) in gaps {
    total = total + (e - s)
    if first {
      sb.write_string("\{e - s} byte(s) at ")
      first = false
    } else {
      sb.write_string(", \{e - s} byte(s) at ")
    }
    sb.write_string("[\{s},\{e})")
  }
  ignore(total)
  // **文案必须描述现在真实发生的事（CB-30，2026-11-29）**：旧句子写的是
  // 「those bytes silently become 0x40 … so the damaged record still looks
  // valid」—— 那是 CB-20-3 之前的行为（当时的 encoder 会静默补空格）。
  // 现在「缺载体」是**硬拒绝**：`encode` 报 InvalidBypass、exit 1、**不产出
  // 文件**。方向正好相反，用户按旧文案会去下游找「哪几个字节变空格了」，
  // 而真正的事实是「根本没生成文件」。警告负责预测，就不许预测一个已经
  // 不存在的行为。
  sb.write_string(
    ": no field in the copybook covers these bytes. They survive only through the bypass keys (__tail_hex / __filler_hex / __record_bytes) carrying them out of decode, so keep those keys. If they are gone (hand-written JSONL, a tool that strips __ keys, values fed to another system), `encode` REFUSES that row (InvalidBypass, exit 1, no output file is written) instead of patching the bytes with 0x40 — 0x40 is a valid EBCDIC space, so a patched record would look correct downstream.",
  )
  sb.to_string()
}

///|
/// 组上声明了 `SYNC` / `SYNCHRONIZED`、但**组内没有任何基本项受它影响**的警告。
///
/// 文案订正（2026-12-13 第十二轮评审，O3）：旧句子写的是
/// `declare SYNC/SYNCHRONIZED but contain no basic item: …` —— 断言「组里没有
/// 基本项」。可这不成立：`05 G SYNC. / 10 TX PIC X(2).` 里 `R.G.TX` 就是一个
/// 基本项（有 PIC、占 2 字节、就在本报告字段表的上一行），只是 DISPLAY 不参与
/// 对齐。真正的事实是「组内没有任何基本项**受这条 SYNC 影响**」。
///
/// 判据与计数（`sync_summary.inert_groups`）不变，只有措辞改对，并把两种成因
/// 写进括号：DISPLAY / COMP-3 不对齐；REDEFINES 视图的起点由源程序保证。
pub fn layout_sync_inert_warning(paths : Array[String]) -> String {
  // **0 项时返回空串**（第四轮评审 DF-6）：与同源的
  // `layout_sync_warning_for` / `layout_sync_warning(0)` 同一口径 —— 旧实现
  // 对空数组也拼出一句「WARNING: 0 group item(s) … : .」的警告（CLI 因为
  // 只在 inert_groups 非空时调用才没露出来，但它是个 pub fn）。
  if paths.is_empty() {
    return ""
  }
  let joined = paths.join(", ")
  "WARNING: \{paths.length()} group item(s) declare SYNC/SYNCHRONIZED but no basic item inside them is affected by it (DISPLAY / COMP-3 take no alignment; a REDEFINES view is aligned by the source): \{joined}. No offset changes; the declaration has no effect on this layout."
}

///|
/// 某个 SYNC 基本项之前**真的**插了 slack 字节吗？
///
/// `render_layout` 的逐行标注按这个判据分支（2026-12-13 第十二轮评审，O2）：
/// 布局层只在 `cursor % m != 0` 时补 slack，本来就落在边界上的项一个字节都
/// 没挪过，而旧文案对它们一律说 `(slack bytes precede this item)` ——
/// `05 A PIC X(2). / 05 B PIC S9(4) COMP SYNC.` 的 B 自然落在 offset 2，
/// 报告里零个 HOLES，括号里却说「slack 在本项之前」。
///
/// ## 判据（2026-12-13 第十四轮评审，L1/L2 修正）
///
/// **本项起点前一字节是否被「非视图」的字段覆盖**：
///
///   · `start == 0` ⇒ `false`（没有前一字节，不可能插过 slack）；
///   · 否则在 `fields`（**摊平后**的叶子，组级 OCCURS 的每次出现都在里面）
///     与 `all_fields` 里的 FILLER（FILLER 不进 `fields` 是布局层契约）里找
///     `offset <= start-1 < offset + total_length` 的条目；**组项不参与** ——
///     组只是子项的容器，根组 `R` 的跨度覆盖整条记录，算进来就等于「永远
///     已对齐」；
///   · 命中且该条目**不是视图**（`!declares_redefines && !is_redefining`）
///     ⇒ `false`（前一字节是真存储，本项紧贴着它落在边界上）；
///   · 否则 ⇒ `true`。
///
/// 视图排除是必需的：视图**不分配存储**（与 `layout_static_gaps` 里
/// `primary_tail_gaps` / `filler_gaps` 的算法同源）。旧判据只扫 `all_fields`
/// 且把「恰好结束于本项起点的视图」当成已占用字节，于是
///
///     05 A PIC X(3). 05 V REDEFINES A PIC X(4). 05 C PIC S9(4) COMP SYNC.
///
/// 的 C@4 被说成「already aligned」，而同一份报告的 `HOLES: 1 segment(s),
/// 1 byte(s)` 指出 [3,4) 正是 SYNC 插的那 1 字节 slack —— 报告自己打自己。
///
/// 扫 `fields` 也必需：组级 `OCCURS` 的展开只重写 `fields`，`all_fields` 里
/// 第二条起的元素根本不存在，旧判据对第 2 个元素说「slack bytes precede」，
/// 对第 1 个说「already aligned」，而报告零个 HOLES。
///
/// 为什么不能只看 `offset % m == 0`：插过 slack 的项**同样**落在 m 的倍数上
/// （`A X(1)` + `B S9(4) COMP SYNC` 的 B@2 就带着 1 字节 slack），那样会把最
/// 常见的真 slack 情形误判成「本来就在边界上」。
fn sync_slack_precedes(layout : RecordLayout, field : FieldLayout) -> Bool {
  let start = field.offset.to_int64()
  if start == 0L {
    return false
  }
  let probe = start - 1L
  // 覆盖判定与 HOLES 同源：视图不分配存储，不能算「已占用」；**组项不算**——
  // 组只是子项的容器（根组 `R` 的跨度覆盖整条记录，算进来就等于「永远已对齐」，
  // 那正是旧判据之外的另一条错路）。
  let occupies_prev = fn(f : FieldLayout) -> Bool {
    if f.is_group || f.declares_redefines || f.is_redefining {
      return false
    }
    let s = f.offset.to_int64()
    s <= probe && probe < s + f.total_length.to_int64()
  }
  for f in layout.fields {
    if occupies_prev(f) {
      return false
    }
  }
  // `fields` 不含 FILLER（布局层契约）：FILLER 占字节，也算「真存储」，
  // 从 `all_fields` 补。
  for f in layout.all_fields {
    if f.name == "FILLER" && occupies_prev(f) {
      return false
    }
  }
  true
}

///|
/// 布局报告：字段名 / 偏移 / 长度 / 类型。
///
/// 输出格式**必须与 API.md 逐字符一致**，包括列宽。实测 API.md 的样例：
///
/// ```
/// RECORD: CUSTOMER-RECORD                          LENGTH: 54 bytes
///
/// OFFSET  LENGTH  OCCURS  TYPE              NAME
///      0       8       1  9(8) DISPLAY      CUSTOMER-RECORD.CUST-ID
///      8      30       1  X(30) DISPLAY     CUSTOMER-RECORD.CUST-NAME
///     38       5       1  S9(7)V99 COMP-3   CUSTOMER-RECORD.BALANCE
/// ```
///
/// 从样例反推出的列布局（0-based 字符位置）：
///   OFFSET  右对齐宽度  6  （"OFFSET" 本身 6 字符）
///   2 空格
///   LENGTH  右对齐宽度  6
///   2 空格
///   OCCURS  右对齐宽度  6
///   2 空格
///   TYPE    左对齐宽度  `max(16, 所有行的 type 显示宽度)`
///           （"S9(7)V99 COMP-3" 长 15，右补 1 空格到 16）
///   2 空格 → NAME 从第 42 位开始（24 + 16 + 2）
///   NAME    左对齐，无宽度上限
///
/// **TYPE 列宽下限 16，上限由数据决定**（2026-12-13 第十四轮评审，L6）。
/// 固定 16 时 `PIC S9(10)V9(21) COMP-3` 的 type 串（逐位展开后 35 字符）会把
/// 那一行的 NAME 推到第 61 列，同一张表两套相位。取长的做法让表头/分隔/每行
/// 都落在同一列，代价是这份报告整体右移 —— 比一行对不齐好。
/// 短 type 的布局（全部 ≤ 16 字符）列位置**逐字符不变**，API.md 的样例即属此类。
///
/// 标题行：`RECORD: ` + 记录名 + 右填充到第 49 位 + `LENGTH: ` + N + ` bytes`
///
/// 组项（中间层）**不出现**在报告里 —— 报告面向"能解码的字段"，
/// 组的字节已经由子项覆盖，列出来只会让偏移表变乱。这与 `layout.fields`
/// （仅叶子）一致。
pub fn render_layout(layout : RecordLayout) -> String {
  let sb = StringBuilder()
  // 标题行：记录名左对齐到第 49 列，然后 LENGTH
  sb.write_string("RECORD: ")
  sb.write_string(layout.name)
  let name_end = 8 + layout.name.length()
  // LENGTH 从第 49 列开始。**记录名到第 49 列时仍要留一个空格**
  // （2026-12-12 第九轮评审）：`for i = name_end; i < 49` 在 name_end ≥ 49
  // 时一次都不执行，于是长记录名的报告头粘成
  //   RECORD: A-VERY-LONG-…-COLUMNSLENGTH: 4 bytes
  // —— 输出既不可读，也不再是「`RECORD:` 与 `LENGTH:` 两个字段」的形状。
  // 目标列取 `max(49, name_end + 1)`：短名的一行逐字符不变（API.md 样例不受影响）。
  let length_col = if name_end + 1 > 49 { name_end + 1 } else { 49 }
  for i = name_end; i < length_col; i = i + 1 {
    sb.write_char(' ')
  }
  sb.write_string("LENGTH: ")
  sb.write_string(layout.byte_length.to_string())
  sb.write_string(" bytes")
  sb.write_char('\n')
  sb.write_char('\n')
  // TYPE 列：先把每行的 type 串算好（`pic_type_name` 会逐位展开 scale，长 PIC
  // 的串可以到 35 字符），列宽取 `max(16, 最长)`。计算结果复用给下面每一行，
  // 表头与数据行必然同一把尺子。
  let type_texts : Array[String] = []
  let mut type_width : Int32 = 16
  for field in layout.fields {
    let t = pic_type_name(field.pic)
    let w = display_width(t)
    if w > type_width {
      type_width = w
    }
    type_texts.push(t)
  }
  // 表头
  //
  // **TYPE 列宽取 `max(16, 所有行的 type 显示宽度)`**（2026-12-13 第十四轮
  // 评审，L6）：固定 16 列时，`PIC S9(10)V9(21) COMP-3` 的 TYPE 串被逐位
  // 展开成 35 字符（`S9(10)V999999999999999999999 COMP-3`），`pad_right` 原样
  // 输出、不截断，于是**那一行的 NAME 从第 61 列开始，其它行从第 42 列开始**——
  // 同一张表两套相位。列宽下限 16 与其余列（offset 6 / length 6 / occurs 6 /
  // 两空格）一个字都不动，所以 API.md 的短类型样例逐字符不变。
  sb.write_string(pad_left("OFFSET", 6))
  sb.write_string("  ")
  sb.write_string(pad_left("LENGTH", 6))
  sb.write_string("  ")
  sb.write_string(pad_left("OCCURS", 6))
  sb.write_string("  ")
  sb.write_string(pad_right("TYPE", type_width))
  sb.write_string("  ")
  sb.write_string("NAME")
  sb.write_char('\n')
  // 数据行
  //
  // **SYNC 计数读布局层的唯一权威**（CB-21-2，2026-11-29）：此前这里自己
  // `let mut synced_count = 0` 数叶子，而 CLI 的 stderr 警告另扫源文本 ——
  // 两个数字在组级 SYNC、多处 SYNC、空组 SYNC 上都对不上。现在两边都读
  // `layout.sync_summary()`，逐行标注也用它的 `affected_leaves` 校验。
  let sync = layout.sync_summary()
  let mut unreportable_count = 0
  for i, field in layout.fields {
    sb.write_string(pad_left(field.offset.to_string(), 6))
    sb.write_string("  ")
    sb.write_string(pad_left(field.byte_length.to_string(), 6))
    sb.write_string("  ")
    sb.write_string(pad_left(field.occurs.to_string(), 6))
    sb.write_string("  ")
    sb.write_string(pad_right(type_texts[i], type_width))
    sb.write_string("  ")
    sb.write_string(field.path)
    // **PIC 数值域警告**（2026-11-21 审计）：手建 PicClause 的 scale 越出
    // 数据面同源的域（`pic_is_reportable`：Numeric 18 位、COMP-3 31 位、
    // 非 Numeric 不展开 scale）或位数为负时，`pic_type_name` 不再逐位展开
    // （否则是挂死/溢出崩溃，或把尾随 P 静默吞掉），而是回一行 `<PIC out of range>`。
    // 这里逐行标注 + 末尾汇总，让"这份布局本工具其实不接受"当场可见：
    // decode/encode 对同一份布局会报 InvalidNumeric。
    if !pic_is_reportable(field.pic) {
      unreportable_count = unreportable_count + 1
      sb.write_string("   [PIC: out of supported decimal domain]")
    }
    // **SYNC 标注**（2026-12-04 验收修复：对齐已实现）。
    //
    // 历史：NEW-4（2026-11-04）只把 SYNC 记录成 `is_synced` 并打印
    // 「alignment not implemented, offsets differ from IBM」，把「实现
    // IBM 对齐」列为**已声明的简化**。那条声明本身没错，但它让后续每一轮
    // 审计都以「代码与自身文档一致」为判据 —— 于是四轮都答 YES，直到验收
    // 用一个真实记录长度否掉它。教训写在 `INVARIANTS.md` C-5。
    //
    // 现在逐行标注**实际生效的边界**：m>0 才有 slack；DISPLAY / COMP-3 上
    // 的 SYNC 是空声明（IBM 把这种情况的 SYNC 当注释）。
    if field.is_synced {
      let m = sync_alignment_boundary(field.pic)
      if m == 0 {
        // DISPLAY / COMP-3 上的 SYNC 不产生 slack（IBM 视为注释）——
        // 这比「是不是视图」更先决，先说这个。
        sb.write_string("   [SYNC: no effect for this USAGE]")
      } else if field.declares_redefines {
        // **视图自身不产生 slack**：起点由被重定义项决定（IBM SYNCHRONIZED
        // Table 1：the redefined item must have the proper boundary alignment
        // for the item that redefines it —— 由源程序保证）。
        //
        // 判据必须是 `declares_redefines`（本项自身是否写了 REDEFINES），
        // **不是** `is_redefining`（会向下继承，视图的下属基本项也是 true）。
        // 用后者会把 `REDEFINES 组里的普通 SYNC 基本项` 印成「未插 slack」，
        // 而布局层对它们照常对齐 —— 报告与同一行的 OFFSET 列自相矛盾
        // （2026-12-13 第十一轮评审，见 REVIEW §2.7/§2.1）。
        sb.write_string(
          "   [SYNC: REDEFINES view, no slack inserted (source must align it)]",
        )
      } else if sync_slack_precedes(layout, field) {
        sb.write_string(
          "   [SYNC: aligned to \{m}-byte boundary (slack bytes precede this item)]",
        )
      } else {
        // **本来就落在 m 的倍数上**（2026-12-13 第十二轮评审，O2）：布局层只在
        // `cursor % m != 0` 时补 slack，这一项一个字节都没挪（报告里也没有
        // HOLES）。旧文案对它也说「slack 在本项之前」，是假话。
        sb.write_string(
          "   [SYNC: aligned to \{m}-byte boundary (already aligned at offset \{field.offset}: no slack bytes needed)]",
        )
      }
    }
    sb.write_char('\n')
  }
  if sync.affected_leaves > 0 || sync.inert_groups.length() > 0 {
    sb.write_char('\n')
    if sync.affected_leaves > 0 {
      // review15 O5：按「真的插了 slack 的项数」分流措辞 —— 逐行标注说
      // `already aligned`、报告零 HOLES 时，NOTE 不许再说 slack 被插入。
      sb.write_string(layout_sync_warning_for(sync))
      sb.write_char('\n')
    }
    // 组级 SYNC 没有作用对象（CB-21-2）：源文件里写了，但一个基本项都没被
    // 点亮 —— 不能报「N field(s)」却一行都不标，也不能沉默。
    if sync.inert_groups.length() > 0 {
      sb.write_string(layout_sync_inert_warning(sync.inert_groups))
      sb.write_char('\n')
    }
  }
  if unreportable_count > 0 {
    sb.write_char('\n')
    sb.write_string(
      "WARNING: \{unreportable_count} field(s) carry a PIC outside the supported decimal domain (Numeric scale beyond [-18, 18], or [-31, 31] for DISPLAY / COMP-3 under ARITH(EXTEND), or negative digit counts). decode/encode reject such a layout with InvalidNumeric; their TYPE column above shows the raw triple instead of a PIC type.\n",
    )
  }
  // **standalone level-77 的说明行**（2026-12-10 评审）：有 01 时 77 不属于
  // 这条记录（IBM：77 分配在 WORKING-STORAGE），因此不进数据面、也不出现
  // 在上面的字段表里；但它是用户写在 copybook 里的声明，不能连提都不提。
  let standalone : Array[String] = []
  for f in layout.all_fields {
    if f.level == 77 {
      let mut decodable = false
      for g in layout.fields {
        if g.path == f.path {
          decodable = true
        }
      }
      if !decodable {
        standalone.push(f.path)
      }
    }
  }
  if standalone.length() > 0 {
    let names = StringBuilder::new()
    for i = 0; i < standalone.length(); i = i + 1 {
      if i > 0 {
        names.write_string(", ")
      }
      names.write_string(standalone[i])
    }
    sb.write_char('\n')
    sb.write_string(
      "NOTE: \{standalone.length()} level-77 item(s) are stand-alone and NOT part of this record: \{names.to_string()}. Record length is decided by the level-01 items; decode / encode neither read nor write these bytes (they stay queryable through RecordLayout::find).\n",
    )
  }
  // **ODO 的静态报告口径**（2026-12-04 验收修复）：`layout` 没有数据，只能按
  // 声明上界给出**最大**布局；实际元素数与后续字段偏移由运行时对象值决定。
  // 不说清楚的话，用户会拿这份上界布局去读实际 6 字节的记录（IBM 的
  // `CNT=2 + TAIL X(2)` 是 6 字节，不是 5 元素上界的 9 字节）。
  let odo_pairs : Array[(String, String)] = []
  collect_odo_pairs(layout.source_specs, "", odo_pairs)
  if odo_pairs.length() > 0 {
    sb.write_char('\n')
    sb.write_string(
      "NOTE: \{odo_pairs.length()} OCCURS DEPENDING ON item(s) are shown at their declared upper bound: this static report is the maximum-size layout. decode / encode / render_jsonl re-derive the actual element count and following offsets from the runtime object value in each record.\n",
    )
  }
  // 去掉末尾多余的换行：报告的行数应当恰好等于 2 + 1 + fields.length()

  // **空洞的机读汇总**（CB-21-3，2026-11-29）：FILLER 区与主视图之外的区间
  // 在报告里**不出现**（它们不是字段），但它们的字节只靠旁路键保真。脚本要
  // 能判断「这份布局有没有洞」，所以给一行固定格式；无洞时不追加。
  // 这是**静态**洞（与行值无关），JSONL 侧的动态洞另由 decode 的旁路键体现。
  let static_gaps = layout_static_gaps(layout)
  if static_gaps.length() > 0 {
    let mut hole_bytes = 0
    for (hs, he) in static_gaps {
      hole_bytes = hole_bytes + (he - hs)
    }
    sb.write_char('\n')
    sb.write_string(
      "HOLES: \{static_gaps.length()} segment(s), \{hole_bytes} byte(s)",
    )
    sb.write_char('\n')
  }
  // （标题、空行、表头、每个字段一行），最后一个字段行以 \n 结束即可。
  let s = sb.to_string()
  let n = s.length()
  if n > 0 && s[n - 1] == '\n' {
    s[:n - 1].to_owned()
  } else {
    s
  }
}
