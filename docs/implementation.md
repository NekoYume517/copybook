# copybook 实现说明

记录几个**容易算错**的地方。每一条都对应一个真实 bug 或一次真实的错误计算。

## 1. 字节数计算：三套完全不同的规则

| PIC | USAGE | 字节数 | 说明 |
|---|---|---|---|
| `X(n)` / `A(n)` | DISPLAY | n | 纯文本，1 字节 1 字符 |
| `9(n)` | DISPLAY | n | zoned decimal，1 位数字 1 字节 |
| `S9(n)` | DISPLAY | n | 符号**覆盖**最后一字节的高半字节，**不加字节** |
| `9(n)` | COMP | n≤4→2, n≤9→4, n≤18→8 | 二进制补码，大端 |
| `S9(n)` | COMP | 同 `9(n)` | 符号在补码里，不额外占位 |
| `9(n)` | COMP-3 | `ceil((n+1)/2)` | 每字节两个数字，末字节低半字节放符号 |
| `S9(n)V9(m)` | COMP-3 | `ceil((n+m+1)/2)` | 总位数 = 整数位 + 小数位 |
| `N(n)` | DISPLAY | n*2 | 国家字符（UTF-16BE），n 为码元数，填充 U+0020 |
| 数值（DISPLAY / zoned） | `SIGN ... SEPARATE` | **+1** | 唯一的"额外占用"情况：符号独占一个 EBCDIC 字节（`S9(3)` → 4 字节） |
| `COMP` / `COMP-3` / `COMP-5` / `COMP-1` / `COMP-2` | `SIGN` 任意写法 | 解析期拒绝 | IBM《SIGN clause》只允许 PIC 含 `S` 的 DISPLAY/NATIONAL 数值基本项；0.1.41 起不再「照收后忽略」（`S9(3) COMP` 不带 SIGN 仍是 2 字节） |
| 字符（`X` / `A` / `N`）/ 编辑型 | `SIGN` 任意写法 | 解析期拒绝 | 字符项没有符号位置；编辑型的符号由模式串自己写 |

**最容易错的两个**：

`S9(4) COMP` 按 IBM 规则占 **2 字节**。1 至 4 位占 2 字节、5 至 9 位占 4 字节、10 至 18 位占 8 字节。`order.cpy` 的 `QTY` 占 2 字节，整条记录为 103 字节。

`S9(7)V99 COMP-3` 是 **5 字节**：`ceil((7+2+1)/2) = ceil(5.0) = 5`。不是 4（漏了符号位），也不是 6（多算了）。

**`SIGN ... SEPARATE` 只给 zoned 加字节**（0.1.17 订正本表）：这张表此前写「任意
PIC +1」，那是错的 —— COMP 族把符号编在表示内部，子句不产生字节。实测一份

```cobol
05  A   PIC S9(3) SIGN IS TRAILING SEPARATE.
05  B   PIC S9(3) COMP SIGN IS TRAILING SEPARATE.
05  C   PIC S9(3) COMP-3 SIGN IS TRAILING SEPARATE.
```

的布局是 **8 字节 = 4 + 2 + 2**（`layout` 逐行：`A` 4、`B` 2、`C` 2）。按旧表算
会得到 10。

**`SIGN` 的写法必须带位置词**（0.1.18）：IBM 的语法是 `SIGN [IS]
{LEADING|TRAILING} [SEPARATE [CHARACTER]]`，所以上面每一处都写 `IS TRAILING
SEPARATE` 而不是 `IS SEPARATE` —— 裸 `SIGN SEPARATE` / `SIGN IS SEPARATE` /
`SIGN SEPARATE CHARACTER` 与错序的 `SIGN SEPARATE LEADING` 现在都在解析期拒绝
（旧实现只拒错序那一种、接受裸写法，恰好与语法图相反）。符号字节落在数字
之前还是之后由位置词决定：`SIGN IS LEADING SEPARATE` 的 `123` 是 `4E F1 F2 F3`、
`SIGN IS TRAILING SEPARATE` 是 `F1 F2 F3 4E`，两者都是 4 字节。

## 2. REDEFINES 不能用「父组求和」

第一版实现里，`compile_field` 返回子项长度、父组累加 `inner += child_len`。`redefines.cpy` 立刻算出 **35** 而不是 29：

```
ACCT-NO     12
ACCT-TYPE    2
LIMIT-AMT    6
RAW-BYTE     6    ← 与 LIMIT-AMT 共享字节，不该累加
SSN          9
            --
            35    ← 错
```

**这是结构性的坑**：只要用「父组求和」，任何 REDEFINES 都会重复计算。

正确做法是**单一游标驱动**：

```
cursor = 0
对每个字段:
    if 是 REDEFINES:
        save = cursor
        cursor = 目标字段的 offset      // 挪回去
        计算字段（不影响 cursor）
        cursor = max(save, 目标 offset + 字段 span)
    else:
        offset = cursor
        cursor += span
```

## 3. 重定义组的 id 不能从 0 开始

用 `redefine_group == 0` 表示「不参与重定义」是个自然的直觉，但会导致：

- 第一个重定义组的 id 是 0 → 被当成普通字段 → 游标推进两次
- 被重定义的目标字段（`LIMIT-AMT`）也要拿到组 id，否则调用方用 `group != 0` 筛选"这段字节被复用"时会漏掉一半

解决：预扫描 `collect_redefine_groups`，一次性给整组分配 id，**从 1 开始**。支持 `A→B`、`C→B`、`D→A` 这样的链式重定义，且与定义顺序无关。

## 4. 重定义视图不能强校验

`redefines.cpy` 里 `ALT-VIEW.RAW-BYTE` 是 `X(6)`，但同一段字节实际是 packed 数值 `12 34 56 78 9C 0D`。`0x12` 和 `0x0D` 是不可打印的 EBCDIC 控制字符 → 文本校验必然失败。

如果对重定义视图强校验，**任何 REDEFINES 都会让整条记录解码失败**，与 COBOL 的实际用法矛盾——重定义本来就是"同一段字节的另一种解释"，其中一种解释可能不是合法文本。

拆成两个入口：

- `decode_record`（宽容）：主视图（`group == 0`）失败 → 整条报错；重定义视图失败 → 该键置 `Null`，键保留
- `decode_record_strict`（严格）：所有视图任一失败即报错。**`verify` 不用它**——`verify` 的 `roundtrip_check` 走的是 `decode_record_with(..., strict=false)`（宽容版），因为 `verify` 的判据是「bytes 能否逐字节回来」，不是「每个重定义视图都自洽」。需要严格语义的调用方自己显式调 `decode_record_strict`。

**有序入口曾经是第三条语义（0.1.18 修正）**：`decode_record_ordered` 复刻了严格
版的分支（`Err(e) => return Err(e)`），于是同一条记录（`05 A PIC S9(4) COMP-3.
05 B REDEFINES A PIC X(3). 05 C PIC X(1).`，字节 `01 23 4F C1`）在 `decode_record`
里是 `Ok` + `R.B = Null`，在 ordered 里报 `invalid EBCDIC byte 0x01 at offset 0`
—— 连仓库自己的 `examples/redefines.cpy` 都解不动（`RAW-BYTE` 视图撞上 packed
数的 `0x12`）。现在 ordered 与宽容版逐值一致（列数、列序不变），严格语义只留在
名字就写明了的 `decode_record_strict`。教训与 §4 开头那句同形：**同一份数据、
同一个库，两个入口给出相反结论时，错的是判据分裂的那一侧**。回归：
`src/review15_d2_ordered_redefines_test.mbt`。

## 5. COMP 没有负零

二进制补码不存在 `-0`。`Decimal{ coefficient: 0, negative: true }` 编码成全 0 字节，解码回来是 `negative: false`。

