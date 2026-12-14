// D1（trap）：`DecodeError::RecordRemainder(_, 0, _).to_display()` 除零崩。
//
// `DecodeError` 是 `pub(all) suberror`，任何调用方都能构造 `record_length = 0`：
//
//     let e = DecodeError::RecordRemainder(5, 0, 1)
//     println(e)                       // Show 直接复用 to_display
//
// 旧实现该分支做 `total / record_length`（`5 / 0`）—— Int32 整除零点就是
// trap（整个过程 abort）。`Show` 复用 `to_display`，于是**打印一个错误对象**
// 就能把进程打死，而打印错误的场合恰恰是已经出错、最需要看到文案的场合
// （`.unwrap()` 失败、日志、CLI 的 diag 路径）。
//
// 修法：`record_length <= 0` 时只说「长度不是记录长度的整数倍」，不给
// complete 计数（那个数在数学上无定义）。

///|
test "review16 D1: RecordRemainder with record_length 0 prints instead of trapping" {
  let msg = DecodeError::RecordRemainder(5, 0, 1).to_display()
  assert_true(
    msg.contains("data length 5 is not a multiple of record length 0"),
  )
  // 不给 complete 计数：`5 / 0` 无定义，任何数字都是编出来的
  assert_false(msg.contains("complete"))
  // 尾随字节数仍然要说明（这是调用方真正需要的行动信息）
  assert_true(msg.contains("trailing"))
  assert_true(msg.contains("1"))
}

///|
test "review16 D1: Show reuses the same message and cannot trap either" {
  // `Show` 直接复用 `to_display`，所以打印错误对象与取文案必须同一结论。
  let e = DecodeError::RecordRemainder(9, 0, 3)
  let shown = "\{e}"
  assert_eq(shown, e.to_display())
  assert_false(shown.contains("complete"))
  // 挑个真会崩的形态做对照：负数记录长度同样不能走到 complete 计数那一支
  let neg = DecodeError::RecordRemainder(9, -1, 3).to_display()
  assert_false(neg.contains("complete"))
  assert_true(neg.contains("record length -1"))
}

///|
test "review16 D1: the ordinary remainder message is unchanged" {
  // 反向锁：record_length > 0 的文案逐字不变（CB-5 的判据与措辞）。
  assert_eq(
    DecodeError::RecordRemainder(5, 4, 1).to_display(),
    "data length 5 is not a multiple of record length 4: 1 complete record(s) plus 1 trailing byte(s)",
  )
}
