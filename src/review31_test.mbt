// ============================================================================
// review31 — 第三十一轮评审回归
// ============================================================================

///|
test "review31: ODO group with multiple leaves keeps occurrence-major table columns" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 1 TO 3 TIMES DEPENDING ON CNT.\n    10 A PIC X(1).\n    10 B PIC X(1).\n  05 Z PIC X(1).\n",
    ),
  )
  let row : Map[String, CellValue] = Map([])
  row["R.CNT"] = Text("2")
  row["R.T.A(1)"] = Text("A")
  row["R.T.B(1)"] = Text("B")
  row["R.T.A(2)"] = Text("C")
  row["R.T.B(2)"] = Text("D")
  row["R.Z"] = Text("Z")
  let table = render_table(layout, [row])
  assert_true(table.contains("A  B  C  D"))
  assert_false(table.contains("A  C"))
}
