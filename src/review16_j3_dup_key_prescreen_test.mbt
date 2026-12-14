// 本轮（J3，perf 回退）：重复键诊断让每行解析多付约 50%。
//
// ## 缺陷形态（修复前）
//
// 第十五轮 R1 的修法是在**每次** `parse_jsonl_row` 入口对整行做一遍
// `jsonl_duplicate_key_error`。那是个把所有键 `to_owned()` 再逐个插进
// `Map[String, Int32]` 的扫描器，于是正常（无重复键）行也要付
// 「键数 × (一次分配 + 一次 Map 写)」。实测 5000 行 × 20 字段（220 B/行）：
//
//   无诊断扫描 124.5 ms → 修复前 186.5 ms（+49.8%），端到端 parse+encode +29.9%
//
// 成本随「行数 × 键数」增长，而不是随字节数 —— 说明它付的是分配，不是扫描。
//
// ## 修法
//
// 让 `@json.parse` 自己判重（`reject_duplicate_keys=true`）：core/json 在
// 建对象 map 时顺手 `map.contains(name)`，一次哈希查询、零额外分配，判重
// 融进解析器本来就要做的那一趟。**只有**它真的报 `DuplicateKey` 时，才回头
// 跑带位置与解码后键名的 `jsonl_duplicate_key_error` 生成诊断文案。
//
// ## 这个文件锁什么
//
// 预筛把「诊断扫描」从热路径挪走了，它**不许**因此改变裁决：
//   - 顶层对象里的重复键照旧报错并带两处位置；
//   - 嵌套对象 / 数组元素对象里的重复键照旧被抓；
//   - 转义拼写（`"a"` 与 `"\u0061"`）按解码后的名字判重；
//   - 顶层不是对象时照旧走 `must be an object`，不许被判重抢先；
//   - 值里的 `:` / `,` / `{}` / 转义不参与判重（不许误报）。
//
// 时间本身无法在包内断言（`src/moon.pkg` 没有 clock/bench 依赖，且不在本轮
// 改动范围内），所以收益数字走 CLI 端到端测量写进报告；这里锁的是语义。

///|
fn review16_j3_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n    05 A PIC X(4).\n    05 B PIC X(4).\n    05 N PIC S9(3).\n",
    ),
  )
}

///|
fn review16_j3_msg(layout : RecordLayout, line : String) -> String {
  match parse_jsonl_row(layout, line) {
    Ok(_) => "ok"
    Err(e) => e.to_display()
  }
}

///|
test "review16(J3): 无重复键的宽行照旧通过（预筛不许误报）" {
  let layout = review16_j3_layout()
  let line = "{\"R.A\":\"a:b,c{d}\",\"R.B\":\"x:\\\"y\\\"\",\"N\":7}"
  assert_eq(review16_j3_msg(layout, line), "ok")
}

///|
test "review16(J3): 顶层对象里的重复键照旧报错并带两处位置" {
  let layout = review16_j3_layout()
  let msg = review16_j3_msg(layout, "{\"R.A\":\"AB\",\"R.A\":\"CD\"}")
  assert_true(msg.contains("duplicate key"))
  assert_true(msg.contains("R.A"))
  assert_true(msg.contains("character 2"))
  assert_true(msg.contains("character 13"))
}

///|
test "review16(J3): 嵌套容器里的重复键照旧被抓" {
  let layout = review16_j3_layout()
  // 外层 `N` 只有一个键，重复发生在 `__nibbles` 里的内层对象
  let nested = review16_j3_msg(
    layout, "{\"N\":7,\"__nibbles\":{\"N\":{\"sign\":12,\"sign\":12}}}",
  )
  assert_true(nested.contains("duplicate key"))
  assert_true(nested.contains("sign"))
  // 对象顶层的数组元素对象也一样（扫描器逐容器各自一张键表）
  let in_array = review16_j3_msg(layout, "{\"N\":[{\"k\":1,\"k\":2}]}")
  assert_true(in_array.contains("duplicate key"))
  assert_true(in_array.contains("k"))
}

///|
test "review16(J3): 转义拼写按解码后的名字判重" {
  let layout = review16_j3_layout()
  // `\u0061` 与 `a` 是同一个 JSON 名字：后来的一份会整体替换前一份
  let msg = review16_j3_msg(layout, "{\"a\":1,\"\\u0061\":2}")
  assert_true(msg.contains("duplicate key"))
  // 消息印解码后的名字
  assert_true(msg.contains("'a'"))
}

///|
test "review16(J3): 顶层不是对象时判重不许抢先" {
  let layout = review16_j3_layout()
  let msg = review16_j3_msg(layout, "[{\"k\":1,\"k\":2}]")
  assert_true(msg.contains("must be an object"))
  assert_false(msg.contains("duplicate key"))
}

///|
test "review16(J3): 单行入口与批量入口判重同结论" {
  let layout = review16_j3_layout()
  let dup = "{\"R.A\":\"AB\",\"R.A\":\"CD\"}"
  let clean = "{\"R.A\":\"AB\",\"N\":1}"
  assert_eq(
    review16_j3_msg(layout, dup),
    match parse_jsonl_rows(layout, [dup])[0] {
      Ok(_) => "ok"
      Err(e) => e.to_display()
    },
  )
  assert_true(parse_jsonl_rows(layout, [clean])[0] is Ok(_))
}
