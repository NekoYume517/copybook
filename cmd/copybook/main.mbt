// CLI —— copybook 命令行工具
//
// 四个子命令：layout / decode / encode / verify
//
// **每个子命令接受哪些选项不在这里手写**（第十二轮评审 D2）：`option_signatures`
// 是唯一真源，`usage_text()`、`copybook <sub> --help` 与 `allowed_options`
// 全部从它渲染。上一轮之前这三处各写一遍，`verify` 的用法行漏了
// `--record-length`（白名单里有、实际也接受），按 usage 敲就少一个能用的选项。
//
// 退出码：0 成功 / 1 数据错误 / 2 用法错误
//
// 参数解析手写（不引入 argparse）：四个子命令的参数集很小，手写更可控，
// 也避免把 `--record-length` 这类项目特有语义硬塞进通用解析器。

///|
/// 退出码常量
const EXIT_OK : Int32 = 0

///|
const EXIT_DATA : Int32 = 1

///|
const EXIT_USAGE : Int32 = 2

///|
/// 用法说明（打印到 stderr）。
///
/// **用法行是渲染出来的，不是手写的**（第十二轮评审 D2）：`verify` 的用法行
/// 曾经写死成 `--copybook <file.cpy> --data <file.dat>`，而它的白名单里还有
/// `--record-length` 与全局的 `--float-mode`，两条路各说一套、谁都不报错。
/// 现在每一行都来自 `option_signatures`，与 `allowed_options` 同源。
fn usage_text() -> String {
  let sb = StringBuilder()
  sb.write_string("copybook — COBOL copybook 编解码工具\n\n")
  sb.write_string("用法:\n")
  for sub in subcommand_names() {
    sb.write_string(subcommand_usage_line(sub) + "\n")
  }
  // `--float-mode` 在四个用法行里都已经列出来（白名单里也有）；这一段只解释
  // 它的语义，不再充当第二个白名单。**说明文字也从唯一真源渲染**（第十四轮
  // 评审 K3）：接受哪些拼写只在 `float_mode_spellings` 里写一次。
  sb.write_string(
    "\n全局选项（四个子命令都接受，上面每一行都已列出）:\n",
  )
  sb.write_string(
    "  --float-mode " +
    float_mode_metavar() +
    "  COMP-1/COMP-2 的字节解释方式（默认 hfp）\n",
  )
  sb.write_string(
    "                         " +
    float_mode_spellings_hfp().join(" / ") +
    " = IBM z/OS 主机十六进制浮点（base-16 指数）\n",
  )
  sb.write_string(
    "                         " +
    float_mode_spellings_ieee().join(" / ") +
    " = IEEE 754 binary32/binary64（GnuCOBOL/x86）\n",
  )
  sb.write_string(
    "                         两者字节布局互不兼容，必须先确定数据源属于哪一种\n",
  )
  sb.write_string("\n退出码: 0 成功 / 1 数据错误 / 2 用法错误\n")
  sb.to_string()
}

///|
/// `copybook <sub> --help` 打印的用法：只有这一个子命令的那一行。
///
/// 与 `usage_text()` 走**同一个渲染器**（`subcommand_usage_line`），所以
/// 「总帮助」与「子命令帮助」不可能对同一件事说两种话。
fn subcommand_usage_text(sub : String) -> String {
  let sb = StringBuilder()
  sb.write_string("copybook — COBOL copybook 编解码工具\n\n")
  sb.write_string("用法:\n")
  sb.write_string(subcommand_usage_line(sub) + "\n")
  sb.write_string("\n退出码: 0 成功 / 1 数据错误 / 2 用法错误\n")
  sb.to_string()
}

///|
/// 解析后的命令行选项。
priv struct Options {
  mut copybook : String?
  mut data : String?
  mut json : String?
  mut out : String?
  mut format : String
  mut record_length : Int32?
  /// COMP-1 / COMP-2 的字节解释方式（`hfp` 默认 / `ieee`）。
  ///
  /// 这不是"精度选项"，而是**数据源属性**：IBM z/OS 写 HFP、
  /// GnuCOBOL / Micro Focus 写 IEEE 754，同一份 copybook 两种字节布局完全
  /// 互不兼容。默认 `hfp`（本项目目标平台）。见 `--float-mode`。
  mut float_mode : @lib.FloatMode
  /// 显式出现过的选项键（NEW-8：用于「子命令级白名单」校验）。
  ///
  /// 旧实现只做全局键识别，于是 encode 静默接受 --data / --format /
  /// --record-length 这些对它毫无意义的选项（exit 0）。打错一个子命令名
  /// 或从别的命令复制过来时，用户得不到任何反馈。
  given : Array[String]
}

///|
/// 逐个 token 解析 `--key value` 形式。
///
/// 支持 `--key=value` 与 `--key value` 两种写法（后者更常见于手敲）。
/// 未知选项直接报错 —— 静默忽略会让 "打错一个字就用了默认值" 变得不可见。
fn parse_options(args : ArrayView[String]) -> Result[Options, String] {
  let opts : Options = {
    copybook: None,
    data: None,
    json: None,
    out: None,
    format: "jsonl",
    record_length: None,
    float_mode: @lib.Hfp,
    given: [],
  }
  let mut i = 0
  let n = args.length()
  while i < n {
    let tok = args[i]
    // 拆 --key=value
    let mut key = tok
    let mut inline_value : String? = None
    match tok.find("=") {
      Some(eq) => {
        key = tok[:eq].to_owned()
        inline_value = Some(tok[eq + 1:].to_owned())
      }
      None => ()
    }
    // **`--` 结束选项**（POSIX 惯例，2026-12-10 修正）：旧实现把 `--` 当未知
    // 选项报错（`layout --copybook=x --` → exit 2）。这里把 `--` 当终止符；
    // 本 CLI 没有位置参数，因此 `--` 之后若还有 token 一律报「多余参数」。
    if key == "--" && inline_value is None {
      if i + 1 < n {
        return Err(
          "unexpected argument '\{args[i + 1]}' after '--' (this command takes no positional arguments)",
        )
      }
      break
    }
    //
    // **值位不许吞掉另一个选项**（2026-11-21 审计）：`--copybook --data c.dat`
    // 旧实现把 `--data` 当作 `--copybook` 的值吃掉，随后 `c.dat` 变成
    // "unknown option 'c.dat'" —— 真正的问题（缺值）被错位诊断掩盖。
    // 以 `--` 开头的 token 一律视为选项；要传这种路径用内联写法
    // `--copybook=--weird.cpy`（内联值不经过这里）。单短横线（`-x.cpy`）
    // 不是选项前缀，照旧当值。
    let take_value = fn() -> Result[String, String] {
      match inline_value {
        Some(v) => Ok(v)
        None =>
          if i + 1 >= n {
            Err("option \{key} requires a value")
          } else if args[i + 1].has_prefix("--") {
            Err(
              "option \{key} requires a value, but the next token '\{args[i + 1]}' looks like another option (use the inline form \{key}=... when the value itself starts with '--')",
            )
          } else {
            i = i + 1
            Ok(args[i])
          }
      }
    }
    match key {
      "--copybook" => {
        opts.given.push("--copybook")
        match take_value() {
          Ok(v) => opts.copybook = Some(v)
          Err(e) => return Err(e)
        }
      }
      "--data" => {
        opts.given.push("--data")
        match take_value() {
          Ok(v) => opts.data = Some(v)
          Err(e) => return Err(e)
        }
      }
      "--json" => {
        opts.given.push("--json")
        match take_value() {
          Ok(v) => opts.json = Some(v)
          Err(e) => return Err(e)
        }
      }
      "--out" => {
        opts.given.push("--out")
        match take_value() {
          Ok(v) => opts.out = Some(v)
          Err(e) => return Err(e)
        }
      }
      "--format" => {
        opts.given.push("--format")
        match take_value() {
          Ok(v) => opts.format = v
          Err(e) => return Err(e)
        }
      }
      "--record-length" => {
        opts.given.push("--record-length")
        match take_value() {
          Ok(v) =>
            match parse_positive_int(v) {
              Some(n) => opts.record_length = Some(n)
              None =>
                return Err(
                  "--record-length expects a positive integer, got '\{v}'",
                )
            }
          Err(e) => return Err(e)
        }
      }
      "--float-mode" => {
        opts.given.push("--float-mode")
        match take_value() {
          Ok(v) =>
            // 取值表在 `float_mode_from_spelling`（唯一真源），错误文案也从
            // 同一张表渲染，所以「接受 6 种、文案只写 2 种」不可能再漂。
            match float_mode_from_spelling(v) {
              Some(m) => opts.float_mode = m
              None =>
                return Err(
                  "--float-mode expects one of \{float_mode_metavar()} (\{float_mode_spellings_hfp().join(", ")} = IBM 主机 HFP, 默认; \{float_mode_spellings_ieee().join(", ")} = GnuCOBOL/x86 IEEE 754), got '\{v}'",
                )
            }
          Err(e) => return Err(e)
        }
      }
      _ => return Err("unknown option '\{key}'")
    }
    i = i + 1
  }
  Ok(opts)
}

///|
/// 解析正整数（只用 ASCII 数字，拒绝空串/负数/杂字符/溢出）。
///
/// **必须防 Int32 回绕**（NEW-3，2026-11-04 审计）：旧实现逐位
/// `v = v * 10 + digit` 无溢出检查，于是
/// `--record-length 4294967300` 回绕成 **4**——恰好等于某个布局的长度，
/// `decode` 因此静默成功 exit 0、零提示，而用户要求的记录长度与实际用的
/// 完全不同（`9999999999` 会回绕成 1410065407）。更坏的情形是回绕成
/// 大于布局的值，把大文件按错误边界切分。
///
/// 项目里已有同类先例：`src/lexer.mbt` 的 `parse_digits` 明确用「超过 9 位
/// 直接拒绝」来防 OCCURS 的回绕，并在注释里说明踩过这个坑。CLI 侧漏了同一
/// 防护，这里补上，且判定放在**乘之前**（否则乘以 10 本身就可能已经溢出）。
fn parse_positive_int(s : StringView) -> Int32? {
  let n = s.length()
  if n == 0 {
    return None
  }
  // 位数上限：Int32 最大 2147483647 是 10 位，但记录长度不可能到这个量级
  // （远大于任何真实记录）。超过 9 位一律拒绝，既防溢出又不误伤。
  if n > 9 {
    return None
  }
  let mut v = 0
  for i = 0; i < n; i = i + 1 {
    let c = s[i]
    if c < '0' || c > '9' {
      return None
    }
    v = v * 10 + (c.to_int() - '0'.to_int())
  }
  if v <= 0 {
    None
  } else {
    Some(v)
  }
}

///|
/// 从文件读 copybook 并编译布局，**同时把源文本交回调用方**。
///
/// CB-20-1（2026-11-28 审计）：`SYNC` 警告需要在非 layout 子命令上也出现，
/// 而「这份 copybook 声明了几处 SYNC」只能从源文本判定（布局层的
/// `FieldLayout.is_synced` 会把组项上的 SYNC 下发给叶子，口径不同）。
/// 这里顺手把文本带出来，免得再读一次文件、也免得两条路径读到不同内容。
fn collect_odo_min_counts(
  specs : Array[@lib.FieldSpec],
  prefix : String,
  out : Map[String, Int32],
) -> Unit {
  for s in specs {
    let path = if prefix == "" { s.name } else { prefix + "." + s.name }
    match s.occurs_depending_on {
      Some(_) => out[path.to_lower()] = s.occurs_min
      None => ()
    }
    collect_odo_min_counts(s.children, path, out)
  }
}

///|
fn try_compile_with_counts(
  specs : Array[@lib.FieldSpec],
  counts : Map[String, Int32],
  float_mode : @lib.FloatMode,
) -> Result[@lib.RecordLayout, String] {
  try @lib.compile_layout_with_counts_mode(specs, counts, float_mode) catch {
    e => Err(e.to_display())
  } noraise {
    v => Ok(v)
  }
}

///|
fn load_layout_with_text_mode(
  path : String,
  float_mode : @lib.FloatMode,
  allow_odo_template : Bool,
) -> Result[(@lib.RecordLayout, String), String] {
  let text = match read_text_file(path) {
    Some(Ok(t)) => t
    Some(Err(msg)) => return Err(msg)
    None => return Err("cannot read copybook '\{path}'")
  }
  let specs = match compile_specs(text) {
    Ok(s) => s
    Err(msg) => return Err("copybook parse error: \{msg}")
  }
  match try_compile(specs, float_mode) {
    Ok(l) => Ok((l, text))
    Err(msg) => {
      // 静态布局按 ODO 声明上界摊平；上界超过 2M 时 layout 加载会失败，
      // 但数据命令的实际 count 可能很小（review20）。此时用每个 ODO 的
      // 最小 count 编译一份「模板布局」：ODO 对象按约束都在表之前，模板
      // 足以读出对象值，decode/encode/verify 会在运行期按真实 count 重编译。
      if allow_odo_template && msg.contains("flattening limit") {
        let counts : Map[String, Int32] = Map([])
        collect_odo_min_counts(specs, "", counts)
        if counts.length() > 0 {
          match try_compile_with_counts(specs, counts, float_mode) {
            Ok(l) => return Ok((l, text))
            Err(_) => ()
          }
        }
      }
      Err("layout error: \{msg}")
    }
  }
}

