# copybook

**COBOL copybook 编译器：把大型机定长记录解码成类型化数据。**

[![MoonBit](https://img.shields.io/badge/MoonBit-1.0.0--rc1*-blueviolet)](https://www.moonbitlang.com/)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

---

## 为什么

每天仍有海量业务数据以 **EBCDIC 定长记录 + COBOL copybook** 的形式在主機之间流转：银行日终对账、保险保单批处理、社保与税务申报、航空订票（SABRE 系）、医院 HIS 系统。

这些文件的 schema 不是 JSON Schema，而是一份 `PIC` 子句组成的 copybook：

```cobol
01  CUSTOMER-RECORD.
    05  CUST-ID        PIC 9(8).
    05  CUST-NAME      PIC X(30).
    05  BALANCE        PIC S9(7)V99 COMP-3.
    05  OPEN-DATE      PIC 9(8).
```

`S9(7)V99 COMP-3` 的意思是：**带符号、7 位整数 + 2 位小数、打包十进制，占 5 个字节**。金额绝不用浮点——这就是它能几十年不出分毫误差的原因。

现有处理方式要么是商业软件（IBM InfoSphere、Syncsort、Precisely），要么是大量手写 `struct.unpack` 脚本，后者经常在以下地方出错：zoned decimal 的末位符号覆盖、`COMP-3` 的半字节对齐、`OCCURS` 展开、`REDEFINES` 联合体、层级号决定的隐式填充。

`copybook` 把这件事做成一个**可测试、可复现**的编译器：解析 copybook → 计算精确字节布局 → 双向编解码。

## 安装与运行

**作为库依赖**（已发布到 [mooncakes.io](https://mooncakes.io/docs/NekoYume517/copybook)，当前版本 `0.1.41`）：

```bash
moon add NekoYume517/copybook
```

`import` 那一行是 **`moon.pkg` 的内容**（别名不随包走，消费者要自己起）：
把它写进 `.mbt` 里编译不过 —— 第十轮评审实测过，旧版本文档把两段混在同一个
代码块里，逐字复制是跑不通的。

```moonbit
// moon.pkg
import { "NekoYume517/copybook/src" @copybook }
```

```moonbit
// 解析 copybook → 编译布局 → 解码 EBCDIC 记录
fn main {
  let specs = @copybook.parse_copybook(cpy_text)
  let layout = @copybook.compile_layout(specs)
  let row = @copybook.decode_record(layout, record_bytes)
  println(row)
}
```

> `parse_copybook` / `compile_layout` / `decode_record` 的错误面是 `Result` 与
> `raise ParseError`（见 [API.md](API.md)）；`compile_layout` 在 `fn main` 里
> 可以直接传播（上面那段就是这么用的，实测可编译）。

**作为命令行工具**（源码运行，需要 MoonBit 工具链：https://www.moonbitlang.com/download ）：

```bash
moon check
moon test
moon run cmd/copybook -- layout --copybook examples/customer.cpy

# 同一个 CLI 也能跑在 js 后端上（CI 会跑；用于确认纯计算部分不依赖 wasm）
moon run --target js cmd/copybook -- layout --copybook examples/customer.cpy
```

**工具链：MoonBit 1.0（`moon 0.1.20261126` / `moonc v1.0.0-rc1`）**，`moon.mod` 里
`preferred_target = "wasm"`。CI 取 CDN 的 `latest`，然后硬校验 `moon` 不低于
`0.1.20261126`（与 `.github/workflows/ci.yml` 的 `MOONBIT_MIN_VERSION` 同一个数，
第十二轮把 README 里漂成 `20261124` 的那一处对齐回来了）、`moonc` 不低于
`v1.0.0-rc1`：CDN 只发布 `latest`（带日期的版本 403），
能钉住的是**语法级别**而不是某个字节版本，所以约束写成「不得更旧」。
2026-11-30 完成工具链 1.0 迁移实测；本仓在
`moonc v1.0.0-rc1` 上的四门（check / fmt --check / test --release / build）与
`wasm`、`wasm-gc`、`js` 三个后端的测试都是全绿，**没有需要改源码的语法断裂**。

## 用法

```bash
# 看字节布局（最容易出错的地方，先看这个）
copybook layout --copybook examples/customer.cpy

# 解码成 JSONL（--format 的默认值就是 jsonl，写不写等价）
copybook decode --copybook examples/customer.cpy --data examples/customer.dat --format jsonl

# 解码成定宽文本表格
copybook decode --copybook examples/customer.cpy --data examples/customer.dat --format table

# 自检：解码再编码，逐字节比对（纯内存路径）
copybook verify --copybook examples/customer.cpy --data examples/customer.dat

# 完整的「解码 → 编辑 → 编码」工作流（经过 JSON 文本）
copybook decode --copybook examples/customer.cpy --data examples/customer.dat --format jsonl > out.jsonl
copybook encode --copybook examples/customer.cpy --json out.jsonl --out roundtrip.dat
# roundtrip.dat 与 examples/customer.dat 逐字节相同

# 数据源是 GnuCOBOL / Micro Focus 时，浮点要显式声明为 IEEE 754
copybook decode --copybook app.cpy --data app.dat --float-mode ieee
```

> `verify` 走的是内存内 decode→encode，不经过 JSON。要验证「导出成 JSON 再导回」
> 这条真实工作流，用上面最后两条命令，然后比较文件。这两条路径不同，都测过。

> `encode --out` **不许指向输入文件**：`--out out.jsonl --json out.jsonl` 是用法
> 错误（exit 2），一个字节都不写。这不是洁癖 —— 旧实现 exit 0 并把那份 JSONL
> 原地覆盖成定长记录流，而它通常是上游唯一的产物（`0.1.13` 修）。判定是词法的，
> 0.1.17 起连 Win32 的尾随空格 / 尾随点 / `\\?\` 前缀与「盘符相对路径跨盘」都算
> （明细见 [API.md](API.md) 第 7 节）。0.1.18 再补一层**内容同一性**：`--out`
> 已存在、且内容与 `--json` / `--copybook` 逐字节相同也拒写（exit 2）—— 8.3 短名
> `ROWS_F~1.JSO`、硬链接、符号链接这些别名，任何路径拼写比较都看不出来。

> 注意 `decode --format jsonl` 把定点小数写成 JSON 数字，并**保留 PIC 声明的
> scale**：`PIC S9(7)V99` 的 5 分导出成 `5.00`（不是 `5`，也不是 `0.05`）。
> 手写 JSON 里 `5` 这种没有 scale 的数字，编码器按字段声明的 scale 对齐
> （`PIC S9(7)V99` → 2 位小数），所以 `5` 仍被正确写成 `500` 分。
> 这一点有专门的回归测试（`src/json_roundtrip_test.mbt`）。

`layout` 输出：

```
RECORD: CUSTOMER-RECORD                          LENGTH: 54 bytes

OFFSET  LENGTH  OCCURS  TYPE              NAME
     0       8       1  9(8) DISPLAY      CUSTOMER-RECORD.CUST-ID
     8      30       1  X(30) DISPLAY     CUSTOMER-RECORD.CUST-NAME
    38       5       1  S9(7)V99 COMP-3   CUSTOMER-RECORD.BALANCE
    43       8       1  9(8) DISPLAY      CUSTOMER-RECORD.OPEN-DATE
    51       1       1  X(1) DISPLAY      CUSTOMER-RECORD.FLAGS.ACTIVE
    52       2       1  9(2) DISPLAY      CUSTOMER-RECORD.FLAGS.TIER
```

## 目标标准与兼容范围

这一节回答「你实现的到底是哪个 COBOL」——**去掉这一段，任何字节级声明都站不住**。
**逐条矩阵（层号 / 子句 / PIC / USAGE / 数值取值范围 / 拒收面）见 [SCOPE.md](SCOPE.md)；
本节的表格是它的摘要，两者不一致时以 `SCOPE.md` 与代码为准（有测试锁定）。**

### 目标平台

本项目的首要目标是** IBM 大型机（z/OS）落地的定长记录**。这决定了下面每个默认值：

| 维度 | 本项目采用 | 依据 |
|---|---|---|
| 字符编码 | **EBCDIC cp037**（US/Canada） | 主機记录的实际编码；ASCII 不是候选 |
| 记录形态 | **定长**，无 RDW/BDW，记录间无填充 | 主机批量文件的标准形态 |
| 数值表示 | zoned decimal / **COMP-3 打包十进制** / COMP 二进制补码 | COBOL 主机端标准数值格式 |
| **浮点表示** | **IBM HFP 十六进制浮点**（base-16 指数） | z/OS 的 `COMP-1` / `COMP-2` 原生格式 |
| 语言标准 | **完整数据描述标准**：ISO/IEC 1989（COBOL-85）数据描述部分 + IBM Enterprise COBOL for z/OS 扩展（ARITH(EXTEND)）；不是方言子集 | 见 [STANDARD.md](STANDARD.md) 与下方「支持的数据描述标准」 |

### 语言标准

- **数据描述标准**：ISO/IEC 1989:1985（COBOL-85）数据描述部分的全部条目与存储布局子句（含 `OCCURS ... INDEXED BY` / `ASCENDING KEY` / `DESCENDING KEY` 表处理元数据）
- **扩展与数值上限**：IBM Enterprise COBOL for z/OS Language Reference 的 `PICTURE` / `USAGE` /
  `Computational items` / `Slack bytes within records` 各节，算术口径取 **ARITH(EXTEND)**
  （`DISPLAY`（zoned）、`PACKED-DECIMAL` / `COMP-3` 与 numeric-edited 的数字位 1..31 位；
  `COMP` / `COMP-4` / `BINARY` / `COMP-5` 仍是 1..18 位）
- **交付边界**：本项目的交付物是**标准兼容的 copybook 编译器与字节编解码器**。过程部（`PROCEDURE DIVISION`）语义、`MOVE` 的隐式转换规则、运行时算术、表索引/排序的运行期操作——这些不属于 copybook 数据描述与存储布局，不在本交付物范围内。完整兼容矩阵见 [STANDARD.md](STANDARD.md)。

### 浮点：两种互不兼容的表示

这是本项目最容易出错、也最需要显式声明的一点。**同一个数值 `1.5`，在不同 COBOL 实现的 `COMP-1` 里字节完全不同**：

| 实现 | `COMP-1` 存 1.5 的字节 | 格式 | 指数 |
|---|---|---|---|
| **IBM z/OS 主机** | `41 18 00 00` | **HFP**（十六进制浮点） | base-16，excess-64 |
| GnuCOBOL / Micro Focus / x86 | `3F C0 00 00` | IEEE 754 binary32 | base-2，excess-127 |

两者的差异不是"精度不同"，而是**格式不同**：

| 属性 | IBM HFP | IEEE 754 |
|---|---|---|
| 指数基数 | **16** | 2 |
| 指数偏置 | 64（7 位） | 127 / 1023（8 / 11 位） |
| `COMP-1` 尾数 | 24 位（6 个十六进制数字） | 24 位（隐含前导 1） |
| `COMP-2` 尾数 | 56 位（14 个十六进制数字） | 53 位（隐含前导 1） |
| NaN / ±Infinity | **没有** | 有 |
| 渐进下溢 | **没有**（新值编码下限 2^-260；原始数据可含未规格化尾数（COMP-1 最低 2^-280、COMP-2 最低 2^-312），decode 接受并原样写回） | 有非规格化数 |
| ±0 | 尾数为 0，符号位保留 | 有专门的 ±0 编码 |

**因此本项目要求显式声明浮点表示，不提供"猜"的模式：**

```bash
# 默认：IBM 主机 HFP（本项目目标平台）
copybook decode --copybook app.cpy --data app.dat

# GnuCOBOL / Micro Focus 产生的数据：显式指定 IEEE 754
copybook decode --copybook app.cpy --data app.dat --float-mode ieee
```

`--float-mode` 的取值是**两种语义、各三种拼写**（`layout` / `decode` / `encode` /
`verify` 四个子命令同一张表，usage 与报错文案都由它派生）：`hfp` / `ibm` / `hex`
都是 IBM HFP（默认 `hfp`），`ieee` / `ieee754` / `binary` 都是 IEEE 754。

选错的后果是**数值完全错误但不会报错**——`41 18 00 00` 按 IEEE 读出来是 9.5。这是把 HFP 的 `41 18 00 00` 当成 IEEE 754 解释后的结果；反过来把 IEEE 的 `3F C0 00 00` 当成 HFP 解释，也会得到无意义的值。所以 `layout` / `decode` / `encode` / `verify` 四个子命令都接受 `--float-mode`，且默认值写死为 `hfp`（有回归测试锁定，不允许悄悄改回 IEEE）。**含 `OCCURS DEPENDING ON` 的布局在运行期重新编译时也保留这个模式**（2026-12-14 修复）：旧实现的重编译固定回 HFP，于是含 ODO 的 copybook 上 `--float-mode ieee` 完全失效（`verify` 还报 byte-identical）。

浮点字节保真：`COMP-2` 的 56 位尾数比 `Double` 多 3 位，`Double` 存不下低 3 位非零的值。本项目**不因此放弃字节保真**——decode 对这类值产出带原始字节的 `FloatRaw`，encode 原样写回，JSONL 用保留键 `__float_hex` 携带；因此 `decode → JSONL → encode` 仍然逐字节恒等（详见 [FIDELITY.md](FIDELITY.md) 第 5.1 节）。`.f` 字段里的数值本身是近似值，精确值以 `__float_hex` 为准。**未规格化尾数**（IBM 允许的合法存储形态；COMP-1 最低 2^-280、COMP-2 最低 2^-312）也走同一条旁路：decode 接受，encode 原样写回。

**非零浮点字面量塌成 0 一律报错**（0.1.17，第十四轮评审）。`1e-400` 这类字面量在
两种格式下都会舍入成 0：旧实现 `exit 0` 并写出 `00 00 00 00`，把一个非零的数
静默换成 0。现在两侧都在编码前拦下并点名下溢边界：

```text
$ copybook encode --copybook app.cpy --json rows.jsonl --out out.dat      # {"R.F1":1e-400}
encode: invalid numeric at offset 0: value is smaller than the smallest IBM HFP magnitude (2^-260): the literal is nonzero but rounds to zero before IBM HFP encoding   # exit 1
```

`--float-mode ieee` 上文案按字段宽度分两档：`COMP-1` 是 `...smallest IEEE binary32 magnitude (2^-149)...`、`COMP-2` 是 `...smallest IEEE binary64 magnitude (2^-1074)...`。
判据同样覆盖库层的 `Decimal`：`Decimal::from_parts(coef, scale, neg)` 转
COMP-1 / COMP-2 时走规范十进制文本做一次最近偶数舍入（第五轮评审；不再用
`pow10` 循环累乘）。IEEE binary64 用 `@string.parse_double`；**IEEE binary32 与
HFP short/long 目标精度低于 binary64，第十八轮起直接从十进制有理数用 BigInt
做一次正确舍入**，避免先经 binary64 的二次舍入（`src/float_exact.mbt`）；文本先去掉
尾随零规范化，有效数字超过 **10000 位**时显式报错（`decimal literal has N significant
digits; exact float conversion supports at most 10000 digits`），不静默回退 binary64。
`|scale| <= 308` 按 IEEE 正确舍入取值，`scale = 309`
落成 binary64 的**真 denormal**（10^-309 本来就是可表示的数，旧实现按
`scale > 308` 短路成 +0），`|scale|` 超出 binary64 值域（如 `2000000000`、`-309`）
报错，不再静默写 0 / `+Inf`。
`Decimal::from_parts(1, 23)` 的 IEEE COMP-2 是 `3b282db34012b251`，与 JSONL
文本 `1e-23` 同字节；`1e-308` → `000730d67819e8d2`、`1e308` → `7fe1ccf385ebc8a0`。
CLI 侧同一路径可见：`--float-mode ieee` 下 `{"R.D":1e-309}` 落成
`00 00 B8 15 72 68 FD AF`（非零 denormal），`1e-400` 报错。
回归：`src/decimal_float_scale_test.mbt`、`src/review14_c1_float_literal_collapse_test.mbt`、`src/review17_n1_decimal_float_test.mbt`。

### 兼容范围速查

| 数据来源 | 能否用本项目 | 需要的选项 |
|---|---|---|
| IBM z/OS 批量导出（EBCDIC + COMP-3 + HFP） | ✅ 完整支持 | 默认 |
| 同上但含 IEEE 浮点字段（`ARITH(IEEE)` 编译） | ⚠️ 浮点需声明 | `--float-mode ieee` |
| GnuCOBOL 生成的测试数据 | ⚠️ 浮点需声明 | `--float-mode ieee` |
| Micro Focus 生成的数据 | ⚠️ 浮点需声明 | `--float-mode ieee` |
| ASCII 编码的 COBOL 文件 | ❌ 不支持 | 本项目只解 EBCDIC |
| 变长记录（RDW/BDW 头） | ❌ 不支持 | 需先剥离头部再喂进来 |
| 多个 `01` 层级混排的记录型态 | ✅ IBM 隐式重定义 | 所有 `01` 从同一存储起点开始，记录长度取 max（见「已声明的简化」） |



### 支持的数据描述标准与子句

交付范围是**完整的数据描述标准兼容**，而不是“只覆盖某个子集”：ISO/IEC 1989:1985
数据描述条目语法与 IBM Enterprise COBOL for z/OS（ARITH(EXTEND)）的存储布局规则
逐项覆盖，完整矩阵与判定点见 [STANDARD.md](STANDARD.md)。过程部/运行时索引操作不属于
copybook 数据描述与字节布局，不伪装成已实现。

| 特性 | 状态 |
|---|---|
| `PIC 9(n)` 数字（zoned decimal） | ✅ **1..31 位**（ARITH(EXTEND)，19..31 位值用宽十进制精确往返）；`S9(n)` 带符号同 |
| `PIC X(n)` / `A(n)` 字符 | ✅ |
| `PIC N(n)` 国家字符 | ✅ UTF-16BE；**n 是 UTF-16 码元数**（不是字符数），空位补 U+0020 |
| `PIC S9(n)V9(m)` 隐含小数 | ✅ |
| 编辑型 PIC（`ZZ9.99` / `$9,999.99` / `9(5)CR`） | ✅ DISPLAY 文本往返；宽度 = 字符位置数（**V / P / S 不占存储**；插入字符 `$ , . + - / B 0 *` 各占 1 位，`CR` / `DB` **各占 2 位** —— IBM PICTURE 符号表，故 `9(5)CR` = 7 字节）；数字位上限 31（ARITH(EXTEND)），超限（如 `PIC 9(40).99`）解析期报错；**`CR`/`DB` 各只能一次且必须在模式串最右端**（`9(5)CRCR`、`9(3)BD` 解析期拒绝，0.1.16） |
| `COMP` / `COMP-4` 二进制 | ✅ |
| `COMP-5` / `COMPUTATIONAL-5` | ✅ 容器满量程：2/4 字节完整，**8 字节有符号 −2^63..2^63−1、无符号 0..2^64−1**（`PIC 9(18) COMP-5` 喂 `FF FF FF FF FF FF FF FF` 解出 `18446744073709551615`） |
| `COMP-3` 打包十进制 | ✅ **1..31 位全量**：`PIC S9(31) COMP-3`（16 字节）的 20..31 位值精确解出，不再受 `Int64` 容量限制（见下方「数值精度模型」） |
| `COMP-1` / `COMP-2` 浮点 | ✅ 默认 IBM HFP；`--float-mode ieee` 切 IEEE 754。**基本项不得写 `PICTURE`**（IBM《Computational items》；`PIC 9(4) COMP-1` 解析期拒绝），裸 `COMP-1`/`COMP-2` 或组级 `USAGE COMP-1/2` 继承均可；组级继承时子项无 PIC，宽度固定 4 / 8 字节 |
| `OCCURS n TIMES`（02..49 层） | ✅ 组级/叶级/ODO/嵌套展开；**下界可为 0**（`OCCURS 0 TO n TIMES DEPENDING ON x`，count=0 表占 0 字节）；**01 / 77 层上的 OCCURS 解析期报错**（IBM IGYDS1063-E：OCCURS 不能用于 level-01/77；GnuCOBOL 的接受属方言扩展） |
| `OCCURS ... INDEXED BY` / `ASCENDING KEY` / `DESCENDING KEY` | ✅ **解析接受**（要求 OCCURS、BY/KEY、至少一个 index-name/data-name、重复子句报错）；索引/排序键不改变字节布局，属于表处理元数据；运行期索引访问与排序不在 copybook 编解码器范围内 |
| `REDEFINES` | ✅ 视图必须与目标**同父（同一层级）**；IBM Enterprise COBOL 允许两者的层号数字不同。视图可以长于目标并覆盖后续字段（IBM 非 EXTERNAL 语义），编码按存储顺序写回（见下方限制） |
| `SIGN [IS] {LEADING\|TRAILING} [SEPARATE [CHARACTER]]` | ✅ 仅 **PIC 含 `S` 的 DISPLAY/NATIONAL 数值基本项**（或至少含一个这种基本项的组项）：zoned 吃 +1 符号字节（`SIGN IS LEADING SEPARATE` 的符号字节在数字之前、`IS TRAILING SEPARATE` 在之后）；**`COMP` / `COMP-3` / `COMP-5` / `COMP-1` / `COMP-2` 等内部表示自带符号的项不得写 `SIGN`**（0.1.41，IBM《SIGN clause》：不是忽略，而是语法错误）；**无符号数值项** / 字符项 / 编辑型上写 `SIGN` 同样解析期拒绝。**语法按 IBM 收窄（0.1.18；第十八轮补齐裸 `SIGN` / `SIGN IS`）**：`LEADING` / `TRAILING` 是必需词 —— 裸 `SIGN`、`SIGN IS`、裸 `SIGN SEPARATE`、`SIGN IS SEPARATE`、`SIGN SEPARATE CHARACTER` 与错序的 `SIGN SEPARATE LEADING` 全部解析期拒绝，消息给出 `SIGN IS LEADING SEPARATE` / `SIGN IS TRAILING SEPARATE` 两种正确写法 |
| 固定格式列 7 `-` 续行（`PIC` / `VALUE` 跨行） | ✅ 仅固定格式；自由格式没有续行符，行首 `-` 报错。**行首的负数 `VALUE` 字面量是合法的**（0.1.17：`-5.` / `-0.01` / `+5.` 不再被当成续行符），只有 `-` 后面跟空格或行尾才是续行标记错误 |
| 列 1-6 序号区 / 列 7 `/` / 列 7 `D` | ✅ **1-6 列只含数字或空格的序号区**内容忽略（5 位、右对齐序号都合法，0.1.16）；列 7 `/` 按注释处理；**列 7 `D` 调试行默认按注释忽略**（NODEBUG，0.1.22）。这些与「无序号 + 有标识区」一样走失败兜底，成功路径不受影响 |
| 列 73-80 标识区 | ✅ 固定格式下忽略（行长必须真的写到第 73 列） |
| `66 RENAMES` / `88` 条件名 | 解析并保留在 AST，不参与布局。`88` 的取值写 `{VALUE\|VALUES} [IS\|ARE]`，三种形态等价；**完全不写 `VALUE`**（`88 F.`）是解析期拒绝（0.1.18）。**条目必须用句点收尾**：`88 FLAG VALUE 'Y'` 后面直接跟 `05 B PIC X(2).` 现在报「条目缺少句点」并点名级别号 —— 旧实现静默吞掉 `B` 整条，记录从 5 字节变 3 字节而 `encode` 照写。**分隔符 `,` / `;`（后跟空白或行尾）等价于空格**（0.1.22）：`88 F VALUES ARE 'Y', 'N'` 与 `05 A; PIC X(1).` 都可解析 |
| 限定名（`REDEFINES R.G.A` / `DEPENDING ON R.G.CNT` / `RENAMES`） | ✅ 接受点分名（0.1.18）；旧实现报「期望数据描述项」并把列号指到名的中间 |
| `OCCURS DEPENDING ON` | ✅ 静态报告按上界；`decode` / `encode` / `render_jsonl` 按运行时对象值重新编译，实际元素数与后续字段偏移按当前 count；越出声明范围显式报错。**count=0 时该表不占存储、也不产出任何键**（声明上界是 1 也一样）；`--record-length` 显式给出时按它切分，只有不给时才用首条记录的实际长度。**重编译保留 `--float-mode`（2026-12-14）**：含 ODO 的 copybook 上 `ieee` 不再被悄悄换回 HFP。**目标必须唯一解析且不可变址（0.1.18）；第十八轮补齐：目标必须是不带 OCCURS 的无小数数值基本项**（表项自身、表项内部、`PIC X`、编辑型、带小数位或 COMP-1/2 都在解析期拒绝）：目标上溯路径里有 `OCCURS n>1` 的祖先、或目标在声明序上位于同一条 `01` 内「含 ODO 的项」之后，都解析期拒绝；同名对象无法唯一解析时报歧义并要求写限定名。**第十九轮补齐：对象的存储区间不得与表区间相交**（跨 `01` 的隐式重定义也按绝对偏移判，否则 encode 写 n 个元素、decode 读回 m 个） |
| 多个 `01` 层级 | **IBM 隐式重定义**：所有 01 从同一存储起点开始，记录长度取各 01 的最大值（见下方说明）；**level-77 是独立顶层项**，同样从 0 开始，但**不属于记录**：有 01 时记录长度只由 01 决定，77 不进 decode/encode 的数据面（`layout` 报告用一行 `NOTE:` 列出它们，`RecordLayout::find` 仍可查）；只有「全 77 的 copybook」才把 77 当作记录本身，**多个 77 按声明顺序连续分配**（互不覆盖，0.1.41） |
| `EXTERNAL` / `GLOBAL` | ✅ 仅 **level-01** 数据项（0.1.42 起 level-02..49 上写解析期拒绝，重复出现也拒绝）；两者不改变记录内字节布局，`REDEFINES` 长度约束按非 EXTERNAL 处理 |
| 组级 `USAGE` | ✅ 子项继承；`COMP-1` / `COMP-2` 也可作为组级继承源。无 PIC 的叶子继承 `COMP` / `COMP-3` 时解析期报错（宽度由 PIC 决定，不能靠继承猜），不再静默变成零宽度空组（0.1.41） |
| 组级 `SIGN`（`LEADING` / `SEPARATE`） | ✅ 子项继承（只作用于带符号数值项；叶子上显式写的 SIGN 优先） |
| `JUSTIFIED RIGHT` / `JUST RIGHT` | ✅ 仅基本字符项（`X` / `A` / `N`）：`X` / `A` 左补 `0x40`、`N` 左补 `00 20` 表示右对齐；**右对齐字段的尾随空格是数据**（补齐在左侧），decode 不 trim，故 `decode → encode` 仍逐字节一致。**全空白例外**：整个字段都是 `0x40` / `00 20` 时 decode 归一为 `""`（decode 有意为之）。**`JUSTIFIED LEFT` 不是 IBM 语法**（格式只有 `JUSTIFIED [RIGHT]`，0.1.42 起解析期拒绝；左对齐就是省略子句）。数值项、编辑型、`COMP-1` / `COMP-2`、组项上写 `JUSTIFIED` 解析期拒绝 |
| 重复子句（`PIC` / `USAGE` / `SIGN` / `OCCURS` / `REDEFINES` / `VALUE`，以及 0.1.17 补齐的 `JUSTIFIED` / `BLANK WHEN ZERO`、0.1.43 补齐的 `SYNC` / `SYNCHRONIZED`） | ❌ 解析期拒绝：同一个数据项上每种子句只允许出现一次。旧实现后者静默覆盖前者：`05 B PIC X(5) JUSTIFIED RIGHT JUSTIFIED LEFT.` 下 `"AB"` 落成左对齐 `C1 C2 40 40 40`（单个 `JUSTIFIED RIGHT` 是 `40 40 40 C1 C2`），exit 0、零提示 |
| `VALUE` 字面量与 PIC 容量不一致（`PIC 9(3) VALUE 12345`、`PIC X(2) VALUE "ABCDE"`、`PIC 9(2) VALUE 1.5`） | ❌ 解析期拒绝（0.1.43）：初值装不进字段，编码路径会截断或写错字节。数值按整数位与有效小数位（尾随零不计）校验，字符按字符数、`N` 按 UTF-16 码元；比喻常量与 `ALL` 形式不受影响 |
| 残缺的 `BLANK` / `BLANK WHEN` | ❌ 解析期拒绝（0.1.17）：`BLANK` 少写 `WHEN ZERO` 不能被当成完整子句 —— 否则零值落盘从 `F0 F0 F0` 静默变成全空格 `40 40 40` |
| 数值 `USAGE` 配 numeric-edited `PIC`（`PIC Z(3) COMP-3`） | ❌ 解析期拒绝（0.1.17）：编辑型的宽度是「模式串占多少位」，没有数字位可编码成二进制/打包格式。旧实现静默忽略 `USAGE`，而报告的 TYPE 列照印 `COMP-3` |
| 字符类 PIC（`A` / `X` / `N`）里的 `S` / `V` / `P`（`PIC A(2)P(3)`、`PIC X(3)V`、`PIC SX(2)`） | ❌ 解析期拒绝（0.1.17）：字符类没有符号位、隐含小数点与缩放位。旧实现静默丢弃，字段变窄、其后每个字段偏移整体前移 |
| `OCCURS ... DEPENDING ON` 的目标名不存在（`DEPENDING ON CNTT`） | ❌ 解析期拒绝（0.1.17）：报错带最接近的可用名字。旧实现 layout 按上界静默展开，decode / encode 在运行期报一类不相干的错 |

**数值精度模型：系数是任意精度十进制，不是 `Int64`**（2026-12-11 复审修订）。
定点值语义是 `coefficient × 10^(-scale)`，系数有两条表示：能装进 `Int64` 的走
窄表示（`Decimal.coefficient`，含 `-2^63` 用 `Int64::MIN` 表示），装不进的走
**宽表示**（`Decimal.wide_digits`，十进制数字串，19..38 位）。因此：

| 字段 | 合法值上界 | 说明 |
|---|---|---|
| `PIC S9(31) COMP-3`（16 字节） | `10^31 − 1` | 20..31 位的值精确解出、逐字节写回 |
| `PIC 9(31)`（zoned，31 字节） | `10^31 − 1` | ARITH(EXTEND) 下 19..31 位 DISPLAY 合法；宽十进制精确往返 |
| `PIC 9(18)`（zoned，18 字节） | `10^18 − 1` | 18 位仍在 `Int64` 内（窄表示） |
| `PIC S9(18) COMP`（8 字节） | `10^18 − 1` | 声明的十进制容量是权威，容器更大也拒绝 |
| `PIC 9(18) COMP-5`（8 字节） | **`2^64 − 1`** | 容器满量程；`FF×8` → `18446744073709551615` |
| `PIC S9(18) COMP-5`（8 字节） | `−2^63 .. 2^63−1` | `80 00×7` → `−9223372036854775808` |

`scale` 对齐的系数上限是 **38 位**（GnuCOBOL 的十进制算术口径，比数据描述的
31 位宽），超出报
`decimal coefficient would need N digits after scale alignment, at most 38 are supported`，
不截断、不回绕。回归：`src/wide_decimal_test.mbt`（31 位正负、JSONL 往返、
19 位边界、31 位带小数、32 位拒收）、`src/packed_standard_test.mbt`、
`src/comp5_range_test.mbt`、`src/manual_numeric_overflow_test.mbt`。

**38 位判定在 scale 对齐之后**（第五轮评审）：`PIC 9(31) COMP-3` 收
`1.000…0`（原文 1+38 个 0、39 位；对齐后系数只剩 1 位），number 与 string
两种输入结论与文案一致；真正对齐后超过 38 位的系数仍拒收。回归：
`src/review17_n2_decimal_scale_test.mbt`。

**PIC 声明的 scale 域按类别推导，不是一刀切 18**（0.1.16）。数据面守卫
（`src/decode.mbt` 的 `check_pic_scale`）与报告面守卫（`src/layout.mbt` 的
`pic_is_reportable`）现在用同一条推导：`DISPLAY` 与 `Numeric + COMP-3` 为 31
（ARITH(EXTEND)），其余 `Numeric`（COMP/COMP-5，二进制容器 1..18 位）为 18、
非 `Numeric`（编辑型走纯文本路径、不产出 `Decimal`）不设 scale 上界。
0.1.15 及之前写死 `|scale| <= 18`，于是 `PIC S9(10)V9(21) COMP-3`（合法的
31 位声明）`decode` 报「scale 21 is outside [-18, 18] … a hand-built
PicClause …」—— 把 parser 自己读出来的东西诬称为手建，而 `layout` 的报告
又反过来警告「decode/encode reject such a layout」。
回归：`src/review13_pic_scale_domain_wbtest.mbt`、`src/review13_report_domain_wbtest.mbt`。

**JSONL 里的指数记法同样不经过 `Double`**（0.1.14）。JSON number 允许
`1.5E+2` / `1e-7` / `1.234567890123456789e20`，而定点路径只认定点文本。
0.1.13 及之前这类写法会**回落到 `Double`**，于是 19 位有效数字的金额被改成
17 位（`…678900` → `…680000`）、exit 0、零提示；两端还各自任意（`1e21` /
`1e-7` 报 `cannot parse`，`1e20` / `1e-6` 正常）。现在先按**字符串搬移**
把指数展开成定点文本（不做任何浮点运算，展开结果与原字面量逐位相同），
同一个数写指数记法与写完整十进制落盘的字节完全一致。
回归：`src/review10_exponent_decimal_wbtest.mbt`。

**scale 对齐后系数超过 38 位的定点字面量现在被拒收，不再经 `Double` 舍入**（0.1.16）。
`{"A":1.234567890123456789012345678901234567890}`（40 位有效数字）此前
`parse_decimal_text` 因超 38 位失败、调用方分不清「不是十进制字面量」与
「是十进制但超域」，于是**回落到 `Double`**：落盘值尾部 `…678901` 变成
`…670000`、exit 0、零提示。现在改报
`decimal coefficient would need N digits after scale alignment, at most 38 are supported` 并拒绝该行。
回归：`src/review13_decimal_literal_digits_wbtest.mbt`。

**这条守卫只作用于走定点十进制的字段**（0.1.17，第十四轮评审）：`PIC X(45)` /
`PIC N(n)` 这类字符字段里 41 位 JSON 数字现在通过并原样落盘，因为字符字段的
存储就是文本、根本不经过 `Decimal`。旧实现按「`Decimal` 装不下」一刀切拒收，
那个理由对字符字段不成立。实测 `{"R.X45":1234…678901}`（41 位）→ exit 0、
45 字节、前 41 字节是 `F1 F2 … F1`、尾部 4 字节 `40`。定点数值字段上 39/40/41 位
仍然拒收（`decimal coefficient would need 40 digits after scale alignment, at most 38 are supported`）。
回归：`src/review14_c3_decimal_literal_domain_test.mbt`。

**编辑型只接受文本单元格**（第五轮评审）：numeric-edited 的存储就是编辑后的显示
字符，`encode_record` 对 `Int` / `Decimal` / `Float` / `Bool` 单元格报
`TextNotEncodable`（`field '<path>' is numeric-edited and accepts only a text cell
(the edited display text)...`）；JSONL 里 `{"R.A":123}` 同样在 encode 报错，
`{"R.A":" 123"}` 才写成 `40 F1 F2 F3`。旧实现把 `123` 当普通字符串左对齐写出
`F1 F2 F3 40`（不是合法的编辑图像）。`Null` 按未赋值写空白。回归：
`src/review17_n4_edited_numeric_test.mbt`。

**编辑型 PIC 的边界**（2026-11-11 审计）：numeric-edited 的存储宽度按
IBM「Symbols used in the PICTURE clause」计算 —— `V` / `P` / `S` 不占
字符位置，插入字符各占一位。因此 `PIC ZZ9V99` 是 5 字节、`PIC ZZ9PP`
是 3 字节、`PIC $9,999.99` 是 9 字节。两组非法写法在解析期拒绝：
`S` 出现在 numeric-edited 里（`S` 只用于 numeric 项），以及 `P` 夹在
数字位之间（`9PP9` / `9(3)PPV99`；IBM 要求 P 是数字位最左或最右端的
连续一段）。

**位置判据在 0.1.18 补齐**（此前只拦了 `P` 夹在中间这一种，其余几种静默通过）：

| 写法 | 判定 | 理由 |
|---|---|---|
| `PIC Z9P9` | 拒绝 | `P` 必须是最左或最右的**连续一段** |
| `PIC $$` / `PIC V` | 拒绝 | 模式串至少要有 1 个数字位（`9` / `Z` / `*` / `0`），否则宽度有意义而值永远是空的 |
| `PIC 9.99,99` | 拒绝 | `,` 只能出现在小数点**左侧**（`V` 也算小数点） |
| `PIC ++-9` / `PIC 9++9` | 拒绝 | `+` / `-` 只能是一段**同字符**且在最左或最右端 |

合法浮动插入串不变：`$$$9.99`、`***9`、`+++9`、`---9`、`ZZZ-`（`layout` 实测
宽度 7 / 4 / 4 / 4 / 4）。**编辑型上写任何 `SIGN` 子句都拒绝**（0.1.18，不只是
`SEPARATE`）：`05 A PIC 9(3)- SIGN IS TRAILING.` 的符号位置由模式串自身表达，
独立 `SIGN` 没有落点 —— 旧实现只拒了带 `SEPARATE` 的那一种，`LEADING` /
`TRAILING` 照收后原地丢弃、`verify` 因两侧用同一份被忽略的布局仍报
`byte-identical`。

**基本项专属子句**（2026-11-11 审计）：`JUSTIFIED` 与 `BLANK WHEN ZERO`
写在**组项**上会在解析期报错（IBM 只允许 JUSTIFIED 用于基本字符项、
BLANK WHEN ZERO 用于基本数值/编辑数值项）；旧实现静默丢弃、声明不生效。
组级 `USAGE` / `SIGN` 是合法继承，行为不变。`VALUE` / `VALUES` 同理只允许
出现在基本项上（0.1.18：`05 G VALUE 'ABC'.` 报「VALUE 只能用于基本项」——
组项不占存储，没有位置承载这个值，编解码路径也都不会读它）。**`JUSTIFIED LEFT`
不是 IBM 语法**（0.1.42）：IBM《JUSTIFIED clause》的格式只有 `JUSTIFIED [RIGHT]`，
LEFT 是省略子句时的默认对齐，所以 `JUSTIFIED LEFT` 在**任何**类别上都解析期拒绝
（数值项、编辑型、`COMP-1` / `COMP-2`、组项、字符项 `X` / `A` / `N` 一律拒绝）；
要左对齐就省略子句，要右对齐写 `JUSTIFIED RIGHT`。
**字符项（`X`/`A`/`N`）上写 `BLANK WHEN ZERO` 同样解析期报错**（0.1.16）：
字符项的存储就是文本本身，没有「零 → 全空格」的数值语义，旧实现接受之后
一个字节都不改 —— 正是上面那句「接受了一个永远不会生效的声明」。

**`BLANK WHEN ZERO` 在本实现中的生效范围是 DISPLAY 数值项（zoned）**
（2026-11-15 审计）。IBM 允许把它写在 numeric-edited 上，但那层语义
（「值为 0 时落盘全空格」）在编辑型上无法忠实实现：编辑型在本实现里是
**纯文本路径**（decode → JSONL → encode 逐字节往返是硬承诺），若 encode
把「文本恰为零」的行改写成全空格，decode 收下、encode 改写的字节就
破坏了往返保真；要对成就得让 decode 拒收合法可打印的零形文本。因此
编辑型上的 `BLANK WHEN ZERO` 被接受、**不产生任何效果**——已声明的
限制（与旧版「COMP 族上的 `SIGN` 被忽略」的错误口径同族；0.1.41 已把 SIGN 在 COMP
族上改为解析期拒绝：IBM 语义在文本往返模型下
没有忠实落点）。zoned 上的 BWZ 行为见 `src/blank_when_zero_test.mbt`。

**`BLANK WHEN ZERO` 对负零（第五轮评审）**：带符号字段的 `-0` 现在也写全 `0x40`
（`{"R.A":-0}` 在 `PIC S9(3) BLANK WHEN ZERO` 上 → `40 40 40`，旧实现
`F0 F0 D0`）；但从记录里 decode 出来的非空格零形态（`F0 F0 D0` / `F0 F0 F0` /
`F0 F0 F0 60` 等）仍按 `sign_nibble` 原样写回。回归：
`src/review17_n5_bwz_signed_zero_test.mbt`。

**`PIC N(n)` 的容量单位是 UTF-16 码元，不是「字符个数」**：`N(n)` 占 `2n` 字节，
每个码元 2 字节，不足补 `00 20`（U+0020）。基本平面（BMP）字符占 1 码元，
补充平面字符（emoji、少数字形复杂的汉字）在 UTF-16 里是**代理对，占 2 码元**：

```cobol
05  EMOJI    PIC N(1).   * 只有 1 码元容量 → 存 emoji 报错（不截断、不替换）
05  EMOJI    PIC N(2).   * 4 字节，emoji 写成 D8 3D DE 00（U+1F600）
```

放不下时返回带偏移的 `InvalidNational`（`text exceeds NATIONAL code-unit capacity`），
绝不截断成半个代理对。回归测试：`src/national_capacity_test.mbt`。

### 已声明的简化

**`REDEFINES` 的形态限制**（CB-B10 + D3 + 0.1.42，2026-11-10 / 2026-12-04 / 2026-12-17）：
重定义项必须与被重定义项**同层同父**（跨 `01`、跨组一律拒绝），违反时在
布局阶段报 `InvalidLayout`。视图**短于**目标（部分重定义）与**长于**目标
都合法：IBM 对非 EXTERNAL 的被重定义项没有长度上限，超出部分可以与后续
字段物理重叠。解码时每个视图独立解释同一段字节；编码按**存储顺序**写回，
后写覆盖先写——所以同时编辑重叠字段时，后者胜出。视图单独覆盖、没有字段
解释的尾部空洞仍由 `__tail_hex` / `__filler_hex` 携带（区间为 `__tail_gap`
/ `__filler_gap`，见 [FIDELITY.md](FIDELITY.md) 第 3 节）。

按 IBM《REDEFINES clause》另有四条语法约束（0.1.42 起解析/布局期拒绝）：
`REDEFINES` 必须是名字后的**第一个子句**；重定义项必须**紧邻**被重定义存储
（中间不得插入定义新存储的兄弟，多个连续视图与 `C REDEFINES B` 链式写法仍合法）；
**被重定义项自身不得含 `OCCURS`**（它可以有带 `OCCURS` 的子项，此时重定义该组）；
重定义项及其从属项**不得含 `VALUE`**。

**旁路键不能「丢一半」（CB-20-3）**：那几段空洞的字节由 `__tail_hex` /
`__filler_hex` 携带。如果一行里空洞还在、三把载体（含单条入口的
`__record_bytes`）却一个都没有、也没有字段值覆盖那几字节，`encode` 报
`InvalidBypass`（`exit 1`）而不是静默填 `0x40` —— `0x40` 是合法空格，静默
补出来的记录在字节层面看着完全正常，下游发现不了丢数据。要「未赋值存储」
就得**显式**给空几何（`"__tail_gap":[]` + `"__tail_hex":""`）：缺键是「数据
缺失」，空数组是「这里确实没有原始字节」，两者在输出上同形，判定权交给
调用方。细节与为什么这么切见 [API.md](API.md) 的 §6.2「保留键与解析错误面」。

**空洞字节一律带出，全 `0x40` 也不例外（CB-27）**：`__tail_hex` /
`__filler_hex` 以前对「全空格」的空洞不写（当作未赋值存储区惯例）。那条规则
与上面 CB-20-3 的判据叠起来就出矛盾——`encode` 把「没有载体」判成数据缺失，
而 `decode` 的合法输出恰好不带这个键，于是 `decode > out.jsonl && encode
--json out.jsonl` 在 FILLER 区填空格的记录上 `exit 1`（同一份数据 `verify`
却报 byte-identical）。现在空洞字节全部写出，`decode` 的输出一定能被
`encode` 吃回去，「缺键」也才真正等于「有人删过键」。

**多个 `01` 层级**：COBOL 语义里同一 FD 下的多个 `01` 是**隐式重定义**
（IBM「REDEFINES clause」："the second level-01 entry implicitly redefines the
storage allotted for the first entry"）。它们都从同一存储起点 0 开始，
记录长度取各 01 的最大值。旧实现把后续 `01` 并列拼接（偏移连续）是错的：
第二个 01 的每个字段偏移都会整体后移。回归见
`src/acceptance_20261204_test.mbt` 的多 01 用例。
**第 2 个及以后的 `01` 同时是视图（2026-12-14 补齐）**：它们与第一个 `01`
共享 `redefine_group`，decode 对解不出的视图置 `Null`，encode 对没有给值的视图
跳过写入（不再用默认值覆盖主视图）。实测 `01 R1. / 05 A PIC X(2). / 01 R2. /
05 N PIC 9(2).`：`encode {"R1.A":"AB"}` → `C1 C2`；`decode C1 C2` →
`{"R1.A":"AB","R2.N":null}`。回归：`src/review16_l2_implicit_redefines_test.mbt`。

**重复的字段路径是编译错误。** 解码结果以字段路径为键（`R.G1.A`），所以
两个可解码叶子拿到同一个路径时它们在数据面上不可区分：`decode` 会静默丢
其中一个，`encode` 把同一个值写进两个偏移。`compile_layout` 因此在布局
阶段显式报 `duplicate field path '<path>'`（对齐「绝不静默修正」，而不是
运行期加后缀去重）。触发它的一类输入是**同名 `01`**（隐式重定义形态）；
`G1.A` / `G2.A` 这类不同组下的同名字段、以及
`OCCURS` 展开出的 `A(1)` / `A(2)` 路径互不相同，不受影响。

EBCDIC 使用 **cp037**（US/Canada）。ASCII 与 EBCDIC 的数字位置完全不同——`'0'` 在 ASCII 是 `0x30`，在 EBCDIC 是 `0xF0`。

**`SYNC` / `SYNCHRONIZED` 实现 IBM 对齐（2026-12-04 验收修复）。**

IBM 上 SYNC 是**对齐要求**：带 SYNC 的二进制项必须落在其自然边界上，
它前面的字段因此可能被填充，记录变长。边界按
[IBM "Slack bytes within records"](https://www.ibm.com/docs/en/cobol-zos/6.4.0?topic=clause-slack-bytes-within-records)
与 [Fujitsu COBOL2000 表 16](https://bs2manuals.ts.fujitsu.com/psCOBOL2000V16en/synchronized-clause-cobol-compiler-reference-manual-2022-11-162-22036866.html)：

| USAGE | SYNC 后边界 |
|---|---|
| BINARY / COMP / COMP-4 / COMP-5 | 1-4 位 → 半字(2)；**>= 5 位 → 字(4)** |
| COMP-1 | 字(4) |
| COMP-2 | 双字(8) |
| DISPLAY / COMP-3 / PACKED-DECIMAL | 不参与对齐（SYNC 当注释） |

「位数」是 PIC 里数字位的**总数**：`S9(4)V99` 是 6 位 → 边界 4（不是 2）。

规则细节：slack 字节插在对齐项**之前**并计入所属组长度；`REDEFINES` 视图
**不**参与对齐（IBM 把这一点交给程序员）；组带 `OCCURS` 且含 SYNC 项时，
元素长度向上取整到组内**最大** m，slack 追加在**每个元素末尾**；叶子自带
`OCCURS` 同理；组级 `SYNC` 向下继承到组内每个 COMP / COMP-1 / COMP-2。

例如 `05 A PIC X(1). 05 B PIC S9(4) COMP SYNC. 05 C PIC X(1).`
在 z/OS 上是 A@0、slack@1、**B@2**、C@4、记录 **5** 字节 —— 本实现给出同样的值。

**两道外部例题逐值复现**（这是判据，不是自洽）：IBM 文档的 `WORK-RECORD`
（1000-hole 无关，纯 SYNC）标准答案 **161 字节**；Fujitsu EXAMPLE 7-29 的
`G@0 / H@8 / A=B=12 字节`。回归测试：`src/sync_clause_test.mbt`、
`src/sync_alignment_class_test.mbt`、`cmd/copybook/sync_warning_wbtest.mbt`。

> **这条曾经是本仓最严重的方法失败，留档警惕。** 2026-11-04～2026-12-03 期间
> 它被写成「**已声明的简化**」：`layout` 逐行标注
> `[SYNC: alignment not implemented, offsets differ from IBM]`，README 把
> 「不实现对齐」列为有意的限制。于是之后四轮审计都以「代码与自身文档一致」
> 为判据，全部答 YES；其中一轮的「独立 oracle」实现的也是本仓的无对齐规则，
> 对拍 0 失配；当时 878 条测试锁的都是 `decode∘encode == id`，而自洽在**任何**
> 偏移方案下都成立，所以 `verify` 一路报 `byte-identical`。最终由验收用
> 一个真实记录长度否掉。详见 `INVARIANTS.md` C-7。

> **第二十轮（2026-11-28）补的洞**：警告此前只长在 `render_layout` 里，
> 而只有 `layout` 会调它 —— `verify` 对一份带 SYNC 的 copybook 报
> `byte-identical roundtrip`（exit 0）时**一个字都不提**，`decode` 也一样。
> 这正是上面那句「verify 抓不到」的完整形态：工具给出的确定性与它实际
> 覆盖的范围不符。文案现在只有一个实现（`@lib.layout_sync_warning`），
> CLI 与报告同源。
>
> **0.1.18：那条 NOTE 按「到底有没有真的插入 slack」分两支**。`SyncSummary`
> 新增 `inserted_slack : Int32`，新增 `layout_sync_warning_for(SyncSummary)`
> 按它选措辞：真的插了 slack 才说 `slack bytes are inserted immediately before
> each such item …`，零 slack 的布局改说「每一项本来就在 IBM 要求的边界上、
> 没有插入 slack」（`layout_sync_warning(Int32)` 保留原语义）。此前零 slack 的
> 布局也说插入，而逐行标注全是 `already aligned` —— 同一份报告两处对同一件事
> 给了相反结论。实测：`05 X PIC S9(4) COMP. 05 T OCCURS 3 TIMES. 10 Y PIC X(2).
> 10 B PIC S9(4) COMP SYNC.` → `affected_leaves = 3`、`inserted_slack = 0`。

`SYNC` 写在**组项**上等价于写在组内每个基本项上（IBM 的组级
`SYNCHRONIZED` 语义），因此组内每个基本项都会各自被标注、汇总数按基本项
计（2026-11-13 审计：旧实现只把标志留在组项上，而组项不进 `layout.fields`，
组级 `SYNC` 因此一个字都不提）。回归测试：`src/group_sync_inherit_test.mbt`。

**NOTE 的计数口径（0.1.18 补齐）**：它数的是「被对齐的基本项」，**含不进数据面
的 FILLER**，且组级 `OCCURS` 里的 FILLER 按**祖先前缀的展开倍数**计 ——
`05 T OCCURS 3 TIMES.` 里一个 `10 FILLER PIC S9(4) COMP SYNC.` 让 NOTE 报 **3**，
两层 `2×3` 报 **6**。所以这个数**可以大于表里可见的 SYNC 标注行数**：FILLER
不在 `fields` 里，一行标注都没有，但它确实被对齐了三次。旧实现只按声明数
一次（报 1），汇总数、逐行标注与 `HOLES:` 三个数字互相矛盾。

## 设计要点

**绝不静默修正。** 遇到非法 EBCDIC 字节、越界字段、长度不匹配，返回带偏移量的显式错误，而不是猜一个值。

**布局可审计。** `compile_layout` 是纯函数，输入 copybook、输出每个字段的字节偏移。可以先 `layout` 肉眼核对，再解码数据。

**往返是测试基准。** `decode → encode` 必须逐字节还原原始记录。随机生成的 500 条记录全部往返一致，是 CI 的硬性要求。

## 项目结构

```
src/
  ebcdic.mbt       cp037 编码表与转换
  lexer.mbt        copybook 词法
  parser.mbt       copybook 语法（层级树、PIC 子句）
  layout.mbt       字节布局计算（OCCURS 摊平、SYNC 对齐、REDEFINES 叠加）
  hfp.mbt          IBM 十六进制浮点（COMP-1 / COMP-2 主机格式）
  decode.mbt       记录 → 类型化值
  encode.mbt       类型化值 → 记录
  jsonl.mbt        JSONL 文本 ↔ 行映射（四个旁路键的解析与还原）
  output.mbt       JSONL / 表格 / 布局报告
  fidelity_test.mbt  字节保真回归（同值不同符号字节）
  audit_test.mbt   对抗性审计回归测试
cmd/copybook/
  main.mbt         CLI
```

`jsonl.mbt` 是 `API.md` 第 6.2 节保留键契约的全部实现依托（`output.mbt` 只负责
把行渲染成文本），此前结构图漏了它。

详细 API 见 [API.md](API.md)，字节保真的完整说明见 [FIDELITY.md](FIDELITY.md)，
数据描述标准与逐条兼容范围见 [SCOPE.md](SCOPE.md)，
MoonBit 语法要点见 [MOONBIT-GUIDE.md](MOONBIT-GUIDE.md)。

## 背景资料

- IBM Enterprise COBOL Language Reference — `PIC` 子句、`USAGE` 子句
- ISO/IEC 1989（COBOL 标准）
- EBCDIC cp037 码表 — IBM CDRA

## License

Apache-2.0，见 [LICENSE](LICENSE)。









