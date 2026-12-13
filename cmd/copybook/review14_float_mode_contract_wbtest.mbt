// 第十四轮评审 K3（cli 域）：`--float-mode` 实际接受 6 种拼写，而 usage 行与
// 错误文案只写 2 种 —— 契约漂移（帮助/报错说「只接受 hfp|ieee」，实现接受
// hfp/ibm/hex/ieee/ieee754/binary）。
//
// ## 缺陷形态（主仓复验为真）
//
//     --float-mode ibm      → exit 0，落到 Hfp
//     --float-mode hex      → exit 0，落到 Hfp
//     --float-mode binary   → exit 0，落到 Ieee754
//     --float-mode ieee754  → exit 0，落到 Ieee754
//
// 四条别名都能用，但 `usage_text()` 写的是 `[--float-mode hfp|ieee]`，报错文案
// 也只列两种。用户按帮助敲不会用别名；按报错猜不出 `ibm` 为什么能过。
//
// ## 修法
//
// 取值集合做成**单一真源**（`float_mode_spellings()` / `float_mode_metavar()` /
// `float_mode_from_spelling`）：usage 的 metavar、usage 的说明段、错误文案三处
// 全部从它渲染。**别名本身保留**——它们落到正确语义，删掉是另一种破坏。
//
// `option_signatures` 与 usage 的同源对拍（review13 那条）必须继续绿：metavar
// 展开成 `hfp|ibm|hex|ieee|ieee754|binary` 之后仍然只是 `--float-mode` 后面的
// 一个 token，不新增也不减少选项键。

///|
/// COMP-1 一份记录：4 字节。
const R14K3_CPY_TEXT : String = "01 R.\n  05 A PIC S9(4) COMP-1.\n"

///|
/// HFP 下的 1.5（`0x41 0x18 0x00 0x00`）。
const R14K3_HFP_BYTES : Bytes = b"\x41\x18\x00\x00"

///|
/// IEEE 754 binary32 下的 1.5（`0x3F 0xC0 0x00 0x00`）。
const R14K3_IEEE_BYTES : Bytes = b"\x3F\xC0\x00\x00"

///|
/// 临时目录（`_build/` 在 .gitignore 里）。
const R14K3_DIR : String = "_build/review14_k3"

///|
/// 写好 copybook 与一份数据文件，返回 `(copybook 路径, 数据路径)`。
fn r14k3_setup(tag : String, data : Bytes) -> (String, String) {
  @fs.create_dir(R14K3_DIR) catch {
    _ => ()
  }
  let cpy = R14K3_DIR + "/k3_" + tag + ".cpy"
  let dat = R14K3_DIR + "/k3_" + tag + ".dat"
  @fs.write_string_to_file(cpy, R14K3_CPY_TEXT) catch {
    _ => abort("review14 K3: cannot write \{cpy}")
  }
  @fs.write_bytes_to_file(dat, data) catch {
    _ => abort("review14 K3: cannot write \{dat}")
  }
  (cpy, dat)
}

///|
/// 跑一条 `decode --format jsonl`，返回 `(退出码, stdout 正文)`。
fn r14k3_decode(cpy : String, dat : String, mode : String) -> (Int32, String) {
  let outs : Array[String] = []
  let code = run_cli(
    [
      "copybook", "decode", "--copybook", cpy, "--data", dat, "--float-mode", mode,
    ],
    line => outs.push(line),
    _ => (),
  )
  (code, outs.join("\n"))
}

///|
test "review14 K3: 六个拼写全部落到正确语义（行为级）" {
  let (hfp_cpy, hfp_dat) = r14k3_setup("hfp", R14K3_HFP_BYTES)
  let (ieee_cpy, ieee_dat) = r14k3_setup("ieee", R14K3_IEEE_BYTES)
  // 两组别名各自与规范拼写逐字节同解
  for mode in ["hfp", "ibm", "hex"] {
    let (code, text) = r14k3_decode(hfp_cpy, hfp_dat, mode)
    if code != 0 {
      fail(
        "--float-mode \{mode} 是 HFP 的别名，必须 exit 0，实际 exit \{code}",
      )
    }
    if !text.contains("1.5") {
      fail(
        "--float-mode \{mode} 应把 41 18 00 00 解释成 HFP 的 1.5，实际输出: \{text}",
      )
    }
  }
  for mode in ["ieee", "ieee754", "binary"] {
    let (code, text) = r14k3_decode(ieee_cpy, ieee_dat, mode)
    if code != 0 {
      fail(
        "--float-mode \{mode} 是 IEEE 的别名，必须 exit 0，实际 exit \{code}",
      )
    }
    if !text.contains("1.5") {
      fail(
        "--float-mode \{mode} 应把 3F C0 00 00 解释成 IEEE 的 1.5，实际输出: \{text}",
      )
    }
  }
  // 反证：同一串字节在另一组拼写下不是 1.5（别名不是「怎么都对」）
  let (_code, wrong) = r14k3_decode(hfp_cpy, hfp_dat, "ieee")
  if wrong.contains("1.5") {
    fail("41 18 00 00 在 IEEE 下不应解出 1.5，实际输出: \{wrong}")
  }
  for f in [hfp_cpy, hfp_dat, ieee_cpy, ieee_dat] {
    @fs.remove_file(f) catch {
      _ => ()
    }
  }
}

