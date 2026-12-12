// 第十一轮评审 ②：无序号定长 + 列 73-80 标识区 + 无续行 → 被判自由格式。
//
// ## 缺陷形态（修复前）
//
// 同一内容，只差 1-6 列有没有序号：
//
// ```
// |000100  01  R.                                      000100|   ← 有序号：OK
// |000200     05 A PIC X(4).                           000200|
// |        01  R.                                      000100|   ← 1-6 列空：错
// |           05 A PIC X(4).                           000200|
// → copybook parse error: 1:73: 期望级别号，得到数字 '100'
// ```
//
// 静态判定只有两个信号（1-6 列全数字 / 列 7 是 '-'），这份文件都不满足。
// 现在改成**失败路径兜底**：自由格式解析失败 + 文件形态像无序号定长
// （`unnumbered_fixed_plausible` 四条全满足）时，按定长再读一次。

///|
/// 把 `code` 放到列 8 起，右侧补到列 72，再接 `ident`（列 73 起）。
fn r11_fixed_line(seq : String, code : String, ident : String) -> String {
  let sb = StringBuilder()
  sb.write_string(seq)
  sb.write_string(" ")
  sb.write_string(code)
  let mut n = seq.length() + 1 + code.length()
  while n < 72 {
    sb.write_char(' ')
    n = n + 1
  }
  sb.write_string(ident)
  sb.to_string()
}

///|
test "review11: 无序号 + 列 73-80 标识区 + 无续行，按定长读出" {
  let src = r11_fixed_line("      ", " 01  R.", "000100") +
    "\n" +
    r11_fixed_line("      ", "    05 A PIC X(4).", "000200") +
    "\n"
  let layout = r11_sync_layout(src)
  inspect(layout.byte_length, content="4")
  inspect(layout.find("R.A").unwrap().offset, content="0")
  // 标识号绝不能进词法（修复前这里会报「期望级别号，得到数字 '100'」）
  inspect(layout.fields.length(), content="1")
}

///|
test "review11: 有序号的同一内容仍正常（回归）" {
  let src = r11_fixed_line("000100", " 01  R.", "000100") +
    "\n" +
    r11_fixed_line("000200", "    05 A PIC X(4).", "000200") +
    "\n"
  let layout = r11_sync_layout(src)
  inspect(layout.byte_length, content="4")
  inspect(layout.fields.length(), content="1")
}

///|
test "review11: 自由格式长行（>72 列）能解析时不许被截断" {
  // 这条是兜底判据的反例：文件在自由格式下本来就能解析 → 根本不进兜底分支。
  // 若哪天判据被放宽到「静态优先定长」，这里会变成 72 字节而被这条抓住。
  let src = "01 R.\n  05 A PIC X(120).\n  05 B PIC 9(3).\n"
  let layout = r11_sync_layout(src)
  inspect(layout.find("R.A").unwrap().byte_length, content="120")
  inspect(layout.find("R.B").unwrap().offset, content="120")
}

///|
test "review11: 73 列起是字母的文件不许翻成定长" {
  // 1-6 列空、第 7 列空，但 73 列起是字母（不是标识号）—— 典型的自由格式
  // 长代码行被误判的形态。必须仍然按自由格式报错，不能静默截断。
  let sb = StringBuilder()
  sb.write_string("        01  R.")
  while sb.to_string().length() < 72 {
    sb.write_char(' ')
  }
  sb.write_string("NOTANIDENT")
  let src = sb.to_string() + "\n        05 A PIC X(4).\n"
  // 自由格式下这一段本来就解不出来（73 列的字母是孤立标识符），必报错
  let msg = try {
    let _ = parse_copybook(src)
    "<无错误>"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "<无错误>"
  }
  assert_true(msg != "<无错误>")
}

///|
test "review11: 判据函数本身的边界" {
  let good = r11_fixed_line("      ", " 01  R.", "000100") +
    "\n" +
    r11_fixed_line("      ", "    05 A PIC X(4).", "000200") +
    "\n"
  assert_true(unnumbered_fixed_plausible(good))
  // 自由格式（缩进 2 格，1-6 列不空）→ 否
  assert_true(!unnumbered_fixed_plausible("01 R.\n  05 A PIC X(4).\n"))
  // 没有任何 >72 列的行 → 否（没有标识区信号）
  assert_true(
    !unnumbered_fixed_plausible("      01  R.\n          05 A PIC X(4).\n"),
  )
  // 标识区跑到列 81 之后（超长数字字面量）→ 否
  let long = StringBuilder()
  long.write_string("        01  R.")
  while long.to_string().length() < 72 {
    long.write_char(' ')
  }
  let mut j = 0
  while j < 20 {
    long.write_char('1')
    j = j + 1
  }
  assert_true(!unnumbered_fixed_plausible(long.to_string()))
}
