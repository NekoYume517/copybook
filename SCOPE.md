# 数据描述标准与兼容范围（SCOPE）

> 这份文档回答一个问题：**本实现到底认哪一份数据描述标准、覆盖到什么边界。**
>
> 它是「申报者声明」与「代码实际行为」之间的唯一对照表：每条断言都指向
> 实现里的判定点或一组回归测试。范围之外的输入不是「尽量兼容」，而是
> **显式报错**（带绝对字节偏移）；范围之内的输入不是「大致能读」，而是
> 逐字节往返（`verify` 硬锁定）。
>
> 版本锚点：`0.1.41`（2026-12-16 COBOL 数据描述语义修正 + 历史遗留清理）。`moon.mod` 的版本号与
> `CHANGELOG.md` 由发布流程推进，本文只按能力口径记「哪一轮把哪条边界挪到哪儿」。
> **完整交付范围声明见 [STANDARD.md](STANDARD.md)**：本实现不是“COBOL 数据描述子集”，
> 而是完整覆盖 ISO/IEC 1989:1985 数据描述部分 + IBM Enterprise COBOL for z/OS
> (ARITH(EXTEND)) 的 copybook 编译器与字节编解码器。

---

## 1. 标准锚点

| 维度 | 采用的标准 / 文档 | 落在代码里的判定点 |
|---|---|---|
| 数据描述条目语法 | ISO/IEC 1989:1985（COBOL-85）数据描述部分：层号、`PICTURE`、`USAGE`、`VALUE`、`OCCURS`（含 `INDEXED BY` / `ASCENDING KEY` / `DESCENDING KEY` 表处理元数据）、`REDEFINES`、`SIGN`、`JUSTIFIED`、`BLANK WHEN ZERO`、`SYNCHRONIZED`、`RENAMES`、条件名 | `src/lexer.mbt`、`src/parser.mbt` |
| 主机侧扩展与数值上限 | IBM Enterprise COBOL for z/OS Language Reference（`PICTURE` / `USAGE` / `Computational items` / `Slack bytes within records` 各节），算术口径取 **ARITH(EXTEND)**：`DISPLAY` / `PACKED-DECIMAL (COMP-3)` / numeric-edited 1..31 位，`COMP` / `COMP-4` / `BINARY` / `COMP-5` 1..18 位 | `src/parser.mbt` 的 `check_pic_digit_limit`、`src/layout.mbt` 的 `pic_byte_length` |
| 打包十进制布局 | IBM「Sign representation of zoned and packed-decimal data」：n 位数字 + 1 符号半字节，偶数位在最左补 `0x0`，符号半字节在最低 4 位 | `src/decode.mbt` 的 `decode_packed`、`src/encode.mbt` 的 `encode_packed` |
| 二进制整数 | IBM `USAGE COMP / COMP-4 / BINARY`：大端补码；`COMP-5` 用容器满量程 | `decode_binary` / `encode_binary` |
| 浮点 | IBM z/Architecture 十六进制浮点（HFP，base-16 指数，excess-64）；可切换 IEEE 754（GnuCOBOL / x86 导出） | `src/hfp.mbt`、`decode_float_bytes` / `encode_float_bytes` |
| 字符编码 | EBCDIC **cp037**（US/Canada），cp037 全 256 项双向映射 | `src/ebcdic.mbt` |
| 记录形态 | z/OS 批量文件的**定长记录**（RECFM=F，无 RDW/BDW，记录间无填充） | `decode_records` / `encode_records` |

**交付范围的性质（完整标准兼容，不是子集）**：本实现是 copybook **编译器与字节编解码器**，
交付范围是**完整的数据描述条目语法 + 存储布局标准**（ISO/IEC 1989:1985 数据描述部分与
IBM Enterprise COBOL ARITH(EXTEND)）。过程部语义（`PROCEDURE DIVISION`、`MOVE` 的隐式
转换、运行时算术、`EVALUATE`、运行期索引访问/排序）不属于 copybook 数据描述与字节布局，
不在这份交付物内；数据描述条目里与布局无关的声明（`VALUE`、88 条件名、表键/索引名）
仍被完整解析并保留/校验，其中布局无关项不参与偏移计算。**不再把 `INDEXED BY` /
`ASCENDING KEY` / `DESCENDING KEY` 排除在解析范围之外**（0.1.35 起接受并校验）。
完整逐条兼容矩阵见 [STANDARD.md](STANDARD.md)。

---

## 2. 文件与记录形态

| 项 | 支持情况 | 判定点 / 说明 |
|---|---|---|
| 定长记录（RECFM=F，整文件等长） | ✅ 完整 | `decode_records` 按记录长度切分，尾部残留字节报 `RecordRemainder`；**空数据报 `RecordTooShort`**，`record_length <= 0` 报 `InvalidRecordLength`（2026-12-14） |
| `--record-length N` 覆盖记录长度 | ✅ | 布局长度小于 N 时，尾部字节不参与往返并在 stderr 明示；wasm-gc 写机读 JSONL 且确有字节被丢时改为拒绝输出（exit 2） |
| 变长记录（RDW/BDW 头，RECFM=V/VB） | ❌ 不支持 | 需先剥离头部再喂入；本实现不解析记录头 |
| 记录内含 `OCCURS DEPENDING ON`（行内变长） | ✅ 单行按对象值重编译布局 | 产出定长流；`encode` 拒绝长度不一致的行（`VariableRecordLength`），不写出自己读不回的文件 |
| 一个文件多个记录型态（多个 `01`） | ✅ IBM 隐式重定义 | 所有 `01` 从同一存储起点 0 开始，记录长度取各 `01` 的最大值；**第 2 个及以后的 `01` 是视图**：解不出置 `Null`、没给值不覆盖主视图（2026-12-14） |
| `level-77` 独立项 | ✅ 解析并报告，**不进记录数据面** | 有 `01` 时记录长度只由 `01` 决定；只有全 77 的 copybook 才把 77 当记录，多个 77 按声明顺序连续分配（互不覆盖，0.1.41） |
| 字符编码 | EBCDIC cp037（仅此一种） | **ASCII 输入不在范围内**：不做编码探测，按 cp037 解释会得到错误字符且**不会报错**，应先转码 |
| 字节序 | 大端（主机序） | 全部数值路径实现为显式大端 |

---

## 3. 数据描述条目支持矩阵

### 3.1 层号

