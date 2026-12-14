# INVARIANTS — copybook

本轮（2026-12-03 第六轮）：**找出代码里所有没写出来的规矩，要么证明它成立，要么找出反例。**

每条给出：陈述 → 代码为什么依赖它 → 证明或反例 → 锁住它的测试。
「证明」= 封闭有界域上穷举，或封闭域论证。含糊的「应该没问题」不算。

---

## 已证明成立（P）

### P-1 十进制 JSONL 往返在 1..18 位全宽度上逐字节恒等

**陈述**：`decode → render_jsonl → parse_jsonl_row → encode` 这条链对任意
`S9(n)` / `S9(a)V9(b)` / `S9(n) COMP-3` 形状，输出字节与输入记录**完全相同**。

**为什么需要**：这是 README / API.md 明文承诺的往返契约。它一旦静默失效，
用户看到的是一份「decode 成功、encode 成功、字节不同」的数据，而 `verify`
（内存路径，不经 JSON）仍然报 `byte-identical roundtrip` —— 两条路径给出
互相矛盾的结论，而绿的那条是假的。CB-44 / CB-2 / CB-21 都是这个形状。

**证明（家族级穷举）**：`src/jsonl_decimal_class_test.mbt` 枚举
`位数 n ∈ 1..18 × 6 种数字模式 × zoned/COMP-3 × 正负 = 432 格`，
`skipped=0 failures=0`。数字模式包含全 9、全 0、交替、系数恰为 2^53、
2^53+1（ties-to-even 陷阱）、首尾非零。

**锁**：`src/jsonl_decimal_class_test.mbt`（1 条，432 格）。

---

### P-2 COMP-3 的字节数等于 `(n + 2) / 2`，且偶数位最左半字节必为 0

**陈述**：`decode_packed` 要求 `bytes.length() == (total_digits + 2) / 2`；
`total_digits` 为偶数时 `bytes[0] >> 4` 必须为 0。

**为什么需要**：这是 wire 格式的一部分。构造侧（含测试、含第三方生成器）
算错一位，解码器就直接拒收；反过来若解码器放宽，就会把两种不同的字节串
读成同一个值，破坏 P-1 的往返唯一性。

**证明**：实测 `S9(n) COMP-3` 的 `byte_length`：n=1→1、2→2、3→2、4→3、
5→3、6→4、7→4、8→5，逐一符合 `(n+2)/2`。这条被我自己的第一版测试构造
违反过（补零策略错、末位丢失、n=1 越界），三次都是测试红、产品绿 ——
**缺陷在测试构造侧，不在产品侧**，这条记录就是为了说明这一点。

**锁**：同上 432 格（COMP-3 占 216 格）。

---

### P-3 zoned 的符号半字节在**高**半字节（默认 TRAILING）

**陈述**：`S9(n)` 默认 `SIGN TRAILING` 时，末字节高 4 位是符号区
（`0xC` 正 / `0xD` 负），低 4 位是最后一位数字；其余字节高 4 位是 `0xF` 区。

**为什么需要**：这是 IBM z/OS 的 zoned 布局。写反了（符号在低半字节）
会得到「数字位是 C/D」的非法输入，而错误信息 `zoned digit nibble is 0xC,
expected 0..9` 会指向偏移 0 —— 让人以为是数据坏了，不是构造反了。

**证明**：`decode.mbt` 的 `decode_zoned` 判据是 `lo > 9 → 报错`（行号会随改动漂移，看函数名），即低半字节必须是数字。
我第一版测试按「符号在低半字节」构造，`S9(1)` 立刻红并给出上面那条消息；
改成高半字节后 432 格全绿。

**锁**：同上 432 格（zoned 占 216 格）。

---

## 反例（规矩被违反，或我预期的规矩并不存在）

### C-5 CB-44 的两处修复**已无法通过回退复现原缺陷** —— 现有证据是空的

**陈述（我本来要证明的）**：`jsonl.mbt` 的 `preserve_number_repr=true`
（site A）与 `Some(r) => match parse_decimal_text(r) {...}`（site B）
是 CB-44 的必要修复；回退任一或全部，往返必须变红。

**反例（实测）**：

| 回退范围 | 我新写的 432 格 | 原有 5 条 CB-44 测试 |
|---|---|---|
| 只回退 site A | 全绿 | **全绿** |
| 回退 site A + site B | 全绿 | **全绿** |

结论：在 1.0.0-rc1 这个工具链上，**两处都回退也无法让任何测试变红**。
所以「这两处修复仍然必要」这件事，此刻**没有可执行证据**。

**为什么不当成「冗余可删」**：第 43 轮的实测记录写着
`S9(8)V9(9)`：in `…f3f9f0c8` → jsonl `60131688.376183908` → out `…f3f9f0c5`
（末位 8→5），那次是真的。可能的原因有两个，我无法在这一轮区分：
1. 上游 `@json.parse` 的 `repr` 行为变了（默认就保留）；
2. `format_json_number` 对这批值恰好无损。