这不是 bug，是 COMP 与 zoned/packed 的本质差异——后两者有独立的符号半字节，可以表示 `-0`；COMP 不能。

往返测试显式排除了这个组合，并加了注释说明。

## 6. EBCDIC 的坑

`cp037` 是**全定义单射表**：256 个字节映射到 256 个互不相同的码点，**没有"未映射字节"**。`0x00`..`0x3F` **不全是 C0**：32 个 C0（U+0000..U+001F）+ 31 个 C1（U+0080..U+009F）+ 1 个 DEL（U+007F）；`0xFF` → U+009F（C1）。

所以 `ebcdic_to_unicode` 对 0..255 恒返回真实码点，U+FFFD 只用于越界防御（< 0 或 > 255）。这意味着「非法 EBCDIC 字节」这个检查**用映射表查不出来**——需要额外提供 `ebcdic_is_printable` 供 decode 层判断。

关键映射（最容易记错的）：

```
'0'..'9'  →  0xF0..0xF9     （ASCII 是 0x30..0x39）
'A'..'I'  →  0xC1..0xC9
'J'..'R'  →  0xD1..0xD9     （不连续！）
'S'..'Z'  →  0xE2..0xE9     （不连续！）
'a'..'i'  →  0x81..0x89
'j'..'r'  →  0x91..0x99
's'..'z'  →  0xA2..0xA9
空格      →  0x40           （不是 0x20）
```

数字位置差异意味着：如果用 ASCII 的 `0x30` 去解析 EBCDIC 数据，会得到乱码而不是报错。

## 7. 固定列格式必须整文件判定

COBOL 传统格式是列敏感的：1-6 序号区、7 指示符（`*` 表示注释）、8-72 代码区。

但如果**逐行**判断「前 6 列是不是数字」，会把这一行误判：

```
    05  LINES OCCURS 5 TIMES.
```

前 6 列是「4 个空格 + `05`」——看起来像序号区，会把级别号 `05` 的十位切掉。

必须**整文件**判定：只要有任意一行前 6 列是全数字，就按固定格式解析；否则按自由格式（判定依据是 `detect_fixed_format`，看的是前 6 列是否全数字）。

同一层还有两条列规则，判定前容易说错：

- **列 73-80 标识区**只在行长真的写到第 73 列时才存在。`000300   05 B PIC X(2).000400` 只有 29 列，行尾的 `000400` 落在列 24-29，属于代码区，会被拼进 PIC 模式串并报错 —— 不是"截断失效"。要忽略标识号，行必须按 80 列写满。
- **列 7 `-` 续行**：该行代码区（列 8..72）接到上一条逻辑行后面再统一做词法，所以 `PIC X(` + `5).` 拼成 `PIC X(5)`、`VALUE 'ABC` + `DEF'.` 拼成 `'ABCDEF'`。拼接时两端空白被剥掉（否则 80 列填充的空格会混进字面量）；注释行与空行结束当前逻辑行；列 7 的 `-` 前面没有可续接的逻辑行时报错。自由格式没有续行符，行首 `-` 明确报错而不是被当成标识符或静默跳过。

## 8. 验证方法与结果

布局和三份 copybook 的权威答案（用 Python 独立计算，不与 MoonBit 实现共享代码）：

```
customer.cpy   →  54 字节
order.cpy      → 103 字节
redefines.cpy  →  29 字节
```

EBCDIC 测试数据由 `scripts/gen_copybook_data.py` 独立生成——它自己实现了 cp037 表、zoned decimal、COMP-3 打包，**与 MoonBit 侧没有任何共享代码**。因此两边一致是真正的证据，而不是同一份逻辑跑两遍。

实测覆盖：
- `123456789` cents → `1234567.89`（正数）
- `-9876543` cents → `-98765.43`（COMP-3 负号 `0xD`）
- `-1` cents → `-0.01`（最小非零负值边界）
- `0` cents → `0.00`
- 名字尾部 0x40 填充被正确 trim
- `verify` 报告 5 条记录字节级往返一致

## 9. COMP 的十进制容量：decode 与 encode 必须对称强制

`PIC S9(4) COMP` 占 **2 字节**，二进制容器能表示 `-32768..32767`。但能装下不等于允许装下：COBOL 字段的语义是「**最多 4 位十进制数**」，范围 `-9999..9999`。

这条约束是**双向**的，两侧都必须强制：

| 方向 | 依据 | 越界行为 |
|---|---|---|
| encode | PIC 声明的 `storage_digits` | 报 `InvalidNumeric`，绝不截断 |
| decode | 同一个 `storage_digits` | 报 `InvalidNumeric`，绝不"读出来再说" |

历史教训：issue #28 修了 encode 一侧（`src/encode.mbt` 的 `dec_limit`），decode 一侧（`src/decode.mbt` 的 `decode_binary`）当时只校验宽度 1..8 与无符号符号位。结果同一份 `7F FF`：

```
copybook decode  → 成功，32767
copybook verify  → 失败：value 32767 exceeds 4 decimal digits (field holds at most 9999)
```

`verify` 走的是 decode→encode，encode 拒绝才暴露了问题；**decode 单独看是错的**。两个方向对同一段字节给出互相矛盾的结论，就是单边修补的信号。

现在 `decode_binary` 用与 `encode_binary` 相同的上限判定（`10^storage_digits`），错误消息带绝对偏移并说明「超出 PIC 声明的十进制位数、字段最多能装多少」。回归测试在 `src/comp_decode_capacity_test.mbt`：

- 拒绝：`S9(4)` 的 `7F FF` / `80 00`、`9(4)` 的 `FF FF`、`S9(9)` 的 `7F FF FF FF`
- 接受并逐字节往返：`S9(4)` 的 `270F`（9999）/ `D8F1`（-9999）、`S9(9)` 的 `3B9AC9FF`（999999999）、`S9(18)` 的 `0DE0B6B3A763FFFF`（18 位边界）

`PIC S9(18) COMP` 是这条规则最容易含糊的地方：8 字节补码能到 `2^63-1`（19 位），但声明容量只有 `10^18-1`，所以 `7FFFFFFFFFFFFFFF` 同样是**解码错误**而不是"一个很大的数"。

**「声明容量」与「值表示能力」是两件事**（0.1.11）：上面的判定用**幅值位数**，
而系数本身是任意精度十进制（窄 `Int64` / 宽十进制数字串，表示上限 38 位）。
两者分开之后：`PIC S9(31) COMP-3` 的 20..31 位值可以精确解出并逐字节写回；
`PIC S9(18) COMP` 仍然拒绝 19 位的 `7FFFFFFFFFFFFFFF` —— 那是**声明容量**的
边界，不是表示能力的边界。`decode` 与 `encode` 用同一条判据，因此不会出现
「decode 成功、verify 失败」。回归：`src/wide_decimal_test.mbt`。

## 10. numeric-edited 的存储宽度：数的是「字符位置」不是「模式串字符」

编辑型（`ZZ,ZZ9.99` / `$9,999.99` / `9(5)CR`）在存储层就是显示字符，但
**模式串里的符号并非都占字符位置**。IBM Enterprise COBOL「Symbols used
in the PICTURE clause」逐符号给出 Size：

| 符号 | 占存储 | 备注 |
|---|---|---|
| `9 Z * 0` | 1 位 | 数字/替换位置 |
| `$ , . + - / B CR DB` | 1 位 | 插入字符；`CR`/`DB` 各 2 位 |
| `V` | **0** | 隐含小数点 |
| `P` | **0** | 缩放位（numeric-edited 里同样不占） |
| `S` | **0** | 符号指示；且 numeric-edited 的符号集里根本没有 S |

