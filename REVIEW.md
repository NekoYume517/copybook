# REVIEW — 2026-12-13（第十四轮评审）

> 评审对象：`NekoYume517/copybook` `0.1.16`（review 前）。
> 方式：**六个面并行侦察**（lexer/parser、layout+output、decode/encode/hfp、jsonl 旁路、
> CLI、文档契约），每面在**独立克隆**里从零读代码、先跑出可复现样例再判真假；
> 主评审再在主仓逐条复验，只留能复现的；然后四个文件域并行修（文件域不相交），
> 文档单独收口。结论：侦察 **24 条候选**，复验后 **21 条修掉**（18 条代码 +
> 3 条文档撒谎）外加 4 条契约对齐，**4 条记录不改**（§6）。测试 1095 → 1187，
> 版本推进到 `0.1.17`。

---

## 1. 这一轮的形状：报告的自证一致性

前十三轮修的多是「某个值算错」。这一轮最集中的一类不一样：**报告自己没有矛盾，
但它和自己的另一行矛盾**。

| 位置 | 一行说 | 同一份报告的另一行说 |
|---|---|---|
| SYNC 逐行标注 | `C@4 … (already aligned at offset 4: no slack bytes needed)` | `HOLES: 1 segment(s), 1 byte(s)` —— 那 1 字节就是 SYNC 插的 slack |
| SYNC 逐行标注（组级 OCCURS） | `B(1)@2 … already aligned` | 同一张表的 `B(2)@6 … slack bytes precede this item`，而全表**零个洞** |
| SYNC 汇总 | `NOTE: 1 field(s) declare SYNC` | 同报告 3 行 SYNC 标注 + `HOLES: 3 segment(s), 3 byte(s)` |
| 表格列宽 | 表头与分隔线 7 列 | 数据行 8 列（`🚀` 记成 1 列） |
| TYPE 列 | NAME 从第 42 列 | 长 TYPE 那行 NAME 从第 61 列 |
| `layout` 行数契约 | 契约表算出 10 行 | 实测 11 行（组级 SYNC 空声明那一行没进契约） |

这一类的共同点是：**任何一个量都有两个来源，而没有任何测试同时对拍这两个来源**。
修法因此都不是「把某个数字改对」，而是把判据收到一处：SYNC 标注改成「起点前一字节
是否被**非视图**字段覆盖」（与 `HOLES` 的算法同源 —— 视图不分配存储），
`affected_leaves` 改成扫**摊平后的叶子**（正是被逐行标注的那些行），表格列宽取
`max(16, 最长 TYPE 串)`，非 BMP 字符按 East_Asian_Width 记 2 列。

