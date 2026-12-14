# 字节保真（Byte Fidelity）

这份文档回答一个问题：**`decode → encode` 凭什么说"逐字节无损"？原始表示里哪些信息必须被保留，哪些必然会丢？**

审阅意见里那条「逐字节无损往返也缺少原始表示的信息保留说明」指向的正是这里。结论放在最前面：

> **数值对了不等于字节对了。** 同一个 COBOL 数值在存储层有多种合法字节写法。
> 若解码时不把「原始字节长什么样」带出来，编码就只能按自己的偏好重写，
> 于是往返从「逐字节无损」退化成「数值无损」——而后者对主機数据交换是不够的：
> 校验和、`MEMCMP` 比对、增量同步、原样回写都依赖字节一致。

---

## 1. 保真的定义

本项目承诺的往返性质分两级，**测试分别覆盖**：

| 级别 | 性质 | 保证 |
|---|---|---|
| **L1 字节级** | `encode(decode(bytes)) == bytes` | 对**本项目支持的所有字段类型**成立，`verify` 子命令与 `fidelity_test.mbt` 逐条锁定 |
| **L2 数值级** | `decode(encode(v)) 的数值 == v` | 对**新建值**（无字节来源）成立；符号写法按文档默认规则 |

唯一的精度例外写在下面第 5 节（`COMP-2` 尾数超出 `Double` 精度）：**数值**可能合并，但字节由 `FloatRaw` 旁路保真，L1 不受影响。

---

## 2. 同一个数值，多种合法字节

这是「同值不同符号字节」的核心事实，也是审阅意见要求给案例的地方。

### 2.1 packed decimal（COMP-3）

符号半字节（末字节低 4 位）的合法集按 IBM「Sign representation of zoned and
packed-decimal data」是 **A/C/E/F 正、B/D 负**；decode 全部接受并记住原始值：

| 符号半字节 | 含义 | 谁写的 |
|---|---|---|
| `0xA` / `0xC` / `0xE` / `0xF` | 正 | `0xC` 最常见，`0xF` 是无符号字段的约定写法 |
| `0xB` / `0xD` | 负 | 两种负号写法，decode 都接受 |

于是 `PIC 9(4) COMP-3`（3 字节）里的数值 **1234** 有两种合法字节：

```
01 23 4C    填充半字节 0 + 正号 C
01 23 4F    填充半字节 0 + 正号 F
```

**两种写法数值都是 1234**，字节互不相同。若解码只记下「1234，正」，编码时按默认规则写 `01 23 4C`，那么使用另一正号的输入往返后就**变了字节**。

本项目用 `Decimal.sign_nibble` 保存实际读到的 C/F 正号，编码时原样写回。偶数位字段的 `pad_nibble` 固定为最左半字节零；`F` 或其他非零填充不属于受支持的 IBM 格式，解码时拒绝。测试 `fidelity_test.mbt` 验证两种正号各自往返，`packed_standard_test.mbt` 验证标准对齐与非法填充。

### 2.2 zoned decimal（DISPLAY 数值）

`PIC S9(3)` 的符号覆盖末字节**高**半字节（`SIGN IS TRAILING`，默认）或首字节高半字节（`SIGN IS LEADING`）：

```
F1 F2 C3    123，末位符号 C（最常见）
F1 F2 F3    123，末位符号 F（未符号化写法，同样合法）
F1 F2 D3    -123，末位符号 D
```

同样是「数值相同、字节不同」。`SIGN IS TRAILING SEPARATE` 则完全换一种布局：符号独占一字节（EBCDIC `0x4E` 是 `+`、`0x60` 是 `-`），数字字节一律 F 区：

```
F1 F2 F3 4E    123，符号字节 +（SIGN IS TRAILING SEPARATE）
4E F1 F2 F3    123，符号字节 +（SIGN IS LEADING SEPARATE）
F1 F2 F3 60    -123，符号字节 -
```

三种符号布局（内嵌 TRAILING / 内嵌 LEADING / SEPARATE）各有测试。**写这种布局必须
把位置词写全**（0.1.18）：IBM 的语法是 `SIGN [IS] {LEADING|TRAILING}
[SEPARATE [CHARACTER]]`，裸 `SIGN SEPARATE` / `SIGN IS SEPARATE` 解析期拒绝
（`SEPARATE` 只说明符号独占一个字节、不说明它在哪一头，字节布局无从确定）。

