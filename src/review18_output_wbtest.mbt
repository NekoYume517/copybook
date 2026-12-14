// ============================================================================
// review18 — 表格显示宽度 / 控制字符转义（白盒）
// ============================================================================

///|
test "review18 F4: combining voiced marks have display width 0" {
  assert_eq(char_display_width('\u{3099}'), 0)
  assert_eq(char_display_width('\u{309A}'), 0)
  assert_eq(char_display_width('\u{0E31}'), 0)
  assert_eq(char_display_width('\u{1CD0}'), 0)
  // 组合符后面的普通字符仍占 1 列
  assert_eq(display_width("\u{304B}\u{3099}"), 2)
}

///|
test "review18 F5: table cell escaping covers C1 controls" {
  assert_eq(escape_cell_controls("\u{009B}"), "\\x9b")
  assert_eq(escape_cell_controls("A\u{0085}B"), "A\\x85B")
  assert_eq(escape_cell_controls("ok"), "ok")
  // 表格渲染端到端：PIC N 的 C1 字符不会以原始 UTF-8 写进 stdout 文本
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC N(2).\n  05 B PIC X(1).\n"),
  )
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Text("\u{009B}A")
  row["R.B"] = Text("X")
  let table = render_table(layout, [row])
  assert_true(table.contains("\\x9b"))
  assert_false(table.contains("\u{009B}"))
}