**处置**：两处都留着，把这条**否证**写进测试文件的头部注释与本文件。
要判定需要拿到能复现旧行为的工具链版本，或用 `git bisect` 定位上游变更 ——
都没有做。**这是一条明确的未完成项，不是已完成的修复。**

**覆盖它的测试**：`src/jsonl_decimal_class_test.mbt` 现在只对 P-1 负责，
不再声称自己是 CB-44 的锁（文件名与测试名已改掉 `CB-44` 字样，
以免下一个人误以为覆盖了它）。

---

### C-6 文档计数锁的死角：`Total tests:` 与源码树 `test "` 块数可能不一致

**陈述（代码假定的）**：数 `^test "` 的块数 == `moon test` 报的 `Total tests:`。

**反例**：`moon bench` 的块写成 `test "…" (it : @bench.T) {`，它以 `test "`
开头但 `moon test` 不跑它。recall 与 bitnum 两个仓本轮都撞上了这条
（recall：3 个基准块让计数器答 827 而实际 820）。copybook 本轮没有加基准
进 `src/`，所以没触发 —— 但**同一条规矩在两个仓已经被证伪**，copybook 的
`doc_test_count_lock_wbtest.mbt` 里没有这个例外，下次有人加基准就会红。

**处置**：记录在此，不改 copybook 的计数器（改它就是三处同时改文档锁，
超出本轮范围）。recall 侧已修，可作为下次的模板。

---

## 本轮没能证明也没找到反例的（待办）

- `__tail_gap` 的区间是否恒为「有序且互不重叠」——`encode` 侧有一条
  `tail_spec_equals_current` / `gap_spec_maximal` 的判定（CB-45），但
  「区间集合本身有序不重叠」这条更强的前提没有单独断言。
- `digits` 字段是否恒为「只数整数位」（`PIC 9(3)V9(2)` 的 `digits` 是 3 还是 5）——
  代码里两种用法都出现过，未定论。
- 每个 `COMP` 项是否恒为叶子（`COMP` 项下不能有子项）——解析器接受，
  编译期似乎没有拒绝。
- JSONL 写入侧与读取侧对「数字拼写」的约定是否逐字一致 —— P-1 从**字节**
  层面证明了往返，但没有证明「写出的文本恰好是 `Decimal::to_string` 的形态」。

### C-7 `SYNC` 被写成「已声明的简化」之后，四轮审计全部失效 —— 验收一次就否掉

**这是本仓最严重的缺陷，也是唯一一条由外部判据发现的。**

**陈述（验收判定）**：IBM COBOL 的 `COMP SYNC` 字段对齐计算错误，导致标准定长
记录的字段偏移和记录长度错误，无法解码。

**反例（外部）**：IBM 与 Fujitsu 的规范都给出确定的算法与例题。
本仓对

```cobol
01  WORK-RECORD.
    05  WORK-CODE                 PICTURE X.
    05  COMP-TABLE OCCURS 10 TIMES.
        10  COMP-TYPE             PICTURE X.
        10  COMP-PAY              PICTURE S9(4)V99 COMP SYNC.
        10  COMP-HOURS            PICTURE S9(3) COMP SYNC.
        10  COMP-NAME             PICTURE X(5).
```

的标准答案是 **161 字节**；修复前本仓给 **121 字节**，且每个 `COMP` 字段的
偏移都整体错开。拿这样的布局去读主机数据，数值全部错位。

**为什么四轮内部审计都没抓到 —— 三条方法错误，逐条都值得记：**

1. **缺陷被写进了文档，之后每轮以文档为判据。**
   `sync_clause_test.mbt` 的注释写着「**不实现 IBM 对齐**……本轮做的是让缺陷
   可见」，README 把它列进「已声明的简化」。一旦一条缺陷被写成「有意的限制」，
   后续任何「代码是否与自身文档一致？」的审计都会答 YES。这是**判据被自己的
   文档污染**，不是疏忽。
2. **所谓「独立 oracle」与实现共享同一个错误前提。**
   第 43 轮的记录是「独立 Python oracle 做差分 + 穷举，布局算术 1840 例对拍
   0 失配（工具侧干净）」。那个 oracle 实现的是**本仓**的布局规则（无对齐），
   两边从同一个错误前提出发，对拍当然 0 失配。**差分测试只能发现两份实现之间
   的分歧，发现不了两份实现共同的错误。** 唯一能发现它的是外部规范。
3. **878 条测试锁的全是「自洽」，而自洽对任何偏移方案都成立。**
   `decode → encode` 逐字节相等在任何偏移下都成立（整体平移 4 字节照样往返
   一致），所以 `verify` 一路报 `byte-identical roundtrip`。**自洽性原理上
   无法发现「错但一致」的布局。**

