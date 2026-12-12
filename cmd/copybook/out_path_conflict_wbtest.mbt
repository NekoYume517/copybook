// 第九轮评审（2026-12-12）：`encode --out` 撞上输入文件时把输入覆盖掉。
//
// ## 缺陷形态
//
//     copybook encode --copybook r.cpy --json rows.jsonl --out rows.jsonl
//
// 旧实现 **exit 0**，把 rows.jsonl 原地写成定长记录流（实测：8 字节
// `c1 c2 40 40 f0 f0 f1 f2`）。那份 JSONL 往往就是上游唯一的产物 ——
// 覆盖后 `decode` 读不回来（"not valid UTF-8"），而工具一个字都没提示。
//
// 这与本仓其它地方的判据完全相悖：原子写出（失败不产出文件）、`InvalidBypass`
// 宁拒不改 0x40、文本超宽报错不截断 —— 全是「宁可拒绝也不静默损坏」。
//
// 修法：`--out` 与 `--json` / `--copybook` 指向同一文件时报用法错误（exit 2），
// **一个字节都不写**，且检查在读文件之前。
//
// 白盒测试锁的是判定函数（`main` 里 `@sys.exit` 测不了退出码，这与
// `option_whitelist_wbtest.mbt` 同一个理由）。CLI 层的实际报文见 REVIEW.md。

///|
test "review9: 同一路径的三种写法都判为撞车" {
  // 裸路径、`./` 前缀、单个/重复反斜杠、末尾分隔符
  for
    out in [
      "rows.jsonl", "./rows.jsonl", ".\\rows.jsonl", ".\\\\rows.jsonl", "rows.jsonl/",
    ] {
    assert_true(output_path_conflict(out, "rows.jsonl", "r.cpy") is Some(_))
  }
}

///|
test "review9: 撞 --copybook 也要拦" {
  match output_path_conflict("r.cpy", "rows.jsonl", "r.cpy") {
    Some((which, other)) => {
      inspect(which, content="--copybook")
      inspect(other, content="r.cpy")
    }
    None => fail("must refuse to overwrite the copybook")
  }
}

///|
test "review9: 不同路径不拦（不许把正常用法也拦掉）" {
  assert_true(output_path_conflict("out.dat", "rows.jsonl", "r.cpy") is None)
  // 前缀相同的不同文件名不能误判
  assert_true(
    output_path_conflict("rows.jsonl.bak", "rows.jsonl", "r.cpy") is None,
  )
  assert_true(
    output_path_conflict("a/rows.jsonl", "rows.jsonl", "r.cpy") is None,
  )
}

///|
test "review9: 归一化只做词法动作，不假装 realpath" {
  // 记录清楚边界：`..` 不在归一范围内（把它当字符串解会引入新的误判，
  // 所以这里显式锁住「不处理」）。
  inspect(normalize_path("./a\\b//c.jsonl"), content="a/b/c.jsonl")
  assert_true(normalize_path("./a/../b.jsonl") != normalize_path("b.jsonl"))
}

///|
test "review10: 大小写要折叠（NTFS 上 rows.jsonl 与 ROWS.jsonl 是同一个文件）" {
  // **上一轮这条断言锁反了**：它断言「大小写不归一」，于是
  // `encode --json rows.jsonl --out ROWS.jsonl` 被判成两个文件 → exit 0、
  // 那份 JSONL 被原地覆盖成记录流（与 REVIEW §2.1 修掉的形态逐字节同结果）。
  // 判据不是「词法归一器应该多纯」，而是「哪一侧会丢文件」：折叠在大小写
  // 敏感的文件系统上多拦一对互不相同的路径，用户改个输出路径即可；不折叠
  // 在不敏感的文件系统上直接销毁输入。
  assert_true(normalize_path("A.jsonl") == normalize_path("a.jsonl"))
  match output_path_conflict("ROWS.jsonl", "rows.jsonl", "r.cpy") {
    Some((which, other)) => {
      inspect(which, content="--json")
      inspect(other, content="rows.jsonl")
    }
    None => fail("case-only difference must be refused: same file on NTFS")
  }
  // 反向也要拦（--out 小写、--json 大写）
  assert_true(
    output_path_conflict("rows.jsonl", "ROWS.jsonl", "r.cpy") is Some(_),
  )
}
