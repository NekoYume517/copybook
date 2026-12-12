// 第十轮评审（CLI/使用面）两条使用面的锁：
//
// 1. `decode` 的逐记录错误要带记录号（`verify` 一直带，`decode` 不带）；
// 2. `--format table` 与 `--format jsonl` 一样不许在末尾多一行空行。

///|
test "review10: first_failing_record 报出第一条坏记录的下标" {
  let layout = @lib.compile_layout(
    @lib.parse_copybook("01 R.\n  05 N PIC 9(2).\n"),
  )
  // 两条 2 字节记录：第一条合法（F1 F2），第二条末字节区号是 2（非法）
  let data : Bytes = b"\xF1\xF2\xF3\x25"
  match first_failing_record(layout, data, 2) {
    Some((idx, e)) => {
      inspect(idx, content="1")
      assert_true(e.to_display().contains("invalid numeric"))
    }
    None => fail("second record must be reported as failing")
  }
}

///|
test "review10: 全部记录都能解时 first_failing_record 返回 None" {
  let layout = @lib.compile_layout(
    @lib.parse_copybook("01 R.\n  05 N PIC 9(2).\n"),
  )
  let data : Bytes = b"\xF1\xF2\xF3\xF4"
  assert_true(first_failing_record(layout, data, 2) is None)
  // 尾残片不是「某条记录解不出」，不该伪造一个记录号
  let data2 : Bytes = b"\xF1\xF2\xF3\xF4\xF5"
  assert_true(first_failing_record(layout, data2, 2) is None)
}

///|
test "review10: 去掉末尾恰好一个换行（渲染器自带 \n，println 再补一个）" {
  inspect(strip_one_trailing_newline("a\nb\n"), content="a\nb")
  inspect(strip_one_trailing_newline("a\nb"), content="a\nb")
  inspect(strip_one_trailing_newline(""), content="")
  inspect(strip_one_trailing_newline("\n"), content="")
  // 只去一个：`a\n\n` 是「一行空行」的语义，不能被吞成 `a`
  inspect(strip_one_trailing_newline("a\n\n"), content="a\n")
}

///|
test "review10: 表格输出经过 CLI 处理后恰好 N 行（不再多一个空行）" {
  // 表格渲染器以 `\n` 结尾，CLI 的 `println` 再补一个 → 修复前末尾多一行空行，
  // 与 `--format jsonl`（早就剥过一个）不一致。这里锁住纯函数契约：
  // 剥掉恰好一个换行后，行数与数据行数一致。
  inspect(
    strip_one_trailing_newline("NAME\n----\nAB\n"),
    content="NAME\n----\nAB",
  )
}
