# CHANGELOG

面向使用者的版本记录。格式参照 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，
版本号遵循 SemVer（`0.x` 期间 API 仍可能微调，破坏性变更会在下面显式写出）。

`0.1.0`～`0.1.8` 的逐轮修复记录在仓库根的 `HANDOVER.md`（该文件不随包发布，
只在 git 里）与各轮的 `INVARIANTS.md` / `FIDELITY.md` 里。本文件从 `0.1.9`
起逐版追加。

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
