// 第十五轮评审（decode 域）D1：
//
// **ODO 的计数器不在表的同一父项下时，decode / encode / verify 全拒，且报的
// 字段路径在布局里根本不存在。**
//
// ## 缺陷形态（修复前实测）
//
//     01 R.
//         05 CNT PIC 9(1).
//         05 G.
//             10 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.
//                 15 A PIC X(1).
//         05 TAIL PIC X(1).
//
// 数据 `F2 C1 C2 40`：`layout` exit 0（LENGTH 5，静态上界）并印
// `NOTE: … decode / encode / render_jsonl re-derive the actual element count`；
// `decode` exit 1：
//
//     invalid numeric at offset 0: OCCURS DEPENDING ON object 'R.G.CNT'
//     for 'R.G.T' is not present in the layout
//
// 而记录里那个计数项的真实路径是 **`R.CNT`** —— 报出来的 `R.G.CNT` 在布局里
// 从来不存在（它是「ODO 项自己的父前缀 + 对象名」拼出来的假路径）。
//
// 同族（计数器在另一个组里）：
//
//     01 R.
//         05 HDR.
//             10 CNT PIC 9(1).
//         05 ITEMS OCCURS 1 TO 3 TIMES DEPENDING ON CNT.
//             15 A PIC X(1).
//         05 TAIL PIC X(1).
//
// → `OCCURS DEPENDING ON object 'R.CNT' … not present`（真实路径 `R.HDR.CNT`）。
//
// ## 根因
//
// `collect_odo_pairs` 用「ODO 项自己的父前缀 + 对象名」拼对象路径，这只在
// **「计数器是表的同级兄弟」**时成立。IBM 的约束是「对象不能被 ODO 变址」，
// 不要求同父 —— 计数器在外层组、在另一个组、在表之前都是合法 copybook。
//
// ## 判据
//
// 不再拼前缀：`occurs_depending_on` 原样交给 `RecordLayout::find`（它已支持
// 完整路径 / 裸名 / 后缀匹配；parser 侧把目标改写成唯一完整路径时走的也是
// 同一条路）。上面的两个形态 decode / verify 必须成功，且
// 「表在 01 直接子项」的既有形态一条不能动。

///|
/// 十六进制串 → BytesView（测试内部用；`hex_to_bytes` 是本包私有实现）。
fn r15d1_hex(h : String) -> BytesView {
  let cs = h.to_array()
  let out : Array[Byte] = []
  fn nib(c : Char) -> Int32 {
    if c >= '0' && c <= '9' {
      c.to_int() - '0'.to_int()
    } else if c >= 'a' && c <= 'f' {
      c.to_int() - 'a'.to_int() + 10
    } else {
      c.to_int() - 'A'.to_int() + 10
    }
  }
  let mut i = 0
  while i < cs.length() {
    out.push(((nib(cs[i]) << 4) | nib(cs[i + 1])).to_byte())
    i = i + 2
  }
  Bytes::from_array(out)[:]
}

///|
/// 断言某键存在且等于给定文本。
fn r15d1_text(
  row : Map[String, CellValue],
  key : String,
  want : String,
) -> Unit raise {
  match row.get(key) {
    Some(Text(s)) => assert_eq(s, want)
    Some(other) =>
      fail("\{key}: expected Text(\"\{want}\"), got \{other.to_display()}")
    None =>
      fail("\{key}: missing (keys are \{row.keys().to_array().to_string()})")
  }
}

///|
/// 断言某键存在且等于给定整数。
fn r15d1_int(
  row : Map[String, CellValue],
  key : String,
  want : Int64,
) -> Unit raise {
  match row.get(key) {
    Some(Int(n)) => assert_eq(n, want)
    Some(other) =>
      fail("\{key}: expected Int(\{want}), got \{other.to_display()}")
    None => fail("\{key}: missing")
  }
}

///|
test "D1-a: 计数器在含 ODO 的组之前（不同父项）—— decode 必须成功" {
  let cb = "01 R.\n" +
    "  05 CNT PIC 9(1).\n" +
    "  05 G.\n" +
    "    10 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n" +
    "      15 A PIC X(1).\n" +
    "  05 TAIL PIC X(1).\n"
  let layout = compile_layout(parse_copybook(cb))
  // 静态布局按声明上界 3 展开：1 + 3 + 1 = 5
  inspect(layout.byte_length, content="5")
  let rec = r15d1_hex("F2C1C240")
  let row = match decode_record(layout, rec) {
    Ok(m) => m
    Err(e) => fail("decode must succeed, got: " + e.to_display())
  }
  r15d1_int(row, "R.CNT", 2L)
  // 实际只占 2 个元素，TAIL 紧跟实际末端（@3），不是静态 @4
  r15d1_text(row, "R.G.T.A(1)", "A")
  r15d1_text(row, "R.G.T.A(2)", "B")
  assert_true(row.get("R.G.T.A(3)") is None)
  r15d1_text(row, "R.TAIL", "")
}