///|
test "review14 K3: 拼写集合是单一真源，6 种、两组、互不重复" {
  let spellings = float_mode_spellings()
  inspect(spellings.length(), content="6")
  // 组内归属与语义一致（别名不是随便映射）
  for s in ["hfp", "ibm", "hex"] {
    match float_mode_from_spelling(s) {
      Some(@lib.Hfp) => ()
      Some(@lib.Ieee754) => fail("\{s} 应落到 HFP，实际落到 IEEE")
      None => fail("\{s} 必须被接受")
    }
  }
  for s in ["ieee", "ieee754", "binary"] {
    match float_mode_from_spelling(s) {
      Some(@lib.Ieee754) => ()
      Some(@lib.Hfp) => fail("\{s} 应落到 IEEE，实际落到 HFP")
      None => fail("\{s} 必须被接受")
    }
  }
  // 表里没有第 7 种；未知拼写一律 None（不会静默取默认值）
  assert_true(float_mode_from_spelling("quad") is None)
  assert_true(float_mode_from_spelling("") is None)
  // metavar 由同一张表渲染
  inspect(float_mode_metavar(), content=spellings.join("|"))
  // 大小写不敏感（旧行为，不许回退）
  match float_mode_from_spelling("IBM") {
    Some(@lib.Hfp) => ()
    _ => fail("`IBM` 必须与 `ibm` 同义")
  }
}

///|
test "review14 K3: usage 的 metavar 列出全部接受的拼写（四个子命令逐个）" {
  let metavar = float_mode_metavar()
  let full = usage_text()
  let mut seen = 0
  for line in full.split("\n") {
    if line.has_prefix("  copybook ") && line.contains("--float-mode") {
      seen = seen + 1
      if !line.contains("--float-mode " + metavar) {
        fail(
          "usage 行里的 --float-mode metavar 没写全 \{metavar}: \{line}",
        )
      }
    }
  }
  inspect(seen, content="4")
  // 说明段也必须把全部拼写摆出来（旧实现只写 hfp|ieee）
  for s in float_mode_spellings() {
    if !full.contains(s) {
      fail("usage 正文没有提到被接受的拼写 '\{s}'")
    }
  }
  // 子命令帮助与总帮助走同一个渲染器
  for sub in subcommand_names() {
    let sub_usage = subcommand_usage_text(sub)
    if !sub_usage.contains("--float-mode " + metavar) {
      fail("`copybook \{sub} --help` 的 metavar 没写全: \{sub_usage}")
    }
  }
}

///|
/// 跑一条 CLI，返回 `(退出码, 诊断行)`。
fn r14k3_run(argv : Array[String]) -> (Int32, Array[String]) {
  let outs : Array[String] = []
  let warns : Array[String] = []
  let code = run_cli(argv, line => outs.push(line), line => warns.push(line))
  (code, warns)
}

///|
test "review14 K3: 错误文案列出全部接受的拼写" {
  for sub in subcommand_names() {
    let (code, warns) = r14k3_run(["copybook", sub, "--float-mode", "quad"])
    inspect(code, content="2")
    let text = warns.join("\n")
    // 报错本身要点名是 --float-mode，并给出能用的拼写
    if !text.contains("--float-mode") {
      fail("`\{sub}` 的 --float-mode 报错没提 --float-mode: \{text}")
    }
    for s in float_mode_spellings() {
      if !text.contains(s) {
        fail(
          "`\{sub}` 的 --float-mode 报错没有列出被接受的拼写 '\{s}': \{text}",
        )
      }
    }
    // 原文里的非法值要回显（否则用户不知道是哪个 token）
    if !text.contains("quad") {
      fail(
        "`\{sub}` 的 --float-mode 报错没有回显非法值 'quad': \{text}",
      )
    }
  }
}
