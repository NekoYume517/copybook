# REVIEW — 2026-12-12（第十轮评审）

> 评审对象：`NekoYume517/copybook` `0.1.13`（review 前）。
> 评审方式：**四个面并行打**——parser/lexer 的真实语法鲁棒性、layout 的偏移
> 正确性（对独立 Python oracle）、encode/decode 未被打过的取值子面、CLI 与
> 消费者使用面。四份侦察共 13 条候选缺陷，**修掉 10 条、记 3 条不改**。
> 结论：核心编解码仍然干净（这一轮没有一条是「值算错了而 oracle 也错」），
> 但**词法层与 JSONL 输入面各有一个静默改数据的洞**，还有一个静默错布局的洞
> 藏在最常见的一种写法里。版本推进到 `0.1.14`，测试 995 → 1024。

---

## 1. 为什么又换角度

前九轮的证据链已经覆盖：cp037 256/256、独立 oracle 的随机记录往返、HFP 官方
示例、COMP-5 满量程、31 位 `COMP-3`、ODO 实际长度、SYNC 对齐、`REDEFINES`、
JSONL 旁路键、三后端矩阵，以及第九轮的「CLI 参数/路径/排版」。

继续在数值保真度上加样本量，边际信息量已经很低。这一轮的问题是：
**这九轮打过的面，都是「我们已经想到的形态」。哪些形态根本没人写过？**

于是四条独立侦察线并行，各自带自己的判据：

| 面 | 判据 |
|---|---|
| parser/lexer | 真实大型机 copybook 的写法（列区、续行、`PIC IS`、小数 `VALUE`、66/88） |
| layout | 每个偏移/长度对**独立 Python oracle** 手算的期望值（300 例随机结构） |
| encode/decode | 未被前九轮覆盖的取值子面（指数记法、IEEE 越界、BWZ、JUSTIFIED） |
| CLI/消费者 | 文档逐字能不能跑、终端安全、退出码自洽、**真的在一个消费者工程里编译** |

判定标准仍是**实测行为**与**工具自己声明的原则**是否自洽（「实现与文档一致」
不算证据）：宁拒不改、不静默截断、不静默改字节、不静默丢数据、错误必须在正确
的类别与偏移上。

---

## 2. 发现

### 2.1 已修 —— 无符号小数 `VALUE` 让布局静默错位（最贵的一条）

```cobol
01  R.
    05  A PIC 9(3) VALUE 1.01.
    05  B PIC X(4).
```

0.1.13 输出（**exit 0，零提示**）：

```
RECORD: R                                        LENGTH: 4 bytes
     0       3       1  9(3) DISPLAY      R.A
     0       4       1  X(4) DISPLAY      FILLER.B
```

正确是 `LENGTH: 7`、`R.B` 在 offset 3。把 `1.01` 换成等价的整数 `101`，
输出立刻变对 —— 差别只在那个小数点。`VALUE 0.00`（金额默认值最常用的写法）
则直接报 `期望级别号，得到数字 '0'`，整份 copybook 读不了。

根因在词法层：无符号数字分支只吃连续数字，`.` 被当语句终止符、`01` 被当
下一行的级别号，于是 `B` 落进了一个「隐式重定义」的 `01 FILLER` 里。带符号
分支（`VALUE -1.5`）早就吃了小数点 —— **2026-12-10 那次修法只补了带符号形态**，
注释里也写着那一行「修正」的日期，另一半一直没补。

依据不是「我们想支持它」，而是 COBOL 的语法事实：语句终止符 `.` 后面必须是
空白或行尾。`.` 紧跟数字时只有一个合法读法。

### 2.2 已修 —— `PIC IS` 被拒，以及同函数里更基础的大小写洞

```
$ copybook layout --copybook r.cpy      # 05 A PIC IS 9(8).
copybook parse error: 2:12: PIC 模式串中出现非法字符 'I'
```

`PIC[TURE] [IS] picture-string` 是 IBM 与 GnuCOBOL 共有的语法，`IS` 可选。修
`IS` 时顺手发现同一个函数里更深的一个洞：**PIC 模式串大小写不敏感**是 COBOL
的常识，但 `is_pic_char` 只认大写，而 `to_upper()` 在校验**之后**才执行 ——
`PIC X(3)` 通过、`PIC x(3)` 报「非法字符 'x'」。一个字母的大小写就能让整份
copybook 读不了。两个洞一起修，回归三条。