///|
fn load_layout_with_text(
  path : String,
  float_mode : @lib.FloatMode,
) -> Result[(@lib.RecordLayout, String), String] {
  load_layout_with_text_mode(path, float_mode, true)
}

///|
/// 从文件读 copybook 并编译静态布局（`layout` 子命令用：必须按声明上界，
/// 不能用运行期 ODO 模板）。
fn load_layout(
  path : String,
  float_mode : @lib.FloatMode,
) -> Result[@lib.RecordLayout, String] {
  match load_layout_with_text_mode(path, float_mode, false) {
    Ok(pair) => Ok(pair.0)
    Err(msg) => Err(msg)
  }
}

///|
/// 分隔 try 的边界：@lib.parse_copybook raise @lib.ParseError
fn compile_specs(text : String) -> Result[Array[@lib.FieldSpec], String] {
  match try_parse(text) {
    Ok(s) => Ok(s)
    Err(msg) => Err(msg)
  }
}

///|
fn try_parse(text : String) -> Result[Array[@lib.FieldSpec], String] {
  let r : Result[Array[@lib.FieldSpec], @lib.ParseError] = try_parse_raw(text)
  match r {
    Ok(s) => Ok(s)
    Err(e) => Err(e.to_display())
  }
}

///|
fn try_parse_raw(
  text : String,
) -> Result[Array[@lib.FieldSpec], @lib.ParseError] {
  try @lib.parse_copybook(text) catch {
    e => Err(e)
  } noraise {
    v => Ok(v)
  }
}

///|
fn try_compile(
  specs : Array[@lib.FieldSpec],
  float_mode : @lib.FloatMode,
) -> Result[@lib.RecordLayout, String] {
  try @lib.compile_layout_with_float_mode(specs, float_mode) catch {
    e => Err(e.to_display())
  } noraise {
    v => Ok(v)
  }
}

///|
/// 读文本文件（UTF-8），并**校验它是真的 UTF-8**。
///
/// 旧实现直接用 `@fs.read_file_to_string`，它对非法字节是宽松解码：
/// 坏槽位留在 String 里，随后 `lexer.mbt` 的 `split_lines` 在
/// `get_char(i).unwrap()` 上 `moonbit_panic`，进程以 `0xC0000409`
/// （abort）退出 —— 既不是 1（数据错误）也不是 2（用法错误）。
/// 最容易撞上的是 Windows 记事本「另存为 → Unicode」产出的 UTF-16LE，
/// 或者某些工具写出的孤立代理项 `ED A0 80`（2026-11-26 审计，P0）。
///
/// 这里先按字节校验（`validate_utf8`），非法时返回**带文件名与字节偏移**
/// 的用法级提示；同时单独识别 UTF-16/UTF-32 的 BOM，直接告诉用户该文件
/// 该另存成什么。校验通过后才交给 core 的解码器（此时它不会 panic）。
///
/// 返回 `Some(Ok(text))` / `Some(Err(msg))` / `None`（读不出来）。
fn read_text_file(path : String) -> Result[String, String]? {
  let raw = match read_binary_file(path) {
    Some(b) => b
    None => return None
  }
  match non_utf8_bom_name(raw) {
    Some(name) =>
      return Some(
        Err(
          "'\{path}' starts with a \{name} byte-order mark: this tool reads UTF-8 only (a copybook re-saved by Notepad as \u{201C}Unicode\u{201D} is the usual cause) — re-save it as UTF-8 without a BOM",
        ),
      )
    None => ()
  }
  match validate_utf8(raw) {
    Err((off, why)) =>
      return Some(
        Err(
          "'\{path}' is not valid UTF-8: \{why} at byte offset \{off} (the file is probably UTF-16 or otherwise mis-encoded) — re-save it as UTF-8",
        ),
      )
    Ok(_) => ()
  }
  Some(Ok(@unicode.to_utf8_string(raw)))
}

///|
/// 读二进制文件。
fn read_binary_file(path : String) -> Bytes? {
  try Some(@fs.read_file_to_bytes(path)) catch {
    _ => None
  } noraise {
    v => v
  }
}

///|
/// 在 stderr 上补一条 SYNC 警告 —— **读布局层的唯一权威**（CB-21-2，2026-11-29）。
///
/// 第二十轮（CB-20-1）为了让 `verify` / `decode` / `encode` 也出声，在这里
/// **重新扫了一遍 copybook 源文本**数 `SYNC` 关键字；于是同一份 copybook 在
/// `layout`（数叶子）和 `verify`（数源文本声明）上可能报出两个数字，实测：
///
///   `05 M SYNC.` + 2 个孩子          layout 2 / verify 1
///   `05 M1 SYNC.` + `05 M2 SYNC.`    layout 3 / verify 2
///   `05 G1 SYNC.` + 三层嵌套 2 叶子   layout 2 / verify 1
///   组级 SYNC 但组内没有叶子          layout 不报 / verify 1
///
/// 现在两边都读 `RecordLayout::sync_summary()`，文案与 `render_layout` 的
/// 汇总警告同源（`@lib.layout_sync_warning`），不可能再分叉。
///
/// 「组上声明但没有任何基本项受影响」的情形单列一条**不同的**诊断，

///|
/// 布局有空洞时在 stderr 上出声（CB-21-3，2026-11-29）。
///
/// 「空洞」= 记录里没有任何字段承载、只能靠旁路键保真的字节（FILLER 中部区，
/// 或只有重定义视图覆盖而该视图解不出的尾部区）。本工具内部能逐字节往返
/// （`__record_bytes` 回填），所以 `verify` 报 `byte-identical` 是真的 ——
/// 但那几个字节**只活在 `decode → JSONL → encode` 这条侧道里**。手写 JSONL、
/// 外部工具过滤 `__` 键、把值喂给下游系统之后，它们会静默变成 0x40（合法空格，
/// 损坏的记录看着仍然正常）。四个子命令此前没有一处提过这件事。
///
/// `layout` 不调它：报告里已有 `HOLES:` 机读行，重复打到 stderr 会让
/// `2>&1` 合并后出现两遍。
///

///|
/// 诊断信息的**可替换出口**（31.8-4 收口，2026-11-29）。
///
/// `hole_warning_wiring_wbtest.mbt` 与 `sync_inert_wording_wbtest.mbt` 此前都
/// 写着「行为级：真跑 `cmd_verify`，用 stderr 捕获」，但两条都没有真做：
/// MoonBit 没有**可替换的 stderr sink**，`eprintln` 一写出去测试就看不见了，
/// 于是两条都退成了「断言退出码 + 源码里有某个子串」—— 而源码子串正是
/// CB-20-1 证明过会全绿放过的那种判据。
///
/// 出路不是加 `process` 依赖去起子进程（那会改 `cmd` 包的依赖面，且 CI 上
/// `moon test` 内再 `moon run` 有递归构建的坑），而是把**这一个出口**做成
/// 可替换的：`diag()` 默认 `eprintln`，测试期间换成收集器。
///
/// **CB-28（2026-11-29 第三十五轮）：全 CLI 的诊断都走这个出口**，不再只限
/// 警告。第一版刻意只给警告用，理由是「其余 `eprintln` 是用法/数据错误，测
/// 它们没有收益」—— 这个理由经不起数：`main.mbt` 里裸 `eprintln` 共 47 处
/// （用法错误 18、数据错误 25、提示/成功结论 4），其中「`verify` 的结论行」
/// 与「`verify` 的数据错误行」恰恰是脚本和文档直接依赖的判据（README/DEMO
/// 引用 `verify: N record(s) OK, byte-identical roundtrip`），而它们在改造前
/// 只能靠源码子串断言。改造成本 = 同一个文件里 47 处 `eprintln(` → `diag(`，
/// 零库层 API 变更、零行为变更（默认分支仍然写 stderr）。
///
/// `None` = 真写 stderr（生产路径）。`Some(buf)` = 追加到 buf 且**不**写 stderr。
let diag_sink : Ref[Array[String]?] = { val: None, }

///|
/// 后端有没有**独立的 stderr**。
///
/// wasm-gc 没有：core 的 `console.mbt` 写着 `eprintln` “Currently not
/// supported on Wasm-gc backend, will fallback to standard output”，于是
/// `decode` 的 JSONL 正文里会混进一行 `warning: ...`，下游解析器当场
/// 报 invalid JSON（2026-12-01 复现：`copybook decode > out.jsonl` 之后
/// 用自家 `encode` 读回，报 line 1 invalid JSON）。
#cfg(target="wasm-gc")
fn backend_has_stderr() -> Bool {
  false
}

///|
#cfg(not(target="wasm-gc"))
fn backend_has_stderr() -> Bool {
  true
}

///|
/// 一条提示该不该真的写出去（**只对提示生效**）。
///
/// 判据只有两条：后端能不能分开两条流、这条命令的正文是不是机读产物。
/// 没有独立 stderr 又正在写 JSONL 时，宁可丢掉这行提示，也不让它把正文
/// 变成非 JSON —— 提示是冗余信息（`layout` 的 `HOLES:` 行已经机读地
/// 报告过同一件事），被污染的正文则会让下游直接失败。
///
/// **错误与结论不走这条判据**（CB-41）：见 `should_emit_diag_kind`。
fn should_emit_diag(has_stderr : Bool, machine_output : Bool) -> Bool {
  has_stderr || !machine_output
}

///|
/// 提示总闸：`main` 在跑命令前按上面的判据设定。
///
/// 它只管 `advisory()`。**致命错误与结论行不受它管辖** —— 那是 CB-41：
/// wasm-gc 上 `decode --copybook nope.cpy --format jsonl` 曾是
/// stdout 0 B / stderr 0 B / exit 1，一次失败的退出码配一片空白输出。
let diag_enabled : Ref[Bool] = { val: true, }

///|
/// 诊断的两种性质（CB-41，2026-12-03）。
///
/// 旧实现只有一条闸（`diag_enabled`），闸关掉时连致命错误一起吞。闸的
/// 本意是「别让提示污染 JSONL 正文」，而失败路径**根本不产出正文**：
/// 该压的只有提示，不该压错误。
enum DiagKind {
  /// 提示：布局风险（SYNC 未对齐 / 空洞字节 / 尾字节被跳过）。
  /// 丢掉它只是少一条信息；`layout` 的 `HOLES:` 行仍在机读地报告同一件事。
  Advisory
  /// 错误与结论：用法错误、数据错误、`verify` / `encode` 的结论行。
  /// 丢掉它等于把「失败」伪装成「什么都没发生」。
  Fatal
}

///|
/// 这一类诊断该不该写出去。
///
/// `Fatal` **恒真**：`should_emit_diag` 描述的只是「提示能不能忍」。
fn should_emit_diag_kind(kind : DiagKind, enabled : Bool) -> Bool {
  match kind {
    Fatal => true
    Advisory => enabled
  }
}

///|
/// 这条命令行的 **stdout** 是不是机读正文。
///
/// 只有 `decode --format jsonl` 是：`decode` 把记录写到 stdout，默认就是
/// jsonl。`--format table` 是给人看的报告，写报告时诊断照旧出去。
///
/// **两件曾经被误判成机读的事**（与 CB-41 同一处，2026-12-03）：
///
/// - `--json` 是 **encode 的输入**（`--json <file.jsonl>`），encode 的正文
///   是一条写在 stderr 的结论行，stdout 上一个字节都没有。旧实现一见
///   `--json` 就 `return true`，于是没有独立 stderr 的后端上
///   `encode --json x.jsonl` 的全部提示被压掉 —— 而且只压 `--json x` 这一种
///   写法（`--json=x` 走不进那个分支），同一件事两种拼写得到两种行为。
/// - `--format csv` 没有任何子命令接受（`cmd_decode` 只认 jsonl / table，
///   其余在写正文之前就报用法错误），旧实现把它算成机读，判据还把这条
///   不可达状态当成契约锁住。
///
/// 判据收紧到「真的会往 stdout 写 jsonl」：其余命令的正文是报告与结论，
/// 丢掉诊断只会少信息。
fn machine_output_from_args(args : Array[String]) -> Bool {
  let mut sub = ""
  let mut format = "jsonl"
  let mut i = 1
  while i < args.length() {
    let a = args[i]
    if sub == "" && a.length() > 0 && a[0] != '-' {
      sub = a
    } else if sub != "" && a == "--format" && i + 1 < args.length() {
      // **只认子命令之后的 --format**（review32）：parse_options 只解析
      // `args[2:]`，子命令之前的 `--format` 它根本看不到（按默认 jsonl 输出）。
      // 旧实现不管位置都读，于是 `copybook --format table decode ...` 被误判成
      // 非机读、在无 stderr 后端保留 advisory 污染纯 JSONL stdout。判据必须与
      // parse_options 对「--format 属于谁」的口径一致。
      format = args[i + 1]
      i = i + 1
    } else if sub != "" && a.has_prefix("--format=") {
      format = a[9:a.length()].to_owned()
    }
    i = i + 1
  }
  sub == "decode" && format == "jsonl" && !help_in_key_position(args[2:])
}