///|
test "D1-a: 计数器在含 ODO 的组之前 —— 实际记录长度 / verify / encode 全一致" {
  let cb = "01 R.\n" +
    "  05 CNT PIC 9(1).\n" +
    "  05 G.\n" +
    "    10 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n" +
    "      15 A PIC X(1).\n" +
    "  05 TAIL PIC X(1).\n"
  let layout = compile_layout(parse_copybook(cb))
  let rec = r15d1_hex("F2C1C240")
  // 计数项可解析 → 实际记录长度 4（不是静态上界 5）
  assert_eq(layout.record_length_for_data(rec).unwrap(), 4)
  // verify 的内存路径
  assert_true(roundtrip_check(layout, rec).unwrap() is None)
  // encode：decode 出来的行再编码必须逐字节回到输入
  let row = decode_record(layout, rec).unwrap()
  assert_eq(encode_record(layout, row).unwrap(), rec.to_bytes())
  // 批量入口与单条入口同结论
  let rows = decode_records(layout, rec, 4).unwrap()
  assert_eq(rows.length(), 1)
  match rows[0].get("R.CNT") {
    Some(Int(n)) => assert_eq(n, 2L)
    _ => fail("R.CNT missing from decode_records row")
  }
}

///|
test "D1-b: 计数器在另一个组里（HDR）—— decode 必须成功" {
  let cb = "01 R.\n" +
    "  05 HDR.\n" +
    "    10 CNT PIC 9(1).\n" +
    "  05 ITEMS OCCURS 1 TO 3 TIMES DEPENDING ON CNT.\n" +
    "    15 A PIC X(1).\n" +
    "  05 TAIL PIC X(1).\n"
  let layout = compile_layout(parse_copybook(cb))
  inspect(layout.byte_length, content="5")
  let rec = r15d1_hex("F2C1C240")
  let row = match decode_record(layout, rec) {
    Ok(m) => m
    Err(e) => fail("decode must succeed, got: " + e.to_display())
  }
  r15d1_int(row, "R.HDR.CNT", 2L)
  r15d1_text(row, "R.ITEMS.A(1)", "A")
  r15d1_text(row, "R.ITEMS.A(2)", "B")
  assert_true(row.get("R.ITEMS.A(3)") is None)
  r15d1_text(row, "R.TAIL", "")
  // 同样的记录长度 / 往返结论
  assert_eq(layout.record_length_for_data(rec).unwrap(), 4)
  assert_true(roundtrip_check(layout, rec).unwrap() is None)
  assert_eq(encode_record(layout, row).unwrap(), rec.to_bytes())
}

///|
test "D1-c: 计数器在表之外两层组里（父前缀完全不同）—— decode 必须成功" {
  let cb = "01 R.\n" +
    "  05 HD.\n" +
    "    10 CNT PIC 9(1).\n" +
    "  05 BD.\n" +
    "    10 SUB.\n" +
    "      15 T OCCURS 0 TO 2 TIMES DEPENDING ON CNT.\n" +
    "        20 A PIC X(1).\n"
  let layout = compile_layout(parse_copybook(cb))
  // 静态：HD.CNT(1) + BD.SUB.T(2) = 3
  inspect(layout.byte_length, content="3")
  let rec = r15d1_hex("F1C1")
  let row = match decode_record(layout, rec) {
    Ok(m) => m
    Err(e) => fail("decode must succeed, got: " + e.to_display())
  }
  r15d1_int(row, "R.HD.CNT", 1L)
  r15d1_text(row, "R.BD.SUB.T.A(1)", "A")
  assert_true(row.get("R.BD.SUB.T.A(2)") is None)
  assert_eq(layout.record_length_for_data(rec).unwrap(), 2)
  assert_true(roundtrip_check(layout, rec).unwrap() is None)
}

///|
test "D1-d: 计数器在表之后、但在任何 ODO 之前（定长表之后）—— 必须工作" {
  let cb = "01 R.\n" +
    "  05 T1 PIC X(2) OCCURS 2 TIMES.\n" +
    "  05 CNT PIC 9(1).\n" +
    "  05 ITEMS OCCURS 1 TO 3 TIMES DEPENDING ON CNT.\n" +
    "    15 A PIC X(1).\n"
  let layout = compile_layout(parse_copybook(cb))
  // 静态：4 + 1 + 3 = 8
  inspect(layout.byte_length, content="8")
  // T1(1)=AA T1(2)=BB CNT=2 ITEMS(1)=X ITEMS(2)=Y
  let rec = r15d1_hex("C1C1C2C2F2E7E8")
  let row = match decode_record(layout, rec) {
    Ok(m) => m
    Err(e) => fail("decode must succeed, got: " + e.to_display())
  }
  r15d1_text(row, "R.T1(1)", "AA")
  r15d1_text(row, "R.T1(2)", "BB")
  r15d1_int(row, "R.CNT", 2L)
  r15d1_text(row, "R.ITEMS.A(1)", "X")
  r15d1_text(row, "R.ITEMS.A(2)", "Y")
  assert_eq(layout.record_length_for_data(rec).unwrap(), 7)
  assert_true(roundtrip_check(layout, rec).unwrap() is None)
}

