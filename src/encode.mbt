// 记录编码 —— 类型化值 → EBCDIC 字节
//
// ## 目标：decode 的严格逆运算
//
// 验收标准是 `decode → encode` **逐字节还原**。这意味着编码不能"按最自然的
// 方式写"，而必须精确复现解码所接受的每一种字节形态。下面几处是必须刻意对齐的：
//
// 1. **zoned 数字的区号**：仅符号位置接受 0xF（正）、0xC（正）、0xD（负）。
//    其余数字字节必须是 0xF。编码保留解码得到的 sign_nibble，
//    所以 0xC 与 0xF 的正号也能逐字节往返。
//
// 2. **packed 的填位**：total_digits 为偶数时最左半字节填充 0。
//    解码拒绝非零填充，编码固定写 0。
//
// 3. **文本的尾部填充**：编码到固定宽度，不足补 0x40（EBCDIC 空格）。
//    解码时 trim 掉的就是这些 0x40，所以往返成立。
//
// 4. **负数零**：`Decimal{coefficient: 0, negative: true}` 编码成 `-0`，
//    解码回 `negative: true` —— 符号位必须保留，否则往返不一致。

///|
/// 一条记录的可写字节缓冲。
///
/// 用 `Array[Byte]` 而不是在 `Bytes` 上原地写：MoonBit 的 `Bytes` 不可变，
/// 且这里需要按偏移随机写（REDEFINES 会让不同字段写同一区间）。
priv struct Writer {
  buf : Array[Byte]
}

///|
fn Writer::new(size : Int32) -> Writer {
  // 初始填充 EBCDIC 空格 0x40：FILLER 等不参与编解码的字节区域
  // 按 COBOL「未赋值工作存储区 = 空格」的惯例落盘，而不是 0x00。
  //
  // **一次分配、一次填充**（2026-12-03 性能轮）：旧实现逐个 push 填充，
  // 每条记录都触发数组扩容链并逐字节做边界检查。一条 30 KB 的记录因此
  // 每条记录多出三万次 push —— 在「大 FILLER 区」的布局上是 encode 里
  // 排前三的开销，而它只是把一片常量填进去。
  let buf : Array[Byte] = Array::make(size, b'\x40')
  { buf, }
}

///|
fn Writer::set(self : Writer, offset : Int32, value : Int32) -> Unit {
  self.buf[offset] = value.to_byte()
}

///|
fn Writer::to_bytes(self : Writer) -> Bytes {
  Bytes::from_array(self.buf)
}

///|
/// 缓冲区的记录长度（字节数）。空洞回填的区间守卫用。
fn Writer::length(self : Writer) -> Int32 {
  self.buf.length()
}

///|
/// 把 `Decimal` 拆成"数字串 + 符号"。
///
/// 数字串是系数**绝对值**的十进制表示（不含符号），长度可能**短于**
/// 字段需要的位数（此时左侧补 0），也可能**长于**（溢出，报错）。
///
/// 串的来源由 `Decimal::magnitude_digits` 决定：窄系数走 `Int64`
/// （`Int64::MIN` 的先除后余方案在 decode 侧 `int64_abs_string`，两函数在
/// 同一契约上），宽系数直接是 20..38 位数字串。编码路径不再假设系数装得进
/// `Int64` —— 旧实现在这里也只处理窄系数，20 位以上根本到不了。
fn decimal_digits(d : Decimal) -> String {
  d.magnitude_digits()
}

///|
/// 计算编码实际写入的**存储位数**。
///
/// 必须用 `storage_digits`，不能用 `digits + scale`：P 缩放位不占存储
/// （`PIC PP9(3)` 存储是 3 字节 zoned，不是 5 字节；`PIC 9(3)PP` 是 3 字节，
/// 不是 1 字节）。布局层 `pic_byte_length` 的宽度同源于此，编码宽度一旦
/// 与布局宽度不一致，pad 之后就会越界写 `Writer::set` panic。
/// P 的数值语义（×10^±k）由 `as_decimal` → `align_scale` 在编码前折算，
/// 不通过拉宽存储表达。
fn field_storage_digits(pic : PicClause) -> Int32 {
  pic.storage_digits
}

///|
/// 把数字串左补 0 到恰好 `width` 位。超长返回 `None`（调用方报溢出）。
///
/// 绝不截断：静默截断会把 1234567 写成 12345，是灾难性的静默数据损坏。
fn pad_digits(digits : String, width : Int32) -> String? {
  let n = digits.length()
  if n > width {
    return None
  }
  let sb = StringBuilder()
  for i = 0; i < width - n; i = i + 1 {
    sb.write_char('0')
  }
  sb.write_string(digits)
  Some(sb.to_string())
}

///|
/// 编码 zoned decimal（DISPLAY 数值）。
///
/// 布局：每位一个字节，`0xF0 | digit`；末字节高半字节换成正/负号。
///   123  → `F1 F2 F3`
///   -123 → `F1 F2 D3`
///
/// **SIGN SEPARATE** 时另有一个独立符号字节（EBCDIC '+' = 0x4E，'-' = 0x60），
/// TRAILING（默认）在数字之后，LEADING 在数字之前。
fn encode_zoned(
  w : Writer,
  offset : Int32,
  pic : PicClause,
  d : Decimal,
) -> Result[Unit, DecodeError] {
  let width = field_storage_digits(pic)
  // 与 decode_zoned 同一条表示上限：字段声明超过 38 位数字时，编码会写出
  // 一个 decode 自己拒收的记录 —— encode 的输出必须落在 decode 的可接受集合里。
  if width > max_decimal_coefficient_digits {
    return Err(
      InvalidNumeric(
        offset,
        "zoned decimal field declares \{width} digits, at most \{max_decimal_coefficient_digits} are supported",
      ),
    )
  }
  // BLANK WHEN ZERO（CB-B7，2026-11-10 审计）：该字段取值为 0 时主机写的是
  // **全空格**（0x40），不是 `F0 F0 F0`。这一半必须与 decode 侧对称，否则
  // `decode(40 40 40) → 0 → encode` 会写出 `F0 F0 F0`，字节不再一致 ——
  // 只修 decode 等于把「合法记录被拒」换成「往返静默改字节」，是更差的形态。
  //
  // **只对「没有原始符号半字节」的零写成空格**（2026-11-11 审计）：
  // decode 接受非空格写法的零（`F0 F0 F0` / `F0 F0 C0` / `F0 F0 F0 4E`），
  // 这些记录带 `sign_nibble`（全空格零不带）。若只看系数为 0 就写空格，
  // `decode → encode` 会把它们静默改写成 `40 40 40` —— 与 CB-2 负零、
  // RJ-1 非规范 HFP 零同族的 L1 违约。新建的零（`Decimal::from_parts`，
  // sign_nibble=None）仍按 BWZ 默认写全空格。
  let has_original_zero_form = match d.sign_nibble {
    None => false
    Some(_) => true
  }
  if pic.blank_when_zero && d.is_zero() && !has_original_zero_form {
    for i = 0; i < width; i = i + 1 {
      w.set(offset + i, 0x40)
    }
    // SIGN SEPARATE 的字段长度是 width + 1：全空格形态连符号字节也是 0x40。
    // Writer 初值就是 0x40，这里无需额外写；保留注释说明对称性。
    return Ok(())
  }
  let digits = decimal_digits(d)
  let padded = match pad_digits(digits, width) {
    Some(s) => s
    None =>
      return Err(
        InvalidNumeric(
          offset,
          "value \{digits} has \{digits.length()} digits, field holds \{width}",
        ),
      )
  }
  // zoned 的正号半字节也有两种合法写法：0xC（最常见）与 0xF（未符号化）。
  // decode 记下实际读到的那个，encode 原样写回，保证 `F1 F2 F3` 与 `C1 F2 F3`
  // 各自往返后字节不变。调用方新建的值（sign_nibble = None）用默认 0xF/C。
  let sign_nibble = match d.sign_nibble {
    Some(nib) =>
      // IBM 合法正号是 A/C/E/F，负号是 B/D（D2，2026-12-04 修复）。
      // 原样写回，保证 `F1 F2 A3` 不会退化成 `F1 F2 F3`。
      if (nib == 0xA || nib == 0xC || nib == 0xE || nib == 0xF) && !d.negative {
        nib
      } else if (nib == 0xB || nib == 0xD) && d.negative {
        nib
      } else if d.negative {
        0xD
      } else if pic.signed {
        // 有符号字段的正号：IBM 的首选表示是 0xC（Table 1：`PIC S9999
        // DISPLAY` +1234 → `F1 F2 F3 C4`）。0xF 是**无符号/字母**号
        // （同一张表：`PIC 9999 DISPLAY` 1234 → `F1 F2 F3 F4`）。
        0xC
      } else {
        0xF
      }
    // 新建值（手写 JSONL / 上游系统算出的值，没有原始符号半字节）：
    // 有符号字段的正号写 0xC，无符号字段写 0xF。旧实现在这里恒写 0xF，
    // 把「有符号正数」写成无符号号 —— 而同一份代码的 `encode_packed`
    // 对同一语义写的是 0xC，两条路径自相矛盾（packed 才是对的）。
    None => if d.negative { 0xD } else if pic.signed { 0xC } else { 0xF }
  }
  if pic.sign_separate {
    let sign_byte = if d.negative { 0x60 } else { 0x4E }
    let digit_start = if pic.sign_leading { 1 } else { 0 }
    for i = 0; i < width; i = i + 1 {
      let digit = padded[i].to_int() - '0'.to_int()
      w.set(offset + digit_start + i, 0xF0 | digit)
    }
    // 独立符号字节：LEADING 在前，TRAILING 在后
    if pic.sign_leading {
      w.set(offset, sign_byte)
    } else {
      w.set(offset + width, sign_byte)
    }
  } else if pic.sign_leading {
    // 内嵌 LEADING 符号：首字节高半字节是符号，其余字节 F 区。
    // 与 decode_zoned 的 is_sign_pos 逻辑严格对称。
    for i = 0; i < width; i = i + 1 {
      let digit = padded[i].to_int() - '0'.to_int()
      let zone = if i == 0 { sign_nibble } else { 0xF }
      w.set(offset + i, (zone << 4) | digit)
    }
  } else {
    for i = 0; i < width; i = i + 1 {
      let digit = padded[i].to_int() - '0'.to_int()
      let zone = if i == width - 1 { sign_nibble } else { 0xF }
      w.set(offset + i, (zone << 4) | digit)
    }
  }
  Ok(())
}

///|
/// 编码 packed decimal（COMP-3）。
///
/// 布局：每字节两个数字，末字节低半字节是符号。
///   123  → `12 3C`
///   -123 → `12 3D`
///   1234 → `01 23 4C`（最左半字节填充 0）
fn encode_packed(
  w : Writer,
  offset : Int32,
  pic : PicClause,
  d : Decimal,
) -> Result[Unit, DecodeError] {
  // 存储宽度按 storage_digits（P 不占存储，见 field_storage_digits）；
  // bytes_needed 与布局层 pic_byte_length 的 Comp3 公式同源。
  let width = field_storage_digits(pic)
  // 与 decode_packed 同一条表示上限（38 位）。
  if width > max_decimal_coefficient_digits {
    return Err(
      InvalidNumeric(
        offset,
        "packed decimal field declares \{width} digits, at most \{max_decimal_coefficient_digits} are supported",
      ),
    )
  }
  let bytes_needed = (width + 2) / 2
  let digits = decimal_digits(d)
  let padded = match pad_digits(digits, width) {
    Some(s) => s
    None =>
      return Err(
        InvalidNumeric(
          offset,
          "value \{digits} has \{digits.length()} digits, field holds \{width}",
        ),
      )
  }
  // 符号半字节：
  //   - 有符号字段（PIC 带 S）：正 0xC、负 0xD（负零在 packed 里合法，保留）
  //   - 无符号字段：一律 0xF。IBM 标准规定无符号 packed 的正号是 0xF，
  //     不是 0xC —— 用 0xC 会让标准生成的 `12 3F` 无法字节一致地往返。
  //     （decode 侧接受 C/D/F 三种正号，所以旧写法只是丢往返，不丢数据。）
  //
  // **字节保真**：若这个值是从字节解码来的，`sign_nibble` 带着原始半字节
  // （0xC 或 0xF 都可能是正号），优先原样写回。否则 `01 23 4F` 会被改写成
  // `01 23 4C` —— 数值相同但字节不同，往返就不再逐字节一致。
  let default_sign = if pic.signed {
    if d.negative {
      0xD
    } else {
      0xC
    }
  } else {
    0xF
  }
  let sign_nibble = match d.sign_nibble {
    // 原始符号半字节只在"符号语义一致"时沿用：解码得到的 negative
    // 与当前值一致才安全（值被调用方改过符号时用默认写法）。
    // 注意：**不因为字段无符号就把 0xC 改写成 0xF** —— decode 读到的
    // 就是记录里的真实字节，保真的定义是"原样写回"，不是"改成我喜欢的写法"。
    // 默认写法（无原始信息时）才区分有符号 / 无符号。
    Some(nib) => {
      let nib_is_neg = nib == 0xD || nib == 0xB
      let nib_is_pos = nib == 0xA || nib == 0xC || nib == 0xE || nib == 0xF
      if nib_is_neg == d.negative && (nib_is_neg || nib_is_pos) {
        nib
      } else {
        default_sign
      }
    }
    None => default_sign
  }
  // IBM packed decimal is right-aligned: optional leading zero, digits, sign.
  match d.pad_nibble {
    Some(n) =>
      if n != 0 {
        return Err(
          InvalidNumeric(offset, "packed leading pad nibble must be zero"),
        )
      }
    None => ()
  }
  let has_pad = width % 2 == 0
  for i = 0; i < bytes_needed; i = i + 1 {
    let hi_index = i * 2 - (if has_pad { 1 } else { 0 })
    let hi = if hi_index < 0 {
      0
    } else {
      padded[hi_index].to_int() - '0'.to_int()
    }
    let lo_index = hi_index + 1
    let lo = if i == bytes_needed - 1 {
      sign_nibble
    } else {
      padded[lo_index].to_int() - '0'.to_int()
    }
    w.set(offset + i, (hi << 4) | lo)
  }
  Ok(())
}

///|
/// 编码二进制整数（COMP）：大端、有符号用补码。
fn encode_binary(
  w : Writer,
  offset : Int32,
  pic : PicClause,
  d : Decimal,
  native : Bool,
) -> Result[Unit, DecodeError] {
  // 与布局层 pic_byte_length 的 Comp 分支同源：容量按 storage_digits
  // （P 缩放位不占存储，binary 里存的是缩放前的系数）。
  let total = field_storage_digits(pic)
  let width = comp_byte_width(total)
  if width == 0 {
    return Err(
      InvalidNumeric(offset, "COMP supports at most 18 digits, got \{total}"),
    )
  }
  // 系数在这里**只有幅值串**一个来源：窄值（Int64）与宽值（20..38 位）
  // 都走同一条十进制比较。旧实现读 `d.coefficient`，宽值的占位 0 会被
  // 当成「值 = 0」写进容器 —— 一个 10^30 静默变成 0。
  let digits = strip_leading_zeros(d.magnitude_digits())
  // 容量检查：n 字节有符号能表示 -2^(8n-1) .. 2^(8n-1)-1。
  // **十进制位数也必须校验**（C8）：`PIC S9(2) COMP` 占 2 字节，二进制
  // 容量 -32768..32767 足够装 100，但 COBOL 的字段语义是「最多 2 位十进制数」
  // —— 写 100 会静默改变字段的数值含义（MOVE 99 与 MOVE 100 走不同的
  // 显示路径）。zoned/packed 都按位数拒绝，COMP 不能例外。
  let bits = width * 8
  // 十进制容量：声明的位数是权威，容器放得下不算数（与 decode_binary 同源）。
  // **COMP-5 例外**：native binary 用容器满量程，不受 PIC 位数限制
  // （IBM「Computational items」COMPUTATIONAL-5 段）。下面只保留二进制容器
  // 的溢出检查。
  if !native {
    let mut dec_limit : Int64 = 1L
    for i = 0; i < total; i = i + 1 {
      dec_limit = dec_limit * 10L
    }
    if digits.length() > total {
      return Err(
        InvalidNumeric(
          offset,
          "value \{if d.negative { "-" } else { "" }}\{digits} exceeds \{total} decimal digits (field holds at most \{dec_limit - 1})",
        ),
      )
    }
  }
  // 幅值转无符号位模式。COMP-5 的 8 字节无符号满量程是 2^64-1（20 位），
  // 因此这里按 UInt64 转，而不是 Int64。
  let magnitude = match magnitude_to_uint64(digits) {
    Some(v) => v
    None =>
      return Err(
        InvalidNumeric(
          offset,
          "value \{digits} overflows \{width}-byte COMP (the container holds at most 2^\{bits}-1)",
        ),
      )
  }
  let negative = d.negative && magnitude != 0UL
  let raw = if pic.signed {
    // 有符号：负数十进制幅值上限 2^(8n-1)；正数上限 2^(8n-1)-1。
    let signed_limit = if width < 8 { 1UL << (bits - 1) } else { 1UL << 63 }
    if negative && magnitude > signed_limit {
      return Err(
        InvalidNumeric(
          offset,
          "value -\{digits} overflows signed \{width}-byte COMP",
        ),
      )
    }
    if !negative && magnitude >= signed_limit {
      return Err(
        InvalidNumeric(
          offset,
          "value \{digits} overflows signed \{width}-byte COMP",
        ),
      )
    }
    if negative {
      0UL - magnitude
    } else {
      magnitude
    }
  } else {
    if d.negative && magnitude != 0UL {
      return Err(
        InvalidNumeric(
          offset,
          "negative value -\{digits} in unsigned COMP field",
        ),
      )
    }
    let unsigned_limit = if width < 8 { 1UL << bits } else { 0UL }
    if width < 8 && magnitude >= unsigned_limit {
      return Err(
        InvalidNumeric(
          offset,
          "value \{digits} overflows unsigned \{width}-byte COMP",
        ),
      )
    }
    magnitude
  }
  // 转成补码的无符号位模式。
  //
  // **负零在 COMP 里不存在**：二进制补码没有 -0 的表示，`-0` 与 `0` 是
  // 同一串字节。因此 `Decimal{coefficient:0, negative:true}` 编码成全 0 字节，
  // 解码回来是 `negative:false`。这不是 bug，是 COMP 与 zoned/packed 的
  // 本质差异（后两者有独立的符号半字节，能表示 -0）。
  for i = 0; i < width; i = i + 1 {
    let shift = (width - 1 - i) * 8
    let byte_val = ((raw >> shift) & 0xFFUL).to_int()
    w.set(offset + i, byte_val)
  }
  Ok(())
}

