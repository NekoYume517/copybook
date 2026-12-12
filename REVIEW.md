# REVIEW — 2026-12-13（第十二轮评审）

> 评审对象：`NekoYume517/copybook` `0.1.15`（review 前）。
> 方式：**四个面并行侦察**（parser/lexer、layout+output、encode/decode/jsonl、
> CLI+文档），每个面在**独立克隆**里跑，先把缺陷做成可复现样例，再判真假；
> 然后四个面并行修（文件域互不重叠），最后合并、统一收口文档与版本。
> 结论：侦察共 **24 条候选**，去重后 **17 条代码缺陷 + 4 条文档契约漂移**，全部修掉；
> **3 条记录不改**（见 §6）。测试 1038 → 1095。版本推进到 `0.1.16`。

---

## 1. 为什么这一轮换打法

前十一轮都是「一轮一个主题、串行打」。串行的问题是：**同一个盲区会在连续几轮里
被重复避开**。最典型的是本轮三条「报告撒谎」——

- `table` 的列宽：第十一轮刚把**填充**改成 `display_width`，同一行 20 行外的
  「取 max」仍用码点数，于是 CJK 列照样错位。上一轮的自评是「已修」。
- SYNC 汇总：第十一轮刚把**逐行标注**的判据改成不继承的 `declares_redefines`，
  汇总计数仍在用会继承的 `is_redefining`。
- 报告面 PIC 域：数据面在 0.1.11 抬到 31 位，报告面写死的 18 一直没人回头改。

三条的共同形状是：**上一轮修对了半条链路，另一半没跟着走，而自评只看改过的那半。**
所以这一轮把四个面**同时**摊开、每个面由独立进程从零开始读文档读代码，不允许
参考「上一轮说过什么」——只认「跑出来的行为 vs 声明」。

---

## 2. 这一轮修了什么（17 条代码缺陷）

按「错得多贵」排序，而不是按模块。

### 2.1 四条静默缺陷（全部 `exit 0`、零提示）

| # | 形态 | 后果 |
|---|---|---|
| 1 | ODO 行里超出运行期 `count` 的元素值 | 「EF」从产物里消失，`verify` 还报 `byte-identical` |
| 2 | `__float_hex` + 视图值为 `null` | 主视图的编辑被静默丢弃，写回 decode 时的旧字节 |
| 3 | >38 位有效数字的定点字面量 | 金额末位 `…678901` → `…670000` |
| 4 | `--out` 与 `--json` 的另一种拼写 | 上游唯一的 JSONL 被原地覆盖成二进制 |

第 4 条尤其值得记：0.1.13 已经为「`--out` 撞输入」立过判据，0.1.14 补了大小写，
这一轮补的是**中段 `.`** 与**相对/绝对同一文件**。三次都是同一句话的同一个洞，
每次只补了当时想到的那一种拼写。修法这次换了层次：把「路径比较」换成
`path_identity`（分量折叠 + 补 CWD + `..` 出栈），并让 `usage` 与
`allowed_options` **同源生成**、加一条「usage 写出来的 == 真正接受的」对拍 ——
把「下次再漏一种拼写」变成结构性不可能，而不是再赌一次枚举完整。

第 2 条的根因是**同一个语义在两条旁路上写了两套规则**：`__nibbles` 有
`!field.is_redefining` 守卫，`__float_hex` 没有。这类「两条旁路、两套规则」
在 0.1.14 修「A/E 符号半字节」时出现过一次，这次是第二次。

### 2.2 三条合法输入被拒

- `VALUE 1000000000`（10 位整数）：9 位上限本来只该约束级别号 / `OCCURS` 计数 /
  PIC 重复次数，却落在承载 `VALUE` 字面量的同一条分支上。同一数值写
  `VALUE +1000000000` 或 `VALUE 1.0E9` 形态都通过 —— 这本身就是「判据落错了层」的证据。
