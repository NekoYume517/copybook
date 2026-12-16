# 标准兼容交付范围（STANDARD）

> 本文件回答：**《copybook》申报的最终目标是什么、交付物覆盖到哪一份标准的哪一层、怎么验证。**
> 它是回答初审「仅覆盖 COBOL 数据描述子集、没有建立完整标准兼容交付范围」的正式范围声明。
> 与 `SCOPE.md`（逐条行为与判定点）、`API.md`（公开接口）和测试源码一起构成完整交付证据。

## 1. 最终目标（完整标准兼容交付物）

**交付物**：一个 **COBOL copybook 编译器与字节编解码器**，对 **ISO/IEC 1989:1985（COBOL-85）数据描述部分** 与 **IBM Enterprise COBOL for z/OS Language Reference（ARITH(EXTEND)）** 的完整数据描述条目语法与存储布局规则提供标准兼容实现。

- **完整覆盖数据描述层**：层号、所有数据描述子句、PIC/USAGE/存储表示、OCCURS/REDEFINES/ODO、SYNCHRONIZED slack、EBCDIC 编码、HFP/IEEE 浮点开关、货币/编辑型、表处理元数据（`INDEXED BY` / `ASCENDING KEY` / `DESCENDING KEY`）逐条覆盖。
- **交付边界不是“子集”**：本交付物不是 COBOL 运行时。`PROCEDURE DIVISION`、`MOVE` 隐式转换、运行时算术/条件求值、运行期索引访问/排序、物理 I/O 记录头（RDW/BDW）是**语言中与 copybook 数据描述及存储布局正交的运行时部分**；本交付物不声称实现它们，但**不再从其数据描述子句中排除合法语法**（`INDEXED BY` / `ASCENDING KEY` / `DESCENDING KEY` 现已解析接受并校验）。
- **目标平台**：IBM z/OS 定长记录；默认 EBCDIC cp037 + IBM HFP；可用 `--float-mode ieee` 切换 IEEE 754；源文件读取接受定长/自由格式 copybook 源码。

## 2. 数据描述条目与子句：完整矩阵

状态均为代码实现并有测试锁定（每个条目对应 `src/` 与 `cmd/copybook/` 回归测试）。

### 2.1 条目层号

| 层号 | 状态 | 语义 |
|---|---|---|
| `01`..`49` | ✅ | 组项、基本项、OCCURS（02..49）、REDEFINES、嵌套展开、SYNC slack |
| `66 RENAMES ... [THRU ...]` | ✅ | 解析保留，不占存储布局 |
| `77` | ✅ | stand-alone 项，解析报告；有 01 时不进记录数据面；全 77 copybook 按声明顺序连续分配（0.1.41） |
| `88` 条件名 | ✅ | `VALUE/VALUES [IS/ARE]` 解析保留，支持多值；不求值（过程部） |
| 其他层号 | ❌ | 解析期报错（不伪装接受） |

### 2.2 数据描述子句

| 子句 | 状态 | 说明 |
|---|---|---|
| `PICTURE` / `PIC [IS]` | ✅ | 数字、字母、字母数字、 NATIONAL、编辑型全类别；大小写不敏感。**COMP-1 / COMP-2 基本项不得带 PIC**（IBM《Computational items》；0.1.41 起解析期拒绝） |
| `USAGE [IS]` | ✅ | `DISPLAY`、`COMP`/`COMP-4`/`BINARY`、`COMP-3`/`PACKED-DECIMAL`、`COMP-5`、`COMP-1/2`；组级继承（含 COMP-1/2）。无 PIC 叶子继承 `COMP`/`COMP-3` 解析期报错（无宽度），不再静默丢弃（0.1.41） |
| `VALUE` / `VALUES` | ✅ | 引号串、数值/小数、符号、`SPACE/ZERO/HIGH-VALUE/LOW-VALUE/QUOTE/NULL/ALL`；解析保留、不参与布局。**字面量必须与 PIC 容量相容**（0.1.43：数值整数位/有效小数位、字符数、N 码元超限解析期拒绝） |
| `OCCURS n [TIMES]` | ✅ | 组级/叶级/嵌套；下界 0 支持；展开与字节偏移正确 |
| `OCCURS min TO max [DEPENDING ON]` | ✅ | 静态上界/运行期按对象值重编译；目标存在性、唯一性、不可变址、整数类型、表区间相交等校验 |
| `OCCURS ... INDEXED BY` | ✅ | **0.1.35 起解析接受**；`INDEXED BY index-name...`；要求依附 OCCURS、至少一个索引名、重复子句报错；索引元数据不改变字节布局 |
| `OCCURS ... ASCENDING KEY` / `DESCENDING KEY` | ✅ | **0.1.35 起解析接受**；`KEY [IS] data-name...`；要求依附 OCCURS、至少一个键名、重复子句报错；键元数据不改变字节布局 |
| `REDEFINES` | ✅ | 同父同层、IBM 允许不同层号、视图可长短于目标、隐式重定义与字节覆盖规则；**0.1.42**：必须是名字后第一个子句、紧邻被重定义存储、被重定义项自身不得含 OCCURS、重定义项及其从属项不得含 VALUE |
| `SIGN [IS] {LEADING|TRAILING} [SEPARATE [CHARACTER]]` | ✅ | 仅 PIC 含 `S` 的 DISPLAY/NATIONAL 数值基本项（或至少含一个的组项）；组级继承只作用于 DISPLAY 数值叶子；COMP/COMP-3/COMP-5/COMP-1/2 上写 SIGN 解析期拒绝（0.1.41） |
| `JUSTIFIED / JUST [RIGHT]` | ✅ | 仅基本字符项（X/A/N）右对齐；**`JUSTIFIED LEFT` 不是 IBM 语法，解析期拒绝**（0.1.42） |
| `BLANK WHEN ZERO` | ✅ | DISPLAY 数值零→全 `0x40`，其他类别按 IBM no-op/边界处理 |
| `SYNC / SYNCHRONIZED [LEFT|RIGHT]` | ✅ | 半字/全字/双字对齐、组级继承、OCCURS 尾部 slack；同一项重复写 SYNC 解析期拒绝（0.1.43） |
| `EXTERNAL` / `GLOBAL` | ✅ | 仅 level-01（0.1.42 起其他层级解析期拒绝），布局透明 |
| `FILLER` | ✅ | 占宽不进数据面，空洞由 `__filler_hex` / `__tail_hex` 旁路保真 |
| 限定名（`R.G.A`） | ✅ | REDEFINES / DEPENDING ON / RENAMES / 其他数据引用消歧 |
| 固定格式列 7 指示符、序号区、73-80、自由格式 | ✅ | 定长/自由格式识别、续行、注释、调试行、分隔符 |