///|
/// 编码文本字段：EBCDIC 编码后按对齐方式补 0x40 到固定宽度。
///
/// `justified_right` 为 true 时**左侧**补空格（右对齐），否则右侧补（左对齐，
/// COBOL 默认）。超长**报错**（不截断）—— 截断会静默丢数据。
///
/// 右对齐是 IBM 的 `JUSTIFIED RIGHT` 语义（CB-B5，2026-11-10 审计）：
/// `PIC X(5) JUSTIFIED RIGHT` 上写 `"AB"` 必须落盘为 `40 40 40 C1 C2`，
/// 而不是左对齐的 `C1 C2 40 40 40`。旧实现恒左对齐，主机按右对齐解读时
/// 值是 `"  AB"` 而非 `"AB"`，且同一份 copybook 上 verify 因布局自洽
/// 仍报 byte-identical —— 值被静默改变。
/// **可打印性必须与 decode 对称**（C5，2026-11-17 审计）：`decode_text` 用
/// `ebcdic_is_printable` 逐字节校验（C0 / DEL / C1 / U+00AD 一律
/// `InvalidEbcdic`），而 cp037 是**全定义**表 —— `ebcdic_encode_strict` 只回答
/// 「表里有没有」，于是 `"\u{0080}"` 被写成 0x20、`"\u{00AD}"` 被写成 0xCA，
/// exit 0 而该记录再也读不回来。判据与 2026-11-15 的 `sign=13 落无符号字段`
/// 同一条：**encode 的输出必须落在 decode 的可接受集合里**。
fn encode_text(
  w : Writer,
  offset : Int32,
  width : Int32,
  s : StringView,
  justified_right : Bool,
  path : StringView,
) -> Result[Unit, DecodeError] {
  let strict = ebcdic_encode_strict(s)
  let codes = match strict {
    Some(v) => v
    None =>
      // **类别必须是文本，不是数值**（2026-12-12 第九轮评审）：
      // 这里是 `PIC X/A` 的字节写出，字段里根本没有数字半字节。旧实现报
      // `InvalidNumeric`，于是 CLI 把一个纯文本字段说成
      //   encode: invalid numeric at offset 0: text contains characters not
      //   representable in cp037 EBCDIC
      // —— 与 0.1.12 修掉的 NATIONAL 同型（把排查方向指到数值路径去）。
      // `TextNotEncodable` 就在下面五行用着，同一个函数里两套类别本身就是
      // 不一致。
      return Err(
        TextNotEncodable(
          offset,
          "field '\{path}' contains characters not representable in cp037 EBCDIC",
        ),
      )
  }
  // 逐字节与 decode 的 printable 判定对齐（表内有映射但不可打印的码点）。
  for i = 0; i < codes.length(); i = i + 1 {
    if !ebcdic_is_printable(codes[i]) {
      return Err(
        TextNotEncodable(
          offset,
          "field '\{path}' contains a non-printable character at value position \{i}: U+\{hex4(ebcdic_to_unicode(codes[i]))} maps to cp037 byte 0x\{hex2(codes[i])}, which decode rejects as invalid EBCDIC (control / C1 / soft hyphen); give a printable character instead",
        ),
      )
    }
  }
  let n = codes.length()
  if n > width {
    // 同上：`PIC X(4)` 写 7 个字符是**文本宽度**越界，不是数值容量问题。
    // 旧文案 `invalid numeric … text length 7 exceeds field width 4` 里
    // 「numeric」与「text」直接自相矛盾，且这条路径此前**零测试覆盖**。
    return Err(
      TextNotEncodable(
        offset,
        "field '\{path}': text length \{n} exceeds field width \{width}",
      ),
    )
  }
  // 右对齐：前面补空格；左对齐：值从 offset 起、尾部补空格。
  let pad = width - n
  let start = if justified_right { pad } else { 0 }
  for i = 0; i < pad; i = i + 1 {
    let at = if justified_right { i } else { n + i }
    w.set(offset + at, 0x40)
  }
  for i = 0; i < n; i = i + 1 {
    w.set(offset + start + i, codes[i])
  }
  Ok(())
}

///|
/// 把 `Decimal` 的 scale 对齐到字段期望的 scale。
///
/// **这是 JSON 往返保真的关键。** JSON 没有定点小数类型：`5.00` 序列化成
/// `5` 再读回来，`parse_decimal_text("5")` 给出的是 `scale=0, coef=5`，
/// 而字段需要 `scale=2`（即 500 分）。若不在这里对齐，就会把 `5.00` 写成
/// 分币值 `0.05` —— 100 倍的数据损坏，而且**不会报错**。
///
/// 规则：
///   - 实际 scale 小于期望 → 系数乘以 10 的幂（`5` → `500`）
///   - 实际 scale 大于期望 → 多出来的低位必须全为零，否则报精度损失
///   - 相等 → 原样返回
pub fn align_scale(
  d : Decimal,
  expected : Int32,
  offset : Int32,
) -> Result[Decimal, DecodeError] {
  // Decimal 的公开值域不等于 PicClause 的 [-18,18] 子域：任意相同 scale
  // 都必须恒等返回，不能为了防循环拒绝合法的 1e-19 等值。
  // scale 对齐之前的 38 位判定会误杀「多写尾随零」的合法字面量：
  // 1.000…（39 位）对齐到 scale=0 后的系数是 1。位数上限改由 align_scale
  // 在丢弃/补入十进制位之后判定；这里保留精确文本的 scale 与系数。
  if d.scale == expected {
    let digits = d.magnitude_digits()
    if digits.length() > max_decimal_coefficient_digits {
      return Err(
        InvalidNumeric(
          offset,
          "decimal coefficient would need \{digits.length()} digits after scale alignment, at most \{max_decimal_coefficient_digits} are supported",
        ),
      )
    }
    return Ok(d)
  }
  // 零在乘除任意次 10 后仍是零。先短路既保持旧结果，又避免极端 scale
  // 形成数十亿次空转（宽系数的 38 位上限同理不该被零值触达）。
  if d.is_zero() {
    return Ok(Decimal::{
      coefficient: 0L,
      scale: expected,
      negative: d.negative,
      sign_nibble: d.sign_nibble,
      pad_nibble: d.pad_nibble,
      wide_digits: None,
    })
  }
  let digits = d.magnitude_digits()
  if d.scale < expected {
    // 上移：系数 × 10^k。位数上限是 `max_decimal_coefficient_digits`
    // （38 位）—— 旧实现在 9.2e18 处就报 "overflows Int64"，把「值放不进
    // Int64」误报成「值放不进字段」。真正的字段容量由 encode 的
    // `pad_digits` 按声明位数判，对齐阶段只守表示上限。
    //
    // scale 是公开的 Int32，差值可以到 2^32，**必须用 Int64 算**：否则
    // `0 - (-2147483648)` 在 Int32 里回绕成负数，判据失效、循环空转，
    // 一个 2e9 次的对齐会静默返回原值（比报错更糟）。
    let k64 = expected.to_int64() - d.scale.to_int64()
    let needed = digits.length().to_int64() + k64
    if needed > max_decimal_coefficient_digits.to_int64() {
      return Err(
        InvalidNumeric(
          offset,
          "decimal coefficient would need \{needed} digits after scale alignment, at most \{max_decimal_coefficient_digits} are supported",
        ),
      )
    }
    let k = k64.to_int()
    let sb = StringBuilder()
    sb.write_string(digits)
    for i = 0; i < k; i = i + 1 {
      sb.write_char('0')
    }
    Ok(
      decimal_from_magnitude(
        sb.to_string(),
        expected,
        d.negative,
        d.sign_nibble,
        d.pad_nibble,
      ),
    )
  } else {
    // 下移：系数 ÷ 10^k，多出来的低位必须全为零，否则报精度损失。
    let drop64 = d.scale.to_int64() - expected.to_int64()
    // 位数不够就必然是小数：先判长度，避免沿 scale 差空转上亿次。
    if drop64 >= digits.length().to_int64() {
      return Err(
        InvalidNumeric(
          offset, "value has more fractional digits than the field allows",
        ),
      )
    }
    let drop = drop64.to_int()
    let keep = digits.length() - drop
    let mut dropped_nonzero = false
    for i = keep; i < digits.length(); i = i + 1 {
      if digits[i] != '0' {
        dropped_nonzero = true
      }
    }
    if dropped_nonzero {
      if digits.length() > max_decimal_coefficient_digits {
        return Err(
          InvalidNumeric(
            offset,
            "decimal coefficient would need \{digits.length()} digits after scale alignment, at most \{max_decimal_coefficient_digits} are supported",
          ),
        )
      }
      return Err(
        InvalidNumeric(
          offset, "value has more fractional digits than the field allows",
        ),
      )
    }
    if keep > max_decimal_coefficient_digits {
      return Err(
        InvalidNumeric(
          offset,
          "decimal coefficient would need \{keep} digits after scale alignment, at most \{max_decimal_coefficient_digits} are supported",
        ),
      )
    }
    Ok(
      decimal_from_magnitude(
        digits[:keep],
        expected,
        d.negative,
        d.sign_nibble,
        d.pad_nibble,
      ),
    )
  }
}

///|
/// 把 `CellValue` 归一化为 `Decimal`（数值字段用）。
///
/// 接受三种输入：
///   - `Decimal` 直接用，scale 对齐到字段
///   - `Int` 视为 scale=0 的整数，再对齐到字段
///   - `Text` 解析成十进制串（便于从 JSONL 读回来），再对齐到字段
///
/// 三者最后都经过 `align_scale`，保证「值」而不是「文本形状」决定编码结果。
/// 其余类型报错 —— 不猜。
fn as_decimal(
  v : CellValue,
  offset : Int32,
  expected_scale : Int32,
) -> Result[Decimal, DecodeError] {
  match v {
    Decimal(d) => align_scale(d, expected_scale, offset)
    Int(i) =>
      // C12 修复：负系数必须与 negative 标志**不重复表达**。
      // 旧写法 from_parts(-42, 0, true) 造出 coefficient=-42 且
      // negative=true 的双负号；encode_binary 只看 negative，对 -42
      // 再取一次补码得到 +42 —— 符号翻转。CLI 的 JSON 路径走 Text
      // 掩盖了它，但库 API 的 Int 输入会写错字节。
      // 规范化：系数恒为绝对值，符号只由 negative 表达。
      align_scale(
        Decimal::from_parts(if i < 0L { -i } else { i }, 0, i < 0L),
        expected_scale,
        offset,
      )
    Text(s) =>
      match parse_decimal_text(s) {
        Some(d) => align_scale(d, expected_scale, offset)
        None =>
          Err(
            InvalidNumeric(
              offset,
              "cannot parse '\{escape_control_string_for_message(s)}' as a decimal number",
            ),
          )
      }
    Null =>
      // 空值写 0（COBOL 字段没有 NULL，未赋值的数值就是 0）
      Ok(Decimal::from_parts(0L, expected_scale, false))
    _ =>
      Err(
        InvalidNumeric(
          offset, "expected a numeric value, got a non-numeric cell",
        ),
      )
  }
}

///|
/// 解析 `-123.45` / `42` / `0.005` 这类十进制文本。
///
/// 返回的 `scale` 由**文本的小数位数**决定（调用方负责比对期望 scale）。
///
/// 位数上限是 `max_decimal_coefficient_digits`（38）：PACKED-DECIMAL 声明的
/// 31 位字段要能用它自己的 `Decimal::to_string` 原文读回来，所以这里不能
/// 停在 Int64 的 19 位。超出上限返回 `None`（调用方报 "cannot parse"），
/// 不截断、不回绕。
fn parse_decimal_text(s : StringView) -> Decimal? {
  let text = s.to_owned()
  let n = text.length()
  if n == 0 {
    return None
  }
  let mut i = 0
  let mut negative = false
  if text[0] == '-' {
    negative = true
    i = 1
  } else if text[0] == '+' {
    i = 1
  }
  // **先把数字位收成字符串**（2026-12-09 审查）：8 字节 COMP-5 下界
  // `-2^63` 的幅值 `2^63` 装不进 `Int64::MAX`，但它是合法值；
  // 31 位 packed 的幅值更是 20..31 位。收成串后交给
  // `decimal_from_magnitude` 决定窄/宽表示，不再逐位乘进 Int64。
  let cs = text.to_array()
  let digits_arr : Array[Char] = []
  let mut scale = 0
  let mut seen_dot = false
  let mut seen_digit = false
  while i < cs.length() {
    let c = cs[i]
    if c == '.' {
      if seen_dot {
        return None
      }
      seen_dot = true
    } else if c >= '0' && c <= '9' {
      seen_digit = true
      digits_arr.push(c)
      if seen_dot {
        scale = scale + 1
      }
    } else {
      return None
    }
    i = i + 1
  }
  if !seen_digit {
    return None
  }
  let digits = String::from_array(digits_arr)
  Some(decimal_from_magnitude(digits, scale, negative, None, None))
}

///|
/// 把 `CellValue` 归一化为文本（字符字段用）。
///
/// **`Bytes` 不再静默变成空白**（2026-11-21 审计）：旧实现的 `Bytes(_) => ""`
/// 让"把原始字节单元格塞进字符字段"默默写成整段 0x40 —— 数值字段同样的输入
/// 会报错，字符字段却静默丢数据。`Bytes` 是解码器挂在 `__record_bytes` /
/// `__tail_hex` 这类**保留键**上的载体，不是字段值；喂给字段就是调用错误，
/// 与"不静默修正"同一条口径。
fn as_text(
  v : CellValue,
  offset : Int32,
  path : StringView,
) -> Result[String, DecodeError] {
  match v {
    Text(s) => Ok(s)
    Int(i) => Ok(i.to_string())
    Decimal(d) => Ok(d.to_string())
    Float(f) => Ok(f.to_string())
    FloatRaw(f, _) => Ok(f.to_string())
    Bool(b) => Ok(if b { "true" } else { "false" })
    Null => Ok("")
    Bytes(_) =>
      Err(
        TextNotEncodable(
          offset,
          "field '\{path}' received a raw Bytes cell; that value belongs to the reserved bypass keys (__record_bytes / __tail_hex / __filler_hex), not to a field — give a string instead (silently writing blanks here would drop the data)",
        ),
      )
  }
}

