// 第九轮评审（2026-12-12）：`PIC X/A` 的两条写出失败被报成 "invalid numeric"。
//
// ## 缺陷形态
//
// `encode_text` 是**纯文本**字段的字节写出，字段里没有数字半字节。旧实现把
// 两条失败都塞进 `InvalidNumeric`，于是 CLI 打印：
//
//   $ copybook encode --copybook r.cpy --json c1.jsonl --out c.dat
//   encode: invalid numeric at offset 0: text contains characters not
//   representable in cp037 EBCDIC
//
//   $ copybook encode --copybook r.cpy --json c3.jsonl --out c.dat
//   encode: invalid numeric at offset 0: text length 7 exceeds field width 4
//
// 第二句甚至自相矛盾（"numeric" 与 "text" 同时出现在一句里）。这与 0.1.12
// 修掉的 NATIONAL（`InvalidNational`）是**同一个根因**：类别把排查方向指错。
// 更糟的是 `TextNotEncodable` 就在同函数里五行之外用着（不可打印码点那一支），
// 同一个函数里两套类别本身就不一致。
//
// 这两条路径的**文案**此前零覆盖，且在 `src/encode_test.mbt:247` 里那条
// 「文本超长报错不截断」**把错误类别本身锁死成 `InvalidNumeric`** —— 等于
// 把缺陷写成契约，回归再全绿也发现不了它。本轮连同那条断言一起改。
//
// 反证：把 `encode.mbt` 的这两处改回 `InvalidNumeric`，下面三条立刻红。

///|
fn tfe_layout(cb : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(cb))
}

///|
fn tfe_row(k : String, v : CellValue) -> Map[String, CellValue] {
  let row : Map[String, CellValue] = Map([])
  row[k] = v
  row
}

///|
test "review9: 文本超宽报 TextNotEncodable，不报 invalid numeric" {
  let layout = tfe_layout("01 R.\n  05 A PIC X(4).\n")
  let row = tfe_row("R.A", Text("TOOLONG"))
  match encode_record(layout, row) {
    Err(TextNotEncodable(offset, detail)) => {
      inspect(offset, content="0")
      // 文案必须说清是哪一段、多长、多宽
      assert_true(detail.contains("R.A"))
      assert_true(detail.contains("7"))
      assert_true(detail.contains("4"))
    }
    Err(e) => fail("expected TextNotEncodable, got \{e.to_display()}")
    Ok(_) => fail("encode must reject an over-wide text value")
  }
}

///|
test "review9: cp037 表外字符报 TextNotEncodable，不报 invalid numeric" {
  let layout = tfe_layout("01 R.\n  05 A PIC X(4).\n")
  let row = tfe_row("R.A", Text("中文字"))
  match encode_record(layout, row) {
    Err(TextNotEncodable(offset, detail)) => {
      inspect(offset, content="0")
      assert_true(detail.contains("R.A"))
      assert_true(detail.contains("cp037"))
    }
    Err(e) => fail("expected TextNotEncodable, got \{e.to_display()}")
    Ok(_) => fail("encode must reject a value cp037 cannot represent")
  }
}

///|
test "review9: 两条文本错误的 CLI 文案都不含 invalid numeric" {
  // 锁的是**用户可见的那句**：`to_display` 的前缀决定用户先看哪个方向。
  let layout = tfe_layout("01 R.\n  05 A PIC X(4).\n")
  let wide = match encode_record(layout, tfe_row("R.A", Text("TOOLONG"))) {
    Err(e) => e.to_display()
    Ok(_) => ""
  }
  let repr = match encode_record(layout, tfe_row("R.A", Text("中文字"))) {
    Err(e) => e.to_display()
    Ok(_) => ""
  }
  assert_true(wide.has_prefix("text is not encodable at offset 0: "))
  assert_true(repr.has_prefix("text is not encodable at offset 0: "))
  assert_false(wide.contains("invalid numeric"))
  assert_false(repr.contains("invalid numeric"))
}