**仓库自己预言过这件事，但没人执行**：`sync_clause_test.mbt` 第 79-81 行原文
「布局本身仍是「不对齐」的旧口径（记录 4 字节），这是**已知限制**而非回归：
若将来实现对齐，这条断言会红，届时同步更新为 IBM 的 5 字节。」
—— 预言准确，且已经预告了正确的期望值，只是连续四轮都把它当成「已知限制」读过去了。

**修复**（2026-12-04）：
- 新增 `sync_alignment_boundary`：BINARY/COMP 1-4 位 → 2、**>=5 位 → 4**、
  COMP-1 → 4、COMP-2 → 8、COMP-3/DISPLAY → 0（SYNC 当注释）。
  判位用 `storage_digits`（PIC 数字位总数），**不是** `digits`（整数位）。
- slack 插在对齐项**之前**，计入所属组长度；REDEFINES 视图不对齐；
  组带 OCCURS 且含 SYNC 时元素长度取整到组内最大 m、slack 追加在每元素末尾；
  叶子自带 OCCURS 同理。
- 两道权威例题逐值复现：IBM 的 WORK-RECORD = **161 字节**（`COMP-PAY@4`、
  内部 2 字节 slack）；Fujitsu EXAMple 7-29（`G@0`、`H@8` 前 3 字节 slack、
  `A` 与 `B` 都是 12 字节）。

**我第一版也写错过一次，由例题当场打出**：判位用了 `digits`（整数位），
`S9(4)V99` 被当成 4 位 → m=2，于是 WORK-RECORD 算出 121 而不是 161。
这正是「用外部标准验证」比「用自洽验证」强的地方 —— 它一秒钟就指出了
错误的**具体数值**。

**处置（写下来免得下一轮又忘）**：这类「已声明的简化」必须在 README 里显式
带一个**外部判据**（规范条目 + 例题标准答案），否则它会在审计里变成不可见的
假设。凡是「我们有意不实现 X」的条目，都要同时写「X 的权威判据是什么、
用它测会得到什么数」。


---

## 2026-12-10 第三轮：三条「静默面」的判据

这一轮不对应新的功能，只把三处「代码里没写出来的规矩」显式化。每条的判据
都是**外部**的（COBOL 句法 / IBM 存储模型 / 错误面一致性），不是自洽检查。

### P-4 同一数据项上每个子句至多出现一次

**陈述**：重复的 `PIC` / `USAGE` / `SIGN` / `OCCURS` / `REDEFINES` / `VALUE`
在解析期报 `SyntaxError`，消息带首次声明的行。

**为什么需要**：旧实现后者覆盖前者，`exit 0` 且 `stderr` 零字节。被吞掉的
是**布局**：`PIC 9(3) PIC X(5)` 让 `A` 变 5 字节，其后每个字段偏移整体后移 2，
下游按错偏移读整条记录。自洽往返（`verify`）在这种错法下照样绿 —— 与 C-7 的
SYNC 同一形状：错得很稳定。

**判据**：COBOL 的 data description entry 语法里每个子句出现零次或一次。

**锁**：`src/duplicate_clause_test.mbt`（7 条）。

### P-5 level-77 不属于记录

**陈述**：存在 level-01 时，`RecordLayout::byte_length` 等于各 01 的最大值，
与 77 的长度无关；77 不进 `fields`（不进数据面），但仍在 `all_fields` 里可查，
`render_layout` 用一行 `NOTE:` 列出。

**为什么需要**：旧实现把 01 与 77 混进同一个高水位取 max。`01` 4 字节 +
`77 X(200)` 得到 LENGTH 200，于是**这份 copybook 读不了任何 4 字节的真实记录**
（`record too short: expected 200, got 4`）。这不是精度问题，是可用性问题。

**判据**：IBM 的 level-77 是 stand-alone item，分配在 WORKING-STORAGE，
从来不参与 FD 的记录布局。

**锁**：`src/level77_record_length_test.mbt`（4 条）、`level77_placement_test.mbt`。

### P-6 JSONL 解析的错误面是 `DecodeError`

**陈述**：`parse_jsonl_row` / `parse_jsonl_rows` 返回
`Result[_, DecodeError]`，具体原因包在 `InvalidJson(detail)` 里。

**为什么需要**：此前是全库唯一一处 `Result[_, String]`。调用方无法按类别匹配，
也拿不到统一 `to_display`；而 CLI 的其他错误都走 `DecodeError`，同一条命令的
两个失败源在文案与类型上分家。

**锁**：`src/jsonl_strictness_test.mbt` 等 30+ 条断言（已改为
`e.to_display().contains(...)`）。

## 2026-12-11 第四轮：声明与实现的容量对齐

### P-7 宽系数（19..38 位）在三条路径上逐字节恒等

**陈述**：`PIC S9(n) COMP-3`（n ≤ 31）的任何合法值 —— 包括 20..31 位、超出
`Int64` 的幅值 —— 都有：`encode(decode(bytes)) == bytes`、
`encode(parse(render(decode(bytes)))) == bytes`，且 `Decimal::to_string()` 给出
精确的十进制原文。