### 2.3 浮点：HFP 的符号位与 ±0

IBM HFP 没有 IEEE 那种「负零是特殊值」的语义，但**符号位仍然存在**，所以 `+0` 与 `-0` 字节不同：

```
00 00 00 00    +0.0（COMP-1）
80 00 00 00    -0.0（COMP-1）
```

本项目保留符号位，让这两者各自往返（否则 `-0` 会被改成 `+0`）。COBOL 在比较语义上区分 `+0` 与 `-0` 的场合（例如某些 `IF` 条件），这个区别是可观察的。

**显示面也必须保住符号（0.1.18）**：字节对了、JSONL 也写了 `-0`，但 `render_table` /
`CellValue::to_display` / `Show` 曾经把 `-0` 印成 `0` —— 于是同一份数据
`decode --format jsonl` 给 `-0`、`decode --format table` 给 `0`，报告与正文互相矛盾。
现在三处都印 `-0`（实测 `C1 80 00 00 00` → 表格 `A   -0`）。回归：
`src/review15_d3_neg_zero_display_test.mbt`。

### 2.4 浮点：HFP 与 IEEE 的字节完全不同

同一个 `1.5`：

```
41 18 00 00    IBM HFP（COMP-1，4 字节）
3F C0 00 00    IEEE 754 binary32
```

这不是"精度差异"，是**两种格式**。所以 `--float-mode` 必须显式声明（见 README「目标标准与兼容范围」）。误读不报错、只给错值——`41 18 00 00` 按 IEEE 读是 `9.5`，测试里有这条交叉误读的断言。

---

## 3. 哪些信息必须被保留

| 信息 | 载体 | 不保留会怎样 |
|---|---|---|
| 符号半字节（`C` / `F` / `D`） | `Decimal.sign_nibble` | `F` 正号被改写成 `C`，字节不一致 |
| **数值的负零**（zoned / packed） | `Decimal.negative` + `__nibbles.sign` | `-0` 变 `+0`：`F0 F0 D0` → `F0 F0 F0`、`00 0D` → `00 0C` |
| **`BLANK WHEN ZERO` 的非空格零形态** | `Decimal.sign_nibble`（全空格零为 `None`） | `F0 F0 F0` / `F0 F0 C0` / `F0 F0 F0 4E` 被改写成 `40 40 40` / `40 40 40 40` |
| packed 前导填充零 | `Decimal.pad_nibble` | 偶数位字段必须在最左补零；非零填充拒绝 |
| 浮点符号位（含 ±0） | `Decimal` / `Float` 的符号 | `-0.0` 变 `+0.0` |
| 浮点格式（HFP / IEEE） | `RecordLayout.float_mode` | 数值完全错误 |
| 字段宽度与偏移 | `FieldLayout`（布局层算出） | 记录错位 |
| `FILLER` 占位 | 布局层推进游标，但不进输出 | 后续字段全部偏移错 |
| **REDEFINES 尾部空洞**（只有重定义视图覆盖、且该视图解不出的字节） | `__tail_hex` + `__tail_gap`（JSONL 旁路）/ `__record_bytes`（内存路径） | 这一行被**拒绝**（`InvalidBypass`，`exit 1`，不产出文件）；编辑后快照被写到错误偏移 |
| **FILLER 中部空洞**（FILLER 区与叶子字段之间的裂缝） | `__filler_hex` + `__filler_gap`（JSONL 旁路）/ `__record_bytes`（内存路径） | 同上：拒绝，而不是把 `C3 C4` 补成 `40 40`（CB-20-3 之前才是静默补空格） |
| **`JUSTIFIED RIGHT` 的对齐方向** | `PicClause.justified_right` | 右对齐字段被写成左对齐：`"AB"` 落盘成 `C1 C2 40 40 40`（应 `40 40 40 C1 C2`），主机读出的值变成 `"AB   "` |
| **`JUSTIFIED RIGHT` 的尾随空格**（补齐在左侧，尾随 0x40 / `00 20` 是数据） | 右侧 `FieldLayout` 不裁切：`decode` 对 JR 字段不 trim；**全空白例外**：整个字段都是 `0x40` / `00 20` 时 `decode` 归一为 `""`（decode 有意为之） | `40 C1 C2 40 40` 被读成 `" AB"` 再右对齐重排成 `40 40 40 C1 C2`（L1 违约，2026-11-21 修复）；NATIONAL 同形 |
| **旁路键在 JSONL 文本里的存活** | `render_jsonl` 对同一行**幂等**（0.1.18） | `render(parse(render(decode(x))))` 把 `__*_hex` / `__*_gap` 整块丢掉，第二次输出再喂 `encode` 被 CB-20-3 判成「数据缺失」并 `exit 1` —— 同一份数据两次导出不再逐字节相同 |

