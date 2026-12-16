# REVIEW — 2026-12-13（第十四轮评审 · 两轮）

> 评审对象：`NekoYume517/copybook` `0.1.16` → `0.1.18`。
> **第一轮**：六个面并行（lexer/parser、layout+output、decode/encode/hfp、jsonl 旁路、
> CLI、文档契约），24 条候选 → 修掉 21 条。
> **深水第二轮**（同日）：七个面重新侦察（parser 深水、PIC/编辑型全符号面、布局几何组合、
> decode 侧、fuzz 不变量、CLI 深水、文档全量对拍），30 条候选 → 又修掉 18 条代码缺陷，
> 并把第一轮「记录不改」的 4 条全部处理。
> **收敛复核**（同日第三次侦察）：大样本 fuzz + 「反打本轮新代码」+ 文档二次对拍，
> 又找出 7 条「修复自己的边上」的洞（§3.7）。
> **第四轮**（次日）**换面**：首次审公开 API 表面、错误体系、性能与资源、跨后端差异、
> 字段级文档、入口一致性矩阵，再修 24 条（§3.8）。
> **第五轮**（同日）：外部 oracle 复核（Python cp037 / utf-16-be / struct / Fraction）+ 手建布局
> 与 `parse_pic_clause` 收口，再修 13 条（§4.6）。
> 合计 **70 + 13 = 83 条代码级修复**、3 条记录项收口、7 条文档契约，测试 **1095 → 1448**，
> 版本 `0.1.17` / `0.1.18` / `0.1.19` / `0.1.20`。

---

## 1. 两轮的形状不同，所以修法也不同

**第一轮**最集中的是「报告自己跟自己矛盾」：任何一个量有两个来源，而没有测试同时对拍。

| 一处 | 另一处 |
|---|---|
| SYNC 逐行标注 `already aligned … no slack bytes needed` | 同一份报告 `HOLES: 1 segment(s), 1 byte(s)` |
| 组级 `OCCURS` 的 `B(1) … already aligned` | 同表 `B(2) … slack bytes precede`，而全表零洞 |
| 汇总 `NOTE: 1 field(s) declare SYNC` | 同报告 3 行标注 + `HOLES: 3 segment(s)` |
| 表头 7 列 | 数据行 8 列（`🚀` 记 1 列） |
| TYPE 列 NAME 从第 42 列 | 长 TYPE 那行从第 61 列 |

修法因此不是「改对某个数字」，而是把判据收到一处：SYNC 标注改成「起点前一字节是否被
**非视图**字段覆盖」（与 `HOLES` 同源 —— 视图不分配存储），计数改成扫**摊平后的叶子**，
列宽取 `max(16, 最长 TYPE 串)`，非 BMP 字符按 East_Asian_Width 记 2 列。

**深水第二轮**换了形状：不再是「报告自相矛盾」，而是**同一份布局在两个入口、或两条路径上
给出相反结论** —— 而且每一条都能写出「exit 0 的产物另一方读不回来」。

| 一处 | 另一处 |
|---|---|
| `encode` 写出 6 字节、`exit 0` | `decode`/`verify` 报 `field 'CNT2' out of bounds` |
| `layout` 承诺 `re-derive the actual element count` | `decode` 报 `object 'R.G.CNT' … is not present in the layout` |
| `decode_record` → `Ok`（视图 `Null`） | `decode_record_ordered` → `Err invalid EBCDIC byte` |
| `decode` 报「第 0 条记录太短」 | `verify` 报「长度不整除」 |
| 表格印 `0` | 同一记录的 JSONL 是 `-0` |
| `render_jsonl` 第一次导出带 `__filler_hex` | 第二次导出（经一次 parse）整块丢掉 |

这也解释了为什么两轮都要「并行 + 独立克隆」：这类矛盾的两半通常落在两个文件、两个函数里，
串行看只会看到其中一半，并且会以为那一半是对的。

---

## 2. 第一轮修掉的 21 条（摘要）

| 类 | 条数 | 代表 |
|---|---|---|
| 静默错值 / 丢数据 | 4 | `--out "rows.jsonl "` 覆盖输入；`1e-400`→`+0`；`Decimal` scale 309→`+0`；`__nibbles` sign `B` 被丢 |
| 声明被吞、字节错位 | 5 | 重复 `JUSTIFIED`；残缺 `BLANK`；`PIC Z(3) COMP-3`；`PIC A(2)P(3)` 的 `S/V/P`；ODO 目标名不存在 |
| 合法输入被拒 | 3 | 自由格式行首 `-5.`；`--help` 在选项之后；41 位数字进 `PIC X(45)` |
| 报告撒谎 | 5 | SYNC 标注、`affected_leaves`、TYPE 列宽、非 BMP 列宽、错误列号硬写 1 |
| 文档撒谎 | 3 | `FIDELITY` 有符号 zoned 正号 `0xF`→`0xC`；`implementation` 的 `SIGN SEPARATE`；README 轮次号 |
| 契约对齐 | 4 | `--format` 默认值、`--float-mode` 六拼写、wasm-gc 诊断落点、行数契约的 inert `WARNING` |

最贵的一条是**丢文件**：`--out "rows.jsonl "`（尾随空格）与 `--json rows.jsonl` 是同一个文件，
上游唯一的 JSONL 被原地覆盖成二进制、`exit 0`。这已是同一句话的第四次（0.1.13 撞输入、
0.1.14 大小写、0.1.16 中段 `.`），所以这次补的是 Win32 语法层，而不是再枚举拼写。

---

## 3. 深水第二轮修掉的 18 条

### 3.1 两条「exit 0 的产物另一方读不回来」

**变址的 ODO 目标**：计数器跟在含 `ODO` 的项之后（或位于外层 `OCCURS` 之内）时，它自己的
偏移随前一张表的实际长度浮动。IBM 的 `OCCURS DEPENDING ON clause` 明文禁止
（object 不能 variably located）。旧实现接受，于是

```
encode → encoded 1 record(s), 6 bytes   (exit 0)
verify → field 'CNT2' out of bounds: offset 6, length 1
```

现在解析期拒绝，判据按**声明序**（目标之前同一条 01 内存在含 `ODO` 的项即拒），
不按字符偏移 —— 偏移本身有歧义，声明序没有。

**计数器不在表的同一父项下**：`collect_odo_pairs` 用「ODO 项的父前缀 + 对象名」拼路径，
只在「计数器是表的同级兄弟」时成立。`05 G. / 10 T OCCURS … DEPENDING ON CNT.` 于是报
`object 'R.G.CNT' … is not present in the layout`（真实路径 `R.CNT`），而 `layout` 还在
承诺「运行期重算」。现在改成把 `occurs_depending_on` 交给 `RecordLayout::find`。

### 3.2 一条静默丢字段、一条静默丢文件

**`88` / `66` 条目缺句点**会吞掉下一个数据描述项：`LENGTH` 从 5 变 3、`B` 整条消失、
`C` 的偏移从 4 挪到 2，`encode` 照写 3 字节 `exit 0`。同一个解析器对普通项的缺句点是硬拒，
所以这是纯粹的路径不一致。现在 `skip_to_dot` 遇到下一个数据项就停并报错。

**`--out` 用 8.3 短名**指向输入文件：`ROWS_F~1.JSO` 与 `rows_for_alias_repro.jsonl` 是同一个
目录项，词法判据看不出来，输入 22 字节被覆盖成 6 字节。wasm/js 上没有 `GetLongPathName`，
所以判据换成**内容同一性**：目标已存在且内容与输入逐字节相同 ⇒ `exit 2` 不写。
副作用是「真要用相同内容覆盖另一个文件」也会被拦 —— 与「多拦一次只需换路径、漏拦是丢文件」
的既有取舍一致。