早期实现用 `pic_storage_len`（展开后字符数）当宽度，`PIC ZZ9V99` 算成
6、`PIC ZZ9PP` 算成 5，后面的字段整体错位。现在 `edited_storage_len`
跳过 V/P/S，`ZZ9V99`=5、`ZZ9PP`=3、`$9,999.99`=9。回归：
`src/edited_width_test.mbt`。

同一轮还收紧了两个非法形态：numeric-edited 里的 `S`
（`src/edited_sign_symbol_test.mbt`）与夹在数字位之间的 `P`
（`9PP9` / `9(3)PPV99`，`src/pic_pscale_placement_test.mbt`）。

**0.1.18 把位置判据补齐**（此前只拦了「`P` 夹在中间」这一种，其余三种静默通过，
宽度照算、值永远装不进去）：`P` 必须是最左/最右的**连续一段**（`Z9P9` 拒）；
模式串至少要有 1 个数字位（`PIC $$`、`PIC V` 拒 —— 只有插入字符或符号的模式串
宽度有意义而值是空的）；`,` 只能在小数点（`.` 或隐含 `V`）**左侧**（`9.99,99` 拒）；
`+` / `-` 只能是一段**同字符**且在最左或最右端（`++-9` / `9++9` 拒）。合法浮动
插入串 `$$$9.99`、`***9`、`+++9`、`---9`、`ZZZ-` 的宽度不变（7 / 4 / 4 / 4 / 4）。
回归：`src/review15_pa8_edited_position_test.mbt`（13 条）。

**编辑型上的 `SIGN` 子句一律拒绝**（0.1.18，`src/review15_pa7_edited_sign_test.mbt`）：
此前只拒了带 `SEPARATE` 的那一种（CB-B12），`SIGN IS TRAILING` / `SIGN IS LEADING`
照收后原地丢弃 —— 声明了一个编码器完全不理会、也不告诉调用者的属性，而 `verify`
因两侧用同一份被忽略的布局仍报 `byte-identical`。编辑型的符号位置由模式串自身
表达（`+` / `-` 浮动插入、`CR` / `DB` 后缀），独立 `SIGN` 没有落点。

## 11. 旁路键的「字段类型对账」

`__nibbles` 只服务 zoned（Numeric+Display）与 packed（Numeric+Comp3），
`__float_hex` 只服务 COMP-1/COMP-2。保留键必须按字段类型对账：一个错位的
`__nibbles` 若落在文本字段上，会把 `"00012"` 强行解析成 `Decimal(12)`，
encode 写出 `"12   "` —— exit 0 的静默数据改写。现在
`field_accepts_nibbles` 同时用于消费循环与键对账；落在错误类型上的键走
`does not match any field`。回归：`src/jsonl_nibbles_field_type_test.mbt`。

`__tail_hex` / `__filler_hex` 则是 decode 时的空洞快照：编辑视图导致空洞
收缩时，快照按「全视图不写」的超集位置回填、只写当前仍是空洞的字节；
两个长度都不符仍报 `InvalidBypass`（`src/jsonl_bypass_edit_test.mbt`）。

## 12. 解析期的五类拒绝：静默取一个值比报错更贵

0.1.17（2026-12-13 第十四轮评审）把五处「静默取一个值」改成解析期报错。共同点：
坏掉的是**布局**或**落盘字节**，而 `decode ∘ encode` 的自洽判据看不出来 —— 与
`INVARIANTS.md` C-7（SYNC 被写成「已声明的简化」）同一个形状：错得很稳定。

| 输入 | 现在（实测） | 旧行为 |
|---|---|---|
| `05 B PIC X(5) JUSTIFIED RIGHT JUSTIFIED LEFT.` | `2:38: 数据项 'B' 有重复的 JUSTIFIED 子句（第 2 行已声明）`，exit 1 | 后者覆盖前者：`"AB"` 落成左对齐 `C1 C2 40 40 40`（单个 `JUSTIFIED RIGHT` 是 `40 40 40 C1 C2`），exit 0 |
| `05 B PIC 9(3) BLANK WHEN ZERO BLANK WHEN ZERO.` | `2:38: 数据项 'B' 有重复的 BLANK WHEN ZERO 子句（第 2 行已声明）`，exit 1 | 同上；`INVARIANTS.md` P-4「每个子句至多一次」现在覆盖这两个子句 |
| `05 B PIC 9(3) BLANK.` / `… BLANK WHEN.` | `2:22: BLANK 子句不完整：只写了 BLANK，缺少 WHEN ZERO`，exit 1 | 被当成完整 `BLANK WHEN ZERO`，零值落盘从 `F0 F0 F0` 变全空格 `40 40 40` |
| `05 A PIC Z(3) COMP-3.` | `2:5: 基本项 'A' 的 PIC 'Z(3)' 不能配 USAGE COMP-3`，exit 1 | `USAGE` 被静默忽略，而报告 TYPE 列照印 `COMP-3`（同一份布局两个说法） |
| `05 A PIC A(2)P(3).` / `PIC X(3)V` / `PIC SX(2)` | `2:17: PIC '…' 是 alphabetic / alphanumeric 项，里面出现了 P / V / S` + `S / V / P 只能出现在数值类 PICTURE 里`，exit 1 | 静默丢弃，字段变窄、其后每个字段偏移整体前移 |
| `05 ITEMS OCCURS 1 TO 5 TIMES DEPENDING ON CNTT.` | `3:5: 项 'ITEMS' 的 OCCURS ... DEPENDING ON 目标 'CNTT' 在整份 copybook 里不存在…最接近的可用名字：CNT、R、X`，exit 1 | layout 按上界静默展开，decode / encode 在运行期报一类不相干的错 |

反方向的一条：**自由格式里行首的负数 `VALUE` 字面量现在是合法的**。
`05 A PIC S9(3) VALUE` 换行 `-5.` → exit 0、`LENGTH: 3 bytes`。旧实现把行首 `-`
一律当续行标记；现在的判据是「`-` 后面还有内容（不是空格或行尾）」，后跟空格
仍是 `3:4: 续行符 '-' 只在固定格式的列 7 有效（本文件按自由格式解析）`。

实跑方式（仓库根目录，非法输入 `exit 1` 并打印上面那条 parse error）：

```bash
moon run cmd/copybook -- layout --copybook probe.cpy
```

回归：`src/review14_parser_clause_test.mbt`（17 条）、`src/review14_parser_odo_test.mbt`
（5 条）、`src/review14_parser_negative_value_test.mbt`（6 条）。

## 13. 第十五轮：语法收窄、限定名、ODO 的目标判据

0.1.18（2026-12-13，第十五轮评审）这一批的共同点还是「静默取一个值」，但错法
换了一处：**坏掉的是数据描述项的边界**（少一个句点就少一整条）、**子句的词序**
（缺位置词就没有字节布局）、或**目标名解析**（同名时猜一个）。判据依旧是句法层
硬拒 —— `verify` 在这一类输入上恒绿。