**批量入口的载体只带空洞字节（2026-12-14）**：`decode_records` 默认
（`whole_record_bytes=false`）不再给每行复制整条 `__record_bytes`，只挂
`__tail_hex` / `__filler_hex` 与配套 `__tail_gap` / `__filler_gap`；布局没有静态
空洞时一个都不挂。两套载体对 `render_jsonl` 与 `encode_record` 等价（同一份
40004 B × 5000 行数据输出 JSONL 逐字节相同，`decode` 全链路峰值少 201 MB）。
单条入口 `decode_record` / `decode_record_strict` / `roundtrip_check` 仍挂整条
`__record_bytes`；需要旧形态的调用方传 `whole_record_bytes=true`。回归：
`src/review16_d7_gap_carrier_test.mbt`。

**负零为什么单独列一行**：整数型的 `0` 与 `-0` 数值相等，但 zoned / packed 的符号半字节不同，字节也就不同。走 `decode → JSONL → encode` 时，文本这一环靠不住——JSON 的数字是 double，`-0` 经核心 JSON 词法后原文不保留，放手写的 `-0` 也可能被折叠成 `0`。所以 **JSONL 里的 `__nibbles.sign` 是符号的权威来源**：`0xD` 就是负号，**系数为 0 且文本是负零（`-0`）或缺键时**同样生效。修复前这条旁路只被当作"写回哪个半字节"的提示，`decode` 出 `-0`、`encode` 回 `+0`，而 `verify`（内存路径，`Decimal.negative` 没丢）还报 `byte-identical roundtrip` —— 两条路径互相矛盾。回归测试在 `src/negative_zero_test.mbt`，同时锁定文本链路与 `verify` 两条路径的结论一致。

**「系数为 0」的边界要写清**（CB-22-5，2026-11-27 审计）：`sign` 只在 decode
够得着的那三档上与文本一一对应，两端在**自己能产出的组合**上一致，但手写的
JSONL 可以构造出 decode 从不产出的组合 —— 那一档由字段值说了算：

| 手写 JSONL | 写出 | 谁赢 |
|---|---|---|
| `{"R.A":-0,"__nibbles":{"R.A":{"sign":13}}}`（或 `null`） | `F0 F0 D0` | `sign` |
| `{"R.A":0,"__nibbles":{"R.A":{"sign":13}}}` | `F0 F0 C0` | **字段值**（正零就是 C，`sign=13` 被忽略） |

decode 三档实测：`C0 → {"R.A":0,"sign":12}`、`D0 → {"R.A":-0,"sign":13}`、
`F0 → {"R.A":0,"sign":15}` —— 不产出「正零 + `sign=13`」，所以这不构成字节
保真缺口；但「`0xD` 系数为 0 时同样生效」的说法只对**负零**成立，照上表读。
回归：`src/zero_sign_nibble_matrix_test.mbt`。

**`__nibbles` 只属于 zoned / packed**：只有 `PIC 9(n)` 的 DISPLAY（zoned）
与 `COMP-3`（packed）在存储层有符号半字节/填充半字节。落在文本、NATIONAL、
编辑型、COMP 二进制或 COMP-1/2 字段上的 `__nibbles` 是**损坏/错位**，
`parse_jsonl_row` 报 `does not match any field`，不会把文本强行解析成
`Decimal`（否则 `PIC X(5)` 的 `"00012"` 会被静默写成 `"12"`）。回归：
`src/jsonl_nibbles_field_type_test.mbt`。

**`sign` 的域按字段符号性收敛**：`__nibbles.sign` 在 `0..15` 内取值，**10 / 12 /
14 / 15（A / C / E / F）是正号、11 / 13（B / D）是负号**；负号**只能落在带符号
字段上**（2026-11-15 审计；0.1.17 把 11 与 13 收进同一判据）—— 无符号字段
（`PIC 9` / 无符号 COMP-3）的 decode 恒拒负号，它可能产出的合法符号只有
**10 / 12 / 14 / 15**，所以 `sign=11` 与 `sign=13` 一样不是 decode 的输出，
`parse_jsonl_row` 报：

