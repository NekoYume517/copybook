"""Replace per-nibble String allocation in hex rendering with direct char writes.

`hex_lower(v)` returned a fresh String for every nibble (v.to_string() for
0..9), and every hex-rendering call site invoked it twice per byte. A 2000-byte
hole therefore allocated ~4000 strings per record; `__filler_hex`/`__tail_hex`
carrying a large FILLER region made that the dominant cost of decoding those
layouts.

`write_hex_byte` writes the two characters straight into the StringBuilder.
Output is byte-identical (same lowercase digits, same order).
"""

PATH = "src/output.mbt"

OLD_HEXLOWER = """///|
fn hex_lower(v : Int32) -> String {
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
"""

NEW_HEXLOWER = """///|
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
"""

OLD_LOWER_CALLS = [
    # cell_to_json: Bytes branch
    ("""    Bytes(bs) => {
      let sb = StringBuilder()
      for i = 0; i < bs.length(); i = i + 1 {
        let v = bs[i].to_int()
        let hi = (v >> 4) & 0xF
        let lo = v & 0xF
        sb.write_string(hex_lower(hi))
        sb.write_string(hex_lower(lo))
      }
      Json::string(sb.to_string())
    }""",
     """    Bytes(bs) => {
      let sb = StringBuilder()
      for i = 0; i < bs.length(); i = i + 1 {
        write_hex_byte(sb, bs[i].to_int())
      }
      Json::string(sb.to_string())
    }"""),
    # bytes_to_hex_lower
    ("""fn bytes_to_hex_lower(bs : Bytes) -> String {
  let sb = StringBuilder()
  for i = 0; i < bs.length(); i = i + 1 {
    let v = bs[i].to_int()
    sb.write_string(hex_lower((v >> 4) & 0xF))
    sb.write_string(hex_lower(v & 0xF))
  }
  sb.to_string()
}""",
     """fn bytes_to_hex_lower(bs : Bytes) -> String {
  let sb = StringBuilder()
  for i = 0; i < bs.length(); i = i + 1 {
    write_hex_byte(sb, bs[i].to_int())
  }
  sb.to_string()
}"""),
    # layout_tail_gap_bytes inner loop
    ("""  for (s, e) in gaps {
    for i = s; i < e; i = i + 1 {
      let v = record[i].to_int()
      any = true
      sb.write_string(hex_lower((v >> 4) & 0xF))
      sb.write_string(hex_lower(v & 0xF))
    }
  }
  if !any {
    return None
  }
  Some((sb.to_string(), gaps))
}

///|
/// 中部空洞旁路（P1-2）""",
     """  for (s, e) in gaps {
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

///|
/// 中部空洞旁路（P1-2）"""),
    # layout_filler_gap_bytes inner loop (the last one)
    ("""  for (s, e) in gaps {
    for i = s; i < e; i = i + 1 {
      let v = record[i].to_int()
      any = true
      sb.write_string(hex_lower((v >> 4) & 0xF))
      sb.write_string(hex_lower(v & 0xF))
    }
  }
  if !any {
    return None
  }
  Some((sb.to_string(), gaps))
}
""",
     """  for (s, e) in gaps {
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
"""),
]


def main() -> None:
    with open(PATH, encoding="utf-8") as f:
        s = f.read()
    assert s.count(OLD_HEXLOWER) == 1, s.count(OLD_HEXLOWER)
    s = s.replace(OLD_HEXLOWER, NEW_HEXLOWER)
    for old, new in OLD_LOWER_CALLS:
        assert s.count(old) == 1, (s.count(old), old[:70])
        s = s.replace(old, new)
    with open(PATH, "w", encoding="utf-8", newline="\n") as f:
        f.write(s)
    print("patched", PATH)


if __name__ == "__main__":
    main()