### 2.3 已修 —— JSONL 的指数记法经 `Double` 中转，金额被静默改值

```
{"A":1.234567890123456789e20}  → 123456789012345680000   （原文 …678900）
{"A":123456789012345678900}    → 123456789012345678900   （精确）
```

同一个数、同一个字段：写指数记法被改成 17 位有效数字，写完整十进制精确，
exit 0、零提示。这**直接证伪** README 与 `FIDELITY.md` 的「定点数两条路径
都不经过 `Double`」。

同一个入口还有「边界任意」的一面：`1e21` / `1e-7` 报 `cannot parse`，而
`1e20` / `1e-6` 正常 —— 因为回落目标是 `Double::to_string()`，它在 1e21 与
1e-7 之外改用科学计数法，而 `parse_decimal_text` 只认定点文本。

修法只做**字符串搬移**：符号 + 尾数 + 指数拆开后挪小数点，不做任何浮点运算，
展开结果与原字面量逐位相同。展开不了的（病态指数 `1e999999`）拒绝展开并回落，
不让一份手写 JSONL 变成内存放大器。

### 2.4 已修 —— `--float-mode ieee` 下 `COMP-1` 越界被静默写成 ∞ / 0

```
{"F":1e40}   --float-mode ieee  → exit 0，7F 80 00 00（+∞）
{"F":1e-50}  --float-mode ieee  → exit 0，00 00 00 00（非零被冲成 0）
```

同一份 JSONL 用默认 HFP 模式两条都报错。`SCOPE.md` 把 `COMP-1` 的越界行为定成
`overflows COMP-1`，README 又专门提醒 GnuCOBOL 来源的数据要加 `--float-mode ieee`
—— 这条路径恰好是两条说明的交叉点，而它是唯一没有检查的那一条（HFP 分支的两道
范围检查都在 `hfp_encode_*` 里，IEEE 分支直接 `reinterpret`）。

修法只拦**塌陷**：有限 → 非有限、非零 → 零。普通舍入（`0.1` → `0.100000001`）
是 IEEE 的常态，不能当错误；`"Infinity"` / `"NaN"` 入口必须继续能写，否则
decode 出来的文本再也 encode 不回去，往返直接断掉。

### 2.5 已修 —— `--out` 撞上大小写不同的同一文件（数据丢失）

```
$ copybook encode --copybook r.cpy --json rows.jsonl --out ROWS.jsonl
encoded 1 record(s), 4 bytes -> ROWS.jsonl        # exit 0
$ rows.jsonl → C1 C2 F1 F2                       # 原 JSONL 没了
```

上一轮的修法是纯词法比较（折叠分隔符与 `./`），**不折叠大小写**。在 NTFS 上
`rows.jsonl` 与 `ROWS.jsonl` 是同一个文件，于是整样绕过 —— 与 REVIEW §2.1 修掉
的那条**逐字节同结果**。

值得记下来的是它为什么能躺住：`out_path_conflict_wbtest.mbt` 里有一条断言
`normalize_path("A.jsonl") != normalize_path("a.jsonl")`，把「不折叠」写成了
**正确行为**。回归全绿只证明「实现没变」，不证明「判据是对的」——这与上一轮
§2.2 是同一个机制（测试把缺陷锁成契约）。本轮连同断言一起改。

### 2.6 已修 —— 四条使用面 / 诊断面

| 缺陷 | 实测（0.1.13） | 现在 |
|---|---|---|
| `decode` 逐记录错误不带记录号 | `decode: invalid numeric at offset 4: …` | `decode: record 17: …`（`verify` 一直带） |
| `table` 正文不净化控制字符 | `PIC N` 的一个 `U+000A` 把表格撕成两行，`U+001B` 直接进终端 | 按 `\xHH` 转义，宽度按转义后算 |
| `table` 多一个尾部空行 | 5 条记录 6 行 | 与 JSONL 分支共用剥离函数 |
| `CellValue` 没有 `Show` | `println(decode_record(...))` 编译不过（错误只提 `Map` 的约束） | `impl Show for CellValue` 复用 `to_display` |