///|
/// 编码单个字段到 `Writer`。
///
/// **REDEFINES 的处理**：重定义视图写同一段字节。若 map 里同时给了主视图和
/// 重定义视图的值，写入顺序决定最终字节 —— 本实现按 `layout.fields` 的顺序
/// （主视图在前、重定义视图在后）写，因此**后写的重定义视图会覆盖**。
///
/// 这与"用哪个视图产生数据"一致：想用 RAW-BYTE 就说清楚，不要两边都给。
fn encode_field(
  w : Writer,
  field : FieldLayout,
  values : Map[String, CellValue],
  float_mode : FloatMode,
  exact_paths : Map[String, Bool],
) -> Result[Unit, DecodeError] {
  let pic = field.pic
  let offset = field.offset
  let length = field.byte_length
  // 与 decode 同一条 PIC scale 守卫（C11）：`as_text(Decimal)` 会走
  // `Decimal::to_string`，`as_decimal` 会走 `align_scale`，两者都按 scale 循环。
  match check_pic_scale(offset, pic) {
    Some(e) => return Err(e)
    None => ()
  }
  // 取值顺序统一收敛在 `field_value`（C4）：完整路径 → 裸路径 → 裸名，
  // 且裸键只服务第一个元素。手写 JSON 的宽容度与 render_jsonl /
  // parse_jsonl_row / field_will_write 完全同源。
  let v = match field_value(field, values, exact_paths) {
    Some(x) => x
    None => Null
  }
  // 重定义视图只是同一段字节的另一种读法。缺值/Null 必须保留主视图字节，
  // 不能写零或空格；在单字段入口统一处理，也覆盖手工 OCCURS 的逐元素编码。
  // 判定用 is_redefining（自身声明了 REDEFINES）：目标字段虽然与视图共享
  // 非零 redefine_group，但它是字节的原主，缺值时必须写默认值（P1-1）。
  if field.is_redefining && v is Null {
    return Ok(())
  }
  // **空串在数值/浮点字段上是「没有值」，不是 0**（契约 A2，2026-11-12）。
  //
  // `""` 与 `null` / 缺键同义，但它没有 `null` 那份「decode 写出来的未赋值
  // 存储」含义 —— 数值字段的 `null` 按 COBOL 惯例写 0（`as_decimal` 的
  // `Null` 分支），而手写的 `""` 若也写成 0，就是把「我没给这个值」静默
  // 变成一个具体的数，正是「绝不静默修正」要拒绝的形态。所以这里显式分流：
  //
  //   - 重定义视图 → 跳过（这段字节由主视图写出，与 `null` 的视图语义一致）
  //   - 其它 → 带字段路径的 data error（CLI exit 1）
  //
  // 文本/编辑型/NATIONAL 不受影响：它们的 `""` 是合法的「若干空格」。
  // 浮点字段带 `__float_hex` 旁路时，`parse_jsonl_row` 已把值换成
  // `FloatRaw`（原始字节），根本不会走到这里。
  match pic.category {
    Numeric =>
      match v {
        Text(s) =>
          if s.length() == 0 {
            if field.is_redefining {
              return Ok(())
            }
            return Err(
              InvalidNumeric(
                offset,
                "field '\{field.path}' has no value: an empty string on a numeric/float field means \"no value\" (it is not 0) — give a number, or use null for the unassigned-storage bytes",
              ),
            )
          }
        _ => ()
      }
    _ => ()
  }
  match pic.category {
    National => {
      // NATIONAL is UTF-16BE; PIC N counts UTF-16 code units, not scalar values.
      let text = match as_text(v, offset, field.path) {
        Ok(t) => t
        Err(e) => return Err(e)
      }
      if text.length() > pic.digits {
        return Err(
          InvalidNational(offset, "text exceeds NATIONAL code-unit capacity"),
        )
      }
      // **码元结构错误走 `InvalidNational`，不走 `InvalidNumeric`**（第十六轮
      // 评审 H2）。decode 侧 2026-12-12 已经把 NATIONAL 的代理对/奇数字节
      // 错误从 `InvalidNumeric` 拆到独立类别（见 `InvalidNational` 的枚举
      // 注释：那个类别会把一个根本没有数字的 `PIC N` 字段指到「查数值半字节」
      // 的方向），encode 侧这三处当时漏改，于是同一份坏数据「读」和「写」
      // 给出两个类别两套文案。现在两边同源，detail 也同名
      // （`… UTF-16BE … surrogate`），`to_display()` 对齐成
      // `invalid national text at offset N: …`。
      let mut i = 0
      while i < text.length() {
        let unit = text[i].to_int()
        if unit >= 0xD800 && unit <= 0xDBFF {
          if i + 1 >= text.length() {
            return Err(
              InvalidNational(
                offset + i * 2,
                "unpaired UTF-16BE high surrogate",
              ),
            )
          }
          let low = text[i + 1].to_int()
          if low < 0xDC00 || low > 0xDFFF {
            return Err(
              InvalidNational(offset + i * 2, "invalid UTF-16BE surrogate pair"),
            )
          }
          i = i + 2
        } else if unit >= 0xDC00 && unit <= 0xDFFF {
          return Err(
            InvalidNational(offset + i * 2, "unpaired UTF-16BE low surrogate"),
          )
        } else {
          i = i + 1
        }
      }
      // JUSTIFIED RIGHT 同理（CB-B5 的 NATIONAL 入口，2026-11-21 审计）：
      // 右对齐时补齐是 `00 20` 落在**左侧**。不补而顺序写出会让解析期已
      // 接受的 `PIC N(n) JUSTIFIED RIGHT` 静默退化成左对齐。
      let n = text.length()
      let pad = pic.digits - n
      let start = if pic.justified_right { pad } else { 0 }
      for i = 0; i < pic.digits; i = i + 1 {
        let unit = if i >= start && i - start < n {
          text[i - start].to_int()
        } else {
          0x20
        }
        w.set(offset + i * 2, unit >> 8)
        w.set(offset + i * 2 + 1, unit & 0xFF)
      }
      Ok(())
    }
    // 右对齐只对**字符类**生效（CB-B5）：COBOL 的 JUSTIFIED 对数值与编辑型
    // 不产生对齐效果，两者按原样编码（编辑型是模式串展开的显示串，右对齐
    // 会破坏小数点/符号的位置）。
    // 编辑型（numeric-edited）走纯文本路径：只有显式显示文本才能写。
    // 数值单元格在这里若被 as_text 当普通字符串左对齐，会写出既不是调用方
    // 文本、也不是该 PIC 编辑图像的字节（例如 ZZZ9 的 123 → "123 "）。
    // 不在这里实现完整的 numeric-edited 格式化：要求调用方先把数值格式化成
    // 显示文本。Null 仍按「未赋值存储 = 空白」处理。
    Edited =>
      match v {
        Text(text) =>
          match encode_text(w, offset, length, text, false, field.path) {
            Ok(_) => Ok(())
            Err(e) => Err(e)
          }
        Null =>
          match encode_text(w, offset, length, "", false, field.path) {
            Ok(_) => Ok(())
            Err(e) => Err(e)
          }
        _ =>
          Err(
            TextNotEncodable(
              offset,
              "field '\{field.path}' is numeric-edited and accepts only a text cell (the edited display text); format the number as display text and pass a string instead",
            ),
          )
      }
    Alphanumeric | Alphabetic => {
      let jr = pic.justified_right
      match as_text(v, offset, field.path) {
        Ok(text) =>
          match encode_text(w, offset, length, text, jr, field.path) {
            Ok(_) => Ok(())
            Err(e) => Err(e)
          }
        Err(e) => Err(e)
      }
    }
    Numeric =>
      match pic.usage {
        Display => {
          let d = match as_decimal(v, offset, pic.scale) {
            Ok(d) => d
            Err(e) => return Err(e)
          }
          if !pic.signed && d.negative && !d.is_zero() {
            return Err(
              InvalidNumeric(offset, "negative value in unsigned field"),
            )
          }
          if d.negative && !pic.signed {
            // -0 在无符号字段里也无意义：归为零
            encode_zoned(
              w,
              offset,
              pic,
              Decimal::from_parts(0L, d.scale, false),
            )
          } else {
            encode_zoned(w, offset, pic, d)
          }
        }
        Comp3 => {
          let d = match as_decimal(v, offset, pic.scale) {
            Ok(d) => d
            Err(e) => return Err(e)
          }
          if !pic.signed && d.negative && !d.is_zero() {
            return Err(
              InvalidNumeric(offset, "negative value in unsigned COMP-3 field"),
            )
          }
          if d.negative && !pic.signed {
            // -0 在无符号 packed 字段里没有合法符号半字节：decode 对 0x0D
            // 直接报错（unsigned packed decimal has negative sign）。与 zoned
            // 分支同样归为正零，避免 encode 写出自己读不回的 00 0D / 00 0B
            // （review19）。
            encode_packed(
              w,
              offset,
              pic,
              Decimal::from_parts(0L, d.scale, false),
            )
          } else {
            encode_packed(w, offset, pic, d)
          }
        }
        Comp => {
          let d = match as_decimal(v, offset, pic.scale) {
            Ok(d) => d
            Err(e) => return Err(e)
          }
          encode_binary(w, offset, pic, d, false)
        }
        // COMP-5：跳过十进制容量校验（native binary 满量程），只查容器溢出。
        Comp5 => {
          let d = match as_decimal(v, offset, pic.scale) {
            Ok(d) => d
            Err(e) => return Err(e)
          }
          encode_binary(w, offset, pic, d, true)
        }
        Comp1 => encode_float_bytes(w, offset, length, v, false, float_mode)
        Comp2 => encode_float_bytes(w, offset, length, v, true, float_mode)
      }
  }
}

///|
/// 一段十进制**字面量**是否描述一个非零数。
///
/// 只看尾数：指数（`e±n`）不改变「是不是零」。`1e-400` 的尾数是 `1`，
/// `0.000e10` 的尾数全零 —— 与 `@string.parse_double` 的结果无关。
///
/// C1（第十四轮评审）为什么要这个判据：`parse_double("1e-400")` 返回的就是
/// 0.0，「字面量非零」这个事实在 `encode_float_bytes` 里无处可寻，于是被
/// 「用户就要 +0」的短路分支接住，写出 `00 00 00 00`、exit 0；而同一字段的
/// `1e-309`（Double 的非规格化数）却报 "smallest IBM HFP magnitude" ——
/// 同一类输入两个结论。
fn float_text_is_nonzero(s : StringView) -> Bool {
  for i = 0; i < s.length(); i = i + 1 {
    let c = s[i]
    if c == 'e' || c == 'E' {
      break
    }
    if c >= '1' && c <= '9' {
      return true
    }
  }
  false
}

///|
/// 检查十进制浮点文本的语法，并返回其首位有效数字的十进制指数。
///
/// 合法形态：可选符号 + 尾数（至少一位数字，可带一个小数点）+ 可选指数。
/// 返回 `(valid, e10)`：`valid` 为 false 时第二个值无意义；合法且为零时
/// `e10 = 0`。调用方只在 `@string.parse_double` 抛异常后使用它，以区分
/// 「语法非法」与「语法合法但幅值超出 binary64」——例如 `1e309`。
fn float_text_decimal_info(s : StringView) -> (Bool, Int64) {
  let n = s.length()
  let mut i = 0
  if i < n && (s[i] == '-' || s[i] == '+') {
    i = i + 1
  }
  let mut int_count : Int64 = 0L
  let mut digits_count : Int64 = 0L
  let mut first_nonzero : Int64 = -1L
  while i < n && s[i] >= '0' && s[i] <= '9' {
    if first_nonzero < 0L && s[i] != '0' {
      first_nonzero = digits_count
    }
    digits_count = digits_count + 1L
    int_count = int_count + 1L
    i = i + 1
  }
  if i < n && s[i] == '.' {
    i = i + 1
    while i < n && s[i] >= '0' && s[i] <= '9' {
      if first_nonzero < 0L && s[i] != '0' {
        first_nonzero = digits_count
      }
      digits_count = digits_count + 1L
      i = i + 1
    }
  }
  if digits_count == 0L {
    return (false, 0L)
  }
  let mut exp : Int64 = 0L
  if i < n && (s[i] == 'e' || s[i] == 'E') {
    i = i + 1
    let mut eneg = false
    if i < n && (s[i] == '+' || s[i] == '-') {
      eneg = s[i] == '-'
      i = i + 1
    }
    let mut edigits = 0
    let mut eval : Int64 = 0L
    while i < n && s[i] >= '0' && s[i] <= '9' {
      edigits = edigits + 1
      if eval < 1000000000L {
        eval = eval * 10L + (s[i].to_int() - '0'.to_int()).to_int64()
      }
      i = i + 1
    }
    if edigits == 0 {
      return (false, 0L)
    }
    exp = if eneg { -eval } else { eval }
  }
  if i != n {
    return (false, 0L)
  }
  if first_nonzero < 0L {
    return (true, 0L)
  }
  (true, int_count - first_nonzero - 1L + exp)
}

