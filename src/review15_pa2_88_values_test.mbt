// 第十五轮评审（parser 域）PA2：level-88 的 `VALUES ARE` / `VALUES IS` 得不到
// 任何值，`88 F.`（完全不写 VALUE）也是 0 值 —— 全部 exit 0、零诊断。
//
// ## 缺陷形态（修复前实测）
//
//     88  F  VALUES ARE 'Y' 'N'.
//       -> values = []            （对照 `VALUE IS` 得 2 个值）
//     88  F.
//       -> values = []、exit 0
//
// 根因：`parse_condition_values` 把三个前缀词按**固定顺序**贪吃
// （`eat_keyword("VALUE")` → `eat_keyword("IS")` → `eat_keyword("VALUES")`）。
// `VALUES` 不在第一位就吃不到 `IS`/`ARE`；而 `ARE` 根本不在词法层的关键字表里，
// 是一个普通标识符，落进取值循环的 `_ => break` —— 于是整个 `'Y' 'N'` 被
// `skip_to_dot` 扫进垃圾桶，一个值都不剩，还不报错。
//
// 修法：`{VALUE | VALUES} [IS | ARE]` 归一成一个入口（IS / ARE 同义、顺序
// 任意）；88 缺少 VALUE 子句、或 VALUE 之后一个取值都没有，都在解析期报错
// （IBM「level-88」要求至少一个取值）。

///|
fn r15pa2_err(cb : String) -> String {
  try {
    let _ = parse_copybook(cb)
    "<无错误>"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "<无错误>"
  }
}

///|
fn r15pa2_values(cb : String) -> Array[String] raise {
  let conds = parse_copybook_conditions(cb)
  if conds.length() == 0 {
    return []
  }
  conds[0].values
}

///|
test "PA2: VALUES ARE 必须得到两个值（修复前 values = []）" {
  let v = r15pa2_values(
    "01 R.\n  05 F PIC X(1).\n  88 FLAG VALUES ARE 'Y' 'N'.\n",
  )
  assert_eq(v.length(), 2)
  assert_eq(v[0], "'Y'")
  assert_eq(v[1], "'N'")
}

///|
test "PA2: VALUES IS / VALUE ARE / VALUE IS 四种前缀写法等价" {
  for
    prefix in [
      "VALUE IS", "VALUE ARE", "VALUES IS", "VALUES ARE", "VALUE", "VALUES",
    ] {
    let v = r15pa2_values(
      "01 R.\n  05 F PIC X(1).\n  88 FLAG \{prefix} 'Y' 'N'.\n",
    )
    assert_eq(v.length(), 2)
    assert_eq(v[0], "'Y'")
    assert_eq(v[1], "'N'")
  }
}

///|
test "PA2: VALUES ARE 后面的 THRU 范围写法仍然成立" {
  let v = r15pa2_values(
    "01 R.\n  05 F PIC 9(1).\n  88 FLAG VALUES ARE 1 THRU 5.\n",
  )
  assert_eq(v.length(), 2)
  assert_eq(v[0], "1")
  assert_eq(v[1], "THRU 5")
}

///|
test "PA2: 88 完全不写 VALUE 必须报错（修复前 0 值、exit 0）" {
  let msg = r15pa2_err("01 R.\n  05 F PIC X(1).\n  88 FLAG.\n")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("88"))
  assert_true(msg.contains("VALUE"))
  // 位置指向 88 那一行
  assert_true(msg.has_prefix("3:"))
}

///|
test "PA2: VALUE 关键词后一个取值都没有必须报错" {
  let msg = r15pa2_err("01 R.\n  05 F PIC X(1).\n  88 FLAG VALUE.\n")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("VALUE"))
  assert_true(msg.contains("至少"))
  assert_true(msg.has_prefix("3:"))
}

///|
test "PA2: VALUES ARE 后一个取值都没有同样报错（不是静默 0 值）" {
  let msg = r15pa2_err("01 R.\n  05 F PIC X(1).\n  88 FLAG VALUES ARE.\n")
  assert_true(msg != "<无错误>")
  assert_true(msg.contains("至少"))
}

///|
test "PA2 回归：单个 VALUE 的 88 与带句点数据的 88 完全不受影响" {
  let v = r15pa2_values("01 R.\n  05 F PIC X(1).\n  88 FLAG VALUE 'Y'.\n")
  assert_eq(v.length(), 1)
  assert_eq(v[0], "'Y'")
  let v2 = r15pa2_values(
    "01 R.\n  05 F PIC X(1).\n  88 A VALUE 'Y'.\n  88 B VALUE 'N'.\n",
  )
  assert_eq(v2.length(), 1)
}
