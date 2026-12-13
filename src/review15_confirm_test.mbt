// 第十五轮复核（收敛轮）：反打面与 fuzz 面找到的 5 条「本轮新代码的边界」。
//
// 这几条都不是新功能，而是**上一轮修复自己的边上**留下的洞：
//   · `find` 的裸路径只补一层 `(1)` → 嵌套 OCCURS 上裸路径查不到，而
//     `encode_record` 对同一个裸路径是认的（同一路径两个入口一个认一个不认）；
//   · SYNC 汇总 NOTE 只做了「全插 / 全不插」两支，中间的「部分插了」仍对每一项
//     宣称插入，被同一份报告的逐行标注当众反驳；
//   · `SIGN LEADING SEPARATE CHARACTER SEPARATE` 的第二个 SEPARATE 报成
//     「缺少 LEADING 或 TRAILING」（用户第 13 列就写着 LEADING）；
//   · ODO 目标为 level-77 stand-alone 项时被接受，`decode` 与 `verify` 对
//     「decode 成功没成功」给互斥结论；
//   · 重复 JSON 键只比源文本 → 转义拼写（`__n\u0069bbles`）仍静默覆盖。

///|
test "review15-confirm: 嵌套 OCCURS 的裸路径命中第一个元素，部分下标链不被当成键" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 G OCCURS 3 TIMES.\n    10 F PIC X(2) OCCURS 2 TIMES.\n",
    ),
  )
  // 叶子路径是 R.G.F(k)(j)；裸路径按「第一个元素」解析
  assert_eq(layout.find("R.G.F").unwrap().path, "R.G.F(1)(1)")
  assert_eq(
    layout.find("R.G.F(3)").unwrap_or_else(() => layout.find("R.G.F").unwrap()).path,
    "R.G.F(1)(1)",
  )
  // 精确的展开路径照常命中
  assert_eq(layout.find("R.G.F(2)(2)").unwrap().path, "R.G.F(2)(2)")
  // 「部分下标链」不是记录键，也不在声明里 → 不返回幻影
  assert_true(layout.find("R.G.F(1)") is None)
}

///|
test "review15-confirm: 混合 SYNC 的 NOTE 不再对每一项宣称插入 slack" {
  let layout = compile_layout(
    parse_copybook(
      "01 R.\n  05 X PIC S9(4) COMP.\n  05 A PIC X(1).\n  05 B PIC S9(4) COMP SYNC.\n  05 C PIC S9(4) COMP SYNC.\n",
    ),
  )
  let report = render_layout(layout)
  // 逐行标注：B 插了 slack、C 本来就对齐
  assert_true(report.contains("slack bytes precede this item"))
  assert_true(report.contains("already aligned"))
  // NOTE 必须跟着真实计数走，不许出现「each such item」
  assert_true(report.contains("1 of them needed slack bytes inserted"))
  assert_false(report.contains("immediately before each such item"))
}

///|
test "review15-confirm: 重复的 SIGN SEPARATE 报「重复子句」而不是「缺少位置词」" {
  let err = try {
    let _ = compile_layout(
      parse_copybook(
        "01 R.\n  05 A PIC S9(3) SIGN LEADING SEPARATE CHARACTER SEPARATE.\n",
      ),
    )
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
  assert_true(err.contains("重复的 SIGN"))
  assert_false(err.contains("缺少 LEADING 或 TRAILING"))
}

///|
test "review15-confirm: ODO 目标不能是 level-77 stand-alone 项" {
  let err = try {
    let _ = compile_layout(
      parse_copybook(
        "77 CNT PIC 9(1).\n01 R.\n  05 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.\n    10 A PIC X(1).\n",
      ),
    )
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
  assert_true(err.contains("level-77"))
  assert_true(err.contains("stand-alone"))
}

///|
test "review15-confirm: 转义拼写的重复键按解码后的名字判重" {
  let layout = compile_layout(parse_copybook("01 R.\n  05 B PIC S9(3).\n"))
  // 两份声明指向同一个键（第二份用 \u 转义）：必须拒绝，不许静默覆盖
  match
    parse_jsonl_row(
      layout, "{\"__nibbles\":{\"R.B\":{\"sign\":13}},\"__n\\u0069bbles\":{}}",
    ) {
    Ok(_) => fail("escaped duplicate key must be refused")
    Err(e) => {
      let msg = e.to_display()
      assert_true(msg.contains("duplicate key"))
      // 消息印解码后的名字
      assert_true(msg.contains("__nibbles"))
    }
  }
}