```
__nibbles['R.B'].sign 11 (B, negative) applies only to signed fields: decode never writes a negative sign nibble for PIC 9 / unsigned COMP-3 (legal signs there are 10 (A), 12 (C), 14 (E) and 15 (F))
```

静默收下时两条下游都不对：无符号 zoned 会被 encode 的「-0 归零」分支静默翻回 F
（旁路声明的字节事实被吞、exit 0），无符号 COMP-3 会写出 decode 自己拒收的
`00 0D`（verify exit 1）—— encode 的输出脱离了 decode 可能的输出集合。
**有符号字段上 11 与 13 都是字节真值**：本行没给值时
`{"__nibbles":{"R.A":{"sign":11}}}` 写出 `F0 F0 B0`（旧实现静默改成 `F0 F0 C0`）；
给了非零值时字段值赢（`sign` 被忽略，见下面 CB-22-5 的表）。
回归：`src/jsonl_sign_unsigned_field_test.mbt`、`src/review14_c2_sign_nibble_b_test.mbt`。

**`BLANK WHEN ZERO` 的零形态**：该子句描述「值为 0 时**写出**全空格」，
但记录里也可能出现非空格写法的零（`F0 F0 F0`、`F0 F0 C0`、
`F0 F0 F0 4E`）。decode 接受它们，encode 就必须原样还回去：全空格零的
`Decimal.sign_nibble` 为 `None`（写回空格），非空格零带 `Some(F|C)`
（带原始零形态走普通 zoned 编码）。只按「系数为 0」写空格会让
`decode → JSONL → encode` 静默改字节，并让 `verify` 报 mismatch。
回归：`src/blank_when_zero_zero_form_test.mbt`。

**`BLANK WHEN ZERO` 对负零（第五轮评审）**：手写的 `{"R.A":-0}` 现在同样写全
`0x40`（`PIC S9(3) BLANK WHEN ZERO` → `40 40 40`，旧实现在带符号字段上写
`F0 F0 D0`）；decode 读到的非空格零形态（`F0 F0 D0` / `F0 F0 F0` /
`F0 F0 F0 60` 等）仍按 `sign_nibble` 原样写回。回归：
`src/review17_n5_bwz_signed_zero_test.mbt`。

**视图编辑与空洞几何旁路**：`__tail_hex` / `__filler_hex` 是 decode 时的
字节快照，配套的 `__tail_gap` / `__filler_gap` 是这些字节**原来在记录的哪个
区间**（`[[6,10]]`，左闭右开）。带几何时 encode 按绝对位置映射：只回填当前
仍是空洞的位置，已被字段值覆盖的位置丢弃（编辑优先）。

只有字节、没有几何（2026-11-12 之前的 JSONL）时行为不变，但能力有限：长度
既不等于当前空洞、也不等于「全视图不写」的超集空洞时，按损坏报
`InvalidBypass`；而长度恰好等于超集长度时，快照会按超集起点摊开——快照当初
只覆盖后半段的话，字节就被写到错误偏移上（静默错位，B1 之前存在）。带几何
的行没有这个问题。

回归：`src/jsonl_bypass_edit_test.mbt`（视图编辑优先）、
`src/jsonl_gap_geometry_test.mbt`（几何：decode 写出区间、两种编辑形态、
旧 JSONL 行为不变、损坏几何报错）。

`FILLER` 那条值得单独说：它**占字节但不产值**，所以解码结果里没有它。字节保真由两条旁路承载（P1-2 修复后）：`verify`（内存路径）通过宽容解码附带的 `__record_bytes` 把 FILLER 区原样写回；`decode → JSONL → encode` 路径通过 `__filler_hex`（中部 FILLER 区，与 `__tail_hex` 同一手法）把这段字节带回编码器。JSONL 输出里仍然**不出现** FILLER 字段——旁路键是保留键，不是字段。

**全 `0x40` 的空洞也写旁路键（CB-27，2026-11-29）**：此前 `__filler_hex` /
`__tail_hex` 对「全空格」的空洞不写（理由是「未赋值工作存储区惯例，不携带
信息」）。这条规则与下面那段 CB-20-3 叠在一起就自相矛盾：encode 把「没有载体」
判成**数据缺失**并报错，而 decode 的合法输出恰恰不带这个键 —— 于是

