// D5（silent-wrong）：`render_jsonl` 静默丢掉 ODO 富余元素键。
//
// ```cobol
// 01  R.
//     05  CNT  PIC 9(1).
//     05  T    OCCURS 0 TO 3 TIMES DEPENDING ON CNT.
//         10  X  PIC X(1).
//     05  TAIL PIC X(1).
// ```
//
// 行 `{"R.CNT":"0","R.T.X(1)":"Q","R.TAIL":"T"}`（CNT=0，所以 `T` 一个元素都不存在）：
//
//     render_jsonl  → {"R.CNT":0,"R.TAIL":"T"}          ← Q 消失，无错误通道
//     render_table  → 仍印 Q                            ← 两个渲染器相反
//     encode_record → Err(… 'R.T.X(1)' lies outside the runtime OCCURS
//                          DEPENDING ON count 0 … surplus ones are REFUSED)
//
// 仓库自己的判据（`check_odo_surplus_keys`，第十二轮 E4）是：静态有、运行期
// 没有的键必须**显式失败**。render_jsonl 却把它删掉，于是「导出再导回」这条链
// 把一条会被拒绝的行洗成一条**能被接受**的行 —— 数据静默改变且不带错。
//
// 修法：`render_jsonl` 在 ODO 分支上对该行做一次与 `check_odo_surplus_keys`
// 同源的普通键对账，富余键**按原值写进输出**，把判决留给 encode 已有的报错。

///|
fn r16d5_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n    10 X PIC X(1).\n  05 TAIL PIC X(1).\n",
    ),
  )
}

///|
test "review16 D5: a surplus ODO element key survives render_jsonl" {
  let layout = r16d5_layout()
  let line = "{\"R.CNT\":\"0\",\"R.T.X(1)\":\"Q\",\"R.TAIL\":\"T\"}"
  let row = match parse_jsonl_row(layout, line) {
    Ok(m) => m
    Err(e) => abort("parse_jsonl_row failed: " + e.to_display())
  }
  let out = render_jsonl(layout, [row])
  if !out.contains("R.T.X(1)") {
    abort("render_jsonl silently dropped a surplus ODO key: " + out)
  }
  if !out.contains("Q") {
    abort("the surplus value must be carried, not replaced: " + out)
  }
  // TAIL 与 CNT 仍在（不能为了带 Q 而打乱别的键）
  assert_true(out.contains("R.TAIL"))
  assert_true(out.contains("R.CNT"))
}

///|
test "review16 D5: render → parse → encode reaches the same verdict as the original row" {
  let layout = r16d5_layout()
  let line = "{\"R.CNT\":\"0\",\"R.T.X(1)\":\"Q\",\"R.TAIL\":\"T\"}"
  let row = match parse_jsonl_row(layout, line) {
    Ok(m) => m
    Err(e) => abort("parse_jsonl_row failed: " + e.to_display())
  }
  // 原行的判决：Err（富余键）
  assert_true(encode_record(layout, row) is Err(_))
  // 往返一圈之后的判决必须相同（修复前是 Ok，富余键被静默洗掉）
  let exported = render_jsonl(layout, [row]).trim_end().to_string()
  let reparsed = match parse_jsonl_row(layout, exported) {
    Ok(m) => m
    Err(e) => abort("re-parse failed: " + e.to_display())
  }
  match encode_record(layout, reparsed) {
    Err(e) => assert_true(e.to_display().contains("R.T.X(1)"))
    Ok(_) =>
      abort("surplus key survived into a row that encodes cleanly: " + exported)
  }
}

///|
test "review16 D5: the table and the JSONL now agree on the surplus column" {
  let layout = r16d5_layout()
  let line = "{\"R.CNT\":\"0\",\"R.T.X(1)\":\"Q\",\"R.TAIL\":\"T\"}"
  let row = match parse_jsonl_row(layout, line) {
    Ok(m) => m
    Err(e) => abort("parse_jsonl_row failed: " + e.to_display())
  }
  let table = render_table(layout, [row])
  assert_true(table.contains("Q"))
  assert_true(render_jsonl(layout, [row]).contains("Q"))
}

///|
test "review16 D5: an in-range ODO row is untouched (no invented keys)" {
  // 反向锁：CNT=1 时 R.T.X(1) 是**运行期存在**的键，走正常字段路径。
  // 且不能因为这次改动把 R.T.X(2)/(3) 这类不存在的元素也写出来。
  let layout = r16d5_layout()
  let line = "{\"R.CNT\":\"1\",\"R.T.X(1)\":\"Q\",\"R.TAIL\":\"T\"}"
  let row = match parse_jsonl_row(layout, line) {
    Ok(m) => m
    Err(e) => abort("parse_jsonl_row failed: " + e.to_display())
  }
  let out = render_jsonl(layout, [row])
  assert_true(out.contains("\"R.T.X(1)\":\"Q\""))
  assert_false(out.contains("R.T.X(2)"))
  assert_true(encode_record(layout, row) is Ok(_))
}
