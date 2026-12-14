// ============================================================================
// review21 — 第二十一轮评审回归
// ============================================================================

///|
test "review21: long decimal with trailing zeros keeps exact HFP rounding" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 D PIC S9(3) COMP-2.\n"),
  )
  let short = r19_encode_json(layout, "{\"R.D\":\"6.908934844075556e-77\"}").unwrap()
  let long = r19_encode_json(
    layout,
    "{\"R.D\":\"6.908934844075556" + "0".repeat(1100) + "e-77\"}",
  ).unwrap()
  assert_eq(long, short)
  assert_eq(long[7].to_int(), 2)
}

///|
test "review21: HFP COMP-2 consistent precise text keeps original in render" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 D PIC S9(3) COMP-2.\n"),
  )
  let text = "8.000000000000000943689570931383059360086917877197265625"
  let line = "{\"R.D\":\"" +
    text +
    "\",\"__float_hex\":{\"R.D\":\"4180000000000004\"}}"
  let row = parse_jsonl_row(layout, line).unwrap()
  let rendered = render_jsonl(layout, [row]).trim_end().to_string()
  assert_true(rendered.contains(text))
  let again = parse_jsonl_row(layout, rendered).unwrap()
  let b = encode_record(layout, again).unwrap()
  assert_eq(b[b.length() - 1].to_int(), 4)
}

///|
test "review21: render_jsonl omits negative nibble on unsigned non-zero Decimal" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 A PIC 9(3) COMP-3.\n"),
  )
  let d : Decimal = {
    coefficient: 123L,
    scale: 0,
    negative: false,
    sign_nibble: Some(11),
    pad_nibble: None,
    wide_digits: None,
  }
  let row : Map[String, CellValue] = Map([])
  row["R.A"] = Decimal(d)
  let direct = encode_record(layout, row).unwrap()
  let line = render_jsonl(layout, [row])
  assert_false(line.contains("\"sign\""))
  let parsed = parse_jsonl_row(layout, line.trim_end().to_string()).unwrap()
  assert_eq(encode_record(layout, parsed).unwrap(), direct)
}

///|
test "review21: Text NaN uses canonical bits for IEEE COMP-1/COMP-2" {
  let l2 = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 D PIC S9(3) COMP-2.\n"),
    Ieee754,
  )
  let r2 : Map[String, CellValue] = Map([])
  r2["R.D"] = Text("NaN")
  let b2 = encode_record(l2, r2).unwrap()
  assert_eq(b2.to_array(), [
    b'\x7F', b'\xF8', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00',
  ])
  let l1 = compile_layout_with_float_mode(
    parse_copybook("01 R.\n  05 D PIC S9(3) COMP-1.\n"),
    Ieee754,
  )
  let r1 : Map[String, CellValue] = Map([])
  r1["R.D"] = Text("NaN")
  assert_eq(encode_record(l1, r1).unwrap().to_array(), [
    b'\x7F', b'\xC0', b'\x00', b'\x00',
  ])
}

///|
test "review21: template render_table shows runtime ODO columns" {
  let specs = parse_copybook(
    "01 R.\n  05 N PIC 9(3).\n  05 T OCCURS 0 TO 3000000 TIMES DEPENDING ON N.\n    10 A PIC X(2).\n  05 TAIL PIC X(1).\n",
  )
  let counts : Map[String, Int32] = Map([])
  counts["r.t"] = 0
  let tmpl = compile_layout_with_counts(specs, counts)
  let row : Map[String, CellValue] = Map([])
  row["R.N"] = Text("3")
  row["R.T.A(1)"] = Text("AB")
  row["R.T.A(2)"] = Text("CD")
  row["R.T.A(3)"] = Text("EF")
  row["R.TAIL"] = Text("T")
  let table = render_table(tmpl, [row])
  assert_true(table.contains("AB"))
  assert_true(table.contains("CD"))
  assert_true(table.contains("EF"))
}