///|
/// 编码 COMP-1 / COMP-2。
///
/// `mode` 决定字节解释方式（与 `decode_float_bytes` 严格对称）：
///   - `Hfp`：IBM 主机十六进制浮点
///   - `Ieee754`：IEEE 754 binary32 / binary64
///
/// 接受 `Float` 直接写入，也接受数值文本（便于从 JSONL 往返）。
/// `width` 是布局层算出的字段字节数，用于越界防御。
///
/// HFP 没有 NaN / ±Infinity：这些值会返回显式错误，而不是写出一串
/// 主机读不懂的字节（「绝不静默修正」）。
fn encode_float_bytes(
  w : Writer,
  offset : Int32,
  width : Int32,
  v : CellValue,
  double_precision : Bool,
  mode : FloatMode,
) -> Result[Unit, DecodeError] {
  let want = if double_precision { 8 } else { 4 }
  if width != want {
    return Err(
      InvalidNumeric(offset, "float field must be \{want} bytes, got \{width}"),
    )
  }
  // **原字节优先**（CB-21 / NEW-2）：decode 在两种情形下挂了原始字节：
  //   - HFP `COMP-2` 尾数超出 `Double` 精度（低 3 位非零，CB-21）；
  //   - **任意模式**下的 NaN / ±Inf（IEEE 的 payload 与符号位在文本表示里
  //     无处安放，NEW-2）。
  // 原始字节就是 L1 承诺的载体，只要长度对得上就原样写回。
  //
  // 旧实现在这里加了 `mode == Hfp` 的限制，理由是「`FloatRaw` 只能由 HFP
  // 解码产生，换成 IEEE 解释时原始字节不再是同一语义」。那对 CB-21 成立，
  // 对 NEW-2 就错了：IEEE 模式自己也产 `FloatRaw` 了，且挂的正是本格式的
  // 位模式。因此判定条件改为「长度与本字段一致」——那是唯一必要的检查，
  // 与来源模式无关（`layout.float_mode` 已保证 decode/encode 用同一解释）。
  match v {
    FloatRaw(_, raw) if raw.length() == want => {
      for i = 0; i < want; i = i + 1 {
        w.set(offset + i, raw[i].to_int())
      }
      return Ok(())
    }
    _ => ()
  }
  // IEEE 的文档化非有限文本直接写固定位模式（review21）：同一 "NaN" 经
  // API Text 与 JSONL 入口必须给出相同的 canonical quiet NaN，不依赖宿主
  // parse_double 的 payload。
  match v {
    Text(s) =>
      if mode == Ieee754 && (s == "NaN" || s == "Infinity" || s == "-Infinity") {
        let bits : UInt64 = if double_precision {
          if s == "NaN" {
            0x7FF8000000000000UL
          } else if s == "Infinity" {
            0x7FF0000000000000UL
          } else {
            0xFFF0000000000000UL
          }
        } else if s == "NaN" {
          0x7FC00000UL
        } else if s == "Infinity" {
          0x7F800000UL
        } else {
          0xFF800000UL
        }
        for i = 0; i < want; i = i + 1 {
          let shift = (want - 1 - i) * 8
          w.set(offset + i, ((bits >> shift) & 0xFFUL).to_int())
        }
        return Ok(())
      }
    _ => ()
  }
  // **十进制源直接一次舍入到目标格式**（review18 C1）：Text / Decimal 若
  // 走下面的 Double 路径再进 Float::from_double / hfp_encode_short/long，
  // 就是「先舍到 binary64、再舍到 24/56 位」的二次舍入。目标为
  // IEEE binary32、HFP short 或 HFP long 时改走 exact 路径；IEEE binary64
  // 仍用 @string.parse_double（它本身就是一次正确舍入）。
  let exact_parts : (Bool, String, Int64)? = match v {
    Text(s) =>
      // 文档化的非有限浮点文本载体保留给旧路径（HFP 会在 hfp_encode 里
      // 拒绝；IEEE 写出规范的 NaN/Inf 位模式）。
      if s == "Infinity" || s == "-Infinity" || s == "NaN" {
        None
      } else {
        match parse_float_decimal_parts(s) {
          Some(parts) => Some(parts)
          None =>
            return Err(
              InvalidNumeric(
                offset,
                "cannot parse '\{escape_control_string_for_message(s)}' as a float",
              ),
            )
        }
      }
    Decimal(dd) =>
      Some((dd.negative, dd.magnitude_digits(), -dd.scale.to_int64()))
    _ => None
  }
  match exact_parts {
    Some(parts) if mode == Hfp || !double_precision => {
      let (digits, e10) = trim_decimal_trailing_zeros(parts.1, parts.2)
      if digits.length() > 10000 {
        return Err(
          InvalidNumeric(
            offset,
            "decimal literal has \{digits.length()} significant digits; exact float conversion supports at most 10000 digits",
          ),
        )
      }
      match
        encode_decimal_float_exact(
          offset,
          parts.0,
          digits,
          e10,
          double_precision,
          mode,
        ) {
        Ok(bs) => {
          for i, b in bs {
            w.set(offset + i, b)
          }
          return Ok(())
        }
        Err(e) => return Err(e)
      }
    }
    _ => ()
  }
  // **字面量「非零」这件事必须在塌成 double 之前记下来**（C1，第十四轮评审）：
  //
  //     {"R.F1":1e-309}  → exit 1  smallest IBM HFP magnitude (2^-260)
  //     {"R.F1":1e-400}  → exit 0  写 00 00 00 00（+0），stderr 空
  //     {"R.F1":1e-324} / 1e-325 / 330 位小数 → exit 0  同上
  //
  // 后四条的 `parse_double` 结果**就是** 0.0，于是「用户就要 +0」的短路
  // 分支接住、写出 4 个 0x00 —— 同一字段、同一类输入（非零但小于可表示
  // 下限）两个结论，静默那条把值换成 0。
  //
  // `Decimal` 走的是同一条路：旧实现的 `.scale > 308 → 0.0` / `.scale < -308 →
  // +Inf` 两个粗分支同样绕过守卫（`Decimal(1, 309)` 的真值 10^-309 在 IEEE
  // binary64 里是可表示的 denormal，却写成 +0）。第十四轮把两个分支改成
  // **分块缩放**（见下面的 Decimal 分支），并让本守卫也覆盖 `Decimal`：
  // 非零系数落到 0 / ±Inf 一律报错。CLI 侧本来不受影响（`parse_jsonl_row`
  // 只给 zoned / packed 产出 `Decimal`），这一半修的是公开库入口
  // `encode_record` + `Decimal::from_parts` 这条组合。
  //
  // 只对「调用方给了确定数值」这一路生效：`Float` / `Int` / `FloatRaw` 是
  // 已经算好的数值，它们的越界由 `decompose_double` 与 IEEE 的塌陷检查负责，
  // 这里不改既有口径。
  let value_nonzero : Bool = match v {
    Text(s) => float_text_is_nonzero(s)
    // 宽系数（19 位以上）读不出 Int64，但它本身必然是非零幅值 —— 只有真的
    // 被 scale 夹到 0 / Inf 时才会走到下面那条错误消息。
    Decimal(dd) =>
      match dd.as_int64() {
        Some(c) => c != 0L
        None => true
      }
    _ => false
  }
  let d : Double = match v {
    Float(f) => f
    FloatRaw(f, _) => f
    Int(i) => i.to_double()
    Decimal(dd) => {
      // Decimal 的值是 coefficient × 10^(-scale)。把系数幅值串与指数
      // 交给 @string.parse_double：它按最近偶数一次舍入，避免逐次乘 10.0
      // 引入中间舍入（10^23、10^308 都不是精确 Double）。零单独处理以
      // 保留 -0 的符号位；极端 scale 在构造文本前就按数量级归到 0 / Inf，
      // 仍由下面的「非零字面量塌陷」守卫报错。
      let digits = dd.magnitude_digits()
      let magnitude = if digits == "0" {
        0.0
      } else {
        let obs_exp = digits.length().to_int64() - 1L - dd.scale.to_int64()
        if obs_exp > 309L {
          1.0 / 0.0
        } else if obs_exp < -326L {
          0.0
        } else {
          let sb = StringBuilder()
          sb.write_string(digits)
          sb.write_char('e')
          sb.write_string((-dd.scale.to_int64()).to_string())
          try @string.parse_double(sb.to_string()) catch {
            _ => if obs_exp >= 308L { 1.0 / 0.0 } else { 0.0 }
          } noraise {
            x => x
          }
        }
      }
      // The coefficient is a magnitude; negative is the authoritative sign.
      // Negating zero explicitly retains its floating-point sign bit.
      if dd.negative {
        -magnitude
      } else {
        magnitude
      }
    }
    Text(s) =>
      try @string.parse_double(s) catch {
        _ => {
          let (valid, e10) = float_text_decimal_info(s)
          let neg = s.length() > 0 && s[0] == '-'
          if valid && e10 >= 308L {
            if neg {
              -1.0 / 0.0
            } else {
              1.0 / 0.0
            }
          } else {
            return Err(
              InvalidNumeric(
                offset,
                "cannot parse '\{escape_control_string_for_message(s)}' as a float",
              ),
            )
          }
        }
      } noraise {
        x => x
      }
    Null => 0.0
    _ =>
      return Err(
        InvalidNumeric(
          offset, "expected a numeric value, got a non-numeric cell",
        ),
      )
  }
  // **非零字面量塌成 0 / ±Inf 一律报错**（C1，第十四轮评审）。
  //
  // “塌陷”是字面量在 double 里表达不出来的两种形态，两种都不允许静默：
  //   - `d == 0.0` 而字面量非零 → 记录里出现 +0，用户写的是一个明确的非零数；
  //   - `d` 是 ±Inf 而字面量有限 → HFP 没有 ±Inf（`decompose_double` 会拒，
  //     这里给它一条说得清原因的话）；IEEE 会写出 ±∞ 位模式。
  // 合法值不受影响：`1.5`、字面量的 `0` / `-0`、IEEE 的 denormal（1e-310
  // 在 binary64 里是非零的次正规数，`d != 0.0`）都照旧通过。
  if value_nonzero {
    let kind = if double_precision { "COMP-2" } else { "COMP-1" }
    if d == 0.0 {
      let detail = match mode {
        Hfp =>
          "the literal is nonzero but rounds to zero before IBM HFP encoding"
        Ieee754 =>
          "the literal is nonzero but rounds to zero before IEEE encoding"
      }
      let msg = match mode {
        Hfp =>
          "value is smaller than the smallest IBM HFP magnitude (2^-260): \{detail}"
        Ieee754 =>
          if double_precision {
            "value is smaller than the smallest IEEE binary64 magnitude (2^-1074): \{detail}"
          } else {
            "value is smaller than the smallest IEEE binary32 magnitude (2^-149): \{detail}"
          }
      }
      return Err(InvalidNumeric(offset, msg))
    }
    if d == 1.0 / 0.0 || d == -1.0 / 0.0 {
      let msg = match mode {
        Hfp =>
          "value overflows \{kind} (|v| >= 16^63 is not representable in IBM HFP): the literal is finite but exceeds the HFP exponent range"
        Ieee754 =>
          if double_precision {
            "value overflows \{kind} (|v| > 1.7976931348623157e308 is not representable in IEEE binary64): the literal is finite but exceeds the exponent range"
          } else {
            "value overflows \{kind} (|v| > 3.4028235e38 is not representable in IEEE binary32): the literal is finite but exceeds the exponent range"
          }
      }
      return Err(InvalidNumeric(offset, msg))
    }
  }
  match mode {
    Hfp => {
      let bytes = if double_precision {
        hfp_encode_long(d, offset)
      } else {
        hfp_encode_short(d, offset)
      }
      match bytes {
        Ok(bs) => {
          for i, b in bs {
            w.set(offset + i, b)
          }
          Ok(())
        }
        Err(e) => Err(e)
      }
    }
    Ieee754 => {
      // **越界在这里也必须报错，不能写 ∞ / 0**（2026-12-12 第十轮评审）。
      //
      // HFP 分支进的是 `hfp_encode_short/long`，两道范围检查都在里面；IEEE
      // 分支直接 `reinterpret`，没有任何检查。于是同一份 JSONL 只差一个
      // `--float-mode ieee` 就从「拒收」变成「静默写 `7f80 0000`」：
      //   `{"F":1e40}` 进 `COMP-1` → exit 0，记录里是 +Infinity；
      //   `{"F":1e-50}` → exit 0，4 个字节全 0。
      // SCOPE 把 COMP-1 的越界行为定成 `overflows COMP-1`，而 README 又专门
      // 提醒 GnuCOBOL 数据要加 `--float-mode ieee` —— 两条最容易被同时读到的
      // 说明在这条路径上互相矛盾。
      //
      // 只拦**塌陷**（有限值 → 非有限、非零 → 零）：普通舍入（0.1 →
      // 0.100000001）是 IEEE 的常态，不能当错误；`FloatRaw` 旁路承载的是
      // 原始位模式，也不受影响（它在更上游直接写字节）。
      if !double_precision {
        let f = Float::from_double(d)
        let back = f.to_double()
        let d_finite = !d.is_nan() && d != 1.0 / 0.0 && d != -1.0 / 0.0
        if d_finite && (back == 1.0 / 0.0 || back == -1.0 / 0.0) {
          return Err(
            InvalidNumeric(
              offset, "value overflows COMP-1 (|v| > 3.4028235e38 is not representable in IEEE binary32)",
            ),
          )
        }
        if d != 0.0 && back == 0.0 {
          return Err(
            InvalidNumeric(
              offset, "value is smaller than the smallest IEEE binary32 magnitude (2^-149)",
            ),
          )
        }
      }
      let raw : UInt64 = if double_precision {
        d.reinterpret_as_uint64()
      } else {
        let bits : UInt32 = Float::from_double(d).reinterpret_as_uint()
        bits.to_uint64()
      }
      for i = 0; i < want; i = i + 1 {
        let shift = (want - 1 - i) * 8
        let byte_val = ((raw >> shift) & 0xFFUL).to_int()
        w.set(offset + i, byte_val)
      }
      Ok(())
    }
  }
}

///|
/// 是否主视图字段：自身未声明 REDEFINES。目标字段虽然也拿到非零
/// `redefine_group`（与视图共享 id），但它是字节的原主，仍是主视图。
fn field_is_primary(field : FieldLayout) -> Bool {
  !field.is_redefining
}

///|
/// 主视图字段覆盖区间的上界（最后一个主视图字段的结束偏移）。
///
/// 这是「中部空洞」与「尾部空洞」的分界线：`[0, primary_end)` 里未被主视图
/// 覆盖的字节是中部空洞，`[primary_end, byte_length)` 是尾部空洞。两个集合
/// 必须**互不重叠**——否则同一段字节会被两条旁路各回填一次（CB-15）。
fn primary_end_offset(layout : RecordLayout) -> Int32 {
  let mut end = 0
  for field in layout.fields {
    if field_is_primary(field) {
      let e = field.offset + field.total_length
      if e > end {
        end = e
      }
    }
  }
  end
}

///|
/// 该字段在这次编码中**是否真的会写入字节**（CB-16）。
///
/// 主视图字段总是写（缺值时写默认值 0 / 空格）；重定义视图只有在 `values`
/// 里给了**非 Null** 的值时才写 —— `encode_field` 对
/// `is_redefining && v is Null` 直接 `return Ok(())`，什么都不写。
///
/// 空洞判定必须用这个函数，而不能只看「有没有字段覆盖这段字节」：
/// 「名义覆盖、实际不写」的视图若算作已覆盖，它独占的那段字节既不进空洞
/// （不发旁路键）、也不会被任何字段写入，静默变成 Writer 初始的 `0x40`；
/// 反之若把「确实会写」的视图算作空洞，回填的原始字节会覆盖它刚写好的值，
/// `decode → 编辑视图 → encode` 的编辑被静默丢弃。
///
/// `values == None` 表示「还不知道视图会不会解出」：按最宽口径假设**不写**，
/// 这样算出的空洞是超集，供 decode 决定是否附带原始字节（多附加无害）。
fn field_will_write(
  field : FieldLayout,
  values : Map[String, CellValue]?,
  exact_paths : Map[String, Bool],
) -> Bool {
  if !field.is_redefining {
    return true
  }
  let v = match values {
    None => return false
    // 与 encode_field 同一个取值函数（C4）：空洞判定说「不写」而编码器说
    // 「写」是 CB-16 那一类两条路径结论矛盾的根源，取值口径必须同源。
    Some(m) =>
      match field_value(field, m, exact_paths) {
        Some(x) => x
        None => return false
      }
  }
  match v {
    Null => false
    // A2 的镜像（2026-11-15 审计）：数值类字段上的空串 = 「没有值」，
    // encode_field 对重定义视图直接跳过写入（与 null 的视图语义一致）。
    // 这里必须镜像那条跳过分支，否则空洞判定把「跳过不写」的视图当
    // 「已写」，decode 带出的 __tail_hex / __tail_gap 快照被静默丢弃、
    // 洞里的字节落回 0x40 —— 同一输入的 null 却会回填，"" 与 null 的
    // 字节结果不一致（A2："" 等价于 null 或缺键）。文本 / NATIONAL /
    // 编辑型的 "" 是合法的「若干空格」，仍算会写。
    Text(s) if s.length() == 0 =>
      match field.pic.category {
        Numeric => false
        _ => true
      }
    _ => true
  }
}

///|
/// 手工未展开 OCCURS 的单个元素取值。与 encode_record 共用同一套优先级：
/// 显式下标键优先；裸路径/裸名只后备第一个元素。
fn occurs_element_values(
  field : FieldLayout,
  k : Int32,
  values : Map[String, CellValue],
  exact_paths : Map[String, Bool],
) -> Map[String, CellValue] {
  let key = "\{field.path}(\{k})"
  let scoped : Map[String, CellValue] = Map([])
  match values.get(key) {
    Some(v) => scoped[key] = v
    None =>
      if k == 1 {
        // 第一个元素的后备与 parser 展开的叶子同源（C4 的 `field_value`），
        // 不再另写一份 path → name 的查找。
        match field_value(field, values, exact_paths) {
          Some(v) => scoped[key] = v
          None => ()
        }
      }
  }
  scoped
}

///|
/// 收集「会真正写入」的字段区间，按起点升序。
fn written_intervals(
  layout : RecordLayout,
  values : Map[String, CellValue]?,
) -> Array[(Int32, Int32)] {
  let ivs : Array[(Int32, Int32)] = []
  let exact_paths = layout_exact_paths(layout)
  for f in layout.fields {
    // 公开 API 允许手工构造未展开的 OCCURS。视图的每个元素可以分别
    // 为 Null / "" / 有值，不能用一个裸路径查询代表整个字段：否则显式
    // 下标编辑会被原始快照覆盖，或裸路径的第一个元素让后续 Null 元素
    // 丢掉尾部快照。逐元素构造与 encode_record 相同的 scoped values。
    if f.occurs > 1 {
      let mut k = 1
      while k <= f.occurs {
        let key = "\{f.path}(\{k})"
        let elem : FieldLayout = {
          ..f,
          path: key,
          offset: f.offset + (k - 1) * f.byte_length,
          occurs: 1,
          total_length: f.byte_length,
        }
        let scoped = match values {
          Some(m) => Some(occurs_element_values(f, k, m, exact_paths))
          None => None
        }
        if field_will_write(elem, scoped, exact_paths) {
          ivs.push((elem.offset, elem.offset + elem.total_length))
        }
        k = k + 1
      }
    } else if field_will_write(f, values, exact_paths) {
      ivs.push((f.offset, f.offset + f.total_length))
    }
  }
  ivs.sort_by(fn(x, y) { x.0 - y.0 })
  ivs
}

///|
/// 在 `[from, to)` 中求未被 `ivs` 覆盖的区间（即空洞）。
///
/// `ivs` 必须按起点升序；区间可以互相重叠或包含，合并时取最大右端。
fn complement_gaps(
  ivs : Array[(Int32, Int32)],
  from : Int32,
  to : Int32,
) -> Array[(Int32, Int32)] {
  let gaps : Array[(Int32, Int32)] = []
  let mut cur = from
  for (s, e) in ivs {
    let s0 = if s < from { from } else { s }
    let e0 = if e > to { to } else { e }
    // 与 [from,to) 无交集
    if e0 <= from || s0 >= to {
      continue
    }
    if s0 > cur {
      gaps.push((cur, s0))
    }
    if e0 > cur {
      cur = e0
    }
  }
  if cur < to {
    gaps.push((cur, to))
  }
  gaps
}

///|
/// **每条记录都成立**的布局事实 —— 算一次，别在记录循环里重算。
///
/// ## 为什么需要这个结构（2026-12-03 性能轮）
///
/// 三条入口（`decode_record_impl` / `encode_record` / `roundtrip_check`）此前
/// 对**每一条记录**都做同一批只依赖 `layout` 的工作：
///
///   · `check_layout_encode_bounds(layout)`：遍历全部叶子 + 每条算一次
///     `pic_write_width`（一次 O(字段数) 的遍历，结果恒定）；
///   · `primary_tail_gaps(layout, None)` 与 `filler_gaps(layout, None)`：
///     各走一遍 `written_intervals`（遍历 + **排序**）再 `complement_gaps`
///     —— 同样只依赖布局，结果恒定。
///
/// 实测（`wide.cpy`，70 叶子，5000 条记录）：这两项合计占了 `decode` 的
/// 三成以上，而且全是在算**同一份答案**。这是本项目「同一语义两处实现」
/// 缺陷家族的第三种形态：不是两处**写**了两遍，而是一处**算了 N 遍**。
///
/// 语义零变化：字段就是那三个函数的返回值，只是从「每条记录算一次」变成
/// 「每次批量调用算一次」。单记录入口仍然自己算一遍（行为逐字节相同），
/// 批量入口把算好的那份传下去。
priv struct LayoutFacts {
  /// `check_layout_encode_bounds` 的结果（`None` = 布局合法）
  bounds_error : DecodeError?
  /// `primary_tail_gaps(layout, None)` 的总字节数
  static_tail_bytes : Int32
  /// `filler_gaps(layout, None)` 的总字节数
  static_filler_bytes : Int32
}

///|
/// 算一次布局事实。
fn layout_facts(layout : RecordLayout) -> LayoutFacts {
  {
    bounds_error: check_layout_encode_bounds(layout),
    static_tail_bytes: intervals_total(primary_tail_gaps(layout, None)),
    static_filler_bytes: intervals_total(filler_gaps(layout, None)),
  }
}

///|
/// 布局上是否**可能**存在空洞（与行值无关的最宽口径）。
///
/// 就是 `decode_record_impl` 那条判据的被减数：只有它为真，decode 才需要
/// 把整条原始记录挂到 `__record_bytes` 上。没有洞的布局（绝大多数）永远
/// 不需要那份拷贝 —— 旧实现为此每条记录都重算一遍空洞。
fn LayoutFacts::has_static_gaps(self : LayoutFacts) -> Bool {
  self.static_tail_bytes + self.static_filler_bytes > 0
}