最后一条是这一轮**最便宜的发现**：库里 995 条测试都在测「值对不对」，没有一条
测「消费者拿到这个类型能不能用」。把 README 那段库用法真的放进一个消费者工程
编译一次，它就掉出来了 —— 同时也证明 README 那段文档本身是坏的（`import` 属于
`moon.pkg`，不能写进 `.mbt`）。

### 2.7 记录、不改（3 条）

- **`layout` 的 SYNC 逐行标注对「`REDEFINES` 视图的下属基本项」说了假话**：
  `05 B PIC S9(4) COMP SYNC` 在视图里实测确实插了 1 字节 slack（`B@2`，自然
  落点本应 `@1`），报告却印 `[SYNC: REDEFINES view, no slack inserted]`，与
  同一行的 OFFSET 列、以及末尾 NOTE 自相矛盾。修法要给 `FieldLayout` 加「本项
  自身是否写了 REDEFINES」字段 —— 公开类型变更，这一轮只记录。
- **无序号定长 + 列 73-80 标识区 + 无续行** → 被判自由格式，标识号泄进正文。
  触发条件窄（真实 copybook 多数有序号行），收窄判定信号会回退既有的「无序号
  续行」能力，权衡后不动。
- **`table` 列宽按码点数算**：`PIC N` 里的 CJK / 组合字符 / 零宽字符让列错位。
  控制字符已转义，显示宽度要引入 East Asian Width 表，这一轮不做。

---

## 3. 打过了、确认正确（不必再查）

| 面 | 形态 | 实测 |
|---|---|---|
| parser | 列 7 `*` 注释行、1-6 序号区、列 73-80 标识区（有序号时） | 全部正确 |
| parser | 列 7 `-` 续行（长 `PIC` / 长 `VALUE` 字面量）、连续多行续行 | 拼接正确 |
| parser | CRLF、无尾换行、tab 缩进、关键字大小写混写、多空格 | 正常 |
| parser | `VALUE 'AB''C'`（内嵌双写引号）、`SPACES`/`HIGH-VALUES`/`ALL '*'` | 正常 |
| parser | 数值 `VALUE` 带符号（`-1.5` / `+1.01` / `-0.01`） | 修复前就正确 |
| parser | 66 `RENAMES`（`THRU` / `THROUGH` / 不带）、88 条件名（整数） | 不进主树、可取 |
| parser | 嵌套 `REDEFINES`、前向 `REDEFINES`（目标在后）、`REDEFINES` 指向 88 | 正确报错或正确合成 |
| layout | 嵌套 `OCCURS` 2/3 层、`OCCURS` + `REDEFINES`（视图更长/不同 occurs） | 与独立 oracle 一致 |
| layout | 组项带 PIC（拒收）、组项带 VALUE（忽略）、层级跳级、两个 01 | 与 IBM 语义一致 |
| layout | SYNC 2/4/8 字节边界、组级继承、含 SYNC 组的 `OCCURS` 每元素补 slack | 正确（仅标注文案说谎，见 2.7） |
| layout | `COMP-3` 的 `P` 缩放、`S9(7)V99` 存储位数、`SIGN SEPARATE` 多 1 字节 | 正确 |
| layout | 空洞区间、`--record-length` 三态（<、=、> 布局长度） | 正确 |
| layout | 300 例随机结构对独立 Python oracle | 0 失配 |
| codec | 18 位 Display/COMP 边界与对称、`S9(18)` 的 `Int64` 边界 | 正确 |
| codec | BWZ 六种零形、`PIC ZZ9` 编辑项、JUSTIFIED RIGHT | 正确 |
| codec | SIGN 三种布局（LEADING / TRAILING / SEPARATE）、无符号收带符号值 | 正确 |
| codec | 800 个随机浮点位模式往返、denormal、`-0.0` | 逐字节一致 |
| codec | 文本控制字符、非法 UTF-8、孤立代理、超宽 | 全部显式报错 |
| codec | 多记录 + 尾残片、ODO 实际长度、含空洞混合记录的两条往返路径 | 逐字节一致 |
| CLI | 参数矩阵、退出码 0/1/2、`--`、`--opt=值`、缺值、未知选项 | 与 `DEMO.md` 逐条相符 |
| CLI | 白盒判据：写一半留半文件、原子性 | 可达形态实测不出现 |