**为什么需要**：这是复审意见 2 的正面判据。旧实现把「字段宽度上限」与「值上限」
混为一谈：布局按 31 位算，decode 却在 19 位处报
`packed decimal exceeds supported Int64 magnitude`。声明支持的字段拒收合法值，
比「不支持」更糟 —— 使用者按 copybook 准备的数据会被工具判成数据错误。

**构造**：系数两条表示（窄 `Int64` / 宽数字串），`wide_digits` 为 `Some` 时
`coefficient` 恒为 0；`magnitude_digits()` 是唯一读数入口。JSONL 侧沿用
「`repr` 原文优先」的既有设计（`Json::number(repr=to_string())`），因此 31 位
数字在文本上不经 `Double`。

**判据**（外部）：IBM `ARITH(EXTEND)` 下 `PACKED-DECIMAL` 数字位上限 31；
`10^31 − 1` 是合法值。

**反向验证**：把 `decimal_from_magnitude` 的宽分支改回「> `Int64` 报错」后，
`wide_decimal_test.mbt` 的 31 位用例、`packed_standard_test.mbt` 的
「31-digit field above Int64 magnitude decodes exactly」、`manual_numeric_overflow_test.mbt`
的两条 19 位用例同时变红；恢复即绿。

**锁**：`src/wide_decimal_test.mbt`（8 条）、`packed_standard_test.mbt`、
`comp5_range_test.mbt`、`manual_numeric_overflow_test.mbt`。

### C-8 「值上限 = `Int64`」曾被当作已声明边界写进 README/API

**事实**：0.1.10 及以前的 README「数值容量上限（Int64 系数）」与 API.md
「位数上限不是取值上限」都写着「值的绝对值必须 ≤ 2^63−1，超过即拒绝」。
那句话**准确描述了当时的实现**，也通过了前六轮审查 —— 因为它是一条稳定的、
有测试锁定的行为，问题在于它与同一份文档里「`PACKED-DECIMAL` 支持 31 位」
的声明放在一起时，读者会得到「值域有 31 位、但实际只有 19 位」这个自相矛盾的
结论。

**教训**：把实现限制**写进范围文档**只能防止「误以为支持」，不能把限制变成
标准语义。当声明与限制冲突时，正确做法是修实现（本轮），或者把声明的位数
上限降到实现能兑现的水平；不能两件事都留着。`SCOPE.md` 现在把「字段位数」
「合法取值」「表示层上限」三件事分表写明，就是为了避免下一次同类混淆。

**归档**：`SCOPE.md` 第 3.3 / 4.1 节；`CHANGELOG.md` 0.1.11。

## 2026-12-13 第五轮：解析期拒绝与浮点字面量的四条不变量

这一轮的性质与 C-7 相同：被判定的都是「静默取一个值」，而坏掉的是**布局**或
**落盘字节** —— 自洽往返（`verify`）在它们身上一律是绿的。

### P-8 同一个数据项上每个子句至多一次（本轮扩到 `JUSTIFIED` / `BLANK WHEN ZERO`）

**陈述**：P-4 列的六种子句之外，`JUSTIFIED` 与 `BLANK WHEN ZERO` 的重复现在也在
解析期报 `SyntaxError`，消息带首次声明的行号。

**为什么需要**：这两个子句改写的是**字节**而不是宽度 —— `JUSTIFIED RIGHT` 与
`JUSTIFIED LEFT` 的落盘分别是 `40 40 40 C1 C2` 与 `C1 C2 40 40 40`。旧实现让后者
静默覆盖前者，`verify` 照样报 `byte-identical`（自洽在任何对齐方案下都成立），
只有拿主机数据的对齐去比才看得出 —— 与 C-7 同形。

**判据**：COBOL data description entry 里每个子句零次或一次（与 P-4 同一条）。

**锁**：`src/review14_parser_clause_test.mbt`（P1 两条）。

### P-9 `DEPENDING ON` 的目标名必须真实存在

**陈述**：`OCCURS ... DEPENDING ON x` 的 `x` 在整份 copybook 里找不到同名数据项时，
解析期报 `SyntaxError`（附最接近的可用名字）。

**为什么需要**：旧实现 layout 按上界静默展开、`decode` / `encode` 在运行期才报错，
且报的是一类不相干的错 —— 同一份 copybook 在一条命令的两个阶段得到两种结论。

**判据**：`DEPENDING ON` 的 identifier 必须指向同一 copybook 内的数据项（COBOL 的
限定名规则）。

**锁**：`src/review14_parser_odo_test.mbt`（5 条）。

### P-10 字符类 PIC 不含 `S` / `V` / `P`

**陈述**：`PIC A(2)P(3)` / `PIC X(3)V` / `PIC SX(2)` 解析期报错；数值类 PIC 上的
`S` / `V` / `P` 照旧生效。