///|
/// **每个空洞字节由谁负责** —— 单一权威实现（CB-21-1，2026-11-29 审计）。
///
/// ## 为什么需要它
///
/// 「这段空洞有没有字节来源」这个问题此前被问了三次，三次用了不同信息源：
///
///   A. `unaddressed_gap_bytes` + `has_any_carrier`：只看「键在不在」；
///   B. 长度守卫：判的是「比**布局**短」，不是「比**仍需回填的字节**短」；
///   C. `restore` 闭包：超界位置静默不写，落回 Writer 初值 `0x40`。
///
/// 三条各自为政，于是出现两个方向都错的状态：无关的空洞被长度守卫误挡，
/// 真正的缺口被存在性判据放过（`exit 0` 静默写 `0x40`）。判据不同源时，
/// **哪个先跑**决定了行为，而不是**哪个对** —— CB-16 的同族土壤。
///
/// ## 语义
///
/// 逐区间回答归属，按「空洞区间」聚合输出三段互不重叠的结论：
///
/// - `gaps`：**仍然存在**的空洞（没有任何字段值会写这一字节）
/// - `carried`：其中**有字节载体覆盖**的区间（回填只会写这些位置）
/// - `open_gaps`：其中**没有载体覆盖**的区间（`missing` 个字节）
///
/// 三处判断全部从这一份报告派生，不再各问各的：
///
/// | 用途 | 改前 | 改后 |
/// |---|---|---|
/// | 缺载体报错 | `has_any_carrier`（存在性） | `report.missing > 0` |
/// | 长度守卫 | `bs.length() < layout.byte_length` | 载体必须覆盖 `report.carried` |
/// | 回填 | `if src < bs.length()`（静默跳过） | 只回填 `report.carried`，越界不可能 |
pub(all) struct GapCarrierReport {
  /// 仍然存在的空洞（没有任何字段值写这些字节）
  gaps : Array[(Int32, Int32)]
  /// 其中**有字节载体覆盖**的区间 —— 回填只会写这些位置
  carried : Array[(Int32, Int32)]
  /// 其中**没有载体**的区间 —— 这些字节无来源，必须报错
  open_gaps : Array[(Int32, Int32)]
  /// `open_gaps` 的字节总数（= 无处可取的字节数）
  missing : Int32
}

///|
/// 计算空洞的归属报告。**唯一权威**：缺载体判定、载体长度守卫、回填选择
/// 三处都必须调它（CB-21-1）。
///
/// 「有载体覆盖」的定义按载体类型分别取：
///
/// - `__record_bytes`（内存路径，整条记录）：覆盖 `[0, len)`，
///   即只有 `pos < bs.length()` 的洞字节有来源；
/// - `__tail_hex` / `__filler_hex`（JSONL 路径）：由配套几何
///   （`__tail_gap` / `__filler_gap`）给出精确区间；没有几何时按**旧 JSONL**
///   的长度匹配语义处理（长度恰好等于当前空洞 = 全覆盖；等于超集长度 =
///   按超集起点摊开），这一段保持 B1 之前的兼容性行为不变；
/// - 两者都没有：`open_gaps` 非空 → 调用方报错。
///
/// 载体之间的互斥（`__record_bytes` 不能和 `__*_hex` 同时出现）与几何合法性
/// 校验仍然在 `encode_record` 里做 —— 那是**输入合法性**，不是归属问题，
/// 保留在原处有独立的报错文案（C10 / B1 的既有判据，不能合并掉）。
fn gap_carrier_report(
  layout : RecordLayout,
  values : Map[String, CellValue],
) -> GapCarrierReport {
  // 「仍然存在的空洞」= 两个集合的并集（尾部 + 中部）。它们互不重叠
  // （`filler_gaps` 上界是主视图结束偏移，`primary_tail_gaps` 下界是它）。
  let tail = primary_tail_gaps(layout, Some(values))
  let filler = filler_gaps(layout, Some(values))
  let all : Array[(Int32, Int32)] = []
  for iv in tail {
    all.push(iv)
  }
  for iv in filler {
    all.push(iv)
  }
  // **按区间算，不按字节**（2026-12-03 性能轮）：`carried` / `open_gaps` 就是
  // `gaps` 与载体区间的交 / 差。旧实现逐字节调 `gap_has`，代价是
  // `洞字节数 × 载体区间数`，而且每次 `gap_has` 都是一次线性扫。
  let gaps = intervals_normalize(all)
  let covered = intervals_normalize(
    carrier_covered_positions(layout, values, tail, filler),
  )
  let carried = intervals_intersect(gaps, covered)
  let open = intervals_subtract(gaps, covered)
  { gaps, carried, open_gaps: open, missing: intervals_total(open), }
}

///|
/// 区间集规范化：丢弃空区间、按起点排序、合并重叠或首尾相接的区间。
///
/// 输出满足 `complement_gaps` 的形状（升序、互不相交、极大），这样后面所有
/// 区间运算都能用单调双指针而不是逐字节扫描。
fn intervals_normalize(ivs : Array[(Int32, Int32)]) -> Array[(Int32, Int32)] {
  let sorted : Array[(Int32, Int32)] = []
  for (s, e) in ivs {
    if e > s {
      sorted.push((s, e))
    }
  }
  sorted.sort_by(fn(x, y) { if x.0 != y.0 { x.0 - y.0 } else { x.1 - y.1 } })
  let out : Array[(Int32, Int32)] = []
  for (s, e) in sorted {
    let mut merged = false
    if out.length() > 0 {
      let (ls, le) = out[out.length() - 1]
      if s <= le {
        if e > le {
          out[out.length() - 1] = (ls, e)
        }
        merged = true
      }
    }
    if !merged {
      out.push((s, e))
    }
  }
  out
}

///|
/// 两个规范化区间集的交集（输出仍是规范形）。
fn intervals_intersect(
  a : Array[(Int32, Int32)],
  b : Array[(Int32, Int32)],
) -> Array[(Int32, Int32)] {
  let out : Array[(Int32, Int32)] = []
  let mut i = 0
  let mut j = 0
  while i < a.length() && j < b.length() {
    let (as_, ae) = a[i]
    let (bs, be) = b[j]
    let s = if as_ > bs { as_ } else { bs }
    let e = if ae < be { ae } else { be }
    if s < e {
      out.push((s, e))
    }
    if ae <= be {
      i = i + 1
    } else {
      j = j + 1
    }
  }
  out
}

///|
/// 集合差 `a \ b`（两个输入都必须是规范形；输出仍是规范形）。
fn intervals_subtract(
  a : Array[(Int32, Int32)],
  b : Array[(Int32, Int32)],
) -> Array[(Int32, Int32)] {
  let out : Array[(Int32, Int32)] = []
  // 单调游标：`b` 已升序且互不相交，所以「已经结束于 cur 之前的 b 段」对
  // 后面所有 `a` 段都不再有意义，`j` 只前进不回退 —— 单趟 O(|a| + |b|)。
  // 首版对每个 `a` 段都从头扫 `b`，在「几百个 FILLER 洞」的布局上是
  // O(|a| × |b|)，把上一步刚省下的时间又还了回去。
  let mut j = 0
  for (as_, ae) in a {
    let mut cur = as_
    while j < b.length() && b[j].1 <= cur {
      j = j + 1
    }
    let mut k = j
    while k < b.length() {
      let (bs, be) = b[k]
      if bs >= ae {
        break
      }
      if bs > cur {
        out.push((cur, bs))
      }
      if be > cur {
        cur = be
      }
      if cur >= ae {
        break
      }
      k = k + 1
    }
    if cur < ae {
      out.push((cur, ae))
    }
  }
  out
}

///|
/// 区间集的字节总数。
fn intervals_total(ivs : Array[(Int32, Int32)]) -> Int32 {
  let mut n = 0
  for (s, e) in ivs {
    n = n + (e - s)
  }
  n
}

///|
/// 空洞字节里**有载体覆盖**的那些位置（左闭右开区间数组）。
///
/// 由 `gap_carrier_report` 独占调用 —— 别的路径不要再自己算一遍
/// （那正是 CB-21-1 的病根）。
fn carrier_covered_positions(
  layout : RecordLayout,
  values : Map[String, CellValue],
  tail : Array[(Int32, Int32)],
  filler : Array[(Int32, Int32)],
) -> Array[(Int32, Int32)] {
  let out : Array[(Int32, Int32)] = []
  // 内存路径：整条记录，按绝对偏移覆盖 [0, min(len, byte_length))
  match values.get("__record_bytes") {
    Some(Bytes(bs)) => {
      let hi = if bs.length() < layout.byte_length {
        bs.length()
      } else {
        layout.byte_length
      }
      if hi > 0 {
        out.push((0, hi))
      }
      return out
    }
    _ => ()
  }
  // JSONL 路径：几何精确映射，旧格式按长度匹配（B1 之前的行为）
  append_jsonl_carrier(out, values, "__tail_hex", "__tail_gap", tail)
  append_jsonl_carrier(out, values, "__filler_hex", "__filler_gap", filler)
  out
}

///|
/// JSONL 载体在某个洞集合上的覆盖区间。
fn append_jsonl_carrier(
  out : Array[(Int32, Int32)],
  values : Map[String, CellValue],
  hex_key : String,
  gap_key : String,
  superset : Array[(Int32, Int32)],
) -> Unit {
  let bs = match values.get(hex_key) {
    Some(Bytes(b)) => b
    _ => return
  }
  if superset.length() == 0 {
    // 这类洞不存在；无论给多少字节都没有位置可写
    return
  }
  let spec = match values.get(gap_key) {
    Some(Text(s)) =>
      match gap_spec_ranges(s) {
        Some(r) => Some(r)
        None => None
      }
    _ => None
  }
  match spec {
    Some(ranges) => {
      // 带几何：字节精确落在这些区间上（字节数与区间总数不等时
      // `encode_record` 会报 CB-A2 的错，这里不替它兜）。
      for r in ranges {
        out.push(r)
      }
      // **几何比当前空洞短 = 已声明容忍**（C7，2026-11-17；CB-21-1 重新接线）：
      // 被几何省略、又没有值覆盖的那几字节，语义是「某个视图刚被置成 null，
      // 那一段本来就没有旧字节」，按未赋值存储写 0x40 —— 这是**声明过**的
      // 行为（API.md §6、`jsonl_tail_gap_declared_tolerance_test.mbt` 锁定）。
      // 所以那几字节要有归属：不是 `Missing`，而是「调用方已声明的未赋值」。
      // 用一条**单独的**归属区间表达，避免它与「压根没给载体」混成一个结论
      // —— 后者必须报错（CB-20-3），前者必须写 0x40。
      for iv in superset {
        out.push(iv)
      }
    }
    _ =>
      // 旧 JSONL（无几何）：与 B1 之前逐字一致的长度匹配 ——
      // 长度恰好等于当前洞集 → 顺序摊开；等于超集长度 → 按超集起点摊开；
      // 其它长度既没有归属也不报错（由 `encode_record` 报 CB-A2）。
      // 这里只能给「洞集本身」，因为归属是**位置**问题，而旧格式不携带位置。
      if bs.length() == intervals_total(superset) {
        for r in superset {
          out.push(r)
        }
      } else {
        ()
      }
  }
}

///|
/// 计算布局的「尾部空洞」：`[主视图结束偏移, byte_length)` 中**没有字段
/// 写入**的字节 —— 典型形态是重定义视图比主视图长、且该视图解不出。
///
/// 与 `layout_tail_gap_bytes`（output 层）同一套区间逻辑。
fn primary_tail_gaps(
  layout : RecordLayout,
  values : Map[String, CellValue]?,
) -> Array[(Int32, Int32)] {
  let mut primary_end = 0
  let mut has_primary = false
  for field in layout.fields {
    if field_is_primary(field) {
      let e = field.offset + field.total_length
      if !has_primary || e > primary_end {
        primary_end = e
      }
      has_primary = true
    }
  }
  if !has_primary || primary_end >= layout.byte_length {
    return []
  }
  complement_gaps(
    written_intervals(layout, values),
    primary_end,
    layout.byte_length,
  )
}

///|
/// 计算布局的「中部空洞」：`[0, 主视图结束偏移)` 中**没有字段写入**的字节
/// —— 典型形态是 `01 R. 05 A PIC X(2). 05 FILLER PIC X(2). 05 B PIC X(2).`
/// 里 FILLER 占据的 2..4。FILLER 不进 layout.fields（布局层契约），这段
/// 字节在 decode 结果里没有任何字段承载，encode 只能落 Writer 初始的 0x40，
/// 原始字节被静默替换（P1-2）。
///
/// 三条约束（每条都对应一次实测缺陷）：
///
/// 1. **值为 Null 的视图不算「覆盖」**（CB-16，见 `field_will_write`）。
///    它什么都不写，若算作覆盖，视图独占的那段字节既不发旁路键、也不回填，
///    静默变成 `0x40`，而 verify 报 byte mismatch —— 两条路径结论矛盾。
/// 2. **值为非 Null 的视图必须算「覆盖」**，否则回填会把视图刚写好的值
///    覆盖回原始字节，`decode → 编辑视图 → encode` 的编辑被静默丢弃。
/// 3. **上界是主视图结束偏移，不是 `byte_length`**（CB-15）。超出主视图的
///    部分属于尾部空洞，两条旁路各自按顺序游标取字节，重叠会让同一段字节
///    被消费两次。
fn filler_gaps(
  layout : RecordLayout,
  values : Map[String, CellValue]?,
) -> Array[(Int32, Int32)] {
  // **无主视图字段时上界回退到 byte_length**（NEW-1，2026-11-04 审计）。
  //
  // 全 FILLER 布局（`01 R. 05 FILLER PIC X(2). 05 FILLER PIC X(2).`）的
  // `layout.fields` 为空（FILLER 不进 leaves，布局层契约），于是
  // `primary_end_offset` 返回 0，中部空洞集为空、`__filler_hex` 永远不被
  // 消费：decode 输出 `{}`（字节无任何载体）、encode 写全 0x40，连手工
  // 补上 `{"__filler_hex":"f1f2f3f4"}` 都不生效。verify 能报 mismatch，
  // 但 JSONL 工作流**无解**——这与 FIDELITY §3「FILLER 区由 __filler_hex
  // 承载」的承诺直接冲突（CB-11 只修了「有其它字段」的形态）。
  //
  // 回退到 `byte_length` 时，尾部空洞的上界 `byte_length - primary_end`
  // 自然收缩为 0（见 `primary_tail_gaps`），两个集合仍然互不重叠，
  // CB-15 的不重叠约束不受影响。
  let end = if layout.fields.length() == 0 {
    layout.byte_length
  } else {
    primary_end_offset(layout)
  }
  complement_gaps(written_intervals(layout, values), 0, end)
}

///|
/// 带几何的 FILLER 快照不能把静态空洞与几何一起截断。合法编辑只会通过
/// Null 视图暴露新空洞；其它当前空洞位置都必须由 spec 携带原始字节。
///
/// 判据按**区间**表达（2026-12-03 性能轮）：`current \ spec` 必须整体落在
/// 「重定义视图的跨度」之内。旧实现逐字节调 `gap_has(spec, p)` +
/// `filler_gap_may_be_newly_exposed`（后者本身是 O(字段数)），于是每条记录
/// 的代价是 `洞字节 × (区间数 + 字段数)`。
fn filler_snapshot_complete(
  layout : RecordLayout,
  spec : Array[(Int32, Int32)],
  current : Array[(Int32, Int32)],
) -> Bool {
  let uncovered = intervals_subtract(
    intervals_normalize(current),
    intervals_normalize(spec),
  )
  if uncovered.length() == 0 {
    return true
  }
  let exposed = redefining_spans(layout)
  intervals_subtract(uncovered, exposed).length() == 0
}

///|
/// 该记录里所有**重定义视图**占用的字节区间（规范形）。
///
/// 「视图被编辑成 Null 而新暴露出来的洞」只可能出现在这些区间里 ——
/// decode 时视图写下字节，视图不写之后那几字节就没有来源了。静态 FILLER 区
/// 不属于这个集合，快照漏掉它必须报错。
fn redefining_spans(layout : RecordLayout) -> Array[(Int32, Int32)] {
  let ivs : Array[(Int32, Int32)] = []
  for field in layout.fields {
    if field.is_redefining {
      let s = field.offset
      let e = s + field.total_length
      if e > s {
        ivs.push((s, e))
      }
    }
  }
  intervals_normalize(ivs)
}

///|
/// 把「全视图不写」时的超集空洞快照按**绝对位置**回填，只写那些在当前
/// 空洞集里仍然存在的字节。
///
/// 这是编辑 REDEFINES 视图时的兼容路径：decode 写出的 `__tail_hex` /
/// `__filler_hex` 是当时空洞的字节序列；用户把某个视图从 Null 改成有值后，
/// 空洞收缩，快照里对应位置的字节应当被丢弃（编辑优先），而不是让整条
/// 记录失败。长度必须等于超集空洞总数（由调用方校验），否则仍按损坏报错。
///
/// **按区间回填**（2026-12-03 性能轮）：字节仍然逐个写（那是产物本身），
/// 但「这个位置还在不在当前洞集里」不再逐字节线性查。
fn restore_from_superset(
  w : Writer,
  sup_gaps : Array[(Int32, Int32)],
  cur_gaps : Array[(Int32, Int32)],
  bs : Bytes,
) -> DecodeError? {
  restore_overlaps(w, sup_gaps, cur_gaps, bs)
}

