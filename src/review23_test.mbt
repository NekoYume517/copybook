// ============================================================================
// review23 — 第二十三轮评审回归
// ============================================================================

///|
test "review23: non-canonical indexed keys (case / leading zero) are rejected" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(2) OCCURS 2 TIMES.\n  05 T PIC X(1).\n"),
  )
  for
    line in [
      "{\"r.a(1)\":\"AB\",\"R.T\":\"T\"}", "{\"R.A(01)\":\"AB\",\"R.T\":\"T\"}",
      "{\"R.A\":\"AB\",\"r.a\":\"CD\",\"R.T\":\"T\"}",
    ] {
    match parse_jsonl_row(layout, line) {
      Err(e) => assert_true(e.to_display().contains("unknown field key"))
      Ok(_) => fail("non-canonical key accepted: " + line)
    }
  }
  let ok = parse_jsonl_row(layout, "{\"R.A(1)\":\"AB\",\"R.T\":\"T\"}").unwrap()
  let b = encode_record(layout, ok).unwrap()
  assert_eq(b.to_array(), [b'\xC1', b'\xC2', b'\x40', b'\x40', b'\xE3'])
}

///|
test "review23: template rejects lowercase ODO object consistently with static layout" {
  let specs = parse_copybook(
    "01 R.\n  05 N PIC 9(3).\n  05 T OCCURS 0 TO 5 TIMES DEPENDING ON N.\n    10 A PIC X(2).\n  05 TAIL PIC X(1).\n",
  )
  let static_layout = compile_layout(specs)
  let counts : Map[String, Int32] = Map([])
  counts["r.t"] = 0
  let tmpl = compile_layout_with_counts(specs, counts)
  let line = "{\"r.n\":2,\"R.T.A(1)\":\"AB\",\"R.TAIL\":\"T\"}"
  match parse_jsonl_row(static_layout, line) {
    Err(_) => ()
    Ok(_) => fail("static layout accepted lowercase ODO object")
  }
  match parse_jsonl_row(tmpl, line) {
    Err(_) => ()
    Ok(_) => fail("template layout accepted lowercase ODO object")
  }
}

///|
test "review23: FILLER-only ODO template validates counts at parse time" {
  let specs = parse_copybook(
    "01 R.\n  05 N PIC 9(3).\n  05 T OCCURS 0 TO 3 TIMES DEPENDING ON N.\n    10 FILLER PIC X(1).\n  05 TAIL PIC X(1).\n",
  )
  let counts : Map[String, Int32] = Map([])
  counts["r.t"] = 0
  let tmpl = compile_layout_with_counts(specs, counts)
  match parse_jsonl_row(tmpl, "{\"R.TAIL\":\"T\"}") {
    Err(e) => assert_true(e.to_display().contains("OCCURS DEPENDING ON"))
    Ok(_) => fail("missing ODO object accepted on FILLER-only template")
  }
  match parse_jsonl_row(tmpl, "{\"R.N\":9,\"R.TAIL\":\"T\"}") {
    Err(e) => assert_true(e.to_display().contains("outside the declared range"))
    Ok(_) => fail("out-of-range ODO count accepted on FILLER-only template")
  }
}

///|
test "review23: render_jsonl alias mapping prefers explicit indexed key deterministically" {
  let specs = parse_copybook(
    "01 R.\n  05 N PIC 9(3).\n  05 T OCCURS 0 TO 5 TIMES DEPENDING ON N.\n    10 A PIC X(2).\n  05 TAIL PIC X(1).\n",
  )
  let counts : Map[String, Int32] = Map([])
  counts["r.t"] = 0
  let tmpl = compile_layout_with_counts(specs, counts)
  let row1 : Map[String, CellValue] = Map([])
  row1["R.N"] = Text("0")
  row1["A"] = Text("AA")
  row1["R.T.A(1)"] = Text("EX")
  row1["R.TAIL"] = Text("T")
  let row2 : Map[String, CellValue] = Map([])
  row2["R.N"] = Text("0")
  row2["R.T.A(1)"] = Text("EX")
  row2["A"] = Text("AA")
  row2["R.TAIL"] = Text("T")
  for row in [row1, row2] {
    let line = render_jsonl(tmpl, [row])
    assert_true(line.contains("\"R.T.A(1)\":\"EX\""))
    assert_false(line.contains("\"R.T.A(1)\":\"AA\""))
    let table = render_table(tmpl, [row])
    assert_true(table.contains("EX"))
  }
}
