// 2026-12-10 第二轮复审回归：三条 IBM 语义修正。
//
// 每条都先写「会失败」的断言（当前实现的行为与 IBM 规范相反），再改实现。
//
// 1. level-77 出现在 01 之后：IBM 里 77 是**独立项**（stand-alone item），
//    不属于任何组、也不从属前一个 01。旧实现把它当成 01 的子项并报错。
// 2. 无符号 DISPLAY 数值项写 SIGN 子句：IBM 规定 SIGN 只能用于 PICTURE
//    含 `S` 的项。旧实现对 `PIC 9(3) SIGN IS SEPARATE` 凭空加 1 个符号
//    字节（4 字节）、对 `SIGN IS LEADING` 静默忽略 —— 都是「凭空发明存储」。
// 3. `OCCURS 0 TO n TIMES`：IBM 允许下界为 0（必须同时给出上界）。旧实现
//    一刀切要求 >= 1，拒收合法的可变长表。

///|
fn r2_err(cb : String) -> String {
  try {
    let _ = compile_layout(parse_copybook(cb))
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
}

///|
fn r2_has_path(l : RecordLayout, want : String) -> Bool {
  for f in l.all_fields {
    if f.path.to_lower() == want.to_lower() {
      return true
    }
  }
  false
}

///|
fn r2_layout_hex(cb : String, data : Array[Int32]) -> String raise ParseError {
  let layout = compile_layout(parse_copybook(cb))
  let rec = Bytes::from_array(data.map(fn(v) { v.to_byte() }))
  let row = decode_record(layout, rec[:]).unwrap()
  let jl = render_jsonl(layout, [row])
  let lines : Array[StringView] = jl.split("\n").collect()
  let parsed = parse_jsonl_row(layout, lines[0].to_string()).unwrap()
  let out = encode_record(layout, parsed).unwrap()
  let hexchars : Array[Char] = [
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
  ]
  let s : Array[Char] = []
  let mut i = 0
  while i < out.length() {
    let v = out[i].to_int()
    s.push(hexchars[v / 16])
    s.push(hexchars[v % 16])
    i = i + 1
  }
  String::from_array(s)
}

///|
test "复审2: level-77 出现在 01 之后是独立顶层项，不再报错" {
  let l = compile_layout(
    parse_copybook("01 R.\n  05 G.\n    10 A PIC X(1).\n77 W PIC X(2).\n"),
  )
  // W 是独立的顶层项：路径就是 `W`，绝不挂在 R.G 下。
  assert_true(r2_has_path(l, "W"))
  assert_true(!r2_has_path(l, "R.G.W"))
  // 组内字段照常解出。
  assert_true(r2_has_path(l, "R.G.A"))
}

///|
test "复审2: 01 之后紧跟 77（无中间组）也是独立顶层项" {
  let l = compile_layout(
    parse_copybook("01 R.\n  05 A PIC X(3).\n77 FLAG PIC X(1).\n"),
  )
  assert_true(r2_has_path(l, "FLAG"))
  assert_true(!r2_has_path(l, "R.FLAG"))
}

///|
test "复审2: 无符号 DISPLAY 数值项写 SIGN IS SEPARATE 被解析期拒绝" {
  // 旧实现凭空加 1 个符号字节：PIC 9(3) SIGN IS SEPARATE → 4 字节。
  let msg = r2_err("01 R.\n  05 A PIC 9(3) SIGN IS TRAILING SEPARATE.\n")
  assert_true(msg != "ok")
  assert_true(msg.contains("SIGN"))
}

///|
test "复审2: 无符号 DISPLAY 数值项写 SIGN IS LEADING 被解析期拒绝" {
  // 旧实现静默忽略该子句（3 字节、无符号），声明被吞。
  let msg = r2_err("01 R.\n  05 A PIC 9(3) SIGN IS LEADING.\n")
  assert_true(msg != "ok")
  assert_true(msg.contains("SIGN"))
}

///|
test "复审2: 有符号 PIC S9(3) 写 SIGN 子句仍然合法（不误伤）" {
  let l = compile_layout(
    parse_copybook("01 R.\n  05 A PIC S9(3) SIGN IS TRAILING SEPARATE.\n"),
  )
  assert_eq(l.fields[0].byte_length, 4)
}

///|
test "复审2: COMP 族上写 SIGN SEPARATE 解析期拒绝（第三十四轮修正）" {
  // IBM《SIGN clause》只允许 DISPLAY/NATIONAL 的带 S 数值基本项写 SIGN；
  // COMP 的符号在表示内部，旧实现「照收后忽略」让用户误以为声明生效。
  let msg = try {
    let _ = parse_copybook(
      "01 R.\n  05 A PIC 9(2) COMP SIGN IS TRAILING SEPARATE.\n",
    )
    ""
  } catch {
    e => e.to_display()
  }
  assert_true(msg.contains("SIGN"))
  assert_true(msg.contains("COMP"))
}

///|
test "复审2: OCCURS 0 TO 5 TIMES DEPENDING ON 合法（下界 0）" {
  let cb = "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 0 TO 5 TIMES DEPENDING ON CNT.\n    10 A PIC 9(3).\n  05 TAIL PIC X(1).\n"
  // 静态布局按上界展开：1 + 5*3 + 1 = 17。
  assert_eq(compile_layout(parse_copybook(cb)).byte_length, 17)
}

///|
test "复审2: OCCURS 0 TO 5 运行时 count=0 解出零元素并逐字节往返" {
  // CNT=0 (F0)，TAIL='Z' (E9)：表占 0 字节，记录 2 字节。
  assert_eq(
    r2_layout_hex(
      "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 0 TO 5 TIMES DEPENDING ON CNT.\n    10 A PIC 9(3).\n  05 TAIL PIC X(1).\n",
      [0xF0, 0xE9],
    ),
    "f0e9",
  )
}

///|
test "复审2: OCCURS 0 TO 5 运行时 count=2 正常解出两元素" {
  // CNT=2, A=111/222, TAIL=Z
  assert_eq(
    r2_layout_hex(
      "01 R.\n  05 CNT PIC 9(1).\n  05 T OCCURS 0 TO 5 TIMES DEPENDING ON CNT.\n    10 A PIC 9(3).\n  05 TAIL PIC X(1).\n",
      [0xF2, 0xF1, 0xF1, 0xF1, 0xF2, 0xF2, 0xF2, 0xE9],
    ),
    "f2f1f1f1f2f2f2e9",
  )
}

///|
test "复审2: OCCURS 0 TIMES（无 TO）仍然报错" {
  let msg = r2_err("01 R.\n  05 T OCCURS 0 TIMES PIC X(1).\n")
  assert_true(msg != "ok")
  assert_true(msg.contains("OCCURS"))
}
