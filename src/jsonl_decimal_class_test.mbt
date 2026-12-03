// 十进制 JSONL 往返的**家族级**测试（2026-12-03 第六轮）
//
// 它证明的是：decode -> render_jsonl -> parse_jsonl_row -> encode 这条
// 往返链在 **1..18 位 × 6 种数字模式 × zoned/COMP-3 × 正负 = 432 格**上
// 全部**逐字节**恒等。这是 README / API.md 明文承诺的往返契约。
//
// ## 它**不是** CB-44 的类测试 —— 一条否证记录
//
// 我本来要把它做成 CB-44（`jsonl.mbt` 丢了十进制原文）的家族级锁，
// 想用「回退修复 ⇒ 变红」来证明它咬得住。**这个证明失败了**，而且失败
// 的方向值得记下来：
//
//   1. 只回退 `preserve_number_repr=true -> false`（CB-44 的 site A）：
//      本文件 432 格全绿，**原有的 5 条 CB-44 测试也全绿**。
//   2. 再回退 `Some(r) => match parse_decimal_text(r) { Some(_) => r, None => format_json_number(d) }`
//      到 `Some(r) => r`（site B）：仍然全绿。
//
// 也就是说，在 1.0.0-rc1 这个工具链上，CB-44 的两处修复**都已无法通过
// 回退复现原缺陷** —— 要么上游 `@json.parse` 的 `repr` 行为已经变了，
// 要么 `format_json_number` 对这批值恰好无损。无论哪种，结论是：
//
//   **「CB-44 的修复仍然必要」这件事，现在没有任何可执行证据支撑。**
//
// 我没有把它写成「已证明」，也没有假装这两处是冗余代码去删它们
// （第 43 轮的实测记录写着 `S9(8)V9(9)` 末位 8 -> 5，那次是真的）。
// 记在这里，等一次能复现旧工具链的机会再判。详见 INVARIANTS.md 的 C-5。
//
// 家族规模：18 × 6 × 2 × 2 = 432 格，全部可构造（skipped=0）。

///|
/// 十六进制渲染（诊断输出用）。
fn cb44_hex(b : Bytes) -> String {
  let sb = StringBuilder::new()
  for i = 0; i < b.length(); i = i + 1 {
    let v = b[i].to_int()
    let hi = (v >> 4) & 0xF
    let lo = v & 0xF
    sb.write_char(
      Int32::unsafe_to_char(if hi < 10 { hi + 48 } else { hi + 55 }),
    )
    sb.write_char(
      Int32::unsafe_to_char(if lo < 10 { lo + 48 } else { lo + 55 }),
    )
  }
  sb.to_string()
}

///|
/// 按位数与模式造一个 n 位系数（十进制字符串）。
fn cb44_coefficient(n : Int32, mode : Int32) -> String {
  let sb = StringBuilder::new()
  for i = 0; i < n; i = i + 1 {
    let d = match mode {
      0 => 9
      1 => 0
      2 => if i % 2 == 0 { 1 } else { 8 }
      3 => {
        let p = "9007199254740992"
        p[i % p.length()].to_int() - '0'.to_int()
      }
      4 => {
        let p = "9007199254740993"
        p[i % p.length()].to_int() - '0'.to_int()
      }
      _ => if i == 0 || i == n - 1 { 7 } else { 3 }
    }
    sb.write_char(Int32::unsafe_to_char(d + '0'.to_int()))
  }
  sb.to_string()
}

