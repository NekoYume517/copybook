// ============================================================================
// review32 — 第三十二轮评审回归
//
// 本轮聚焦「numeric-edited 的 digit position 口径」与「旁路键几何一致性」。
// 核心发现：parse_edited 把零插入字符 `0` 当成数字位、把缩放位 `P` 当普通
// 插入字符丢弃，与同文件 edited_digit_position_count（只数 9/Z/*/P）直接矛盾。
// ============================================================================

///|
fn r32_parse_err(pic : String) -> String {
  try {
    let _ = parse_copybook("01 R.\n  05 A PIC \{pic}.\n")
    ""
  } catch {
    e => e.to_display()
  }
}

///|
test "review32: PIC 0 / PIC 00 / PIC 0B 无数字位，解析期拒绝" {
  // `0` 是零插入字符，不是 digit position；没有任何 9/Z/*/P 的编辑型非法。
  for pic in ["0", "00", "0(3)", "0B", "B0", ".0", "0."] {
    let msg = r32_parse_err(pic)
    assert_true(msg.contains("没有任何数字位"))
  }
}

///|
test "review32: 含 0 但有真实数字位的编辑型仍接受，digits 只数数字位" {
  // PIC 90：一个数字位 9 + 一个零插入 0；digits=1，存储宽度 2。
  let a = parse_pic_clause("90", 1, 1)
  inspect(a.digits, content="1")
  inspect(a.storage_digits, content="2")
  // PIC 9(3)0：三个数字位 + 一个零插入；digits=3（旧实现虚增为 4）。
  let b = parse_pic_clause("9(3)0", 1, 1)
  inspect(b.digits, content="3")
  inspect(b.storage_digits, content="4")
  // PIC 0(3)9：三个零插入 + 一个数字位；digits=1。
  let c = parse_pic_clause("0(3)9", 1, 1)
  inspect(c.digits, content="1")
  inspect(c.storage_digits, content="4")
}

///|
test "review32: 编辑型尾随 P 折算为负 scale（ZZ9PP → scale -2）" {
  let a = parse_pic_clause("ZZ9PP", 1, 1)
  inspect(a.scale, content="-2")
  // digits 是数字位（Z Z 9 P P = 5），storage 是占字节位置（Z Z 9 = 3）。
  inspect(a.digits, content="5")
  inspect(a.storage_digits, content="3")
}

///|
test "review32: 编辑型前导 P 折算为正 scale（PP9 → scale 2）" {
  let a = parse_pic_clause("PP9", 1, 1)
  // 前导 P：整项是小数位 → digits=0，scale = leading_p + digit_int = 2 + 1 = 3。
  inspect(a.digits, content="0")
  inspect(a.scale, content="3")
  inspect(a.storage_digits, content="1")
}

///|
test "review32: render_jsonl 载体比几何长时不再静默截断" {
  let layout = compile_layout(
    parse_copybook("01 R.\n  05 M PIC X(2).\n  05 V REDEFINES M PIC 9(4).\n"),
  )
  // 记录 4 字节，尾部洞 [2,4)；载体给 4 字节（比几何 2 长）。
  let row = parse_jsonl_row(
    layout, "{\"R.M\":\"AB\",\"R.V\":null,\"__tail_hex\":\"ffee0102\",\"__tail_gap\":[[2,4]]}",
  )
  // parse 接受（几何合法），但 render 不应把 0102 静默丢弃后还写 ffee。
  match row {
    Ok(r) => {
      let out = render_jsonl(layout, [r])
      // 长度不符 → 载体视为无效，render 不写 __tail_hex（让 encode 显式拒绝）。
      assert_false(out.contains("ffee"))
    }
    Err(_) => () // 若解析期就拒绝也可接受
  }
}

///|
test "review32: 乱序 __tail_gap 在解析期被拒绝" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 G.\n    10 M PIC X(1) OCCURS 2 TIMES.\n  05 V REDEFINES G OCCURS 3 TIMES.\n    10 A PIC X(1).\n    10 B PIC 9(1).\n",
    ),
  )
  let line = "{\"R.G.M(1)\":\"A\",\"R.G.M(2)\":\"B\",\"R.V.A(1)\":\"A\",\"R.V.B(1)\":2,\"R.V.A(2)\":\"C\",\"R.V.B(2)\":null,\"R.V.A(3)\":\"E\",\"R.V.B(3)\":null,\"__tail_hex\":\"ffee\",\"__tail_gap\":[[5,6],[3,4]]}"
  match parse_jsonl_row(layout, line) {
    Ok(_) => fail("out-of-order __tail_gap must be rejected at parse time")
    Err(e) => assert_true(e.to_display().contains("ascending"))
  }
}

///|
test "review32: 零整数位 + 尾随 P 的数值 PIC（V99PP）parse 与 layout 自洽" {
  // V99PP：V 之后全是小数位、再接尾随 P。IBM 规定尾随 P 时假定小数点移到
  // P 右侧 → digits=0、scale=-2、storage=2（V 之后的两个数字位）。
  // 旧实现：parse 成功但 compile_layout 报「expected 0 storage digit(s)」，
  // parser 与 layout 自相矛盾。修复后 layout 接受，宽度 = 2 字节。
  let p = parse_pic_clause("V99PP", 1, 1)
  inspect(p.digits, content="0")
  inspect(p.scale, content="-2")
  inspect(p.storage_digits, content="2")
  let layout = compile_layout(parse_copybook("01 R.\n  05 A PIC V99PP.\n"))
  inspect(layout.byte_length, content="2")
  // 同族：V9PP（storage 1）、SV99PP（带符号）。
  inspect(
    compile_layout(parse_copybook("01 R.\n  05 A PIC V9PP.\n")).byte_length,
    content="1",
  )
  inspect(
    compile_layout(parse_copybook("01 R.\n  05 A PIC SV99PP.\n")).byte_length,
    content="2",
  )
}