### 3.3 六条「声明被静默吞掉」

- `88 F VALUES ARE 'Y' 'N'.` → 值列表为空（`nvals=0`），`exit 0`；`88 F.` 同样静默。
- `88` 的 `parent` 指向「上一次的基本项」—— 跨组、跨 `01`，甚至空串；`88` 挂在组项上这个
  标准用法完全走不通。现在指向紧邻前一项的完整路径。
- `05 G VALUE 'ABC'.`（组项）被接受并保留：`value_literal` 是 `pub` 字段，消费者会把它读成
  「这个组的默认值」，而组项没有承载它的位置。
- 编辑型 PIC 上的 `SIGN IS TRAILING` 被接受且零效果（落盘与不写子句逐字节相同）；
  `PIC Z9P9`（`P` 夹在数字位之间）、`PIC $$`（0 个数字位）、`PIC 9.99,99`（逗号在右）全接受。
  同一份代码为纯数值 PIC 的同类问题立过判据（`99P9` 被拒、「没有数字位 9」），编辑型一条都没有。

### 3.4 一条合法输入被拒

限定名（`REDEFINES R.G.A` / `DEPENDING ON R.G.CNT` / `RENAMES R.G.A`）被拒，报错还是
`期望数据描述项（以级别号开头），得到 标识符 'G'` —— 名字里的点被当成条目终止句点。
IBM 的 `REDEFINES` / `DEPENDING ON` / `RENAMES` 都接受限定名，而跨组引用**只能**靠限定名
说清楚（`DEPENDING ON CNT` 在两组各有一个 `CNT` 时是歧义的）。现在支持点分名。

### 3.5 五条「两条路径相反 / 报告撒谎」

- `decode_record_ordered` 对 REDEFINES 记录整条报错，`decode_record` 却 `Ok`；项目自己的
  `examples/redefines.cpy` 也解不动。现在两者逐值一致，严格语义只留在 `decode_record_strict`。
- `decode` 用记录级错误替换文件级错误（与 `verify` 相反）。现在按错误构造子分流。
- `RecordLayout::find` 的域与 `fields` 不一致，且叶级/组级 `OCCURS` 方向相反。现在四步规则。
- SYNC 汇总 `NOTE` 在零 slack 的布局上仍说 `slack bytes are inserted`。`SyncSummary` 新增
  `inserted_slack`，按实际值分两支措辞（CLI 的 stderr 同源）。
- 浮点 `-0` 在表格 / `to_display` / `Show` 上塌成 `0`；TYPE 列的编辑型全印 `EDITED(n)`；
  ODO 上 `--record-length` 用静态上界算警告与覆盖区间（`verify` 还报越界 offset）。

### 3.6 三条库层幂等（fuzz 发现，手写样例很难想到）

- `render_jsonl` 在 `parse` 之后丢掉 `__filler_hex` / `__tail_hex` —— 两次导出的产物不同，
  而 `render_jsonl` 的注释与 `API.md` 都声称「同一份数据两次导出可逐字节比较」。
- 无符号 zoned / COMP / COMP-5 经一次 `parse` 再 `render`，从 JSON **number** 变成字符串。
- ODO 重编译失败时 `render_jsonl` 回落到静态上界布局，输出记录里**不存在**的 `ARR(2)/(3)`
  且值为 `null`；把这一行喂回 `encode` 直接报错。

### 3.7 收敛复核修掉的 7 条

第二轮修完之后，又开了一轮**独立复核**（5500 组 fuzz 不变量、「反打本轮新代码」的
边界矩阵、文档二次对拍）。这 7 条的共同点是：**都是上一轮修复自己的边上**。

| # | 形态 | 为什么上一轮没看见 |
|---|---|---|
| 1 | `find("R.G.F")` 在嵌套 `OCCURS` 上返回 `None`，而 `encode_record` 认同一个裸路径 | 上一轮只测了单层 `OCCURS`（`R.T.A` → `R.T.A(1)`），嵌套时下标是 `(k)(j)` |
| 2 | 混合 SYNC 的 NOTE 仍说「each such item 前面都插了 slack」 | 上一轮把 NOTE 分成「全插 / 全不插」两支，中间态（0 < inserted < affected）没有措辞 |
| 3 | `decode` 把记录级 `record too short` 判成文件级 | 上一轮修「文件级错误被记录级替换」时，判据里的 `expected == layout_len` 在 ODO 上恰好成立 |
| 4 | `--record-length` 的「每条记录尾部 N 字节」取自第一条记录 | 上一轮把静态上界换成「实际长度」，但「实际长度」是从整份缓冲区读第一条得到的 |
| 5 | `SIGN LEADING SEPARATE CHARACTER SEPARATE` 报「缺少 LEADING」 | 上一轮新加的裸 `SEPARATE` 分支抢在了 `reject_duplicate_clause` 前面 |
| 6 | `{"__nibbles":{…},"__n\u0069bbles":{}}` 仍静默覆盖 | 上一轮的键去重扫描只比**源文本**，而 `core/json` 会归一化转义 |
| 7 | ODO 目标是 level-77 stand-alone 项时被接受，`decode` 与 `verify` 给互斥结论 | 上一轮新加的「目标必须存在 + 不可变址」没有要求「落在本记录内」 |

第 6 条尤其值得记：它就是**同一个缺陷的第二种拼写**（R1 修的正是「后一份声明静默覆盖前
一份」），只是换了一个 JSON 转义写法。这和第一轮的 `--out` 撞输入（四次补拼写）是同一类
教训：**判据落在「源文本」这一层时，等价写法永远比你想的多**。所以这一次改成按解码后的
名字比较，而不是再补一条 `\u` 的枚举。

第 3 条是另一种：**修过头**。上一轮为了不让文件级错误被记录级替换，把
`expected == layout_len && actual == rec_len` 也当成了「整份文件都短」的证据 —— 而在 ODO
上 `layout_len` 是静态上界，这个等式对「只有某一条短」同样成立。收敛判据的办法是只留
一条充分条件（`actual == data_len`），而不是继续加子句。

---


| 记录项 | 裁决依据 | 结果 |
|---|---|---|
| 重复 JSON 键 last-wins | RFC 8259 §4 允许实现选择拒绝；「后一份覆盖前一份、损坏的声明凭空消失」是仓内反复修过的形状 | 改为解析期拒绝，消息给两处字符位置 |
| 组级 `OCCURS` 里 FILLER 只计一次 | 报告自己给出证据（3 行标注 / `HOLES: 3 segment(s)`），只有计数是 1 | 按祖先前缀展开倍数计，`NOTE` 口径写进文档 |
| `SIGN` 的裸 `SEPARATE` | 解析器自己的报错文案已写出 IBM 语法 `SIGN [IS] {LEADING\|TRAILING} [SEPARATE [CHARACTER]]`，而实现接受了缺位置词的写法并 `+1` 字节 | 收窄：裸 `SEPARATE` 与错序 `SEPARATE LEADING` 一律拒绝 |
| `OCCURS 1 TO 5 TIMES` 无 `DEPENDING ON` | IBM 的变长表语法里 `TO` 与 `DEPENDING ON` 成对，GnuCOBOL / Micro Focus 接受定长上界；按上界展开不丢字节、不改偏移 | 维持接受，补测试把口径锁住并在代码里写明理由 |

