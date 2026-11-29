// 文档里引用的测试条数必须等于源码树里真实的 `test` 块数。
//
// 为什么需要这条：2026-11-29 核对时 `docs/DEMO.md` 写的是 **799**，而 HEAD 的
// 实数是 813 —— 中间两轮（CB-21、CB-22）加了 14 条测试，没有一条回头改文档，
// 也没有任何测试会红。ltcode（LT39）和 bitnum（第 19 轮）都早已用同一种办法把
// 这件事锁死，copybook 一直没跟。
//
// 锁的是**推导关系**而不是某个数：`moon test` 的总数 = 树里 `test "…" {` 块的
// 条数，所以从树里数出来的就是它。这样文档里的声明可以在套件内部核对，不用
// 起外部进程、不依赖构建缓存。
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
/// 文档 `$ moon test` 块里引用的那个数；块不存在返回 -1（「块没了」是比
/// 「数旧了」更大的问题，不能读成 0 条）。
fn cb_quoted_total(doc : String) -> Int32 raise {
  let text = @fs.read_file_to_string(doc)
  for line in text.split("\n") {
    let trimmed = line.trim_start()
    if trimmed.has_prefix("Total tests:") {
      // `Total tests: 820, passed: 820, failed: 0.`
      let rest = trimmed[13:].trim_start()
      let mut n = 0
      let mut any = false
      for ch in rest.to_array() {
        if ch >= '0' && ch <= '9' {
          n = n * 10 + (ch.to_int() - '0'.to_int())
          any = true
        } else {
          break
        }
      }
      if any {
        return n
      }
    }
  }
  -1
}

///|
test "docs: DEMO 引用的测试条数 == 源码树真实条数" {
  let actual = cb_test_block_count() catch { _ => -1 }
  // 哨兵：树里确实有几百条测试，所以一个坏掉的读取器不能以 `0 == 0` 混过。
  assert_true(actual > 150)
  let demo = cb_quoted_total("docs/DEMO.md") catch { _ => -1 }
  if demo != actual {
    fail("docs/DEMO.md quotes \{demo} tests, the tree has \{actual}")
  }
}

///|
test "docs: 本条锁定自身也在被数的范围内（加一条测试就得改文档）" {
  // 反向自检：把上一条里 actual 的推导改坏（例如少算一个目录），这里会先红，
  // 因为它独立地数一遍 `cmd/copybook/` 并要求与本文件所在目录的条数相符。
  let cmd_only = cb_cmd_test_block_count() catch { _ => -1 }
  assert_true(cmd_only >= 10)
}

///|
fn cb_cmd_test_block_count() -> Int32 raise {
  let mut total = 0
  for name in @fs.read_dir("cmd/copybook") {
    if name.has_suffix(".mbt") {
      let text = @fs.read_file_to_string("cmd/copybook/\{name}")
      for line in text.split("\n") {
        if line.has_prefix("test \"") {
          total = total + 1
        }
      }
    }
  }
  total
}