- 序号区 5 位 / 右对齐、列 7 `/` 的定长文件：本轮修法走第十一轮建的**失败路径兜底**
  （自由格式失败才按定长重读），而没有放宽静态判定 —— 静态判定放宽会误伤跨过 72 列
  的自由格式长数字字面量，那是「修一个合法输入被拒、换来一个静默截断」。
- `PIC S9(10)V9(21) COMP-3`：ARITH(EXTEND) 下合法的 31 位声明，被 `|scale| <= 18`
  拒收，且错误文案把它诬称为「hand-built PicClause」——**parser 自己读出来的东西**。
  现在数据面与报告面用同一条「按类别与 USAGE 推导上界」的函数。

### 2.3 三条非法输入被接受

- `OCCURS ... DEPENDING ON` 缺目标名：整条 ODO 声明被静默丢掉、退化成定长展开，
  连 ODO 的 `NOTE:` 都不印（有目标名时才印）。诊断机制存在，唯独这条路径把它吞了。
- 字符项上的 `BLANK WHEN ZERO`：接受、永不生效。组项上写同一子句反倒被拒。
  这与 README 自称已消除的「静默丢弃、声明不生效」是同一类，只是没覆盖字符类。
- `PIC 9(5)CRCR` 被接受成 9 字节：多写的 `CR` 实打实变成 2 字节存储宽度，后续字段
  整体后移。`verify` 会按同一份错布局自洽往返并报 `byte-identical` —— **自洽不是正确**。

### 2.4 `encode_record` 与 `encode_records` 对同一行给出相反结论

`encode_record` 用静态上界布局做 ODO 的洞几何校验，于是**拒收 `decode` 自己产出的
JSONL**；`encode_records` 对同一行成功。更糟的是构造几何时 `restore_overlaps` 会
`Array::set` 越界 —— `wasm` 上是 trap，不是 `DecodeError`。两个公开入口对同一份
数据给出相反结论，任何「按文档用库」的调用方都会踩。

### 2.5 三条报告撒谎

见 §1：`table` 列宽、SYNC 汇总（视图 + already-aligned 文案）、组级 SYNC 文案。
外加一条：裸 `COMP-1` / `COMP-2` 的 TYPE 列印成 `9(0) COMP-1`，而源 copybook 里
根本没有 PIC —— 拿报告回查源文件的人找不到那个 `9(0)`。

---

## 3. 四条文档契约漂移

| 文档 | 漂移 | 为什么只能改文档 |
|---|---|---|
| `API.md` | `occurs_min` 说「无 TO 时等于 `occurs`」 | 实现与 `parser_test` 都是 1（IBM 原文：omitted ⇒ 1）。改代码会让 `OCCURS 5 TIMES DEPENDING ON x` 的 `count=2` 记录被区间检查拒绝 |
| `API.md` | 报告行数契约漏 ODO 的 `+2`；「`NOTE:` 只出现一次」三类并存时为假（实测 3 条 NOTE、16 行） | 代码行为是对的（每类至多一条），契约没跟上 |
| `README.md` | 工具链下限写 `20261124`，`ci.yml` 的 `MOONBIT_MIN_VERSION` 是 `20261126` | 按 README 自查会得出相反结论 |
| `SCOPE.md` | 版本锚点停在 `0.1.12` | 文档纪律 |

这一轮的文档条目都不是「排版」，而是**读者会据此做错判断的断言**：
`occurs_min` 会让消费者对 `ODO` 的下界建模错；行数契约会让解析 `layout` 输出的脚本
错位；工具链下限会让贡献者以为本地 `20261119` 是够的。

---

## 4. 这一轮的方法论收益

1. **独立克隆 + 并行面**：四个面互不可见，谁也拿不到「别人已经查过这块」的信息，
   于是同一条链路的两半被同时看见（列的填充 vs 取 max、逐行标注 vs 汇总计数、
   数据面域 vs 报告面域）。串行评审做不到这一点。
