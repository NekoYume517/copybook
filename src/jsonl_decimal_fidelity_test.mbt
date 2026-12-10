// JSONL 十进制的**原文保真**（CB-44，2026-12-03 第四十三轮审计）
//
// ## 缺陷
//
// `parse_jsonl_row` 用 `@json.parse(line)` 解析每一行，而 core/json 默认
// **只在数值超出 double 精确整数范围时才保留原文**（`preserve_number_repr`
// 默认 false，见 core/json 的 `lex_number_end`）。于是 16 位以上有效数字的
// 十进制在解析时丢掉原文：
//
//   decode 写出   {"R.F":60131688.376183908}      ← `Decimal::to_string` 原文
//   @json.parse   丢掉 repr，只剩 double（约 17 位有效数字，且不唯一）
//   jsonl.mbt     走 `format_json_number(d)` 重新渲染 → 换了一串数字
//   encode        按新数字写字节 → 与原记录**不同**，exit 0、零提示
//
// 危害不是"精度掉了几位"，而是 `decode → JSONL → encode` 这条
// README/API.md 明文承诺的**逐字节往返**在合法的 17/18 位 PIC 上静默失效，
// 而 `verify`（内存路径，不经过 JSON）照旧报 `byte-identical roundtrip`
// —— 两条路径给出互相矛盾的结论，正是 CB-2 / CB-21 同一族缺陷。
//
// ## 为什么只在 ≥16 位发作
//
// double 的十进制往返保证是 15 位有效数字（17 位才唯一）。`9(n)V9(m)` 的
// 总位数 n+m 是 **COBOL 允许到 18** 的存储宽度，与 double 无关 ——
// 项目自己用 `Decimal`（Int64 系数 + scale）承载，本来无损；损坏发生在
// "借用 double 中转"的那一步。

///|
fn decimal_fidelity_layout(pic : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook("01 R.\n  05 F PIC \{pic}.\n"))
}

///|
/// 走完整链路：记录 → JSONL 文本 → 解析回 CellValue → 记录。
fn decimal_fidelity_roundtrip(
  layout : RecordLayout,
  record : Bytes,
) -> Result[Bytes, String] {
  let values = match decode_record(layout, record.exact_view()) {
    Ok(v) => v
    Err(e) => return Err("decode failed: " + e.to_display())
  }
  let jsonl = render_jsonl(layout, [values])
  let lines = jsonl.split("\n").collect()
  if lines.length() == 0 {
    return Err("render_jsonl produced no line")
  }
  let parsed = match parse_jsonl_row(layout, lines[0].to_owned()) {
    Ok(m) => m
    Err(msg) => return Err("parse_jsonl_row failed: " + msg.to_display())
  }
  match encode_record(layout, parsed) {
    Ok(b) => Ok(b)
    Err(e) => Err("encode failed: " + e.to_display())
  }
}

///|
fn decimal_fidelity_nibble(v : Int32) -> String {
  if v < 10 {
    v.to_string()
  } else {
    match v {
      10 => "a"
      11 => "b"
      12 => "c"
      13 => "d"
      14 => "e"
      _ => "f"
    }
  }
}

///|
fn decimal_fidelity_hex(bs : Bytes) -> String {
  let sb = StringBuilder()
  for i = 0; i < bs.length(); i = i + 1 {
    let v = bs[i].to_int()
    sb.write_string(decimal_fidelity_nibble((v >> 4) & 0xF))
    sb.write_string(decimal_fidelity_nibble(v & 0xF))
  }
  sb.to_string()
}

///|
/// 断言「记录 → JSONL → 记录」逐字节还原；失败时把差异打进测试输出。
fn decimal_fidelity_check(pic : String, record : Bytes) -> Unit raise {
  let layout = decimal_fidelity_layout(pic)
  let diff = match decimal_fidelity_roundtrip(layout, record) {
    Ok(b) =>
      match first_diff(record, b) {
        None => None
        Some(off) =>
          Some(
            "PIC \{pic}: JSONL roundtrip changed the record at offset \{off} (in \{decimal_fidelity_hex(record)}, out \{decimal_fidelity_hex(b)})",
          )
      }
    Err(msg) => Some("PIC \{pic}: \{msg}")
  }
  match diff {
    None => inspect(true, content="true")
    Some(msg) => {
      println(msg)
      inspect(false, content="true")
    }
  }
}

///|
/// 17 位 zoned（`S9(8)V9(9)`）：17 位有效数字，double 承载不了。
/// 系数 = 60131688376183908，末字节 C 区号（正号）。
test "JSONL 往返：17 位 zoned 十进制逐字节还原（CB-44）" {
  decimal_fidelity_check(
    "S9(8)V9(9)", b"\xF6\xF0\xF1\xF3\xF1\xF6\xF8\xF8\xF3\xF7\xF6\xF1\xF8\xF3\xF9\xF0\xC8",
  )
}

///|
/// 18 位 zoned（`S9(9)V9(9)`）：COBOL 允许的最大位数。
/// 系数 = 601316883761839088。
test "JSONL 往返：18 位 zoned 十进制逐字节还原（CB-44）" {
  decimal_fidelity_check(
    "S9(9)V9(9)", b"\xF6\xF0\xF1\xF3\xF1\xF6\xF8\xF8\xF3\xF7\xF6\xF1\xF8\xF3\xF9\xF0\xF8\xC8",
  )
}

///|
/// 16 位 zoned（`S9(8)V9(8)`）：double 的 15 位保证已经不够。
test "JSONL 往返：16 位 zoned 十进制逐字节还原（CB-44）" {
  decimal_fidelity_check(
    "S9(8)V9(8)", b"\xF6\xF0\xF1\xF3\xF1\xF6\xF8\xF8\xF3\xF7\xF6\xF1\xF8\xF3\xF9\xC0",
  )
}

///|
/// 同一条缺陷在 COMP-3 上完全一样（同一条 JSONL 文本路径）。
/// `S9(8)V9(9) COMP-3` = ceil((17+1)/2) = 9 字节，系数 60131688376183908。
test "JSONL 往返：17 位 COMP-3 十进制逐字节还原（CB-44）" {
  decimal_fidelity_check(
    "S9(8)V9(9) COMP-3", b"\x06\x01\x31\x68\x83\x76\x18\x39\x0C",
  )
}

///|
/// 边界：15 位仍然无损（double 的十进制往返保证），用来把缺陷范围钉死在
/// "≥16 位有效数字"，避免修复时顺手改坏既有行为。
test "JSONL 往返：15 位 zoned 十进制逐字节还原（边界，修前已成立）" {
  decimal_fidelity_check(
    "S9(7)V9(8)", b"\xF6\xF0\xF1\xF3\xF1\xF6\xF8\xF8\xF3\xF7\xF6\xF1\xF8\xF3\xC9",
  )
}