---

## 4. 回归

| 门 | 结果 |
|---|---|
| `moon test`（wasm） | 1024 / 1024 |
| `moon test --target wasm-gc` | 1024 / 1024 |
| `moon test --target js` | 1024 / 1024 |
| `moon check`（wasm / wasm-gc / js） | 0 错误 |
| `moon fmt --check` | 干净 |
| `moon info` 接口快照 | 只多 `pub impl Show for CellValue` 一行 |
| `moon publish --dry-run` | 打包校验通过 |

新增 29 条测试（每一条都实测过「改回旧行为即变红」）：

| 文件 | 条数 | 锁什么 |
|---|---|---|
| `src/review10_value_decimal_wbtest.mbt` | 5 | 无符号小数 `VALUE` 的布局、原文保真、88 条件名、整数 `VALUE` 不被误吞 |
| `src/review10_pic_is_wbtest.mbt` | 3 | `PIC IS` / `PICTURE IS`、大小写、`ISOMETHING` 不被当 `IS` |
| `src/review10_fixed_pic_col_wbtest.mbt` | 3 | 定长格式 PIC 报错列号（含自由格式不变） |
| `src/review10_exponent_decimal_wbtest.mbt` | 3 | 指数展开逐形态、19 位不丢、两端不再一边拒一边收 |
| `src/review10_ieee_overflow_test.mbt` | 4 | ieee 上溢/下溢、普通舍入、`Infinity`/`NaN` 仍可写 |
| `src/review10_table_cell_wbtest.mbt` | 4 | 控制字符转义、LF 不撕行、ESC 不进终端、转义后列宽 |
| `src/review10_show_test.mbt` | 2 | `Map[String, CellValue]` 可直接 `Show`、与 `to_display` 同语义 |
| `cmd/copybook/review10_cli_wbtest.mbt` | 4 | 记录号、尾残片不伪造记录号、尾部换行剥离 |
| `cmd/copybook/out_path_conflict_wbtest.mbt`（改写） | +1 | 大小写折叠必须是**拦**的方向 |

反证（逐条实测）：`VALUE 0.00` 里的小数分支去掉 → 3 条红；`pat_text` 退回
「校验后再 to_upper」→ 大小写那条红；指数展开删掉 → 19 位精确那条红；
IEEE 塌陷判别删掉 → 两条红；`escape_cell_controls` 删掉 → 表格三条红；
`impl Show` 删掉 → 消费者那条红；`normalize_path` 的 `to_lower()` 删掉 →
大小写撞车那条红。

---

## 5. 结论

这一轮没有在「数值保真度」上找到新东西 —— 300 例 layout 随机结构对独立 oracle、
800 个浮点位模式往返、多记录 + ODO + 空洞的两条路径，全部干净。这说明前九轮
那一面（值算得对不对）确实打透了。

新东西全在**入口形状**上：哪些合法输入根本进不来（`VALUE 0.00`、`PIC IS`、
`pic x(3)`），哪些进来的东西被悄悄改了（指数记法经 `Double`、IEEE 越界写 ∞/0），
以及哪些「已经修过」的洞还留着一个变体（`--out` 的大小写）。

最值得记的是两条元问题：

1. **修一半的洞会留下注释当证据。** §2.1 的带符号分支注释里写着「2026-12-10
   修正」，说明那次修复只补了 `-1.5` 那一半；§2.5 的撞车检查同理，只补了
   分隔符没补大小写。评审看一处修复时，要问「这个判据的补集是什么」。
2. **测试可以把缺陷锁成契约。** 上一轮 §2.2 是一条断言锁住了错的错误类别，
   这一轮 §2.5 是一条断言锁住了「大小写不归一」。两条都是全绿却错误 ——
   判据不只要看「这条断言绿不绿」，还要看「它锁的方向对不对」。

发布 `0.1.14`。
