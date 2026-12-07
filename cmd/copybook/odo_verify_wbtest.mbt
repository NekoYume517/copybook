// 2026-12-04 ODO 闭环回归：`verify` 的默认 record length 不能取静态上界。
//
// 修复前实测：
//   odo.cpy 静态布局 9（OCCURS 1 TO 5 的上界）
//   odo.dat 6 字节（CNT=02、T=A,B、TAIL=CD）
//   verify → "data length 6 is not a multiple of record length 9", exit 1
//
// 修复后：`record_length_for_data` 按第一条记录的对象值重编译，实际长度
// 6；6 字节数据必须 1 record OK、exit 0。

///|
test "ODO: verify uses the runtime record length (6 bytes, exit 0)" {
  let cpy = "_odo_verify.cpy"
  @fs.write_string_to_file(
    cpy, "01 R.\n  05 CNT PIC 9(2).\n  05 T OCCURS 1 TO 5 TIMES DEPENDING ON CNT.\n    10 X PIC X(1).\n  05 TAIL PIC X(2).\n",
  ) catch {
    _ => ()
  }
  @fs.write_bytes_to_file(cpy + ".dat", b"\xF0\xF2\xC1\xC2\xC3\xC4") catch {
    _ => ()
  }
  let (code, lines) = cb28_run(cmd_verify, cb28_opts(cpy, "jsonl"), cpy)
  inspect(code, content="0")
  assert_true(
    cb28_has(lines, "verify: 1 record(s) OK, byte-identical roundtrip"),
  )
}