///|
/// 写一条诊断。生产路径就是 `eprintln`；测试通过 `diag_capture_begin()` 捕获。
///
/// **判据在 `emit_diag` 里、对捕获与生产两条分支同时生效**（CB-41，
/// 2026-12-03）。旧实现的闸只挂在 `None` 分支上：
///
///   - 生产路径（wasm-gc + `decode --format jsonl`）闸一关，**连致命错误一起
///     消失** —— 实测 `decode --copybook nope.cpy --format jsonl` 是
///     stdout 0 B / stderr 0 B / exit 1，而同一命令在 wasm / js 上有 75 B
///     错误信息。这不是「压掉提示」，是把失败路径变成一片空白。
///   - 捕获路径绕过闸，于是**任何进程内判据都分不清**「提示被压掉」与
///     「捕获恰好全收」；本文件里两条 wasm-gc 判据由此变成空转（它们断言
///     的是一个永远收不到诊断的收集器）。
///
/// 现在两个出口共用 `should_emit_diag_kind`：`Fatal` 恒发，`Advisory` 受闸。
/// 收集器看到的就是生产路径会写出的那些行。
///
/// `None => eprintln(text)` 这一句仍然只能源码级守着：收集器开着时永远走
/// `Some` 分支。真要行为级守住它得起子进程（`x/process`），收益不值依赖面。

