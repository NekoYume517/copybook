// ============================================================================
// review22 — 第二十二轮评审回归
// ============================================================================

///|
fn r22_template(cpy : String) -> RecordLayout raise ParseError {
  let specs = parse_copybook(cpy)
  let counts : Map[String, Int32] = Map([])
  counts["r.t"] = 0
  compile_layout_with_counts(specs, counts)
}

///|
test "review22: template bare path/name keys keep the first element value" {
  let tmpl = r22_template(
    "01 R.\n  05 N PIC 9(3).\n  05 T OCCURS 0 TO 3000000 TIMES DEPENDING ON N.\n    10 A PIC X(2).\n  05 TAIL PIC X(1).\n",
  )
  for
    line in [
      "{\"R.N\":2,\"R.T.A\":\"AB\",\"R.TAIL\":\"T\"}", "{\"R.N\":2,\"A\":\"AB\",\"R.TAIL\":\"T\"}",
    ] {
    let row = parse_jsonl_row(tmpl, line).unwrap()
    assert_true(row.contains("R.T.A(1)"))
    let parsed_bytes = encode_record(tmpl, row).unwrap()
    // A(1)=AB（C1C2），A(2) 未给保持空格（4040），TAIL=T
    assert_eq(parsed_bytes.to_array(), [
      b'\xF0', b'\xF0', b'\xF2', b'\xC1', b'\xC2', b'\x40', b'\x40', b'\xE3',
    ])
  }
}

///|
test "review22: template surplus key survives render and parse, encode reports surplus" {
  let tmpl = r22_template(
    "01 R.\n  05 N PIC 9(3).\n  05 T OCCURS 0 TO 5 TIMES DEPENDING ON N.\n    10 A PIC X(2).\n  05 TAIL PIC X(1).\n",
  )
  let row : Map[String, CellValue] = Map([])
  row["R.N"] = Text("2")
  row["R.T.A(1)"] = Text("AB")
  row["R.T.A(2)"] = Text("CD")
  row["R.T.A(3)"] = Text("EF")
  row["R.TAIL"] = Text("T")
  let line = render_jsonl(tmpl, [row])
  assert_true(line.contains("R.T.A(3)"))
  let parsed = parse_jsonl_row(tmpl, line.trim_end().to_string()).unwrap()
  assert_true(parsed.contains("R.T.A(3)"))
  match encode_record(tmpl, parsed) {
    Err(e) =>
      assert_true(
        e.to_display().contains("outside the runtime OCCURS DEPENDING ON"),
      )
    Ok(_) => fail("surplus key accepted")
  }
}

///|
test "review22: render_jsonl keeps declared keys when ODO recompile fails" {
  let tmpl = r22_template(
    "01 R.\n  05 N PIC 9(1).\n  05 T OCCURS 0 TO 5 TIMES DEPENDING ON N.\n    10 A PIC X(2).\n",
  )
  let row : Map[String, CellValue] = Map([])
  row["R.N"] = Text("x")
  row["R.T.A(1)"] = Text("AB")
  let line = render_jsonl(tmpl, [row])
  assert_true(line.contains("R.T.A(1)"))
  assert_true(line.contains("AB"))
}

///|
test "review22: equivalent spelling of HFP display text keeps raw bytes" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 D PIC S9(3) COMP-2.\n"),
  )
  let line = "{\"R.D\":\"6.9089348440755560e-77\",\"__float_hex\":{\"R.D\":\"0180000000000000\"}}"
  let row = parse_jsonl_row(layout, line).unwrap()
  let b = encode_record(layout, row).unwrap()
  assert_eq(b.to_array(), [
    b'\x01', b'\x80', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00',
  ])
}

///|
test "review22: template missing ODO object reports a count error" {
  let tmpl = r22_template(
    "01 R.\n  05 N PIC 9(3).\n  05 T OCCURS 0 TO 5 TIMES DEPENDING ON N.\n    10 A PIC X(2).\n",
  )
  let err = match parse_jsonl_row(tmpl, "{\"R.T.A(1)\":\"AB\"}") {
    Err(e) => e.to_display()
    Ok(_) => "ok"
  }
  assert_true(err.contains("OCCURS DEPENDING ON"))
  assert_true(err.contains("missing"))
}
