# CHANGELOG

面向使用者的版本记录。格式参照 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，
版本号遵循 SemVer（`0.x` 期间 API 仍可能微调，破坏性变更会在下面显式写出）。

`0.1.0`～`0.1.8` 的逐轮修复记录在仓库根的 `HANDOVER.md`（该文件不随包发布，
只在 git 里）与各轮的 `INVARIANTS.md` / `FIDELITY.md` 里。本文件从 `0.1.9`
起逐版追加。

## [0.1.10] — 2026-12-10

第三轮评审（评审清单的第 1、2、3 条）。三条都不是「再加一个功能」，而是把
既有实现的**静默面**收掉。

### Fixed — 重复子句被静默后者覆盖

同一个数据项上重复写同一个子句，旧实现让后者原地覆盖前者，**exit 0、stderr 零字节**：

```cobol
01 R.
  05 A PIC 9(3) PIC X(5).     * 第二个 PIC 生效，A 变 5 字节
  05 B PIC X(1).              * 整体后移 2 字节
```

错的是**字节布局**（下游按错偏移读整条记录）。COBOL 句法里每个子句至多出现
一次，现在解析期拒绝，并在消息里指出**首次声明所在行**。覆盖 `PIC` / `USAGE`
（含裸 `COMP` 族，与 `USAGE COMP` 混写也算重复）/ `SIGN` / `OCCURS` /
`REDEFINES` / `VALUE`。回归：`src/duplicate_clause_test.mbt`。

### Fixed — 字符项配数值 USAGE 的错误无法定位

`05 A PIC X(2) COMP.` 旧报 `PIC X/A cannot use numeric USAGE (...)`：**没有字段名、
没有行号、没有列号**；一百个字段的 copybook 里只能二分。组级继承
（`05 G USAGE COMP-3.` + `10 A PIC X(2).`）连 PIC 文本都看不出来。

校验上移到解析期（`build_children`，那里有 name/line/col 与合并后的最终 USAGE），
消息变成 `2:10: 基本项 'A' 的 PIC 'X(2)' 不能配 USAGE COMP-3：…`。`pic_byte_length`
的守卫保留，作为手建 `PicClause` 的兜底。顺带修了 `check_pic_digit_limit` 列号
硬写 `1` 的问题（`RawEntry` 现在带 `col`）。回归：`src/pic_usage_diagnostic_test.mbt`。

### Fixed — level-77 撑大记录长度，把可读的文件变成不可读

```cobol
01 R.
  05 A PIC X(4).
77 WS-FLAG PIC X(200).
```

旧实现报 `LENGTH: 200`，真实 4 字节记录被 `decode` 拒收（`expected 200, got 4`）：
只要 copybook 里带一个比记录长的 77 常量，这份 copybook 就读不了任何真实数据。
`record_name` 也取 `specs[0]`，77 写在前面时报告标题变成 77 的名字。

IBM 的 77 是 stand-alone item（分配在 WORKING-STORAGE，从不属于文件记录），所以：
- 有主项（level-01，或没有 01 时的任一非 77 顶层项）时，记录长度**只由主项决定**，
  77 不进 `decode` / `encode` 的数据面（`field 'WS-FLAG' out of bounds` 就是这么来的），
  但仍在 `all_fields` 里、`layout` 报告用一行 `NOTE:` 列出、`RecordLayout::find` 可查；
- 只有「全 77 的 copybook」才把 77 当作记录本身（取最大值）；
- 报告名取第一个 level-01。

回归：`src/level77_record_length_test.mbt`。

### Changed — `parse_jsonl_row` / `parse_jsonl_rows` 的错误类型（Breaking）

`Result[_, String]` → `Result[_, DecodeError]`，新增 `DecodeError::InvalidJson(detail)`
（`to_display()` 为 `invalid JSONL row: <detail>`）。这是全库唯一一处用裸字符串当
错误的地方：调用方只能拼字符串判断，也拿不到统一文案。同时手写
`pub impl Show for DecodeError`（`derive(Show)` 已被工具链标为弃用）。
`String` 版本的错误信息原样保留在 `detail` 里，所以既有断言只需改成
`e.to_display().contains(...)`。

### Removed

- `token_at` / `token_kinds_text`：除定义外**零引用**，直接删。
  词法与 EBCDIC 的其余内部函数（`tokenize`、`Token`、`TokenKind`、
  `ebcdic_char_to_unicode` 等）**本轮保留公开**：黑盒测试（`src/*_test.mbt` 经
  `@src.`）在用，它们事实上已是公开面；要收窄得先把这些测试改成白盒
  （`*_wbtest.mbt`），是一次独立的机械改造，记在下面「后续」。

### Tests

