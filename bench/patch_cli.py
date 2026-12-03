"""CLI: use the batch JSONL parser so the layout key index is built once."""

PATH = "cmd/copybook/main.mbt"

OLD = """  // 逐行解析 JSONL → Map[路径, @lib.CellValue]
  let rows : Array[Map[String, @lib.CellValue]] = []
  let lines = text.split("\\n").collect()
  for i = 0; i < lines.length(); i = i + 1 {
"""

NEW = """  // 逐行解析 JSONL → Map[路径, @lib.CellValue]
  //
  // **批量入口**（2026-12-03 性能轮）：`@lib.parse_jsonl_rows` 把「这个布局
  // 允许出现哪些键」的索引建一次，而 `@lib.parse_jsonl_row` 每行建一次。
  // 逐行调用在 5000 行的输入上要重建 5000 遍同一份索引（每遍 = 字段数次
  // 下标剥离 + 三张 map）；批量入口的行为与逐行调用逐字节相同。
  //
  // 报错仍然**带行号**：这里把每行的原始行号一起记下来，解析结果按位置
  // 对回去，所以 `encode: line N: ...` 的 N 与旧实现一致（空行也占一个
  // 位置，因此位置的对应关系是「第 i 个非空行 ↔ 它的源行号」）。
  let rows : Array[Map[String, @lib.CellValue]] = []
  let lines = text.split("\\n").collect()
  let kept : Array[String] = []
  let kept_line_no : Array[Int32] = []
  let kept_has_bom : Array[Bool] = []
  for i = 0; i < lines.length(); i = i + 1 {
"""

OLD2 = """    let trimmed = line.trim(chars=" \\t\\r").to_owned()
    if trimmed.length() == 0 {
      continue
    }
    match @lib.parse_jsonl_row(layout, trimmed) {
      Ok(m) => rows.push(m)
      Err(msg) => {
        // 报错带行号与原因；若这一行开头带 BOM 而其余都正常，说明是编码问题
        diag("encode: line \\{i + 1}: \\{msg}")
        if line.length() > 0 && (line.get_char(0) : Char?) == Some('\\u{FEFF}') {
          diag(
            "encode: line \\{i + 1} starts with a UTF-8 BOM (U+FEFF); save the file as plain UTF-8 without BOM",
          )
        }
        return EXIT_DATA
      }
    }
  }
"""

NEW2 = """    let trimmed = line.trim(chars=" \\t\\r").to_owned()
    if trimmed.length() == 0 {
      continue
    }
    kept.push(trimmed)
    kept_line_no.push(i + 1)
    kept_has_bom.push(
      line.length() > 0 && (line.get_char(0) : Char?) == Some('\\u{FEFF}'),
    )
  }
  let parsed_rows = @lib.parse_jsonl_rows(layout, kept)
  for k = 0; k < parsed_rows.length(); k = k + 1 {
    match parsed_rows[k] {
      Ok(m) => rows.push(m)
      Err(msg) => {
        // 报错带行号与原因；若这一行开头带 BOM 而其余都正常，说明是编码问题
        let line_no = kept_line_no[k]
        diag("encode: line \\{line_no}: \\{msg}")
        if kept_has_bom[k] {
          diag(
            "encode: line \\{line_no} starts with a UTF-8 BOM (U+FEFF); save the file as plain UTF-8 without BOM",
          )
        }
        return EXIT_DATA
      }
    }
  }
"""


def main() -> None:
    with open(PATH, encoding="utf-8") as f:
        s = f.read()
    assert s.count(OLD) == 1, s.count(OLD)
    s = s.replace(OLD, NEW)
    assert s.count(OLD2) == 1, s.count(OLD2)
    s = s.replace(OLD2, NEW2)
    with open(PATH, "w", encoding="utf-8", newline="\n") as f:
        f.write(s)
    print("patched", PATH)


if __name__ == "__main__":
    main()
