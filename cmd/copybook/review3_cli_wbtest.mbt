// 2026-12-10 第三轮复审回归：CLI `--` 结束选项（POSIX 惯例）。
//
// 修复前：`copybook layout --copybook=x --` → `unknown option '--'`（exit 2）。
// `--` 应作为「选项结束」标记被接受；其后若还有 token 则因为没有位置参数
// 而报「多余参数」。

///|
test "复审3: CLI 接受结尾的 -- 终止符" {
  match parse_options(["--copybook=x", "--"]) {
    Ok(_) => ()
    Err(e) => fail("trailing '--' must be accepted, got: \{e}")
  }
}

///|
test "复审3: -- 之后的 token 被当作多余位置参数报错" {
  match parse_options(["--", "stray"]) {
    Ok(_) => fail("token after '--' must be rejected")
    Err(e) => assert_true(e.contains("--") || e.contains("positional"))
  }
}
