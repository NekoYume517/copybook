// 第十轮评审 F3（parser/lexer 面）：定长格式下 PIC 相关报错的**列号偏小 7**。
//
// ## 缺陷形态（修复前）
//
// 定长格式（RECFM=F）下词法层把每行前 7 列（序号区 + 指示符）剥掉，得到
// 「逻辑行」`cs`，`scan_pic` 却用逻辑行下标直接当物理列号：
//
//    000100 01 R.
//    000200     05 A PIC 99#X.
//    → copybook parse error: 2:14: PIC 模式串中出现非法字符 '#'
//
// `#` 实际在第 23 列、模式串起点在第 21 列，报 14 落在 `A` 前的一个空格上。
// 同一文件里非 PIC 的报错列号是对的（普通 token 走 `base_col + i + 1`），
// 所以这条偏差只出现在 PIC 一族（`PicString` token 列与所有
// `parse_pic_clause` 报错都继承它），会把用户指到空格上。
//
// 自由格式 `base_col == 0`，逐字符与旧行为相同。

///|
fn r10_col_err(src : String) -> (Int32, Int32) {
  try {
    let _ = parse_copybook(src)
    (-1, -1)
  } catch {
    ParseError::LexError(l, c, _) => (l, c)
    ParseError::SyntaxError(l, c, _) => (l, c)
    ParseError::InvalidLayout(_) => (-2, -2)
  } noraise {
    _ => (-3, -3)
  }
}

///|
test "review10: 定长格式的 PIC 报错列号指向模式串（加 base_col）" {
  // 第 2 行：前 6 列序号 `000200`，代码从第 8 列起 → 逻辑行下标 0 对应第 8 列
  // `05 A PIC 99#X.` 里模式串 `99#X` 从第 21 列开始
  let src = "000100 01 R.\n000200     05 A PIC 99#X.\n"
  let (line, col) = r10_col_err(src)
  inspect(line, content="2")
  inspect(col, content="21")
}

///|
test "review10: 自由格式的 PIC 报错列号逐字符不变（base_col 为 0）" {
  // `  05 A PIC 99#X.` → 模式串从第 12 列开始（修复前后一致）
  let (line, col) = r10_col_err("01 R.\n  05 A PIC 99#X.\n")
  inspect(line, content="2")
  inspect(col, content="12")
}

///|
test "review10: 定长格式的空模式串报错也指到真实列" {
  // `000300     05 B PIC .` —— `PIC` 在第 20 列，句点在第 24 列
  let (line, _col) = r10_col_err("000100 01 R.\n000300     05 B PIC .\n")
  inspect(line, content="2")
  // 模式串缺失：报错位置必须在 PIC 关键字之后（第 20 列之后），不能落回逻辑列
  let (_, c2) = r10_col_err("000100 01 R.\n000300     05 B PIC X(#).\n")
  assert_true(c2 > 20)
}
