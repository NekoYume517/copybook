// 文档里引用的测试条数必须等于源码树里真实的 `test` 块数。
//
// 为什么需要这条：2026-11-29 核对时 `docs/DEMO.md` 写的是 **799**，而当时的实数
// 已是 **820** —— 中间两轮（CB-21、CB-22 与本轮的行为级用例）加了 21 条测试，
// 没有一条回头改文档，也没有任何测试会红。ltcode（LT39）和 bitnum（第 19 轮）
// 都早已用同一种办法把这件事锁死，copybook 一直没跟。
//
// 锁的是**推导关系**而不是某个数：`moon test` 的总数 = 树里 `test "…" {` 块的
// 条数，所以从树里数出来的就是它。这样文档里的声明可以在套件内部核对，不用
// 起外部进程、不依赖构建缓存。
//
// **两种书写形态都要认**（2026-11-29 审查补）：文档里既有
//   `Total tests: 822, passed: 822, failed: 0.`
//   `moon test      # 822 个测试，全绿`
// 第一版只认前一种，于是 `docs/DEMO.md` 里 `# 799 个测试` 那一行明明漂了 23 条，
// 锁却是绿的 —— 「锁住了一个数、放过了同一件事的另一种写法」。现在两种都抽出来，
// **每一处**都必须等于实数。
//
// 只有两个目录能放测试（`src/`、`cmd/copybook/`），与 bitnum 那条同形。

///|
/// 源码树里的 test 块数。读不到目录时 raise，调用方决定怎么报。
fn cb_test_block_count() -> Int32 raise {
  let mut total = 0
  for dir in ["src", "cmd/copybook"] {
    for name in @fs.read_dir(dir) {
      if name.has_suffix(".mbt") {
        let text = @fs.read_file_to_string("\{dir}/\{name}")
        for line in text.split("\n") {
          // `test "…" {` 在第 0 列；注释里的 `test` 前面有 `//`，不会误计。
          if line.has_prefix("test \"") {
            total = total + 1
          }
        }
      }
    }
  }
  total
}

///|
/// 只数一个目录的 test 块数。单独留一份是为了让「两个目录都被数到」可被断言：
/// 把 `cb_test_block_count` 的目录列表改坏时，下面那条自检会红。
fn cb_dir_test_block_count(dir : String) -> Int32 raise {
  let mut total = 0
  for name in @fs.read_dir(dir) {
    if name.has_suffix(".mbt") {
      let text = @fs.read_file_to_string("\{dir}/\{name}")
      for line in text.split("\n") {
        if line.has_prefix("test \"") {
          total = total + 1
        }
      }
    }
  }
  total
}

///|
/// 从 `from` 起读一段连续数字；没有数字返回 -1。
fn cb_leading_number(from : String) -> Int32 {
  let mut n = 0
  let mut any = false
  for ch in from.to_array() {
    if ch >= '0' && ch <= '9' {
      n = n * 10 + (ch.to_int() - '0'.to_int())
      any = true
    } else {
      break
    }
  }
  if any {
    n
  } else {
    -1
  }
}

///|
/// 从 `s` 的尾部向前读一段连续数字（跳过尾随空白）；没有数字返回 -1。
/// 用于 `# 822 个测试` 这种「数在前、标记在后」的形态。
fn cb_trailing_number(s : String) -> Int32 {
  let chars = s.to_array()
  let mut i = chars.length() - 1
  while i >= 0 && (chars[i] == ' ' || chars[i] == '\t') {
    i = i - 1
  }
  let end = i
  while i >= 0 && chars[i] >= '0' && chars[i] <= '9' {
    i = i - 1
  }
  if end <= i {
    return -1
  }
  let mut n = 0
  for k = i + 1; k <= end; k = k + 1 {
    n = n * 10 + (chars[k].to_int() - '0'.to_int())
  }
  n
}

