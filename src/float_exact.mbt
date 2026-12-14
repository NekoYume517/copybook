// ============================================================================
// float_exact.mbt — 十进制 → COMP-1 / COMP-2 的精确一次舍入（review18 C1）
//
// 旧实现把 Text / Decimal 先变成 Double，再交给 Float::from_double 或
// hfp_encode_short/long。小数先舍到 binary64、再舍到 24/56 位，构成**二次
// 舍入**：目标二进制间距的中点两侧，两个不同的十进制字面量被写成同一个
// 相邻值（实测 16777217.000000001 → binary32 16777216.0，正确 16777218.0）。
//
// 这里对「目标精度低于 binary64」的三种目标（IEEE binary32、HFP short、
// HFP long）直接从十进制有理数 C×10^E10 做一次最近偶数舍入：
//   - 用 BigInt 精确表示 C×10^E10（num/den），不经过任何浮点中间值；
//   - 用 floor(log2(value)) 定位规格化指数，再按目标尾数位数乘 2^shift
//     后四舍五入到整数（恰好一半时取偶数）；
//   - 溢出 / 下溢（非零舍成零）返回显式错误。
//
// HFP 的指数基数是 16：短/长格式的尾数分别是 24/56 位且规格化到
// [2^20, 2^24) / [2^52, 2^56)，所以舍入位移是 20-4h / 52-4h（h 是
// floor(log16(value))），而不是固定的 p-1。
// ============================================================================

///|
/// 去掉十进制数字串尾随零并同步调整 `E10`（值不变）。用于在精确舍入前把
/// 「同数值、更多尾随零」的文本规范化，避免仅因字面量长度误判回退（review21）。
fn trim_decimal_trailing_zeros(digits : String, e10 : Int64) -> (String, Int64) {
  let cs = digits.to_array()
  let mut end = cs.length()
  while end > 1 && cs[end - 1] == '0' {
    end = end - 1
  }
  if end == cs.length() {
    return (digits, e10)
  }
  let sb = StringBuilder()
  let mut i = 0
  while i < end {
    sb.write_char(cs[i])
    i = i + 1
  }
  (sb.to_string(), e10 + (cs.length() - end).to_int64())
}

///|
/// 解析已按浮点字面量文法校验过的十进制文本为 `(negative, digits, E10)`，
/// 值为 `digits × 10^E10`（digits 去前导零，全零时为 `"0"`）。
///
/// 接受：可选符号、整数/小数部分（至少一个数字，`.5` / `1.` 均可）、可选
/// 十进制指数。拒绝：下划线、inf/nan 等主机扩展拼写（review18 C3）。
fn parse_float_decimal_parts(s : String) -> (Bool, String, Int64)? {
  let cs = s.to_array()
  let n = cs.length()
  if n == 0 {
    return None
  }
  let mut i = 0
  let mut neg = false
  if cs[0] == '-' {
    neg = true
    i = 1
  } else if cs[0] == '+' {
    i = 1
  }
  let sb = StringBuilder()
  let mut saw_digit = false
  let mut frac : Int64 = 0L
  while i < n && cs[i] >= '0' && cs[i] <= '9' {
    sb.write_char(cs[i])
    i = i + 1
    saw_digit = true
  }
  if i < n && cs[i] == '.' {
    i = i + 1
    while i < n && cs[i] >= '0' && cs[i] <= '9' {
      sb.write_char(cs[i])
      frac = frac + 1L
      i = i + 1
      saw_digit = true
    }
  }
  if !saw_digit {
    return None
  }
  let mut exp : Int64 = 0L
  let mut exp_overflow = false
  if i < n && (cs[i] == 'e' || cs[i] == 'E') {
    i = i + 1
    let mut eneg = false
    if i < n && (cs[i] == '+' || cs[i] == '-') {
      eneg = cs[i] == '-'
      i = i + 1
    }
    let mut exp_digits = 0
    while i < n && cs[i] >= '0' && cs[i] <= '9' {
      let d = (cs[i].to_int() - '0'.to_int()).to_int64()
      if exp > 1000000000L {
        exp_overflow = true
      } else {
        exp = exp * 10L + d
      }
      i = i + 1
      exp_digits = exp_digits + 1
    }
    if exp_digits == 0 {
      return None
    }
    if eneg {
      exp = -exp
    }
  }
  if i != n {
    return None
  }
  if exp_overflow {
    exp = if exp < 0L { -1000000000L } else { 1000000000L }
  }
  let raw = sb.to_string()
  let digits = strip_leading_zeros(raw)
  Some((neg, digits, exp - frac))
}

