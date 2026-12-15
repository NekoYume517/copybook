// review32：verify 对 ODO 变长记录（各条 count 不同）的切分。
//
// 缺陷形态（修复前）：record_length_for_data 只按首条记录算 rec_len，
// 后续记录 count 不同时按固定 rec_len 切分 → 错位解读 / 假通过 / 假 mismatch。
// 修复：ODO 且未显式给 --record-length 时，逐条按自己的实际长度前进。

///|
fn r32_odo_write(cpy : String, dat : String, bytes : Bytes) -> Unit {
  let text = "01 R.\n  05 N PIC 9(1).\n  05 T OCCURS 0 TO 5 TIMES DEPENDING ON N.\n    10 V PIC 9(1).\n"
  @fs.write_string_to_file(cpy, text) catch {
    _ => ()
  }
  @fs.write_bytes_to_file(dat, bytes) catch {
    _ => ()
  }
}

///|
fn r32_odo_run(
  sub : String,
  args : Array[String],
) -> (Int32, Array[String], Array[String]) {
  let outs : Array[String] = []
  let warns : Array[String] = []
  let argv : Array[String] = ["copybook", sub]
  for a in args {
    argv.push(a)
  }
  let prev = diag_capture_begin()
  let code = run_cli(argv, l => outs.push(l), l => warns.push(l))
  let diags = diag_capture_end(prev)
  for d in diags {
    warns.push(d)
  }
  (code, outs, warns)
}

///|
fn r32_odo_cleanup(cpy : String, dat : String) -> Unit {
  @fs.remove_file(cpy) catch {
    _ => ()
  }
  @fs.remove_file(dat) catch {
    _ => ()
  }
}

///|
test "review32: verify 对变长 ODO 记录按各自实际长度切分（不误判）" {
  let cpy = "_r32_odo.cpy"
  let dat = "_r32_odo.dat"
  // record0: N=1 → '1' + '2' = 2 字节 (F1 F2)
  // record1: N=3 → '3' + '4' '5' '6' = 4 字节 (F3 F4 F5 F6)
  // 合计 6 字节。修复前按首条 rec_len=2 切成 3 条 → 第 2/3 条错位。
  r32_odo_write(cpy, dat, b"\xF1\xF2\xF3\xF4\xF5\xF6")
  let (code, _, warns) = r32_odo_run("verify", [
    "--copybook", cpy, "--data", dat,
  ])
  let joined = StringBuilder()
  for w in warns {
    joined.write_string(w)
  }
  let text = joined.to_string()
  // 修复后：2 条记录，各自逐字节往返 → exit 0（EXIT_OK），结论报 2 record(s)。
  inspect(code, content="0")
  assert_true(text.contains("2 record(s)"))
  assert_false(text.contains("3 record(s)"))
  r32_odo_cleanup(cpy, dat)
}

///|
test "review32: verify ODO 计数越界报数据错误（真实归因，非假 --record-length 措辞）" {
  let cpy = "_r32_odo3.cpy"
  let dat = "_r32_odo3.dat"
  // record0 N=01 实际 2 字节；record1 N=09 超出声明 0..5。
  r32_odo_write(cpy, dat, b"\xF0\xF1\xC1\xF0\xF9")
  let (code, _, warns) = r32_odo_run("verify", [
    "--copybook", cpy, "--data", dat,
  ])
  let joined = StringBuilder()
  for w in warns {
    joined.write_string(w)
  }
  let text = joined.to_string()
  // 修复前：探测失败退回静态上界 → 造出假长度 → 撞越界守卫 → 假 --record-length 措辞 + exit 2。
  // 修复后：归因到 ODO 计数越界，exit 1（EXIT_DATA）。
  inspect(code, content="1")
  assert_true(text.contains("cannot determine the ODO record length"))
  assert_false(text.contains("--record-length"))
  r32_odo_cleanup(cpy, dat)
}

///|
test "review32: decode -h / --help 不算机读正文（不压 advisory）" {
  assert_false(machine_output_from_args(["copybook", "decode", "-h"]))
  assert_false(machine_output_from_args(["copybook", "decode", "--help"]))
  // 正常机读仍为 true。
  assert_true(
    machine_output_from_args(["copybook", "decode", "--format", "jsonl"]),
  )
}
