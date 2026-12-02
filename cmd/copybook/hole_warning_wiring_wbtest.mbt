// CB-21-3 的**接入判据**（2026-11-29；行为级一半在 31.8-4 收口时补上）。
//
// ## 为什么单独一条
//
// 第一版 CB-21-3 的测试只断言了 `layout_hole_warning` 的文案与
// `render_layout` 的 `HOLES:` 行。把 CLI 里三个 `warn_layout_holes(layout)`
// 调用点全删掉之后，测试**仍然 796/796 全绿** —— 正是第二十轮 CB-20-1 记下的
// 那条教训（「只做文案、不做接入 → 反向验证全绿」）在同一轮里重演了一次。
//
// ## 判据分两重，缺一不可
//
//   1. **行为级**：真跑 `cmd_decode` / `cmd_encode` / `cmd_verify` / `cmd_layout`，
//      看它们**实际写出了什么**。这才是「CLI 把它打出来了」的直接证据。
//   2. **源码级**：`warn_layout_holes(layout)` 作为语句恰好 3 处。这一条只用来
//      解释行为级红的时候该去哪儿找，单独存在没有判别力（见上）。
//
// ## 行为级此前为什么没做成、现在怎么做
//
// 本文件第一版写着「真跑 `cmd_verify`，用 stderr 捕获」，但实际只做了源码级：
// MoonBit 没有**可替换的 stderr sink**，`eprintln` 一写出去测试就看不见。
// 2026-11-29 把警告类诊断改走 `main.mbt` 的 `diag()`（默认 `eprintln`，测试
// 期间换成收集器），这条路才通。不加 `process` 依赖去起子进程 —— 那会改
// `cmd` 包的依赖面，而问题只在一个出口上。

///|
/// 4 字节布局：A X(1) | FILLER X(2) | B X(1)。中部洞 `[1,3)`，2 字节。
fn cb213_wiring_copybook() -> String {
  "01 R.\n    05 A PIC X(1).\n    05 FILLER PIC X(2).\n    05 B PIC X(1).\n"
}

///|
/// 跑一个子命令并返回 (退出码, 它写出的全部诊断行)。
/// `json` 给了就作为 encode 的 `--json`；decode / verify / layout 不需要。
fn cb213_run(
  sub : String,
  cpy_text : String,
  json : String?,
) -> (Int32, Array[String]) {
  let cpy = "_cb213_wiring.cpy"
  let dat = "_cb213_wiring.dat"
  let out = "_cb213_wiring.out"
  let js = "_cb213_wiring.jsonl"
  // 写 String 而不是 `to_bytes()`：在 1.0 上 `String::to_bytes()` 是 UTF-16LE
  // （实测 "01 R.\n" → 48 00 49 00 32 00 82 00 46 00 0A 00），写出去的 .cpy
  // 每个字符两个字节，`load_layout` 读到就是 Err（exit 1）—— 第一版 fixture
  // 正是这么红的，而它红的路径不走 `diag()`，所以收集器里是空的，看起来像
  // 「命令什么都没说就退了 1」。
  @fs.write_string_to_file(cpy, cpy_text) catch {
    _ => ()
  }
  // 两条合法记录，**EBCDIC**：0xC1='A'，0x40=空格，0xC2='B'。
  // 第一版这里写的是 ASCII `A  BA  B`，三个「警告确实写出」用例照样全绿 ——
  // 因为非法字节 0x20 落在 FILLER 里被吞掉，而干净的 `A PIC X(4)` 布局上
  // 同一份数据是 `invalid EBCDIC byte 0x20 at offset 1`（实测）。真正抓住
  // 这个错的是下面「无洞布局 exit 0」那条，所以那条不是附带断言，是哨兵。
  let data = b"\xC1\x40\x40\xC2\xC1\x40\x40\xC2"
  @fs.write_bytes_to_file(dat, data) catch {
    _ => ()
  }
  let json_path : String? = match json {
    Some(text) => {
      @fs.write_string_to_file(js, text) catch {
        _ => ()
      }
      Some(js)
    }
    None => None
  }
  let opts : Options = {
    copybook: Some(cpy),
    data: Some(dat),
    json: json_path,
    out: Some(out),
    format: "jsonl",
    record_length: None,
    float_mode: @lib.Hfp,
    given: [],
  }
  let prev = diag_capture_begin()
  let code = match sub {
    "decode" => cmd_decode(opts, test_out)
    "encode" => cmd_encode(opts, test_out)
    "verify" => cmd_verify(opts, test_out)
    "layout" => cmd_layout(opts, test_out)
    _ => abort("cb213_run: unknown sub \{sub}")
  }
  let lines = diag_capture_end(prev)
  @fs.remove_file(cpy) catch {
    _ => ()
  }
  @fs.remove_file(dat) catch {
    _ => ()
  }
  @fs.remove_file(out) catch {
    _ => ()
  }
  @fs.remove_file(js) catch {
    _ => ()
  }
  (code, lines)
}

