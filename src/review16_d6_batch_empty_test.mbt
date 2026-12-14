// D6（contradiction）：`decode_records(layout, b"", n)` 返回 `Ok([])`。
//
// `decode_record(l, b"")` → `Err(record too short: expected 5 bytes, got 0)`，
// 而 `decode_records(l, b"", 5)` → `Ok(len=0)`：`0 % n == 0` 让空缓冲绕过了
// 残缺判据。API.md 的残缺口径表要求 `total < record_length → RecordTooShort`，
// CLI 对空数据文件也 exit 1 —— 库和它自己的 CLI 对同一份输入给出相反结论。
//
// 另一半：`record_length <= 0` 旧实现借用 `RecordTooShort(layout.byte_length, 0)`，
// 把「参数非法」说成「记录太短」（`expected 4 bytes, got 0` 会让用户去查数据
// 文件，而真正的毛病是命令行把一个非正数当成了记录长度）。现在它是独立类别
// `InvalidRecordLength(record_length, layout_byte_length)`。

///|
fn r16d6_layout() -> RecordLayout raise ParseError {
  compile_layout(parse_copybook("01 R.\n  05 A PIC X(4).\n"))
}

///|
test "review16 D6: empty data is RecordTooShort, exactly like decode_record" {
  let layout = r16d6_layout()
  // 单条入口的口径（已经是这个结论）
  match decode_record(layout, b"") {
    Err(RecordTooShort(expected, actual)) => {
      assert_eq(expected, 4)
      assert_eq(actual, 0)
    }
    _ => abort("decode_record must report RecordTooShort for empty data")
  }
  // 批量入口必须同口径（修复前：Ok([])）
  match decode_records(layout, b"", 4) {
    Err(RecordTooShort(expected, actual)) => {
      assert_eq(expected, 4)
      assert_eq(actual, 0)
    }
    Err(e) => abort("expected RecordTooShort, got: " + e.to_display())
    Ok(rows) =>
      abort(
        "empty data must not decode as Ok: len=" + rows.length().to_string(),
      )
  }
}

///|
test "review16 D6: an empty buffer is never a successful decode of zero records" {
  // 记录长度大于 0、数据为 0 字节：连一条记录都装不满 —— 这不是「成功解码
  // 了 0 条记录」。CLI 已经这么判（空文件 exit 1），库不能再放行。
  let layout = r16d6_layout()
  // 记录长度短于布局时，先命中既有的「记录太短」判据（expected=布局长度、
  // actual=传入的记录长度），那是另一个结论，单独锁在下面。
  match decode_records(layout, b"", 1) {
    Err(RecordTooShort(expected, actual)) => {
      assert_eq(expected, 4)
      assert_eq(actual, 1)
    }
    Err(e) => abort("expected RecordTooShort, got: " + e.to_display())
    Ok(_) => abort("empty data must not decode as Ok")
  }
  let ns : Array[Int32] = [4, 5, 400]
  for n in ns {
    match decode_records(layout, b"", n) {
      Err(RecordTooShort(expected, actual)) => {
        assert_eq(expected, n)
        assert_eq(actual, 0)
      }
      Err(e) =>
        abort(
          "expected RecordTooShort for n=" +
          n.to_string() +
          ", got: " +
          e.to_display(),
        )
      Ok(rows) =>
        abort(
          "empty data must fail for n=" +
          n.to_string() +
          ", got len=" +
          rows.length().to_string(),
        )
    }
  }
}

///|
test "review16 D6: record_length 0 is an illegal parameter, not a short record" {
  let layout = r16d6_layout()
  match decode_records(layout, b"", 0) {
    Err(InvalidRecordLength(bad, layout_len)) => {
      assert_eq(bad, 0)
      assert_eq(layout_len, 4)
    }
    Err(e) => abort("expected InvalidRecordLength, got: " + e.to_display())
    Ok(_) => abort("record_length 0 must be rejected")
  }
  // 有数据时同样是参数非法（不能因为「能整除」就放行）
  match decode_records(layout, b"\xC1\xC2\xC3\xC4", 0) {
    Err(InvalidRecordLength(bad, _)) => assert_eq(bad, 0)
    Err(e) => abort("expected InvalidRecordLength, got: " + e.to_display())
    Ok(_) => abort("record_length 0 must be rejected even with data")
  }
}

///|
test "review16 D6: a negative record length is an illegal parameter too" {
  let layout = r16d6_layout()
  match decode_records(layout, b"", -1) {
    Err(InvalidRecordLength(bad, _)) => assert_eq(bad, -1)
    Err(e) => abort("expected InvalidRecordLength, got: " + e.to_display())
    Ok(_) => abort("record_length -1 must be rejected")
  }
  // 文案要指向「参数」而不是「数据太短」
  let msg = DecodeError::InvalidRecordLength(0, 4).to_display()
  assert_true(msg.contains("record length"))
  assert_false(msg.contains("record too short"))
}

///|
test "review16 D6: the non-empty contract is untouched" {
  // 反向锁：完整记录、残缺尾记录、记录长小于布局的既有结论都不变。
  let layout = r16d6_layout()
  let rows = match
    decode_records(layout, b"\xC1\xC2\xC3\xC4\xC1\xC2\xC3\xC4", 4) {
    Ok(r) => r
    Err(e) => abort("2 full records must decode: " + e.to_display())
  }
  assert_eq(rows.length(), 2)
  match decode_records(layout, b"\xC1\xC2\xC3\xC4\xC5", 4) {
    Err(RecordRemainder(5, 4, 1)) => ()
    _ => abort("5 bytes with record length 4 must be RecordRemainder")
  }
  match decode_records(layout, b"\xC1\xC2", 2) {
    Err(RecordTooShort(4, 2)) => ()
    _ => abort("record_length < layout.byte_length must be RecordTooShort")
  }
}