975 tests（+16：`duplicate_clause` 7、`pic_usage_diagnostic` 5、
`level77_record_length` 4），三后端（wasm / wasm-gc / js）全绿。

### Follow-up（未在本版做）

- 词法/EBCDIC 内部符号的公开面收窄：需要先把 `lexer_test` / `parser_test` /
  `ebcdic_test` / `continuation*_test` 从黑盒改为白盒，再逐个降级。
- `String` / `StringView` 入参风格统一（`pic_storage_len`、`parse_pic_clause`
  仍是 `String`）。

## [0.1.9] — 2026-12-10

评审轮（第八轮）：以「消费者视角 + 静默错值」为判据重审，修掉 3 个 P1 与若干文档错位。

### Fixed — 静默产出错误数据

- **`OCCURS 0 TO 1 ... DEPENDING ON`（声明上界为 1）的 ODO 表在运行期 count=0 时没有消失。**
  `expand_slots` 的判据带了 `spec.occurs > 1`，于是上界 1 的表既不展开也不抑制：
  - 组形态把后续字段（`TAIL`）的字节当成表元素输出，`decode` exit 0，
    `verify` 仍报 `byte-identical`——自洽往返把错值洗干净；
  - 叶形态把 `occurs=0、length=0` 的条目推进布局，合法记录被报成假越界
    （`field 'R.A' out of bounds: offset 1, length 0`）。
  现在只要声明了 `DEPENDING ON` 就展开，count=0 时这些键**缺席**。
  回归：`src/odo_declared_bound_one_test.mbt`。

- **显式 `--record-length` 在 ODO 布局上被静默改写。** `decode_records` 曾在
  `record_length == layout.byte_length` 时用首条记录的对象值重算长度，分不出
  「调用方没给」与「调用方给了上界」。同一份 18 字节 ODO 数据：
  `decode --record-length 9` 被悄悄按 6 切（3 条记录，exit 0），而
  `verify --record-length 9` 按 9 切并报 byte mismatch（exit 1）。
  现在默认长度由 CLI 用 `RecordLayout::record_length_for_data` 算好再传，
  库里对传入值不再二次猜测。回归：`cmd/copybook/odo_record_length_wbtest.mbt`。

- **批量 `encode` 会拼出长度不一的记录流。** ODO 各行 count 不同时逐行重编译
  后直接拼接，两行写出 6 + 7 = 13 字节、`encoded 2 record(s), 13 bytes`、exit 0，
  而同一份文件 `decode` / `verify` 都读不回。现在显式失败
  （`DecodeError::VariableRecordLength(row, first_length, this_length)`）：
  本工具只产出定长记录流（RDW/BDW 未实现）。回归：
  `src/encode_variable_record_length_test.mbt`。

### Fixed — 消费者侧

- `README.md` 的库用法片段缺 import 别名：包目录是 `src`，消费者不写别名时
  默别是 `@src`，照抄 `@copybook.` 会编译失败（`Cannot use @copybook: package
  copybook is not imported`）。现在给出
  `import { "NekoYume517/copybook/src" @copybook }`。
- 发布包不再携带开发脚手架：`bench/`（27 个文件，含 11 个一次性 `patch_*.py`）、
  `scripts/`、`PLAN.md`、`SUBMISSION-NOTES.md`、`CONTRACT-FIX.md`、
  `MOONBIT-GUIDE.md` 通过 `.gitignore` 排除。此前包里还带着
  `bench/show_callsites.py`，而它依赖的 `bench/callsites.json` 恰好被
  `.gitignore` 排除——装 0.1.8 的用户跑它必然崩。
- CI 的 `moonc` 版本闸门方向错了：`sort -V` 认为 `v1.0.0-rc1` 比 `v1.0.0` 新，
  工具链一升正式版 CI 就会把「升级」误报成「降级」。改成按语义版本比主版本。
  另外加了一步 `moon info` + `git diff --exit-code`，让 `.mbti` 漂移变红灯。

### Docs

- `README.md`：`5.00` 序列化说明（实测 JSONL 保留 PIC 的 scale，不会写成 `5`）、
  level-77 与记录长度的真实关系（取 max，77 更长时会撑大）、结构图补 `jsonl.mbt`。
- `API.md` / `FIDELITY.md` / `PLAN.md` / `docs/DEMO.md` / `INVARIANTS.md`：
  签名 `Int` → `Int32`、测试条数与实现节数订正、失效行号订正、
  ODO 与 `--record-length` 的语义写进契约。

### Tests

959 tests（+9：`odo_declared_bound_one` 3、`encode_variable_record_length` 3、
`odo_record_length` 3），三后端（wasm / wasm-gc / js）全绿。