///|
/// 一条记录 4 字节、中部 2 字节是洞的布局：`layout_static_gaps` 必须非空，
/// 否则下面几条行为级用例全在「无洞」那条分支上空转。
fn cb213_wiring_layout() -> @lib.RecordLayout raise {
  @lib.compile_layout(@lib.parse_copybook(cb213_wiring_copybook()))
}

///|
test "CB-21-3 前提：样本布局确实有一个 2 字节的静态洞" {
  let gaps = @lib.layout_static_gaps(cb213_wiring_layout())
  inspect(gaps.length(), content="1")
  inspect(gaps[0].0, content="1")
  inspect(gaps[0].1, content="3")
}

///|
test "CB-21-3 行为级：verify 真的把空洞警告写到了诊断出口" {
  let (code, lines) = cb213_run("verify", cb213_wiring_copybook(), None)
  // 警告不是拒绝：verify 对合法数据仍 exit 0
  inspect(code, content="0")
  let hits = lines.filter(fn(l) { l.contains("0x40") && l.contains("[1,3)") })
  inspect(hits.length(), content="1")
  // 文案必须逐字来自权威实现，不许在 CLI 里再拼一遍（CB-22-1 的教训）
  inspect(hits[0], content=@lib.layout_hole_warning([(1, 3)]))
}

///|
test "CB-21-3 行为级：decode 也写一次，且只写一次" {
  let (code, lines) = cb213_run("decode", cb213_wiring_copybook(), None)
  inspect(code, content="0")
  inspect(
    lines.filter(fn(l) { l.contains("0x40") && l.contains("[1,3)") }).length(),
    content="1",
  )
}

///|
test "CB-21-3 行为级：encode 也写一次" {
  // `warn_layout_holes` 在读 JSON 之前就被调用（`cmd_encode` 里顺序如此），
  // 所以 JSONL 给空文件也行：这里要断言的是警告，不是编码结果。
  // 不测退出码 —— 空输入会走 `encode: input contains no records`，与本条无关。
  let (_, lines) = cb213_run("encode", cb213_wiring_copybook(), Some(""))
  inspect(
    lines.filter(fn(l) { l.contains("0x40") && l.contains("[1,3)") }).length(),
    content="1",
  )
}

///|
test "CB-21-3 行为级：layout 子命令不往 stderr 打空洞警告（报告里已有 HOLES 行）" {
  // `2>&1` 合并时重复两遍是这条禁令的原因，所以这里必须看「它写了什么」，
  // 而不是看源码里有没有那一行。
  let (code, lines) = cb213_run("layout", cb213_wiring_copybook(), None)
  inspect(code, content="0")
  inspect(
    lines.filter(fn(l) { l.contains("0x40") && l.contains("[1,3)") }).length(),
    content="0",
  )
}