2. **每条 finding 必须先有可复现样例**：24 条候选里有 3 条被降级为「记录不改」
   （§6），而不是顺手改掉 —— 「看起来可疑」不等于缺陷。
3. **修复也并行，但文件域不相交**：parser/lexer、encode+jsonl+decode、
   layout+output、cmd 四个域，合并用 `git diff` 打补丁，四份补丁零冲突落地。
4. **每条修复都要「改回旧行为即变红」**：57 条新测试里，除少数「防误拦/防修坏」的
   对照条，全部实测过红色。合并后 `moon test` 1095 条里唯一一条红是**文档计数锁**
   （它按设计会红到我改完 `docs/DEMO.md` 与 `PLAN.md` 为止）。

---

## 5. 回归

| 门 | 结果 |
|---|---|
| `moon test`（wasm） | 1095 / 1095 |
| `moon test --target wasm-gc` | 1095 / 1095 |
| `moon test --target js` | 1095 / 1095 |
| `moon check`（wasm / wasm-gc / js） | 0 错误 |
| `moon fmt --check` | 干净 |
| `moon build --target wasm` | 通过 |
| `moon info` 接口快照 | 无变化（本轮没有加/改公开类型与函数） |

新增 57 条测试（每条都实测过「改回旧行为即变红」，个别是对照条）：

| 文件 | 条数 | 锁什么 |
|---|---|---|
| `src/review13_value_long_integer_wbtest.mbt` | 6 | `VALUE` / `88 VALUE` 的 10..18 位整数；`OCCURS` 的 9 位上限不变 |
| `src/review13_odo_missing_target_wbtest.mbt` | 2 | 缺目标名报错、合法 ODO 仍记录目标 |
| `src/review13_fixed_format_fallback_wbtest.mbt` | 5 | 5 位/右对齐序号、列 7 `/`、两条防误翻 |
| `src/review13_blank_when_zero_char_wbtest.mbt` | 3 | `X`/`A`/`N` 上拒绝；数值与编辑型不变 |
| `src/review13_edited_cr_db_wbtest.mbt` | 3 | `CR`/`DB` 重复与错位拒绝；合法宽度不变 |
| `src/review13_encode_odo_geometry_wbtest.mbt` | 3 | 两个编码入口同结果；越界几何报错不 trap |
| `src/review13_float_view_null_wbtest.mbt` | 1 | 视图 `null`/缺键/空串不劫持主视图 |
| `src/review13_decimal_literal_digits_wbtest.mbt` | 1 | 39/40 位拒收、38 位仍可解析 |
| `src/review13_odo_surplus_element_wbtest.mbt` | 1 | 多余元素报错；缺元素补空格不变 |
| `src/review13_pic_scale_domain_wbtest.mbt` | 2 | 31 位 COMP-3 往返；编辑型跳过守卫 |
| `src/review13_report_domain_wbtest.mbt` | 3 | 报告面与数据面同域（19/31/32 三点） |
| `src/review13_table_width_display_wbtest.mbt` | 3 | 四行逐字符；每行显示宽度相等；ASCII 不变 |
| `src/review13_sync_redefines_affected_wbtest.mbt` | 5 | 视图不计数；already-aligned 文案；反问条 |
| `src/review13_sync_group_wording_wbtest.mbt` | 3 | 文案不否认组里有基本项；多组点名 |
| `src/review13_comp_float_type_wbtest.mbt` | 3 | 裸浮点印 usage 名；带 PIC 不变 |
| `cmd/copybook/review13_out_path_identity_wbtest.mbt` | 7 | 中段 `.`、相对/绝对、`..` 出栈、正常写入不误拦 |
| `cmd/copybook/review13_subcommand_usage_wbtest.mbt` | 6 | 子命令 `--help`、值位 `--help`、usage 与白名单对拍 |

---

## 6. 记录、不改（三条）