///|
/// 按 `spec` 的顺序消费 `bs` 的字节，只写落在 `cur` 里的位置。
///
/// `spec` 必须是规范形（升序不相交），`bs.length()` 等于 `spec` 的总字节数
/// （调用方已校验）。`cur` 可以是任意区间集，内部规范化。
///
/// `restore_at_gaps` 与 `restore_from_superset` 只差「谁提供位置」：前者用
/// 调用方声明的几何，后者用「全视图不写」时的超集。回填动作本身必须**只有
/// 这一份实现** —— 两条路径各写一遍正是 CB-21-1 之前的状态。
fn restore_overlaps(
  w : Writer,
  spec : Array[(Int32, Int32)],
  cur : Array[(Int32, Int32)],
  bs : Bytes,
) -> DecodeError? {
  let cur_n = intervals_normalize(cur)
  let mut idx = 0
  for (s, e) in spec {
    // **区间必须整段落在记录内**（第十二轮评审 E1）：几何来自调用方时，
    // `gaps_within` 只证明它落在某个空洞超集里；若超集是用旧布局/静态上界
    // 算的，这里就会往记录末尾之外写 —— `Writer::set` 的 Array::set 越界是
    // wasm trap，不是 DecodeError。守卫放在唯一的回填实现上，所有入口共享。
    if s < 0 || e < s || e > w.length() {
      return Some(
        InvalidBypass(
          "gap interval [\{s},\{e}) is outside the record's [0,\{w.length()}) byte range: a hole snapshot may never write past the record end",
        ),
      )
    }
    // 只走与该区间相交的 cur 段：`cur_n` 升序，`ci` 单调前进。
    let mut k = 0
    while k < cur_n.length() && cur_n[k].1 <= s {
      k = k + 1
    }
    while k < cur_n.length() {
      let (cs, ce) = cur_n[k]
      if cs >= e {
        break
      }
      let lo = if cs > s { cs } else { s }
      let hi = if ce < e { ce } else { e }
      let base = idx + (lo - s)
      let mut p = lo
      while p < hi {
        let src = base + (p - lo)
        if src >= 0 && src < bs.length() {
          w.set(p, bs[src].to_int())
        }
        p = p + 1
      }
      k = k + 1
    }
    idx = idx + (e - s)
  }
  None
}

///|
/// 非负十进制串 → Int32（只服务空洞几何的规范串，不接符号/指数）。
fn parse_gap_offset(text : String) -> Int32? {
  let cs = text.to_array()
  if cs.length() == 0 {
    return None
  }
  let mut v = 0
  for c in cs {
    if c < '0' || c > '9' {
      return None
    }
    let digit = c.to_int() - '0'.to_int()
    if v > 214748364 || (v == 214748364 && digit > 7) {
      return None
    }
    v = v * 10 + digit
  }
  Some(v)
}

///|
/// 空洞几何的规范串（`"6:10;4:6"`，由 `parse_jsonl_row` 从 `__tail_gap` /
/// `__filler_gap` 数组校验后生成）→ 区间数组。格式不符返回 `None`。
fn gap_spec_ranges(spec : String) -> Array[(Int32, Int32)]? {
  let out : Array[(Int32, Int32)] = []
  // 空规格 = 显式「没有空洞」（CB-20-3，2026-11-28）：jsonl 端把 `[]` 规范
  // 成空串，encode 端必须接受它 —— 否则调用方没有语法可以声明「这段确实
  // 没有快照，就让它成为未赋值存储 0x40」。空数组被当成 malformed 会让
  // 那条显式路径不可达。
  if spec.trim_space().length() == 0 {
    return Some(out)
  }
  for part in spec.split(";") {
    match part.to_string().split_once(":") {
      None => return None
      Some((a, b)) =>
        match
          (parse_gap_offset(a.to_string()), parse_gap_offset(b.to_string())) {
          (Some(s), Some(e)) => out.push((s, e))
          _ => return None
        }
    }
  }
  Some(out)
}

///|
/// 区间数组 → `"3:4;5:6"`（`gap_spec_ranges` 的逆；诊断文案用）。
fn gap_ranges_to_spec(spec : Array[(Int32, Int32)]) -> String {
  let parts : Array[String] = []
  for (s, e) in spec {
    parts.push("\{s}:\{e}")
  }
  if parts.length() == 0 {
    "(none)"
  } else {
    parts.join(";")
  }
}

///|
/// `spec` 里每个区间是否都完整落在 `sup`（「全视图不写」时的超集空洞）内。
///
/// 几何旁路只允许回填**尾部/中部空洞超集**里的字节：手写一个落在主视图区
/// 的区间（如 `[[0,4]]`）就是在往字段值上写原始字节，必须拒绝。
fn gaps_within(
  spec : Array[(Int32, Int32)],
  sup : Array[(Int32, Int32)],
) -> Bool {
  for (s, e) in spec {
    let mut ok = false
    for (ss, se) in sup {
      if s >= ss && e <= se {
        ok = true
      }
    }
    if !ok {
      return false
    }
  }
  true
}

///|
/// 按**绝对位置**回填空洞快照（B1，2026-11-12 遗留项）：只有该位置此刻仍是
/// 空洞时才写，已被字段值覆盖的位置把对应字节**丢弃**（编辑优先）。
///
/// 这是 `restore`（按空洞顺序消费字节）与 `restore_from_superset`（按超集
/// 起点摊开）之外的第三条路：几何由渲染端一起带出，位置不再靠猜。
/// `bs` 长度已由调用方校验为各区间总长。
fn restore_at_gaps(
  w : Writer,
  spec : Array[(Int32, Int32)],
  cur : Array[(Int32, Int32)],
  bs : Bytes,
) -> DecodeError? {
  restore_overlaps(w, spec, cur, bs)
}

///|
/// 区间数组是否升序且互不相交。
///
/// `complement_gaps` 产出的恒为**极大不相交**区间（升序、互不重叠），所以
/// 非规范的几何只可能来自损坏或手写。重叠区间尤其危险：`gap_total` 会把
/// 同一段字节数两遍，`__tail_hex` / `__filler_hex` 的字节被错位消费，
/// 而剩下的真实空洞被静默填成 0x40（2026-11-13 审计）。
fn gap_spec_canonical(spec : Array[(Int32, Int32)]) -> Bool {
  let mut prev_end = -1
  for (s, e) in spec {
    if s < prev_end {
      return false
    }
    prev_end = e
  }
  true
}

///|
/// 几何是否**极大**：相邻区间不得首尾相接。
///
/// `complement_gaps` 产出的恒为极大不相交区间，所以 `[[6,7],[7,10]]` 这种
/// 「拆开的连续区间」不可能是 decode 的输出（2026-11-15 审计）。它与
/// `[[6,10]]` 语义等价，接受它不会丢字节，但拒绝它能保住「几何 = decode
/// 输出形状」这条可判定的性质，代价是手写方要合并一下区间。
fn gap_spec_maximal(spec : Array[(Int32, Int32)]) -> Bool {
  let mut prev_end = -1
  let mut first = true
  for (s, e) in spec {
    if !first && s <= prev_end {
      return false
    }
    prev_end = e
    first = false
  }
  true
}

///|
/// 尾部几何是否**恰好等于当前空洞集**（CB-45，2026-12-03 第四十三轮审计）。
///
/// 这条是「恰好一个后缀区间」判据的补充，不是替代。原判据的前提
/// 「decode 的尾部空洞恒为单个后缀区间」是**错的**：当 `OCCURS` 写在
/// REDEFINES 项**自身**上时（parser 接受，见
/// `field_will_write_mirror_wbtest.mbt`），视图的第 k 个元素覆盖
/// `[target + (k-1)*elem, ...)`，元素之间留下主视图没覆盖的缝隙 ——
///
///     05 M PIC X(1) OCCURS 2 TIMES.
///     05 V REDEFINES M OCCURS 3 TIMES.
///        10 A PIC X(1).
///        10 B PIC 9(1).
///
/// 6 字节记录的尾部空洞就是 `[[3,4],[5,6]]`，**两个**区间。旧判据把
/// decode 自己的输出判成非法，`decode → JSONL → encode` 在 parser 接受的
/// copybook 上直接不可用（encode exit 1），而 `verify` 报 OK。
///
/// 判据只放行**与当前空洞集逐段相等**的几何。这与 B3 的结论不冲突：
/// B3 要拦的是「几何漏掉当前空洞里的某个字节」（`[[6,7],[8,10]]` 漏掉 7，
/// restore 时被静默填成 0x40）。相等时每个空洞字节都有载体，漏不掉。
///
/// 为什么不做「几何 ⊆ 当前空洞」这种更宽松的判据：`jsonl_tail_gap_declared_tolerance_test`
/// （C7）已经声明「几何比当前空洞短 = 某个视图刚被置 Null」，那条路径要
/// 保留（单区间形态由 `tail_spec_reaches_record_end` 放行）。但同一个缺口
/// 在**多区间**形态下正是 B3 要拒的中洞攻击 —— 两条判据在可见信息里同形，
/// 所以只放行与 decode 输出逐段相等的那一种。
fn tail_spec_equals_current(
  spec : Array[(Int32, Int32)],
  current : Array[(Int32, Int32)],
) -> Bool {
  if spec.length() != current.length() {
    return false
  }
  for i = 0; i < spec.length(); i = i + 1 {
    if spec[i] != current[i] {
      return false
    }
  }
  true
}

///|
/// 尾部空洞的**单区间**形态：`[max(写者结束), byte_length)`。
///
/// 这是绝大多数布局的形态，也是 B1 的合法编辑（尾部收缩 / 前缀扩张）能
/// 产出的形态。几何不满足它就继续走 `tail_spec_equals_current`（CB-45）。
///   - 不结束于记录末尾 ⇒ 把快照与几何一起截断后，剩下的空洞会被静默
///     填成 0x40，而 B1 之前这种形态是报 `__tail_hex must be exactly N`
///     的（2026-11-13 审计）；
///   - **多于一个区间** ⇒ 见 `tail_spec_equals_current`（2026-11-15 B3 审计
///     的原始理由成立，只是不再覆盖「与当前空洞集相等」这一种）。
fn tail_spec_reaches_record_end(
  spec : Array[(Int32, Int32)],
  byte_length : Int32,
) -> Bool {
  match spec.length() {
    // **空几何** = 显式「没有尾部空洞」（CB-20-3，2026-11-28）：调用方在
    // 声明「这段确实没有快照」，于是没有需要校验的后缀区间。
    // 没有这一支，那条显式路径不可达，「未赋值存储 0x40」就没有语法能表达。
    0 => true
    // 恰好一个区间且结束于记录末尾（见上：decode 的常见输出形状）。
    1 =>
      match spec[0] {
        (_, e) => e == byte_length
      }
    _ => false
  }
}

///|
/// 数值类字段**实际会写出的字节数**（与写入者同源，不是布局公式的副本）。
///
/// 用途只有一个：`check_layout_encode_bounds` 的第二条轴（2026-11-17-b 审计）。
/// 各写入者的宽度来源逐条对应：
///   - `encode_zoned`   → `field_storage_digits(pic)`，SIGN SEPARATE 再加 1；
///   - `encode_packed`  → `(field_storage_digits(pic) + 2) / 2`；
///   - `encode_binary`  → `comp_byte_width(field_storage_digits(pic))`；
///   - `encode_field` 的 National 分支 → `pic.digits * 2`。
/// 问题在于它们**都不看 `FieldLayout.byte_length`**，而 byte_length 是另一个
/// 独立的公开字段：手工布局把两者写成不一致时，唯一那道区间守卫（只看
/// byte_length）就放行了一次越界写。
///
/// 返回 `None` 的三类：
///   - 文本 / 编辑型：写入宽度恒等于 byte_length（`encode_text` 按 width 补
///     空格、超长报错），不存在这条轴；
///   - COMP-1 / COMP-2：`encode_float_bytes` 自己校验 `width != 4/8` 并报
///     带字段语义的错误，这里不抢它的通道；
///   - COMP 位数不在 1..18：`encode_binary` 报 `COMP supports at most 18 digits`。
///
/// 用 Int64 算宽度：`storage_digits` / `digits` 没有上界（`PicClause` 是
/// `pub(all)`），`digits * 2` 在 Int32 里会回绕成负数，那样守卫等于没有。
fn pic_write_width(pic : PicClause) -> Int64? {
  match pic.category {
    National => Some(pic.digits.to_int64() * 2L)
    Numeric =>
      match pic.usage {
        Display =>
          Some(
            field_storage_digits(pic).to_int64() +
            (if pic.sign_separate { 1L } else { 0L }),
          )
        Comp3 => Some((field_storage_digits(pic).to_int64() + 2L) / 2L)
        Comp =>
          match comp_byte_width(field_storage_digits(pic)) {
            0 => None
            w => Some(w.to_int64())
          }
        // COMP-5 的存储宽度与 COMP 同源。
        Comp5 =>
          match comp_byte_width(field_storage_digits(pic)) {
            0 => None
            w => Some(w.to_int64())
          }
        Comp1 | Comp2 => None
      }
    _ => None
  }
}

///|
/// 编码前的布局区间校验（C1，2026-11-17 审计）。
///
/// **为什么必须有这一道**：`RecordLayout` / `FieldLayout` 是 `pub(all)`，库用户
/// 可以手工构造 `offset` / `byte_length`，而 `compile_layout` 的溢出检查只覆盖
/// 它自己算出来的布局。写入侧的 `Writer::set` 是 `self.buf[offset] = …`，越界即
/// **panic**（数组赋值），不是 `DecodeError` —— 必须与读取侧 `slice_at` 的
/// `FieldOutOfBounds`（`b3d2e81` 已修）对称。
///
/// **两条轴，缺一条都不成立**（第二条是 2026-11-17-b 审计补的）：
///   1. `[offset, offset + byte_length)` / `[offset, offset + occurs*len)` 必须
///      落在记录内；
///   2. 数值类字段**按 PIC 算出的写入宽度**必须不超过 `byte_length`
///      （`pic_write_width`）。只查 ① 是不够的：`encode_zoned` / `encode_packed`
///      / `encode_binary` / National 分支的宽度来自 PIC，不看 byte_length，
///      于是 `{offset: 0, byte_length: 1, pic: 9(8) DISPLAY}` 通过 ① 之后
///      仍然越界写 —— 记录正好那么长时 panic，记录更长时**静默写脏后面的
///      字段**。这正是「上一轮的守卫只覆盖了一个轴」的镜像缺口。
///
/// **为什么入口一处就够（守卫唯一化）**：`Writer` 是 `priv`，唯一构造点是
/// `encode_record`（`Writer::new(layout.byte_length)`），而所有 `w.set` 只有两类
/// 来源：
///   1. `encode_field`：写 `[offset, offset + 写入宽度)`（手工 OCCURS 逐元素，
///      末元素上界由本函数的 ① 覆盖，写宽由 ② 覆盖）；
///   2. 空洞回填：空洞集来自 `filler_gaps` / `primary_tail_gaps`，两者都是
///      `complement_gaps(ivs, from, to)` 的输出，结果被钳在 `[from, to]`；
///      而 `to ≤ byte_length`、`from ≥ 0`（`primary_end` 按
///      `offset + total_length` 算，本函数已保证它 ≤ `byte_length`）。
/// 因此只要这道校验通过，本函数内每一次 `w.set` 的下标都落在 `[0, byte_length)`。
///
/// 返回 `Some(FieldOutOfBounds)` 表示该字段（或整条记录）不可能落在这条记录里。
fn check_layout_encode_bounds(layout : RecordLayout) -> DecodeError? {
  let rec_len = layout.byte_length.to_int64()
  if rec_len < 0L {
    return Some(FieldOutOfBounds(layout.name, 0, layout.byte_length))
  }
  for f in layout.fields {
    let start = f.offset.to_int64()
    // widening：`offset + byte_length` 在 Int32 里回绕会绕过比较
    // （与 decode 侧 `slice_at` 同一条教训）。
    let elem = f.byte_length.to_int64()
    if start < 0L || elem < 0L || start + elem > rec_len {
      return Some(FieldOutOfBounds(f.path, f.offset, f.byte_length))
    }
    // 第二条轴：数值写入者按 PIC 算宽度。它与 slot 不一致时，decode 也会
    // 拒绝同一布局；slot 更宽不能放行，否则两个方向接受的公开布局不同域。
    match pic_write_width(f.pic) {
      Some(w) =>
        if w != elem {
          return Some(FieldOutOfBounds(f.path, f.offset, f.byte_length))
        }
      None => ()
    }
    // total_length 是公开布局不变量 byte_length * occurs。只检查上界会让
    // 零/负跨度通过：写字段后，空洞判定却把同一区间重新交给原始快照。
    let span = f.total_length.to_int64()
    let expanded = f.occurs.to_int64() * elem
    if f.occurs < 1 || span != expanded || start + span > rec_len {
      return Some(FieldOutOfBounds(f.path, f.offset, f.total_length))
    }
  }
  None
}