```text
05 A PIC X(2).  05 FILLER PIC X(2).  05 B PIC X(2).     数据 C1 C2 40 40 C5 C6
$ copybook decode --copybook fill.cpy --data fill.dat          # exit 0
{"R.A":"AB","R.B":"EF"}
$ copybook encode --copybook fill.cpy --json out.jsonl --out rt.dat
encode: invalid bypass key: hole bytes have no carrier: 2 byte(s) at [2,4) ...   # exit 1
```

而同一份数据 `copybook verify` 报 `byte-identical roundtrip`（内存路径有
`__record_bytes`）。FILLER 区填空格是真实 copybook 的常态，所以「JSONL 路径的
L1」在实际数据上一直是假的。现在空洞字节一律带出，于是「缺这个键」重新成为
一个确定信号：只可能来自删键 / 手写 / 过滤。回归：`src/filler_fidelity_test.mbt`、
`src/redefines_tail_test.mbt`、`src/gap_combo_test.mbt`、`src/all_filler_test.mbt`
（四条都断言「键在 + 往返逐字节一致」）。

**旁路键被整块摘掉时不再静默补空格（CB-20-3，2026-11-28）**：`0x40` 是合法
空格，所以「缺快照就写 `0x40`」产出的记录在字节层面看着正常，下游无法发现
丢了东西。现在 encode 对「空洞非空、三把载体一个都没有、且没有字段值覆盖那
几字节」报 `InvalidBypass`（`exit 1`）。手写 JSONL、外部工具过滤 `__` 键、
或只保留了 `__filler_*` / `__tail_*` 里的一半，都会命中这条。要「未赋值
存储 `0x40`」就必须**显式**写空几何（`"__tail_gap":[]` + `"__tail_hex":""`），
那是调用方在声明「这里确实没有原始字节」。两条路在输出上同形，差别只在
调用方有没有说清楚 —— 判定权交给它，编码器不替它猜。回归：
`src/missing_bypass_key_test.mbt`（4 条，含不误伤的三组对照）。

---

## 4. 默认写法（无字节来源时）

调用方自己构造的 `Decimal`（`Decimal::from_parts`）没有原始字节信息，编码按**文档化的默认规则**写。这是契约，有测试锁定：

| 场景 | 默认符号 |
|---|---|
| packed，有符号（`PIC S9(n) COMP-3`），正 | `0xC` |
| packed，有符号，负 | `0xD` |
| packed，**无符号**（`PIC 9(n) COMP-3`），正 | `0xF`（IBM 标准约定，不是 `0xC`） |
| zoned，**有符号**正（`PIC S9(n)`） | `0xC`（`PIC S9(3)` 值 123 → `F1 F2 C3`；旧版这张表写的 `0xF` 是错的，那是无符号 zoned 的写法） |
| zoned，负 | `0xD` |
| zoned，**无符号**（`PIC 9(n)`），正 | `0xF`（标准未符号化形态；但读到末字节 `0xC` 区号时**原样保留**——主机实务常见同一份数据按 `S9` 与 `9` 两种 copybook 解释，`F1 F2 C3` 也是合法字节。decode 对这种情况产出 `Decimal` 并带 `sign_nibble=C` 走 `__nibbles` 旁路，而不是丢进 `Int`；`0xF` 区号仍走 `Int`，普通数据的 JSONL 形态不变） |
| packed 填充半字节 | `0x0` |
| 文本不足宽度 | 补空格 `0x40` |

实测（0.1.17 复核）：`PIC S9(3)` ← `{"R.A":123}` 落盘 `F1 F2 C3`，`PIC 9(3)` ←
`{"R.U":123}` 落盘 `F1 F2 F3`。有符号字段上 `__nibbles.sign` 给 10 / 14 / 15 时
写出 A / E / F 正号形态（`F0 F0 A1` / `F0 F0 E1` / `F0 F0 F1`）；给 11 / 12 / 13
而字段值是正数时由**字段值**决定（都是 `F0 F0 C1`）。

注意「无符号 packed 用 `0xF`」这条：**默认写 `0xF`，但读到 `0xC` 时原样保留**。两者不矛盾——默认值是"我造值时的选择"，保真是"我照抄记录里的字节"。

### 4.1 空串不是零（A2，2026-11-12）

以上默认写法的前提是「这个字段**确实没有值**」。在 JSONL 输入里，**空串
`""` 声明的是「本行没有给这个字段值」**，与 `null` / 缺键同义，因此：