**为什么需要**：这三个符号在字符类里没有语义位置，静默丢弃会让字段**变窄**，
其后每个字段的偏移整体前移 —— 布局错、往返仍自洽。

**判据**：IBM「Symbols used in the PICTURE clause」（`S` / `V` / `P` 只出现在数值类）。

**锁**：`src/review14_parser_clause_test.mbt`（P6 五条）。

### P-11 非零浮点值不得塌成 0 / ±Inf

**陈述**：`Decimal`（含 `from_parts` 造的极端 scale）与 JSONL 浮点字面量在转成
HFP / IEEE（`COMP-1` 为 binary32、`COMP-2` 为 binary64）时，若幅值非零而结果为 0 或 ±Inf，一律报错。`|scale| <= 308`
按最近偶数一次正确舍入（第五轮评审：`Decimal` 走规范十进制文本，
`Decimal::from_parts(1, 23)` 的 IEEE COMP-2 为 `3b282db34012b251`，与 JSONL
`1e-23` 同字节）；`scale = 309` 落成真 denormal（10^-309 在 binary64 里可表示）。

**为什么需要**：`00 00 00 00` 是**合法**的 +0，所以「非零值塌成 0」产出的记录在
字节层面完全正常，`verify` 也发现不了（这一行根本没进过 decode）。与 CB-20-3
「静默补 `0x40`」同一形状：静默修正产出的是合法字节。

**判据**：IEEE 754 的值域 —— `COMP-1`（binary32）最小非零 `2^-149`、`COMP-2`（binary64）最小非零 `2^-1074`（denormal 下界约 `4.94e-324`）—— 与 IBM HFP 的下界 `2^-260`。

**锁**：`src/review14_c1_float_literal_collapse_test.mbt`（7 条）、
`src/decimal_float_scale_test.mbt`、`src/review17_n1_decimal_float_test.mbt`。

### C-9 「`0xF` 是 zoned 正号」这条错误在文档里活了很久 —— 反例就在同一份文档里

**事实**：`FIDELITY.md` §4 的默认写法表把「zoned，正」写成 `0xF`，而同一文件 §2.2
两行之后写的就是 `PIC S9(3)` 的值 123 → `F1 F2 C3`。两条断言在同一份文档里互相
矛盾，十二轮评审都没发现 —— 因为没有人**拿命令行去对**（0.1.17 实测：`S9(3)` ←
`{"R.A":123}` → `F1 F2 C3`；`9(3)` ← `{"R.U":123}` → `F1 F2 F3`）。

**教训**：文档内部的矛盾不会被任何测试发现。「默认值表」这种浓缩表述必须与紧邻
的字节示例交叉核对，且核对方式是**跑**而不是读 —— 与 C-7 的「判据被自己的文档
污染」是同一类失败的另一半：那次是文档骗过了审计，这次是文档骗过了自己。

## 2026-12-13 第六轮（第十五轮评审）：语法边界与「同一份数据的两个入口」

这一轮的缺陷形状分成两族，判据都不是自洽检查：

- **族 A：数据描述项的边界由句法决定，不由「看得下去」决定。** 少一个句点就少
  一整条数据项；`SIGN` 少一个位置词就没有字节布局；`DEPENDING ON` 的目标名同名
  时「猜一个」等于让 decode 读错计数器。这三种都**不会**让 `decode ∘ encode`
  变红 —— 错得稳定，与 C-7 / P-4 同形。
- **族 B：同一个库的中心两条入口说法不同。** `decode_record` / `decode_record_ordered`、
  `render(decode(x))` / `render(parse(render(decode(x))))`、JSONL 里的 `-0` 与表格里的
  `-0`、`find` 对组级与叶级 `OCCURS` 的两个方向。判据是**把两条路径的输出对撞**，
  而不是各自跑一遍。

### P-12 `SIGN` 子句的位置词必需（0.1.18）

**陈述**：`SIGN [IS] {LEADING|TRAILING} [SEPARATE [CHARACTER]]` —— 位置词
（`LEADING` / `TRAILING`）必需，`SEPARATE` 只能跟在它后面。裸 `SIGN SEPARATE`
/ `SIGN IS SEPARATE` / `SIGN SEPARATE CHARACTER` 与错序的 `SIGN SEPARATE LEADING`
解析期报错。

**为什么需要**：`SEPARATE` 只说明「符号独占一个字节」，不说明它在数字之前还是
之后 —— 两种布局的字节序完全不同（`4E F1 F2 F3` vs `F1 F2 F3 4E`），而宽度相同。
接受它等于让编码器替调用方选一个，`verify` 两头用同一种选法所以永远绿。

**判据（外部）**：IBM《SIGN clause》的语法图。

**锁**：`src/review15_r3_sign_separate_test.mbt`（5 条）——含「旧实现恰好拒了
错序那一种、接受了裸写法」的反向对照。

