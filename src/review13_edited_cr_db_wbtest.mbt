// 第十二轮评审 P5：numeric-edited 的 CR / DB 没有「只能一次、只能在
// 最右端」校验。
//
// ## 缺陷形态（修复前）
//
//     05 A PIC 9(5)CRCR.     → 被接受、占 9 字节（正确 CR 后缀是 7）
//     05 A PIC 9(3)BD.       → 被接受（D 没有成对）
//
// `PIC 9(5)CR` / `9(5)DB` = 7 字节是对的；但 CR / DB 重复、错位、
// C/D/R 不成对都静默通过，宽度按字符数硬算，后续字段整体后移。
// 期望解析期报错；合法写法的宽度不变。

///|
fn r13_crdb_error(src : String) -> String {
  try {
    let _ = parse_copybook(src)
    "<无错误>"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "<无错误>"
  }
}

///|
test "review13 P5: CR 重复（9(5)CRCR）必须被拒" {
  // 锁：CR 重复必须解析期报错。
  let msg = r13_crdb_error("01 R.\n  05 A PIC 9(5)CRCR.\n")
  inspect(msg.contains("<无错误>"), content="false")
  inspect(msg.contains("CR"), content="true")
  inspect(msg.contains("最右端") || msg.contains("一次"), content="true")
}

///|
test "review13 P5: DB 重复 / 错位与 C/D/R 不成对必须被拒" {
  // 锁：DB 重复 / 错位与 C/D/R 不成对必须拒绝。
  for pic in ["9(5)DBDB", "9(3)BD", "9(3)CD", "9(3)RC", "9(3)DB9", "9(3)CR9"] {
    let src = "01 R.\n  05 A PIC " + pic + ".\n"
    let msg = r13_crdb_error(src)
    inspect(msg.contains("<无错误>"), content="false")
  }
  // 已进入 numeric-edited 路径的写法，错误必须点名 CR / DB（而不是
  // 落在「非法字符」这类泛化消息上）。
  for pic in ["9(5)DBDB", "9(3)BD", "9(3)DB9"] {
    let src = "01 R.\n  05 A PIC " + pic + ".\n"
    let msg = r13_crdb_error(src)
    inspect(msg.contains("DB"), content="true")
  }
}

///|
test "review13 P5: 合法 CR / DB 宽度不变（9(5)CR = 7）" {
  // 锁：合法 CR/DB 宽度与偏移不变（9(5)CR = 7）。
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC 9(5)CR.\n  05 B PIC 9(5)DB.\n  05 C PIC 9(3)CR.\n",
    ),
  )
  inspect(layout.byte_length, content="19")
  inspect(layout.find("R.A").unwrap().byte_length, content="7")
  inspect(layout.find("R.B").unwrap().byte_length, content="7")
  inspect(layout.find("R.C").unwrap().byte_length, content="5")
  inspect(layout.find("R.B").unwrap().offset, content="7")
  inspect(layout.find("R.C").unwrap().offset, content="14")
}