///|
fn bigint_from_decimal_digits(digits : String) -> @bigint.BigInt {
  let ten = @bigint.BigInt::from_int(10)
  let mut n = @bigint.BigInt::from_int(0)
  for ch in digits {
    let d = ch.to_int() - '0'.to_int()
    n = n.mul(ten).add(@bigint.BigInt::from_int(d))
  }
  n
}

///|
fn bigint_pow10(exp : Int32) -> @bigint.BigInt {
  let ten = @bigint.BigInt::from_int(10)
  let mut p = @bigint.BigInt::from_int(1)
  let mut i = 0
  while i < exp {
    p = p.mul(ten)
    i = i + 1
  }
  p
}

///|
/// `floor(log2(num / den))`，num、den 均为正 BigInt。
fn bigint_floor_log2(num : @bigint.BigInt, den : @bigint.BigInt) -> Int32 {
  let mut e = num.bit_length() - den.bit_length()
  if e >= 0 {
    if num.compare(den.shl(e)) < 0 {
      e = e - 1
    }
  } else if num.shl(-e).compare(den) < 0 {
    e = e - 1
  }
  e
}

///|
/// 舍入 `num / den × 2^shift` 到整数（最近偶数）。
fn bigint_round_scaled(
  num : @bigint.BigInt,
  den : @bigint.BigInt,
  shift : Int32,
) -> @bigint.BigInt {
  let n = if shift >= 0 { num.shl(shift) } else { num }
  let d = if shift < 0 { den.shl(-shift) } else { den }
  let q = n.div(d)
  let r = n.mod(d)
  let twice = r.shl(1)
  let cmp = twice.compare(d)
  let q_odd = !q.land(@bigint.BigInt::from_int(1)).equal_int(0)
  if cmp > 0 || (cmp == 0 && q_odd) {
    q.add(@bigint.BigInt::from_int(1))
  } else {
    q
  }
}

///|
/// `floor(n / 4)`（负数向下取整，MoonBit 的 `/` 是截断）。
fn floor_div4(n : Int32) -> Int32 {
  if n >= 0 {
    n / 4
  } else {
    -((-n + 3) / 4)
  }
}