四条里有三条的裁决依据**来自仓库自己**（内部矛盾 + 自己写出的 IBM 语法），不需要外部权威；
只有第 4 条是两种生态读法之间选一个，所以选了「不丢信息」的那一边并显式记录。

---

## 4. 第四轮：换面（24 条）

前三轮都在「同一份布局的两个入口」上打转。这一轮刻意换维度 —— 六个面此前从未被专门
审过：**公开 API 表面**（mbti / API.md / 行为三方）、**错误体系**（可达性 / 类别 /
位置）、**性能与资源**（病态输入 / 复杂度 / 内存）、**跨后端差异**（wasm / wasm-gc /
js 的同输入对拍）、**字段级文档**（每个 pub 字段的语义）、**入口一致性矩阵**（全部公开
入口两两配对）。

### 4.1 换面之后最贵的三条，都在「生产路径上被静默换掉一个量」

| 位置 | 静默换掉了什么 | 后果 |
|---|---|---|
| ODO 重编译 | `float_mode: Hfp` 写死 | 含 ODO 的 copybook 上 `--float-mode ieee` 完全无效：写 HFP 字节、读回 `0.046875`、`verify` 还绿 |
| 多个 `01` 的隐式重定义 | 不登记为视图 | encode 用默认值覆盖主视图字节（`C1 C2` → `F0 F0`，exit 0）；decode 把视图失败当主视图失败 |
| 指数展开失败 | 回落到 `parse_double` 的文本 | `1e-4096` 静默变成 `0`（写 `F0 F0 F0 F0 F0`），而 `1e-4095` 正确报错 |

共同点：**它们都不是「算错」，而是「一个本该传下去的字段在半路被换成了默认值」**。
这类缺陷在一份 30 行的实现里会被 review 抓住，在 5000 行的管线里只有用「同一个量出现在
哪几个地方」去反查才看得见。这也解释了为什么前三轮没找到：前面每一轮都在看「值算得对不对」，
而这三条的值**, 每一处**都算对了，只是**用了错的那个输入**。

### 4.2 崩溃面：三条公开 API 的 trap

`hfp_decode_short/long` 收短输入越界读；`DecodeError::RecordRemainder(_, 0, _).to_display()`
（`Show` 同源）除零；`Decimal::to_string` 在 `|scale|` 接近 Int32 两端时 trap、回绕或
按 `|scale|` 分配（`2e6` → 200 万字符，`2e9` → 2 GB）。三条都是「公开 + 全函数承诺」
与「只在合法输入上测过」的落差额：wasm 上 trap 即崩溃，不是错误。

### 4.3 入口一致性矩阵：一次跑 10 种记录形态 × 8 个入口

正常 / ±0 / 编辑型全空格 / NATIONAL / FILLER 洞 / REDEFINES / BWZ / JUSTIFIED /
SIGN SEPARATE，逐形态比较 `decode → encode` 恒等、`render_jsonl → parse → encode` 同结果、
`render_table` 与 `render_jsonl` 同文本、`roundtrip_check` 与「decode 成功且 encode 恒等」等价。
这一轮之前从没有人**同时**跑这些入口对同一份数据（前三轮每轮只修各自面里的一半）。

### 4.4 性能：先量，再修

| 项 | 量到的数 | 处理后 |
|---|---|---|
| `find` 四步（0.1.18 引入） | 2000 字段：裸名 0.624 ms、未命中 1.505 ms、精确 0.155 ms | 0.3 µs / 56 µs / <0.5 µs（加索引） |
| JSONL 重复键扫描（0.1.18 引入） | 5000 行 × 20 字段端到端 +29.9% | 走 `@json.parse` 的 `reject_duplicate_keys`，−9~11% |
| 有洞布局的批量 decode | 40004 B × 5000 行峰值 1360.8 MB | 只挂空洞字节 → 1159.8 MB（−201 MB），输出逐字节相同 |
| ODO 每记录重编译 | 600 字段 + ODO 比同规模无 ODO 慢 12 倍 | 未修（记录为已知成本，见 §7） |

前两项是**前一轮自己的修复带来的回退** —— 又一次印证「修一半」的形状：加上语义的同时
没量代价。

### 4.5 跨后端：200 组输入逐字节对拍，只找到一条

wasm 与 js 在 200 组输入上 stdout / stderr / 退出码三者逐字节一致（含 4.6 MB 输出、
100 万条记录、256 个 IEEE/HFP 位型、Int64 端点、深嵌套 JSON）。唯一的差异是
wasm-gc 上 `decode --format jsonl --record-length` 把「尾部字节被丢弃」这条唯一告知
压掉了 —— 而它丢的字节没有任何承载键。修法是把「丢字节」从「可压的提示」里拆出来：
闸关着且真有字节会丢时直接拒绝（exit 2）。

### 4.6 第五轮：外部 oracle 与手建布局（13 条）

| 面 | 用法 | 结果 |
|---|---|---|
| EBCDIC cp037 | Python `bytes([b]).decode('cp037')` 与 `chr(cp).encode('cp037')` 双向 256 项 | **0 差异**（正向与反向都 0）；文本字段双向可接受集合也 0 diff |
| NATIONAL | Python `utf-16-be` 对全 65536 码元 + 4096 组代理对 | 0 异常（2048 个代理项单码元拒绝是正确行为） |
| HFP | Python `Fraction` 手写 16 进制浮点 oracle，短/长各档 | 0 位差 |
| IEEE | Python `struct`，含 ±0 / denormal / NaN / tie | 0 位差 |
| Decimal→double | 同一 oracle | **抓到 1 ulp 偏差**（scale ≥ 23 时 `pow10` 循环引入，与 JSONL 文本入口不一致） |
| 编辑型 | 组合矩阵（Z * $ , . + - CR DB B / 0、JR、BWZ、SIGN） | **抓到三处**：数值单元格被左对齐当字符串、BWZ 负零、JR 全空白 |

这一轮最有价值的收获不是 13 条修复本身，而是**验证了「前三轮已经用随机往返打过的地方」
仍然能被外部 oracle 抓到错**：随机往返只能证明「自洽」，证明不了「与标准一致」。
HFP / cp037 两处 0 差异是好消息；IEEE 的 1 ulp 偏差则恰好落在「自洽但不对」的盲区里。

## 5. 第一轮「记录不改」的四条，怎么裁决的

| 记录项 | 裁决依据 | 结果 |
|---|---|---|
| 重复 JSON 键 last-wins | RFC 8259 §4 允许实现选择拒绝；「后一份覆盖前一份、损坏的声明凭空消失」是仓内反复修过的形状 | 改为解析期拒绝（收敛轮再补上转义拼写） |
| 组级 `OCCURS` 里 FILLER 只计一次 | 报告自己给出证据（3 行标注 / `HOLES: 3 segment(s)`），只有计数是 1 | 按祖先前缀展开倍数计 |
| `SIGN` 的裸 `SEPARATE` | 解析器自己的报错文案已写出 IBM 语法，而实现接受了缺位置词的写法并 `+1` 字节 | 收窄：裸 `SEPARATE` 与错序一律拒绝 |
| `OCCURS 1 TO 5 TIMES` 无 `DEPENDING ON` | IBM 的变长表语法里 `TO` 与 `DEPENDING ON` 成对，GnuCOBOL / Micro Focus 接受定长上界 | **维持接受**，补测试锁口径并写明理由 |

四条里有三条的裁决依据**来自仓库自己**（内部矛盾 + 自己写出的 IBM 语法），不需要外部
权威；只有第 4 条是两种生态读法之间选一个，所以选了「不丢信息」的那一边并显式记录。

---