///|
/// 诊断文本里的控制字符（C0/DEL/C1）转义成 `\xNN`。
///
/// review18 F2：错误消息会回显用户键名 / 数据值；不转义时 ESC 与换行可以
/// 让 stderr 里凭空多出一条 `encode: line ...` 诊断或清屏。
fn escape_diag_controls(text : String) -> String {
  let mut changed = false
  for c in text {
    let code = c.to_int()
    if code < 0x20 || (code >= 0x7F && code <= 0x9F) {
      changed = true
      break
    }
  }
  if !changed {
    return text
  }
  let digits = [
    "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f",
  ]
  let sb = StringBuilder()
  for c in text {
    let code = c.to_int()
    if code < 0x20 || (code >= 0x7F && code <= 0x9F) {
      sb.write_string("\\x")
      sb.write_string(digits[(code >> 4) & 0xF])
      sb.write_string(digits[code & 0xF])
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn emit_diag(kind : DiagKind, text : String) -> Unit {
  if !should_emit_diag_kind(kind, diag_enabled.val) {
    return
  }
  // 静态用法文本本来就以换行排版（不是用户输入），不能把它的换行转成
  // 字面 \x0a（review21）。其余诊断仍整体转义。
  let text = if text == usage_text() {
    text
  } else {
    escape_diag_controls(text)
  }
  match diag_sink.val {
    Some(buf) => buf.push(text)
    None => eprintln(text)
  }
}

///|
/// 提示类诊断：写机读正文时可以被压掉（`diag_enabled = false`）。
fn advisory(text : String) -> Unit {
  emit_diag(DiagKind::Advisory, text)
}

///|
/// 错误 / 结论类诊断：**不受闸管辖**（CB-41）。
fn diag(text : String) -> Unit {
  emit_diag(DiagKind::Fatal, text)
}

///|
/// 开始捕获；返回此前的 sink（嵌套时用 `diag_capture_end(prev)` 还原）。
pub fn diag_capture_begin() -> Array[String]? {
  let prev = diag_sink.val
  diag_sink.val = Some([])
  prev
}

///|
/// 结束捕获并取出全部诊断行（含空行，按写出顺序）。
pub fn diag_capture_end(prev : Array[String]?) -> Array[String] {
  let out = match diag_sink.val {
    Some(buf) => buf
    None => []
  }
  diag_sink.val = prev
  out
}

///|
/// 判据与 `@lib.layout_static_gaps` 同源（后者又复用 `filler_gaps` /
/// `primary_tail_gaps`，与 `gap_carrier_report` 是同一对底层函数）。
/// 输出走 `diag()`，所以 `hole_warning_wiring_wbtest` 能真的看见它。
fn warn_layout_holes(layout : @lib.RecordLayout) -> Unit {
  let gaps = @lib.layout_static_gaps(layout)
  if gaps.length() > 0 {
    advisory(@lib.layout_hole_warning(gaps))
  }
}

///|
/// 不混进字段数里（源文本里写了 SYNC 却一个偏移都没变，用户需要知道）。
///
/// **文案只有一个实现**（CB-22-1，2026-11-27 审计）：这里此前手写了一遍，
/// 与 `@lib.layout_sync_inert_warning` 分叉 12 个字符（少了 ` on this layout`）——
/// `layout` 与 `decode` / `verify` 对同一件事说两种话。与 CB-21-2 同一条教训：
/// 结论一旦有两个书写点，就一定会漂移。
fn warn_sync_layout(layout : @lib.RecordLayout) -> Unit {
  let sync = layout.sync_summary()
  if sync.affected_leaves > 0 {
    // 用 `layout_sync_warning_for`（而不是只吃一个计数的旧入口）：NOTE/警告的
    // 措辞要按「到底有没有真的插入 slack」分两种，否则零 slack 的布局上也会
    // 说「slack bytes are inserted」（OW-5，2026-12-13 第十四轮）。
    advisory(@lib.layout_sync_warning_for(sync))
  }
  if sync.inert_groups.length() > 0 {
    advisory(@lib.layout_sync_inert_warning(sync.inert_groups))
  }
}

///|
/// 子命令：layout
fn cmd_layout(opts : Options, out : (String) -> Unit) -> Int32 {
  let cpy = match opts.copybook {
    Some(p) => p
    None => {
      diag("layout: --copybook is required")
      return EXIT_USAGE
    }
  }
  let layout = match load_layout(cpy, opts.float_mode) {
    Ok(l) => l
    Err(msg) => {
      diag(msg)
      return EXIT_DATA
    }
  }
  if layout.byte_length == 0 {
    diag("copybook has zero record length (no fields)")
    return EXIT_DATA
  }
  out(@lib.render_layout(layout))
  EXIT_OK
}

///|
/// 去掉末尾**恰好一个** `\n`（渲染器约定每行自带换行，`println` 会再补一个）。
/// 空串原样返回。
fn strip_one_trailing_newline(text : String) -> String {
  if text.length() > 0 && text[text.length() - 1] == '\n' {
    return text[:text.length() - 1].to_owned()
  }
  text
}

///|
/// 逐条重扫，取**第一条**解码失败的记录及其错误。
///
/// 只在下游已经返回 `Err` 之后调用（失败是罕见路径，重扫不多付成本）。
/// 返回 `None` 说明没有任何单条记录失败 —— 那个错误不是「某条记录解不出」，
/// 而是文件级形态（例如尾部残片，长度不整除记录长），调用方按原错误报。
fn first_failing_record(
  layout : @lib.RecordLayout,
  data : Bytes,
  rec_len : Int32,
) -> (Int32, @lib.DecodeError)? {
  if rec_len <= 0 {
    return None
  }
  let mut idx = 0
  let mut pos = 0
  while pos + rec_len <= data.length() {
    match @lib.decode_record(layout, data[pos:pos + rec_len]) {
      Ok(_) => ()
      Err(inner) => return Some((idx, inner))
    }
    idx = idx + 1
    pos = pos + rec_len
  }
  None
}

///|
/// 一条记录**实际的**布局长度：ODO 按记录里的对象值重编译得到实际长度
/// （`encode_record_with` 用的就是同一个量），非 ODO 恒等于静态
/// `layout.byte_length`。
///
/// 第十五轮评审 C2：静态 `byte_length` 在 ODO 上是**上界**，拿它当记录长度会
/// 让两个判断同时错位 —— `decode --record-length 9`（上界 9、实际 6）既不出
/// 现「尾字节被跳过」的警告，`verify` 又按 9 字节喂 `roundtrip_check`，把
/// 「多出来的 3 字节没人承载」报成 `byte mismatch at offset 9`（该记录只有
/// 0..8，offset 9 根本不存在）。警告与覆盖区间必须与**实际**长度同源。
///

///|
/// 探不出对象值（数据坏 / 记录比对象字段还短）时退回静态上界：真正的错误由
/// 随后的 `decode_records` / `roundtrip_check` 报，这里不抢错误通道。
///
/// 「每条记录尾部多少字节」是一个**全称**量词，而 ODO 布局里各条记录的实际长度
/// 可以不同（静态上界 6、record 0 的 `CNT=1` 实际 2、record 1 的 `CNT=5` 实际 6）。
/// 只拿整份缓冲区的第一条记录算长度，会让「the trailing 4 byte(s) of each record
/// are skipped on decode」这句话被紧跟的那一行 `V(2)…V(5)` 直接否定 —— 那 4 个
/// 字节正是从被「跳过」的区域里解出来的（第十五轮复核 F3）。所以这里给区间。
fn record_trailing_span(
  layout : @lib.RecordLayout,
  data : BytesView,
  rec_len : Int32,
) -> (Int32, Int32) {
  let static_trailing = if rec_len > layout.byte_length {
    rec_len - layout.byte_length
  } else {
    0
  }
  if data.length() < rec_len {
    return (static_trailing, static_trailing)
  }
  let mut lo = rec_len
  let mut hi = 0
  let mut pos = 0
  while pos + rec_len <= data.length() {
    let actual = record_layout_length(layout, data[pos:pos + rec_len])
    let trailing = if rec_len > actual { rec_len - actual } else { 0 }
    if trailing < lo {
      lo = trailing
    }
    if trailing > hi {
      hi = trailing
    }
    pos = pos + rec_len
  }
  if lo == rec_len && hi == 0 {
    return (static_trailing, static_trailing)
  }
  (lo, hi)
}

///|
/// 「尾部 N 字节」那句的一半：全相等给 `the trailing 3 byte(s)`，不等给
/// `between 2 and 4 trailing byte(s)` —— 量词跟着真实计数走。
fn trailing_phrase(lo : Int32, hi : Int32) -> String {
  if lo == hi {
    "the trailing \{hi} byte(s)"
  } else {
    "between \{lo} and \{hi} trailing byte(s)"
  }
}

///|
fn record_layout_length(
  layout : @lib.RecordLayout,
  record : BytesView,
) -> Int32 {
  match layout.record_length_for_data(record) {
    Ok(n) => n
    Err(_) => layout.byte_length
  }
}

///|
/// `decode_records` 的这个错误是不是**文件级**的（与某一条记录无关）？
///
/// 第十五轮评审 C3：`cmd_decode` 拿到 `Err` 后无条件重扫一遍取「第一条失败
/// 的记录号」，而重扫只能看见「按 `rec_len` 切出来的每一片」。于是文件级
/// 错误必被替换成第 0 条记录的局部错误：
///
///     decode --record-length 5（18 字节）
///     → decode: record 0: record too short: expected 6 bytes, got 5
///     → verify: data length 18 is not a multiple of record length 5
///
/// 前者指向一条**根本不存在的坏记录**（18 字节里没有第 0 条 5 字节记录，
/// 只有残片），而后者才是同一份数据的真实形态。分流按错误构造子做：
///
///   - `RecordRemainder`：尾部残片，整份文件的形态；
///   - `VariableRecordLength`：各行长度不一，整份文件的形态；
///   - 整文件 `RecordTooShort` 有两种：数据连一条记录都不满
///     （`actual == 数据总长`），或记录长度短于布局长度
///     （`expected == 布局长度 && actual == rec_len`）。
///
/// 其余（`InvalidNumeric` / `InvalidEbcdic` / `TextNotEncodable` /
/// 记录真的短于**实际**布局长度 …）都是某条记录的局部错误，由
/// `first_failing_record` 补记录号。
fn decode_error_is_file_level(e : @lib.DecodeError, data_len : Int32) -> Bool {
  match e {
    @lib.RecordRemainder(_, _, _) => true
    @lib.VariableRecordLength(_, _, _) => true
    @lib.RecordTooShort(_, actual) =>
      // 只有「整份数据连一条记录都不满」才是文件级的：那时 `actual` 就是
      // 整个缓冲区的长度。
      //
      // 旧判据还有第二个子句 `expected == layout_len && actual == rec_len`，
      // 想表达「每条都短」。它在 ODO 上必然误判：`layout_len` 是**静态上界**，
      // 一条按自己 count 需要 6 字节、而切片只有 `rec_len`（4）时两个等号
      // 同时成立 —— 于是一条记录太短被报成整份文件的形态，
      // `decode: record too short` 与 `verify: record 1: …` 互相打脸
      // （第十五轮复核 F1）。
      actual == data_len
    _ => false
  }
}

///|
/// 子命令：decode
fn cmd_decode(opts : Options, out : (String) -> Unit) -> Int32 {
  let cpy = match opts.copybook {
    Some(p) => p
    None => {
      diag("decode: --copybook is required")
      return EXIT_USAGE
    }
  }
  let data_path = match opts.data {
    Some(p) => p
    None => {
      diag("decode: --data is required")
      return EXIT_USAGE
    }
  }
  // 先校验 format，避免读完文件才发现拼错
  let as_table = match opts.format {
    "jsonl" => false
    "table" => true
    other => {
      diag("decode: unknown --format '\{other}' (expected jsonl or table)")
      return EXIT_USAGE
    }
  }
  let (layout, _) = match load_layout_with_text(cpy, opts.float_mode) {
    Ok(l) => l
    Err(msg) => {
      diag(msg)
      return EXIT_DATA
    }
  }
  if layout.byte_length == 0 {
    diag("copybook has zero record length (no fields)")
    return EXIT_DATA
  }
  let data = match read_binary_file(data_path) {
    Some(b) => b
    None => {
      diag("decode: cannot read data file '\{data_path}'")
      return EXIT_DATA
    }
  }
  // **默认记录长度按 ODO 实际长度算，显式 `--record-length` 才是权威**
  // （2026-12-10 评审修复）。旧实现把 `layout.byte_length`（静态上界）交给
  // `decode_records`，再让库里的「等于上界就重算」启发式去救 —— 那条启发式
  // 分不出「调用方没给」和「调用方给了 9」，于是 `decode --record-length 9`
  // 被静默按 6 切，而同一份数据的 `verify --record-length 9` 报 byte
  // mismatch：两个子命令对同一条命令给出相反结论。现在默认值在这里算清楚，
  // 库里不再猜（与 `cmd_verify` 同一形态）。
  let rec_len = match opts.record_length {
    Some(n) => n
    None =>
      match layout.record_length_for_data(data) {
        Ok(n) => n
        Err(e) => {
          diag(
            "decode: cannot determine the ODO record length: " + e.to_display(),
          )
          return EXIT_DATA
        }
      }
  }
  if rec_len < layout.byte_length && !layout.has_odo() {
    diag(
      "decode: --record-length \{rec_len} is smaller than the layout length \{layout.byte_length}",
    )
    return EXIT_USAGE
  }
  // --record-length 大于**这条记录实际的布局长度**：每条记录的尾部
  // （rec_len - 实际长度）字节不属于任何字段，解码跳过、重编码也不会还原。
  // 这是 RDW/BDW 头或自定义填充的合法用法，但静默截尾会让「18 字节数据
  // 每条丢 3 字节」无迹可查 —— 明确警告一次（不改变退出码：解码本身仍逐条
  // 成功）。
  //
  // **判据用实际长度，不是静态上界**（第十五轮评审 C2）：ODO 上静态 9 是
  // `OCCURS 1 TO 5` 的上界，实际只有 6；`rec_len == 9` 时 `9 > 9` 不成立，
  // 那条「有 3 字节不会还原」的警告一个字都不出。同一份数据 `--record-length
  // 10` 反而会警告 —— 于是「丢 4 字节有警告、丢 3 字节没有」。
  // 各条记录的实际长度一致时口径与旧文案逐字相同（`layout length 6` + 单个数字）；
  // 不一致时给区间，绝不让「each record 的 trailing N 字节」这句话变成假的。
  // 空文件不是「成功解码了 0 条记录」；必须先于丢字节闸判断，否则 wasm-gc
  // 对空/过短数据报 exit 2（review28）。
  if data.length() == 0 {
    diag(
      "decode: data file '\{data_path}' is empty (expected \{rec_len}-byte records)",
    )
    return EXIT_DATA
  }
  let has_complete_record = data.length() >= rec_len
  let (min_trailing, max_trailing) = record_trailing_span(layout, data, rec_len)
  // **被压掉的「丢弃字节」提示 = 静默丢字节**（第四轮评审 B1）。
  //
  // 空洞字节有 `__tail_hex` / `__filler_hex` / `__record_bytes` 承载，提示被
  // 压掉只是少一句话；而 `--record-length` 超出实际布局的那几字节**没有任何
  // 承载键**、encode 也还原不了。wasm-gc 没有独立 stderr，`decode --format
  // jsonl` 又会把 advisory 整条压掉 —— 实测同一条命令 wasm/js 有 179 B 警告、
  // wasm-gc 0 B，exit 0、正文里什么都没有，调用方拿到的 16 字节文件被悄悄写成
  // 10 字节。这是「把失败伪装成什么都没发生」，按 CB-41 的口径不许压：
  // 在这里直接拒绝输出（Fatal 恒发），而不是让它变成无痕的 exit 0。
  if has_complete_record && max_trailing > 0 && !diag_enabled.val {
    diag(
      "decode: --record-length \{rec_len} exceeds the layout length (\{trailing_phrase(min_trailing, max_trailing)} of each record are outside the copybook and would be silently dropped, and this backend has no stderr for the advisory while writing machine-readable JSONL); refusing to write output (use --record-length equal to the actual record length, or --format table)",
    )
    return EXIT_USAGE
  }
  if max_trailing > 0 {
    if min_trailing == max_trailing {
      advisory(
        "warning: --record-length \{rec_len} exceeds the layout length \{rec_len - max_trailing}; the trailing \{max_trailing} byte(s) of each record are outside the copybook and are skipped on decode (they are NOT restored by encode)",
      )
    } else {
      advisory(
        "warning: --record-length \{rec_len} exceeds the layout length of the shortest record (\{rec_len - max_trailing}); \{trailing_phrase(min_trailing, max_trailing)} of each record are outside the copybook and are skipped on decode (they are NOT restored by encode)",
      )
    }
  }
  warn_sync_layout(layout)
  warn_layout_holes(layout)
  match @lib.decode_records(layout, data, rec_len) {
    Err(e) => {
      // **失败要报记录号**（2026-12-12 第十轮评审）：同一份数据走 `verify`
      // 报的是 `verify: record 17: decode failed: …`，走 `decode` 只报
      // `decode: invalid numeric at offset 4: …` —— 一万条记录的文件里，
      // offset 4 是每条记录都有的位置，用户无从知道是哪一条坏。
      // `decode_records` 的返回类型里没有记录号（那是公开错误面，不动），
      // 所以在失败后重扫一遍取第一条失败的记录号：正常路径不多付成本。
      //
      // **但文件级错误不许被替换**（第十五轮评审 C3）：重扫看见的只有「按
      // rec_len 切出来的每一片」，尾部残片 / 整份文件装不下一条记录 / 记录
      // 长度短于布局，这些形态在重扫里都会变成「第 0 条记录解不出」，报出来
      // 的 `record 0: record too short: expected 6 bytes, got 5` 指向一条
      // 根本不存在的坏记录，与 `verify` 对同一份数据的结论不是一个毛病。
      if decode_error_is_file_level(e, data.length()) {
        diag("decode: " + e.to_display())
        return EXIT_DATA
      }
      match first_failing_record(layout, data, rec_len) {
        Some((idx, inner)) => {
          diag("decode: record \{idx}: " + inner.to_display())
          EXIT_DATA
        }
        None => {
          diag("decode: " + e.to_display())
          EXIT_DATA
        }
      }
    }
    Ok(rows) =>
      if as_table {
        // 与 JSONL 分支同一个理由：`render_table` 的每一行都已自带 `\n`，
        // `println` 再补一个 → 表格末尾多一行空行。`layout` 报告没有这个问题
        // （它的最后一行不带换行），只有表格是两个渲染器之间不一致的那一处。
        out(strip_one_trailing_newline(@lib.render_table(layout, rows)))
        EXIT_OK
      } else {
        // render_jsonl 的每行已自带 \n，println 会再补一个换行 →
        // 5 条记录导出成 6 行（尾部多一个空行）。去掉尾部的单个换行
        // 再 println，保证恰好 N 条记录 N 行。
        out(strip_one_trailing_newline(@lib.render_jsonl(layout, rows)))
        EXIT_OK
      }
  }
}

///|
/// 子命令：encode
fn cmd_encode(opts : Options, _out : (String) -> Unit) -> Int32 {
  let cpy = match opts.copybook {
    Some(p) => p
    None => {
      diag("encode: --copybook is required")
      return EXIT_USAGE
    }
  }
  let json_path = match opts.json {
    Some(p) => p
    None => {
      diag("encode: --json is required")
      return EXIT_USAGE
    }
  }
  let out_path = match opts.out {
    Some(p) => p
    None => {
      diag("encode: --out is required")
      return EXIT_USAGE
    }
  }
  // **`--out` 撞上输入文件就拒绝**（2026-12-12 第九轮评审）：
  // 此前
  //     copybook encode --copybook r.cpy --json rows.jsonl --out rows.jsonl
  // **exit 0**，把 rows.jsonl 原地覆盖成定长记录流 —— 那份 JSONL 通常是
  // 上游唯一的产物，覆盖后既读不回来也没有任何提示。本工具其余地方一律
  // 「宁可拒绝也不静默损坏」（原子写出、`InvalidBypass` 不填 0x40、
  // 文本超宽报错不截断），这条按同一判据处理：用法错误，一个字节都不写。
  // 两个检查都放在读文件之前，连读取副作用都不留给用户。
  //
  // **先判「身份无法判定」**（第十四轮评审 K1）：盘符相对形式 `--out D:rows.jsonl`
  // 指的不是 CWD 下的 rows.jsonl，也不是绝对路径，而是「D: 那块盘的当前目录」
  // 下的 rows.jsonl。旧实现把它当绝对路径放行 —— 撞车判据在一个错误的前提上
  // 做，文件也被写到用户没打算写的地方。判不了就别写，与撞车判据同一个通道。
  match out_path_undecidable(out_path) {
    Some(reason) => {
      diag("encode: \{reason}")
      return EXIT_USAGE
    }
    None => ()
  }
  match output_path_conflict(out_path, json_path, cpy) {
    Some((which, other)) => {
      diag(
        "encode: --out '\{out_path}' is the same file as \{which} '\{other}': refusing to overwrite an input file with the encoded record stream (pass a different --out path)",
      )
      return EXIT_USAGE
    }
    None => ()
  }
  // **词法判据之后补一道「内容判据」**（第十五轮评审 C1）：
  //
  //     --json rows_for_alias_repro.jsonl --out ROWS_F~1.JSO   → exit 0，输入被覆盖
  //
  // 8.3 短名 / 硬链接 / 符号链接都是**同一个文件、两个字符串**，`path_identity`
  // 只比字符串，判不出来；解析它们需要 `GetLongPathName` / `realpath`，wasm/js
  // 上没有。三个后端都成立的唯一判据是「目标已存在且内容与某个输入逐字节
  // 相同」。副作用（真要用相同内容覆盖另一个文件被拦）可接受，见
  // `output_content_identity_conflict` 的注释。
  match output_content_identity_conflict(out_path, json_path, cpy) {
    Some((which, other)) => {
      diag(
        "encode: --out '\{out_path}' already exists and its content is byte-identical to \{which} '\{other}': that makes it very likely the same file under another name (an 8.3 short name, a hard link, or a symlink), which no comparison of path spellings can detect — refusing to overwrite an input file with the encoded record stream (pass a different --out path)",
      )
      return EXIT_USAGE
    }
    None => ()
  }
  let (layout, _) = match load_layout_with_text(cpy, opts.float_mode) {
    Ok(l) => l
    Err(msg) => {
      diag(msg)
      return EXIT_DATA
    }
  }
  if layout.byte_length == 0 {
    diag("copybook has zero record length (no fields)")
    return EXIT_DATA
  }
  warn_sync_layout(layout)
  warn_layout_holes(layout)
  let text = match read_text_file(json_path) {
    Some(Ok(t)) => t
    Some(Err(msg)) => {
      diag("encode: \{msg}")
      return EXIT_DATA
    }
    None => {
      diag("encode: cannot read json file '\{json_path}'")
      return EXIT_DATA
    }
  }
  // 逐行解析 JSONL → Map[路径, @lib.CellValue]
  //
  // **批量入口**（2026-12-03 性能轮）：`@lib.parse_jsonl_rows` 把「这个布局
  // 允许出现哪些键」的索引建一次，而 `@lib.parse_jsonl_row` 每行建一次。
  // 逐行调用在 5000 行的输入上要重建 5000 遍同一份索引（每遍 = 字段数次
  // 下标剥离 + 三张 map）；批量入口的行为与逐行调用逐字节相同。
  //
  // 报错仍然**带行号**：这里把每行的原始行号一起记下来，解析结果按位置
  // 对回去，所以 `encode: line N: ...` 的 N 与旧实现一致（空行也占一个
  // 位置，因此位置的对应关系是「第 i 个非空行 ↔ 它的源行号」）。
  let rows : Array[Map[String, @lib.CellValue]] = []
  let lines = text.split("\n").collect()
  let kept : Array[String] = []
  let kept_line_no : Array[Int32] = []
  let kept_has_bom : Array[Bool] = []
  for i = 0; i < lines.length(); i = i + 1 {
    let line = lines[i].to_owned()
    // **剥 BOM**（NEW-8，2026-11-04 审计）：copybook 侧词法层会剥 U+FEFF
    // （`lexer.mbt` 的 tokenize 明确处理），但 encode 侧没有——于是
    // 「编辑器/PowerShell 重定向产出的带 BOM 的 JSONL」会整份被拒，
    // 报错只说 `invalid JSON`，不提 BOM，用户无从下手。
    // README 推荐的 `> out.jsonl` 在 Windows 上正好会产生这种文件。
    //
    // 必须显式剥首字符：`trim(chars=...)` 是按字符集裁剪，BOM 不在默认
    // 空白集里（它也不是空白），所以 `trim` 不动它。
    let line = if line.length() > 0 &&
      (line.get_char(0) : Char?) == Some('\u{FEFF}') {
      line[1:].to_owned()
    } else {
      line
    }
    let trimmed = line.trim(chars=" \t\r").to_owned()
    if trimmed.length() == 0 {
      continue
    }
    kept.push(trimmed)
    kept_line_no.push(i + 1)
    kept_has_bom.push(
      line.length() > 0 && (line.get_char(0) : Char?) == Some('\u{FEFF}'),
    )
  }
  let parsed_rows = @lib.parse_jsonl_rows(layout, kept)
  for k = 0; k < parsed_rows.length(); k = k + 1 {
    match parsed_rows[k] {
      Ok(m) => rows.push(m)
      Err(msg) => {
        // 报错带行号与原因；若这一行开头带 BOM 而其余都正常，说明是编码问题
        let line_no = kept_line_no[k]
        diag("encode: line \{line_no}: \{msg}")
        if kept_has_bom[k] {
          diag(
            "encode: line \{line_no} starts with a UTF-8 BOM (U+FEFF); save the file as plain UTF-8 without BOM",
          )
        }
        return EXIT_DATA
      }
    }
  }
  // 空 JSONL 与 decode 的空数据文件对称：写 0 字节并报成功会让脚本
  // 误以为转换完成，实际什么都没发生。
  if rows.length() == 0 {
    diag("encode: input contains no records")
    return EXIT_DATA
  }
  let bytes = match @lib.encode_records(layout, rows) {
    Ok(b) => b
    Err(e) => {
      // **编码阶段的错误也要带行号**（第四轮评审 E2）。
      //
      // 解析阶段（上面那个循环）把行号与原因一起报（`encode: line N: …`），
      // 而编码阶段只拿到批量入口的一个 `Err` —— 一万行的文件里
      // `encode: invalid numeric at offset 0: value 9999 has 4 digits, field holds 3`
      // 既没有行号也没有记录号，用户无从定位（`verify` 那边反而会说
      // `record N`）。这里只在**出错路径**上逐条重编码一次找第一条失败记录，
      // 代价是一次 O(n) 重算，与批量编码同量级且不影响成功路径。
      let mut bad : Int32? = None
      for k = 0; k < rows.length(); k = k + 1 {
        match @lib.encode_record(layout, rows[k]) {
          Ok(_) => ()
          Err(_) => {
            bad = Some(k)
            break
          }
        }
      }
      match bad {
        Some(k) =>
          diag(
            "encode: line \{kept_line_no[k]}: record \{k}: \{e.to_display()}",
          )
        None => diag("encode: " + e.to_display())
      }
      return EXIT_DATA
    }
  }
  match write_binary_file(out_path, bytes) {
    Ok(_) => {
      diag(
        "encoded \{rows.length()} record(s), \{bytes.length()} bytes -> \{out_path}",
      )
      EXIT_OK
    }
    Err(msg) => {
      diag("encode: \{msg}")
      EXIT_DATA
    }
  }
}

///|
/// 子命令：verify（往返自检）
fn cmd_verify(opts : Options, _out : (String) -> Unit) -> Int32 {
  let cpy = match opts.copybook {
    Some(p) => p
    None => {
      diag("verify: --copybook is required")
      return EXIT_USAGE
    }
  }
  let data_path = match opts.data {
    Some(p) => p
    None => {
      diag("verify: --data is required")
      return EXIT_USAGE
    }
  }
  let (layout, _) = match load_layout_with_text(cpy, opts.float_mode) {
    Ok(l) => l
    Err(msg) => {
      diag(msg)
      return EXIT_DATA
    }
  }
  if layout.byte_length == 0 {
    diag("copybook has zero record length (no fields)")
    return EXIT_DATA
  }
  // **SYNC 警告要排在结论之前**（CB-20-1）：`verify` 的成功结论是
  // 「byte-identical roundtrip」，而带 SYNC 的布局与真实 IBM 偏移不同 ——
  // 这条往返自洽只证明「本工具自己的布局自洽」，不证明「这份文件能按
  // copybook 读对」。`2>&1` 合并后警告必须先于结论行，否则顺序会反过来
  // 变成「结论先成立、然后才提醒」。`layout` 子命令的 stdout 报告里已有
  // 逐行 + 汇总标注，这里只对 verify 的 stderr 负责。
  warn_sync_layout(layout)
  warn_layout_holes(layout)
  let data = match read_binary_file(data_path) {
    Some(b) => b
    None => {
      diag("verify: cannot read data file '\{data_path}'")
      return EXIT_DATA
    }
  }
  // **ODO 的默认 record length 是运行时实际长度，不是静态上界**
  // （2026-12-04 ODO 闭环）：`odo.cpy` 的静态布局是 9（5 个元素上界），
  // 实际记录 6（CNT=2）。旧实现直接拿 `layout.byte_length` 当记录长度，
  // 6 字节合法数据被报 “not a multiple of record length 9”。
  // `record_length_for_data` 按第一条记录的对象字段重编译得到实际长度；
  // 显式 `--record-length` 仍以调用方为准。
  let has_odo = layout.has_odo()
  let rec_len = match opts.record_length {
    Some(n) => n
    None =>
      match layout.record_length_for_data(data) {
        Ok(n) => n
        Err(e) => {
          diag(
            "verify: cannot determine the ODO record length: " + e.to_display(),
          )
          return EXIT_DATA
        }
      }
  }
  // CB-2（2026-11-08 审计）：--record-length 在白名单里承诺对 verify
  // 合法，cmd_verify 却写死布局长度把它静默丢弃 —— 9 字节数据 +
  // --record-length 8 报 "not a multiple of record length 4"，8 字节
  // 时又碰巧 exit 0。消费方式与 decode 完全同款：
  // N < 布局 → 用法错误；N > 布局 → 警告尾字节并按 N 切分。
  // ODO 的默认 rec_len 可以小于静态上界（这正是运行时语义），所以这条
  // 用法错误只对「调用方显式给的长度」生效。
  if rec_len < layout.byte_length && !has_odo {
    diag(
      "verify: --record-length \{rec_len} is smaller than the layout length \{layout.byte_length}",
    )
    return EXIT_USAGE
  }
  // **判据用记录实际的布局长度，不是静态上界**（第十五轮评审 C2）。ODO 上
  // 静态 `byte_length` 是 `OCCURS … TO max` 的上界，实际长度由对象值决定；
  // `--record-length` 正好等于上界时，旧判据 `rec_len > layout.byte_length`
  // 不成立 → 警告不出，而 `check_len = min(rec_len, layout.byte_length)` 却
  // 按上界切，于是每条多出来的 3 字节被报成 `byte mismatch at offset 9`
  // （该记录只有 0..8）。警告、覆盖区间、结论句的数字必须同源。
  let (min_trailing, max_trailing) = record_trailing_span(layout, data, rec_len)
  if max_trailing > 0 {
    if min_trailing == max_trailing {
      advisory(
        "warning: --record-length \{rec_len} exceeds the layout length \{rec_len - max_trailing}; the trailing \{max_trailing} byte(s) of each record are outside the copybook and are NOT checked against any field",
      )
    } else {
      advisory(
        "warning: --record-length \{rec_len} exceeds the layout length of the shortest record (\{rec_len - max_trailing}); \{trailing_phrase(min_trailing, max_trailing)} of each record are outside the copybook and are NOT checked against any field",
      )
    }
  }
  // 覆盖长度 = `min(rec_len, 这条记录实际的布局长度)`：`roundtrip_check` 是
  // 「整记录重编码必须逐字节一致」的语义，直接喂 rec_len 字节切片会因为
  // 「重编码只有实际布局那么长」而必然 mismatch @ 实际长度（实测）。与
  // decode 的「尾字节在 copybook 之外」语义对齐 —— 只对布局覆盖的字节做
  // 往返校验。
  //
  // 结论句用的是**所有记录里最小的覆盖长度**（`cover_len`，见循环）：记录
  // 等长时它等于实际长度；万一这份数据里各条 ODO count 不同，也只会把
  // 「至少覆盖了多少」说保守，不会把没检查的字节算进「byte-identical」。
  // 零长度布局（如只有 `01 EMPTY.`）没有任何字段，除零会以运行时栈崩溃的
  // 方式暴露。空布局意味着「没有任何数据契约」，verify 对它无事可做。
  if rec_len == 0 {
    diag("verify: layout has zero length (no fields); nothing to verify")
    return EXIT_DATA
  }
  // 空文件不是「成功校验了 0 条记录」，而是没有数据可校验——与 decode
  // 的空数据分支（main.mbt decode 侧）同一措辞与退出码，避免脚本把
  // 「verify: 0 record(s) OK」误读为文件正常。
  if data.length() == 0 {
    diag(
      "verify: data file '\{data_path}' is empty (expected \{rec_len}-byte records)",
    )
    return EXIT_DATA
  }
  // **ODO 各记录 count 不同时按每条自己的实际长度前进**（review32）：
  // 旧实现固定用首条记录算出的 `rec_len` 切分，各条 count 不同时（record0
  // CNT=1 实际 2 字节、record1 CNT=3 实际 4 字节）会错位解读后续记录，可能
  // 报假 byte mismatch 或假通过。库层 encode_records 已显式拒绝变长记录，
  // verify 的默认路径必须同源：只有「ODO 且未显式给 --record-length」时才
  // 逐条重算长度，非 ODO / 显式长度仍按固定 `rec_len`（保持旧行为）。
  let odo_variable = has_odo && opts.record_length is None
  if !odo_variable && data.length() % rec_len != 0 {
    diag(
      "verify: data length \{data.length()} is not a multiple of record length \{rec_len}",
    )
    return EXIT_DATA
  }
  let mut checked = 0
  let mut pos = 0
  let mut min_cover_len = rec_len
  let mut max_cover_len = 0
  while pos < data.length() {
    // **每条记录按自己的实际布局长度夹取覆盖区间**（第十五轮评审 C2）：
    // ODO 上 `rec_len` 可能等于静态上界而实际只有 6 字节，此时喂 9 字节给
    // `roundtrip_check` 会得到一个指向记录之外的 `Some(9)`。
    let record_actual = if odo_variable {
      // 从剩余缓冲区探本条记录的实际长度。**探测失败必须报真实错误**（review32
      // 反打）：`record_layout_length` 在 `record_length_for_data` 返回 Err 时
      // 静默退回静态上界，于是「计数越界」会被当成「这条记录有上界那么长」，
      // 先造出一个用户没写过的长度、再撞上越界守卫，报出假措辞（指向 --record-length）
      // 与错误退出码（EXIT_USAGE 而非数据错误）。这里直接取 Err 并归因到记录号。
      match layout.record_length_for_data(data[pos:]) {
        Ok(n) => n
        Err(e) => {
          diag(
            "verify: record \{checked}: cannot determine the ODO record length: " +
            e.to_display(),
          )
          return EXIT_DATA
        }
      }
    } else {
      let full = data[pos:pos + rec_len]
      record_layout_length(layout, full)
    }
    // 本条记录在文件里实际占用的字节数：ODO 变长时就是实际长度；否则是 rec_len。
    let advance = if odo_variable { record_actual } else { rec_len }
    if advance <= 0 || pos + advance > data.length() {
      diag(
        "verify: record \{checked}: ODO record length \{record_actual} at offset \{pos} does not fit the remaining \{data.length() - pos} byte(s)",
      )
      return EXIT_DATA
    }
    let check_len = if odo_variable {
      // 变长 ODO：整条记录就是它的实际长度，全部参与往返（不按首条 rec_len 夹取）。
      record_actual
    } else if rec_len < record_actual {
      rec_len
    } else {
      record_actual
    }
    if check_len < min_cover_len {
      min_cover_len = check_len
    }
    if check_len > max_cover_len {
      max_cover_len = check_len
    }
    let rec = data[pos:pos + check_len]
    match @lib.roundtrip_check(layout, rec) {
      Err(e) => {
        // CB-19：decode 与 encode 的失败含义不同，措辞必须区分 ——
        // 编码失败说明「数据解得出来，但写不回去」，把它说成 decode failed
        // 会把排查方向指错。EncodeFailed 自带的文案已含 "encode failed"。
        match e {
          @lib.EncodeFailed(_) =>
            diag("verify: record \{checked}: " + e.to_display())
          _ =>
            diag("verify: record \{checked}: decode failed: " + e.to_display())
        }
        return EXIT_DATA
      }
      Ok(Some(off)) => {
        diag("verify: record \{checked}: byte mismatch at offset \{off}")
        return EXIT_DATA
      }
      Ok(None) => ()
    }
    checked = checked + 1
    pos = pos + advance
  }
  // 结论句的「布局长度」用**实际覆盖长度**（`cover_len`），不是静态
  // `byte_length`（第十五轮评审 C2）：否则 ODO 上「实际只校验了 6 字节」
  // 会被说成「byte-identical roundtrip」，而每条记录还有 3 字节没参与。
  diag(verify_conclusion(min_cover_len, max_cover_len, rec_len, checked))
  EXIT_OK
}

///|
/// verify 成功时的结论文案。
///
/// `layout_len` 是**实际参与往返的覆盖长度**（`cmd_verify` 的 `cover_len`
/// = `min(rec_len, 每条记录实际的布局长度)`），不是静态 `byte_length`：
/// ODO 上两者可以差一截（静态 9、实际 6），拿静态值写结论会把「只校验了
/// 6 字节」说成「byte-identical roundtrip」（第十五轮评审 C2）。
///
/// `rec_len > layout_len` 时尾字节根本不参与往返：encode 只写 layout_len
/// 字节/记录，所以整个文件的 `encode(decode(bytes)) == bytes` **不成立**。
/// 结论文案必须跟着这个夹取一起改口，否则用户拿到的是「同一行输出里先声明
/// 没检查、再宣称逐字节一致」。两个数字都写出来，调用方不会把「部分校验
/// 通过」误读成「整个文件无损」。
fn verify_conclusion(
  min_layout_len : Int32,
  max_layout_len : Int32,
  rec_len : Int32,
  checked : Int32,
) -> String {
  if min_layout_len == rec_len {
    "verify: \{checked} record(s) OK, byte-identical roundtrip"
  } else if min_layout_len == max_layout_len {
    "verify: \{checked} record(s) OK, first \{min_layout_len} byte(s) of each record roundtrip byte-identical; the trailing \{rec_len - min_layout_len} byte(s) per record are outside the copybook and are NOT part of the roundtrip"
  } else {
    "verify: \{checked} record(s) OK, first \{min_layout_len} to \{max_layout_len} byte(s) of each record roundtrip byte-identical; the trailing \{rec_len - max_layout_len} to \{rec_len - min_layout_len} byte(s) per record are outside the copybook and are NOT part of the roundtrip"
  }
}

///|
fn write_binary_file(path : String, bytes : Bytes) -> Result[Unit, String] {
  let r = try_write(path, bytes)
  match r {
    Ok(_) => Ok(())
    // **失败要说清是哪个文件**（2026-12-12 第九轮评审）：`encode` 至少有
    // 三个路径参数，旧文案 `cannot write output file` 一个字都不提 --out ——
    // 用户无法分辨是目录不存在、是目标是个目录、还是权限问题。
    Err(_) => Err("cannot write output file '\{path}'")
  }
}

///|
/// 一个路径分量的 **Win32 尾随修剪**：去掉尾随的 `.` 与空格。
///
/// 这不是洁癖：Win32 在**打开文件时**就把每个分量的尾随 `.` 与空格去掉，
/// 所以 `rows.jsonl`、`rows.jsonl `、`rows.jsonl.`、`rows.jsonl. . ` 落盘的
/// 是同一个文件。第十四轮评审 K1 实测：后两种拼法绕过了 `--out` 撞车判据，
/// `encode` exit 0 并把那份 JSONL 原地覆盖成 4 字节记录流。
///
/// **分量恰好是 `.` / `..` 时保持原义**：`.. ` 在 Win32 上仍是 `..`（父目录），
/// 在这里 rtrim 成空会让父目录语义消失，进而把 `a/../rows.jsonl` 判成别的
/// 文件（那是「少拦」那一侧）。
///
/// 修剪后为空的普通分量（如 `...`）由调用方丢掉：Win32 建不出这种名字，
/// 丢掉它只会多拦，不会少拦。
fn trim_component(seg : String) -> String {
  let mut end = seg.length()
  // 先剥尾随空格：Win32 认为 `.. ` 与 `..` 是同一个分量
  while end > 0 {
    if seg[end - 1] == ' ' {
      end = end - 1
    } else {
      break
    }
  }
  if end > 0 {
    let head = seg[:end].to_owned()
    if head == "." || head == ".." {
      return head
    }
  }
  // 再剥尾随的点（与尾随空格交替出现时同样要剥干净：`x. . ` → `x`）
  while end > 0 {
    let c = seg[end - 1]
    if c == '.' || c == ' ' {
      end = end - 1
    } else {
      break
    }
  }
  seg[:end].to_owned()
}

///|
/// 把路径拆成 `/` 分量：反斜杠先视作分隔符，**丢掉空段与 `.`**，`..` 原样
/// 保留（它不是词法可判定的东西，见 `normalize_path`）。
///
/// 每个分量还要过一遍 `trim_component`（Win32 的尾随 `.` / 空格修剪，见那里）。
fn path_segments(p : String) -> Array[String] {
  let segs : Array[String] = []
  let mut cur = StringBuilder()
  let mut cur_len = 0
  for ch in p {
    let c = if ch == '\\' { '/' } else { ch }
    if c == '/' {
      if cur_len > 0 {
        let seg = trim_component(cur.to_string())
        if seg.length() > 0 && seg != "." {
          segs.push(seg)
        }
      }
      cur = StringBuilder()
      cur_len = 0
    } else {
      cur.write_char(c)
      cur_len = cur_len + 1
    }
  }
  if cur_len > 0 {
    let seg = trim_component(cur.to_string())
    if seg.length() > 0 && seg != "." {
      segs.push(seg)
    }
  }
  segs
}

///|
/// 剥掉 Win32 的 `\\?\` 与 `\\.\` 前缀。
///
/// `\\?\C:\d\x` 与 `C:\d\x` 是同一个文件（前者只是关掉了 Win32 的路径解析与
/// MAX_PATH 限制），`\\.\C:\d\x` 同理。上一版把前缀当成普通分量折进去，于是
/// `--out "\\?\<绝对 --json>"` 被判成另一个文件 —— exit 0、原地覆盖。
///
/// `\\?\UNC\server\share\x` 是 UNC 的扩展写法，剥完要还原成
/// `\\server\share\x`，否则 `server` 会变成一个普通相对分量。
fn strip_win32_prefix(p : String) -> String {
  if p.length() < 4 {
    return p
  }
  let c0 = p[0]
  let c1 = p[1]
  if (c0 != '/' && c0 != '\\') || (c1 != '/' && c1 != '\\') {
    return p
  }
  let mark = p[2]
  if mark != '?' && mark != '.' {
    return p
  }
  let c3 = p[3]
  if c3 != '/' && c3 != '\\' {
    return p
  }
  let rest = p[4:].to_owned()
  let lower = rest.to_lower()
  if lower.has_prefix("unc/") || lower.has_prefix("unc\\") {
    "\\\\" + rest[4:].to_owned()
  } else {
    rest
  }
}

///|
/// 是否是**盘符相对**形式：`X:name`，盘符后面**没有**分隔符。
///
/// Win32 的语义是「`X:` 那块盘的当前目录」下的 name —— 既不是当前目录（除非
/// CWD 正好在那块盘上），也不是绝对路径。`D:\x` / `D:/x` 是绝对路径；
/// `D:name` 与光秃秃的 `D:` 都归这里。
fn is_drive_relative_path(p : String) -> Bool {
  if p.length() < 2 {
    return false
  }
  let c = p[0]
  let letter = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
  if !letter || p[1] != ':' {
    return false
  }
  match p.get_char(2) {
    // `D:\x` / `D:/x` 仍是绝对路径
    Some('/') | Some('\\') => false
    _ => true
  }
}

///|
/// 一个已归一的路径身份里的盘符（`d:`）；没有盘符时返回空串。
fn drive_prefix(identity : String) -> String {
  if identity.length() >= 2 {
    let c = identity[0]
    let letter = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
    if letter && identity[1] == ':' {
      return identity[:2].to_owned()
    }
  }
  ""
}

///|
/// 路径是否**绝对**（`/…`、`\…`、UNC `\\server\…`、或盘符 `C:…`）。
///
/// 纯词法判断：不看文件系统，也不管这个路径存不存在。
fn is_absolute_path(p : String) -> Bool {
  match p.get_char(0) {
    Some('/') => true
    Some('\\') => true
    Some(c) => {
      let letter = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
      letter && p.get_char(1) == Some(':')
    }
    None => false
  }
}

///|
/// 路径的**词法**归一（不碰文件系统）：反斜杠 → 正斜杠，按 `/` 分量折叠
/// （丢掉 `.` 与空段），根路径保留前导 `/`，整体小写。
///
/// 折叠重复分隔符是必需的，不是洁癖：Windows 把 `.\\s1.jsonl`（两个字面
/// 反斜杠）也解析成 `s1.jsonl`，不折叠的话这条写法能绕过下面的撞车检查，
/// 而它落盘的仍是同一个文件。
///
/// **中段 `.` 也要折**（第十二轮评审 D1）：上一版只剥**前缀** `./`，于是
///
///     --json d\rows.jsonl --out d\.\rows.jsonl
///
/// 被判成两个文件 —— exit 0，那份 JSONL 原地被写成记录流。这与
/// `--json rows.jsonl --out ./rows.jsonl` 是同一件事，只是 `.` 在中间。
///
/// 只归一**拼写**，不假装是 `realpath`：它**不**折 `..`（那是
/// `out_path_conflict_wbtest.mbt` 里 review9 那条判据锁住的契约：
/// `normalize_path("./a/../b.jsonl") != normalize_path("b.jsonl")`）——折 `..`
/// 是撞车判据的事，放在 `path_identity` 里做（见 D1 的第二种变体）。它同样
/// **不**解符号链接（`API.md` 已声明的边界）。判据是「宁可多拦一次，不可
/// 少拦一次」—— 多拦只是让用户改个输出路径，少拦是丢掉输入文件。
///
/// **大小写要折叠**（2026-12-12 第十轮评审）：上一轮只折叠了分隔符，于是
/// `--json rows.jsonl --out ROWS.jsonl` 在 NTFS 上被放过去 —— 那是同一个
/// 文件，JSONL 被原地覆盖成记录流、exit 0、零提示，与上一轮修掉的形态逐字节
/// 同结果。折叠在大小写敏感的文件系统上会多拦一对互不相同的路径，但那正是
/// 「宁可多拦」这一侧。
fn normalize_path(p : String) -> String {
  let joined = path_segments(p).join("/").to_lower()
  // 根路径的 `/` 在分量里是空段（已被丢掉），这里补回来：否则 `/x/y` 与
  // 相对路径 `x/y` 会在 CWD 未知时撞成同一个身份。
  match p.get_char(0) {
    Some('/') | Some('\\') => "/" + joined
    _ => joined
  }
}

///|
/// 把分量序列里的 `..` 折掉：它丢掉**前一个普通分量**。
///
/// 纯词法动作：不碰文件系统，也不判断前一个分量是不是符号链接（那需要
/// `realpath`，是 `API.md` 声明的边界）。
///
/// `..` 前面**没有**普通分量时原样保留：前导 `..`、前一个也是 `..`、或前面
/// 只剩盘符（`d:/..`）都不折。这一条不是洁癖 —— 折了会把
/// `../rows.jsonl` 与 `rows.jsonl` 判成同一个文件（两个不同的文件），
/// 而这里是「宁可多拦，不可少拦」，不是「宁可乱拦」。
fn fold_parent_segments(segs : Array[String]) -> Array[String] {
  let out : Array[String] = []
  for seg in segs {
    let can_fold = if out.length() == 0 {
      false
    } else {
      let prev = out[out.length() - 1]
      // 盘符（`d:`）不是可弹出的目录段：`d:/../x` 在 Windows 上仍是 `d:/x`
      prev != ".." && !(out.length() == 1 && prev.has_suffix(":"))
    }
    if seg == ".." && can_fold {
      let _ = out.pop()
    } else {
      out.push(seg)
    }
  }
  out
}

///|
/// 身份字符串里的**无法判定**标记。
///
/// 真实身份只有小写字母、数字、`.`、`-`、`_` 与 `/`，不会有 U+0001，所以以它
/// 开头的串永远不会与任何真实路径相等。两个都无法判定的拼写如果字面也相同，
/// 身份就相等 —— 那是「同一串字节，同一个文件」，照样按撞车拦。
const UNRESOLVABLE_IDENTITY : String = "\u{1}unresolvable:"

///|
/// 把「补过 CWD / 盘符」的路径按分量折 `..` 之后渲染成身份串。
fn fold_identity(composed : String) -> String {
  let rooted = match composed.get_char(0) {
    Some('/') | Some('\\') => true
    _ => false
  }
  let folded = fold_parent_segments(path_segments(composed)).join("/")
  if rooted {
    "/" + folded
  } else {
    folded
  }
}

///|
/// 一个路径的**词法身份**：两条拼法是不是同一个文件，就看这个串是否相等。
///
/// 全部只碰字符串，四步：
///   0. **剥 Win32 前缀**（`strip_win32_prefix`）：`\\?\C:\x` 与 `C:\x` 是
///      同一个文件（第十四轮评审 K1）；
///   1. **归一拼写**（`normalize_path`）：反斜杠当分隔符，丢掉 `.` 与空段，
///      每个分量 rtrim 掉尾随的 `.` 与空格，小写（NTFS 上 `ROWS.jsonl` 与
///      `rows.jsonl` 是同一个文件）；
///   2. **相对路径补 CWD 前缀** —— `d/x` 与 `C:\…\d\x` 因此相等（D1 的
///      「绝对 vs 相对」变体）；**盘符相对形式** `X:name` 补的是那块盘的当前
///      目录（见下）；
///   3. **折 `..`**（`fold_parent_segments`）—— `..\_scratch\x` 里的 `..` 要
///      吃掉 CWD 的最后一段，否则「相对 `..` + 绝对」这一种拼法仍然漏判
///      （D1 列出的第二种变体）。
///
/// **盘符相对 `X:name`**（第十四轮评审 K1）：Win32 的语义是「`X:` 那块盘的
/// 当前目录」下的 name。进程的 CWD 就是 CWD 所在那块盘的当前目录，所以
/// 盘符一致时可以**确定地**解析成 `CWD + name`；不一致时这块盘的当前目录
/// 无从得知，返回 `UNRESOLVABLE_IDENTITY` 标记，由 `out_path_undecidable`
/// 转成 exit 2 拒绝写（旧的实现把它当绝对路径，于是 `--out D:rows.jsonl`
/// 被当成字面文件名写进 CWD，语义是错的）。
///
/// **仍然不做**的两件事：不 realpath、不解符号链接（`API.md` 声明的边界）。
/// 折 `..` 是纯词法出栈，不查文件系统 —— 前一段是符号链接时它会「折错」，
/// 那一侧只会多拦（用户改个 `--out`），不会少拦（丢输入文件）。
fn path_identity(p : String, cwd : String) -> String {
  let raw = strip_win32_prefix(p)
  let base = normalize_path(cwd)
  // 盘符相对：只有盘符与 CWD 一致时才能确定它指向哪个文件
  if is_drive_relative_path(raw) {
    let drive = raw[:2].to_lower().to_owned()
    if drive_prefix(base) != drive {
      return UNRESOLVABLE_IDENTITY + raw.to_lower()
    }
    let rest = normalize_path(raw[2:].to_owned())
    let composed = if base.length() == 0 {
      rest
    } else if base == "/" {
      if rest.length() == 0 {
        "/"
      } else {
        "/" + rest
      }
    } else if rest.length() == 0 {
      base
    } else {
      base + "/" + rest
    }
    return fold_identity(composed)
  }
  // 1+2：归一 + 补 CWD 前缀
  let composed = if is_absolute_path(raw) {
    normalize_path(raw)
  } else if base.length() == 0 {
    // 读不到工作目录（`@env.current_dir()` 返回 `None`）：退化成纯词法
    // 比较；这一档只会少拦，且只在无法得知 CWD 时出现。
    normalize_path(raw)
  } else if base == "/" {
    // CWD 是根：绝对路径的身份也是「/ + 分量」，两边必须同形
    "/" + normalize_path(raw)
  } else {
    base + "/" + normalize_path(raw)
  }
  // 3：折 `..`（跨 CWD 边界）
  fold_identity(composed)
}

///|
/// `--out` 是否指向某个输入文件。返回 `(选项名, 该输入的路径)`。
///
/// 单独成函数是为了能被白盒测试锁定（与 `allowed_options` 同一个理由）。
///
/// 第十二轮评审 D1：比较的是 `path_identity`（分量折叠 + 相对路径补 CWD），
/// 不再是裸的词法比较 —— 后者漏掉了「中段 `.`」与「绝对 vs 相对」两种拼法，
/// 两者都让 `--out` 原地覆盖了输入且 exit 0。
fn output_path_conflict(
  out_path : String,
  json_path : String,
  copybook_path : String,
) -> (String, String)? {
  let cwd = match @env.current_dir() {
    Some(d) => d
    None => ""
  }
  output_path_conflict_in(out_path, json_path, copybook_path, cwd)
}

///|
/// `output_path_conflict` 的本体：CWD 由调用方给。
///
/// 拆出来是为了让「补 CWD 前缀」这件事可被单独检验（进程里的 CWD 只有一个，
/// 判据不该依赖它当前是什么）。
fn output_path_conflict_in(
  out_path : String,
  json_path : String,
  copybook_path : String,
  cwd : String,
) -> (String, String)? {
  let out = path_identity(out_path, cwd)
  if out == path_identity(json_path, cwd) {
    return Some(("--json", json_path))
  }
  if out == path_identity(copybook_path, cwd) {
    return Some(("--copybook", copybook_path))
  }
  None
}

///|
/// 两个字节串是否**逐字节相同**。
///
/// 显式逐字节比，不依赖 `Bytes` 的相等语义；长度不同直接短路。
fn same_bytes(a : Bytes, b : Bytes) -> Bool {
  if a.length() != b.length() {
    return false
  }
  let mut i = 0
  while i < a.length() {
    if a[i].to_int() != b[i].to_int() {
      return false
    }
    i = i + 1
  }
  true
}

///|
/// `--out` 已存在，且**内容与某个输入逐字节相同** → 极可能是同一文件的另一个
/// 名字（8.3 短名 / 硬链接 / 符号链接）。返回 `(选项名, 该输入的路径)`。
///
/// 第十五轮评审 C1（丢文件级缺陷的第五次）：
///
///     copybook encode --copybook r.cpy --json rows.jsonl --out ROWS_F~1.JSO
///     → encoded 1 record(s), 4 bytes      exit 0
///
/// `ROWS_F~1.JSO` 是 `rows.jsonl` 的 8.3 短名，Win32 上是同一个文件；而
/// `path_identity` 只比字符串 —— 短名与长名是两个不同的串，判据必然放行。
///
/// **为什么在这里比内容**：把短名解析成长名要 `GetLongPathName`，判硬链接 /
/// 符号链接要看 inode 或 `realpath`，wasm / wasm-gc / js 上都拿不到（`API.md`
/// 早就把「不解符号链接」写成边界）。三个后端都成立的判据只有这一条：*目标
/// 已存在、且内容和某个输入一模一样*。代价是「真要用相同内容覆盖另一个文件」
/// 也会被拦 —— 那种覆盖没有语义，可以接受；换来的是「宁可多拦一次，不可丢
/// 一个输入文件」这条既有取舍在三个后端上一致。
///
/// 空内容不算证据（两个空文件内容相同是废话），所以目标或输入为 0 字节时
/// 不放行也不拦：交给后续流程照旧处理。
///
/// 成本：最多多读目标 + 两个输入各一遍；`encode` 本来就要整份读入 `--json`，
/// 这里是同一量级，且只在写盘之前跑一次。
fn output_content_identity_conflict(
  out_path : String,
  json_path : String,
  copybook_path : String,
) -> (String, String)? {
  let existing = match read_binary_file(out_path) {
    Some(b) => b
    None => return None
  }
  if existing.length() == 0 {
    return None
  }
  let candidates : Array[(String, String)] = [
    ("--json", json_path),
    ("--copybook", copybook_path),
  ]
  for (which, other) in candidates {
    match read_binary_file(other) {
      Some(b) =>
        if b.length() > 0 && same_bytes(existing, b) {
          return Some((which, other))
        }
      None => ()
    }
  }
  None
}

///|
/// `--out` 的词法身份**无法判定**时的理由（第十四轮评审 K1）。
///
/// 唯一的情形是盘符相对形式 `X:name` 且 CWD 不在 `X:` 盘上：Win32 会把它
/// 解析成「`X:` 那块盘的当前目录」下的 name，而那个目录在本进程里无从得知
/// （它不是 CWD，也不由任何环境变量给出）。旧实现直接把它当绝对路径，于是
/// `--out D:rows.jsonl` 被当成字面文件名写进 CWD —— 写到了用户没打算写的
/// 地方，而且判据（撞车检查）是在一个错误的前提上做的。
///
/// 取舍与撞车判据完全一致：**宁可多拦一次，不可写错一个文件**。调用方把它
/// 转成用法错误（exit 2），一个字节都不写。
fn out_path_undecidable_in(p : String, cwd : String) -> String? {
  let raw = strip_win32_prefix(p)
  if !is_drive_relative_path(raw) {
    return None
  }
  let drive = raw[:2].to_lower().to_owned()
  if drive_prefix(normalize_path(cwd)) == drive {
    return None
  }
  Some(
    "--out '\{p}' is a drive-relative path (the drive letter is not followed by a separator) and the current directory is not on drive '\{drive}': the file it names cannot be determined here; pass a fully qualified path or a path relative to the current directory — refusing to write",
  )
}

///|
/// `out_path_undecidable_in` 的本体：CWD 由进程给。
fn out_path_undecidable(p : String) -> String? {
  let cwd = match @env.current_dir() {
    Some(d) => d
    None => ""
  }
  out_path_undecidable_in(p, cwd)
}

///|
fn try_write(path : String, bytes : Bytes) -> Result[Unit, @fs.IOError] {
  try {
    @fs.write_bytes_to_file(path, bytes)
    Ok(())
  } catch {
    e => Err(e)
  } noraise {
    v => v
  }
}

///|
/// `--float-mode` 落到 IBM HFP 的**全部拼写**。
fn float_mode_spellings_hfp() -> Array[String] {
  ["hfp", "ibm", "hex"]
}

///|
/// `--float-mode` 落到 IEEE 754 的**全部拼写**。
fn float_mode_spellings_ieee() -> Array[String] {
  ["ieee", "ieee754", "binary"]
}

///|
/// `--float-mode` 接受的**全部拼写**，顺序即展示顺序（HFP 组在前，它是默认值）。
///
/// 这是第十四轮评审 K3 之后的**唯一真源**：`usage_text()` 的 metavar、说明段、
/// `subcommand_usage_text()`（`copybook <sub> --help`）、`option_signatures` 的
/// 签名以及 `parse_options` 的错误文案全部从它（与 `float_mode_from_spelling`）
/// 渲染。
///
/// 此前「实际接受」与「文案宣称」各写一份：实现里是
/// `hfp | ibm | hex` 与 `ieee | ieee754 | binary`（六种都 exit 0 并落到正确
/// 语义），而 usage 写的是 `[--float-mode hfp|ieee]`、报错文案也只列两种 ——
/// 用户按帮助敲不会知道 `ibm` 能用，按报错也猜不出它为什么能过。
///
/// **别名保留**：它们落到正确语义（`ibm`/`hex` 是 HFP 在主机侧的常用叫法，
/// `binary`/`ieee754` 是 IEEE 侧的），删掉是另一种破坏。
fn float_mode_spellings() -> Array[String] {
  let all : Array[String] = []
  for s in float_mode_spellings_hfp() {
    all.push(s)
  }
  for s in float_mode_spellings_ieee() {
    all.push(s)
  }
  all
}

///|
/// usage 里 `--float-mode` 的 metavar：`hfp|ibm|hex|ieee|ieee754|binary`。
fn float_mode_metavar() -> String {
  float_mode_spellings().join("|")
}

///|
/// `[--float-mode <metavar>]`：唯一真源渲染出来的那一份签名。
fn float_mode_signature() -> String {
  "[--float-mode " + float_mode_metavar() + "]"
}

///|
/// 拼写 → 语义（大小写不敏感）。不认识就返回 `None`，**绝不**静默取默认值。
fn float_mode_from_spelling(v : String) -> @lib.FloatMode? {
  let low = v.to_lower()
  if float_mode_spellings_hfp().contains(low) {
    Some(@lib.Hfp)
  } else if float_mode_spellings_ieee().contains(low) {
    Some(@lib.Ieee754)
  } else {
    None
  }
}

///|
/// 四个子命令（顺序即 usage 里出现的顺序）。
fn subcommand_names() -> Array[String] {
  ["layout", "decode", "encode", "verify"]
}

///|
/// 每个子命令的选项**签名**：`<opt> <metavar>`，可选选项用 `[...]` 包起来。
///
/// 这是第十二轮评审 D2 之后的**唯一真源**：`allowed_options`（白名单）、
/// `usage_text()`（总帮助）、`subcommand_usage_text()`（`copybook <sub> --help`）
/// 三处全部从它渲染。
///
/// 此前三处各自手写，于是 `verify` 的用法行只写了 `--copybook` / `--data`，
/// 而白名单与实现里还有 `--record-length`（把记录长度裁短/加长都要它）——
/// 按 usage 敲少了选项、按白名单敲又对不上帮助，两条路都不报错。
///
/// `--float-mode` 是全局选项（浮点字节解释是数据源属性），四个子命令都接受，
/// 所以四个签名里都写它：白名单里也有它，两边必须逐项相等。
/// 未知子命令返回空表，调用方据此跳过校验（由 unknown-subcommand 分支报错）。
fn option_signatures(sub : String) -> Array[String] {
  match sub {
    "layout" => ["--copybook <file.cpy>", float_mode_signature()]
    "decode" =>
      [
        "--copybook <file.cpy>",
        "--data <file.dat>",
        "[--format jsonl|table]",
        "[--record-length N]",
        float_mode_signature(),
      ]
    "encode" =>
      [
        "--copybook <file.cpy>",
        "--json <file.jsonl>",
        "--out <file.dat>",
        float_mode_signature(),
      ]
    "verify" =>
      [
        "--copybook <file.cpy>",
        "--data <file.dat>",
        "[--record-length N]",
        float_mode_signature(),
      ]
    _ => []
  }
}

///|
/// 从一条签名里取出选项键：`[--format jsonl|table]` → `--format`。
///
/// 白名单与用法行都只认这一个动作，所以「usage 里出现的选项集合」与
/// 「白名单集合」不可能各自漂移（`review13_subcommand_usage_wbtest.mbt`
/// 另外从**文本**反推一遍来对拍，防的是有人把这个函数改坏）。
fn signature_key(sig : String) -> String {
  let mut start = 0
  if sig.length() > 0 && sig[0] == '[' {
    start = 1
  }
  let mut end = start
  while end < sig.length() && sig[end] != ' ' && sig[end] != ']' {
    end = end + 1
  }
  sig[start:end].to_owned()
}

///|
/// 一个子命令的用法行：`  copybook <sub> <签名...>`。
fn subcommand_usage_line(sub : String) -> String {
  "  copybook \{sub} " + option_signatures(sub).join(" ")
}

///|
/// 子命令接受的选项白名单（NEW-8）。
///
/// 单独成函数是为了能被白盒测试锁定：`main` 里调用 `@sys.exit`，退出码本身
/// 测不了，但「哪个子命令接受哪些键」这张表可以。
///
/// 表本身**不在这里写**：它由 `option_signatures` 派生，所以 usage 与白名单
/// 是同一张表的两种渲染（第十二轮评审 D2）。
fn allowed_options(sub : String) -> Array[String] {
  let keys : Array[String] = []
  for sig in option_signatures(sub) {
    keys.push(signature_key(sig))
  }
  keys
}

///|
/// `@env.args()` 前面有几个元素不属于本程序。
///
/// `@env.args()` 是**整个进程**的命令行。js 后端把解释器也算进去：`node` 是
/// `argv[0]`、编译产物的路径是 `argv[1]`，而这个 CLI 把 `args[1]` 当子命令，于是 js 上
/// `copybook layout ...` 的子命令被读成那个 `.js` 路径 —— 实测（`moonc v1.0.0-rc1`）
/// 同一个 `help` 在 wasm/wasm-gc 上 2 个元素、在 js 上 3 个。0.1.20261117 上一样，
/// 所以这是 js 构建的性质，不是 1.0 引入的。
///
/// 把「程序自身」重新放回 index 0 再往下走，`args[1]` / `args[2:]` 的语义一点没变，
/// js 上丢掉的只是 `node`。
///
/// 两条 `#cfg` 声明：`#cfg` 只能挂在声明上，挂在语句上不通过解析。
#cfg(not(target="js"))
let argv_prefix : Int32 = 1

///|
#cfg(target="js")
let argv_prefix : Int32 = 2

///|
/// 帮助词：`--help` / `-h` / `help`（与 `API.md` 的表述逐字对齐）。
fn is_help_token(tok : String) -> Bool {
  tok == "--help" || tok == "-h" || tok == "help"
}

///|
/// 所有子命令签名里出现过的选项键（**每一个都吃一个值**）。
///
/// 表本身不在这里写：它由 `option_signatures` 派生，所以「哪个键是
/// `--key value` 形式」不会变成第四个书写点。
fn option_value_keys() -> Array[String] {
  let keys : Array[String] = []
  for sub in subcommand_names() {
    for sig in option_signatures(sub) {
      let k = signature_key(sig)
      if !keys.contains(k) {
        keys.push(k)
      }
    }
  }
  keys
}

///|
/// 帮助词是否出现在**键位**上（第十四轮评审 K2）。
///
/// `API.md` 的表述是无位置限定的：「`copybook <子命令> --help`（或 `-h` /
/// `help`）只打印该子命令那一行并 exit 0」。旧实现只认 `rest[0]`，于是
///
///     copybook layout --copybook r.cpy --help   → error: unknown option '--help'  exit 2
///     copybook layout --help --copybook=r.cpy   → 打印用法并把 --copybook 静默忽略
///
/// 同一个工具里「怎么看帮助」取决于帮助词写在第几个 token。
///
/// 扫描器按 `parse_options` 的**同一个**取值规则走一遍：`--key=value` 不吃
/// 后面的 token；`--key value` 吃一个。三条边界因此自动成立：
///
///   - **值位不上钩**：`--copybook --help` 里 `--help` 落在值位（下一个 token
///     以 `--` 开头，`parse_options` 会报「缺值」），扫描器在这里返回 false，
///     让那条用户错误照旧报出来 —— 帮助抢先会把它静默成一次帮助打印
///     （review13 已锁）；
///   - **值位里的 `help` / `-h` 是值**：`--copybook help` 把 `help` 当文件名读，
///     该报 exit 1 的还是 exit 1；
///   - **`--` 之后没有键位**：`layout -- --help` 照旧是「多余参数」exit 2。
fn help_in_key_position(args : ArrayView[String]) -> Bool {
  let value_keys = option_value_keys()
  let n = args.length()
  let mut i = 0
  while i < n {
    let tok = args[i]
    // 与 `parse_options` 一样先拆 `--key=value`
    let mut key = tok
    let mut inline = false
    match tok.find("=") {
      Some(eq) => {
        key = tok[:eq].to_owned()
        inline = true
      }
      None => ()
    }
    if key == "--" && !inline {
      return false
    }
    if is_help_token(key) {
      return true
    }
    if !inline && value_keys.contains(key) && i + 1 < n {
      if args[i + 1].has_prefix("--") {
        // 这一位 `parse_options` 会报「缺值」，那条错误优先于帮助打印
        return false
      }
      i = i + 2
    } else {
      i = i + 1
    }
  }
  false
}

///|
/// CLI 的**全部主体**，抽出成可调用的函数（第三十七轮，DEMO 回放锁）。
///
/// 抽出来的唯一理由是让 `docs/DEMO.md` 里贴的输出块能被**真的回放**：
/// 判据要拿「这条命令实际写出了什么」与文档逐字节比，而不是拿源码子串
/// 与文档比（§34.3.2 吃过一次「号称真跑、实际搜文本」的亏）。
///
/// 两个出口都是参数，而不是写死的 `println` / `diag`：
///   - `out`  : 正常输出（`cmd_layout` / `cmd_decode` / `cmd_verify` 的正文）
///   - `warn` : 诊断（用法错误、数据错误、警告、`verify` 的结论行）
///
/// 生产路径 `main` 传的就是 `println` 与 `diag`，语义与抽取前**逐字节相同**：
/// 命令分发、选项白名单校验、退出码全部原样。返回值就是 `main` 要交给
/// `@sys.exit` 的那个码（抽取前是 `@sys.exit(code)`）。
fn run_cli(
  args : Array[String],
  out : (String) -> Unit,
  warn : (String) -> Unit,
) -> Int32 {
  // args[0] 是可执行文件路径
  if args.length() < 2 {
    warn(usage_text())
    return EXIT_USAGE
  }
  let sub = args[1]
  if sub == "--help" || sub == "-h" || sub == "help" {
    out(usage_text())
    return EXIT_OK
  }
  let rest = args[2:]
  let help_requested = help_in_key_position(rest)
  // **子命令位置的 `--help`**（第十二轮评审 D2，第十四轮评审 K2 修位置）：
  //     copybook layout --help                     → 旧实现 `error: unknown option '--help'` exit 2
  //     copybook layout --copybook r.cpy --help    → 旧实现同上（K2 的形态）
  //     copybook layout --help --copybook=r.cpy    → 打印用法但静默忽略 --copybook
  //     copybook --help                            → exit 0
  // 现在 `--help` / `-h` / `help` 是「**键位**上的关键词」：只要它落在键位
  // （不是某个选项的值位）上，不论前后还有什么，都打印**这个子命令**的用法
  // 并 exit 0（与总帮助同一个渲染器，见 `subcommand_usage_text`）。
  //
  // 位置判定全部交给 `help_in_key_position`，它按 `parse_options` 的取值规则
  // 走一遍，因此「值位上的 `--help`」仍是「缺值」错误（review13 锁住的判据）、
  // 「`--` 之后」仍没有键位。
  //
  // **帮助词出现时先判子命令是否已知**（第十五轮评审 C4）：旧条件是
  // `help_requested && allowed_options(sub).length() > 0`，未知子命令的白名单
  // 是空的，于是
  //
  //     copybook frobnicate --help  → error: unknown option '--help'   exit 2
  //     copybook frobnicate help    → error: unknown option 'help'     exit 2
  //
  // ——真正的错是子命令名，报出来的却是一个根本不存在的选项。这里改成
  // 「已知 → 打印本子命令用法；未知 → 走 unknown-subcommand 分支」，与不带
  // 帮助词时的结论同一条。
  if help_requested {
    if allowed_options(sub).length() > 0 {
      out(subcommand_usage_text(sub))
      return EXIT_OK
    }
    warn("error: unknown subcommand '\{sub}'")
    warn(usage_text())
    return EXIT_USAGE
  }
  let opts = match parse_options(rest) {
    Ok(o) => o
    Err(msg) => {
      warn("error: \{msg}")
      warn(usage_text())
      return EXIT_USAGE
    }
  }
  // **子命令级选项白名单**（NEW-8，2026-11-04 审计）。
  //
  // 旧实现只做全局键识别，于是 `encode --data x --format table
  // --record-length 3` 这类「从别的命令复制过来 / 打错子命令」的命令行
  // 会被静默接受并 exit 0 —— 用户以为选项生效了，实际一个都没用上。
  // 这里按子命令校验：给不属于它的键就报用法错误，并列出它接受什么。
  // `--float-mode` 是全局选项（影响浮点解释），四个子命令都接受。
  let allowed : Array[String] = allowed_options(sub)
  if allowed.length() > 0 {
    let wrong : Array[String] = []
    for key in opts.given {
      if !allowed.contains(key) {
        wrong.push(key)
      }
    }
    if wrong.length() > 0 {
      let wrong_text = wrong.join(", ")
      let allowed_text = allowed.join(", ")
      warn("error: option(s) \{wrong_text} not accepted by '\{sub}'")
      warn("error: '\{sub}' accepts: \{allowed_text}")
      return EXIT_USAGE
    }
  }
  match sub {
    "layout" => cmd_layout(opts, out)
    "decode" => cmd_decode(opts, out)
    "encode" => cmd_encode(opts, out)
    "verify" => cmd_verify(opts, out)
    other => {
      warn("error: unknown subcommand '\{other}'")
      warn(usage_text())
      EXIT_USAGE
    }
  }
}

///|
fn main {
  let all = @env.args()
  let args : Array[String] = Array(capacity=all.length())
  // index 0 放「程序自身」：wasm/wasm-gc 取 `all[0]`，js 取 `all[1]`（`all[0]` 是 node）。
  for i = argv_prefix - 1; i < all.length(); i = i + 1 {
    args.push(all[i])
  }
  // 主体在 `run_cli`；生产路径仍写 stdout / stderr，退出码原样交给 `@sys.exit`。
  // 注意 `diag` 之外的警告/错误**全部**已经把出口收敛到 `diag()`（CB-28），
  // 所以这里把 `warn` 绑到 `diag` 就够了，不会漏掉某条诊断。
  //
  // wasm-gc 没有独立 stderr（`eprintln` 落回 stdout）。写机读正文时把像素
  // 关掉，否则 `decode > out.jsonl` 的文件第一行就是 `warning: ...`。
  diag_enabled.val = should_emit_diag(
    backend_has_stderr(),
    machine_output_from_args(args),
  )
  @sys.exit(run_cli(args, println, diag))
}
