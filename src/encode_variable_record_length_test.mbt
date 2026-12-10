// 2026-12-10 评审：**批量 encode 不能产出长度不一的记录流**。
//
// ## 缺陷（修复前实测）
//
// ODO 布局上 `encode_records` 逐行重编译布局后直接拼接：两行 `CNT=2` / `CNT=3`
// 写出 6 + 7 = 13 字节，CLI 报 `encoded 2 record(s), 13 bytes`、exit 0。
// 随后：
//
//   verify → data length 13 is not a multiple of record length 6   (exit 1)
//   decode → 2 complete record(s) plus 1 trailing byte(s)          (exit 1)
//
// 即 encode 报成功、自家两个读路径都读不回 —— 这是 README 第一原则
// 「绝不静默」的反面：它不报错，它产出一个坏文件。
//
// ## 判据
//
// 定长记录流的定义就是「每条记录等长」（这也是本项目明确不支持 RDW/BDW 的
// 原因）。各行长度由 ODO 对象值决定，那是**行数据**的问题，不是编码器的自由：
// 一旦不等长，语义上已经不是在写定长文件，必须显式失败。

///|
fn vrl_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 R.\n  05 CNT PIC 9(2).\n  05 T OCCURS 1 TO 5 TIMES DEPENDING ON CNT.\n    10 X PIC X(1).\n  05 TAIL PIC X(2).\n",
    ),
  )
}

///|
fn vrl_row(
  layout : RecordLayout,
  cnt : Int32,
  tail : String,
) -> Map[String, CellValue] {
  let text = "{\"R.CNT\":\{cnt},\"R.TAIL\":\"\{tail}\"}"
  parse_jsonl_row(layout, text).unwrap()
}

///|
test "encode_records：各行 ODO 长度一致时正常拼接（2 行 6 字节 = 12）" {
  let layout = vrl_layout()
  let rows : Array[Map[String, CellValue]] = [
    vrl_row(layout, 2, "CD"),
    vrl_row(layout, 2, "EF"),
  ]
  let bytes = match encode_records(layout, rows) {
    Ok(b) => b
    Err(e) => fail("等长行必须能批量编码: " + e.to_display())
  }
  assert_eq(bytes.length(), 12)
  // 每条 6 字节：CNT=02 | X(1..2) 补空格 | TAIL
  assert_eq(bytes[0].to_int(), 0xF0)
  assert_eq(bytes[1].to_int(), 0xF2)
  assert_eq(bytes[6].to_int(), 0xF0)
  assert_eq(bytes[7].to_int(), 0xF2)
}

///|
test "encode_records：ODO 各行长度不一致必须显式报错，不拼出读不回的文件" {
  let layout = vrl_layout()
  let rows : Array[Map[String, CellValue]] = [
    vrl_row(layout, 2, "CD"),
    vrl_row(layout, 3, "EF"),
  ]
  match encode_records(layout, rows) {
    Ok(b) =>
      fail(
        "长度不一致的行必须报错；实际写出 \{b.length()} 字节，而本工具只能读回等长记录流",
      )
    Err(VariableRecordLength(row, first, this_len)) => {
      assert_eq(row, 1)
      assert_eq(first, 6)
      assert_eq(this_len, 7)
    }
    Err(e) => fail("必须是 VariableRecordLength，得到: " + e.to_display())
  }
}

///|
test "encode_records：错误文案说明「只写定长流」并指向 RDW/BDW" {
  let msg = DecodeError::VariableRecordLength(1, 6, 7).to_display()
  assert_true(msg.contains("fixed-length"))
  assert_true(msg.contains("RDW"))
}