| 层号 | 状态 | 说明 |
|---|---|---|
| `01`..`49` | ✅ | 组项与基本项；`OCCURS` 只允许 `02`..`49`（IBM IGYDS1063-E） |
| `66`（`RENAMES`） | ✅ 解析并保留 | **不产生布局字段**：本项目按存储视图解码，`66` 的重叠视图不额外占字节。**条目必须用句点收尾**（0.1.18：`66 C RENAMES G.A` 后面直接跟下一条时解析期报「条目缺少句点」并点名级别号） |
| `77` | ✅ | stand-alone item，见上 |
| `88`（条件名） | ✅ 解析并保留 | **不求值**（没有过程部，`SET` / 条件判断不存在）；可用 `parse_copybook_conditions` 取出。取值写 `{VALUE\|VALUES} [IS\|ARE]`（三种形态等价），**完全不写 `VALUE`**（`88 F.`）解析期拒绝；`ConditionName.parent` 是紧邻前一项的**完整路径**且可以是组项（0.1.18）；**条目必须用句点收尾**（缺句点时旧实现静默吞掉下一条，记录 5 字节变 3 字节而 `encode` 照写） |
| 其他（`78`、`50`..`65`、`88` 以外的特殊层号） | ❌ 解析期报错 | `期望级别号，得到数字 '78'（合法级别号：01..49、66、77、88）` |

### 3.2 子句

| 子句 | 状态 | 边界与判定点 |
|---|---|---|
| `PICTURE` / `PIC` | ✅ | 数字、字母、字母数字、国家、编辑型五类；见 3.3。`PIC[TURE] [IS] picture` —— `IS` 可省略也可写出（IBM / GnuCOBOL 同一语法）；模式串**大小写不敏感**（`pic x(3)` = `PIC X(3)`），字符集校验前先折叠。**字符类（`A` / `X` / `N`）里出现 `S` / `V` / `P` 解析期拒绝**（0.1.17：`PIC A(2)P(3)`、`PIC X(3)V`、`PIC SX(2)` 都报「S / V / P 只能出现在数值类 PICTURE 里」；旧实现静默丢弃、字段变窄、其后偏移整体前移）。**COMP-1 / COMP-2 基本项不得写 `PICTURE`**（0.1.41，IBM《Computational items》）：`PIC 9(4) COMP-1` 解析期拒绝，位数/scale/SIGN 不再被静默忽略 |
| `USAGE` / `USAGE IS` | ✅ | 6 种；可写组级并由子项继承，子项显式声明优先。**numeric-edited 的 `PIC` 不接受数值 USAGE**（0.1.17：`PIC Z(3) COMP-3` 报「基本项 'A' 的 PIC 'Z(3)' 不能配 USAGE COMP-3」；编辑型的宽度由模式串固定，没有数字位可编码成二进制/打包格式，旧实现静默忽略 USAGE 而报告 TYPE 列照印 `COMP-3`）。**0.1.41**：`COMP-1` / `COMP-2` 可作组级继承源（子项无 PIC，宽度固定 4 / 8 字节）；无 PIC 的叶子继承 `COMP` / `COMP-3` 时解析期报错，不再静默成为零宽度空组 |
| `SIGN`（`[IS] {LEADING\|TRAILING} [SEPARATE [CHARACTER]]`） | ✅ | 仅 PIC 含 `S` 的 DISPLAY/NATIONAL 数值基本项，或至少含一个这种基本项的组项；组级继承只作用于 DISPLAY 数值叶子；**COMP / COMP-3 / COMP-5 / COMP-1 / COMP-2 上写 SIGN 解析期拒绝**（0.1.41，IBM《SIGN clause》）；无符号项/字符项/编辑型上写 `SIGN` 同样拒绝。**语法按 IBM 收窄（0.1.18）**：`LEADING` / `TRAILING` 是必需词 —— 裸 `SIGN SEPARATE` / `SIGN IS SEPARATE` / `SIGN SEPARATE CHARACTER` 与错序的 `SIGN SEPARATE LEADING` 全部解析期拒绝，消息给出两种正确写法（`SEPARATE` 只说明符号独占一个字节、不说明它在哪一头） |
| `OCCURS n [TIMES]` | ✅ | 组级/叶级/嵌套；`02`..`49` |
| `OCCURS min TO max [DEPENDING ON x]` | ✅ | 下界可为 0（`OCCURS 0 TO n`）；静态布局按上界，`decode`/`encode`/`JSONL` 按运行时 count 重编译。**`DEPENDING ON` 的目标必须存在**（0.1.17：`DEPENDING ON CNTT` 拼错在解析期报错并列出最接近的可用名字）、**且必须唯一解析、不可变址**（0.1.18，IBM《OCCURS DEPENDING ON clause》）：目标上溯路径里不能有 `OCCURS n>1` 的祖先（外层每个元素各有一份计数器，而 decode 只有一条记录级计数表），目标的声明序不能位于同一条 `01` 内「含 ODO 的项」之后（否则它自己的偏移随前一张表的实际长度浮动，`encode` 写出的字节 `decode` 读不回）；同名对象无法唯一解析时报歧义并要求写限定名。**0.1.22**：目标必须是无 OCCURS 的无小数数值基本项，且其存储区间不得与表的存储区间相交（跨 `01` 的隐式重定义按绝对偏移判，`check_odo_object_outside_table`） |
| `OCCURS ... INDEXED BY` / `ASCENDING KEY` / `DESCENDING KEY` | ✅ 解析并校验 | 0.1.35 起接受标准表处理子句：`INDEXED BY index-name...`、`ASCENDING|DESCENDING KEY [IS] data-name...`；要求依附 `OCCURS`、`BY`/`KEY` 与至少一个名字、重复子句解析期报错。索引名/键名是表处理元数据，**不改变存储布局**（与 `EXTERNAL`/`GLOBAL` 同类）；运行期索引访问与排序属于过程部，不在 copybook 编译/编解码交付范围内。回归：`src/standard_compat_test.mbt` |
| `REDEFINES` | ✅ | 必须**同父（同一层级）**（跨组/跨 `01` 报 `InvalidLayout`）；IBM Enterprise COBOL 允许两者的层号数字不同（0.1.22 撤回 0.1.21 的层号相等要求）；视图可短于或长于目标；编码按存储顺序写，后写覆盖先写。目标接受**限定名**（0.1.18：`REDEFINES R.LIM`；解析层按尾段写回 `FieldSpec.redefines`） |
| 限定名（`R.G.A` 形式） | ✅ | `REDEFINES R.G.A` / `DEPENDING ON R.G.CNT` / `66 C RENAMES R.G.A` 都接受点分名（0.1.18）。词法判据：只有**紧贴名字**的 `.`（同一行、列号连续）续接成限定名，语句终止句点仍然必须后跟空白或行尾 —— 旧实现把限定名里的 `.` 一律当终止符，报「期望数据描述项」并把列号指到名的中间 |
| `VALUE` / `VALUES` | ✅ 解析并保留 | 字面量：引号串、数字（含**无符号小数** `0.00` / `1.5` / `12.50` —— COBOL 的语句终止符 `.` 后必须跟空白，紧跟数字的点是小数点；含 10..18 位整数，0.1.16 之前 >9 位被词法层误按「级别号安全上限」拒收）、带符号数、`SPACE(S)`/`ZERO(S)`/`HIGH-VALUE(S)`/`LOW-VALUE(S)`/`QUOTE(S)`/`NULL(S)`、`ALL`；不影响布局。**自由格式里行首的负数 `VALUE` 字面量合法**（0.1.17：`05 A PIC S9(3) VALUE` 换行 `-5.` → `exit 0`；`-` 后面跟空格或行尾仍是续行标记错误，报「续行符 '-' 只在固定格式的列 7 有效」） |
| `JUSTIFIED RIGHT` / `JUST` | ✅ | 仅基本字符项（`X`/`A`/`N`）；组项、数值项、编辑型、`COMP-1`/`COMP-2` 上解析期报错。**`JUSTIFIED LEFT` 不是 IBM 语法**（0.1.42：IBM《JUSTIFIED clause》格式只有 `JUSTIFIED [RIGHT]`，LEFT 是省略子句时的默认对齐），在任何类别上都解析期拒绝；左对齐请省略子句。**重复出现解析期拒绝**（0.1.17） |
| `VALUE` / `VALUES` 写在组项上 | ❌ 解析期拒绝（0.1.18） | `05 G VALUE 'ABC'.` 报「VALUE 只能用于基本项，不能用在组项 'G' 上」—— 组项不占存储，没有位置承载这个值，编解码路径也不会读它（与组项上的 `JUSTIFIED` / `BLANK WHEN ZERO` 同一判据） |
| `BLANK WHEN ZERO` | ⚠️ 部分 | 仅 `DISPLAY` 数值项（zoned）生效（零 → 全 `0x40`）；`COMP` 族为 IBM no-op；numeric-edited 上接受但无效果（编辑型走纯文本往返，改写零形文本会破坏 L1）；**组项与字符项（`X`/`A`/`N`）上解析期拒绝**（0.1.16：字符项的存储就是文本本身，没有「零 → 全空格」的数值语义，旧实现接受并静默不生效）。**残缺写法与重复写法解析期拒绝**（0.1.17：`BLANK.` / `BLANK WHEN.` 报「BLANK 子句不完整」，重复两次报「有重复的 BLANK WHEN ZERO 子句」；旧实现把残缺形态当成完整子句，零值落盘从 `F0 F0 F0` 变全空格） |
| `SYNC` / `SYNCHRONIZED` | ✅ | IBM slack bytes：`COMP`/`COMP-5`/`COMP-1`/`COMP-2` 按半字/字/双字对齐；组级向下继承；含 SYNC 项的组带 `OCCURS` 时每元素末尾补 slack；`DISPLAY`/`COMP-3` 不参与。**同一项重复写 SYNC 解析期拒绝**（0.1.43） |
| `EXTERNAL` / `GLOBAL` | ✅ 仅 level-01 | 两者不影响记录内字节布局；`REDEFINES` 的长度约束按非 EXTERNAL 处理（视图可长于目标）。**0.1.42**：level-02..49 上写、或同一项重复写，解析期拒绝（IBM《EXTERNAL clause》《GLOBAL clause》只允许 level-01） |
| `FILLER` | ✅ | 按 PIC 占宽、不进数据面；其字节由 `__filler_hex` / `__tail_hex` 旁路携带，缺失时 `encode` 报 `InvalidBypass` 而非静默补 `0x40` |
| 固定格式列 7 指示符（`*` 注释、`-` 续行、`/` 换页注释、`D` 调试行）、列 1-6 序号区、列 73-80 标识区 | ✅ | 固定格式静态判定见 `src/lexer.mbt`（某行 1-6 列全数字且第 7 列是合法指示符、代码区像数据项 / 列 7 为 `-`）。**序号区只识别 1-6 列数字或空白**（内容忽略；5 位或右对齐序号合法，0.1.16；含字母的序号区不在判定范围）；列 7 的 `/` 按注释、`D`/`d` 默认（NODEBUG）按注释整行忽略（0.1.22）。其余两类靠**失败兜底**：自由格式解析失败且形态吻合时按定长重读一次 —— `unnumbered_fixed_plausible`（无序号 + 有标识区 + 无续行）、`numbered_fixed_plausible`（1-6 列只含数字/空格 + 列 7 合法指示符）、`slash_comment_fixed_plausible`（列 7 为 `/`）。自由格式无续行符。成功路径不受影响：73 列起是字母的文件不会被翻转，>72 列的自由格式长行不会被截断。**分隔符 `,` / `;`（后跟空白或行尾）在字符串与 PIC 之外等价于空格**（0.1.22） |
| `RENAMES ... THRU` | ✅ 解析并保留 | 同 `66`，不参与布局 |