///|
test "review21: template render_jsonl preserves surplus and encode rejects it" {
  let specs = parse_copybook(
    "01 R.\n  05 N PIC 9(3).\n  05 T OCCURS 0 TO 3000000 TIMES DEPENDING ON N.\n    10 A PIC X(2).\n",
  )
  let counts : Map[String, Int32] = Map([])
  counts["r.t"] = 0
  let tmpl = compile_layout_with_counts(specs, counts)
  let row : Map[String, CellValue] = Map([])
  row["R.N"] = Text("2")
  row["R.T.A(1)"] = Text("AB")
  row["R.T.A(2)"] = Text("CD")
  row["R.T.A(3)"] = Text("EF")
  let line = render_jsonl(tmpl, [row])
  assert_true(line.contains("R.T.A(3)"))
  match encode_record(tmpl, row) {
    Err(e) =>
      assert_true(
        e.to_display().contains("outside the runtime OCCURS DEPENDING ON"),
      )
    Ok(_) => fail("surplus ODO key must be rejected")
  }
}

///|
test "review21: template parse reports ODO count errors, not unknown key" {
  let specs = parse_copybook(
    "01 R.\n  05 N PIC 9(1).\n  05 T OCCURS 0 TO 3000000 TIMES DEPENDING ON N.\n    10 A PIC X(1).\n",
  )
  let counts : Map[String, Int32] = Map([])
  counts["r.t"] = 0
  let tmpl = compile_layout_with_counts(specs, counts)
  let err = match parse_jsonl_row(tmpl, "{\"R.N\":\"x\",\"R.T.A(1)\":\"A\"}") {
    Err(e) => e.to_display()
    Ok(_) => "ok"
  }
  assert_true(err.contains("OCCURS DEPENDING ON"))
  assert_true(err.contains("decimal integer"))
}

///|
test "review21: template bare-name ambiguity is detected from declarations" {
  let specs = parse_copybook(
    "01 R.\n  05 N PIC 9(3).\n  05 T OCCURS 0 TO 3000000 TIMES DEPENDING ON R.N.\n    10 N PIC X(2).\n",
  )
  let counts : Map[String, Int32] = Map([])
  counts["r.t"] = 0
  let tmpl = compile_layout_with_counts(specs, counts)
  let err = match parse_jsonl_row(tmpl, "{\"R.N\":2,\"N\":\"AA\"}") {
    Err(e) => e.to_display()
    Ok(_) => "ok"
  }
  assert_true(err.contains("ambiguous"))
}

///|
test "review21: duplicate fields inside count=0 ODO group are still rejected" {
  let err = r19_layout_err(
    "01 R.\n  05 N PIC 9(1).\n  05 G OCCURS 0 TO 1 TIMES DEPENDING ON N.\n    10 A PIC X(1).\n    10 A PIC X(1).\n  05 T OCCURS 0 TO 3000000 TIMES DEPENDING ON N.\n    15 X PIC X(1).\n",
  )
  assert_true(err.contains("duplicate field path"))
}

///|
test "review21: free-format numeric 88 list line with level-like literal parses" {
  let l = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC 9(6).\n    88 TAG VALUES ARE\n123456 05.\n",
    ),
  )
  assert_eq(l.byte_length, 6)
  let (_, conds, _) = parse_copybook_with_extras(
    "01 R.\n  05 A PIC 9(6).\n    88 TAG VALUES ARE\n123456 1.\n",
  )
  assert_eq(conds[0].values.length(), 2)
}

///|
test "review21: DEPENDING ON qualified FILLER segment is rejected" {
  let err = r19_layout_err(
    "01 R.\n  05 FILLER.\n    10 CNT PIC 9(1).\n  05 T OCCURS 0 TO 5 TIMES DEPENDING ON FILLER.CNT.\n    10 A PIC X(1).\n",
  )
  assert_true(err.contains("FILLER"))
}