| 输入 | 现在（实测，节选） | 旧行为 |
|---|---|---|
| `05 A PIC S9(3) SIGN SEPARATE.` / `SIGN IS SEPARATE` / `SIGN SEPARATE CHARACTER` | `2:18: SIGN 子句缺少 LEADING 或 TRAILING：IBM 的语法是 SIGN [IS] {LEADING\|TRAILING} [SEPARATE [CHARACTER]] …`，exit 1 | 接受（`SEPARATE` 不说位置，字节布局无从确定） |
| `05 A PIC S9(3) SIGN SEPARATE LEADING.` | `'SEPARATE' 写在 LEADING/TRAILING 之前 …`，exit 1 | 拒绝（唯一拒的一种，恰好与语法图相反） |
| `05 A PIC 9(3)- SIGN IS TRAILING.` | `2:12: 编辑型 PIC '9(3)-' 不允许 SIGN 子句 …`，exit 1 | 接受后原地丢弃，`verify` 仍报 byte-identical |
| `88 FLAG VALUE 'Y'` 后直接跟 `05 B PIC X(2).` | `4:3: 88 级条件名 'FLAG' 的条目缺少句点：这里出现了级别号 5 …`，exit 1 | 静默吞掉 `B` 整条：记录从 5 字节变 3 字节，`encode` 照写（`66` 同一条判据） |
| `88 F.`（不写 `VALUE`） | `3:6: 88 级条件名 'F' 缺少 VALUE 子句 …`，exit 1 | 接受成「没有取值」的条件名 |
| `05 G VALUE 'ABC'.` | `2:8: VALUE 只能用于基本项，不能用在组项 'G' 上（IBM 规则）…`，exit 1 | 静默忽略（与 `JUSTIFIED` / `BLANK WHEN ZERO` 同族） |
| `OCCURS … DEPENDING ON T.CNT`（`T` 带 `OCCURS 2 TIMES`） | `目标 'T.CNT' 位于组项 'R.T' 之内，而该组声明了 OCCURS 2 TIMES：… 不能变址 …`，exit 1 | layout 按上界展开，decode 只有一条记录级计数表，元素个数无从确定 |
| `DEPENDING ON CNT`，而 `CNT` 在声明序上位于含 ODO 的项之后 | `目标 'CNT' 在声明序上位于含 OCCURS DEPENDING ON 的项 'T' 之后 …`，exit 1 | `encode` 写得进、`decode` 报 `field 'CNT2' out of bounds` —— 同一份 copybook 上「写得进」与「读不出」并存 |
| `DEPENDING ON CNT`，而两个组下各有一个 `CNT` | `在 copybook 里有 2 个同名数据项（R.G1.CNT、R.G2.CNT）：无法唯一确定 … 请写限定名`，exit 1 | 拼一个「ODO 项的父前缀 + 对象名」的假路径，decode 读错计数器或报不存在的路径 |

**反方向一条：限定名现在可用**。`REDEFINES R.LIM`、`DEPENDING ON R.G.CNT`、
`66 C RENAMES R.G.A` 都按点分名解析。词法判据是「只有**紧贴名字**的 `.` 才续接成
限定名」—— 那个 `.` 与语句终止句点是两个东西，终止句点仍必须后跟空白或行尾，
所以 `R.G.CNT.` 里只有最后一个点是终止符。写回约定分两种：
`FieldSpec.occurs_depending_on` 存**唯一完整路径**（`R.CNT`），而
`FieldSpec.redefines` 存**同级兄弟名**（尾段）—— 重定义的目标必须同层同父，限定
前缀只用于消歧，存完整路径会让布局层找不到兄弟。

实跑方式（仓库根目录，非法输入 `exit 1` 并打印上面那条 parse error）：

```bash
moon run cmd/copybook -- layout --copybook probe.cpy
```

回归：`src/review15_pa1_88_dot_test.mbt`（5 条）、`pa2_88_values`（7）、
`pa3_88_parent`（7）、`pa4_qualname`（4）、`pa5_group_value`（4）、
`pa6_odo_target`（11）、`pa7_edited_sign`（4）、`pa8_edited_position`（13）、
`r3_sign_separate`（5）。

## 14. 同一份数据的第二条路径：再渲染、显示、`find`

第十五轮还有四条缺陷不属于解析期，共同点是**同一个库的中心两个入口说法不同**
（与 §4 的 `decode_record` / `decode_record_ordered` 同形）。都写在这里，因为
它们都靠「拿两条路径的输出对撞」才发现：

| 项 | 现在（实测 / 锁定） | 旧行为 |
|---|---|---|
| `decode_record_ordered` | 与 `decode_record` 逐值一致：重定义视图解不出置 `Null` | 走严格字节校验，`examples/redefines.cpy` 报 `invalid EBCDIC byte` |
| 浮点 `-0` 的显示 | `render_table` / `CellValue::to_display` / `Show` 都印 `-0`（表格实测 `A   -0`） | 三处都塌成 `0`，而 JSONL 一直是 `-0` |
| `render_jsonl` 的再渲染 | `render(parse(render(decode(x))))` 与第一次逐字节相同，旁路键继续写出、数值类仍是 JSON number | 旁路键整块消失（`layout_filler_gap_bytes` 只认 `__record_bytes`），无符号 zoned / COMP / COMP-5 变成字符串 |
| `render_jsonl` 对 ODO | 按记录里实际存在的元素渲染 | 用静态上界布局渲染出 `ARR(2)` / `ARR(3)` 这类不存在的 `null` 键 |
| `RecordLayout::find` | 四步规则：`fields` 精确命中 → 裸路径取 `name(1)` → `all_fields` 精确命中 → 名字/后缀匹配 | 只扫 `all_fields`，组级与叶级 `OCCURS` 两个方向各错一次 |
| SYNC 的 `NOTE:` | 按 `SyncSummary.inserted_slack` 分两支（真插了 slack 才说插入） | 零 slack 的布局也说插入，而逐行标注全是 `already aligned` |
| SYNC 的计数 | 组级 `OCCURS` 里 FILLER 按祖先前缀的展开倍数计（`OCCURS 3` → 3、两层 2×3 → 6） | 只按声明算一次（报 1），与 `HOLES:` 的段数矛盾 |

回归：`src/review15_d2`（6）、`d3_neg_zero_display`（5）、`o1_jsonl_reexport`（4）、
`o2_number_reexport`（5）、`o3_odo_reexport`（3）、`o4_find_domain`（5）、
`o5_sync_note`（3）、`o6_edited_type`（4）、`r2_occurs_filler_count`（5）。

## 15. 第十六轮：公开 API、载体与三处显示口径

第四轮评审的修复集中在「同一件事有两个说法」：库与自己的 CLI、表格与
JSONL、静态布局与运行期布局、`decode_record` 与 `decode_records`。判据仍然
是先把两边跑出来对撞，再决定哪一边是契约。

