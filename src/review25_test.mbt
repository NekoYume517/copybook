// ============================================================================
// review25 — 第二十五轮评审回归
// ============================================================================

///|
fn r25_template(cpy : String) -> RecordLayout raise ParseError {
  let specs = parse_copybook(cpy)
  let counts : Map[String, Int32] = Map([])
  counts["r.t"] = 0
  compile_layout_with_counts(specs, counts)
}

///|
test "review25: encode_record rejects bare ODO alias values at count=0" {
  let tmpl = r25_template(
    "01 R.\n  05 N PIC 9(3).\n  05 T OCCURS 0 TO 5 TIMES DEPENDING ON N.\n    10 A PIC X(2).\n  05 TAIL PIC X(1).\n",
  )
  for key in ["A", "R.T.A"] {
    let row : Map[String, CellValue] = Map([])
    row["R.N"] = Text("0")
    row[key] = Text("AA")
    row["R.TAIL"] = Text("T")
    match encode_record(tmpl, row) {
      Err(e) =>
        assert_true(
          e.to_display().contains("outside the runtime OCCURS DEPENDING ON"),
        )
      Ok(_) => fail("bare ODO alias value silently dropped at count=0: " + key)
    }
  }
}

///|
test "review25: encode_record uses bare ODO alias values at count=1" {
  let tmpl = r25_template(
    "01 R.\n  05 N PIC 9(3).\n  05 T OCCURS 0 TO 5 TIMES DEPENDING ON N.\n    10 A PIC X(2).\n  05 TAIL PIC X(1).\n",
  )
  let row : Map[String, CellValue] = Map([])
  row["R.N"] = Text("1")
  row["A"] = Text("AA")
  row["R.TAIL"] = Text("T")
  let b = encode_record(tmpl, row).unwrap()
  assert_eq(b.to_array(), [b'\xF0', b'\xF0', b'\xF1', b'\xC1', b'\xC1', b'\xE3'])
}
