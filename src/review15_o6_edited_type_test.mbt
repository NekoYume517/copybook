// review15 O6：编辑型 PIC 的 TYPE 列必须能区分形状。
//
// 缺陷：`pic_type_name` 对 `Edited` 只印 `EDITED(digits)`，而 `digits` 只是
// 整数位数：
//
//     PIC ZZ9        (3 字节)  → EDITED(3)
//     PIC ZZ9.99-    (7 字节)  → EDITED(3)
//     PIC 9(3)CR     (5 字节)  → EDITED(3)
//     PIC $$,$$9.99  (9 字节)  → EDITED(1)
//
// 两个宽度、模式都不同的字段印出同一串，报告也就无法回答「这条记录的 3 个
// 字节到底是什么形状」。修法：编辑型改印源模式串（`pic_text`，解析层已
// 按大写保存），手建 PicClause（没有源模式串）仍回落到 `EDITED(digits)`。

///|
fn r15o6_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC ZZ9.\n  05 B PIC ZZ9.99-.\n  05 C PIC 9(3)CR.\n  05 D PIC $$,$$9.99.\n",
    ),
  )
}

///|
test "review15 O6: edited TYPE shows the pattern, not just the digit count" {
  let layout = r15o6_layout()
  let want : Array[(String, String)] = [
    ("R.A", "ZZ9 DISPLAY"),
    ("R.B", "ZZ9.99- DISPLAY"),
    ("R.C", "9(3)CR DISPLAY"),
    ("R.D", "$$,$$9.99 DISPLAY"),
  ]
  for (path, expected) in want {
    assert_eq(pic_type_name(layout.find(path).unwrap().pic), expected)
  }
  // 字节宽度确实不同（3 / 7 / 5 / 9），TYPE 串也必须不同
  assert_eq(layout.find("R.A").unwrap().byte_length, 3)
  assert_eq(layout.find("R.B").unwrap().byte_length, 7)
  assert_eq(layout.find("R.C").unwrap().byte_length, 5)
  assert_eq(layout.find("R.D").unwrap().byte_length, 9)
}

///|
test "review15 O6: no two edited fields share one TYPE string" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 A PIC ZZ9.\n  05 B PIC Z(3).\n  05 C PIC ***9.\n  05 D PIC 9(3).9(2).\n  05 E PIC +9(3).\n",
    ),
  )
  let seen : Array[String] = []
  for f in layout.fields {
    let t = pic_type_name(f.pic)
    assert_false(seen.contains(t))
    seen.push(t)
  }
}

///|
test "review15 O6: the report keeps one NAME column for edited fields" {
  let layout = r15o6_layout()
  let out = render_layout(layout)
  // 每行 NAME 从同一列开始（TYPE 列宽按最长自适应）
  let mut name_col : Int32 = -1
  for line in out.split("\n") {
    for f in layout.fields {
      match line.find(f.path) {
        Some(i) =>
          if name_col < 0 {
            name_col = i
          } else {
            assert_eq(i, name_col)
          }
        None => ()
      }
    }
  }
  assert_true(name_col > 0)
  // 表头也落在同一列
  let header = out.split("\n").collect()[2].to_owned()
  assert_eq(header.find("NAME").unwrap(), name_col)
  // TYPE 串本身出现在报告里
  assert_true(out.contains("ZZ9.99- DISPLAY"))
  assert_true(out.contains("$$,$$9.99 DISPLAY"))
}

///|
test "review15 O6: a hand-built edited PIC still prints the old shape" {
  // 没有源模式串（手建 PicClause）时不能印空串：回落到 EDITED(digits)
  let pic : PicClause = {
    category: Edited,
    digits: 5,
    scale: 0,
    storage_digits: 5,
    signed: false,
    usage: Display,
    sign_separate: false,
    sign_leading: false,
    justified_right: false,
    blank_when_zero: false,
    pic_text: "",
  }
  assert_eq(pic_type_name(pic), "EDITED(5) DISPLAY")
}
