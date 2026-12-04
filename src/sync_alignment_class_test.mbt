// SYNC 对齐的**家族级**判据（2026-12-04 验收修复）。
//
// ## 判据来源：外部规范，不是本仓文档
//
// IBM Enterprise COBOL for z/OS「Slack bytes within records」
// （https://www.ibm.com/docs/en/cobol-zos/6.4.0?topic=clause-slack-bytes-within-records）
// 与 Fujitsu COBOL2000「SYNCHRONIZED clause」表 16
// （https://bs2manuals.ts.fujitsu.com/psCOBOL2000V16en/synchronized-clause-cobol-compiler-reference-manual-2022-11-162-22036866.html）
//
// 算法：前置字节数 P（含已插入的 slack）除以 m，r = P mod m；r 为 0 不补，
// 否则补 m-r 字节，插在对齐项**之前**、计入所属组长度。
//   m = 2  BINARY/COMP/COMP-5，1-4 位
//   m = 4  BINARY/COMP/COMP-5，**>= 5 位**；COMP-1；INDEX/POINTER
//   m = 8  COMP-2
//   DISPLAY / COMP-3 / PACKED-DECIMAL：SYNC 当注释（不对齐）
//
// ## 为什么这些用例不能用「自洽」代替
//
// `decode -> encode` 在任何偏移方案下都逐字节一致，`verify` 因此对错误布局
// 也报 byte-identical。所以本文件的每个期望值都是**从规范手算**的绝对偏移与
// 记录长度，与实现如何算无关。

///|
fn sac_compile(cb : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(cb))
}

///|
fn sac_off(layout : RecordLayout, path : String) -> Int32 raise ParseError {
  // 精确查优先；OCCURS 展开后的键形如 `R.T.U.W(1)(1)`，同名叶子会有多份，
  // 所以退化成「路径等于它或以它开头」的扫描，取第一份 —— 这些用例里第一份
  // 就是规范要钉的那个偏移。
  match layout.find(path) {
    Some(f) => f.offset
    None => {
      let want = path.to_lower()
      for f in layout.all_fields {
        let got = f.path.to_lower()
        if got == want || got.has_prefix(want + "(") {
          return f.offset
        }
      }
      raise InvalidLayout("sac_off: no field matching \{path}")
    }
  }
}

///|
/// IBM 的「位数」是 PIC 里数字位的**总数**：`S9(4)V99` 是 6 位 -> m=4。
/// 按整数位（4 位）判会得 m=2，这是本仓验收失败的那个错误。
test "SYNC class: 边界 2/4 由数字位总数决定，1-4 位 m=2、>=5 位 m=4" {
  let cases : Array[(String, Int32)] = [
    ("S9(1)", 2),
    ("S9(4)", 2),
    ("S9(5)", 4),
    ("S9(9)", 4),
    ("S9(10)", 4),
    ("S9(18)", 4),
    // 小数位也算数字位：4+2=6 -> m=4（按整数位 4 判会错成 2）
    ("S9(4)V99", 4),
    // 3+2=5 -> m=4（按整数位 3 判会错成 2）
    ("S9(3)V9(2)", 4),
    // 2+2=4 -> m=2（整数位与总数同侧，两版一致）
    ("S9(2)V99", 2),
  ]
  let mut seen = 0
  for (pic, want_m) in cases {
    // 前置 1 字节，所以 r = 1 mod m；m=2 -> slack 1 -> off 2；m=4 -> slack 3 -> off 4
    let layout = sac_compile(
      "01  R.\n    05  P  PIC X(1).\n    05  F  PIC \{pic} COMP SYNC.\n",
    )
    assert_eq(sac_off(layout, "R.F"), want_m)
    seen = seen + 1
  }
  assert_eq(seen, 9)
}

///|
/// 前置 0..8 字节逐一扫：offset 必须等于「向上取整到 m 的倍数」。
test "SYNC class: 前置 0..8 字节 × m ∈ {2,4} —— offset == ceil(P/m)*m" {
  let mut cells = 0
  for prefix in 0..<9 {
    for (pic, m) in [("S9(4)", 2), ("S9(5)", 4)] {
      let head = if prefix == 0 { "" } else { "    05  P  PIC X(\{prefix}).\n" }
      let layout = sac_compile(
        "01  R.\n\{head}    05  F  PIC \{pic} COMP SYNC.\n",
      )
      let off = sac_off(layout, "R.F")
      let r = prefix % m
      let want = if r == 0 { prefix } else { prefix + (m - r) }
      assert_eq(off, want)
      assert_eq(layout.byte_length, want + (if m == 2 { 2 } else { 4 }))
      cells = cells + 1
    }
  }
  assert_eq(cells, 18)
}

///|
/// COMP-1 -> 4、COMP-2 -> 8；COMP-3 / DISPLAY 上的 SYNC 是注释。
test "SYNC class: COMP-1 边界 4、COMP-2 边界 8、COMP-3 与 DISPLAY 的 SYNC 无效" {
  // 前置 1 字节：COMP-1(4) -> off 4；COMP-2(8) -> off 8
  let c1 = sac_compile(
    "01  R.\n    05  P  PIC X(1).\n    05  F  COMP-1 SYNC.\n",
  )
  assert_eq(sac_off(c1, "R.F"), 4)
  assert_eq(c1.byte_length, 8)
  let c2 = sac_compile(
    "01  R.\n    05  P  PIC X(1).\n    05  F  COMP-2 SYNC.\n",
  )
  assert_eq(sac_off(c2, "R.F"), 8)
  assert_eq(c2.byte_length, 16)
  // COMP-3 / DISPLAY 不参与对齐：前置 1 字节 -> off 1，不插 slack
  let c3 = sac_compile(
    "01  R.\n    05  P  PIC X(1).\n    05  F  PIC S9(5) COMP-3 SYNC.\n    05  G  PIC X(1) SYNC.\n",
  )
  assert_eq(sac_off(c3, "R.F"), 1)
  assert_eq(sac_off(c3, "R.G"), 4)
  assert_eq(c3.byte_length, 5)
}