## 6. 方法论：三件事值得留档

1. **并行 + 独立克隆**。每个面拿不到别人的结论，于是「同一条链路的两端」被同时看见。
   第一轮的「标注 vs HOLES」、第二轮的「encode vs verify」「`find` 在两个方向上相反」
   都是这么找出来的。
2. **每条候选都由主评审复验，允许降级**。第一轮 24 条里降级 1 条（`--out D:name` 实测
   没有覆盖输入）；第二轮 30 条里降级若干（见 §7）。「看起来可疑」不等于缺陷。
3. **交叉验证会互相拆台，要认**。第二轮的 `O3`/`O4` 测试用的是「外层 `OCCURS` 里放 ODO」
   的夹具 —— 而同一轮新加的「ODO 目标不可变址」判据正好把那种 copybook 判成非法。
   这不是谁错：夹具要做的事（运行期几何与静态上界不同）与 IBM 的禁令撞了，
   修法是把夹具换成合法形态（计数器提到 01 层），而不是放宽判据。

---

## 7. 回归

| 门 | 结果 |
|---|---|
| `moon test`（默认 wasm） | 1448 / 1448 |
| `moon test --target wasm-gc` | 1448 / 1448 |
| `moon test --target js` | 1448 / 1448 |
| `moon check`（wasm / wasm-gc / js） | 0 错误 |
| `moon fmt --check` | 干净 |
| `moon build --target wasm` | 通过 |
| `moon info` 接口快照 | 变更两处（见下） |

接口快照的变更（0.x 允许，已写进 `API.md`）：`SyncSummary` 新增 `inserted_slack : Int32`，
新增 `pub fn layout_sync_warning_for(SyncSummary) -> String`。另有**值语义**变更（签名不变）：
`FieldSpec.occurs_depending_on` 与 `ConditionName.parent` 现在存唯一绝对路径。

新增测试 353 条（1095 → 1448），分五批：

| 批 | 文件 | 条数 |
|---|---|---|
| 第一轮 | `review14_*`（13 个）+ `cmd/copybook/review14_*`（3 个）+ 改写的 `decimal_float_scale_test` | 92 |
| 第二轮 | `review15_pa1..pa9`（9 个）、`review15_o1..o6`（6 个）、`review15_d1..d3`（3 个）、`review15_r1..r4`（4 个）、`cmd/copybook/review15_c1..c4`（4 个） | 137 |
| 收敛复核 | `review15_confirm_test.mbt`（5 条）、`cmd/copybook/review15_confirm_wbtest.mbt`（3 条） | 8 |
| 第四轮 | `review16_l1..l5`（6 个）、`review16_d1..d7`（7 个）、`review16_j1..j3`（3 个）、`review16_h1..h3`（3 个）、`review16_api_f3`、`cmd/copybook/review16_b1_*` | 87 |
| 第五轮 | `review17_n1..n5`（5 个）、`review17_p1/p2`（2 个）、`review17_l1..l4`（4 个）、`review17_occurs_jsonl_bypass` | 29 |

其中 12 条既有测试的**断言值**因契约变更而更新（`SIGN` 的合法拼写、`EDITED(n)` → 模式串、
JSON number 类型、裸名 → 绝对路径），全部在提交里可见，语义意图未变。

---

## 8. 仍然无法裁决的（不是没看见）

1. **编辑型里的 `0` 算不算「数字位」**：`PIC 9(31)0` 被按「32 位数字位」拒绝，而 IBM 符号表
   把 `0` 归为插入字符。要改得先有《PICTURE clause》符号表原文；代码与
   `docs/implementation.md` 的写法自洽，两种读法都能自圆其说。
2. **`PIC 9(3)V`（尾随 `V`、无小数位）**被归一成 `9(3)`：若合法，这是又一处「报告丢失声明形状」；
   若非法，应拒绝。仓内无判据。
3. **`REDEFINES FILLER`** 被拒（`REDEFINES target 'FILLER' not found`）：IBM 各家在这处分歧，
   仓内无权威例题。
4. **`--format table` 的 `OCCURS` 列头**不带下标（三列都印 `A`）：列序即下标，字节与数值都对，
   属可读性取舍。
5. **cp037 的 `0xCA`（U+00AD 软连字符）**在文本字段里被 decode 拒收，encode 侧同样拒收
   （同一判据的两处落点，不矛盾）；主机侧真实数据会不会出现无法验证。
6. **`occurs = 0` 的手建 `FieldSpec` 被静默按 1 处理**（`declared_occurs = if spec.occurs <= 0 { 1 }`）：
   parser 从不产出 0（`OCCURS 0 TO n` 的 occurs 是上界），只有手建到得了；把它当「默认值」
   与当「非法」都能自圆其说。
7. **`decode_records` 的 ODO 每记录重编译**：600 字段 + ODO 比同规模无 ODO 慢 12 倍
   （3.8 ms/记录 vs 0.32 ms/记录），0.1.17 与 0.1.18 同速 —— 这是尚未优化的既有成本，
   不是本轮回退；优化方向（只平移 ODO 之后的叶子 / 同 counts 连续记录复用）留待后续。
8. **`encode_record` 对完全未知的键静默忽略**（`{"R.A":"AB","R.NOSUCH":"ZZ"}` → Ok）：
   `field_value` 的「完整路径 → 裸路径 → 裸名」三级后备本身就要求 map 里存在不精确的键，
   JSONL 侧另有 `unknown field key` 收口，判据该落在哪一层没有成文依据。
6. **`77` 夹在 `01` 下属项中间**、**空组静默零宽消失**、**`OCCURS 1 TO 5` 之外的 `TO` 变体**：
   输入本身非法或零字节影响，正确行为（拒 vs 保留）无判据。
7. **手建 `FieldSpec.group_usage` 不被 `compile_layout` 读取**（第五轮）：parse 产物已把继承后的
   usage 填进每个叶子的 `pic.usage`，手建现场无法区分「子项显式 Display」与「默认 Display」
   —— 无条件继承会打破「子项显式 USAGE 优先」。选择在 API.md 写明「`group_usage` 供 parser 用，
   手建请把 USAGE 写在叶子上」，而不是改公开类型加 `explicit_usage` 标记。
8. **手建 `FieldLayout` 的 `occurs > 1` 与 `occurs = 0`**：第五轮补齐了 render / 旁路键 /
   越界字段的处置；仍保留的是 `compile_layout` 对 `FieldSpec.occurs <= 0` 静默按 1（有一条测试锁着）。

---

## 9. 覆盖面（说清「没找到」才可信）

- **第一轮**：parser/lexer 209 点、layout+output 38 点、codec 100 点、jsonl 85 点、CLI 48 点、
  文档 112 点。
- **第二轮**：parser 深水 52 点、PIC/编辑型 84 点、布局几何 38 点、decode 63 点、fuzz 74 点
  （随机 copybook × 数据）、CLI 85 点、文档 39 点。
- 系统扫过并**判定不是缺陷**的形态：400 例随机 copybook 的几何不变量 0 违例；HFP/IEEE 各
  3000 条随机记录往返；cp037 全 256 项；34 条 `COMP`/`COMP-5` 边界矩阵；31 位 `COMP-3`；
  1324 条 `moon test` 里的全部既有锁定；`--out` 五种已覆盖拼写；wasm-gc 三行诊断表；
  报告行数契约的六种组合。

---

## 10. 状态