### P-13 数据描述项的边界只由句点决定（0.1.18）

**陈述**：`88` / `66` 条目缺句点时解析期报错并点名级别号；一条 `88` 缺句点
**不会**被解释成「下一条是这个条件名的残留」。

**为什么需要**：旧实现把下一条吞掉，`layout` 报 3 字节而真实记录 5 字节，
`encode` 照这个短布局写 —— 保真判据（`decode ∘ encode`）在这个错法下是绿的。

**判据**：COBOL 用句点终止数据描述项；`88` / `66` 也是数据描述项。

**锁**：`src/review15_pa1_88_dot_test.mbt`（5 条）。

### P-14 `DEPENDING ON` 的目标必须唯一解析且不可变址（0.1.18）

**陈述**：目标（a）上溯路径里没有 `OCCURS n>1` 的祖先，（b）在声明序上不位于同一
条 `01` 内「含 ODO 的项」之后，且（c）在整份 copybook 里唯一（否则要求限定名）。
违反任一条解析期报错，消息点名对象与原因。

**为什么需要**：三种形态各自都「能跑出一条结果」，但结果与记录字节不符 ——
(a) 外层每个元素各有一份计数器，而 decode 只有一条记录级计数表；(b) 目标自己的
偏移随前一张表的实际长度浮动，`encode` 写出的字节 `decode` 读不回（实测
`field 'CNT2' out of bounds`）；(c) 拼出来的「ODO 项的父前缀 + 对象名」是布局里
根本不存在的路径（实测报 `R.G.CNT … not present`，而真实路径是 `R.CNT`）。

**判据（外部）**：IBM《OCCURS DEPENDING ON clause》—— object 不能变址。

**锁**：`src/review15_pa6_odo_target_test.mbt`（11 条）、`src/review15_pa4_qualname_test.mbt`
（4 条，含「限定名解析成唯一完整路径」）、`src/review15_d1_odo_object_path_test.mbt`
（8 条，`occurs_depending_on` 存绝对路径后 decode/verify 真的能跑）。

### P-15 `RecordLayout::find` 的查询域与 `fields` 一致（0.1.18）

**陈述**：四步规则（`fields` 精确命中 → 裸路径取 `name(1)` → `all_fields` 精确命中
→ 名字/后缀匹配）；组级与叶级 `OCCURS` 上两个方向都对称。

**为什么需要**：decode / encode 侧解析 ODO 目标依赖它 —— `DEPENDING ON` 记的是
未展开路径（`R.T.N`），记录里的键是 `R.T.N(1)`。旧实现只扫 `all_fields`，于是
组级 `OCCURS` 上 `find("R.T.A(1)")` 是 `None`（元素键查不到）、叶级上是
`find("R.T.A")` 是 `None`（裸路径查不到），两个方向各错一次。

**锁**：`src/review15_o4_find_domain_test.mbt`（5 条）。

### P-16 JSONL 行是幂等文本（0.1.18）

**陈述**：`render_jsonl(layout, [parse_jsonl_row(layout, line)])` 与 `line` 逐字节相同，
且旁路键（`__*_hex` / `__*_gap` / `__nibbles` / `__float_hex`）在再渲染后仍能
`encode_record` 回原记录；数值类字段再渲染后仍是 JSON number。

**为什么需要**：`render_jsonl` 的 docstring 与 API §6 承诺了这件事，且
`decode > a.jsonl; decode` 之外的「导出两次」工作流依赖它。旧实现让旁路键整块
消失，第二次输出喂回 `encode` 被 CB-20-3 判成数据缺失。

**锁**：`src/review15_o1_jsonl_reexport_test.mbt`（4 条）、`o2_number_reexport_test.mbt`
（5 条）、`o3_odo_reexport_test.mbt`（3 条，含「不编造 `null` 键」）。

### P-17 同一个 JSON 对象里重复的键不可能是有效信息（0.1.18）

**陈述**：重复键在 `parse_jsonl_row` 阶段拒绝（`InvalidJson`），消息给出两个
字符位置；**键按解码后的名字比较**（`"a"` 与 `"\u0061"` 是同一个键，转义拼写
同样判重）；嵌套对象同样查；数组里不同对象的同名键不算重复。

**为什么需要**：`core/json` 取后者，于是 `{"R.B":1,"R.B":2}` 会静默编码成 2 ——
写这一行的人以为自己表达了 `1` 和 `2` 两件事。与「缺键 = 数据缺失」同族：
编码器不替调用方猜。

**判据**：RFC 8259 的「object 名字应当唯一」（写成 MUST/SHOULD 的分歧在这里不
重要 —— 静默取一个值已经足够构成拒收理由）。2026-12-14 起判重本身由
`@json.parse(reject_duplicate_keys=true)` 在解析时顺手完成，只有它真的报
`DuplicateKey` 才回头跑带位置的诊断扫描；裁决与消息不变。