| 项 | 现在（实测 / 锁定） | 旧行为 |
|---|---|---|
| ODO 重编译的浮点模式 | decode / encode / render_jsonl 按对象值重编译时带 `layout.float_mode`（`compile_layout_with_counts_mode`）；`--float-mode ieee` + ODO 的 COMP-1 字段写出 `3F C0 00 00` | 重编译固定 Hfp，写出 `41 18 00 00`、decode 读回 `0.046875`，`verify` 两侧同错还报 byte-identical |
| 多个 `01` | 第 2 个及以后登记为视图（共享 `redefine_group`、子树 `is_redefining`）；`encode {"R1.A":"AB"}` → `C1 C2`、`decode C1 C2` → `{"R1.A":"AB","R2.N":null}` | 当普通字段写默认值，`C1 C2` 被 `F0 F0` 覆盖；decode 整条报 invalid numeric |
| 手建 `PicClause` | `digits` / `scale` / `storage_digits` 必须自洽，否则 `InvalidLayout` 并点名期望值；字符类负宽度同样拒 | 接受 `digits:5, storage_digits:0` 成 0 字节（COMP-3 算 1 字节）；`Alphanumeric` 负宽度给 `-1` 字节 |
| `RecordLayout::find` | 四步判据不变，第 1/2/3 步查编译期 `LayoutIndex`；索引过期回退线性扫描 | 每趟逐字段 `to_lower()` / 剥下标 / 再扫字段表 |
| ODO 计数越界消息 | 行号指向对象声明行（`object 'R.CNT', line 2`） | 指向表项行（`line 4`），那行只有引用没有对象 |
| `decode_record_ordered` | 列数按静态 `layout.fields` 的 `occurs` 展开计（parser 产物已展开，通常等于 `layout.fields.length()`）；ODO 收缩时缺的元素置 `Null` | 按运行期布局返回短数组，后续列整体前移 |
| `decode_records` 的载体 | 默认只挂 `__tail_hex` / `__filler_hex` + 几何；单条入口仍挂整条 `__record_bytes`；`whole_record_bytes=true` 回旧行为 | 每行复制整条记录（40004 B × 5000 行多 201 MB） |
| `decode_records` 的空输入 | `b""` → `RecordTooShort(n, 0)`；`record_length <= 0` → `InvalidRecordLength` | 空缓冲 `Ok([])`；非正记录长度借 `RecordTooShort` 说成数据太短 |
| `roundtrip_check` 的 cover | 用 `record_length_for_data` 的实际布局长度；ODO 9 字节静态 / 6 字节实际 → `Ok(None)` | 用静态 `byte_length` 返回 `Ok(Some(9))`，偏移越界 |
| 表格 `Null` | `render_table` 印 `<null>`，空串仍空白 | 两者都空白，但在 encode 上一个写默认零、一个报数据错误 |
| COMP-1/2 的 `Text` 单元格 | Text 在表格与 JSONL 原样显示（0.1.23 起）；只有 `Float`/`FloatRaw` 走 `format_json_number` | 0.1.23 前表格对 Text `parse_double` 再格式化（印展开式），JSONL 印指数式，同一行两次导出列宽不同 |
| ODO 富余键 | `render_jsonl` 按原值写出，让 encode 用既有 surplus 报错拒绝 | 静默删键，把会被拒收的行洗成能接受的行 |
| 手建 `occurs > 1` 的 JSONL | `parse_jsonl_row(s)` 接受 `R.A(1)` / `R.A(2)` / …；裸路径 / 裸名仍是第一项后备 | 报 `unknown field key 'R.A(1)'`，而它建议的写法正是自己拒收的 |
| 坏 JSON | detail 带底层行列：`invalid JSON: Invalid character '"' at line 1, column 12` | 三种坏法一律 `invalid JSON` |
| 重复键判重 | `@json.parse(reject_duplicate_keys=true)` 预筛；行为不变（两处位置、转义拼写判重） | 每行额外整行扫描，5000×20 端到端 +29.9% |
| 超范围指数 | `1e-4096` 在定点 / COMP-1 上报错；字符字段保留原文 | 静默写 0 |
| NATIONAL 代理对（encode） | `InvalidNational`，文案与 decode 同前缀 | `InvalidNumeric`，把代理对报成数值错 |
| `hfp_decode_short/long` | 短输入返回 `+0.0`，不 trap | 越界读，wasm 上直接 RuntimeError |
| `layout_sync_inert_warning([])` | 返回 `""` | 印 `WARNING: 0 group item(s) … : .` |
| CLI encode 第二阶段 | `encode: line 2: record 1: invalid numeric at offset 0: …` | 只有 offset，没有行号/记录号 |
| wasm-gc + `--record-length` 丢字节 | 拒绝输出（exit 2），不写任何 JSONL 行 | 提示被压掉，exit 0、文件被悄悄截短 |

回归：`src/review16_*.mbt` 与 `cmd/copybook/review16_b1_record_length_gate_wbtest.mbt`
（85 条，`moon test` 全绿）；文档计数锁见 `cmd/copybook/doc_test_count_lock_wbtest.mbt`。



## 16. 第十七轮（第五轮评审）：数值桥、编辑型与手建布局

| 项 | 现在（实测 / 锁定） | 旧行为 |
|---|---|---|
| Decimal → COMP-1/2 | 规范十进制文本一次正确舍入；`from_parts(1,23)` + IEEE COMP-2 → `3b282db34012b251`（= JSONL `1e-23`）；`1e-308` = `000730d67819e8d2`、`1e308` = `7fe1ccf385ebc8a0` | `pow10` 循环累乘，scale ≥ 23 差 1 ulp |
| 38 位系数上限 | scale 对齐后判：`PIC 9(31) COMP-3` 收 `1.000…0`（39 位原文，对齐后系数 1 位），number/string 同结论同文案 | scale 对齐前按原文位数拒收 |
| COMP-2 有限字面量上溢 | `{"R.A":1e309}` 报 `value overflows COMP-2 (… IEEE binary64): the literal is finite but exceeds the exponent range`；string 同 | `cannot parse '1e309' as a float` |
| 编辑型输入 | 只接受文本单元格；数值单元格报 `TextNotEncodable`（`field 'R.A' is numeric-edited and accepts only a text cell…`）；`{"R.A":" 123"}` → `40 F1 F2 F3` | `123` 当普通字符串左对齐写成 `F1 F2 F3 40` |
| BWZ 负零 | `{"R.A":-0}`（`PIC S9(3) BLANK WHEN ZERO`）→ `40 40 40`；decode 的非空格零形态（`F0 F0 D0` / `F0 F0 F0 60`）仍原样写回 | 带符号字段的 `-0` 写 `F0 F0 D0` |
| JUSTIFIED LEFT | 任何类别都解析期拒绝（IBM 只有 `JUSTIFIED [RIGHT]`）；左对齐省略子句，RIGHT 右对齐 | LEFT 被接受并当作“显式默认” |
| 手建 FieldSpec 组级 SYNC | `compile_layout` 从顶向下下传（parse 产物幂等）；`group_usage` 仍不被 `compile_layout` 读 | 手建树组级 `is_synced` 被吞，长度/偏移与 parse 树不同 |
| 过期索引 `find` | 查表全 miss 后 `find_linear` 兜底 | 中间字段改名后返回假 `None` |
| render 越界字段 | `render_jsonl` 无键、`render_table` 无列；五条 codec 入口仍 `FieldOutOfBounds` | render 照常输出越界字段 |
| 手建 `occurs > 1` | `render_table` 逐元素列（列头 `PATH(k)`）；`render_jsonl` / `__nibbles` / `__float_hex` 按 `PATH(i)` | 只印一列 `<null>` / 只查 `field.path` |
| `parse_pic_clause` | ASCII 大小写不敏感：`parse_pic_clause("x(3)", 5, 7)` 成功、`pic_text` 大写；`line` / `column` 仅报错位置前缀 | 小写 PIC 报非法字符 |

本轮还订正三处文档事实：EBCDIC `0x00..0x3F` 不是纯 C0（32 C0 + 31 C1 + DEL，Python cp037 实测）；
`JUSTIFIED RIGHT` 全空白字段 decode 返回 `""`；`InvalidNational` 的「奇数字节」触发不可达
（手建 slot 与 PIC 不符先报 `FieldOutOfBounds`）。

回归：`src/review17_*.mbt`（29 条，`moon test` 全绿）；文档计数锁见
`cmd/copybook/doc_count_lock_wbtest.mbt`。

## 17. 第十八轮（第六轮评审）：解析边界、ODO 类型与精确浮点