///|
/// ODO 行的**多余元素键对账**（第十二轮评审 E4）。
///
/// `encode_record_with` 用按对象值重编译的 `actual_layout` 逐字段写出；静态
/// 布局按声明上界展开，因此 `R.ITEMS(3)` 这种「静态有、实际没有」的键不会
/// 被任何字段读到 —— 旧实现让值**静默消失**（exit 0）。这里把输入 map 的
/// 普通键与两套布局对账：只在静态布局里存在的键必须显式失败，并点名它落在
/// 哪个 ODO 项的运行期 count 之外。
///
/// 与「缺键」方向严格分开：缺元素按未赋值存储补空格是已文档化行为
/// （CB-20-3），不属于本函数管辖。
fn check_odo_surplus_keys(
  static_layout : RecordLayout,
  actual_layout : RecordLayout,
  values : Map[String, CellValue],
) -> DecodeError? {
  let actual_paths : Map[String, Bool] = Map([])
  for f in actual_layout.fields {
    actual_paths[f.path] = true
  }
  let static_paths : Map[String, Bool] = Map([])
  for f in static_layout.fields {
    static_paths[f.path] = true
  }
  // 计数错误已经由 `layout_with_odo_counts_from_values` 在上游报过；这里
  // 只做键对账，拿不到次数时不抢错误通道。
  let resolved = match odo_counts_from_values(static_layout, values) {
    Ok(r) => r
    Err(_) => return None
  }
  let pairs : Array[(String, String)] = []
  collect_odo_pairs(static_layout.source_specs, "", pairs)
  let declared_idx = build_declared_index(static_layout)
  for key in values.keys() {
    // 保留键（__tail_hex 等）由空洞逻辑自己处理。
    if key.length() >= 2 && key[0] == '_' && key[1] == '_' {
      continue
    }
    // 裸路径/裸名别名先解析到声明里的实际目标键（第一元素），再与运行期
    // 布局比对；否则 count=0 时 encode 会静默丢掉别名值（review25）。
    let declared = declared_index_target(declared_idx, key)
    let target = match declared {
      Some(pair) => pair.0
      None => key
    }
    if !static_paths.contains(key) && declared is None {
      continue
    }
    if actual_paths.contains(target) {
      continue
    }
    let lower = target.to_lower()
    let mut owner = ""
    let mut count = -1
    for (odo_path, _) in pairs {
      let prefix = odo_path.to_lower()
      if lower.has_prefix(prefix + ".") || lower.has_prefix(prefix + "(") {
        owner = odo_path
        count = match resolved.counts.get(prefix) {
          Some(n) => n
          None => -1
        }
        break
      }
    }
    let where_desc = if count >= 0 {
      "runtime OCCURS DEPENDING ON count \{count} of '\{owner}'"
    } else {
      "runtime OCCURS DEPENDING ON extent"
    }
    return Some(
      InvalidJson(
        "field '\{key}' lies outside the \{where_desc}: element values beyond the ODO object value are undefined, so this row would silently drop '\{key}'; give only the elements that exist for this row (missing elements are unassigned storage, surplus ones are REFUSED)",
      ),
    )
  }
  None
}

///|
/// 编码一条记录。
///
/// 缺失的字段按 `Null` 处理：
///   - 文本 → 全 0x40
///   - 数值 → 0（符号正）
///
/// 这是 COBOL 的实际语义（未赋值的工作存储区就是零/空格），也是从 JSONL
/// 只给部分字段时能跑通的前提。**但尺寸超限一律报错**，绝不截断。
///
/// 输出字节数恒等于 `layout.byte_length`。
pub fn encode_record(
  layout : RecordLayout,
  values : Map[String, CellValue],
) -> Result[Bytes, DecodeError] {
  encode_record_with(layout, layout_facts(layout), values)
}

