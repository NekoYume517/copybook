// 第十轮评审（消费者使用面）：`CellValue` 缺 `Show`，`decode_record` 的结果打不出来。
//
// ## 缺陷形态（修复前）
//
// `decode_record` 返回 `Map[String, CellValue]`，而 `Map` 的 `Show` 要求元素
// 也实现 `Show`。旧实现只有 `to_display` 这个**方法**、没有 trait 实现：
//
//     let row = @copybook.decode_record(layout, bytes)
//     println(row)
//     → error [4018]: Type CellValue does not implement trait Show: no `impl` is defined
//       note: this constraint is required by `impl` of Show for type Map …
//
// 这条错误只提 `Map` 的约束，看不出该调什么。README 里那段库用法在真实消费者
// 工程里逐字复制是跑不通的（第十轮实测，见 findings/cli.md F7）。
//
// 这一条同时是**测试判据的缺口**：库里 995 条测试都在测「值对不对」，没有一条
// 测「消费者拿到这个类型能不能用」。

///|
test "review10: 解码结果（Map[String, CellValue]）能直接 Show" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC 9(3).\n"))
  let row = decode_record(layout, b"\xF1\xF2\xF3").unwrap()
  // 消费者最自然的第一步：println(row)。这里锁住同一条约束。
  let text = Show::to_string(row)
  assert_true(text.contains("R.A"))
  assert_true(text.contains("123"))
}

///|
test "review10: Show 与 to_display 同一套语义（不引入第三套格式）" {
  let vals : Array[CellValue] = [
    Null,
    Text("AB"),
    Int(42L),
    Bool(true),
    Float(1.5),
    Bytes(b"\xF1\xF2"),
    Decimal(Decimal::from_parts(12345L, 2, true)),
  ]
  let got : Array[String] = []
  for v in vals {
    got.push(Show::to_string(v))
  }
  inspect(got[0], content="")
  inspect(got[1], content="AB")
  inspect(got[2], content="42")
  inspect(got[3], content="true")
  inspect(got[4], content="1.5")
  inspect(got[5], content="F1 F2")
  // 与表格/JSONL 用的是同一个函数
  inspect(got[6], content="-123.45")
}