### 3.3 `PIC` 类别与位数上限

| PIC 类别 | 位数上限 | 存储 | 状态 |
|---|---|---|---|
| 数值 `9(n)` / `S9(n)` / `9(i)V9(f)` / `P` 缩放 | **1..31**（zoned DISPLAY，ARITH(EXTEND)） | 每位 1 字节（`SIGN SEPARATE` +1） | ✅ 19..31 位值经宽十进制精确往返 |
| 数值 + `USAGE COMP-3` | **1..31**（ARITH(EXTEND)） | `ceil((n+1)/2)` 字节 | ✅ 全量，含 20..31 位值 |
| 数值 + `USAGE COMP` / `COMP-4` / `BINARY` | **1..18** | 2 / 4 / 8 字节 | ✅ |
| 数值 + `USAGE COMP-5` | **1..18**（宽度按位数取 2/4/8；取值按容器满量程） | 2 / 4 / 8 字节 | ✅ 满量程 |
| 数值 `USAGE COMP-1` / `COMP-2` | 宽度固定 4 / 8 字节；**不得写 PIC** | 4 / 8 字节 | ✅ 裸项与组级继承；`PIC ... COMP-1/2` 解析期拒绝（0.1.41） |
| 编辑型（`ZZ9.99`、`$9,999.99`、`9(5)CR`、`9(5)DB`、`B`/`0`/`/`/`*`） | digit position **1..31**（9/Z/*/P；`0` 是插入字符不计） | 按 IBM 符号表：`V`/`P`/`S` 不占存储位，`CR`/`DB` 各占 2 位 | ✅ 文本路径往返；`CR`/`DB` **各只能出现一次且必须在模式串最右端**，`C`+`R` / `D`+`B` 必须成对，违反时解析期拒绝（0.1.16：`PIC 9(5)CRCR` 曾被接受成 9 字节，后续字段整体后移）。**位置判据补齐（0.1.18）**：`P` 必须是最左/最右的连续一段（`Z9P9` 拒）、数字位至少 1 个（`PIC $$` / `PIC V` 拒）、`,` 只能在小数点左侧（`9.99,99` 拒）、`+`/`-` 只能是一段同字符且在最左或最右端（`++-9` / `9++9` 拒）；合法浮动插入串 `$$$9.99` / `***9` / `+++9` / `---9` / `ZZZ-` 不变。**编辑型上写任何 `SIGN` 子句解析期拒绝**（0.1.18，不只是 `SEPARATE`：符号位置由模式串自身表达）。**0.1.22 digit-position 口径**：`0` 不算、`P` 算，因此 `PIC 9(31)0` 合法（宽 32）、`PIC Z(31)P` 因 32 位被拒 |
| 字母数字 `X(n)` | 1..（受布局 Int32 上限约束） | n 字节 | ✅ |
| 字母 `A(n)` | 同上 | n 字节 | ✅ |
| 国家 `N(n)` | 同上 | **2n 字节**（UTF-16BE 码元） | ✅ 代理对不截断 |

超限在**解析期**报错并给出 PIC 文本与上限出处，例如
`PIC '9(32)' 共 32 位数字，超过 DISPLAY 在 ARITH(EXTEND) 下的上限 31 位`；
`COMP` / `COMP-4` / `BINARY` / `COMP-5` 仍为 18 位（例如 `PIC 9(19) COMP` 报 18 位上限）。
`PIC 9(19..31)` DISPLAY / `PIC 9(19..31) COMP-3` / numeric-edited 1..31 位 digit position
在 ARITH(EXTEND) 下均为合法声明。回归：`src/standard_compat_test.mbt`。

### 3.4 `USAGE` 关键字

| 写法 | 归一到 |
|---|---|
| `DISPLAY` | zoned decimal / 文本 |
| `COMP` / `COMPUTATIONAL` / `COMP-4` / `COMPUTATIONAL-4` / `BINARY` | 二进制整数（十进制容量按 PIC 位数） |
| `COMP-3` / `COMPUTATIONAL-3` / `PACKED-DECIMAL` | 打包十进制 |
| `COMP-5` / `COMPUTATIONAL-5` | native binary（容器满量程） |
| `COMP-1` / `COMPUTATIONAL-1` / `FLOAT-SHORT` | 4 字节浮点 |
| `COMP-2` / `COMPUTATIONAL-2` / `FLOAT-LONG` | 8 字节浮点 |

---

## 4. 数值精度模型（复审意见 2 的落点）

**系数是任意精度十进制，不是 `Int64`。** 定点数值的语义是
`coefficient × 10^(-scale)`，`coefficient` 有两条表示：

| 表示 | 触发条件 | 存储 |
|---|---|---|
| 窄 | 幅值 ≤ `Int64::MAX`（含 `-2^63`，用 `Int64::MIN` 表示） | `Decimal.coefficient : Int64` |
| 宽 | 幅值超出 `Int64`（19..38 位） | `Decimal.wide_digits : String`（十进制数字串，无前导零） |

`Decimal` 的不变式由测试锁定：`wide_digits` 为 `Some` 时 `coefficient` 恒为 0、
`wide_digits` 只含 `0`..`9` 且无前导零；读取系数的公开入口是
`Decimal::magnitude_digits()`（绝对值串）与 `Decimal::as_int64()`（仅窄表示给出值）。

### 4.1 各 USAGE 的取值范围

| USAGE | 字段位数 n | 合法取值范围 | 越界行为 |
|---|---|---|---|
| `DISPLAY`（zoned） | 1..31（ARITH(EXTEND)） | \|值\| ≤ 10^n − 1 | `InvalidNumeric` + 偏移 |
| `COMP-3` / `PACKED-DECIMAL` | 1..31 | \|值\| ≤ 10^n − 1（最大 10^31 − 1） | 同上 |
| `COMP` / `COMP-4` / `BINARY` | 1..18 | 声明的十进制容量是权威：\|值\| ≤ 10^n − 1，且必须在 2/4/8 字节补码容器内 | 同上（两条上界都报） |
| `COMP-5` | 1..18（宽度按位数） | **容器满量程**：2 字节有符号 −32768..32767 / 无符号 0..65535；4 字节同理；**8 字节有符号 −2^63..2^63−1 / 无符号 0..2^64−1** | 超出容器报 `overflows` |
| `COMP-1` | — | HFP／IEEE 可表示范围（HFP 上限 `(1−2^-24)×16^63`） | `overflows COMP-1` |
| `COMP-2` | — | HFP／IEEE 可表示范围（HFP 上限 `(1−2^-56)×16^63`） | `overflows COMP-2` |

> **这是本轮修订的核心**：`PIC S9(31) COMP-3` 是 16 字节字段，其 31 位数字的
> 合法值（到 10^31−1）不再被 `Int64` 容量挡在门外。旧实现把 20..31 位的值
> 报成 `packed decimal exceeds supported Int64 magnitude`，与「声明支持 31 位
> COMP-3」自相矛盾。

### 4.2 scale

- `scale` 是 PIC 声明的小数位数，`V` 隐含小数点、尾随 `P` 折算为负 scale。
- 编码前所有数值统一过 `align_scale` 对齐到字段声明的 scale：
  上移乘 `10^k`（系数位数上限 **38**），下移除 `10^k` 且要求被丢掉的低位全为 0，
  否则报「小数位超出字段」。
- **38 位是表示层护栏**（与 GnuCOBOL 的 38 位十进制算术同口径），比数据描述
  上限 31 位宽；超出报
  `decimal coefficient would need N digits after scale alignment, at most 38 are supported`。
  判定在 scale 对齐**之后**做（第五轮评审）：`PIC 9(31) COMP-3` 收 `1.000…0`
  （原文 1+38 个 0、39 位；对齐后系数 1 位），多写的尾随零不算超限；number 与
  string 两种输入结论与文案一致。
- **声明域按类别推导，不是一刀切 18**（0.1.16）：`Numeric` 的 `|scale|` 上界是该
  类别存储位数能给的值 —— `DISPLAY` / `COMP-3` 31、`COMP` / `COMP-5` 18；`numeric-edited` 走纯文本
  路径、不产出 `Decimal`，因此不受该守卫约束。旧实现把上界写成 18，拒绝
  `PIC S9(10)V9(21) COMP-3`（ARITH(EXTEND) 下合法的 31 位声明）并把 parser 读出
  的 PIC 诬称为「hand-built PicClause」。
- **JSONL 里的定点字面量不经过 `Double`**：`1.5E+2` / `1e-7` 这类指数记法先按
  字符串搬移展开成定点文本（不做浮点运算）。scale 对齐后系数超过 38 位时报
  `decimal coefficient would need N digits after scale alignment, at most 38 are supported`
  并**拒绝该行**，不再回落到 `Double` 静默改写末位（0.1.16：40 位字面量曾被舍入成
  17 位有效数字后落盘）。
- 零值在任意 scale 间移动是恒等的（含 `-0`，符号位保留）。
- **`Decimal::from_parts` 的 scale 不受上面那些申报域限制**（0.1.17）：那是
  库层调用方自己造的值，判据是**二进制浮点的真实值域**——`|scale| <= 308` 按最近偶数
  一次正确舍入（第五轮评审：走规范十进制文本交给 `@string.parse_double`，不再用
  `pow10` 循环累乘；第十八轮起，IEEE binary32 与 HFP short/long 直接从十进制
  有理数用 BigInt 做一次正确舍入，避免先经 binary64 的二次舍入；
  `Decimal::from_parts(1, 23)` 的 IEEE COMP-2 为 `3b282db34012b251`，
  与 JSONL `1e-23` 同字节）；`scale = 309` 落成 IEEE binary64 的**真 denormal**（10^-309
  本来就可表示，最小 denormal 约 `4.94e-324`），不再按 `scale > 308` 短路成 `+0`；
  `|scale|` 超出 binary64 值域（`2000000000`、`-309`）报错，不再静默写 0 / `+Inf`。
  系数为 0 时任意 scale 仍是 ±0。CLI 侧同一判据：`--float-mode ieee` 下
  `{"R.D":1e-309}` 落成 `00 00 B8 15 72 68 FD AF`。回归：`src/decimal_float_scale_test.mbt`、
  `src/review17_n1_decimal_float_test.mbt`。

### 4.3 符号与 `-0`

- zoned / packed 的符号半字节按 IBM 表：正 `A/C/E/F`，负 `B/D`；
  decode 记录实际读到的半字节（`sign_nibble`），encode 优先原样写回。
- `-0` 是合法的独立存储形态（zoned `F0 F0 D0`、packed `00 0D`），数值上等于 0，
  字节上不同于 `+0`；JSONL 用 `__nibbles` 旁路键携带。
- `COMP` 族没有 `-0`（补码无此表示），负零编码为全 0。

### 4.4 浮点的两条旁路

- `COMP-2` 尾数 56 位 > `Double` 53 位：decode 对低 3 位非零的值产出
  `FloatRaw(近似值, 原始字节)`，encode 原样写回；JSONL 用 `__float_hex` 携带。
- 未规格化尾数（HFP 允许的存储形态）decode 接受并由同一旁路写回。

---

## 5. 明确不在范围内 / 已声明的简化

| 项 | 行为 |
|---|---|
| `PROCEDURE DIVISION`、`MOVE`、运行时算术、`EVALUATE` | 不实现（只做数据布局与字节编解码） |
| 88 条件名求值 | 不求值；只解析并保留 |
| 66 `RENAMES` 作为额外布局视图 | 不产生字段（重叠视图已由 `REDEFINES` 覆盖） |
| `INDEXED BY` / `ASCENDING KEY` / `DESCENDING KEY` | ✅ 解析接受（表处理元数据，不参与布局；运行期索引/排序属过程部） |
| RDW/BDW、RECFM=V/VB | 不支持，需先剥离头部 |
| ASCII 记录 / 非 cp037 码表 | 不支持：按 cp037 解释不报错但字符错误，应先转码 |
| `EXTERNAL` / `GLOBAL` 语义 | 接受并保持布局透明（不影响记录内布局） |
| `BLANK WHEN ZERO` on numeric-edited | 接受但无效果（见 3.2） |
| `BLANK WHEN ZERO` on 组项 / 字符项（`X`/`A`/`N`） | 解析期报错（0.1.16）：组项没有「零」的语义，字符项的存储就是文本本身 —— 接受一个永不生效的声明等于谎报 |
| `CR`/`DB` 重复或不在最右端（`9(5)CRCR`、`9(3)BD`） | 解析期报错（0.1.16）：IBM 规定各一次且必须在模式串最右端，旧实现把多写的 `CR` 算成 2 字节存储宽度 |
| 重复子句（`JUSTIFIED` / `BLANK WHEN ZERO` / `SYNC`，与 `PIC` / `USAGE` / `SIGN` / `OCCURS` / `REDEFINES` / `VALUE` 同一判据） | 解析期报错（0.1.17；`SYNC` 0.1.43 补齐）：同一个数据项上每种子句只允许出现一次。旧实现后者静默覆盖前者 —— `JUSTIFIED RIGHT JUSTIFIED LEFT` 下 `"AB"` 落成左对齐 `C1 C2 40 40 40`（右对齐应为 `40 40 40 C1 C2`），`exit 0` |
| `VALUE` 字面量与 PIC 容量不一致（`PIC 9(3) VALUE 12345`、`PIC X(2) VALUE "ABCDE"`、`PIC 9(2) VALUE 1.5`） | 解析期报错（0.1.43）：初值装不进字段，编码路径会截断或写错字节；数值按整数位与有效小数位（尾随零不计）、字符按字符数、`N` 按 UTF-16 码元校验，比喻常量与 `ALL` 不受影响 |
| 残缺的 `BLANK` / `BLANK WHEN`（缺 `ZERO`） | 解析期报错（0.1.17）：不能被当成完整 `BLANK WHEN ZERO`，否则零值落盘从 `F0 F0 F0` 静默变成全空格 `40 40 40` |
| numeric-edited `PIC` 配数值 `USAGE`（`PIC Z(3) COMP-3`） | 解析期报错（0.1.17）：编辑型的宽度由模式串固定，没有数字位可编码成二进制/打包格式；旧实现静默忽略 USAGE，报告 TYPE 列却印 `COMP-3` |
| 字符类 PIC（`A` / `X` / `N`）里的 `S` / `V` / `P`（`PIC A(2)P(3)`、`PIC X(3)V`、`PIC SX(2)`） | 解析期报错（0.1.17）：字符类没有符号位、隐含小数点与缩放位；旧实现静默丢弃，字段变窄、其后偏移整体前移 |
| `OCCURS ... DEPENDING ON` 的目标名不存在（拼错） | 解析期报错（0.1.17）：报错点名最接近的可用名字；旧实现 layout 按上界静默展开 |
| `SIGN` on `COMP` 族 / 无符号 `DISPLAY` | 解析期报错（0.1.41 修正）：IBM《SIGN clause》只允许 DISPLAY/NATIONAL 的带 `S` 数值基本项（或至少含一个这种基本项的组项）；旧实现把 COMP 族上的 SIGN 照收后静默忽略，调用方误以为声明生效 |
| 裸 `SIGN` / `SIGN IS` / `SIGN IS VALUE 1`、裸 `SIGN SEPARATE` / `SIGN IS SEPARATE` / `SIGN SEPARATE CHARACTER` / `SIGN SEPARATE LEADING` | 解析期报错（0.1.18 / 第十八轮补齐裸 SIGN）：IBM 的语法是 `SIGN [IS] {LEADING\|TRAILING} [SEPARATE [CHARACTER]]`，位置词必需；`SEPARATE` 只说明符号独占一个字节、不说明它在哪一头，缺了它字节布局无从确定 |
| `SIGN` 写在**编辑型** PIC 上（`PIC 9(3)- SIGN IS TRAILING`） | 解析期报错（0.1.18）：编辑型的符号位置由模式串自身表达（`+` / `-` / `CR` / `DB`），独立 `SIGN` 没有落点。旧实现只拒 `SEPARATE` 一种，`LEADING` / `TRAILING` 照收后原地丢弃 |
| `VALUE` / `VALUES` 写在**组项**上 | 解析期报错（0.1.18）：组项不占存储，没有位置承载它 |
| `88` / `66` 条目缺句点、`88` 不写 `VALUE` | 解析期报错（0.1.18）：缺句点会被当成下一条的残留（旧实现静默吞掉整条，记录变短而 `encode` 照写）；`level-88` 必须用 `VALUE` / `VALUES` 列举取值 |
| `DEPENDING ON` 的目标变址（祖先含 `OCCURS n>1`、声明序在含 ODO 的项之后）、目标是表项自身/表项内部/含 OCCURS 的项、目标不是无小数数值基本项（PIC X、编辑型、带小数、COMP-1/2）、目标为 `FILLER` 或同名无法唯一解析 | 解析期报错（0.1.18 / 第十八轮补齐类型与自身约束 / 0.1.23 拒绝 `FILLER`）：IBM 规定 object 是独立的整数基本项、不能变址、FILLER 不得显式引用；同名时要求写限定名，猜一个会让 `decode` 读错计数器 |
| 重复字段路径（如两个同名 `01`、重复的 `OCCURS` 路径） | 布局阶段报 `duplicate field path`（数据面无法区分两个同路径值） |
| 多个 `01` 并列拼接 | 不做：按 IBM 隐式重定义共享起点（见 2） |
| 手工构造的 `PicClause` 超过 38 位 | decode/encode 显式报错（表示层上限，两侧对称） |

---

## 6. 拒收面（错误语义）

所有数据错误返回带**记录内绝对字节偏移**的 `DecodeError`，CLI 退出码
`0` 成功 / `1` 数据错误 / `2` 用法错误。**解析期拒绝**（§3.2 / §5 里标「解析期
报错」的项）不在这张表内：它们是 `ParseError`，消息带 `行:列` 与判据出处，退出码
同为 `1`，而且发生在读数据之前 —— 布局根本不会被算出来。

数据错误（`DecodeError`）分类：

| 类别 | 触发 | 例子 |
|---|---|---|
| `InvalidNumeric` | 非法数字半字节、前导填充非零、非法符号半字节、无符号字段出现负号、容量越界、**数值**宽度与 PIC 不符、scale 越界、ODO 计数越界（偏移指向计数项） | `packed leading pad nibble must be zero`、`value … has N digits, field holds M` |
| `InvalidEbcdic` | 文本字段出现不可打印/控制字节 | `invalid EBCDIC byte 0x00 at offset 3` |
| `InvalidNational` | NATIONAL 码元结构非法（孤立/错序代理对、码元容量越界）；**encode 侧同类**（2026-12-14）；**「奇数字节」触发不可达**：`PIC N` 宽度恒为 `digits×2`（偶数），手建 slot 与 PIC 不符时宽度守卫先报 `FieldOutOfBounds`（第五轮评审订正） | `invalid national text at offset 1: truncated UTF-16BE surrogate pair` |
| `TextNotEncodable` | 文本**写不出去**：cp037 表外字符、`PIC X/A` 宽度越界、cp037 表内但 decode 会拒收的码点 | `text is not encodable at offset 0: field 'R.X': text length 7 exceeds field width 4`；保证 encode 输出落在 decode 可接受集合内 |
| `RecordTooShort` / `RecordRemainder` | 数据长度不足（含空缓冲）/ 不是记录长度整数倍 | 附总长与记录长 |
| `InvalidRecordLength` | `decode_records` 的 `record_length <= 0` | 参数非法，不是数据太短；旧实现误报 `RecordTooShort` |
| `VariableRecordLength` | `OCCURS DEPENDING ON` 让各行不等长 | 拒绝写出自己读不回的文件 |
| `InvalidBypass` | 旁路键（`__tail_hex` / `__filler_hex` / `__nibbles` / `__float_hex`）损坏或空洞无载体 | 不静默补 `0x40` |
| `InvalidJson` | JSONL 行不是合法 JSON、**同一个对象里重复声明同一个键**、或单元格形态非法（数组/对象喂给标量字段） | `duplicate key 'R.B' at character 10: the same key already appears at character 2 of this JSON object …`（0.1.18；**键按解码后的名字判重**，`\u0042` 与 `B` 是同一个键；嵌套对象同样查，数组里不同对象的同名键不算重复） |
| `FieldOutOfBounds` | 手工布局与实际宽度不符（防御性） | — |

---

## 7. 验证方式

| 手段 | 覆盖 |
|---|---|
| `moon test`（debug / release / js / wasm-gc 四组后端） | 见 `docs/DEMO.md` 的当前条数 |
| 随机记录字节级往返 | 500 条随机记录 `decode∘encode == id` |
| 独立参考实现 | `scripts/gen_copybook_data.py`（Python，零共享代码）生成测试数据 |
| 外部例题 | IBM `Slack bytes within records` 的 161 字节、Fujitsu EXAMPLE 7-29 的 SYNC 布局 |
| 回退验证 | 关键回归「把实现改回旧行为即变红」逐条实测 |
| 第十四轮专项 | `src/review14_parser_clause_test.mbt`（重复 / 残缺子句）、`src/review14_parser_odo_test.mbt`（`DEPENDING ON` 目标名）、`src/review14_parser_negative_value_test.mbt`（行首负数 `VALUE`）、`src/review14_c1_float_literal_collapse_test.mbt`（非零字面量塌陷）、`src/review14_c2_sign_nibble_b_test.mbt`（符号半字节 B）、`src/review14_c3_decimal_literal_domain_test.mbt`（38 位守卫的作用面）、`src/review14_c4_float_hex_invalid_cell_test.mbt`（旁路键与非法单元格）、`src/review14_layout_test.mbt` / `src/review14_table_width_wbtest.mbt`（报告口径）、`cmd/copybook/review14_out_path_win32_wbtest.mbt` / `review14_help_position_wbtest.mbt` / `review14_float_mode_contract_wbtest.mbt`（CLI） |
| 第十六轮专项 | `src/review16_l1_odo_float_mode_test.mbt`（ODO 重编译保留浮点模式）、`l2_implicit_redefines`（多个 `01` 视图）、`l3_manual_pic_width`（手建 PIC 自洽）、`l4_odo_line`（计数越界行号）、`l5_find_index`（索引语义）、`d1..d7`（记录长度、静态列数、COMP 文本、`<null>`、富余键、空数据、载体）、`h1..h3`（HFP 短输入、NATIONAL 代理对、实际 cover）、`j1..j3`（`PATH(i)` 键、坏 JSON 位置、重复键预筛）、`cmd/copybook/review16_b1_record_length_gate_wbtest.mbt`（wasm-gc 丢字节闸） |

---

## 8. 变更记录

| 版本 | 日期 | 范围变化 |
|---|---|---|
| `0.1.34` | 2026-12-15 | 第三十一轮评审（收敛）：ODO 表格列序改为声明树 occurrence-major（兄弟序号+各层下标）。测试 1531 → 1532。 |
| `0.1.33` | 2026-12-15 | 第三十轮评审（收敛）：render_table 手建 occurs>1 带下标 PATH 首列取原字段后备、模板 ODO 表格按声明序+数字下标排序列。测试 1529 → 1531。 |
| `0.1.32` | 2026-12-15 | 第二十九轮评审（收敛）：render_table table_exact 与 layout_exact_paths 同源、手建 occurs>1 首列原字段后备、implementation COMP Text 旧描述更正。测试 1528 → 1529。 |
| `0.1.31` | 2026-12-15 | 第二十八轮评审（收敛）：手建 occurs>1 精确路径/旁路裸名统一、wasm-gc 空/短数据退出码、API COMP Text 描述更新。测试 1525 → 1528。 |
| `0.1.30` | 2026-12-15 | 第二十七轮评审（收敛）：手建 occurs>1 裸路径 JSONL 首元素、`__nibbles`/`__float_hex` 精确路径优先、模板 ODO 计数精确路径优先。测试 1521 → 1525。 |
| `0.1.29` | 2026-12-15 | 第二十六轮评审（收敛）：精确完整路径优先于另一字段裸名/裸路径后备（field_value 传 exact_paths）、嵌套 OCCURS unknown-key 提示修正。测试 1519 → 1521。 |
| `0.1.28` | 2026-12-15 | 第二十五轮评审（收敛）：声明索引 DeclaredIndex 用于 render/parse/encode（线性化）、layout_is_odo_template 前缀集合 O(n)、encode count=0 裸别名报 surplus。测试 1517 → 1519。 |
| `0.1.27` | 2026-12-15 | 第二十四轮评审（收敛）：普通布局裸名补循环只在模板执行、layout_is_odo_template 单趟 O(n)、render_table 模板富余别名与 JSONL 一致。测试 1515 → 1517。 |
| `0.1.26` | 2026-12-15 | 第二十三轮评审（收敛）：声明下标键严格规范拼写（大小写/无前导零）、模板/静态 ODO 对象大小写一致、FILLER-only ODO 模板判定、parse 声明补循环性能、render 别名优先级确定性、implementation 文档同步。测试 1511 → 1515。 |
| `0.1.25` | 2026-12-15 | 第二十二轮评审（收敛）：模板布局裸路径/裸名 ODO 键保真、模板 surplus parse/render、模板重编译失败 render 保留键、HFP COMP-2 等价拼写原字节、10000 位十进制上限文档。测试 1506 → 1511。 |
| `0.1.24` | 2026-12-15 | 第二十一轮评审（收敛）：长十进制尾随零规范化与 10000 位显式上限、HFP 精确文本 render 保留、无符号非零负号半字节、IEEE NaN canonical、ODO 模板声明名/歧义/富余键/table 列/计数错误、count0 重复字段校验、自由格式 88 列表定长误判、count>1 展开性能、限定 FILLER 拒绝、CLI 用法换行。测试 1493 → 1506。 |
| `0.1.23` | 2026-12-15 | 第二十轮评审（收敛）：HFP COMP-2 `__float_hex` 精确十进制编辑、render 非 JSON 浮点文本保持字符串、表格/JSONL 同形、无符号负零旁路、strict 解码挂载体、嵌套表格区间复制、ODO count≤1 性能与 count0 短路、自由格式 6 位数字误判、`DEPENDING ON FILLER` 拒绝、CLI big-ODO 模板。测试 1482 → 1493。 |
| `0.1.22` | 2026-12-15 | 第十九轮评审：HFP COMP-2 的 JSONL 条件旁路与精确文本保留、`__float_hex` ±0 符号编辑、无符号 COMP-3 负零归一、NaN 固定位模式、ODO 实际 count 预算与表区间相交拒绝、FILLER 增量预算、同名 01 拒绝、撤回 REDEFINES 层号相等要求（改回同父）、固定格式 D 调试行注释、`,` / `;` 分隔符、编辑型 digit-position（0 不算/P 算）、render 旁路按字段类型门控、合成键对账同源、保留键消息转义。测试 1467 → 1482。 |
| `0.1.21` | 2026-12-15 | 第六轮评审（四面并行）：解析期补齐裸 `SIGN` 拒绝、行首小数 `VALUE .5` 接受、自由格式数字字面量不再误判定长、88 未知 token 报错、ODO 目标必须是独立无小数数值基本项、REDEFINES 层号校验；布局补齐 count=1 SYNC 组尾部 slack、FILLER 摊平预算（含 `FieldSpec.has_occurs` 新字段）、手建 PIC 自洽漏口；数值补齐 IEEE32/HFP short/long 的十进制一次舍入（BigInt）、浮点文本文法收紧、非有限文本仅限浮点字段；JSONL 旁路裸名仅第一项、错误消息控制字符转义；verify 混合 ODO 覆盖区间；表格 C1 转义与组合符宽度。测试 1448 → 1467。 |
| 未发版（第十七轮） | 2026-12-14 | 第五轮评审的文档收口。**数值桥**：`Decimal` → COMP-1/COMP-2 改走规范十进制文本一次正确舍入（`Decimal::from_parts(1,23)` = `3b282db34012b251`，与 JSONL `1e-23` 同字节）；38 位系数上限改到 scale 对齐之后判（`PIC 9(31) COMP-3` 收 `1.000…0`）；COMP-2 有限字面量上溢报 `value overflows COMP-2`。**编辑型 / BWZ / JUSTIFIED**：numeric-edited 只接受文本单元格（数值单元格报 `TextNotEncodable`）；带符号 BWZ 的 `-0` 写全 `0x40`（decode 的非空格零形态仍原样写回）；非字符项上 `JUSTIFIED LEFT` 解析期拒绝。**布局 / 渲染 / 索引**：手建 `FieldSpec` 的组级 SYNC 在 `compile_layout` 下传（`group_usage` 仍只供 parser）；`find` 查表全 miss 后线性扫描兜底；`render_jsonl` / `render_table` 跳过越界字段；`render_table` 对手建 `occurs > 1` 逐元素展开；`render_jsonl` 与 `__nibbles` / `__float_hex` 按 `PATH(i)` 逐元素。**解析 API**：`parse_pic_clause` 大小写不敏感并补录条目。**文档订正**：`InvalidNational` 的「奇数字节」触发不可达；EBCDIC `0x00..0x3F` 不是纯 C0；`JUSTIFIED RIGHT` 全空白 decode 返回 `""`；`decode_record_ordered` 列数措辞。 |
| 未发版（第十六轮） | 2026-12-14 | 第四轮评审的文档收口。**公开 API**：`compile_layout_with_counts(_mode)` 公开、`LayoutIndex` + `RecordLayout.index`、`DecodeError::InvalidRecordLength`、`decode_records(..., whole_record_bytes?)`（默认只挂空洞载体）。**布局**：ODO 重编译保留 `float_mode`；多个 `01` 的第 2 个起登记为视图；手建 `PicClause` 的 `digits`/`scale`/`storage_digits` 必须自洽（负宽度同一条 `checked_pic_width`）；`find` 改查预存索引（四步判据不变）。**数据面**：`decode_record_ordered` 列数按静态 `layout.fields` 的 `occurs` 展开计（ODO 收缩时置 `Null`）；`roundtrip_check` 的 cover 用实际布局长度；空数据 → `RecordTooShort`；`hfp_decode_short/long` 短输入返回 0；NATIONAL 代理对在 encode 侧归 `InvalidNational`。**显示 / JSONL**：表格 `Null` 印 `<null>`、COMP-1/2 的 `Text` 与 JSONL 同形、ODO 富余键不再被 `render_jsonl` 删除、手建 `occurs>1` 的 `PATH(i)` 键可解析、坏 JSON 带行列位置、重复键改由 `@json.parse(reject_duplicate_keys=true)` 预筛（转义拼写仍判重）、超范围指数不再静默变 0、encode 第二阶段错误带行号、wasm-gc 上 `--record-length` 真丢字节时拒绝输出 |
| `0.1.18` | 2026-12-13 | 第十五轮评审（深水第二轮，18 条代码缺陷 + 文档收口）。**解析期收窄**：`SIGN` 语法按 IBM 收窄到 `SIGN [IS] {LEADING\|TRAILING} [SEPARATE [CHARACTER]]`（裸 `SEPARATE` 与错序写法拒绝）；编辑型 PIC 上写任何 `SIGN` 拒绝；`88` / `66` 条目缺句点拒绝并点名级别号；`88` 不写 `VALUE` 拒绝；组项上的 `VALUE` 拒绝；编辑型 PIC 的位置判据补齐（`P` 连续段 / 至少 1 个数字位 / 逗号在小数点左侧 / `+`- 一段同字符在最左或最右端）；`DEPENDING ON` 的目标必须唯一解析且不可变址。**合法面变宽**：限定名（`REDEFINES R.G.A` / `DEPENDING ON R.G.CNT` / `RENAMES`）可用。**数据面**：`decode_record_ordered` 与 `decode_record` 同语义（重定义视图解不出即 `Null`）；浮点 `-0` 在 `render_table` / `to_display` / `Show` 上保真；`RecordLayout::find` 的查询域写成四步规则；`FieldSpec.occurs_depending_on` 与 `ConditionName.parent` 改存唯一绝对路径（值语义变更）；`SyncSummary` 新增 `inserted_slack`、新增 `layout_sync_warning_for`，SYNC 的 `NOTE:` 按「有没有真的插入 slack」分两支；组级 `OCCURS` 里 FILLER 的 SYNC 计数按祖先前缀的展开倍数。**JSONL / 报告**：重复 JSON 键解析期拒绝；`render_jsonl` 对同一行幂等、数值类字段再渲染仍是 JSON number、ODO 重编译失败时不编造 `null` 键；编辑型 TYPE 列回放源模式串。**CLI**：`--out` 补内容同一性判据；ODO 上 `--record-length` 的警告与 `verify` 的覆盖区间改用该记录的实际布局长度；`decode` 不再用记录级错误替换文件级错误；未知子命令带 `--help` 报 `unknown subcommand` |
| `0.1.17` | 2026-12-13 | 第十四轮评审（拒收面扩张为主，一条合法面变宽）：重复的 `JUSTIFIED` / `BLANK WHEN ZERO` 子句改为解析期拒绝；残缺的 `BLANK` / `BLANK WHEN` 不再被当成完整子句；numeric-edited `PIC` 配数值 `USAGE` 拒绝；字符类 PIC（`A`/`X`/`N`）里的 `S` / `V` / `P` 拒绝；`OCCURS ... DEPENDING ON` 的目标名必须真实存在；自由格式里行首的负数 `VALUE` 字面量改为**合法**。数据面：非零浮点字面量塌成 0 一律报错（HFP 与 IEEE 两侧）、`Decimal` 的极端 scale 落成真 denormal 或报错、无符号字段的符号半字节收敛到 10/12/14/15（B 与 D 同判据）、>38 位数字字面量的守卫只作用于定点字段。报告面：SYNC 逐行标注改按「起点前一字节是否被非视图字段覆盖」判、`affected_leaves` 按展开后的叶子出现次数计、TYPE 列宽 `max(16, …)`、非 BMP 宽字符记 2 列。CLI：`--out` 补 Win32 语法归一（尾随空格/尾随点/`\\?\`/盘符相对）、`--help` 在键位上生效、`--float-mode` 六种拼写与 `decode --format` 默认值写进文档、wasm-gc 上 Advisory 的落点按 `has_stderr || !machine_output` 订正 |
| `0.1.16` | 2026-12-13 | 第十二轮评审（范围升降各三条）：`VALUE` 的 10..18 位整数字面量不再被误判为超长级别号；`OCCURS ... DEPENDING ON` **缺 identifier**（`DEPENDING ON.`）改为解析期报错（旧实现静默退化成定长；「目标名写错但存在与否」这一半是 0.1.17 才拒的）；序号区 5 位/右对齐与列 7 `/` 的定长文件走失败兜底；`BLANK WHEN ZERO` 在字符项上改为拒绝；`CR`/`DB` 重复或不在最右端改为拒绝；`Numeric` 的 scale 域按类别推导（`COMP-3` 到 31），编辑型跳过；JSONL 有效数字 >38 位改为拒绝该行（旧实现经 `Double` 静默舍入） |
| `0.1.13` | 2026-12-12 | 第九轮评审（使用面）：`encode --out` 撞输入文件由「exit 0 覆盖」改为用法错误（exit 2）；`PIC X/A` 的宽度越界与 cp037 表外字符归入 `TextNotEncodable`；ODO 计数越界的偏移改报计数项自身；`layout` 长记录名标题行不再粘连；写失败文案带路径 |
| `0.1.12` | 2026-12-12 | 第八轮评审：NATIONAL 码元结构错误独立为 `InvalidNational`（不再误报 "invalid numeric"）；错误面表同步；独立 oracle 复核（cp037 256/256、350 条随机记录往返/取值 0 失配） |
| `0.1.11` | 2026-12-11 | 系数改为任意精度十进制：`COMP-3` 20..31 位值全量支持；`COMP-5` 8 字节无符号满量程（到 2^64−1）支持；表示层上限 38 位显式声明 |
| `0.1.10` | 2026-12-10 | 重复子句、level-77 记录长度、JSONL 错误面收口 |
| `0.1.9` | — | 三条静默错值修复 |
| `0.1.8` | — | — |