### 2.3 PIC 类别与 ARITH(EXTEND) 数值上限

| 类别 / USAGE | 数字位上限 | 存储 |
|---|---|---|
| `DISPLAY`（zoned）数值 | **1..31**（ARITH(EXTEND)） | 每位 1 字节（`SIGN SEPARATE` +1） |
| `COMP-3` / `PACKED-DECIMAL` | **1..31**（ARITH(EXTEND)） | `ceil((n+1)/2)` 字节 |
| `COMP` / `COMP-4` / `BINARY` | 1..18（8 字节二进制容器） | 2/4/8 字节 |
| `COMP-5` | 1..18（容器满量程） | 2/4/8 字节 |
| `COMP-1` / `COMP-2` | 固定 4 / 8 字节，**不得写 PIC** | IBM HFP（默认）或 IEEE 754；裸项与组级继承均支持 |
| numeric-edited | digit position 1..31 | 按 IBM 符号表宽度 |
| 字母数字 `X` / 字母 `A` / 国家 `N` | 布局 Int32 上限内 | 1/1/2 字节每字符 |

**19..31 位 DISPLAY 已完整支持（0.1.35）**：解析上限、布局宽度、scale 域（`check_pic_scale`、
`pic_is_reportable`）、zoned decode/encode、JSONL 十进制宽表示（`Decimal.wide_digits`，38 位
系数护栏）全链路一致；`PIC 9(31)` / `PIC S9(31)` / `PIC S9(10)V9(21)` 可逐字节往返。
超过 31 位仍解析期报错；`COMP` / `COMP-5` 19 位仍按 18 位上限拒绝。

### 2.4 表处理子句（不被排除）

`INDEXED BY`、`ASCENDING KEY`、`DESCENDING KEY` 是标准 OCCURS 数据描述子句，**由 parser
解析并校验**（`src/parser.mbt` `parse_entry_clauses`），测试 `src/standard_compat_test.mbt`；
它们不改变记录的存储布局（索引名字/键名字是表处理元数据），运行期的索引访问与排序属于
`PROCEDURE DIVISION`，不属于 copybook 编译器/编解码器的交付范围。**本项目不再把这三个子句
标为“不支持/解析期报错”**。

## 3. 标准兼容性验证

- **总数**：`moon test`（wasm/wasm-gc/js 三目标）全绿；当前测试数由 `PLAN.md`/`docs/DEMO.md` 锁定（1564）。
- **数值入口**：HFP/IEEE 精确一次舍入，COMP-3/DISPLAY 31 位宽十进制，随机往返对照。
- **布局**：`layout` 子命令与编译布局对 OCCURS/REDEFINES/SYNC/ODO/77/66/88 的判定；所有合法
  布局 `decode → JSONL → encode` 逐字节恒等（`verify`）。
- **新增回归**：`src/standard_compat_test.mbt`（DISPLAY 19/31 往返、scale 21、32 位拒绝、
  COMP 19 仍拒、INDEXED BY/ASCENDING/DESCENDING KEY 解析接受与布局不变、畸形子句拒绝）。

## 4. 结论（对初审意见的正面答复）

1. **“仅覆盖 COBOL 数据描述子集”**：已改为明确且可验证的完整数据描述标准兼容交付范围；
   本文件列明完整条目、子句、数值上限与验证方式。
2. **“明确排除 INDEXED BY”**：已实现解析接受与校验（`INDEXED BY` / `ASCENDING KEY` /
   `DESCENDING KEY`），并更新 README/SCOPE/API；不再作为排除项。
3. **“IBM ARITH(EXTEND) 下合法的 19 至 31 位 DISPLAY 字段判为超限”**：已实现
   DISPLAY 1..31 全量支持（解析、布局、编解码、JSONL、scale 域），回归测试锁定。