| 项 | 现在（实测 / 锁定） | 旧行为 |
|---|---|---|
| 十进制 → IEEE32 / HFP short / HFP long | 直接从 `C×10^E` 的有理数用 BigInt 做一次最近偶数舍入（`src/float_exact.mbt`）；`16777217.000000001` → `4b800001`；HFP short `1.000000476837158204` → `41100001`；HFP long `8 + 2^-53 + tiny` → `4180000000000001` | 先转 binary64 再舍入，中点处错 1 ulp |
| 浮点文本 | 只认十进制字面量（可选符号/指数/行首小数点）或 `Infinity` / `-Infinity` / `NaN`；`1_000` / `inf` / `nan` 拒绝 | `@string.parse_double` 的主机扩展拼写被接受，IEEE 静默写 Inf/NaN |
| JSONL 字符串非有限值 | 仅 COMP-1/COMP-2 字段转换；numeric-edited 的 `"Infinity"` 保持文本，`verify` 与 encode 一致 | 任何字段都转 Float，edited 往返失败 |
| 旁路裸名 | `__nibbles` / `__float_hex` 的裸名只服务摊平后的第一项（显式下标键优先） | 裸名被第二个 OCCURS 元素重复消费，静默写错字节 |
| 解析期拒绝 | 裸 `SIGN` / `SIGN IS`；88 VALUE 列表未知 token；ODO 目标是非数值/编辑型/带小数/OCCURS/自身/表内项；REDEFINES 目标跨父（0.1.22 撤回层号相等要求） | 接受后静默忽略/运行期报错 |
| 解析期接受 | `VALUE .5` / `-.5`；自由格式行首 6 位以上数字字面量不再误判定长 | 词法/格式误判拒绝 |
| SYNC 组 | 带 OCCURS（含 ODO count=1、显式 OCCURS 1）的组每 occurrence 补尾部 slack；`FieldSpec.has_occurs` 记录声明 | 只在运行时 `occurs > 1` 时补，count=1 后续字段前移 |
| FILLER-only OCCURS | 摊平总预算计入 FILLER（含祖先组倍数）；`sync_summary` 用「代表 + 倍数」累计，不物化 occurrence | 绕过 2,000,000 条预算并按 occurrence 物化 |
| 手建 PIC | `digits=0, scale<=0` 要求 `storage_digits=0`；Edited 空 `pic_text` 拒绝 | 接受 5 字节的 `9(0)` 与 0 字节的 EDITED |
| 错误消息 | JSONL/encode 消息与 CLI 诊断转义 C0/DEL/C1 为 `\xNN` | ESC/换行原样进 stderr，可伪造诊断行 |
| verify 结论 | 混合 ODO 覆盖长度报 `first A to B … trailing C to D` | 用最小覆盖长度声称固定尾字节都在 copybook 外 |
| 表格 | U+3099/U+309A 与更多 Mn/零宽区间记 0；C1 控制字符转义 | 组合符记 2 列、C1 原样写出 |
| `FieldSpec` | 新增 `has_occurs : Bool`（区分 `OCCURS 1` 与未写） | 两者数值同形 |

回归：`src/review18_*`（16 条）+ `cmd/copybook/review18_cli_wbtest.mbt`（3 条），共 19 条；
文档计数锁见 `cmd/copybook/doc_test_count_lock_wbtest.mbt`。

## 18. 第十九轮（第七轮评审）：HFP 旁路、ODO 区间与入口一致性