**锁**：`src/review15_r1_jsonl_dup_key_test.mbt`（7 条）、
`src/review16_j3_dup_key_prescreen_test.mbt`（6 条，含转义拼写与嵌套容器）。

### P-18 `--out` 与输入的内容同一性（0.1.18）

**陈述**：`--out` 已存在、且内容与 `--json` / `--copybook` 逐字节相同时拒写
（`exit 2`、零字节写出、输入哈希不变）。

**为什么需要**：路径拼写比较有一个能证明的上限 —— 8.3 短名、硬链接、符号链接
都是同一个文件的不同名字，词法归一一个也看不见。此前文档把「符号链接拦不住」
写成已知边界，而这一条正好把它补上（实测三条 `exit 2`）。

**判据**：内容相同 ⇒ 可能是同一份数据；覆盖输入是丢文件，代价单向。

**锁**：`cmd/copybook/review15_c1_out_alias_wbtest.mbt`（5 条）。

### C-10 三份文档都指向一个不存在的段落，而没有任何判据发现它

**事实**：`README.md`（「见 API.md 的保留键小节」、`jsonl.mbt` 那段「第 6 节保留键
契约」）、`FIDELITY.md`（「按 API.md §6『视图不写』处理」）、`CHANGELOG.md` /
`REVIEW.md`（「边界已在 `API.md` §6」）都引用了 §6 里的一个**小节**，而 `API.md`
第 6 节此前只有散段落、没有那个小节标题 —— 引用成立与否从来没有判据，于是也没人
发现。本轮把 §6.1 / §6.2 两个小节标题补出来（再渲染幂等、保留键与解析错误面，
后者含重复键判据），引用才落到实处。

**教训**：与 C-9 同形但更弱 —— 那次是内容自相矛盾，这次是**引用悬空**。
文档之间互相指向时，被指向的那一节要有一个**能被 grep 到的标题**；「见第 N 节
某小节」这种自然语言指路，最好像代码符号一样有唯一落点。

**处置**：`API.md` 第 6 节加 `### 6.1` / `### 6.2` 两个标题；三处引用改为指向小节名。
没有加测试 —— 文档引用的完整性不在测试可达范围内，这一点如实记在这里。

## 2026-12-14 第十六轮：三条可测的等价

### P-19 `decode_record_ordered` 的列数等于按 `occurs` 展开后的静态元素数

**陈述**：无论 ODO 运行期收缩到几个元素，`decode_record_ordered(layout, rec)`
返回的数组长度都等于静态 `layout.fields` 按 `occurs` 展开后的元素数，顺序同静态
布局；parser 产物已展开，故通常等于 `layout.fields.length()`；手建未展开的
`occurs > 1` 每元素一列。运行期不存在的元素是 `Null`，后面的列不前移。

**为什么需要**：按静态列号 zip 的消费者（表格、导出器）此前会读到错位的值：
`CNT=1` 的记录 `F1 C1 E3` 返回 3 列 `[1,"A","T"]`，`TAIL` 被读成
`R.T.X(2)`，末字段凭空消失。

**锁**：`src/review16_d2_ordered_odo_columns_test.mbt`（4 条，含 `CNT=0`、
`CNT=1`、`CNT=3` 与静态列映射四种形态）。

### P-20 批量入口的空洞载体与整条载体等价

**陈述**：同一份数据，`decode_records`（默认只挂 `__tail_hex` /
`__filler_hex`）与 `decode_record`（挂整条 `__record_bytes`）产出的行在
`render_jsonl` 上逐字节相同，`encode_record` 回写的字节也相同 —— 包括把一个
视图改成 `Null`、重新暴露空洞之后。

**为什么需要**：少挂 200 MB 的整条副本不能以「某些编辑形态下丢字节」为代价；
把视图改成 `Null` 是最容易暴露「静态载体必须覆盖比当前空洞更宽区间」的形态。

**锁**：`src/review16_d7_gap_carrier_test.mbt`（7 条）。

### P-21 `roundtrip_check` 的 cover 是实际布局长度

**陈述**：`roundtrip_check(layout, record)` 只比较
`RecordLayout::record_length_for_data(record)` 给出的前缀；ODO 记录短于静态
上界时，静态上界之外的字节不参与比较，返回值不可能是越界偏移。

**为什么需要**：`Some(offset)` 的契约是「第一个不同字节的偏移」。静态
`byte_length = 9`、实际 6 字节的记录返回 `Ok(Some(9))`，调用方按这个下标定位
坏字节会再越界一次。

**锁**：`src/review16_h3_odo_roundtrip_test.mbt`（4 条，含上界形态与短记录拒绝）。

## 2026-12-14 第十七轮（第五轮评审）：数值桥、编辑型与手建布局

### P-22 `Decimal` → `COMP-1` / `COMP-2` 与 JSONL 文本同一次舍入