1. **`layout_sync_warning` 的 NOTE 正文对「本来就对齐」的项仍不成立**：
   `A PIC X(2)` + `B PIC S9(4) COMP SYNC` 的 `B@2` 已对齐、零 `HOLES`，NOTE 仍说
   `slack bytes are inserted immediately before each such item`。这是
   「`affected_leaves` 数不数『潜在受影响但无需插字节』」的口径问题，被四个子命令共用、
   被多条 CLI 文案测试逐字依赖，应由下一轮单独裁定语义。本轮只修了「视图不该计数」
   与逐行文案。
2. **重复 JSON 键是 last-wins**：`{"__nibbles":{"A":{"sign":99}},"__nibbles":{}}` 的损坏
   声明被后一份合法声明覆盖，`exit 0`。`core/json` 不报告重复键，要拒绝得自写键扫描；
   已写进 `API.md` §6 的边界，本轮不实现。
3. **`OCCURS` 组内「视图长于目标」时元素尺寸被抬高**（实测 `LENGTH 13`、`A(2)@6`；
   按「重定义项不分配存储」读法 IBM 口径应是元素 2 字节、记录 5 字节）。找不到
   可执行权威例题裁决，先记下不动代码。

---

## 7. 这一轮的覆盖面（说清「没找到」才可信）

四个面各自系统扫过、**判定不是缺陷**的形态（避免下一轮重复劳动）：

- **parser/lexer**：`PIC` 的 `V`/`P`/`S`/前导尾随 `P`/`9PP9` 拒绝、18 与 31 位分界、
  `A`/`X`/`9` 组合、`N` 与 `X` 混用拒绝、`OCCURS 0 TO n`、ODO 缺省下界、上下界倒置、
  `SIGN` 三种语序 + `SEPARATE`、`JUSTIFIED` 缺省与非法类别、CRLF/裸 CR/BOM/tab/
  无末尾句点/一行两语句、空文件与纯注释文件、列 7 的 `*`/`-`/`D`、列 73-80 标识区、
  续行拼字面量、`OCCURS_EXPANSION_LIMIT`。
- **layout/output**：400 例随机 copybook（嵌套 `OCCURS`、组级/叶级 SYNC、裸浮点、
  `REDEFINES` 链、`FILLER`、多 `01`、77）几何不变量 **0 违例**；README 的 SYNC 例题
  `A@0/B@2/C@4/len5`、组级 `OCCURS` 尾部 slack、多 `01` 取 max、40KB 记录、
  `compile_layout` 幂等、hole 合并、`find()` 行为。
- **codec/jsonl**：HFP 与 IEEE 各 3000 条随机记录的 JSONL 往返、Python `Fraction`
  独立 oracle 复核 HFP 编码、34 条 `COMP`/`COMP-5` 边界矩阵、31 位 `COMP-3`、
  带回绕的 scale/`P` 缩放 300 条、cp037 全 256 项、`NATIONAL` 代理对与容量、
  JSON 数字形态矩阵、整数与 `Decimal` 的 JSONL 往返 333 条 **0 违例**。
- **CLI/docs**：README 库示例在真实 consumer 包里可编译运行、`decode→jsonl→encode`
  270/270 逐字节恒等、五条入口对坏布局给同一 `FieldOutOfBounds`、
  `parse_jsonl_rows` 与逐行 `parse_jsonl_row` 7/7 一致、`--record-length` 四分支、
  空数据与空 JSONL 的退出码、错误 offset 与行号对齐、level-77 不入记录。

---

## 8. 状态

`0.1.16` 已发布到 mooncakes.io（`0.1.15` 未单独发布，随本版一并发出）。
新增/修订文档：`CHANGELOG.md`（0.1.16 条目）、`API.md`（`occurs_min`、报告行数契约、
`--out` 边界、PIC 域、表格列宽）、`SCOPE.md`（版本锚点、`BLANK WHEN ZERO`、
`CR`/`DB`、定长兜底、`VALUE`、scale 域、变更记录）、`FIDELITY.md`（视图浮点旁路）、
`README.md`（工具链下限、四类子句/格式说明、两项精度域）。