///|
/// 把十进制 `digits × 10^e10`（带符号）精确舍入并编码为 COMP-1/COMP-2 字节。
///
/// 只服务目标精度 ≤ 56 位的三种格式（HFP short/long、IEEE binary32）；
/// IEEE binary64 仍走 `@string.parse_double`（它本身就是一次正确舍入）。
fn encode_decimal_float_exact(
  offset : Int32,
  neg : Bool,
  digits : String,
  e10 : Int64,
  double_precision : Bool,
  mode : FloatMode,
) -> Result[Array[Int32], DecodeError] {
  let k = digits.length().to_int64()
  let is_zero = digits == "0"
  let want = if double_precision { 8 } else { 4 }
  if is_zero {
    let out : Array[Int32] = []
    out.push(if neg { 0x80 } else { 0x00 })
    for _i = 1; _i < want; _i = _i + 1 {
      out.push(0)
    }
    // IEEE 的零：符号位在最高字节，其余全 0 — 与 HFP 零的首字节同形
    // （0x80/0x00），因为 IEEE32/64 的首字节最高位也是符号位。
    return Ok(out)
  }
  let top = k - 1L + e10
  let kind = if double_precision { "COMP-2" } else { "COMP-1" }
  match mode {
    Hfp => {
      if top > 75L {
        return Err(
          InvalidNumeric(
            offset,
            "value overflows \{kind} (|v| >= 16^63 is not representable in IBM HFP): the literal is finite but exceeds the HFP exponent range",
          ),
        )
      }
      if top < -79L {
        return Err(
          InvalidNumeric(
            offset, "value is smaller than the smallest IBM HFP magnitude (2^-260): the literal rounds to zero before IBM HFP encoding",
          ),
        )
      }
    }
    Ieee754 => {
      if double_precision {
        // 调用方不应对 binary64 走这里；保守报错而不是悄悄换舍入模式。
        return Err(
          InvalidNumeric(offset, "internal: exact float path got IEEE binary64"),
        )
      }
      if top > 38L {
        return Err(
          InvalidNumeric(
            offset, "value overflows COMP-1 (|v| > 3.4028235e38 is not representable in IEEE binary32)",
          ),
        )
      }
      if top < -46L {
        return Err(
          InvalidNumeric(
            offset, "value is smaller than the smallest IEEE binary32 magnitude (2^-149)",
          ),
        )
      }
    }
  }
  let n = bigint_from_decimal_digits(digits)
  let (num, den) = if e10 >= 0 {
    (n.mul(bigint_pow10(e10.to_int())), @bigint.BigInt::from_int(1))
  } else {
    (n, bigint_pow10((-e10).to_int()))
  }
  let e2 = bigint_floor_log2(num, den)
  match mode {
    Ieee754 => {
      // binary32：p=24，emin=-126，最小次正规 2^-149。
      let mut bits : UInt64 = 0UL
      if e2 < -126 {
        let f = bigint_round_scaled(num, den, 149)
        let fu = f.to_uint64()
        if fu == 0UL {
          return Err(
            InvalidNumeric(
              offset, "value is smaller than the smallest IEEE binary32 magnitude (2^-149)",
            ),
          )
        }
        if fu >= 0x800000UL {
          // 次正规最大值向上舍入成 1.0 × 2^-126（最小正规数）
          bits = 0x800000UL | (fu - 0x800000UL)
        } else {
          bits = fu
        }
      } else {
        let f = bigint_round_scaled(num, den, 23 - e2)
        let mut fu = f.to_uint64()
        let mut e = e2
        if fu >= 0x1000000UL {
          fu = 0x800000UL
          e = e + 1
        }
        if e > 127 {
          return Err(
            InvalidNumeric(
              offset, "value overflows COMP-1 (|v| > 3.4028235e38 is not representable in IEEE binary32)",
            ),
          )
        }
        let exp_field = (e + 127).to_int64().to_uint64()
        let frac = fu - 0x800000UL
        bits = (exp_field << 23) | frac
      }
      if neg {
        bits = bits | (1UL << 31)
      }
      Ok([
        ((bits >> 24) & 0xFFUL).to_int(),
        ((bits >> 16) & 0xFFUL).to_int(),
        ((bits >> 8) & 0xFFUL).to_int(),
        (bits & 0xFFUL).to_int(),
      ])
    }
    Hfp => {
      // HFP：尾数规格化到 [2^(p-4), 2^p)（p=24 或 56），指数 h=floor(log16 v)。
      let p : Int32 = if double_precision { 56 } else { 24 }
      let h = floor_div4(e2)
      let shift = p - 4 - 4 * h
      let f = bigint_round_scaled(num, den, shift)
      let mut fu = f.to_uint64()
      let mut hh = h
      let top_bit : UInt64 = if double_precision {
        1UL << 56
      } else {
        1UL << 24
      }
      if fu >= top_bit {
        fu = fu >> 4
        hh = hh + 1
      }
      let exp7 = hh + 65
      if exp7 < 0 {
        return Err(
          InvalidNumeric(
            offset,
            "value underflows \{kind} (|v| < 2^-260 is not representable in IBM HFP)",
          ),
        )
      }
      if exp7 > 127 {
        return Err(
          InvalidNumeric(
            offset,
            "value overflows \{kind} (|v| >= 16^63 is not representable in IBM HFP)",
          ),
        )
      }
      let b0 = (if neg { 0x80 } else { 0x00 }) | exp7
      let out : Array[Int32] = [b0]
      let total = if double_precision { 8 } else { 4 }
      for i = 1; i < total; i = i + 1 {
        // 尾数总字节数 = total-1；从最高字节起依次取
        let shift_bits = (total - 1 - i) * 8
        out.push(((fu >> shift_bits) & 0xFFUL).to_int())
      }
      Ok(out)
    }
  }
}
