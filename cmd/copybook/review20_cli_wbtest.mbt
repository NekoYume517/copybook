// ============================================================================
// review20 — CLI ODO 上界 > 摊平预算、运行期 count 很小
// ============================================================================

///|
test "review20 CLI: big ODO upper bound loads via runtime template for decode/verify/encode" {
  let cpy = "_r20_bigodo.cpy"
  let dat = "_r20_bigodo.dat"
  let js = "_r20_bigodo.jsonl"
  let out = "_r20_bigodo.out"
  @fs.write_string_to_file(
    cpy, "01 R.\n  05 N PIC 9(1).\n  05 T OCCURS 0 TO 3000000 TIMES DEPENDING ON N.\n    10 A PIC X(1).\n",
  ) catch {
    _ => ()
  }
  @fs.write_bytes_to_file(dat, b"\xF2\xC1\xC2") catch {
    _ => ()
  }
  @fs.write_string_to_file(
    js, "{\"R.N\":2,\"R.T.A(1)\":\"A\",\"R.T.A(2)\":\"B\"}\n",
  ) catch {
    _ => ()
  }
  let base : Options = {
    copybook: Some(cpy),
    data: Some(dat),
    json: None,
    out: None,
    format: "jsonl",
    record_length: None,
    float_mode: @lib.Hfp,
    given: [],
  }
  // decode
  let prev = diag_capture_begin()
  let decode_code = cmd_decode(base, test_out)
  let decode_diags = diag_capture_end(prev)
  assert_eq(decode_code, 0)
  for d in decode_diags {
    assert_false(d.contains("flattening limit"))
  }
  // verify
  let prev2 = diag_capture_begin()
  let verify_code = cmd_verify(base, test_out)
  let verify_diags = diag_capture_end(prev2)
  assert_eq(verify_code, 0)
  assert_true(verify_diags.any(fn(d) { d.contains("1 record(s) OK") }))
  // encode
  let enc : Options = { ..base, data: None, json: Some(js), out: Some(out), }
  let encode_code = cmd_encode(enc, test_out)
  assert_eq(encode_code, 0)
  let written = @fs.read_file_to_bytes(out)
  assert_eq(written.to_array(), [b'\xF2', b'\xC1', b'\xC2'])
  for p in [cpy, dat, js, out] {
    @fs.remove_file(p) catch {
      _ => ()
    }
  }
}