第二个形状是 **`--out` 撞输入的第四次**。0.1.13 立判据、0.1.14 补大小写、
0.1.16 补中段 `.` 与相对/绝对，这一轮补的是 Win32 语法层：分量尾随点、尾随空格、
`\\?\` 前缀、盘符相对。四轮各自只补了「当时想到的那一种拼写」。这一轮把身份归一
放到 `path_segments`（每个分量 rtrim）与 `strip_win32_prefix`，并让**判不出身份**
的情况直接拒绝写 —— 与 0.1.16 把 usage/白名单同源生成是同一个思路：让「下次再漏一种
拼写」变成结构上更难，而不是再赌枚举完整。

第三个形状是 **「非零值塌成 0」在两条路上各写一遍**：JSONL 字面量 `1e-400` 与库层
`Decimal::from_parts(1, 309)`。前者旧实现 `exit 0` 写 `00 00 00 00`，后者把**可表示的**
denormal `10^-309` 写成 `+0`。0.1.16 修的是同一族的第三例（`>38` 位定点字面量经
`Double` 舍入）。这一轮把判据收成一句：**非零值落到 0 / ±Inf 一律报错**，
并把 `Decimal` 的 `scale > 308` 短路换成 300 一档的分块缩放（`|scale| <= 308` 的
舍入一位不变，`309` 落成真 denormal）。

---

## 2. 这一轮修了什么（18 条代码缺陷）

按「错得多贵」排序。

### 2.1 一条丢文件、两条静默错值（全部 `exit 0`、零提示）

| # | 形态 | 后果 |
|---|---|---|
| 1 | `--out "rows.jsonl "` / `rows.jsonl.` / `\\?\…` | 与 `--json` 同一文件，上游唯一的 JSONL 被原地覆盖成二进制（21 → 4 字节） |
| 2 | `{"R.F1":1e-400}`（含 `1e-324` / `1e-325` / 330 位小数） | 非零值写成 `00 00 00 00`，`stderr` 空；同一个 `1e-309` 却正确报下溢 |
| 3 | `Decimal::from_parts(1, 309)` | 可表示的 denormal `10^-309` 塌成 `+0`；`scale < -308` 静默写 `+Inf` |

### 2.2 四条「声明被静默吞掉、字节因此错位」

- `JUSTIFIED RIGHT` 后接 `JUSTIFIED LEFT`：后者覆盖，落成左对齐，与**完全不写子句**
  逐字节相同。0.1.10 已为六种子句立过「重复即拒」的判据，`JUSTIFIED` 漏在外面。
- `BLANK.` / `BLANK WHEN.`：被当成完整的 `BLANK WHEN ZERO`，零值落盘从 `F0F0F0`
  静默变成全空格 —— 方向与 0.1.16 修的「字符项上 BWZ 永不生效」正好相反
  （那次是接受一个不生效的声明，这次是让没写全的声明生效）。
- `PIC Z(3) COMP-3`：numeric-edited 项的 USAGE 被忽略，宽度按文本算，**报告 TYPE 列
  却印 `COMP-3`**。同一判据在字符类 PIC 上已经生效（`PIC X(2) COMP-3` 被拒），
  `Edited` 落进了 `_ => ()`。
- `PIC A(2)P(3)` / `PIC X(3)V` / `PIC SX(2)`：`S`/`V`/`P` 被当空气，字段变窄、
  其后每个字段偏移整体前移，`verify` 用同一份错布局照旧报 `byte-identical` ——
  与 0.1.16 修的 `PIC 9(5)CRCR` 同形状。

### 2.3 一条「承诺与实现相反」

`OCCURS … DEPENDING ON CNTT`（目标名拼错）：解析期接受，`layout` 按上界展开并印
`NOTE: … decode / encode / render_jsonl re-derive the actual element count`，
而 `decode`/`encode` 一条都处理不了，报的是 `invalid numeric at offset 0`——
偏移 0 上是一个完全合法的 `PIC 9(1)`。三处互相矛盾（解析接受 / 报告承诺 / 编解码失败），
且错误类别与偏移都指错地方。现在解析期点名缺失目标，并附最接近的可用名字。

### 2.4 三条合法输入被拒

- 自由格式行首的负数 `VALUE`：`VALUE` 换行 `-5.` 被判成「续行符用在列 7 以外」，
  而同一个 `-5` 写同行、写 `+5`、写成定长格式全通过 —— 词法器自己在行中任意位置
  都按字面量读同一个 `-`。
- `--help` 只在第一个 token 生效：`layout --copybook r.cpy --help` 报
  `unknown option`，而 `layout --help --copybook=r.cpy` 又静默忽略后面的选项。
  `API.md` 的表述本来没有位置限定。
- `PIC X(45)` 收到 41 位 JSON 数字被拒，理由是「`Decimal` 装不下 38 位」——
  该字段走纯文本路径、从不涉及 `Decimal`；同一串加引号就能过。

### 2.5 五条报告撒谎

§1 的六行里，`HOLES` 那两条（逐行标注）、汇总计数、TYPE 列宽、非 BMP 列宽，
外加一条：三处解析期错误的列号被硬写成 1（缩进的 copybook 报 `2:1`、`1:1`，
而项目在第 5 列；同一函数里其它错误都取 token 自己的行列）。

---

## 3. 四条文档契约对齐（外加三条撒谎）

| 文档 | 漂移 | 处理 |
|---|---|---|
| `FIDELITY.md` §4 | 默认写法表把**有符号** zoned 正号写成 `0xF`（实现 `0xC`，IBM 题解 `PIC S9999 DISPLAY` +1234 = `F1 F2 F3 C4` 也是 `0xC`），而它自称「有测试锁定」—— 那条测试只测 packed | 表改 `0xC`；测试补上 zoned 三档（有符号正/负、无符号正），让「有测试锁定」这句话成立 |
| `docs/implementation.md` §1 | `SIGN … SEPARATE` 写成「任意 PIC +1」；实际只有 zoned 数值项 +1，COMP 族 +0 | 限定到 zoned，并写明 COMP 族忽略该子句 |
| `README.md` | 把 `0.1.16` 那次修复记作「第十三轮」，其余四份文档与 `git log` 都是第十二轮 | 改成第十二轮 |
| `API.md` | `decode --format` 的默认值从未写出（实测 `jsonl`）；`--float-mode` 接受六种拼写而 usage/报错只写两种；wasm-gc 的 Advisory 说「一律丢弃」而实际只有 stdout 是机读正文时丢；行数契约没给组级 SYNC 空声明那一行留位置 | 全部补齐并逐条用 CLI 对拍 |

三条「读者会据此做错判断」的是前三条：`FIDELITY` 那行会让人把有符号 zoned 正数写成
无符号形态；`implementation` 那张表会让人给 `S9(4) COMP SIGN IS SEPARATE` 记成 3 字节，
其后每个字段偏移整体后移 1；README 的轮次号会让 `0.1.16` 的修复找不到出处。

---

## 4. 方法论上的两点

1. **六面并行 + 独立克隆**：每面不许看到别人的结论，于是**同一条链路的两端**被同时
   看见（逐行标注 vs `HOLES`、汇总计数 vs 标注行数、报告面 TYPE 列 vs 数据面宽度、
   `--out` 判据 vs 真正写盘的那个路径）。串行评审的盲区正是「上一轮修了一半，
   下一轮只看修过的那一半」。
2. **每条候选都要主评审复验**：24 条候选里，`--out D:rows.jsonl` 这一条在复验时被
   降级 —— 实测它写的是 CWD 下一个字面文件名、并没有覆盖输入，于是只保留
   「尾随点/尾随空格/`\\?\` 前缀」三条真覆盖，盘符相对则改成「判不出身份就拒绝写」。
   「看起来可疑」不等于缺陷。

---

## 5. 回归

| 门 | 结果 |
|---|---|
| `moon test`（默认 wasm） | 1187 / 1187 |
| `moon test --target wasm-gc` | 1187 / 1187 |
| `moon test --target js` | 1187 / 1187 |
| `moon check`（wasm / wasm-gc / js） | 0 错误 |
| `moon fmt --check` | 干净 |
| `moon build --target wasm` | 通过 |
| `moon info` 接口快照 | 无变化（本轮没有加/改公开类型与函数） |

新增 92 条测试，每条都实测过「改回旧行为即变红」（个别是对照条）：

| 文件 | 条数 | 锁什么 |
|---|---|---|
| `src/review14_parser_clause_test.mbt` | 18 | 重复 JUSTIFIED / BWZ、残缺 BLANK、编辑型 + 数值 USAGE、A/X/N 上的 S/V/P |
| `src/review14_parser_odo_test.mbt` | 5 | `DEPENDING ON` 目标必须存在、最接近名字提示、合法 ODO 不误伤 |
| `src/review14_parser_negative_value_test.mbt` | 4 | 自由格式行首 `-5.` / `+5.` 通过，`- 5.` 仍拒 |
| `src/review14_parser_column_test.mbt` | 6 | 三处错误的行列取 token 自己的列 |
| `src/review14_layout_test.mbt` | 10 | SYNC 标注 ⇔ `HOLES` 同源、`affected_leaves` 按展开叶子、TYPE 列宽、非 BMP 列宽、doc anchor |
| `src/review14_table_width_wbtest.mbt` | 5 | 非 BMP 宽字符 = 2 列、按码点算宽度、三行列数相等 |
| `src/review14_c1_float_literal_collapse_test.mbt` | 7 | 非零字面量塌成 0 一律拒（hfp/ieee × COMP-1/COMP-2） |
| `src/review14_c2_sign_nibble_b_test.mbt` | 8 | B/D 同为负号、无符号六格、B 写回 `F0 F0 B0` |
| `src/review14_c3_decimal_literal_domain_test.mbt` | 5 | 38 位守卫只作用于定点字段，字符类原样落盘 |
| `src/review14_c4_float_hex_invalid_cell_test.mbt` | 5 | 非法单元格不被旁路键放过；null/缺键仍物化 |
| `src/decimal_float_scale_test.mbt`（改写） | +1 | 309 落成真 denormal；超值域报错；零系数不产生 NaN |
| `cmd/copybook/review14_out_path_win32_wbtest.mbt` | 8 | 尾随点/空格、`\\?\`、盘符相对、`..` 折叠、正常写入不误拦 |
| `cmd/copybook/review14_help_position_wbtest.mbt` | 6 | `--help` 在键位生效、值位与 `--` 之后仍错 |
| `cmd/copybook/review14_float_mode_contract_wbtest.mbt` | 4 | usage / 报错 / 实际接受同源，六个别名语义正确 |

`src/decimal_float_scale_test.mbt` 里被改写的那条测试值得单独记一句：它原来断言
`Decimal(1, 309)` 编成 `+0`、`Decimal(1, -309)` 编成 `+Inf`，理由是「`pow10(309)` 已溢出，
所以短路」—— 那是**实现理由**，不是语义裁定，而它锁住的正是错值（`10^-309` 在
binary64 里可表示）。改写的版本断言「309 必须非零且量级正确」「超值域必须报错」，
`|scale| <= 308` 的逐位结果一字未动。

---

## 6. 记录、不改（四条）

1. **重复 JSON 键 last-wins**：`{"__nibbles":{坏},"__nibbles":{}}` 后一份覆盖前一份、
   `exit 0`。`core/json` 不报告重复键，要拒绝得自写键扫描；边界已写进 `API.md` §6。
2. **组级 `OCCURS` 里的 FILLER** 在 `affected_leaves` 里只计一次（`all_fields` 对组级
   `OCCURS` 不展开）。FILLER 从不被逐行标注，不产生新的报告矛盾；要彻底一致需把
   FILLER 也按元素展开登记，属于布局层登记口径的改动。
3. **`SIGN` 的裸 `SEPARATE` / 裸 `LEADING`**：`SIGN SEPARATE LEADING` 被拒而
   `SIGN SEPARATE` 被接受。仓库内没有 IBM 的 `SIGN` 子句语法图，无法裁决「`SIGN`
   本身是否必需词」。
4. **`OCCURS 1 TO 5 TIMES`（不写 `DEPENDING ON`）**按定长上界展开：IBM 的变长表格式
   里 `TO` 与 `DEPENDING ON` 成对，GnuCOBOL 则接受定长上界，两种读法都能自圆其说。

---

## 7. 覆盖面（说清「没找到」才可信）

六个面系统扫过、**判定不是缺陷**的形态（避免下一轮重复劳动）：

- **parser/lexer**：`PIC` 的 `V`/`P`/`S` 边界、18 与 31 位分界、`A`/`X`/`9` 组合、
  `N` 与 `X` 混用、`OCCURS 0 TO n`、上下界倒置、`SIGN` 三种语序 + `SEPARATE`、
  `JUSTIFIED` 缺省与非法类别、CRLF/裸 CR/BOM/tab/无末尾句点/一行两语句、
  空文件与纯注释文件、列 7 的 `*`/`-`/`D`、列 73-80 标识区、续行拼字面量、
  `OCCURS_EXPANSION_LIMIT`、66/88 不产字段。
- **layout/output**：400 例随机 copybook 的五条几何不变量 0 违例；README 的 SYNC 例题
  `A@0/B@2/C@4/len5`；组级 `OCCURS` 尾部 slack；多 `01` 取 max；40KB 记录；
  `compile_layout` 幂等；hole 合并；`find()` 行为。
- **codec**：HFP 与 IEEE 各 3000 条随机记录往返、cp037 全 256 项、34 条
  `COMP`/`COMP-5` 边界矩阵、31 位 `COMP-3`、带回绕的 scale/`P` 缩放、
  `NATIONAL` 代理对与容量、负零矩阵、`BLANK WHEN ZERO` 三种零形态。
- **jsonl 旁路**：`parse_jsonl_row` 与 `parse_jsonl_rows` 7/7 一致；四类旁路键的
  几何/长度/严格性对拍；`__tail_gap` 的「比当前空洞短」容忍（已声明）。
- **CLI**：五条入口对坏布局给同一 `FieldOutOfBounds`；`--record-length` 四分支；
  空数据与空 JSONL 的退出码；错误 offset 与行号对齐；wasm-gc 的 stdout/stderr 分流。
- **docs**：112 个可判定断言逐条转成命令（含 README 示例、`examples/*` 的输出逐字符、
  字节宽度表的每一格、`--out` 五种已覆盖拼写、wasm-gc 三行表）。

---

## 8. 状态

`0.1.17` 已发布到 mooncakes.io。文档同步：`CHANGELOG.md`（0.1.17 条目）、
`API.md`（解析期新增拒绝、`Decimal` 的 scale 域、符号半字节合法集、`__float_hex` 三档、
38 位守卫作用面、SYNC 标注判据与计数口径、TYPE 列宽、行数契约、`--out` 的 Win32 归一、
帮助词位置、`--float-mode` 六拼写、`--format` 默认值、wasm-gc 诊断落点）、
`FIDELITY.md`（默认写法表、`Decimal` 的 scale 档）、`SCOPE.md`（版本锚点、新增拒绝项）、
`README.md`（版本、轮次号、支持子集、`--out` 注）、`docs/implementation.md`
（`SIGN … SEPARATE` 的字节数行）、`INVARIANTS.md`（新增 P-8）、`PLAN.md` 与
`docs/DEMO.md`（测试条数 1187）。