- 它**不会**被当成 0 去套用默认写法。数值字段的 `""` 在没有覆盖时报
  带字段路径的 data error（CLI `exit 1`），浮点字段同理 —— 否则「我没给
  这个值」会被静默变成一个具体的数，与「绝不静默修正」冲突。
- 浮点字段有 `__float_hex` 旁路时，`""` 让旁路胜出：按原始字节写回。
  这是 `decode → 把浮点值清空 → encode` 逐字节不变的前提（缺失时曾经
  被 `parse_double` 的异常兜成 `0.0`，进而把旁路误判成陈旧快照、写出
  整片 `0x00`）。
- **显式零仍写真正的零字节**：`0` / `0.0` / `"0"` → +0（HFP `00…`、
  IEEE `00…`），`"-0"` → 负零（符号位 + 全零尾数，见 §2.3 的 ±0 约定）。
  把值清空和把值设成 0 是两件事，实现必须区分。
- **`REDEFINES` 视图上的浮点项另算**（0.1.16）：视图本身的值是 `null` / `""` /
  缺键时，按 API.md §6.2「视图不写」处理 —— `__float_hex` 里对应的条目**不再**
  把这个视图物化成 `FloatRaw`。旧实现会把「视图为空」读成「视图要按原始字节写
  回」，于是同一段字节上的**主视图编辑被静默丢弃**、写回 decode 时的旧字节，
  `exit 0` 零提示。非视图浮点字段的「空值让旁路胜出」行为不变。
  对应回归：`src/review13_float_view_null_wbtest.mbt`。
- **文本字段不受影响**：`PIC X` / `PIC N` 的 `""` 是合法值 —— 若干空格
  （`0x40` / `0x0020`），既有测试锁定，行为不变。

对应回归：`src/empty_string_no_value_test.mbt`（11 条，覆盖 HFP 与 IEEE
两种 `--float-mode`）。

---

## 5. 精度边界与旁路机制

### 5.1 `COMP-2` 的 56 位尾数（CB-21：已由旁路消除）

IBM HFP 的 `COMP-2` 尾数是 **56 位**，比 IEEE `Double` 的 53 位多 3 位：

- **`Double` → HFP `COMP-2` 编码：精确**（`S << w` 是移位，无舍入）
- **HFP `COMP-2` → `Double` 解码：尾数低 3 位非零时按最近偶数舍入**

**但这不再影响 L1。** 早先版本在这里承认「字节级往返对 COMP-2 不成立」，与 L1 的「所有支持类型」措辞自相矛盾（这正是复审驳回的第二条理由）。修复方式是照 `__nibbles` 的同一手法加一条旁路：

| 环节 | 行为 |
|---|---|
| decode | 尾数低 3 位非零 → 产出 `FloatRaw(近似值, 原始 8 字节)`；低 3 位全零 → 普通 `Float`（`Double` 能精确承载，不加负担） |
| encode | 见到 `FloatRaw` 且原始字节长度与字段一致 → **原样写回原始字节**，不重新计算 |
| JSONL | 保留键 `__float_hex`：`{"R.D":"4180000000000001"}`，`parse_jsonl_row` 还原成 `FloatRaw`；低 3 位为 0 的 `Float` 若经最短十进制按 56 位重算会改变字节，render 也**条件性**补挂 `__float_hex`（0.1.22） |

于是 `41 80 00 00 00 00 00 01`（F = 2^55+1）经 `decode → JSONL → encode` 逐字节恒等，`verify` 报告 `byte-identical`。**0.1.22 起**：`Float` 值的原字节在「`Double` 最短十进制 → 精确 56 位 HFP 舍入」后会变时也写 `__float_hex`（例如 `01 80 00 00 00 00 00 00` = 2^-253）；能正常还原的常见值（1.0、8.0 等）仍不写，输出不变。解析输入的精确十进制文本（含指数形态）在 render 中保留原文，不再缩成 binary64 最短表示。

`FloatRaw` 的原样写回不限于 HFP：HFP 用它承载超 `Double` 精度的尾数与非规范零，IEEE 用它承载 NaN / ±Infinity 的符号位和 payload。两种模式都通过 `__float_hex` 走 JSONL；`layout.float_mode` 保证同一次 decode/encode 使用同一种解释。**JSONL 本身不携带模式**：把 HFP 下 decode 出来的 `__float_hex` 用 `--float-mode ieee` 编码回去是「按数值重编码」（旁路键被丢弃、字节会变），跨模式复用一份 JSONL 时这一点必须自己确认。