`0.1.17` / `0.1.18` / `0.1.19` / `0.1.20` 均已发布到 mooncakes.io。第四轮新增的文档同步：`API.md`（`compile_layout_with_counts(_mode)`、
`LayoutIndex` / `RecordLayout.index`、`DecodeError::InvalidRecordLength`、
`decode_records` 的 `whole_record_bytes?` 与「批量入口只挂空洞字节」、`decode_record_ordered`
的静态列数、表格 `<null>`、`<Decimal scale … out of range>`、wasm-gc 上「丢字节」拒绝输出、
`FieldLayout.is_group` 与组项合成 PIC、`find` 索引与过期回退、「已知差异」小节按 mbti 重写）、
`FIDELITY.md` / `SCOPE.md` / `README.md` / `docs/implementation.md`（隐式重定义、ODO + float_mode、
手建 PicClause 判据、错误类别）、`INVARIANTS.md`（P-19/P-21）、`PLAN.md` 与 `docs/DEMO.md`（1419）。
另有：`CHANGELOG.md`（0.1.17 / 0.1.18 两条）、
`API.md`（解析期拒绝、`Decimal` scale 域、符号半字节、`__float_hex` 三档、38 位守卫作用面、
SYNC 标注判据与计数口径、`find` 四步、`SyncSummary.inserted_slack`、TYPE 列、
`--out` 的 Win32 与内容同一性、帮助词位置、`--float-mode` 六拼写、`--format` 默认值、
wasm-gc 诊断落点、**新增 §6.1「同一行再渲染一次」与 §6.2「保留键与解析错误面」**）、
`FIDELITY.md`（默认写法表、`Decimal` scale 档、`-0` 在表格里）、`SCOPE.md`（版本锚点、
新增拒绝项、`SIGN` 语法、`TO` 定长读法）、`README.md`（版本、轮次号、支持子集、编辑型位置判据）、
`docs/implementation.md`（`SIGN … SEPARATE` 字节数、编辑型位置、§13/§14 两条新增）、
`INVARIANTS.md`（P-12…P-18、C-10）、`PLAN.md` 与 `docs/DEMO.md`（测试条数 1324）。

---

## 11. 第十八轮（2026-12-15，第六轮评审 · 四面并行）

评审对象 `0.1.20` → 修完发 `0.1.21`。四个独立副本、四个新面并行：真实世界面对面
的 COBOL 语法/词法与解析器、数值与编码的 Python oracle 差分、布局几何/ODO/手建 API、
CLI/JSONL/渲染与模糊测试。共修 17 条，测试 1448 → 1467。

### 11.1 修掉的 17 条

| # | 面 | 缺陷 | 修法 / 锁 |
|---|---|---|---|
| C1 | codec | 十进制 → IEEE32 / HFP short / HFP long 经 binary64 二次舍入，中点错 1 ulp | 新增 `src/float_exact.mbt`：BigInt 精确有理数一次最近偶数舍入；`review18_codec_jsonl_test` + 独立 Python oracle 1,934 例差分 |
| C2 | codec | JSONL 把任何字段的 `"Infinity"`/`"NaN"` 转 Float，numeric-edited 往返失败 | 只在 COMP-1/COMP-2 字段转换 |
| C3 | codec | 浮点文本接受 `1_000` / `inf` / `nan`（IEEE 静默写 Inf/NaN） | 十进制文法预校验，仅放行 `Infinity`/`-Infinity`/`NaN` |
| P2 | parser | 裸 `SIGN` / `SIGN IS` 被接受并静默按 TRAILING | 位置词必需，解析期拒绝 |
| P3 | lexer | 合法 `VALUE .5` / `-.5` 被拒 | `.` 后紧跟数字按小数开头 |
| P4 | lexer | 自由格式行首 6 位以上数字字面量被误判定长格式 | 定长信号要求第 7 列是合法指示符 |
| P6 | parser | 88 VALUE 列表遇未知 token 静默 break，`THUR 'Z'` 被吞 | 列表结束后意外 token 报语法错 |
| P5/L2 | parser | ODO 目标可为自身/表内项/含 OCCURS 项/PIC X/编辑型/带小数/COMP-1/2 | 解析期要求独立、无 OCCURS、无小数数值基本项 |
| L4 | layout | REDEFINES 不校验目标层号相同 | 同父 + 同层（O(n) 计数表），区分诊断 |
| L1 | layout | OCCURS 组 count=1（ODO 或显式 OCCURS 1）丢尾部 SYNC slack | 按声明 OCCURS 判定；`FieldSpec.has_occurs` 新字段 |
| L3 | layout | FILLER-only OCCURS 绕过摊平预算，`sync_summary` 按 occurrence 物化 | 总预算计入 FILLER；`sync_summary` 代表 + 倍数算术 |
| L5 | layout | 手建 `digits=0,scale<=0,storage>0` 与空模式串 EDITED 自洽漏口 | 要求 storage=0 / 拒空 EDITED |
| F1 | jsonl | `__nibbles`/`__float_hex` 裸名在首元素有下标键后落到第二元素，静默写错字节 | 裸名只服务 `only_first_indices` 的第一项 |
| F2 | jsonl/CLI | 错误消息原样回显键名/数值里的 ESC、换行，stderr 可被注入 | `escape_control_string_for_message` + CLI 诊断出口转义 C0/DEL/C1 |
| F3 | CLI | verify 用最小覆盖长度声称固定尾字节都在 copybook 外（混合 ODO 记录时撒谎） | 输出覆盖区间 `first A to B … trailing C to D` |
| F4 | output | U+3099/U+309A 等组合符算 2 列，PIC N 表格错位 | 零宽区间补齐并先于宽区间判定 |
| F5 | output | 表格漏转义 C1（U+0085/U+009B） | 转义判据扩到 U+007F..U+009F |

### 11.2 排除 / 维持

- **`REDEFINES` 必须紧邻前项**：子代理报为缺陷，但 `README.md` §「已声明的简化」明确
  不做该校验，按项目自己的书面契约排除，不重复开单。
- **HFP COMP-2 的 56 位尾数精度**：子代理给的第三条复现（1 + 2^-56 → 末位进一）本身算错了
  —— HFP long 在 1.0 处规格化首十六进制位为 1，实际 ulp 是 2^-52（53 位精度），该字面量
  正确舍入就是 1.0。真正需要 56 位精度的区间在首十六进制位 ≥ 2（如 8.0，ulp=2^-52）；
  用 `8 + 2^-53 + tiny → 4180000000000001` 重写回归。
- **超长十进制文本（>1000 有效位）**：精确路径退回 `parse_double`，避免无界 BigInt；
  文档记为极端边界，常规 38 位定点与 ≤1000 位文本都走精确路径。
- **ODD/文档中已声明的取舍**（重复 `01` 隐式重定义、`group_usage` 不继承、`occurrence` 列头
  不带下标等）维持不变。

### 11.3 验证

- `moon test`：1467 / 1467（wasm 默认）；`moon check` / `moon fmt --check` / `moon info` 干净。
- 新增独立差分：Python `fractions.Fraction` oracle 对 COMP-1 IEEE32 / COMP-1 HFP / COMP-2 HFP
  的边界中点 + 随机值共 **1,934 例**逐字节一致（中点、紧邻中点上方、下溢、溢出附近）。
- 修复项全部有回归：`src/review18_parser_test.mbt`（6）、`review18_layout_test.mbt`（3）、
  `review18_codec_jsonl_test.mbt`（5）、`review18_output_wbtest.mbt`（2）、
  `cmd/copybook/review18_cli_wbtest.mbt`（3），共 19 条。
- API 变更：`FieldSpec` 新增 `has_occurs : Bool`（0.x 值语义变更，写入 CHANGELOG/API）；
  `pkg.generated.mbti` 已重新生成。

