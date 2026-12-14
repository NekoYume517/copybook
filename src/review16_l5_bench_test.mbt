// review16 L5 的循环基准（`RecordLayout::find`）。
//
// 这个文件**不**对时间做断言（计时在 CI 上不稳），它只是把三条热路径跑够多次，
// 让「修复前 / 修复后」的墙钟对比有可测的量级：
//
//   · baseline     : 只编译 2000 字段的布局（扣除进程启动 + 编译，用于算每调用成本）
//   · bare-hit     : 裸名命中首字段（第 4 步扫描）
//   · miss         : 不存在的路径（四步全走）
//   · exact-hit    : 精确路径命中末字段（第 1 步查表）
//
// 每条路径跑 `l5_bench_iters` 轮。`checksum` 打印出来是为了阻止编译器把整个
// 循环优化掉。测量方法（见报告）：
//
//   moon test --release src/review16_l5_bench_test.mbt -i N
//
// 取 3 次墙钟的中位数，减去 baseline 的那一份，再除以 l5_bench_iters。

///|
let l5_bench_iters : Int32 = 200

///|
fn l5_bench_layout() -> RecordLayout {
  compile_layout(parse_copybook(l5_n_fields(2000))) catch {
    _ => abort("compile")
  }
}

///|
fn l5_bench_run(layout : RecordLayout, kind : Int32) -> Int64 {
  let mut acc : Int64 = 0
  let mut i = 0
  while i < l5_bench_iters {
    let hit = match kind {
      0 => layout.find("F0000")
      1 => layout.find("R.NO-SUCH-FIELD")
      _ => layout.find("R.F1999")
    }
    match hit {
      Some(f) => acc = acc + (f.offset.to_int64() + 1L)
      None => acc = acc + 7L
    }
    i = i + 1
  }
  acc
}

///|
test "review16 L5 bench: baseline (compile only)" {
  let layout = l5_bench_layout()
  assert_eq(layout.fields.length(), 2000)
}

///|
test "review16 L5 bench: bare-name hit path" {
  let layout = l5_bench_layout()
  // 每次命中首字段：offset 0 + 1
  assert_eq(l5_bench_run(layout, 0), l5_bench_iters.to_int64())
}

///|
test "review16 L5 bench: miss path" {
  let layout = l5_bench_layout()
  // 每次未命中：+7
  assert_eq(l5_bench_run(layout, 1), 7L * l5_bench_iters.to_int64())
}

///|
test "review16 L5 bench: exact hit path" {
  let layout = l5_bench_layout()
  // 每次精确命中末字段：offset 1999 + 1
  assert_eq(l5_bench_run(layout, 2), 2000L * l5_bench_iters.to_int64())
}
