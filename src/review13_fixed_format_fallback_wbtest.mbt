// 第十二轮评审 P3：定长格式判定漏判两类合法定长 copybook。
//
// ## 缺陷形态（修复前）
//
// 1. 5 位 / 右对齐序号区（列 6 不是数字）不满足静态判定「前 6 列全数字」：
//
//        00100  01 R.
//        00200     05 A PIC X(3).
//        → 1:1: 期望级别号，得到数字 '100'
//
//          0100  01 R.
//          0200     05 A PIC X(3).
//        → 1:3: 期望级别号，得到数字 '100'
//
// 2. 无序号 + 列 7 `/` 注释（PAGE 注释）在自由格式下把 `/` 当非法字符：
//
//              / PAGE
//              01 R.
//                 05 A PIC X(3).
//        → 1:7: 无法识别的字符 '/'
//
// 期望：序号区（列 1-6）内容按 COBOL 被忽略，5 位 / 右对齐序号合法；
// 列 7 `/` 是合法指示符（`unnumbered_fixed_plausible` 自己就把
// `- * / D` 当合法指示符）。修法走第十一轮的失败路径兜底：自由格式
// 解析失败、且错误形态（「期望级别号，得到数字 N」/ 列 7 的 '/'）
// 与候选形态吻合时，再按定长读一次；静态判定不放宽。

///|
fn r13_fixed_layout(src : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(src))
}

///|
test "review13 P3: 5 位序号区按定长读出 LENGTH 3" {
  // 锁：5 位序号区按定长读出 LENGTH 3。
  let layout = r13_fixed_layout("00100  01 R.\n00200     05 A PIC X(3).\n")
  inspect(layout.byte_length, content="3")
  inspect(layout.fields.length(), content="1")
  inspect(layout.fields[0].path, content="R.A")
}

///|
test "review13 P3: 右对齐（前导空格）序号区按定长读出 LENGTH 3" {
  // 锁：右对齐序号区按定长读出 LENGTH 3。
  let layout = r13_fixed_layout("  0100  01 R.\n  0200     05 A PIC X(3).\n")
  inspect(layout.byte_length, content="3")
  inspect(layout.fields.length(), content="1")
}

///|
test "review13 P3: 无序号 + 列 7 '/' 注释按定长读出 LENGTH 3" {
  // 锁：列 7 '/' 注释按定长读出 LENGTH 3。
  let layout = r13_fixed_layout(
    "      / PAGE\n      01 R.\n         05 A PIC X(3).\n",
  )
  inspect(layout.byte_length, content="3")
  inspect(layout.fields.length(), content="1")
}

///|
test "review13 P3: 自由格式前导数字（级别号）写法不被误翻" {
  // 锁：合法自由格式前导数字不被兜底误翻。
  // 合法自由格式：每行以级别号数字开头（列 1 起）。它本来就能解析，
  // 绝不能进入失败兜底被当成定长截断。
  let layout = r13_fixed_layout("01 R.\n  05 A PIC X(3).\n  05 B PIC 9(2).\n")
  inspect(layout.byte_length, content="5")
  inspect(layout.find("R.A").unwrap().offset, content="0")
  inspect(layout.find("R.B").unwrap().offset, content="3")
}

///|
test "review13 P3: 73 列起是字母的文件不许翻成定长" {
  // 锁：73 列起字母时拒绝翻转（不静默截断）。
  // 序号区像 5 位定长，但 73 列起是字母（不是数字标识区）—— 典型自由格式
  // 长行。兜底必须拒绝翻转，宁可报自由格式错误也不静默截断。
  let sb = StringBuilder()
  sb.write_string("00100  01 R.")
  while sb.to_string().length() < 72 {
    sb.write_char(' ')
  }
  sb.write_string("NOTANIDENT")
  let src = sb.to_string() + "\n00200     05 A PIC X(3).\n"
  let msg = try {
    let _ = parse_copybook(src)
    "<无错误>"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "<无错误>"
  }
  inspect(msg.contains("<无错误>"), content="false")
}