---

## 12. 第十九轮（2026-12-15，第七轮评审 · 反打与 Oracle）

评审对象 `0.1.21` → `0.1.22`。四个副本分别做：第十八轮新代码反打 / 数值编码独立
oracle / 真实世界解析与布局 / CLI JSONL 渲染与模糊测试。确认并修掉 **17 条**，
测试 1467 → 1482。

### 12.1 修掉的 17 条

| # | 面 | 缺陷 | 修法 / 锁 |
|---|---|---|---|
| C1 | codec | HFP COMP-2 的 Double 可表示值不挂 `__float_hex`，最短十进制按 56 位舍入改字节，verify 仍报 byte-identical | render 对「按输出文本重算会变字节」的值条件挂 `__float_hex`；`review19 C1` |
| C2 | output | parse→render 把精确 COMP-2 文本缩成 binary64 最短表示 | float 字段的合法 JSON number 原文（含指数）原样保留；`review19 C2` |
| C3 | encode | 无符号 COMP-3 收负零 Decimal（B/D 半字节）写 `00 0D`，decode 自拒 | 与 zoned 一致归正零；`review19 C3` |
| C4 | jsonl | 新建 `"NaN"` 用 `0.0/0.0`，native/js 符号位不同 | 固定 canonical quiet NaN；native/js 实测同字节；`review19 C4` |
| A1 | layout | 摊平总预算按声明上界，ODO 运行时 count 很小也被拒 | 预算在 compile_field 内按实际 occurs 累计（含 FILLER）；`review19 A1` |
| A3 | layout | ODO 对象可落在表存储区间（跨 01 隐式重定义） | 编译后按绝对区间拒绝相交；`review19 A3` |
| L3b | layout | 多个 FILLER OCCURS 叶子合计超限要等全部物化后才拒 | 增量 flattened 计数，物化前拒绝；`review19 P3` |
| P4b | layout | 同名 01 不被判 duplicate/视图，encode 默认值覆盖用户值 | 显式 duplicate level-01；`review19 P4b` |
| L4 | layout | `0.1.21` 要求 REDEFINES 层号数字相等，误拒 IBM 合法同父不同层号 | 撤回层号相等判据，保留同父；`review18 L4` 测试改为接受 |
| P1 | lexer | 固定格式列 7 `D` 调试行被当代码编译 | 默认按注释忽略；`review19 P1` |
| P5 | lexer | `,` / `;` separator 被当非法字符（PIC `X(1);` 也粘进模式串） | 主循环与 PIC 扫描按 separator 规则跳过；`review19 P5` |
| P6 | parser | numeric-edited 上限把 `0` 算数字位、漏算 `P` | 独立 digit-position 计数（9/Z/*/P）；`review19 P6` |
| P4c | lexer | 自由格式行首 6 位数字 + 空格 + 非级别号代码被误判定长 | 空白指示符时要求代码区以级别号数字开头 |
| F1 | jsonl | `__float_hex` 一致性把 +0/-0 当相等，显式改零符号被丢 | 零值再比较符号位；旧测试改为「编辑优先」 |
| F2 | output | render 无条件写 `__nibbles`/`__float_hex`，自己输出的行自己解析拒绝 | 按字段类型门控；`review19 F2` |
| F3 | jsonl | 手建 occurs>1 的合成键 `F(2)` 被对账接受但从不消费 | 对账与消费同源（裸名只第一项）；`review19 F3` |
| A5 | jsonl | 保留键错误消息仍有 `{k}` 未转义 | 全部 `\xNN`；`review19 F4` |

### 12.2 纠正 / 维持

- **`0.1.21` 的 REDEFINES 层号校验是误收窄**：IBM Enterprise COBOL 只要求
  data-name-1 / data-name-2 在同一层级（同父），层号数字不必相同；本轮撤回。
  这是本项目第一次「上一轮修复本身是 bug」，在 CHANGELOG/REVIEW 留痕。
- **HFP long 的精度事实**：首十六进制位为 1 时精度是 53 位（与 Double 相同），
  2..F 时为 54..56 位；上一轮子代理的 `1 + 2^-56` 复现仍按此判定为无效。
- **固定格式序号区任意字符**：SCOPE 现按实现收窄为「1-6 列数字/空白」，
  不再宣称任意字符；自由格式 `*>` 内联注释属 COBOL 2002 扩展，仍不在范围。
- **ODD 性能**：多计数器 + 多 ODO 的 `validate_odo_targets` 在 16k 字段约 8.8s
  （近似 O(n²)），属大 copybook 的已知性能点，未在本轮改；功能结论正确。

### 12.3 验证

- `moon test`：1482 / 1482（wasm）；`moon check` / `moon fmt --check` / `moon info` 干净。
- 第十九轮新增 15 条回归（`src/review19_test.mbt`）；既有 `jsonl_float_invalid_bypass`、
  `review15_o2`、`duplicate_path`、`control_char_escape`、`review18_parser` 按新契约更新。
- 端到端复核：HFP COMP-2 `01 80 00 00 00 00 00 00` 经 decode→JSONL→encode 逐字节
  还原；`"NaN"` 在 native 与 js 的 COMP-1 都是 `7F C0 00 00`。
- 独立 oracle 仍覆盖精确浮点 6.5k 例、zoned/packed/binary 17k 例、文本/NATIONAL
  7k 例，本轮 oracle 未发现新差异；新增缺陷集中在入口一致性、布局与 JSONL 旁路。

---

## 13. 第二十轮（2026-12-15，第八轮评审 · 收敛）

评审对象 `0.1.22`，发行 `0.1.23`。四个面反打上一轮修复并继续独立 oracle / 解析布局 /
CLI 文档检查；四面共报 15 条（含重复），去重并修掉 11 条，测试 1482 → 1493。

| # | 缺陷 | 修法 |
|---|---|---|
| 1 | HFP COMP-2 `__float_hex` 值感知用 Double 比较，精确十进制编辑被旧旁路覆盖；编辑分支又转 Float 丢精度 | 文本先与显示文本比对，否则精确十进制重算字节比对；编辑保留 Text |
| 2 | render_jsonl 把 `"inf"`/`"nan"` 输出成裸 Infinity/NaN（非法 JSON） | 浮点字段非 JSON number 文本一律保持字符串 |
| 3 | render_table 与 render_jsonl 对精确 COMP-2 文本不同形 | cell_text 直接返回 Text，三处同形 |
| 4 | render_jsonl 对无符号负零带出 sign 11/13，parse 自拒 | 与 encode 一致省略归一后的负号半字节 |
| 5 | decode_record_strict 不挂 `__record_bytes`，FILLER 空洞行无法回写 | 静态空洞时 strict 也挂载体 |
| 6 | 嵌套 OCCURS 的 table_spans 未按外层 occurrence 复制，第二份起对象相交漏检 | table_spans 改多段，随 group 展开平移复制 |
| 7 | ODO count=1 组逐叶 remove+insert O(k²)，count0 解码 4 万子叶 26s | count1 原地改路径；count0 提前返回零宽组 |
| 8 | count=0 外层组仍先编译大内层 OCCURS，被 2M 预算误拒 | count0 短路，不递归/不物化 |
| 9 | 自由格式独占一行的 6 位数字 / `123456 789.` 被误判定长 | 空白指示符要求代码区以合法级别号开头 |
| 10 | `DEPENDING ON FILLER` 被接受 | 解析期拒绝 FILLER 引用 |
| 11 | CLI 数据命令被 ODO 声明上界的静态摊平预算挡死 | 仅数据命令在 flattening-limit 失败时用最小 count 模板；parse_jsonl_row/rows 失败后按行内 ODO 对象值重编译重试；layout 子命令仍严格静态 |

验证：`moon test` 1493/1493（wasm）；wasm-gc/js 同跑；`moon check` / `moon fmt --check`
/ `moon info` 干净。新增回归 11 条（`src/review20_test.mbt` 10 + `cmd/copybook/review20_cli_wbtest.mbt` 1）。
Oracle 侧对 HFP COMP-2 12,024 条记录、HFP/IEEE COMP-1/2 各 20,000 条、COMP-3/zoned
/COMP/COMP-5 各 3,000 条、跨入口 1,306 条均无差异；剩余缺陷集中在入口边界与性能。

---

## 14. 第二十一轮（2026-12-15，第九轮评审 · 收敛）

评审对象 `0.1.23`，发行 `0.1.24`。四面反打模板布局、数值、解析布局与 CLI/文档；
报告去重后修掉 **13 条**，测试 1493 → 1506。

| # | 缺陷 | 修法 |
|---|---|---|
| 1 | >1000 位十进制字面量静默回退 binary64（同值加尾随零后字节不同） | 规范化去尾随零；>10000 有效位显式报错 |
| 2 | 带匹配 `__float_hex` 的精确 HFP COMP-2 文本 parse→render 被缩成最短文本 | consistent 分支在文本≠显示文本时保留 Text |
| 3 | render_jsonl 对无符号非零 Decimal 的 B/D 半字节产出 parse 自拒行 | 与 encode 同源省略被归一的负号半字节 |
| 4 | IEEE COMP-2 Text("NaN") 写 `...0001`，与 JSONL canonical 不同 | IEEE Text 的 NaN/±Infinity 直接写固定位模式 |
| 5 | 模板布局裸键漏掉表内同名项，歧义检查失效、静默丢值 | row_key_index 从 source_specs 补全声明名/基路径 |
| 6 | 模板布局 render 丢富余键、encode 放过 surplus | declared_indexed_path_pic 按声明域校验，render 保留、encode 报错 |
| 7 | 模板布局 decode --format table 缺 ODO 列 | render_table 对 ODO 行重编译并取列并集（静态+实际+声明富余） |
| 8 | 模板 ODO 计数非法/越界报 unknown field key | 区分不适用与计数错误并传播 |
| 9 | count=0 早退跳过重复字段校验 | 编译前 check_unique_declared_leaf_paths |
| 10 | 自由格式 `123456 05.`/`123456 1.` 仍误判定长 | 主判定要求“级别号+空白+字母名”，其余走 numbered 兜底 |
| 11 | count>1 组展开 remove+insert O(L²×N) | 一次弹出源叶子后顺序追加 |
| 12 | `DEPENDING ON FILLER.CNT` 绕过 FILLER 拒绝 | 检查目标路径每段 |
| 13 | usage 错误路径多行被转义成字面 `\x0a` | emit_diag 对静态 usage_text 不转义 |

验证：`moon test` 1506/1506（wasm），wasm-gc/js 同跑；check/fmt/info 干净。
新增 13 条回归（`src/review21_test.mbt` 11 + `cmd/copybook/review21_cli_wbtest.mbt` 2）。
独立 oracle 面继续未发现 HFP/IEEE/定点数值差异；本轮问题集中在 ODO 模板元数据、
超长字面量与边界入口。

---

## 15. 第二十二轮（2026-12-15，第十轮评审 · 收敛）

评审对象 `0.1.24`，发行 `0.1.25`。修掉 5 条：模板布局裸路径/裸名 ODO 键静默
丢值（改为模板检测 + 解析前按行内 ODO 重编译 + declared_key_target 挂第一元素）；
模板 surplus 键 parse 报 unknown（声明域键解析入 out、render 保留）；模板重编译
失败 render 丢键（保留声明域内非保留键）；HFP COMP-2 显示文本等价拼写被当编辑
（十进制规范化等价比较，保留原字节）；10000 位数字上限补入 README/API/FIDELITY。
新增 `src/review22_test.mbt` 5 条，测试 1506 → 1511。

---

## 16. 第二十三轮（2026-12-15，第十一轮评审 · 收敛）

评审对象 `0.1.25`，发行 `0.1.26`。4 条代码 + 1 条文档：声明下标键严格规范拼写
（拒绝大小写变体/前导零下标，消除静默丢值与大小写别名碰撞）；模板与静态对 ODO
对象大小写结论一致；FILLER-only ODO 表按 ODO 项本身判定模板；parse 声明补循环
先跳过 out 已有键（恢复普通布局线性性能）并按下标/别名两遍处理；render_jsonl
别名取值按 `row_value_for_target` 固定优先级、不依赖 Map 插入序；
docs/implementation.md 补第二十二轮小节并更新到 1515。新增 `src/review23_test.mbt`
4 条，测试 1511 → 1515。

---

## 17. 第二十四轮（2026-12-15，第十二轮评审 · 收敛）

评审对象 `0.1.26`，发行 `0.1.27`。收敛复核确认 0.1.26 键规则/模板语义/CLI 往返
无数据错误；修掉 3 条性能与一致性缺陷：普通布局声明域补循环只在
`layout_is_odo_template` 为真时执行（2000 字段×100 行裸名从 105s 回线性）；
`layout_is_odo_template` 改为单趟递归收集 `(path,dims)`（含 ODO 布局 2000 字段
×100 行从 38s 回线性）；render_table 的模板富余别名合成列改用
`declared_key_target` 与 JSONL/parse 同源。新增 `src/review24_test.mbt` 2 条，
测试 1515 → 1517。

---

## 18. 第二十五轮（2026-12-15，第十三轮评审 · 收敛）

评审对象 `0.1.27`，发行 `0.1.28`。3 条：声明索引 `DeclaredIndex` 一次建表、
O(1) 别名/下标查询（render_table 静态 ODO 大布局 34s 回到 1s 量级，render_jsonl
同源分支、模板 parse、encode 对账统一）；layout_is_odo_template 用叶子路径
前缀集合替代 #ODO×#叶子 扫描；check_odo_surplus_keys 先把裸别名解析到第一元素
目标键，count=0 报 surplus（不再静默丢值），count=1 正确编码。新增
`src/review25_test.mbt` 2 条，测试 1517 → 1519。

---

## 19. 第二十六轮（2026-12-15，第十四轮评审 · 收敛）

评审对象 `0.1.28`，发行 `0.1.29`。2 条：`field_value`/`row_value_for_target`
接收布局精确路径集合，裸路径/裸名候选若是另一字段的完整路径则不再作为后备
（修复多 01 下 `{"A":"AB"}` 同时写入 A 与 B.A 的静默数据扩散；encode/decode
ODO 计数/parse/render/table/field_will_write 全链路传入）；嵌套 OCCURS 的
unknown-key 提示改为规范的 `G.H.A(1)(1)` 形态并验证示例可解析。新增
`src/review26_test.mbt` 2 条，测试 1519 → 1521。

---

## 20. 第二十七轮（2026-12-15，第十五轮评审 · 收敛）

评审对象 `0.1.29`，发行 `0.1.30`。4 条：`layout_exact_paths` 对 `occurs > 1`
字段展开 `PATH(k)` 并排除自身声明 `PATH`（修复 render_jsonl 裸路径首元素被误判
成另一字段精确路径而渲染 null）；`__nibbles`/`__float_hex` 裸名回退增加
`!field_paths.contains(field.name)` 判定（顶层 A 的精确路径不再被 B.A 消费）；
模板 ODO 计数解析对 `dep.name` 做精确路径判定（`01 CNT` 不再充当 `R.CNT`）。
新增 `src/review27_test.mbt` 4 条，测试 1521 → 1525。

---

## 21. 第二十八轮（2026-12-15，第十六轮评审 · 收敛）

评审对象 `0.1.30`，发行 `0.1.31`。4 条：手建 occurs>1 的精确路径/别名统一
（layout_exact_paths 重新包含自身 PATH；field_value 自身基路径允许裸名后备；
render_jsonl k==1 用原字段取裸路径/裸名；含显式下标优先级；__nibbles/__float_hex
允许自身基路径裸名）——修复旁路经纬丢字节与多 01 精确键被另一字段消费；
wasm-gc 空/过短数据在 --record-length 丢字节闸前先判空，闸门仅在存在完整记录
时触发（exit 1 数据错误）；API.md 更正 COMP Text 原样显示（0.1.23 起）并同步
review16_d3 注释。新增 `src/review28_test.mbt` 3 条，测试 1525 → 1528。

---

## 22. 第二十九轮（2026-12-15，第十七轮评审 · 收敛）

评审对象 `0.1.31`，发行 `0.1.32`。2 条：render_table 的 table_exact 改为
`layout_exact_paths(layout)` 并入列路径（手建 occurs>1 原字段 PATH 不再丢失），
occurs>1 第一列显式 PATH(1) 缺失时用原字段取裸路径/裸名后备（与 render_jsonl
同源）——修复另一字段裸名泄入表格列；docs/implementation.md §15 更正 COMP Text
原样显示（旧行为列入历史）。新增 `src/review29_test.mbt` 1 条，测试 1528 → 1529。

---

## 23. 第三十轮（2026-12-15，第十八轮评审 · 收敛）

评审对象 `0.1.32`，发行 `0.1.33`。2 条 display/一致性：render_table 手建
occurs>1 且 PATH 自带 `(1)` 时首列跳过拼出的 elem，显式 PATH(1) 优先、缺失用
原字段取裸路径/裸名（与 render_jsonl/encode 同源）；模板 ODO 表格列按声明叶
路径序 + 各维数字下标排序（修复 CNT X Z X，恢复 CNT X X Z）。新增
`src/review30_test.mbt` 2 条，测试 1529 → 1531。

---

## 24. 第三十一轮（2026-12-15，第十九轮评审 · 收敛）

评审对象 `0.1.33`，发行 `0.1.34`。1 条：ODO 表格列序由「声明叶路径 rank +
下标」改为 `table_order_key` 的声明树 occurrence-major 存储序（兄弟项序号，
遇 OCCURS 维度插入该层元素下标）——修复多叶 OCCURS 组 A(1),A(2),B(1),B(2)
的叶主序回归，恢复与 JSONL/编码字节序一致的 A(1),B(1),A(2),B(2)。新增
`src/review31_test.mbt` 1 条，测试 1531 → 1532。

---

## 25. 第三十四轮（2026-12-16，最终评审 · 语义与遗留清理）

评审对象 `0.1.40` → 发行 `0.1.41`。以申报书的最终目标「ISO/IEC 1989:1985 数据描述部分 +
IBM Enterprise COBOL for z/OS ARITH(EXTEND)」为准，重点核对**语法接受面与存储/报告是否一致**、
跨入口一致性，以及仓库遗留文件。结论：**修复后通过**。

### 25.1 确认的缺陷（均已修）

| # | 严重度 | 缺陷 | 修法 |
|---|---|---|---|
| 1 | P1 | `PIC S9(4) COMP-1` / `PIC S9(9) COMP-2` 被接受并报告成带位数的 TYPE；IBM 规定 COMP-1/2 基本项不得写 PICTURE，位数/scale/SIGN 实际全是摆设 | 解析期拒绝 PIC 与 COMP-1/2 组合；手建 `PicClause` 带非零 digits/scale/storage 时 `compile_layout` 也拒绝 |
| 2 | P1 | 合法的组级继承 `05 G USAGE COMP-1. 10 A. 10 B.` 被误判为「基本项 G 带 PIC 不能有下级项」 | 无 PIC 的 COMP-1/2 建树确认有子项后转组项并下传 USAGE；组上的 VALUE/JUSTIFIED/BLANK WHEN ZERO 仍拒绝 |
| 3 | P1 | `05 G USAGE COMP-3. 10 A.`（A 无 PIC、无子项）中 A 被静默当零宽度空组丢弃，后续字段偏移整体前移，而 `verify` 仍自洽通过 | 按有效 USAGE（本项显式或组级继承）检查无 PIC 叶子；继承 COMP/COMP-3 解析期报错并要求补 PIC |
| 4 | P2 | 纯 77 copybook `77 A PIC X(3). 77 B PIC X(5).` 把两个独立项都放在偏移 0、长度取最大值 5，B 覆盖 A | 全 77 时按声明顺序连续分配（偏移 0 / 3，长度 8），补 decode/encode 回归 |
| 5 | P1 | `PIC S9(3) COMP-3 SIGN IS ...`、`COMP-1 SIGN ...` 等被接受后静默忽略；IBM《SIGN clause》只允许 PIC 含 S 的 DISPLAY/NATIONAL 数值基本项（或含至少一个的组项） | 非 DISPLAY 数值 USAGE 上写 SIGN 解析期拒绝；组级 SIGN 无可作用 DISPLAY 数值叶子也拒绝；zoned SIGN 行为不变 |

### 25.2 精简与历史遗留

- 删除未引用、且本就不随包发布的内部脚本 `scripts/commit-with-date.ps1`。
- 公开 API 与生产代码未发现可安全删除的死函数；本轮以「收口语义」为主，没有为了行数删测试。
- 测试中约 50 处 `PIC ... COMP-1/2` 的非法写法改成裸 `COMP-1/2`；解析器新增的合成 PIC 逻辑抽成
  `float_pic()` 单点，避免两处构造漂移。
- 版本/测试数/范围文档同步到 `0.1.41` / `1553`，并补记 `CHANGELOG` 缺失的 `0.1.38` / `0.1.39`
  发布条目。

### 25.3 验证

- `moon check`：0 错误；`moon fmt --check`、`moon info`：干净。
- `moon test --release`：**1553 / 1553**（wasm）；`--target js` / `--target wasm-gc` 同绿。
- 新增回归 `src/review34_cobol_semantics_test.mbt`（6 条）覆盖前四类缺陷及手建布局守卫；
  第五类（SIGN 适用面）更新 `src/sign_separate_non_display_test.mbt` / `sign_on_char_item_test.mbt` /
  `group_sign_inherit_test.mbt` 的旧契约断言，并在 `review2_20261210_test.mbt` 补拒绝用例。
- 回归有效性：`PIC + COMP-1/2`、组级 COMP-1/2、继承 COMP-3 无 PIC 叶子、纯 77 顺序分配
  四个探针在修复前均能稳定复现错误（分别 exit 0 接受 / 误报 / 静默少字段 / 重叠偏移）；
  `COMP-3 SIGN`、`COMP-1 SIGN`、空组 SIGN 三个旧用例在修复前均 exit 0 被静默忽略。

### 25.4 仍属申报边界的项

过程部运行时（索引/排序/88 求值）、RDW/BDW 与 ASCII 输入仍是申报书明确的非目标；
numeric-edited 采用文本往返、不做数值编辑语义，也已在 `SCOPE.md` 声明。它们不影响本轮通过，
但不应在宣传中写成「完整 COBOL 运行时」。