**仍然存在的边界**（不影响 L1，但与数值精度有关）：主机的两个不同 COMP-2 值若只差尾数低 3 位，读成 `Double` 后数值会合并。`.f` 字段本身是近似值，精确值以 `__float_hex` 为准。这是 `Double` 类型表达能力所限，不是实现缺陷。

### 5.2 `COMP-1` 的 24 位尾数

`COMP-1` 尾数 24 位 < 53 位，**双向都精确**，无丢失，也不挂旁路。


### 5.3 HFP 的范围边界

| 边界 | 值 | 处理 |
|---|---|---|
| 最小可表示（新值编码） | `2^-260`（`16^-64 × 2^-4`） | 更小则下溢，**报错**（不静默截断） |
| 最小可表示（原始数据） | COMP-1 `2^-280` / COMP-2 `2^-312`（尾数最低位为 1 的未规格化值） | decode 接受并原样写回；不重新规格化 |
| 最大可表示 | `(1 - 2^-56) × 16^63 ≈ 7.24e75`（约 `2^252`；上界字节 `7F FF FF FF FF FF FF FF`） | 更大则上溢，**报错** |
| `NaN` / `±Infinity` | 不存在 | 编码时**报错**，不写垃圾字节 |

超界字节若带原始字节旁路（`FloatRaw`），`encode` 原样写回而不报错——这是 CB-21 的结果：能一字不差还回去，就没有理由拒绝。报错只发生在**新建值**（无原始字节）上。

**「非零但塌成 0」是报错，不是静默写零**（0.1.17，第十四轮评审）：`1e-400` 在
HFP 下小于 `2^-260`、在 IEEE binary64 下小于 `2^-1074`（最小非零 denormal），
两种模式都「舍入成 0」。旧实现 `exit 0` 并写出 `00 00 00 00` —— 一个非零的数被
静默换成 0，而两条往返路径都不会报警（这一行没进过 decode，`verify` 看不见它）。
现在两侧都在编码前拦下：

```
$ copybook encode --copybook app.cpy --json rows.jsonl --out out.dat   # {"R.F1":1e-400}
encode: invalid numeric at offset 0: value is smaller than the smallest IBM HFP magnitude (2^-260): the literal is nonzero but rounds to zero before IBM HFP encoding   # exit 1
$ copybook encode ... --float-mode ieee                                 # 文案换成 smallest IEEE binary64 magnitude (2^-1074)
```

同一判据覆盖库层的 `Decimal`（`Decimal::from_parts`）：`|scale| <= 308` 按最近偶数
一次正确舍入（第五轮评审改为走规范十进制文本交给 `@string.parse_double`，不再用
`pow10` 循环累乘；第十八轮起，IEEE binary32 与 HFP short/long 目标直接从十进制
有理数用 BigInt 做一次正确舍入，避免经 binary64 的二次舍入；文本先去尾随零，
有效数字超过 10000 位显式报错；`Decimal::from_parts(1, 23)` 的 IEEE COMP-2 为 `3b282db34012b251`，
与 JSONL `1e-23` 同字节），`scale = 309` 落成 binary64 的**真 denormal**（`--float-mode ieee` 下
`{"R.D":1e-309}` → `00 00 B8 15 72 68 FD AF`），`|scale|` 超出 binary64 值域
（`2000000000`、`-309`）报错，不再静默写 0 / `+Inf`；系数为 0 时任意 scale 仍是
±0（不产生 NaN）。回归：`src/review14_c1_float_literal_collapse_test.mbt`、
`src/decimal_float_scale_test.mbt`、`src/review17_n1_decimal_float_test.mbt`。

### 5.4 严格性选择

`decode_record`（宽容版）对 **REDEFINES 视图**解码失败只填 `Null` 不报错；`decode_record_strict`（严格版）任何视图失败都报错。**`verify`（roundtrip_check）用的是宽容版**——主视图失败照样报错（数据真坏了），重定义视图失败置 Null、由尾部字节旁路（`__tail_hex`）保住超出主视图的字节；这与本文件第 3 节的保真机制配套。`decode_record_strict` 留给想证明「每个视图都自洽」的调用方。