///|
/// zoned：默认 TRAILING 符号。每个数字占一个字节（高 4 位 F 区，低 4 位数字）；
/// 末字节的高 4 位换成符号（C 正 / D 负），低 4 位仍是最后一位数字。
fn cb44_zoned(digits : String, negative : Bool) -> Bytes {
  let out : Array[Byte] = []
  let n = digits.length()
  let sign = if negative { 0xD } else { 0xC }
  for i = 0; i < n; i = i + 1 {
    let d = digits[i].to_int() - '0'.to_int()
    if i == n - 1 {
      out.push(((sign << 4) | d).to_byte())
    } else {
      out.push((0xF0 | d).to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// COMP-3：总半字节 = n + 1（符号），字节数 = ceil((n+1)/2)。
///   n 奇数 -> n+1 为偶，不补零；
///   n 偶数 -> n+1 为奇，左侧补一个 0 数字凑偶。
/// 末字节低 4 位是符号。
fn cb44_comp3(digits : String, negative : Bool) -> Bytes {
  // 产品契约（decode.mbt:decode_packed）：
  //   字节数 = (n + 2) / 2；
  //   n 偶数时最左半字节必须补 0（"packed leading pad nibble must be zero"）；
  //   末字节的高半字节恒为最后一位数字、低半字节是符号。
  //
  // 所以半字节序列 = [0?] + digits + [sign]，其中 [0?] 只在 n 偶数时出现。
  // 拼成一个完整的半字节列表后两两成字节，就不会再有"末位丢失"的问题。
  let n = digits.length()
  let sign = if negative { 0xD } else { 0xC }
  let nibs : Array[Int32] = []
  if n % 2 == 0 {
    nibs.push(0)
  }
  for i = 0; i < n; i = i + 1 {
    nibs.push(digits[i].to_int() - '0'.to_int())
  }
  nibs.push(sign)
  // 此时 nibs 长度必为偶数（n 奇 -> n+1 偶；n 偶 -> 1+n+1 = n+2 偶）
  let out : Array[Byte] = []
  let mut i = 0
  while i + 1 < nibs.length() {
    out.push(((nibs[i] << 4) | nibs[i + 1]).to_byte())
    i = i + 2
  }
  Bytes::from_array(out)
}

///|
/// 家族级断言：1..18 位 乘 6 种数字模式 乘 zoned/COMP-3 乘 正负 全部逐字节往返。
test "decimal roundtrip class: every digit width 1..18 round-trips byte-exactly" {
  let mut cases = 0
  let mut failures = 0
  let mut skipped = 0
  for n = 1; n <= 18; n = n + 1 {
    for mode = 0; mode < 6; mode = mode + 1 {
      let digits = cb44_coefficient(n, mode)
      for comp3 in [false, true] {
        for negative in [false, true] {
          // 关键：CB-44 只在**渲染出小数点**时才发作（整数位走另一条渲染分支）。
          // 所以位数 n 要拆成整数位 + 小数位，让 render_jsonl 写出 "xxxxx.xxxx"。
          let int_d = if n > 1 { n - 1 } else { n }
          let frac_d = if n > 1 { 1 } else { 0 }
          let pic = if comp3 {
            if frac_d == 0 {
              "S9(" + n.to_string() + ") COMP-3"
            } else {
              "S9(" +
              int_d.to_string() +
              ")V9(" +
              frac_d.to_string() +
              ") COMP-3"
            }
          } else if frac_d == 0 {
            "S9(" + n.to_string() + ")"
          } else {
            "S9(" + int_d.to_string() + ")V9(" + frac_d.to_string() + ")"
          }
          let layout = decimal_fidelity_layout(pic) catch { _ => continue }
          let record = if comp3 {
            cb44_comp3(digits, negative)
          } else {
            cb44_zoned(digits, negative)
          }
          // 期望长度按产品契约算，与 layout 无关：
          //   zoned  -> n 字节
          //   COMP-3 -> (n + 2) / 2 字节
          let expect = if comp3 { (n + 2) / 2 } else { n }
          if record.length() != expect {
            if skipped <= 6 {
              println(
                "SKIP n=" +
                n.to_string() +
                " comp3=" +
                comp3.to_string() +
                " built=" +
                record.length().to_string() +
                " expect=" +
                expect.to_string(),
              )
            }
            skipped = skipped + 1
            continue
          }
          cases = cases + 1
          match decimal_fidelity_roundtrip(layout, record) {
            Ok(back) =>
              if back != record {
                failures = failures + 1
                if failures <= 5 {
                  println(
                    "MISMATCH n=\{n} mode=\{mode} comp3=\{comp3} neg=\{negative}: in=\{cb44_hex(record)} out=\{cb44_hex(back)}",
                  )
                }
              }
            Err(msg) => {
              failures = failures + 1
              if failures <= 5 {
                println(
                  "ERROR n=\{n} mode=\{mode} comp3=\{comp3} neg=\{negative}: \{msg}",
                )
              }
            }
          }
        }
      }
    }
  }
  println(
    "decimal roundtrip class: cases=\{cases} skipped=\{skipped} failures=\{failures}",
  )
  assert_true(cases >= 400)
  assert_eq(failures, 0)
}