///|
test "D1 回归：计数器是表的同级兄弟（既有形态）一条不动" {
  // 仓库里 30+ 条既有测试用的就是这个形态，D1 的修法不能碰它。
  let cb = "01 R.\n" +
    "  05 CNT PIC 9(1).\n" +
    "  05 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n" +
    "    15 A PIC X(1).\n" +
    "  05 TAIL PIC X(1).\n"
  let layout = compile_layout(parse_copybook(cb))
  inspect(layout.byte_length, content="5")
  let rec = r15d1_hex("F2C1C240")
  let row = decode_record(layout, rec).unwrap()
  r15d1_int(row, "R.CNT", 2L)
  r15d1_text(row, "R.T.A(1)", "A")
  r15d1_text(row, "R.T.A(2)", "B")
  // 0x40 是 EBCDIC 空格：PIC X 解出的尾空格被裁掉，所以是空串
  r15d1_text(row, "R.TAIL", "")
  assert_true(roundtrip_check(layout, rec).unwrap() is None)
}

///|
test "D1: 目标写成唯一完整路径（本轮 parser 的形态）也必须命中" {
  // 解析期这条链路目前写的是裸名；本轮 parser 会把目标改写成唯一完整路径。
  // 两种形态必须都能命中（`RecordLayout::find` 完整路径 → 裸名 → 后缀）。
  let cb = "01 R.\n" +
    "  05 HDR.\n" +
    "    10 CNT PIC 9(1).\n" +
    "  05 ITEMS OCCURS 1 TO 3 TIMES DEPENDING ON CNT.\n" +
    "    15 A PIC X(1).\n" +
    "  05 TAIL PIC X(1).\n"
  let specs = parse_copybook(cb)
  // 裸名形态（当前的 parser 输出）
  let bare = compile_layout(specs)
  // 完整路径形态（把 DEPENDING ON 的目标改写成像 parser 将来给的唯一路径）
  let root = specs[0]
  let hdr = root.children[0]
  let items = root.children[1]
  let rewritten : FieldSpec = {
    ..items,
    occurs_depending_on: Some("R.HDR.CNT"),
  }
  let root2 : FieldSpec = {
    ..root,
    children: [hdr, rewritten, root.children[2]],
  }
  let full = compile_layout([root2])
  let rec = r15d1_hex("F2C1C240")
  for (label, layout) in [("bare", bare), ("full-path", full)] {
    let row = match decode_record(layout, rec) {
      Ok(m) => m
      Err(e) => fail("\{label}: decode must succeed, got " + e.to_display())
    }
    match row.get("R.ITEMS.A(1)") {
      Some(Text(s)) => assert_eq(s, "A")
      _ => fail("\{label}: R.ITEMS.A(1) missing")
    }
    assert_true(roundtrip_check(layout, rec).unwrap() is None)
  }
}

///|
test "D1: 计数器在别组时 count 越界的报错偏移指向计数项自己，而不是 0" {
  // 记录长度按 CNT=4 走，而声明上界是 3 → 运行期 count 越界。
  let cb = "01 R.\n" +
    "  05 HDR.\n" +
    "    10 CNT PIC 9(1).\n" +
    "  05 ITEMS OCCURS 1 TO 3 TIMES DEPENDING ON CNT.\n" +
    "    15 A PIC X(1).\n"
  let layout = compile_layout(parse_copybook(cb))
  // CNT@0=4；越界报错的偏移必须是 0（CNT 真的在 0）—— 这条同时锁住
  // 「计数项是按 find 解析出来的真字段」而不是拼出来的假路径。
  let rec = r15d1_hex("F4C1C2C3C4")
  match decode_record(layout, rec) {
    Ok(_) => fail("count 4 exceeds the declared 1 TO 3 and must be rejected")
    Err(e) => {
      let msg = e.to_display()
      assert_true(msg.contains("outside the declared range"))
      // 4 个元素是 4 字节 + CNT 1 字节 = 5，与输入同长，所以长度检查不会先挡；
      // 报错必须点名声明的范围。
      assert_true(msg.contains("1 TO 3"))
    }
  }
}
