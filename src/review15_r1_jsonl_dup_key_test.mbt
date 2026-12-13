// 第十五轮评审 R1（silent-wrong）：同一行 JSONL 里重复的键被 core/json 按
// 「后写覆盖先写」吞掉，损坏的声明凭空消失、exit 0。
//
// ## 缺陷形态（修复前）
//
// ```
// {"__nibbles":{"R.A":{"sign":99}},"__nibbles":{}}
// ```
//
// 第一份 `__nibbles` 被第二份整体替换 —— sign 声明既不生效也不报错，
// `encode` 按默认写法落字节，用户拿到的是一份「看起来正常」的记录。
// 实测（修复前 `parse_jsonl_row` 的返回）：
//
// ```
// OK  {"R.A":"AB","R.A":"CD"}
// ```
//
// 两处 `"R.A"` 中后一份静默赢 —— 与项目原则「绝不静默修正」相反：
// **JSON 对象里同一个键出现两次就是输入损坏**（RFC 8259 §4 明确说这类
// 输入行为不可移植），而本工具是这份 JSONL 的生产者与消费者，必须自己
// 裁决，而不是继承某个 JSON 库的 last-wins 默认。
//
// ## 修法
//
// 在 `parse_jsonl_row_indexed` 入口前对**这一行原文**做一次 O(n) 键去重
// 扫描（`jsonl_duplicate_key_error`）：同一个对象内同一个键出现两次即
// `InvalidJson`，消息给键名与两处字符位置。扫描器只做识别，不做解析：
//   - 字符串按 `\` 转义跳过，所以 `{"a\"b":1,"a\"b":2}` 才算同一个键；
//   - 嵌套对象/数组逐层各自一张键表（数组里两个对象各写 `"k"` 不算重复）；
//   - 转义形态只按**原文**比较（`"\u0061"` 与 `"a"` 视为不同键，不要求
//     归一化），但同一行里两处一模一样的转义串当然是重复；
//   - 顶层不是对象时**不扫**（`[` / 标量 / 坏 JSON 照旧走既有错误路径），
//     否则扫描器会抢在 `@json.parse` 或 "JSONL line must be an object"
//     之前报一个别的错。
//
// 死循环/O(n²) 的守卫：扫描器是单指针前移的状态机，每个字符最多被看一次；
// 遇到任何它不认识的结构立即放弃（返回「无重复」），把裁决权交回既有路径。

///|
fn r15r1_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook("01 R.\n    05 A PIC X(4).\n    05 N PIC S9(3).\n"),
  )
}

///|
/// 统一成「错误消息 / ok」，方便按行比对单行入口与批量入口。
fn r15r1_row(layout : RecordLayout, line : String) -> String {
  match parse_jsonl_row(layout, line) {
    Ok(_) => "ok"
    Err(e) => e.to_display()
  }
}

///|
test "review15(R1): 顶层重复键被解析期拒绝，消息给键名与位置" {
  let layout = r15r1_layout()
  let line = "{\"R.A\":\"AB\",\"R.A\":\"CD\"}"
  let msg = r15r1_row(layout, line)
  // 修复前这里是 "ok"（后一份静默覆盖前一份）
  assert_true(msg != "ok")
  assert_true(msg.contains("duplicate key"))
  // 键名必须点名
  assert_true(msg.contains("R.A"))
  // 两处位置都要能定位：第一次出现的字符位置 + 本次的位置
  assert_true(msg.contains("character 2"))
  assert_true(msg.contains("character 13"))
}

///|
test "review15(R1): 嵌套对象里的重复键同样被抓" {
  let layout = r15r1_layout()
  // 外层只有 `N` 与 `__nibbles` 两个键；内层 `sign` 写了两遍
  let msg = r15r1_row(
    layout, "{\"N\":7,\"__nibbles\":{\"N\":{\"sign\":12,\"sign\":12}}}",
  )
  assert_true(msg != "ok")
  assert_true(msg.contains("duplicate key"))
  assert_true(msg.contains("sign"))
}

///|
test "review15(R1): 转义引号的键两遍才算重复，消息里印解码后的名字" {
  let layout = r15r1_layout()
  // 修复前：这条被当成普通未知字段键（`unknown field key 'a\"b'`）
  let msg = r15r1_row(layout, "{\"a\\\"b\":1,\"a\\\"b\":2}")
  assert_true(msg != "ok")
  assert_true(msg.contains("duplicate key"))
  // 消息印的是**解码后**的名字（`a"b`），第十五轮复核 D1 之后键按 JSON 语义
  // 比较，`\u0042` 与 `B` 是同一个键，所以诊断也必须说同一个名字
  assert_true(msg.contains("a\"b"))
}

///|
test "review15(R1): 数组里两个对象各写同一个键不算重复（不许误报）" {
  let layout = r15r1_layout()
  let msg = r15r1_row(layout, "{\"X\":[{\"k\":1},{\"k\":2}]}")
  // 这一行仍然坏（`X` 不是字段），但**不许**被去重扫描器报成重复键
  assert_true(msg != "ok")
  assert_false(msg.contains("duplicate key"))
}

///|
test "review15(R1): 值里的花括号/冒号/逗号不干扰扫描" {
  let layout = r15r1_layout()
  let msg = r15r1_row(layout, "{\"R.A\":\"{a:b,c}\"}")
  assert_true(msg == "ok")
}

///|
test "review15(R1): 顶层不是对象时不抢既有错误路径" {
  let layout = r15r1_layout()
  // 数组顶层：既有的 "JSONL line must be an object" 必须照旧
  let msg = r15r1_row(layout, "[{\"k\":1,\"k\":2}]")
  assert_true(msg.contains("must be an object"))
  assert_false(msg.contains("duplicate key"))
}

///|
test "review15(R1): parse_jsonl_row 与 parse_jsonl_rows 同结论" {
  let layout = r15r1_layout()
  let line = "{\"R.A\":\"AB\",\"R.A\":\"CD\"}"
  let single = r15r1_row(layout, line)
  let batch = match parse_jsonl_rows(layout, [line])[0] {
    Ok(_) => "ok"
    Err(e) => e.to_display()
  }
  assert_eq(single, batch)
  assert_true(single.contains("duplicate key"))
  // 合法行在两处都必须照旧通过
  let good = "{\"R.A\":\"AB\",\"N\":123}"
  assert_eq(r15r1_row(layout, good), "ok")
}