**陈述**：`Decimal` 的 `coefficient × 10^(-scale)` 编成浮点时，先把系数幅值与
`-scale` 拼成规范十进制文本，再交给 `@string.parse_double`（最近偶数一次舍入）；
`Decimal::from_parts(1, 23)` 的 IEEE COMP-2 为 `3b282db34012b251`，与 JSONL
`1e-23` 的字节相同；`1e-308` → `000730d67819e8d2`、`1e308` → `7fe1ccf385ebc8a0`。

**为什么需要**：旧实现用 `pow10` 循环累乘 `10.0`，`scale >= 23` 时差 1 ulp，同一个
数经 `Decimal` 与经 JSONL 文本落盘不一致。

**锁**：`src/review17_n1_decimal_float_test.mbt`、`src/decimal_float_scale_test.mbt`。

**第十八轮补充**：IEEE binary32、HFP short、HFP long 的目标精度低于 binary64，
Decimal / 十进制文本不再经 `Double` 中转，直接从精确十进制有理数做一次最近偶数
舍入（`src/float_exact.mbt`）；`16777217.000000001` → `4b800001`、
`1.000000476837158204` 的 HFP short → `41100001`、
`8.00000000000000011102230246251565404237` 的 HFP long → `4180000000000001`。
锁：`src/review18_codec_jsonl_test.mbt`。

**第十九轮补充**：HFP COMP-2 的 JSONL 往返必须保字节，即使值可精确表示为
`Double`——`render_jsonl` 在「最短十进制重算 56 位 HFP 会变字节」时条件性写
`__float_hex`（`01 80 00 00 00 00 00 00` 往返恒等）；精确十进制文本经
parse→render 保留原文（不缩成 binary64 最短表示）；`__float_hex` 的值感知比较零的
符号位；新建 `"NaN"` 使用 canonical quiet NaN；无符号 COMP-3 的负零归一为正零。
锁：`src/review19_test.mbt`、`src/jsonl_float_invalid_bypass_test.mbt`。

**第二十轮补充**：`render_jsonl` 输出始终是合法 JSON（浮点字段的非 JSON number
文本保持字符串；非有限值不写裸 token）；表格与 JSONL 对 `Text` 同形；HFP COMP-2
的 `__float_hex` 值感知按精确十进制字节比较；`decode_record_strict` 也挂静态空洞
载体；嵌套 OCCURS 的表区间按外层 occurrence 复制；`DEPENDING ON FILLER` 解析期
拒绝。锁：`src/review20_test.mbt`、`cmd/copybook/review20_cli_wbtest.mbt`。

**第二十一轮补充**：十进制文本先去掉尾随零再精确舍入（>10000 有效位显式报错）；
HFP COMP-2 精确文本经 parse→render 保留原文；IEEE Text 的 `NaN`/`±Infinity`
写固定 canonical 位模式；模板 ODO 布局的名字/歧义/富余键按 source_specs 的
完整声明判定；render_table 对 ODO 取实际列并集；count=0 早退不跳过结构唯一性
校验；自由格式定长主判定要求真实数据项形态。锁：`src/review21_test.mbt`、
`cmd/copybook/review21_cli_wbtest.mbt`。

### P-23 手建 `FieldSpec` 的组级继承只补 `is_synced`，不补 `group_usage`

**陈述**：`compile_layout` 从顶层向下把 `is_synced` 的 OR 传给子项（对 parse 产物
幂等），因此手建树只标组项 `is_synced` 也与 parse 树有相同 `byte_length` /
`offset` / `is_synced`。`group_usage` 只在 parser 构造叶子 `pic.usage` 时读取，
`compile_layout` 不读它。

**为什么需要**：手建树与 parse 树是两条入口，长度/偏移必须同源；但「叶子显式
Display」与「缺省 Display」在 `PicClause` 里不可区分，布局层不能猜。

**锁**：`src/review17_l1_sync_inherit_test.mbt`。

### P-24 render 无错误通道时越界字段跳过，五条 codec 入口仍报 `FieldOutOfBounds`

**陈述**：`render_jsonl` / `render_table` 对 `occurs = 0`、越界偏移/跨度、PIC 写入
宽度与槽位不符的字段不写键/不生成列；同一条布局在 `decode_record` /
`decode_record_strict` / `decode_record_ordered` / `encode_record` /
`roundtrip_check` 上仍是 `FieldOutOfBounds`。手建 `occurs > 1` 在 `render_jsonl`
按 `PATH(1)…PATH(n)` 写出（旁路键同键），`render_table` 每元素一列、列头 `PATH(k)`。

**为什么需要**：render 返回 `String`，没有错误通道；不能把 codec 会拒绝的布局
渲染成看似正常的行。

**锁**：`src/review17_l3_render_bounds_test.mbt`、
`src/review17_l4_table_occurs_test.mbt`、`src/review17_occurs_jsonl_bypass_test.mbt`。