///|
/// 文档里出现的**每一处**测试条数声明。两种形态都认：
/// - `Total tests: N, passed: …`
/// - `<任意前缀> # N 个测试…`
///
/// 返回空数组表示「一处都没找到」，调用方必须判失败（否则「全部相等」是空转）。
fn cb_quoted_totals(doc : String) -> Array[Int32] raise {
  let text = @fs.read_file_to_string(doc)
  let out : Array[Int32] = []
  for line in text.split("\n") {
    let trimmed = line.trim_start()
    if trimmed.has_prefix("Total tests:") {
      let n = cb_leading_number(trimmed[13:].trim_start().to_owned())
      if n >= 0 {
        out.push(n)
      }
    }
    // `moon test      # 822 个测试，全绿` —— 用 split 定位标记，不依赖 find。
    // split 返回的是迭代器，手工数一下有几段、并留下第一段。
    // 只认「紧邻」的两种当前态写法，不做关键词猜：
    //   1. `<任意前缀> # N 个测试`  —— `#`、数字、标记三者紧挨；
    //   2. `<数字> 测试全绿`         —— 数字紧挨标记。
    // 历史叙述（PLAN.md「截至 2026-11-10 是 217 个测试…」）两条都不满足。
    // 第一版按关键词猜（行里出现 `moon test` 就算），而那一行后半句恰好提到
    // 了 `moon test`，于是 217 又被当成当前值 —— 锁自己报了错。
    let mut seen = 0
    let mut before = ""
    for part in line.split("个测试") {
      if seen == 0 {
        before = part.to_owned()
      }
      seen = seen + 1
    }
    if seen > 1 {
      let trimmed_before = before.trim_end()
      if trimmed_before.contains("#") {
        let n = cb_trailing_number(trimmed_before.to_owned())
        if n >= 0 {
          out.push(n)
        }
      }
    }
    let mut seen2 = 0
    let mut before2 = ""
    for part in line.split("测试全绿") {
      if seen2 == 0 {
        before2 = part.to_owned()
      }
      seen2 = seen2 + 1
    }
    if seen2 > 1 {
      let n2 = cb_trailing_number(before2.trim_end().to_owned())
      if n2 >= 0 {
        out.push(n2)
      }
    }
  }
  out
}

///|
test "docs: DEMO 与 PLAN 里每一处测试条数都等于源码树真实条数" {
  let actual = cb_test_block_count() catch { _ => -1 }
  // 哨兵：树里确实有几百条测试，所以一个坏掉的读取器不能以 `0 == 0` 混过。
  assert_true(actual > 150)
  // **CB-29（2026-11-29）**：这把锁此前只扫 `docs/DEMO.md`，于是 `PLAN.md` 顶部
  // 状态行的「799 测试全绿」一路漂到 826 仍无人红 —— 与 §34.2.2「计数锁只认
  // 一处，另一处漂了它仍然绿」是同一个形状。两个文件用同一套识别规则、同一
  // 个期望值；`PLAN.md` 里的历史叙述（带日期、不带 `测试全绿`）照旧不进来。
  for doc in ["docs/DEMO.md", "PLAN.md"] {
    let quoted : Array[Int32] = cb_quoted_totals(doc) catch { _ => [] }
    // 至少抽到一处，否则下面的循环是空转。
    assert_true(quoted.length() > 0)
    for n in quoted {
      if n != actual {
        fail("\{doc} quotes \{n} tests somewhere, the tree has \{actual}")
      }
    }
  }
}

///|
test "docs: 计数器的两个目录都真的被数到" {
  // 反向自检。第一版这里只写 `assert_true(cmd_only >= 10)`：把
  // `cb_test_block_count` 的目录列表改坏（例如少算 `cmd/copybook`），
  // `cmd_only` 仍是几十条、照样绿 —— 正确实现与被破坏实现在那条断言下不可区分。
  // 现在要求 `total == src + cmd`，少算任何一个目录都会红。
  let total = cb_test_block_count() catch { _ => -1 }
  let src_only = cb_dir_test_block_count("src") catch { _ => -1 }
  let cmd_only = cb_dir_test_block_count("cmd/copybook") catch { _ => -1 }
  assert_true(src_only > 0)
  assert_true(cmd_only > 0)
  assert_eq(total, src_only + cmd_only)
}