///|
test "CB-21-3 行为级：无洞布局上三个子命令都不出声（不误伤）" {
  let clean = "01 R.\n    05 A PIC X(4).\n"
  for sub in ["decode", "verify"] {
    let (code, lines) = cb213_run(sub, clean, None)
    inspect(code, content="0")
    inspect(lines.filter(fn(l) { l.contains("0x40") }).length(), content="0")
  }
  let (_, elines) = cb213_run("encode", clean, Some(""))
  inspect(elines.filter(fn(l) { l.contains("0x40") }).length(), content="0")
}

///|
test "CB-21-3: warn_layout_holes 在三个子命令里各被调用一次（源码级，辅助）" {
  // 这一条单独没有判别力：删掉调用点后它才会红，而「调用点在但走了另一个
  // 出口」它是看不见的。留着是为了行为级红时能直接定位。
  let src = @fs.read_file_to_string("cmd/copybook/main.mbt")
  let mut calls = 0
  for line in src.split("\n") {
    if line.trim() == "warn_layout_holes(layout)" {
      calls = calls + 1
    }
  }
  inspect(calls, content="3")
}

///|
test "CB-21-3: 警告类诊断必须走可替换出口，不许直接 eprintln（否则行为级全部失明）" {
  // 守的是「有人把 `advisory(` / `diag(` 改回 `eprintln(`」这一种回退：那样测试
  // 看不见输出，行为级用例会因为**收集到 0 条**而红 —— 这里再把原因点明。
  let src = @fs.read_file_to_string("cmd/copybook/main.mbt")
  assert_false(src.contains("eprintln(@lib.layout_hole_warning("))
  assert_false(src.contains("eprintln(@lib.layout_sync_inert_warning("))
  assert_false(src.contains("eprintln(@lib.layout_sync_warning("))
  // 空洞 / SYNC 是**提示**：走 `advisory()`，写机读正文时可以被压掉（CB-41）。
  assert_true(src.contains("advisory(@lib.layout_hole_warning("))
  // 生产分支必须是 `eprintln`。这一条**只能源码级**：变异实测把
  // `None => eprintln(text)` 改成 `None => ()`，全绿 —— 收集器开着时永远走
  // `Some`。所以这里钉的是字面，而且钉在**唯一**那个发射点 `emit_diag` 上
  // （CB-41 之后 `diag` / `advisory` 都只是薄包装）。
  // 只看函数体，不看整个文件：`main.mbt` 的注释里为了解释这个变异，原样引用了
  // `None => ()`，整文件搜索会撞上注释（第一版正是这么红的）。
  let emitter = cb_fn_body(src, "fn emit_diag(")
  assert_true(emitter.contains("eprintln(text)"))
  assert_true(emitter.contains("diag_enabled.val"))
  assert_true(emitter.contains("should_emit_diag_kind("))
  assert_false(emitter.contains("None => ()"))
  // **致命错误不受闸管辖**（CB-41）：`diag` 里出现 `diag_enabled` 就是把
  // 「闸连错误一起吞」那条缺陷又接回去了。
  let fatal = cb_fn_body(src, "fn diag(")
  assert_false(fatal.contains("diag_enabled"))
  assert_true(fatal.contains("DiagKind::Fatal"))
  // 提示那一层必须是 Advisory，否则拆出来的两个出口又合成一个。
  let note = cb_fn_body(src, "fn advisory(")
  assert_true(note.contains("DiagKind::Advisory"))
}

///|
/// `fn <签名前缀>` 到下一个空行为止的文本；找不到时返回空串（上面的断言会红）。
fn cb_fn_body(src : String, prefix : String) -> String {
  let lines = src.split("\n")
  let mut out = ""
  let mut inside = false
  for line in lines {
    if !inside && line.has_prefix(prefix) {
      inside = true
    } else if inside && line.trim() == "" {
      break
    }
    if inside {
      out = out + line.to_owned() + "\n"
    }
  }
  out
}