///|
/// `encode_record` 的批量形态：布局事实与空洞报告由调用方复用。
///
/// 语义与单记录入口**逐字节相同** —— 少做的只有那两项只依赖布局的工作
/// （边界校验、静态空洞判定）。详见 `LayoutFacts`。
fn encode_record_with(
  layout : RecordLayout,
  facts : LayoutFacts,
  values : Map[String, CellValue],
) -> Result[Bytes, DecodeError] {
  // **ODO：按行里的对象值重编译布局**（D3，2026-12-04 验收修复）。
  // 静态布局按上界展开；实际元素数与后续字段偏移由 `CNT` 等对象决定，
  // 不重编译就会把 TAIL 写在 @7（上界）而不是 @4（实际）。非 ODO 布局
  // 保持旧路径（facts 由调用方复用）。
  let has_odo = layout_has_odo(layout)
  let actual_layout = if has_odo {
    match layout_with_odo_counts_from_values(layout, values) {
      Ok(l) => l
      Err(e) => return Err(e)
    }
  } else {
    layout
  }
  let facts = if has_odo { layout_facts(actual_layout) } else { facts }
  // **唯一的区间守卫**（C1）：手工布局的越界字段在这里报 FieldOutOfBounds，
  // 而不是在 Writer::set 里越界 panic。详见 check_layout_encode_bounds 的注释。
  match facts.bounds_error {
    Some(e) => return Err(e)
    None => ()
  }
  // **ODO 多余元素键对账**（第十二轮评审 E4）：静态布局按上界展开，实际
  // 布局只到运行期 count；输入里落在「静态有、实际没有」区间的键必须报错，
  // 不能让值静默消失。
  if has_odo {
    match check_odo_surplus_keys(layout, actual_layout, values) {
      Some(e) => return Err(e)
      None => ()
    }
  }
  let w = Writer::new(actual_layout.byte_length)
  let exact_paths = layout_exact_paths(actual_layout)
  for field in actual_layout.fields {
    // compile_layout 已展开 OCCURS；此分支兼容公开结构体手工构造的未展开布局。
    // OCCURS n>1：按元素逐个写回，键为 `PATH(i)`（1 起始），与 decode 的
    // 展开规则互为镜像。某个元素在 map 里缺失时按「未赋值存储」处理
    // （数值 0 / 字符空格），与单字段路径的 Null 语义一致 —— 这是 JSONL
    // 只给部分字段时能跑通的前提，但**给出的值超长仍然报错**。
    if field.occurs > 1 {
      let mut k = 1
      while k <= field.occurs {
        let key = "\{field.path}(\{k})"
        let elem : FieldLayout = {
          ..field,
          path: key,
          offset: field.offset + (k - 1) * field.byte_length,
        }
        let scoped = occurs_element_values(field, k, values, exact_paths)
        let r = encode_field(
          w,
          elem,
          scoped,
          actual_layout.float_mode,
          exact_paths,
        )
        match r {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        k = k + 1
      }
      continue
    }
    let r = encode_field(
      w,
      field,
      values,
      actual_layout.float_mode,
      exact_paths,
    )
    match r {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
  }
  // 空洞回填：原始字节由旁路键承载，字段全部写完后按空洞区间原样写回。
  //   - 尾部空洞（CB-9，只有重定义视图覆盖的区间）：`__tail_hex`
  //     （JSONL 路径，render_jsonl 带出、parse_jsonl_row 还原）或
  //     `__record_bytes`（内存路径，宽容解码附带）。`12 3C FF EE`
  //     不再被静默改写成 `12 3C 40 40`。
  //   - 中部空洞（P1-2，FILLER 区 / 叶子字段之间的裂缝）：`__filler_hex`
  //     （JSONL 路径）或同一份 `__record_bytes`（内存路径）。FILLER 区的
  //     `C1 C2 C3 C4 C5 C6` 不再变 `C1 C2 40 40 C5 C6`。
  //
  // **每个旁路键各用自己的游标、只回填自己那个集合**（CB-15）：
  // __tail_hex 只含尾部区间的字节，__filler_hex 只含中部区间的字节，两者
  // 内容不同。旧实现把两段字节塞进一个 `tail` 变量、两轮循环共用一个
  // 递增的 `idx`，于是先处理的区间吃掉第二段的字节、第二段从越界处取到
  // 空值 —— 合并了「中部 FILLER + REDEFINES 尾部」的布局因此静默损坏。
  // 内存路径的 `__record_bytes` 是整条记录，按绝对偏移回填。
  //
  // **CB-21-1（2026-11-29）**：回填范围不再由这里自己判断，而是读
  // `gap_carrier_report` 算好的 `carried`（有载体覆盖的区间）。这样
  // 「缺载体报错」「载体长度守卫」「回填」三处对同一个区间给出同一个结论，
  // 不再出现「A 说够、B 说不够、C 静默跳过」的状态。
  let restore = fn(
    gaps : Array[(Int32, Int32)],
    bs : Bytes,
    absolute : Bool,
  ) -> DecodeError? {
    let mut idx = 0
    for (s, e) in gaps {
      // **区间必须整段落在记录内**（第十二轮评审 E1）：这条闭包只处理
      // `gap_carrier_report` / 布局算出的区间；若上游把静态布局的区间传进来，
      // Writer::set 会越界。让它在唯一入口显式失败，绝不写出记录。
      if s < 0 || e < s || e > w.length() {
        return Some(
          InvalidBypass(
            "hole interval [\{s},\{e}) is outside the record's [0,\{w.length()}) byte range: a hole snapshot may never write past the record end",
          ),
        )
      }
      let mut i = s
      while i < e {
        let src = if absolute { i } else { idx }
        // 防御：`carried` 由 `gap_carrier_report` 产出，理论上恒在 bs 范围内。
        // 保留这条是为了「万一归属算错」时不写出越界字节 —— 但它**不再**
        // 承担「静默跳过缺口」的语义（那是 CB-21-1 修掉的东西）。
        if src >= 0 && src < bs.length() {
          w.set(i, bs[src].to_int())
        }
        idx = idx + 1
        i = i + 1
      }
    }
    None
  }
  // **没有静态空洞 ⇒ 没有动态空洞**（2026-12-03 性能轮）：动态洞集是静态
  // 洞集的子集（`written_intervals(…, Some(row))` 只会比 `None` 多写，所以
  // `complement_gaps` 只会更小），静态为空时这份报告恒为空：`carried` /
  // `open_gaps` 皆空、`missing = 0`。于是回填是空操作、缺载体判据不可能命中。
  // 逐条记录重算两趟 `written_intervals`（每趟带一次排序）因此是纯浪费。
  //
  // 旁路键的**合法性**校验不受影响 —— 下面各分支的 malformed / 互斥判据
  // 照旧逐条记录执行，只有「算空洞集」这一步被跳过。
  let empty_gaps : Array[(Int32, Int32)] = []
  let report : GapCarrierReport = if facts.has_static_gaps() {
    // **用实际布局算空洞**（2026-12-10 修正）：ODO 的实际记录可能短于静态
    // 上界；旧实现传静态 `layout`，于是 `__record_bytes`（实际记录长度）被
    // 要求覆盖静态布局的空洞，误报 "does not cover every remaining hole byte"。
    // `facts` 在上面已按 `actual_layout` 重算，这里必须同源。
    gap_carrier_report(actual_layout, values)
  } else {
    {
      gaps: empty_gaps,
      carried: empty_gaps,
      open_gaps: empty_gaps,
      missing: 0,
    }
  }
  match values.get("__record_bytes") {
    Some(Bytes(bs)) => {
      // **同一个洞的字节只能有一个载体**（C10，2026-11-17 审计）：`__record_bytes`
      // 是内存路径（decode 把整条原始记录挂在结果 map 上），`__tail_hex` /
      // `__filler_hex`（加配套几何）是 JSONL 路径。两者同时出现时旧实现让前者
      // 整条短路，后者被无声忽略 —— 既不回填也不报错，也没有键对账。
      for k in ["__tail_hex", "__filler_hex", "__tail_gap", "__filler_gap"] {
        if values.contains(k) {
          return Err(
            InvalidBypass(
              "__record_bytes cannot be combined with \{k}: they are two different carriers for the same hole bytes (__record_bytes is the in-memory whole-record path, __tail_hex/__filler_hex + *_gap are the JSONL path)",
            ),
          )
        }
      }
      // **载体必须覆盖仍需回填的每一字节**（CB-21-1，2026-11-29）。
      //
      // 旧判据是 `bs.length() < layout.byte_length` —— 拿**布局长度**当门槛，
      // 而真正该问的是「还需回填的空洞有没有被覆盖」。两个方向都错：
      //   · 行里其余字段全有值、只剩 FILLER 洞时，快照正好够也报错；
      //   · 只要有一个字节的缺口就够，但它偏偏又和 `has_any_carrier`
      //     的「存在性」判据互不打照面 —— 谁先跑谁说了算。
      // 现在统一读 `gap_carrier_report.missing`：它按**区间**算出哪些字节
      // 没有归属，与回填用的 `carried` 是同一份数据。
      if report.missing > 0 {
        return Err(
          InvalidBypass(
            "__record_bytes does not cover every remaining hole byte: \{report.missing} byte(s) have no source, so this row is REFUSED instead of being patched with 0x40 (got \{bs.length()} byte(s) for a \{actual_layout.byte_length}-byte layout)",
          ),
        )
      }
      // 内存路径：只回填「有载体覆盖」的区间，按绝对偏移取字节。
      match restore(report.carried, bs, true) {
        Some(e) => return Err(e)
        None => ()
      }
    }
    _ => {
      // JSONL 路径：各键独立回填（缺哪个就跳过哪个）。
      //
      // **字节数必须与空洞总数精确相等**（CB-A2，2026-11-10 审计）：
      // restore 闭包 `if src < bs.length()` 对短缺静默写 0x40、对超长
      // 静默忽略——文件截断/传输损坏之后「无损往返」变成 exit 0 的
      // 静默改字节，正是 NEW-6 拒绝的形态（奇数长度/非 hex 报错，
      // 长度损坏是漏网的同型）。decode 写出的旁路恒为精确空洞集，
      // 长度不对只可能是损坏，报错没有误伤面。
      let gap_total = fn(gaps : Array[(Int32, Int32)]) -> Int32 {
        let mut n = 0
        for (s, e) in gaps {
          n = n + (e - s)
        }
        n
      }
      // **几何旁路优先**（B1，2026-11-12 遗留项）：渲染端把空洞区间一起带出时，
      // 快照按**绝对位置**映射，不再靠长度猜位置。`values` 里的值只可能是
      // `parse_jsonl_row` 生成的 `Text` 规范串（`"6:10;4:6"`）。
      let tail_spec : Array[(Int32, Int32)]? = match values.get("__tail_gap") {
        Some(Text(s)) => gap_spec_ranges(s)
        Some(_) => None
        None => None
      }
      let has_tail_gap = match values.get("__tail_gap") {
        Some(_) => true
        None => false
      }
      if has_tail_gap && tail_spec is None {
        return Err(InvalidBypass("__tail_gap is malformed"))
      }
      match values.get("__tail_hex") {
        Some(Bytes(bs)) =>
          match tail_spec {
            Some(spec) => {
              let sup = primary_tail_gaps(actual_layout, None)
              if gap_total(spec) != bs.length() {
                return Err(
                  InvalidBypass(
                    "__tail_gap covers \{gap_total(spec)} byte(s) but __tail_hex carries \{bs.length()}",
                  ),
                )
              }
              if !gaps_within(spec, sup) {
                return Err(
                  InvalidBypass(
                    "__tail_gap must lie inside this record's tail gap(s)",
                  ),
                )
              }
              // **几何必须是 decode 可能的输出**（2026-11-13 审计）：
              // 升序不相交 + 结束于记录末尾。两条都只拦「不可能是 decode
              // 输出」的形态，B1 锁定的合法编辑（尾部收缩、前缀扩张）不受
              // 影响；不拦的话，把快照与几何一起截断/重叠会让剩下的真实空洞
              // 静默变 0x40，退出码仍是 0。
              if !gap_spec_canonical(spec) {
                return Err(
                  InvalidBypass(
                    "__tail_gap intervals must be strictly ascending and non-overlapping",
                  ),
                )
              }
              if !gap_spec_maximal(spec) {
                return Err(
                  InvalidBypass(
                    "__tail_gap intervals must be maximal: adjacent intervals are never split by decode (merge [s,e) and [e,t) into [s,t))",
                  ),
                )
              }
              let current_tail = primary_tail_gaps(actual_layout, Some(values))
              if !tail_spec_reaches_record_end(spec, actual_layout.byte_length) &&
                !tail_spec_equals_current(spec, current_tail) {
                return Err(
                  InvalidBypass(
                    "__tail_gap must be either a single interval ending at the record end (offset \{actual_layout.byte_length}) or exactly the current tail gap(s) \{gap_ranges_to_spec(current_tail)}: any other geometry omits a byte of a real hole (silently patched to 0x40) or spans a written byte, so it is never a decode output",
                  ),
                )
              }
              match
                restore_at_gaps(
                  w,
                  spec,
                  primary_tail_gaps(actual_layout, Some(values)),
                  bs,
                ) {
                Some(e) => return Err(e)
                None => ()
              }
            }
            None => {
              // 旧 JSONL（没有 `__tail_gap`）：与 B1 之前**逐字一致**的三条分支，
              // 这是旧文件迁移的前提（不猜位置、不做静默修补）。
              let gaps = primary_tail_gaps(actual_layout, Some(values))
              let need = gap_total(gaps)
              if bs.length() == need {
                match restore(gaps, bs, false) {
                  Some(e) => return Err(e)
                  None => ()
                }
              } else if need == 0 {
                // **空洞已经被字段值全覆盖 = 快照整条被编辑取代**（2026-11-12
                // 审计，HANDOVER 16.5 遗留第 2 条）：快照字节全部落在尾部区间
                // `[主视图结束偏移, byte_length)` 内，而这段区间此刻每个字节都
                // 由某个字段写出 —— 快照指向的位置全部被覆盖，没有任何字节需要
                // 回填。丢弃它不会丢信息。
                ()
              } else {
                // 编辑视图导致空洞收缩时，快照的长度对应「全视图不写」的超集。
                // 只回填当前仍是空洞的位置（编辑优先）；其它长度按 CB-A2 报错。
                let sup = primary_tail_gaps(actual_layout, None)
                if bs.length() == gap_total(sup) {
                  match restore_from_superset(w, sup, gaps, bs) {
                    Some(e) => return Err(e)
                    None => ()
                  }
                } else {
                  return Err(
                    InvalidBypass(
                      "__tail_hex must be exactly \{need} byte(s) for this record's tail gap(s), got \{bs.length()}",
                    ),
                  )
                }
              }
            }
          }
        _ =>
          if has_tail_gap {
            // 空几何（`[]`）是「显式声明没有空洞」，不需要字节载体
            // （CB-20-3，2026-11-28）—— 「区间单独存在却没有字节」这条
            // 只针对**非空**区间，否则调用方没有语法声明「这里确实没有
            // 快照，就让它们成为未赋值存储」。
            let empty_geometry = match
              gap_spec_ranges(
                match values.get("__tail_gap") {
                  Some(Text(s)) => s
                  _ => ""
                },
              ) {
              Some(r) => r.length() == 0
              None => false
            }
            if !empty_geometry {
              return Err(
                InvalidBypass(
                  "__tail_gap requires __tail_hex (the intervals alone carry no bytes)",
                ),
              )
            }
          }
      }
      let filler_spec : Array[(Int32, Int32)]? = match
        values.get("__filler_gap") {
        Some(Text(s)) => gap_spec_ranges(s)
        Some(_) => None
        None => None
      }
      let has_filler_gap = match values.get("__filler_gap") {
        Some(_) => true
        None => false
      }
      if has_filler_gap && filler_spec is None {
        return Err(InvalidBypass("__filler_gap is malformed"))
      }
      match values.get("__filler_hex") {
        Some(Bytes(bs)) =>
          match filler_spec {
            Some(spec) => {
              let sup = filler_gaps(actual_layout, None)
              if gap_total(spec) != bs.length() {
                return Err(
                  InvalidBypass(
                    "__filler_gap covers \{gap_total(spec)} byte(s) but __filler_hex carries \{bs.length()}",
                  ),
                )
              }
              if !gaps_within(spec, sup) {
                return Err(
                  InvalidBypass(
                    "__filler_gap must lie inside this record's FILLER gap(s)",
                  ),
                )
              }
              // 与 __tail_gap 同一条规范形态判据（升序不相交）。中部空洞
              // 不收「必须结束于记录末尾」那条：FILLER 洞的两端由主视图
              // 字段决定，可以停在中部（B1 的 shape 3 就是 [3,4)）。
              if !gap_spec_canonical(spec) {
                return Err(
                  InvalidBypass(
                    "__filler_gap intervals must be strictly ascending and non-overlapping",
                  ),
                )
              }
              let current = filler_gaps(actual_layout, Some(values))
              // **空几何是「显式未赋值」，不是「被截断的几何」**（CB-20-3，
              // 2026-11-28）：API.md §6 的判据表明确把
              // `"__filler_gap":[]` + `"__filler_hex":""` 列为「正常编码，
              // 那几字节写成未赋值存储 0x40」，与 `"__tail_gap":[]` 同权。
              // 但 `filler_snapshot_complete` 把「一个静态 FILLER 洞都不覆盖」
              // 一律当成截断，于是这条**唯一能表达「未赋值 0x40」的写法**在
              // FILLER 洞上被拒（尾部洞却放行）——同一份文档、两条相反的
              // 结论。空 spec 是调用方**声明**「这里确实没有原始字节」，
              // 与「非空 spec 但漏了某个洞」语义不同：后者仍然报错。
              if spec.length() > 0 &&
                !filler_snapshot_complete(actual_layout, spec, current) {
                return Err(
                  InvalidBypass(
                    "__filler_gap omits a static FILLER/layout gap: those bytes have no source, so this row is REFUSED instead of being patched with 0x40",
                  ),
                )
              }
              match restore_at_gaps(w, spec, current, bs) {
                Some(e) => return Err(e)
                None => ()
              }
            }
            None => {
              // 旧 JSONL（没有 `__filler_gap`）：与 B1 之前逐字一致。
              let gaps = filler_gaps(actual_layout, Some(values))
              let need = gap_total(gaps)
              if bs.length() == need {
                match restore(gaps, bs, false) {
                  Some(e) => return Err(e)
                  None => ()
                }
              } else if need == 0 {
                // 与 `__tail_hex` 同一规则：中部空洞被字段值全覆盖时，快照整体
                // 是过时快照，丢弃不会丢信息。
                ()
              } else {
                let sup = filler_gaps(actual_layout, None)
                if bs.length() == gap_total(sup) {
                  match restore_from_superset(w, sup, gaps, bs) {
                    Some(e) => return Err(e)
                    None => ()
                  }
                } else {
                  return Err(
                    InvalidBypass(
                      "__filler_hex must be exactly \{need} byte(s) for this record's FILLER gap(s), got \{bs.length()}",
                    ),
                  )
                }
              }
            }
          }
        _ =>
          if has_filler_gap {
            return Err(
              InvalidBypass(
                "__filler_gap requires __filler_hex (the intervals alone carry no bytes)",
              ),
            )
          }
      }
      // **空洞还留着、字节载体却整块缺席 → 报错**（CB-20-3，2026-11-28 审计）。
      //
      // 上面两条分支只拦「有几何没字节」：`__tail_gap` 缺 `__tail_hex` 报错。
      // 反过来「字节整块缺席」没有任何对账 —— 空洞直接落回 Writer 初值
      // 0x40。实测（native 二进制，剥掉行里所有 `__` 键后 encode）：
      //
      //   原记录 C1-C2-FF-FF → 写出 C1-C2-40-40      exit 0（__tail_hex:"ffff" 被丢）
      //   原记录 C1-C2-C3-C4-C5-C6 → C1-C2-40-40-C5-C6   exit 0（__filler_hex:"c3c4" 被丢）
      //   原记录 01-23-4C-99 → 01-23-4C-40            exit 0（__tail_hex:"99" 被丢）
      //
      // 手写 JSONL、别的工具把 `__` 键过滤掉、或只保留了两把键里的一把，
      // 都会走到这里。这是 NEW-5 / NEW-6「静默降级」家族的第三个入口：
      // 前两个是「键内容损坏」与「已知字段收到对象」，这个是「键整块缺席」。
      //
      // 判据必须**留出「空格填充不携带」这条合法路径**：decode 对空洞里全是
      // 0x40 的形态本来就不发旁路键（「未赋值工作存储区」惯例，
      // `redefines_tail_test.mbt` / `filler_fidelity_test.mbt` 锁的就是它），
      // 那种行缺载体是**正常**的，写回 0x40 与原记录逐字节相同。
      //
      // **CB-21-1（2026-11-29）**：这一段不再自己算「缺多少字节」，而是读
      // `gap_carrier_report` 的 `open_gaps`。旧实现的 `has_any_carrier` 是
      // 「存在性」判据 —— 只要行里出现任意一个载体键就整块跳过，于是它
      // 与「载体够不够」的长度守卫（另一处判据）互相看不见，谁先跑谁说了算。
      // 现在两处读的是同一份按区间算出的归属报告。
      if report.open_gaps.length() > 0 {
        // 归属报告里 `open_gaps` 已经把「有值覆盖」的字节排除掉了（那些
        // 字节根本不在 `report.gaps` 里），所以这里剩下的就是真缺口。
        let mut where_bits = ""
        for (s, e) in report.open_gaps {
          where_bits = where_bits + " [\{s},\{e})"
        }
        // 说明该给哪把键：尾部洞 vs 中部洞
        let mut hint = ""
        let tail_now = primary_tail_gaps(actual_layout, Some(values))
        let filler_now = filler_gaps(actual_layout, Some(values))
        if gap_intersects(report.open_gaps, tail_now) {
          hint = hint + " __tail_hex"
        }
        if gap_intersects(report.open_gaps, filler_now) {
          hint = hint + " __filler_hex"
        }
        return Err(
          InvalidBypass(
            "hole bytes have no carrier: \{report.missing} byte(s) at\{where_bits} have no source, so this row is REFUSED instead of being patched with 0x40. Neither a field value nor a snapshot covers them; keep the keys decode wrote (\{hint}), or set a value that covers them",
          ),
        )
      }
    }
  }
  Ok(w.to_bytes())
}

///|
/// 两个区间集是否有交集（CB-21-1 的报错提示用）。
fn gap_intersects(a : Array[(Int32, Int32)], b : Array[(Int32, Int32)]) -> Bool {
  for (s1, e1) in a {
    for (s2, e2) in b {
      if s1 < e2 && s2 < e1 {
        return true
      }
    }
  }
  false
}

///|
/// 批量编码：按 `layout` 依次编码每一行，直接拼接。
pub fn encode_records(
  layout : RecordLayout,
  rows : Array[Map[String, CellValue]],
) -> Result[Bytes, DecodeError] {
  // **ODO 的记录长度不是固定上界**（D3，2026-12-04 验收修复）：每条行里的
  // 对象值决定该记录的实际长度。这里逐条重编译后拼接，不再按静态
  // `layout.byte_length` 预算 stride。非 ODO 布局保持原来的批量快路径。
  //
  // **但所有行必须等长**（2026-12-10 评审修复）：本工具产出的是定长记录流
  // （RDW/BDW 未实现）。各行 ODO count 不同时，旧实现照拼不误 ——
  // 6 字节 + 7 字节拼成 13 字节文件、`encoded 2 record(s), 13 bytes`、
  // exit 0，而同一份文件 `verify` 报 `data length 13 is not a multiple of
  // record length 6`、`decode` 报 `2 complete record(s) plus 1 trailing
  // byte(s)`：encode 报成功，自家两个读路径都读不回。这里显式失败，
  // 记录到底多长由调用方决定（`encode_record` 逐条写、自行组织记录流）。
  if layout_has_odo(layout) {
    let out : Array[Byte] = []
    let mut first_len = -1
    let mut index = 0
    // **与单条入口走完全同一条路径**（第十二轮评审 E1/E4）：不要先在外面
    // 重编译再把 actual layout 传进去 —— 那样 `encode_record_with` 会把
    // 「actual」当成静态布局，既丢失 ODO 多余元素键的对账依据，也让两个
    // 公开编码器在同一个行上走两套语义。内部按行重编译即可，长度从结果字节取。
    let static_facts = layout_facts(layout)
    for row in rows {
      let bytes = match encode_record_with(layout, static_facts, row) {
        Ok(b) => b
        Err(e) => return Err(e)
      }
      if first_len < 0 {
        first_len = bytes.length()
      } else if bytes.length() != first_len {
        return Err(VariableRecordLength(index, first_len, bytes.length()))
      }
      index = index + 1
      for i = 0; i < bytes.length(); i = i + 1 {
        out.push(bytes[i])
      }
    }
    return Ok(Bytes::from_array(out))
  }
  // **布局事实算一次**（2026-12-03 性能轮）：见 `LayoutFacts`。
  let facts = layout_facts(layout)
  // **按记录整体追加**（2026-12-03 性能轮）：旧实现把每条记录的字节
  // 逐个 push 进输出数组 —— 一条 30 KB 的记录要三万次 push（含扩容与
  // 逐字节边界检查），而它只是把已连续的一段拷过来。
  let stride = layout.byte_length
  let total = stride.to_int64() * rows.length().to_int64()
  if total > 2147483647L {
    // 输出无法用 Int32 下标表达；交给逐条路径报它自己的错（若真有错），
    // 否则维持旧行为（旧实现在这里同样是不可表达的长度）。
    let out : Array[Byte] = []
    for row in rows {
      let r = encode_record_with(layout, facts, row)
      match r {
        Ok(bytes) =>
          for i = 0; i < bytes.length(); i = i + 1 {
            out.push(bytes[i])
          }
        Err(e) => return Err(e)
      }
    }
    return Ok(Bytes::from_array(out))
  }
  let out : Array[Byte] = Array::new(capacity=total.to_int())
  for row in rows {
    let r = encode_record_with(layout, facts, row)
    match r {
      Ok(bytes) =>
        for i = 0; i < bytes.length(); i = i + 1 {
          out.push(bytes[i])
        }
      Err(e) => return Err(e)
    }
  }
  Ok(Bytes::from_array(out))
}

///|
/// 往返自检：`decode → encode`，逐字节比对。
///
/// 返回 `None` 表示完全一致；`Some(offset)` 是**第一个不同字节的偏移**。
///
/// 这是 `copybook verify` 的核心：它比"值相等"严格得多 —— 值相等但
/// 字节不同意味着编码器写出了另一种合法形态（例如把 0xC 正号写成 0xF），
/// 对下游做二进制比对或重发报文时会出问题。
///
/// **REDEFINES 视图的处理**：自检比对的是「主视图读回、重定义视图原样
/// 保留」后的再编码。重定义视图与主视图共享字节，但两种解释未必都能
/// 通过各自的严格校验（`redefines.cpy` 里 `RAW-BYTE X(6)` 的字节是
/// packed 数字，按文本读永远不是可打印 EBCDIC）——这不是数据错，是
/// "同一字节的另一种读法"本身不成立。因此：
///   - 主视图解码失败 → 报错（数据真坏了）
///   - 重定义视图解码失败 → 从 map 里删掉该键再编码，**主视图的值
///     仍逐字节写回原位**
///   - 比对时跳过「本记录中只有重定义视图覆盖」的字节没有意义——
///     主视图覆盖了全部字节，逐字节比对照常进行
pub fn roundtrip_check(
  layout : RecordLayout,
  record : BytesView,
) -> Result[Int32?, DecodeError] {
  // **布局事实算一次**（2026-12-03 性能轮）：`verify` 的每条记录都要走
  // 「解码 + 编码」两遍，而两个方向此前各自重算同一批只依赖布局的事实。
  let facts = layout_facts(layout)
  // 宽容版解码：主视图失败照样报错，重定义视图失败置 Null
  let values = match decode_record_with(layout, facts, record, false) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  // encode_record 对 Null 的重定义视图不再写默认值（C2），主视图字节
  // 会被原样写回 —— 无需手工删除键。
  let reencoded = match encode_record_with(layout, facts, values) {
    Ok(b) => b
    // **区分失败来源**（CB-19）：decode 已经成功，这里失败说明「数值解出来
    // 之后无法再用声明的格式写回」（例如 HFP 的 56 位尾数超出 double 精度
    // 区间、或解出的值超过 HFP 上界）。若与 decode 失败共用同一个通道，
    // CLI 会把编码失败说成 "decode failed"，把归因指错方向。
    Err(e) => return Err(EncodeFailed(e.to_display()))
  }
  // **只比较布局覆盖的前 `cover` 字节**（C13，2026-11-17 审计；`cover` 见下）。
  //
  // `decode_record` 接受长于布局的输入（只查过短），因为真实文件里每条记录可能
  // 带 RDW/BDW 头或自定义尾部填充（API.md §7 的 `--record-length` 语义）。旧实现
  // 逐字节比到 `record.length()`，然后因 `reencoded.length() != n` 返回
  // `Some(n)` —— 被读成「第一个不同字节在 N」，实际是「布局之外的字节没被看过」。
  // CLI 早就自己按 `check_len = min(rec_len, byte_length)` 切片绕开（见
  // `main.mbt` 的注释），也就是说那条隐含前提只在 CLI 里成立，库级调用方一脚
  // 就踩进去。现在两边口径一致：布局之外不参与往返比较，调用方需自行切片。
  // **cover 用记录的「实际」布局长度，不是静态上界**（第十六轮评审 H3）。
  //
  // ODO 让静态 `byte_length` 只是**上界**：`05 CNT PIC 9(1).` +
  // `05 T OCCURS 1 TO 4 TIMES DEPENDING ON CNT.` + `05 Z PIC 9(4).` 静态是
  // 9 字节，而记录里 `CNT=1` 时实际布局只有 6 字节。`encode_record_with` 写
  // 出的正是**实际**布局长度（`Writer::new(actual_layout.byte_length)`），
  // 旧实现却拿静态 `byte_length` 当 cover，于是 9 字节记录走到下面的长度
  // 不等分支，返回 `Some(9)` —— 一个记录里根本不存在的偏移（记录只有
  // 0..8），而 `Some` 的契约是「**第一个不同字节的偏移**」。
  //
  // CLI 侧第十五轮 C2 已经自己按 `record_length_for_data` 的实际长度夹取，
  // 所以命令行看不出问题；库级调用方按返回值定位坏字节会再越界一次。现在
  // 两边同源：`record_length_for_data` → `layout_with_odo_counts_from_bytes`，
  // 与 decode / encode 用的是同一份重编译逻辑。非 ODO 布局它恒等于
  // `byte_length`，行为不变。
  let cover = match layout.record_length_for_data(record) {
    Ok(l) => l
    Err(e) => return Err(e)
  }
  let n = record.length()
  let check = if n < cover { n } else { cover }
  for i = 0; i < check && i < reencoded.length(); i = i + 1 {
    if record[i].to_int() != reencoded[i].to_int() {
      return Ok(Some(i))
    }
  }
  if reencoded.length() != check {
    // encode 写出的字节数 = **本次记录的实际布局长度**（非 ODO 时等于静态
    // `byte_length`；ODO 时由记录里的对象值决定，见上面的 cover 说明）。
    // 因此这里只有在记录短于实际布局时才可能触发（decode 已经挡过
    // `record.length() < 实际布局`，属防御性分支）。无论谁长，第一个不一致
    // 的位置都是公共前缀的长度。
    return Ok(Some(check))
  }
  Ok(None)
}