| 项 | 现在（实测 / 锁定） | 旧行为 |
|---|---|---|
| HFP COMP-2 JSONL | `Float` 值在「最短十进制重算 56 位 HFP 会变字节」时条件写 `__float_hex`；`01 80 00 00 00 00 00 00` 往返恒等 | 低 3 位为 0 不写旁路，JSONL 往返变 `...02` |
| 精确 COMP-2 文本 | parse→render 保留合法 JSON number 原文（含指数）；`8 + 2^-52` 不缩成 `8` | 经 parse_double→format 缩成 binary64 最短表示 |
| `__float_hex` 值感知 | 零值再比较符号位：文本 `0` 与旁路 `-0` 视为编辑 | `+0 == -0`，旁路静默覆盖编辑 |
| `"NaN"` 文本 | 固定 canonical quiet NaN（`7fc00000` / `7ff8000000000000`），native/js 同字节 | `0.0/0.0` 的符号位随运行时 |
| 无符号 COMP-3 负零 | 与 zoned 一致归正零，decode 可接受 | 写 `00 0D` / `00 0B`，decode 报无符号负号 |
| 摊平预算 | `compile_field` 内按实际 occurs 增量累计（含 FILLER）；嵌套 FILLER 乘法超限在物化前拒绝 | 按声明上界/仅在末尾汇总；ODO 运行时 count 被误拒 |
| ODO 对象区间 | 编译后按绝对区间拒绝与表相交（跨 01 隐式重定义） | 目标落在表区间内仍接受，encode n / decode m |
| 同名 01 | 解析/布局期报 duplicate level-01 | 视图身份失效、encode 默认值覆盖主记录 |
| REDEFINES | 同父即可，层号数字可不同（撤回 0.1.21） | 要求层号相等，误拒 IBM 合法输入 |
| 固定格式 | 列 7 `D`/`d` 默认按注释整行忽略 | 调试行被当代码，布局多字段 |
| 分隔符 | 字符串/PIC 外的 `,` / `;`（后跟空白/行尾）等价空格；PIC 扫描也在它之前停 | 报非法字符；`PIC X(1);` 把 `;` 粘进模式串 |
| 编辑型上限 | digit position = 9/Z/*/P；`0` 不计：`9(31)0` 合法、`Z(31)P` 拒 | 0 计入、P 漏计 |
| 自由格式长数字 | 6 位数字 + 列 7 空白时要求代码区以级别号开头，不再误判定长 | `123456 COMP-3.` 被截成定长 |
| render 旁路 | 只给 zoned/COMP-3 写 `__nibbles`、COMP-1/2 写 `__float_hex`；裸名只第一项 | 自产 JSONL 被 parse_jsonl_row 拒绝；合成键 `F(2)` 静默丢 |
| 错误消息 | 所有保留键分支的键名/值经控制字符转义 | ESC/C1 原样进库层 DecodeError |

回归：`src/review19_test.mbt`（15 条），总计 1467 → 1482。

## 19. 第二十轮（第八轮评审）：入口收口与 ODO 规模

| 项 | 现在（实测 / 锁定） | 旧行为 |
|---|---|---|
| HFP COMP-2 精确编辑 | 文本 ≠ 显示文本时按精确十进制重算 56 位字节比对旁路；编辑分支保留 Text | Double 比较把 8.0000000000000002 当 8.0；编辑转 Float 丢精度 |
| render 合法 JSON | 浮点字段非 JSON number 文本保持字符串（`"inf"`/`"nan"`/`".5"`） | 输出裸 Infinity/NaN，parse 自拒 |
| 表格 / JSONL | `cell_text` 直接返回 Text，三处同形 | 表格 parse_double 缩成 8 |
| 无符号负零旁路 | render 不再写 sign 11/13（encode 已归一） | parse_jsonl_row 拒绝自产行 |
| strict 载体 | 静态空洞时 strict 也挂 `__record_bytes` | 成功解码的 FILLER 行无法 encode |
| 嵌套表区间 | table_spans 多段，随外层 OCCURS 平移复制 | 第二份起的对象相交漏检 |
| ODO count≤1 | count1 原地改 `(1)` 路径；count0 提前返回零宽组，不递归 | 逐叶 remove+insert O(k²)，count0 也物化后删除 |
| 自由格式判定 | 空白指示符要求代码区以合法级别号开头 | 独占 6 位数字 / `123456 789.` 误判定长 |
| ODO FILLER | `DEPENDING ON FILLER` 解析期拒绝 | 接受并取第一个 FILLER |
| CLI big ODO | 数据命令在 flattening-limit 失败时用最小 count 模板；parse_jsonl_row 失败后按行内对象值重编译重试；layout 命令仍严格 | decode/verify/encode 全部 exit 1 |

回归：`src/review20_test.mbt`（10 条）+ `cmd/copybook/review20_cli_wbtest.mbt`（1 条），总计 1493。

## 20. 第二十一轮（第九轮评审）：模板元数据与数值边界

| 项 | 现在（实测 / 锁定） | 旧行为 |
|---|---|---|
| 长十进制字面量 | 去尾随零后精确舍入；>10000 有效位显式报错 | >1000 位静默回退 binary64，同值不同字节 |
| HFP 精确文本 render | consistent 且文本≠显示文本时保留 Text | 转 FloatRaw 后缩成最短表示 |
| 无符号非零负号半字节 | 与 encode 一致省略被归一的正负 | render 产 parse 自拒行 |
| IEEE Text NaN | 固定 canonical 位模式 | `parse_double` 给出 `...0001` |
| 模板 ODO 名字/歧义 | row_key_index 补入 source_specs 的声明名/基路径 | 表内同名项缺失，裸键丢值 |
| 模板富余键 | declared_indexed_path_pic 按声明域判定；render 保留、encode 报 surplus | render 丢弃 / encode 放过 |
| 模板表格列 | render_table 对 ODO 重编译取并集（静态+实际+声明富余） | 只输出模板 min count 列 |
| 模板计数错误 | 区分不适用与计数错误并返回 | 误报 unknown field key |
| count0 结构校验 | check_unique_declared_leaf_paths 编译前检查 | 早退跳过重复字段 |
| 自由格式 6 位数字行 | 主判定要求“级别号+空白+字母名”；其余走 numbered 兜底 | `123456 05.` 误判定长 |
| count>1 展开 | 弹出源叶子后顺序追加（线性） | remove+insert 平方级 |
| `DEPENDING ON` 限定 FILLER | 路径任一段 FILLER 即拒 | `FILLER.CNT` 绕过 |
| usage 多行 | emit_diag 对 usage_text 不转义 | 换行变字面 `\x0a` |

回归：`src/review21_test.mbt`（11 条）+ `cmd/copybook/review21_cli_wbtest.mbt`（2 条），总计 1506。

## 21. 第二十二轮（第十轮评审）：模板 ODO 别名、富余键与 HFP 等价拼写

| 项 | 现在 | 旧行为 |
|---|---|---|
| 模板 ODO 裸路径/裸名 | 识别模板（`layout_is_odo_template`）后解析前按行内 ODO 重编译；`declared_key_target` 映射到第一元素，parse→encode 与直接 encode 同字节 | 白名单接受但值不入 map，写空格 |
| 模板 surplus parse/render | 声明域内未物化键写入 out（surplus 交 encode），render_jsonl 的 surplus/`!odo_resolved` 分支保留声明域键 | parse 报 unknown / render 丢键 |
| 模板 ODO 重编译失败 | render_jsonl 保留声明域非保留键（不编造 null） | 删除行内元素键 |
| HFP COMP-2 等价拼写 | `float_decimal_text_equals_display` 归一比较；等价拼写保留 FloatRaw 原字节 | 只有精确字符串相等才保留 |
| 10000 位上限 | README/API/FIDELITY 文档明确写入 | 文档缺 |

回归：`src/review22_test.mbt`（5 条），总计 1511。

## 22. 第二十三轮（第十一轮评审）：规范键拼写与模板项判定

| 项 | 现在 | 旧行为 |
|---|---|---|
| 声明下标键 | 大小写精确匹配、下标无前导零；非规范拼写 unknown field key | 接受但按原拼写存 map，encode 静默丢值；大小写别名碰撞 |
| 模板 ODO 对象 | 精确键查找；小写别名静态/模板同样拒绝 | 静态接受别名、模板报 missing |
| FILLER-only ODO 模板 | 按 ODO 项本身判定，parse 校验 count | 漏判模板，缺失/越界 count 静默通过 |
| parse 声明补循环 | 先跳过 out 已有键；精确下标键先、别名后，按 field_value 优先级取值 | 每键重建声明叶子表，普通布局 O(keys×leaves) 退化 |
| render_jsonl 别名 | `row_value_for_target` 固定优先级（完整路径→裸路径→裸名），与表格同值 | 按 Map 插入序先到先得 |

回归：`src/review23_test.mbt`（4 条），总计 1515。

## 23. 第二十四轮（第十二轮评审）：模板判定的缓存式线性化

| 项 | 现在 | 旧行为 |
|---|---|---|
| 普通布局裸名/裸路径 | 声明域补循环只在 `layout_is_odo_template` 为真时执行；普通布局由字段循环的 field_value 处理 | 每个裸键重建声明叶子表并全树查找 O(keys×leaves) |
| 模板判定 | 单趟 `collect_declared_leaf_dims` 收集 path/dims 后比较最大路径；FILLER-only 复用 | 每叶调用 find_declared_leaf_info 全树查找 O(leaves²) |
| render_table 模板富余别名 | 合成列用 `declared_key_target`（与 JSONL/parse 同源），显式下标优先于裸名 | 仅处理精确下标键，别名列缺失/不一致 |

回归：`src/review24_test.mbt`（2 条），总计 1517。

## 24. 第二十五轮（第十三轮评审）：声明索引与别名对账

| 项 | 现在 | 旧行为 |
|---|---|---|
| 声明查询 | `build_declared_index` 一次收集 leaves/别名；`declared_index_target` O(1) 查下标/裸别名 | 每键 `collect_declared_leaf_names + find_declared_leaf_info`，render_table 大布局 34s |
| FILLER-only 模板判定 | 叶子路径集合 + 前缀集合，每 ODO 项 O(1) | #ODO×#叶子 扫描 |
| encode count=0 裸别名 | 解析到第一元素目标键后缺目标即报 surplus | 忽略别名 exit 0 写空格 |
| encode count=1 裸别名 | target 在 actual_paths，field_value 写值 | 同上 |

回归：`src/review25_test.mbt`（2 条），总计 1519。

## 25. 第二十六轮（第十四轮评审）：精确路径优先与提示一致性

| 项 | 现在 | 旧行为 |
|---|---|---|
| 裸路径/裸名后备 | `field_value(field, values, exact_paths)` / `row_value_for_target(..., exact_paths)`：候选本身是任意字段精确路径则跳过 | 顶层 A 的精确键被 B.A 当裸名重复消费，一值写两字段 |
| 各入口传 exact_paths | encode_record/field_will_write/occurs_element_values/odo_counts_from_values/parse_jsonl_row_indexed/render_jsonl/render_table 均传所在布局或列集的精确路径集合 | 只按 name 回退 |
| 嵌套 OCCURS 错误提示 | 说明每个维度按声明顺序追加规范 `(i)`，示例 `G.A(1)` / `G.H.A(1)(1)` | 建议 `G(1).A`，被同一解析器拒绝 |

回归：`src/review26_test.mbt`（2 条），总计 1521。

## 26. 第二十七轮（第十五轮评审）：exact_paths 贯通旁路与手建 OCCURS

| 项 | 现在 | 旧行为 |
|---|---|---|
| layout_exact_paths | `occurs > 1` 字段展开为 `PATH(k)` 精确键，自身 `PATH` 只作首元素后备 | 含原始 PATH，render_jsonl 展开 elem 后误判为另一字段精确路径，首元素变 null |
| __nibbles/__float_hex | 裸名回退要求 `!field_paths.contains(field.name)` | B.A 先消费顶层 A 的精确路径键 |
| 模板 ODO 计数 | `dep.name` 是精确路径时不回退 | `01 CNT` 被当作 `R.CNT` 的 ODO 计数 |

回归：`src/review27_test.mbt`（4 条），总计 1525。

## 27. 第二十八轮（第十六轮评审）：手建 OCCURS 统一与退出码

| 项 | 现在 | 旧行为 |
|---|---|---|
| layout_exact_paths | 含字段自身 PATH + occurs>1 的 PATH(k) | 0.1.30 排除自身 PATH，B.A 裸名消费顶层 A，值写两字段 |
| field_value 裸名 | `field.name == base` 自身基路径放行，否则精确路径集合挡住 | 0.1.30 自身手建 occurs 的裸名被自身 PATH 挡住 |
| render_jsonl occurs>1 | PATH(k) 优先；k==1 缺失用原字段取裸路径/裸名 | 展开 elem 被自身 PATH 挡住，首元素 null |
| __nibbles/__float_hex | 裸名允许自身 base 或非 field_paths | 手建 occurs>1 裸名旁路被静默丢 |
| wasm-gc decode | 空检查前移；exit 2 闸门仅 data.length()>=rec_len 触发 | 空/短数据被报 exit 2，违反 exit 1 契约 |
| API COMP Text | Text 原样显示，Float/FloatRaw 才格式化 | API 旧段称 parse_double/format_json_number |

回归：`src/review28_test.mbt`（3 条），总计 1528。

## 28. 第二十九轮（第十七轮评审）：表格精确路径同源

| 项 | 现在 | 旧行为 |
|---|---|---|
| table_exact | `layout_exact_paths(layout)` 并入列路径 | 只由展开列路径构造，手建 occurs>1 原 PATH 丢失，B.A 裸名显示值 |
| occurs>1 首列取值 | 显式 PATH(1) 优先；缺失用原字段（occurs_originals）取裸路径/裸名后备 | 展开 elem 被自身 PATH 挡住或误用别字段裸名 |
| implementation §15 | Text 原样显示（0.1.23 起），旧行为列入历史 | 仍称 Text 走 format_json_number |

回归：`src/review29_test.mbt`（1 条），总计 1529。

## 29. 第三十轮（第十八轮评审）：表格后备与列序

| 项 | 现在 | 旧行为 |
|---|---|---|
| 手建 occurs>1 首列（PATH 带 (1)） | 显式 PATH(1) 优先；缺失用原字段 field_value 取后备 | 先对拼出的 elem 查，split_index_suffix 剥全部下标，裸路径/裸名先命中 |
| 模板 ODO 列序 | 列按声明叶路径序 + 各维数字下标排序（table_decl_rank） | 静态列先、实际列后补，尾随字段插到新元素前 CNT X Z X |

回归：`src/review30_test.mbt`（2 条），总计 1531。

## 30. 第三十一轮（第十九轮评审）：occurrence-major 表格列序

| 项 | 现在 | 旧行为 |
|---|---|---|
| ODO 表格列排序 | `table_order_key` 遍历声明树：兄弟序号 + 各层 OCCURS 下标作为排序键（occurrence-major） | 按声明叶路径 rank 排序，多叶 OCCURS 组排成 A(1),A(2),B(1)（叶主序） |
| 多叶 OCCURS 组 | A(1),B(1),A(2),B(2) 与 JSONL/字节序一致 | A(1),A(2),A(3),B(1)… |

回归：`src/review31_test.mbt`（1 条），总计 1532。

## 31. 标准兼容收口（0.1.35，回应报名初审）

| 项 | 现在 | 旧行为 |
|---|---|---|
| 交付范围声明 | 新增 [STANDARD.md](../STANDARD.md)：ISO/IEC 1989:1985 数据描述部分 + IBM Enterprise COBOL ARITH(EXTEND) 完整标准兼容交付范围 | README/SCOPE 自称「COBOL 数据描述子集」，初审按子集驳回 |
| ARITH(EXTEND) DISPLAY | 1..31 位全链路：parser 上限、layout 宽度、`check_pic_scale` 31、`pic_is_reportable` 31、zoned 编解码/JSONL 宽十进制 | DISPLAY 19..31 被 18 位上限拒绝 |
| COMP / COMP-5 | 仍为 1..18 位（8 字节二进制容器） | 不变 |
| OCCURS 表处理子句 | `INDEXED BY` / `ASCENDING KEY` / `DESCENDING KEY` 解析并校验，不改变存储布局 | 解析期报错，作为排除项 |

回归：`src/standard_compat_test.mbt`（5 条），总计 1537。

## 32. 第三十四轮（2026-12-16）：COBOL 数据描述语义修正

| 项 | 现在 | 旧行为 |
|---|---|---|
| COMP-1/2 带 PIC | 解析期拒绝（IBM《Computational items》：内部浮点不得写 PICTURE）；手建 PicClause 非零 digits/scale/storage 也在布局层拒绝 | `PIC S9(4) COMP-1` 被接受，报告印 `S9(4) COMP-1`，实际宽度固定 4/8，位数/scale 全是摆设 |
| 组级 COMP-1/2 | 无 PIC 的浮动项在建树确认有子项后转为组项，子项继承固定 4/8 字节宽度 | 解析期直接合成浮点 PIC，合法组项被误报「基本项不能有下级项」 |
| 无 PIC 叶子继承 COMP/COMP-3 | 按有效 USAGE（显式或组级继承）解析期拒绝，要求补 PIC | 仅检查本项 group_usage，继承形态被静默当零宽度空组丢弃，后续字段偏移前移 |
| SIGN 写在 COMP 族 | 非 DISPLAY 数值 USAGE 解析期拒绝；组级 SIGN 须有可作用的带 S DISPLAY 数值叶子 | 照收后静默忽略，调用方误以为 SIGN IS SEPARATE 生效 |
| 纯 77 copybook | 各独立项按声明顺序连续分配（3 + 5 = 8，B 偏移 3） | 每个 77 都重置到偏移 0，长度取最大值 5，B 覆盖 A |

同时删除内部遗留脚本 `scripts/commit-with-date.ps1`；测试中的约 50 处
`PIC ... COMP-1/2` 非法写法改为裸 `COMP-1/2`。回归：`src/review34_cobol_semantics_test.mbt`
（6 条），总计 1553。

## 33. 第三十五轮（2026-12-17）：数据描述子句的 IBM 语法约束

| 项 | 现在 | 旧行为 |
|---|---|---|
| REDEFINES 子句位置 | 必须是名字后的第一个子句（`p.pos == clause_start`） | `05 B PIC X(2) REDEFINES A.` 照收 |
| REDEFINES 相邻性 | 重定义项必须紧邻被重定义存储；线性 block 扫描，多个连续视图与链式 `C REDEFINES B` 仍合法 | 只查同名兄弟，中间插入新存储的项也照收 |
| 被重定义项含 OCCURS | 布局期拒绝（可重定义带 OCCURS 子项的组） | `05 M OCCURS 2 ... 05 V REDEFINES M` 照收 |
| REDEFINES 子树含 VALUE | 解析期拒绝 | 照收，VALUE 对视图无意义 |
| JUSTIFIED LEFT | 任何类别解析期拒绝（IBM 只有 `JUSTIFIED [RIGHT]`） | 字符类上接受并当作“显式默认” |
| EXTERNAL / GLOBAL | 仅 level-01；重复写拒绝 | 所有层级静默吞掉 |

回归：`src/review35_data_description_syntax_test.mbt`（6 条），总计 1559。

## 34. 第三十六轮（2026-12-17）：VALUE 容量校验与 SYNC 重复检测

| 项 | 现在 | 旧行为 |
|---|---|---|
| VALUE 数值容量 | 整数位超过 PIC 整数位、或有效小数位（尾随零不计）超过 PIC scale，解析期拒绝 | `PIC 9(3) VALUE 12345` / `PIC 9(2) VALUE 1.5` 照收，初值装不进字段 |
| VALUE 字符容量 | 字符数超过 PIC 字符数（N 按 UTF-16 码元），解析期拒绝 | `PIC X(2) VALUE "ABCDE"` 照收 |
| 重复 SYNC | 同一项重复写 `SYNC` / `SYNCHRONIZED` 解析期拒绝 | 后者静默覆盖前者 |

回归：`src/review36_value_and_sync_syntax_test.mbt`（5 条），总计 1564。