**`decode_record_ordered` 与 `decode_record` 同语义（0.1.18）**：有序入口此前复刻了严格版的
字节校验（`Err(e) => return Err(e)`），于是同一条 REDEFINES 记录
（`05 A PIC S9(4) COMP-3. 05 B REDEFINES A PIC X(3). 05 C PIC X(1).`，字节 `01 23 4F C1`）
在 `decode_record` 里是 `Ok` + `R.B = Null`，在 `decode_record_ordered` 里却报
`invalid EBCDIC byte 0x01 at offset 0` —— 连项目自己的 `examples/redefines.cpy` 都解不动
（`RAW-BYTE` 视图撞上 packed 数的 `0x12`）。现在有序入口走同一条「重定义视图失败置 Null」
分支，列数与列序不变，严格语义只留在名字就写明了的 `decode_record_strict`。回归：
`src/review15_d2_ordered_redefines_test.mbt`。

### 5.5 REDEFINES 尾部空洞

重定义视图可以比主视图长（布局层把记录延长到 `max(主视图, 视图)`）。超出主视图的字节只有重定义视图覆盖；当该视图解不出（置 `Null`）时，这些字节由 `__tail_hex` 旁路携带：`render_jsonl` 以小写十六进制写出（全 `0x40` 的空洞**也写**，CB-27 —— 见 5.4 那段，不写会让 decode 的输出无法被 encode 吃回），并把区间写进 `__tail_gap`；`parse_jsonl_row` / `encode_record` 按区间做绝对位置回填（没有区间时退化为 2026-11-12 之前的长度匹配行为）。主视图字段之间的**中部**空洞（FILLER、手工布局裂缝）由 `__filler_hex` + `__filler_gap` 按同一规则携带（P1-2），见第 3 节 FILLER 说明。

### 5.6 定点系数：19..38 位也不经过 `Double`（0.1.11）

定点数值的保真是**数值级精确**，不需要旁路键：`Decimal` 的系数是任意精度
十进制（窄 `Int64` / 宽数字串），`decode → encode` 与 `decode → JSONL → encode`
两条路径都不经过 `Double`。

- `PIC S9(31) COMP-3` 的 31 位值在 JSONL 里就是**精确的十进制原文**
  （`render_jsonl` 用 `Json::number(repr=Decimal::to_string())`），
  `parse_jsonl_row` 对带 `repr` 的数字优先用原文解析 —— 这条设计从 0.1.x 早期
  就在（CB-44 配套），本轮把它的**容量上限**从 19 位抬到 38 位。
- 系数超过 `Int64` 时不会退回 `Double`：`parse_decimal_text` 收到 20..38 位
  数字串照样建出宽表示，`encode_packed` 直接按数字串写半字节。
- 唯一的浮点桥是**写进 `COMP-1` / `COMP-2` 字段**时（目标类型本身就是浮点）：
  宽系数按数字串转 `Double`，量级正确、精度按目标类型丢失，不会把 10^30
  读成占位的 0。其中 `Decimal` 走规范十进制文本一次最近偶数舍入（第五轮评审），
  第十八轮起 IEEE binary32 / HFP short / HFP long 直接从十进制有理数精确舍入
  （不经 binary64 中转），`src/float_exact.mbt`；与 JSONL 文本路径逐位一致
  （`Decimal::from_parts(1, 23)` 与 `1e-23` 同为
  `3b282db34012b251`；`1e-308` → `000730d67819e8d2`、`1e308` → `7fe1ccf385ebc8a0`）。

回归：`src/wide_decimal_test.mbt` 的「31 位值在 JSONL 路径上逐字节恒等」
与「32 位进 31 位字段被拒」两条；`src/review17_n1_decimal_float_test.mbt`、
`src/review17_n2_decimal_scale_test.mbt`。


## 6. 怎么自己验证

```bash
# L1：内存内 decode→encode 逐字节比对（宽容版；解不出的 REDEFINES 视图置 Null 并由旁路保真）
copybook verify --copybook app.cpy --data app.dat

# L1：经过 JSON 文本的真实工作流（FILLER 非空格字节经 __filler_hex 旁路保真）
copybook decode --copybook app.cpy --data app.dat --format jsonl > out.jsonl
copybook encode --copybook app.cpy --json out.jsonl --out roundtrip.dat
cmp app.dat roundtrip.dat

# 浮点数据要声明格式，否则 verify 会给出错误的字节差异
copybook verify --copybook app.cpy --data app.dat --float-mode ieee
```

代码层面：`src/fidelity_test.mbt` 是这一节所有断言的实现，`moon test` 直接覆盖。

