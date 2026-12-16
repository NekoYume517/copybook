# copybook — API 契约

> **这是实现依据，不得更改签名。** 内部实现自由，但这些公开 API 必须存在且签名一致。

> **权威接口清单以编译产物 `src/pkg.generated.mbti` 为准**（`moon info` 生成）。本文件是**叙述性参考**，签名、变体与字段以 mbti 为准。
>
> 正文未展开叙述的公开类型只有 `GapCarrierReport`（第十六轮，2026-12-14 核对）：它已导出，字段 `gaps` / `carried` / `open_gaps` / `missing` 分别表示字段值写完后仍然存在的空洞、已有字节载体覆盖的区间、没有载体的区间与缺失字节数；产生者 `gap_carrier_report` 是私有函数，当前没有公开 API 返回或接收这个报告。
>
> 反向（正文有、代码无）为 0 —— 正文里的每个 `pub fn` 都在 mbti 中真实存在。取签名请直接看 `src/pkg.generated.mbti`。

模块名：`NekoYume517/copybook`，库包：`src`，CLI 包：`cmd/copybook`。

## 1. 编码层 `src/ebcdic.mbt`

EBCDIC ↔ ASCII 映射。使用 **cp037（美国/加拿大）** 作为默认表。

```moonbit
/// EBCDIC 单字节 -> Unicode 码点
pub fn ebcdic_to_unicode(byte : Int32) -> Int32

/// Unicode 码点 -> EBCDIC 单字节（不可表示时返回 None）
pub fn unicode_to_ebcdic(cp : Int32) -> Int32?

/// 整块解码，跳过不可打印控制字符由调用方决定
pub fn ebcdic_decode(bytes : BytesView) -> String

/// 整块编码
pub fn ebcdic_encode(s : StringView) -> Bytes

/// 是否合法的 EBCDIC 数字（0xF0..0xF9）
pub fn is_ebcdic_digit(b : Int32) -> Bool

/// EBCDIC 空格 0x40
pub fn is_ebcdic_space(b : Int32) -> Bool
```

要求：
- 完整 cp037 表（256 项）。无映射的字节解码为 U+FFFD 或原样保留，必须在文档里说明选择。
- 必须写测试：`A`→0xC1、`0`→0xF0、空格→0x40、往返一致性对全部 256 项。

## 2. Copybook 词法与语法 `src/lexer.mbt` + `src/parser.mbt`

### 词法

```moonbit
pub(all) enum TokenKind {
  Identifier(String)   // CUST-ID
  Level(Int32)         // 01, 05, 88
  PicString(String)    // PIC 9(8) 里的 9(8)，已剥离 PIC 关键字
  PicX
  PicN
  Number(Int32)
  StringLiteral(String)  // 引号串字面量（VALUE 'Y' 里的 'Y'）
  LParen
  RParen
  Dot
  Keyword(String)      // VALUE REDEFINES OCCURS TIMES COMP COMP-3 USAGE SIGN SEPARATE etc
  Eof
}

pub(all) struct Token {
  kind : TokenKind
  line : Int
  column : Int
}

pub fn tokenize(source : StringView) -> Array[Token] raise ParseError
```

### 语法树

```moonbit
pub(all) enum PicCategory {
  Numeric          // PIC 9(...)
  Alphabetic       // PIC A(...)
  Alphanumeric     // PIC X(...)
  National         // PIC N(...)
  Edited           // 含 Z , . $ 等编辑字符
}

pub(all) enum Usage {
  Display          // 默认
  Comp             // COMP / COMP-4 / BINARY
  Comp3            // COMP-3 / PACKED-DECIMAL
  Comp1            // COMP-1 单精度浮点
  Comp2            // COMP-2 双精度浮点
  Comp5            // COMP-5：与 COMP 同宽，取值上限是 native 容器满量程
}

pub(all) struct PicClause {
  category : PicCategory
  digits : Int           // 9(7) -> 7（整数位数），X(30) -> 30
  scale : Int            // V99 -> 2；无 V 则为 0；尾随 P 为负（如 9(3)PP -> -2）
  storage_digits : Int   // 实际占存储的数字位数（P 不占存储）
  signed : Bool          // S 前缀
  usage : Usage
  sign_separate : Bool   // SIGN IS ... SEPARATE
  sign_leading : Bool    // SIGN SEPARATE 的位置：true = LEADING
  justified_right : Bool // JUSTIFIED RIGHT（右对齐、左补空格）
  blank_when_zero : Bool // BLANK WHEN ZERO
  pic_text : String      // PIC 模式串原文（大写）
}

pub(all) struct FieldSpec {
  level : Int
  name : String
  pic : PicClause?
  redefines : String?
  occurs : Int           // 默认 1；OCCURS 1 TO 5 取上界 5
  occurs_min : Int       // OCCURS 1 TO 5 取下界 1；**无 TO 时也是 1**（IBM: "If integer-1 is omitted, a value of 1 is assumed"）
  has_occurs : Bool      // 本项确实写了 OCCURS（区分 `OCCURS 1` 与未写；review18，手建时置 true 才能让 count=1 的组也补尾部 SYNC slack）
  occurs_depending_on : String?
  value_literal : String?
  children : Array[FieldSpec]
  line : Int
  group_usage : Usage?   // 组项上写的 USAGE，只供 parser 继承；compile_layout 不读它（手建请写进各叶子的 pic.usage）
  is_synced : Bool       // 该数据项声明了 SYNC / SYNCHRONIZED
}

pub fn parse_copybook(source : StringView) -> Array[FieldSpec] raise ParseError

/// 独立解析一个 PIC 模式串（大小写不敏感；text 只含 PIC 模式串语法）
pub fn parse_pic_clause(text : String, line : Int32, column : Int32) -> PicClause raise ParseError
```

要求：
- 支持 `OCCURS n TIMES`、`OCCURS n TO m TIMES`（后者取上界并记录）、`REDEFINES`、`VALUE`、`USAGE`/`COMP`/`COMP-3`。
- 层级号 `01` 到 `49` 建树；`66`（RENAMES）和 `88`（条件名）单独收集或忽略（文档说明）。
- 错误要带行列号。

> **独立 PIC 解析入口 `parse_pic_clause`（第五轮评审补录）**：三参数 `(text, line, column)`——
> `text` 是 PIC 模式串语法（不是整份 copybook），`line` / `column` **仅**作为
> `SyntaxError` 的位置前缀（如 `5:7`），不在模式串内做偏移；返回 `PicClause`；
> 错误类别 `SyntaxError`（签名仍为 `raise ParseError`）。解析对 ASCII 大小写不敏感
> （先转大写再解析，`pic_text` 与 `parse_copybook` 一致）：
> `parse_pic_clause("x(3)", 5, 7)` 与 `parse_pic_clause("9(3)v99", 5, 7)` 成功；
> 非 ASCII 字符保持原样并照旧报非法字符。回归：`src/review17_p1_pic_case_test.mbt`。

> **手建 `FieldSpec` 的组级继承（第五轮评审）**：`compile_layout` 现在从顶层向下把
> 组级 `is_synced` 传给子项（parse 产物已预填，重复做是幂等的）。手建树只把组项的
> `is_synced` 置真、子项保持 false，也会得到与 parse 树一致的 `byte_length` /
> `offset` / `is_synced`。`group_usage` **仍不被 `compile_layout` 读取**：它是 parser 的
> 继承来源，parse 产物已把继承值填进每个叶子的 `pic.usage`；手建现场无法区分
> 「子项显式 Display」与「默认 Display」，所以手建时请把实际使用的 `USAGE` 直接写在
> 各叶子的 `pic.usage` 上。回归：`src/review17_l1_sync_inherit_test.mbt`。

> **`JUSTIFIED LEFT` 不是 IBM 语法（0.1.42）**：IBM《JUSTIFIED clause》的格式只有
> `JUSTIFIED [RIGHT]` / `JUST [RIGHT]`，LEFT 是省略子句时的默认对齐。因此
> `JUSTIFIED LEFT` 在**任何**类别上都解析期拒绝（数值项、编辑型、`COMP-1` / `COMP-2`、
> 组项、字符项 `X` / `A` / `N` 一律拒绝）；左对齐请省略子句，右对齐写 `JUSTIFIED RIGHT`。
> 回归：`src/review35_data_description_syntax_test.mbt`、`src/review17_p2_justified_left_test.mbt`。

> **REDEFINES 的四条 IBM 语法约束（0.1.42）**：`REDEFINES` 必须是名字后的第一个子句；
> 重定义项必须紧邻被重定义存储（中间不得插入定义新存储的兄弟；多个连续视图与
> `C REDEFINES B` 链式写法仍合法）；被重定义项自身不得含 `OCCURS`（可以有带 `OCCURS`
> 的子项，此时重定义该组）；重定义项及其从属项不得含 `VALUE`。
> 回归：`src/review35_data_description_syntax_test.mbt`。

> **`EXTERNAL` / `GLOBAL` 只允许 level-01（0.1.42）**：两者不改变记录内字节布局，
> 但 IBM 只允许写在 level-01 数据项上；level-02..49 上写、或同一项重复写，解析期拒绝。
> 回归：`src/review35_data_description_syntax_test.mbt`。

> **解析期拒绝的五类形态（0.1.17，第十四轮评审）**：这几条的旧行为都是
> 「静默取一个值」，而坏掉的是**布局**或**字节**，`verify` 这种自洽判据照样绿，
> 所以判据必须是句法层面的硬拒。全部 `exit 1`，消息带行列号与「为什么不能猜」。
>
> | 输入 | 报错（实测） | 旧行为 |
> |---|---|---|
> | `05 B PIC X(5) JUSTIFIED RIGHT JUSTIFIED LEFT.` | `数据项 'B' 有重复的 JUSTIFIED 子句（第 2 行已声明）` | 后者覆盖前者，`"AB"` 落成左对齐 |
> | `05 B PIC 9(3) BLANK WHEN ZERO BLANK WHEN ZERO.` | `数据项 'B' 有重复的 BLANK WHEN ZERO 子句` | 同上（同一条判据） |
> | `05 B PIC 9(3) BLANK.` / `BLANK WHEN.` | `BLANK 子句不完整：只写了 BLANK，缺少 WHEN ZERO` | 被当成完整 `BLANK WHEN ZERO`，零值从 `F0 F0 F0` 变全空格 |
> | `05 A PIC Z(3) COMP-3.` | `基本项 'A' 的 PIC 'Z(3)' 不能配 USAGE COMP-3` | `USAGE` 被静默忽略，报告 TYPE 列却印 `COMP-3` |
> | `PIC A(2)P(3)` / `PIC X(3)V` / `PIC SX(2)` | `S / V / P 只能出现在数值类 PICTURE 里` | 静默丢弃，字段变窄、其后偏移整体前移 |
> | `05 ITEMS OCCURS 1 TO 5 TIMES DEPENDING ON CNTT.`（拼错） | `项 'ITEMS' 的 OCCURS ... DEPENDING ON 目标 'CNTT' 在整份 copybook 里不存在…最接近的可用名字：CNT、R、X` | layout 按上界静默展开，decode / encode 在运行期报不相干的错 |
>
> 反向的一条（合法面变宽）：**自由格式里行首的负数 `VALUE` 字面量现在是合法的**。
> `05 A PIC S9(3) VALUE` 换行 `-5.` → `exit 0`、`LENGTH: 3 bytes`；旧实现把它当成
> 续行标记报错。`-` 后面跟空格或行尾仍然是续行标记错误
> （`续行符 '-' 只在固定格式的列 7 有效`）。回归：`src/review14_parser_clause_test.mbt`、
> `src/review14_parser_odo_test.mbt`、`src/review14_parser_negative_value_test.mbt`。


> **0.1.18（第十五轮）再收一批解析期拒绝**。判据与上面同一条：旧行为都是
> 「静默取一个值」，坏掉的是**布局**或**字节**，`verify` 看不出。全部 `exit 1`，
> 消息带行列号：
>
> | 输入 | 报错（实测，节选） | 旧行为 |
> |---|---|---|
> | `05 A PIC S9(3) SIGN SEPARATE.` / `SIGN IS SEPARATE` / `SIGN SEPARATE CHARACTER` | `SIGN 子句缺少 LEADING 或 TRAILING：IBM 的语法是 SIGN [IS] {LEADING\|TRAILING} [SEPARATE [CHARACTER]] … 请写成 SIGN IS LEADING SEPARATE … 或 SIGN IS TRAILING SEPARATE …` | 裸 `SEPARATE` 被接受（符号字节位置无定义），错序的 `SIGN SEPARATE LEADING` 反而被拒 —— 判据与语法图不符 |
> | `05 A PIC 9(3) SIGN SEPARATE LEADING.` | `'SEPARATE' 写在 LEADING/TRAILING 之前：SIGN 子句的词序是 …` | 同上 |
> | `05 A PIC 9(3)- SIGN IS TRAILING.` / `PIC ZZ9.99 SIGN IS LEADING` | `编辑型 PIC '9(3)-' 不允许 SIGN 子句：edited item 的符号位置由模式串自身表达 …` | 只拒了带 `SEPARATE` 的那一种；`LEADING` / `TRAILING` 照收后原地丢弃，`verify` 仍报 byte-identical |
> | `88 FLAG VALUE 'Y'` 后直接跟 `05 B PIC X(2).` | `88 级条件名 'FLAG' 的条目缺少句点：这里出现了级别号 5 …`（66 同一条判据） | 静默吞掉 `B` 整条，记录从 5 字节变 3 字节，`encode` 照写 |
> | `88 F.`（完全不写 `VALUE`） | `88 级条件名 'F' 缺少 VALUE 子句：IBM 规定 level-88 必须用 VALUE / VALUES 列举至少一个取值 …` | 接受成「没有取值」的条件名 |
> | `05 G VALUE 'ABC'.`（组项上的 VALUE） | `VALUE 只能用于基本项，不能用在组项 'G' 上（IBM 规则）…` | 静默忽略（与组项上的 `JUSTIFIED` / `BLANK WHEN ZERO` 同族） |
> | `05 A PIC Z9P9.` / `PIC $$` / `PIC V` / `PIC 9.99,99` / `PIC ++-9` | `缩放位 P 夹在其它字符之间` / `里没有任何数字位` / `逗号出现在小数点右侧` / `符号位 + / - 只能是一段、同一种字符 …` | 位置判据只拦了 `P` 夹在中间，其余静默通过 |
> | `OCCURS … DEPENDING ON CNT` 的目标：祖先含 `OCCURS 2 TIMES`、声明序在含 ODO 的项之后、同名无法唯一解析、不是无小数数值基本项、或存储区间与表相交（含跨 01 隐式重定义） | `目标 'T.CNT' 位于组项 'R.T' 之内，而该组声明了 OCCURS 2 TIMES：IBM 规定 DEPENDING ON 的对象不能变址 …` / `在声明序上位于含 OCCURS DEPENDING ON 的项 'T' 之后 …` / `在 copybook 里有 2 个同名数据项（R.G1.CNT、R.G2.CNT）：无法唯一确定 … 请写限定名` / `OCCURS DEPENDING ON object '…' occupies storage […] within table '…' range […]` | 只校验「名字存在」；这些形态会写出 decode 读不回的字节，或运行期按错误对象计次 |
>
> **反向的一条（合法面变宽）：限定名现在可用**。`REDEFINES R.LIM`、
> `DEPENDING ON R.G.CNT`、`66 C RENAMES R.G.A` 都按点分名解析（旧实现报
> 「期望数据描述项」并把列号指到名字中间）。`88` 的取值语法三种形态等价：
> `VALUE 'Y'` / `VALUE IS 'Y'` / `VALUES ARE 'Y' 'N'`。
> 回归：`src/review15_pa*.mbt`（`pa1`..`pa9`）、`src/review15_r3_sign_separate_test.mbt`。

> **记录模型**：`compile_layout` 把整份 copybook 编译为**单条**记录布局。
> 多个 `01` 层级按 IBM 的**隐式重定义**处理：所有 01 都从同一存储起点 0
> 开始，记录长度取各 01 的最大值（`REDEFINES clause`：
> "the second level-01 entry implicitly redefines the storage allotted for the
> first entry"）。
>
> **第 2 个及以后的 `01` 是真正的视图（第十六轮，2026-12-14 补齐）**：它们与
> 第一个 `01` 共享同一个非零 `redefine_group`，整棵子树 `is_redefining = true`、
> `01` 自身 `declares_redefines = true`。于是 decode 对解不出的视图置 `Null`
> （不再把整条记录报成 `invalid numeric`），encode 对没有给值的视图跳过写入
> （不再用默认值覆盖主视图）。实测 `01 R1. / 05 A PIC X(2). / 01 R2. /
> 05 N PIC 9(2).`：`encode {"R1.A":"AB"}` → `C1 C2`（旧实现 `F0 F0`）；
> `decode C1 C2` → `{"R1.A":"AB","R2.N":null}`。回归：
> `src/review16_l2_implicit_redefines_test.mbt`。
>
> `FieldSpec.occurs_depending_on` 记录 ODO 依赖项（**0.1.18 起是唯一的完整路径**，
> 如 `R.CNT`；parser 把目标名解析成唯一绝对路径后写回，同名无法唯一解析时在
> 解析期报歧义）。`FieldSpec.redefines` 存**同级兄弟名**（尾段）—— `REDEFINES`
> 的目标必须与视图同层同父，限定前缀只用于消歧，因此不写回完整路径。静态 `compile_layout`
> 按声明上界给出最大布局，`decode` / `encode` / `render_jsonl` 会按运行时的
> 对象字段值重新编译，实际元素数与后续字段偏移按当前 count 走。
>
> **ODO 计数越界消息的行号指向对象（第十六轮）**：`OCCURS DEPENDING ON` 的
> 计数不在声明区间时，消息里的 `line` 现在是**对象声明行**，不是表项行。
> 实测 `05 CNT PIC 9(1).`（第 2 行）+ `10 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.`
> （第 4 行）喂 `CNT=9`：`OCCURS DEPENDING ON 'R.G.T' has runtime count 9,
> outside the declared range 0 TO 3 (object 'R.CNT', line 2)`（旧实现写
> `line 4`，那行只有引用、没有对象）。手建 spec 里对象不存在时退回表项行号，
> 但措辞改成 `table item on line N`。回归：`src/review16_l4_odo_line_test.mbt`。
>
> **重复字段路径是编译错误**：叶子路径（`R.G1.A`）是解码结果的 map 键，
> 两个叶子拿到同一路径时它们在数据面上不可区分（`decode` 静默丢其中一个、
> `encode` 把同一值写进两个偏移）。`compile_layout` 因此报
> `duplicate field path '<path>'`（`InvalidLayout`），而不是运行期去重。
> 不同组下的同名字段（`G1.A` / `G2.A`）与 `OCCURS` 展开出的
> `A(1)` / `A(2)` 路径互不相同，不受影响。

### 条件名（`88`）与 `RENAMES`（`66`）

```moonbit
pub(all) struct ConditionName {
  name : String     // 条件名本身（88 F VALUE 'Y'. → "F"）
  parent : String   // 所属数据项的**完整路径**（0.1.18）：R.G / R / R2.B
  values : Array[String]
  line : Int
}

pub(all) struct RenamesEntry {
  name : String     // 66 C RENAMES G.A → "C"
  from : String
  thru : String?
  line : Int32
}

pub fn parse_copybook_conditions(source : StringView) -> Array[ConditionName] raise ParseError
pub fn parse_copybook_renames(source : StringView) -> Array[RenamesEntry] raise ParseError
pub fn parse_copybook_with_extras(source : StringView) -> (Array[FieldSpec], Array[ConditionName], Array[RenamesEntry]) raise ParseError
```

> **`parent` 是值语义变更（0.1.18）**：它从「上一次出现的基本项名」改成
> 「紧邻前一项的完整路径」，且**可以是组项**（IBM：条件名从属于紧邻的前一个
> 数据描述项）。旧实现只在一个基本项出现时更新它，于是 `88` 紧跟组项时
> `parent` 停在别组的字段上、紧跟 `01` 时是空串、跨 `01` 时指到另一条记录。
> 实测：`01 R. / 05 A PIC X(1). / 05 G. / 88 GF VALUE 'Y'. / 10 B PIC X(1).`
> → `parent = "R.G"`；`01 R. / 88 RF VALUE 'X'.` → `parent = "R"`。
> 手写读取 `ConditionName` 的调用方需要按新语义更新。回归：
> `src/review15_pa3_88_parent_test.mbt`。

## 3. 布局计算 `src/layout.mbt`

```moonbit
pub(all) struct FieldLayout {
  name : String
  path : String          // "CUSTOMER-RECORD.CUST-NAME"
  offset : Int           // 字节偏移（相对于记录起点，已含 OCCURS 展开前的基址）
  byte_length : Int      // 单个元素字节数
  occurs : Int
  total_length : Int     // byte_length * occurs
  pic : PicClause
  level : Int
  redefine_group : Int   // 同一 REDEFINES 组的 id，0 表示不参与
  is_redefining : Bool   // 是重定义视图（含下属项）；不能回答「本项自己是不是视图」
  declares_redefines : Bool // 本项自身声明了 REDEFINES（不向下继承）
  is_group : Bool        // 组项（无真实 PIC、长度由子项求和）
  is_synced : Bool       // 声明了 SYNC / SYNCHRONIZED
}

pub(all) struct RecordLayout {
  name : String
  byte_length : Int
  fields : Array[FieldLayout]     // 仅叶子字段，按偏移排序
  all_fields : Array[FieldLayout] // 含中间层
  float_mode : FloatMode          // COMP-1 / COMP-2 的字节解释方式
  source_specs : Array[FieldSpec] // 原始语法树；ODO 运行期重编译用
  index : LayoutIndex             // find 的预存索引（手建布局可为空）
}

pub(all) struct LayoutIndex {
  by_path : Map[String, Int32]          // 小写完整路径 → fields 下标
  by_stripped : Map[String, Int32]      // 剥掉全部下标的小写路径 → 偏移最小的 fields 下标
  by_all_path : Map[String, Int32]      // 小写完整路径 → all_fields 下标
  fields_lower_path : Array[String]     // 与 fields 同序的小写路径/裸名
  fields_lower_name : Array[String]
  all_lower_path : Array[String]        // 与 all_fields 同序的小写路径/裸名
  all_lower_name : Array[String]
  fields_len : Int32                    // 新鲜度指纹：长度 + 首/中/末原始路径
  fields_first : String
  fields_mid : String
  fields_last : String
  all_len : Int32
  all_first : String
  all_last : String
}

pub fn compile_layout(specs : Array[FieldSpec]) -> RecordLayout raise ParseError

/// ODO 运行期重编译：counts 的键是**小写完整路径**（如 "r.t"），值是该项
/// 当前的元素数；缺项按声明上界。**这个入口固定 Hfp**（兼容旧签名）。
pub fn compile_layout_with_counts(specs : Array[FieldSpec], counts : Map[String, Int32]) -> RecordLayout raise ParseError

/// 同上，但浮点表示由调用方指定。decode / encode / render_jsonl 内部按对象值
/// 重编译时走这一条，必须沿用 layout.float_mode（第十六轮修复，见 §4）。
pub fn compile_layout_with_counts_mode(specs : Array[FieldSpec], counts : Map[String, Int32], float_mode : FloatMode) -> RecordLayout raise ParseError

/// 不按 ODO 计数重编译，只指定浮点表示（静态布局仍按声明上界展开）。
pub fn compile_layout_with_float_mode(specs : Array[FieldSpec], float_mode : FloatMode) -> RecordLayout raise ParseError

/// 按名字查字段（大小写不敏感，支持点分路径）。查询域是**四步规则**（0.1.18）：
///   1. 精确命中 `fields`（展开后的叶子，含下标）→ 返回它；
///   2. 不带下标的路径、且 `fields` 里有 `name(1)` → 返回第一个元素；
///   3. 精确命中 `all_fields`（未展开路径 / FILLER / 组项）→ 返回它；
///   4. 名字与后缀匹配（`CUST-ID`、`G.A` 这类简写，保持原有宽容度）。
pub fn RecordLayout::find(self : RecordLayout, name : StringView) -> FieldLayout?

/// 可解码叶子的偏移区间并集字节数（测试与 verify 自检用；REDEFINES
/// 会重复计数共享字节，故按并集而不是逐字段求和）
pub fn RecordLayout::covered_bytes(self : RecordLayout) -> Int

/// SYNC 汇总（0.1.18 起多一个 inserted_slack）
pub(all) struct SyncSummary {
  affected_leaves : Int32   // 受 SYNC 影响的基本项数（含 FILLER，按展开次数计）
  inserted_slack : Int32    // 其中**真的插入了 slack 字节**的项数
  inert_groups : Array[String]  // 声明了 SYNC 但组内无基本项受影响的组项路径
}

pub fn RecordLayout::sync_summary(self : RecordLayout) -> SyncSummary

/// NOTE 措辞（0.1.18）：按 summary.inserted_slack 分两支
pub fn layout_sync_warning_for(summary : SyncSummary) -> String

/// 兼容入口，语义不变：参数是被对齐的项数
pub fn layout_sync_warning(count : Int32) -> String

/// 组项声明了 SYNC 但组内无基本项受影响时的 WARNING；**paths 为空返回 ""**
pub fn layout_sync_inert_warning(paths : Array[String]) -> String
```

> **`layout_sync_inert_warning([])` 返回空串（第十六轮）**：与同源的
> `layout_sync_warning_for` / `layout_sync_warning(0)` 同口径。旧实现对空数组也拼
> 出一句 `WARNING: 0 group item(s) … : .`（CLI 只在 `inert_groups` 非空时调用，
> 所以命令行没露出来，但它是 `pub fn`）。非空数组的文案不变；实测空数组返回
> `""`、`["R.G"]` 返回非空 WARNING。

> **`FieldLayout.is_group` 与组项的 `pic`（第十六轮补）**：组项没有真实 PIC，
> 布局层为统一处理给 `FieldLayout.pic` 合成一个 **`X(n) DISPLAY`**
> （`category = Alphanumeric`；`n` = 组长度，`pic_type_name` 印 `X(n) DISPLAY`）。
> 它只服务渲染与「所有条目都有 pic」的处理，**判「是不是组」必须看 `is_group`**；
> `pic.category` 分不出「组」与同宽的字符基本项。实测 `05 G.` + `10 A PIC X(1).`
> 上 `find("R.G").is_group == true`、`pic_type_name == "X(1) DISPLAY"`。

> **手建 `RecordLayout` 时 `index` 可留空/可用 `compile_layout` 产物的 `index`**：
> `find` 先用 `LayoutIndex` 的「长度 + 首/中/末路径」指纹判断索引是否仍然对应当前
> `fields` / `all_fields`；对不上（例如 `{ ..compiled, fields: [...] }` 替换过数组）
> 就退回逐字段线性扫描，语义与四步规则逐字相同。因此手建布局不必自己拼索引，
> 直接留 `index: LayoutIndex::{ by_path: Map([]), ... }` 也能正确查询；能沿用
> 编译产物的 `index` 时查询走查表路径。
>
> **过期索引的假 `None`（第五轮评审）**：指纹只看长度 + 首/中/末路径，替换**中间字段**
> （改 path / name）时仍可能判「新鲜」，查表全部 miss 后旧实现直接返回 `None`。
> 现在所有查表 miss 后回退到逐字段线性扫描（`find_linear`），新名字/新路径都能命中；
> 命中路径仍走 O(1)，四步语义不变。回归：`src/review17_l2_stale_index_test.mbt`。

> **`find` 此前两处不对称**（0.1.18 修）：旧实现只扫 `all_fields`，于是组级
> `OCCURS 3` 上 `find("R.T.A(1)")` 返回 `None` 而 `find("R.T.A")` 有值，叶级
> `OCCURS 3` 上正好相反。四步规则里的第 2 步是 decode / encode 侧 ODO 目标解析
> 的依赖：`DEPENDING ON` 记的是未展开路径 `R.T.N`，而记录里的键是 `R.T.N(1)`。
> 实测（`05 T OCCURS 3 TIMES. 10 A PIC X(1).`）：`R.T.A(1)` / `R.T.A` 都命中
> `R.T.A(1)` 这一条，`R.T` 命中组项本身（`is_group == true`）。回归：
> `src/review15_o4_find_domain_test.mbt`。
>
> **第十六轮（2026-12-14）只换数据结构，判据一个字不动**：第 1/2/3 步从
> 「逐字段 `to_lower()` / `strip_all_subscripts` / 再扫一遍」改成查编译期建好的
> `LayoutIndex`；第 4 步仍扫描，但读预存的小写串。手建布局替换数组导致索引过期时
> 回退到逐字段线性扫描（第五轮评审补齐中间字段替换的兜底）。回归：
> `src/review16_l5_find_index_test.mbt`、`src/review17_l2_stale_index_test.mbt`。

> **手建 `PicClause` 的宽度必须自洽（第十六轮，2026-12-14）**：`PicClause` 是
> `pub(all)`，手建是项目承认的用法。`pic_byte_length` 只读 `storage_digits`，
> 所以 `digits` / `scale` / `storage_digits` 必须描述同一个 PIC；不自洽时
> `compile_layout` 报 `InvalidLayout` 并点名期望的 `storage_digits`：
>
> | 形态 | 判据 |
> |---|---|
> | 普通数值（`9(n)` / `9(n)V9(m)`） | `storage_digits == digits + scale` |
> | 尾随 `P`（`scale < 0`） | `storage_digits >= digits`（多出的是 `V` 之后的小数位） |
> | 前导 `P`（`digits == 0 && scale > 0`） | `1 <= storage_digits <= scale` |
> | `COMP-1` / `COMP-2` | 不得带 PIC：`digits` / `scale` / `storage_digits` 必须全 0（parser 与组级继承构造的哨兵），否则 `compile_layout` 拒绝 |
>
> 例：`{category: Numeric, digits: 5, scale: 0, storage_digits: 0}` 旧实现接受成
> 0 字节（COMP-3 算 1 字节），现在被拒，消息给出 `digits 5`、`scale 0`、
> `storage_digits 0`、`expected 5`。`Alphanumeric` / `Alphabetic` / `Edited` /
> `National` 的负宽度走同一条 `checked_pic_width`（旧实现给 `-1` 字节）。
> 回归：`src/review16_l3_manual_pic_width_test.mbt`、`src/review34_cobol_semantics_test.mbt`。
>
> **PIC 与 COMP-1/2 互斥（0.1.41）**：IBM《Computational items》规定 COMP-1/2 基本项
> 不得写 `PICTURE`；`PIC 9(4) COMP-1` 以前被接受但位数/scale 全被忽略，现在解析期拒绝。
> 组级 `USAGE COMP-1/2` 合法，子项无 PIC 并继承固定 4/8 字节宽度。

字节数计算规则（**必须精确，这是全项目最容易错的地方**）：

| PIC | Usage | 字节数 |
|---|---|---|
| `X(n)` / `A(n)` | Display | n |
| `9(n)` | Display (zoned) | n |
| `S9(n)` | Display | n（符号覆盖末位，**不加字节**） |
| `9(n)` | COMP | n≤4 → 2；n≤9 → 4；n≤18 → 8 |
| `S9(n)` | COMP | 同上（**符号不额外占字节**） |
| `9(n)` | COMP-3 (无符号) | ceil((n + 1) / 2) |
| `S9(n)V9(m)` | COMP-3 | ceil((n + m + 1) / 2) |
| `N(n)` | NATIONAL (UTF-16BE) | n * 2（n 个 UTF-16 码元） |
| 数值（DISPLAY / zoned） | `SIGN ... SEPARATE` | +1 |
| `COMP` / `COMP-3` / `COMP-1` / `COMP-2` | `SIGN` 任意写法 | **解析期拒绝**（0.1.41，IBM 只允许 DISPLAY/NATIONAL 的带 S 数值基本项；旧的「忽略」口径让声明白白消失） |
| 字符（`X` / `A` / `N`） | `SIGN` 任意写法 | **解析期拒绝**（字符项没有符号位置） |
| 编辑型（`ZZ9.99` / `$9,999.99` / `9(5)CR`） | DISPLAY | 模式串展开后的**字符位置数**：`V` / `P` / `S` 不占（IBM PICTURE 符号表）；插入字符 `$ , . + - / B 0 *` 各占 1，`CR` / `DB` **各占 2**（IBM Enterprise COBOL 6.5.0《PICTURE clause》符号表：*"The symbols CR and DB each occupy two character positions."*），故 `9(5)CR` / `9(5)DB` 都是 7 字节 |

> `SIGN` 子句的适用范围（2026-11-13 审计；0.1.41 按 IBM 收紧）：IBM 的 SIGN 子句只用于
> **PIC 含 S 的 DISPLAY/NATIONAL 数值基本项**，或至少包含一个这种基本项的组项。
> 只有 zoned（DISPLAY 数值）会因此多出一个独立符号字节；**COMP / COMP-3 / COMP-5 /
> COMP-1 / COMP-2 上写 SIGN 在解析期拒绝**（内部表示自带符号，标准不允许写，不是忽略）。
> 字符项（`X` / `A` / `N`）上写 SIGN 同样报 `SyntaxError` —— 旧实现给
> `PIC X(5) SIGN IS TRAILING SEPARATE` 白加了一个字节
> （报成 6 字节、其后的字段整体错位、exit 0），这是**凭空发明存储**。
> 回归：`src/sign_on_char_item_test.mbt`、`src/sign_separate_non_display_test.mbt`。
> 编辑型上**任何** `SIGN` 写法都拒绝（0.1.18 从「只拒 `SEPARATE`」扩成「写了就拒」，CB-B12 + PA7）。
>
> **`SIGN` 的语法按 IBM 收窄（0.1.18）**：`SIGN [IS] {LEADING|TRAILING}
> [SEPARATE [CHARACTER]]`。`LEADING` / `TRAILING` 是必需词，裸 `SIGN SEPARATE`
> / `SIGN IS SEPARATE` / `SIGN SEPARATE CHARACTER` 与错序的
> `SIGN SEPARATE LEADING` 全部解析期拒绝。实测两条合法写法的字节布局：
> `PIC S9(3) SIGN IS LEADING SEPARATE` ← `{"R.A":123}` → `4E F1 F2 F3`（符号字节在
> 数字之前）、`SIGN IS TRAILING SEPARATE` → `F1 F2 F3 4E`（在之后），
> 都是 4 字节。

> 编辑型的两个解析期约束（2026-11-11 审计）：numeric-edited 的符号集
> 是 `B P V Z 9 0 / , . + - CR DB * cs`，**没有 `S`**（`S` 只用于 numeric
> 项，且不占字符位置）；`P` 必须是数字位最左或最右端的连续一段
> （`9PP9` / `9(3)PPV99` 报 `SyntaxError`）。
>
> **位置判据在 0.1.18 补齐**（此前只拦了 `P` 夹在中间那一种，其余静默通过）：
>
> | 写法 | 判定 | 判据 |
> |---|---|---|
> | `Z9P9` | 拒绝 | `P` 必须是最左或最右的**连续一段** |
> | `PIC $$` / `PIC V` | 拒绝 | 至少 1 个数字位（`9` / `Z` / `*` / `0`） |
> | `9.99,99` | 拒绝 | `,` 只能在小数点（`.` 或隐含 `V`）**左侧** |
> | `++-9` / `9++9` | 拒绝 | `+` / `-` 只能是一段**同字符**且在最左或最右端 |
>
> 合法浮动插入串不变：`$$$9.99`（7 字节）、`***9`、`+++9`、`---9`、`ZZZ-`
> （各 4 字节）。回归：`src/review15_pa8_edited_position_test.mbt`。
>
> **数值 PIC 的位数上限按最终 USAGE 判**（0.1.35 起按 IBM ARITH(EXTEND) 完整口径）：
> `DISPLAY`（zoned）与 `PACKED-DECIMAL` / `COMP-3` 最多 **31 位**；
> `COMP` / `COMP-4` / `BINARY` / `COMP-5` 仍为 18 位（8 字节二进制容器上限）。
> 判据在组级 USAGE 继承完成后执行，所以
> `05 G USAGE COMP-3. 10 X PIC 9(25).`、`PIC 9(25) COMP-3` 与 `PIC 9(25) DISPLAY`
> 都接受，而 `PIC 9(19) COMP` 与 `PIC 9(32)` 仍被拒绝。
>
> **位数上限就是取值上限的载体**（2026-12-11 复审修订）：系数的表示是
> 任意精度十进制 —— 装得进 `Int64` 用窄表示（`coefficient`），装不进用宽表示
> （`wide_digits`，19..38 位数字串）。所以 `PIC S9(31) COMP-3` 的合法值到
> `10^31 − 1` 全部可用，decode 不再在 19 位处报
> `packed decimal exceeds supported Int64 magnitude`。
> 表示层上限 38 位（GnuCOBOL 的十进制算术口径）是护栏：手工构造的、
> 超过 38 位的字段在 decode/encode 两侧显式报错。回归：
> `src/wide_decimal_test.mbt`、`src/manual_numeric_overflow_test.mbt`。

> **`COMP-5` / `COMPUTATIONAL-5` 是独立 Usage**（2026-12-04 验收修复）：
> 存储宽度与 `COMP` 相同（1-4 位 → 2 字节，5-9 → 4，10-18 → 8），但取值上限
> 是 **native binary 容器满量程**，不是 PIC 声明的十进制位数。IBM
> 「Computational items」：COMP-5 "can contain values up to the capacity of
> the native binary representation (2, 4, or 8 bytes)"。
> `PIC S9(4) COMP-5` 接受 -32768..32767，`PIC 9(4) COMP-5` 接受 0..65535；
> decode/encode 两侧跳过十进制容量校验，只保留容器溢出检查。
> **8 字节满量程**（2026-12-11）：有符号 −2^63..2^63−1、无符号 0..2^64−1
> 全部支持（`FF×8` → `18446744073709551615`），不再有「Int64 上半段拒绝」
> 的实现边界。回归 `src/comp5_range_test.mbt` / `src/acceptance_20261204_test.mbt`。

**权威布局答案（已用 Python 交叉核对，测试必须匹配）：**

`customer.cpy` → **总长 54 字节**

```
CUST-ID         offset  0  len  8
CUST-NAME       offset  8  len 30
BALANCE         offset 38  len  5     (S9(7)V99 COMP-3 → ceil((7+2+1)/2)=5)
OPEN-DATE       offset 43  len  8
FLAGS.ACTIVE    offset 51  len  1
FLAGS.TIER      offset 52  len  2
```

`order.cpy` → **总长 103 字节**

```
ORDER-ID        offset  0  len 10
LINE-COUNT      offset 10  len  3
LINES × 5       offset 13  每条 18 字节 = 90
    SKU         len 12
    QTY         len  2     (S9(4) COMP → IBM halfword，2 字节)
    PRICE       len  4     (S9(5)V99 COMP-3 → ceil((5+2+1)/2)=4)
TOTAL = 10 + 3 + 90 = 103
```

`redefines.cpy` → `LIMIT-AMT` (S9(9)V99 COMP-3 = 6 字节) 与 `ALT-VIEW` 的 `RAW-BYTE` X(6)
**共享同一偏移**，不累加：
```
ACCT-NO         offset  0  len 12
ACCT-TYPE       offset 12  len  2
LIMIT-AMT       offset 14  len  6
RAW-BYTE        offset 14  len  6     ← REDEFINES，同偏移
SSN             offset 20  len  9
TOTAL = 12 + 2 + 6 + 9 = 29
```

## 4. 解码 `src/decode.mbt`

```moonbit
pub(all) enum CellValue {
  Null
  Text(String)
  Int(Int64)
  Decimal(Decimal)      // 定点小数，见下
  Bool(Bool)
  Bytes(Bytes)          // 旁路键载体（__record_bytes / __tail_hex / __filler_hex）；不是字段值
  Float(Double)         // COMP-1 / COMP-2 的值（字节表示见 float_mode）
  FloatRaw(Double, Bytes)  // 追加（CB-21）：浮点近似值 + 原始字节（未规格化尾数 / 超精度 / NaN payload 亦走此路），见 FIDELITY §5.1
}

/// 浮点字节表示。挂在 RecordLayout 上（数据源属性，不是字段属性）。
pub(all) enum FloatMode {
  Hfp        // IBM z/OS 十六进制浮点（默认）
  Ieee754    // IEEE 754 binary32 / binary64
}

pub(all) struct Decimal {
  coefficient : Int64      // 窄表示：系数幅值（含 -2^63 的 Int64::MIN 形态）；wide_digits 为 Some 时恒为 0
  scale : Int              // 小数位数
  negative : Bool
  sign_nibble : Int?       // decode 读到的符号半字节（A/C/E/F 正，B/D 负），用于字节保真
  pad_nibble : Int?        // decode 读到的 packed 前导填充半字节（仅允许 0）
  wide_digits : String?    // 追加（0.1.11）：宽表示，系数绝对值的十进制串（无前导零、不为 "0"、19..38 位）
}

pub fn Decimal::to_string(self : Decimal) -> String
pub fn Decimal::from_parts(coef : Int64, scale : Int, neg : Bool) -> Decimal
pub fn Decimal::magnitude_digits(self : Decimal) -> String  // 追加（0.1.11）：|系数| 的十进制串
pub fn Decimal::is_wide(self : Decimal) -> Bool              // 追加（0.1.11）
pub fn Decimal::is_zero(self : Decimal) -> Bool             // 追加（0.1.11）：-0 也算零
pub fn Decimal::as_int64(self : Decimal) -> Int64?          // 追加（0.1.11）：宽表示为 None

> **`Decimal` 的两条表示与不变式**（0.1.11）：`wide_digits == None` 时
> `coefficient` 是系数权威（可负，`negative` 是符号权威）；`wide_digits == Some(s)`
> 时 `s` 是系数**绝对值**的权威，`coefficient` 恒为 0。需要 `Int64` 的调用方
> （COMP 二进制、ODO 对象值）用 `as_int64()` 而不是直接读 `.coefficient` ——
> 宽值上直接读会拿到占位的 0。不变式由 `src/wide_decimal_test.mbt` 锁定。
> `align_scale` 的输出也收敛到这条契约：放大后的系数恒为幅值（旧实现
> 会把负系数乘成负数、同时保留 `negative`，同一个负号表达两次）。

> **`Decimal::from_parts` 的 scale 域（0.1.17）**：`coefficient × 10^(-scale)`
> 的数学语义在转 COMP-1 / COMP-2 时逐档保留，没有「极端 scale 一律归零」的短路。
> `|scale| <= 308` 按最近偶数一次正确舍入；`scale = 309` 落成 IEEE binary64 的
> **真 denormal**（10^-309 本来就可表示，最小 denormal 约 `4.94e-324`），不再
> 塌成 `+0`；`|scale|` 超出 binary64 值域（`2000000000`、`-309`、`Int32::MIN`）
> 报错，不再静默写 0 / `+Inf`。系数为 0 时任意 scale 仍是 ±0（不产生 NaN）。
> CLI 侧同一判据可见：`--float-mode ieee` 下 `{"R.D":1e-309}` 落成
> `00 00 B8 15 72 68 FD AF`（非零 denormal）。回归：`src/decimal_float_scale_test.mbt`。
>
> **`Decimal` → COMP-1/COMP-2 的舍入（第五轮评审，第十八轮补齐低精度目标）**：幅值先转成规范十进制文本。IEEE binary64 交给 `@string.parse_double` 做一次最近偶数舍入（不再用 `pow10` 循环累乘 `10.0`，`scale >= 23` 曾差 1 ulp）；**IEEE binary32、HFP short、HFP long** 目标精度低于 binary64，经 binary64 中转会构成二次舍入，第十八轮起改为直接从十进制有理数用 BigInt 做一次最近偶数舍入（`src/float_exact.mbt`）。十进制文本先去尾随零；规范化后有效数字超过 10000 位时显式报 `decimal literal has N significant digits; exact float conversion supports at most 10000 digits`（不静默回退 binary64）。`Decimal::from_parts(1, 23)` 的 IEEE COMP-2 为
> `3b282db34012b251`，与 JSONL 文本 `1e-23` 同字节；`1e-308` → `000730d67819e8d2`、
> `1e308` → `7fe1ccf385ebc8a0`。回归：`src/review17_n1_decimal_float_test.mbt`、
> `src/review18_codec_jsonl_test.mbt`。
>
> **浮点文本单元格只认十进制字面量（第十八轮）**：`"1_000"` / `"inf"` / `"nan"` 等
> 主机 `parse_double` 扩展不再放行；文档化的 `"Infinity"` / `"-Infinity"` / `"NaN"`
> 只对 COMP-1/COMP-2 字段生效（其他字段保留文本）。

> **无符号字段上的符号半字节只有 10 / 12 / 14 / 15（0.1.17）**：`Decimal.sign_nibble`
> 记录 decode 实际读到的半字节，但「可能读到哪些」按字段符号性收敛。无符号字段
> （`PIC 9` / 无符号 COMP-3）的 decode 只产出 `10 (A)` / `12 (C)` / `14 (E)` /
> `15 (F)`；`11 (B)` 与 `13 (D)` 一样是负号，`__nibbles` 里出现就在解析期拒绝
> （消息列出这四个合法值）。有符号字段上「本行没给值」时 `sign` 是字节真值：
> `{"__nibbles":{"R.A":{"sign":11}}}` 写出 `F0 F0 B0`（旧实现静默改成 `F0 F0 C0`）。
> 回归：`src/review14_c2_sign_nibble_b_test.mbt`。

pub(all) enum DecodeError {
  RecordTooShort(expected : Int, actual : Int)
  RecordRemainder(total : Int, record_length : Int, trailing : Int)  // 追加（CB-5）
  InvalidNumeric(offset : Int, detail : String)
  InvalidEbcdic(offset : Int32, byte : Int32)
  InvalidNational(offset : Int, detail : String)   // 追加（0.1.12）：NATIONAL 码元结构非法（孤立/错序代理对/码元容量）
                                                  //   「奇数字节」不可达：PIC N 宽度恒为偶数，手建 slot 与 PIC 不符先报 FieldOutOfBounds
  FieldOutOfBounds(field : String, offset : Int, length : Int)
  EncodeFailed(detail : String)            // 追加（CB-19）：自检的编码阶段失败
  InvalidBypass(detail : String)           // 追加（CB-A2）：旁路键字节数与空洞几何不符
  TextNotEncodable(offset : Int, detail : String)  // 追加（C5）：文本值无法写成合法 EBCDIC 文本
                                           //   （cp037 表外字符 / 宽度越界 / 非可打印码点；0.1.13 起宽度越界也在这一类）
  InvalidRecordLength(record_length : Int32, layout_length : Int32)
                                           // 追加（第十六轮）：decode_records 收到 record_length <= 0
                                           //   （参数非法，不是「记录太短」）
  VariableRecordLength(row : Int32, first : Int32, this_length : Int32)
                                           // 追加（0.1.9）：批量 encode 的各行 ODO 长度不一致
  InvalidJson(detail : String)             // 追加（0.1.10）：JSONL 行解析失败（见第 6 节）
} derive(Debug)

/// `Show` 手写实现，正文与 `to_display` 相同（`derive(Show)` 已被工具链标为弃用）
pub impl Show for DecodeError

/// 解码一条记录为 Map[字段路径, 值]
pub fn decode_record(layout : RecordLayout, record : BytesView) -> Result[Map[String, CellValue], DecodeError]

/// 解码为有序数组（顺序同 layout.fields；手建未展开的 occurs > 1 按元素展开，每元素一列）。
/// 语义与 decode_record **相同**（0.1.18）：
/// 主视图失败 → 整条报错；REDEFINES / 隐式重定义视图失败 → 该列置 Null（不是把
/// 整条记录报成 invalid EBCDIC byte）。**列数 = 静态 `layout.fields` 按 `occurs`
/// 展开后的元素数**（parser 产物已展开，通常就是 `layout.fields.length()`）：ODO
/// 收缩时运行期不存在的元素也占一列、值为 `Null`，不会把后面的列整体前移。
/// 严格语义只在 decode_record_strict。
pub fn decode_record_ordered(layout : RecordLayout, record : BytesView) -> Result[Array[CellValue], DecodeError]

/// 批量解码
///
/// `whole_record_bytes` 默认 **false**（第十六轮）：批量入口只为每行挂**空洞
/// 字节**的载体（`__tail_hex` / `__filler_hex` + `__tail_gap` / `__filler_gap`），
/// 不再给每行复制整条 `__record_bytes`。传 `true` 回到旧行为。单条入口
/// （`decode_record` / `decode_record_strict` / `roundtrip_check`）仍挂整条
/// `__record_bytes`。
pub fn decode_records(layout : RecordLayout, data : BytesView, record_length : Int, whole_record_bytes? : Bool) -> Result[Array[Map[String, CellValue]], DecodeError]

/// 严格版 decode_record：任何视图（含 REDEFINES 重定义视图）
/// 解码失败都报错；供单元测试使用。
/// 注意：`verify`（roundtrip_check）实际使用宽容版 decode_record
/// （主视图失败照样报错、重定义视图失败置 Null），并非本函数。
pub fn decode_record_strict(layout : RecordLayout, record : BytesView) -> Result[Map[String, CellValue], DecodeError]
```

规则：
- **`decode_record` / `decode_record_ordered` 对同一条记录逐值一致**（0.1.18）：两条
  路径对 REDEFINES 视图解不出的处理相同（置 `Null`、键/列保留）。旧实现让 ordered
  走严格字节校验，于是同一份数据 `decode_record` 报 `Ok`、`decode_record_ordered`
  报 `invalid EBCDIC byte 0x01 at offset 0` —— 连项目自己的 `examples/redefines.cpy`
  都解不动（`RAW-BYTE` 视图撞上 packed 数字节）。严格语义只留在 `decode_record_strict`。
  **列数按静态 `layout.fields` 的 `occurs` 展开计**（第十六轮补，第五轮评审改措辞）：
  parser 产物已展开，故通常等于 `layout.fields.length()`；手建未展开的 `occurs > 1`
  每元素占一列。ODO 收缩时运行期不存在的元素显式置 `Null`，后面的 `TAIL` 不会前移。实测 `CNT PIC 9(1)` +
  `T OCCURS 0 TO 3 TIMES DEPENDING ON CNT` + `TAIL PIC X(1)`：`CNT=1`、记录
  `F1 C1 E3` → 5 列 `[1, "A", Null, Null, "T"]`（旧实现 3 列 `[1,"A","T"]`，
  按下标 zip 时 `TAIL` 被读成 `R.T.X(2)`）。回归：
  `src/review15_d2_ordered_redefines_test.mbt`、`src/review16_d2_ordered_odo_columns_test.mbt`。
- zoned decimal：每个字节低 4 位是数字；**最后一个字节的高 4 位是符号**
  （`0xA`/`0xC`/`0xE`/`0xF` 正、`0xB`/`0xD` 负；无符号字段（`PIC 9`）只接受
  A/C/E/F，读到 B/D 报 `unsigned zoned decimal has negative sign`，偏移指向那个
  字节）。
- packed decimal（COMP-3）：每字节两半字节；最后一字节低 4 位是符号。
- 批量解码的残缺数据要区分四种情形（`decode_records`）：
  - `record_length <= 0` → `InvalidRecordLength(record_length, layout.byte_length)`。
    这是**参数非法**，不是数据坏：旧实现借用 `RecordTooShort`，把 `--record-length 0`
    说成 `expected N bytes, got 0`，让调用方去查数据文件。文案是
    `invalid record length 0: the record length must be a positive number of bytes, and this layout needs 4 byte(s) per record`。
  - 非 ODO 布局上 `record_length < layout.byte_length` → `RecordTooShort(layout.byte_length, record_length)`
    （既有判据；提示的是「每条记录至少要布局长度」）。
  - 空缓冲（`total == 0`，且已通过上面两条）→ `RecordTooShort(record_length, 0)`。
    旧实现因 `0 % n == 0` 返回 `Ok([])`，与单条入口 `decode_record(l, b"")` →
    `Err` 相反、也与 CLI 的「空数据文件 exit 1」相反（第十六轮修复）。
  - 数据连一条记录都装不满（`total < record_length`）→ `RecordTooShort(record_length, total)`；
    有完整记录但长度不是整数倍（尾部残留）→ `RecordRemainder(total, record_length, trailing)`，
    消息形如 `data length 5 is not a multiple of record length 4: 1 complete record(s) plus 1 trailing byte(s)`。
    `RecordRemainder` 是对本契约的追加（与 `TokenKind::StringLiteral` 同类），不属于签名变更。
    这些情形含义不同，**不能**都用 `RecordTooShort`（否则一条 4 字节记录会被说成只有 1 字节）。
- **批量入口的空洞载体默认是「只挂空洞字节」（第十六轮）**：`decode_records` 默认
  `whole_record_bytes=false`，每行带 `__tail_hex` / `__filler_hex` 与配套
  `__tail_gap` / `__filler_gap`（布局无静态空洞时一个都不挂），不再复制整条
  `__record_bytes`。两套载体对 `render_jsonl` 与 `encode_record` 等价；需要旧形态
  （例如调用方直接读 `__record_bytes`）时传 `whole_record_bytes=true`。实测
  40004 B 记录 × 5000 行：`decode` 全链路峰值 1360.8 MB → 1159.8 MB（−201 MB =
  5000 × 40004 B），输出 JSONL 的 SHA256 相同。回归：
  `src/review16_d7_gap_carrier_test.mbt`。
- 公开手工布局只有一份边界判据：`decode_record` / `decode_record_strict` /
  `decode_record_ordered` / `encode_record` / `roundtrip_check` 都会先校验
  `RecordLayout` 的跨度不变量（`total_length == byte_length * occurs`、非负
  偏移、元素跨度落在记录内、PIC 写入宽度与槽位一致）。手建布局越界时五条
  入口给同一个 `FieldOutOfBounds`，不会出现"某条入口放行"（2026-11-21 审计）。
- `X` / `A` / `N` 字符类字段的值可以是文本/数值单元格；**编辑型（numeric-edited）
  只接受文本单元格**（编辑后的显示文本，如 `" 123"` / `"123CR"`）：`Int` / `Decimal` /
  `Float` / `Bool` 单元格报 `TextNotEncodable`，消息为 `field '<path>' is
  numeric-edited and accepts only a text cell (the edited display text) ...`（第五轮
  评审）；`Null` 按未赋值写空白。旧实现把 `123` 当普通字符串左对齐写成非法编辑
  图像（`F1 F2 F3 40`）且 `exit 0`。`CellValue::Bytes` 是旁路键（`__record_bytes` /
  `__tail_hex` / `__filler_hex`）的载体，喂给字段会报 `TextNotEncodable`，不会静默
  写成空白。
- `PIC X/A` 的**三条**写出失败都归 `TextNotEncodable`（0.1.13）：cp037 表外字符、
  **宽度越界**（`text length 7 exceeds field width 4`）、decode 会拒收的可打印码点。
  宽度越界此前走 `InvalidNumeric`，于是 CLI 把一个纯文本字段报成
  `invalid numeric at offset 0: text length 7 exceeds field width 4` —— 类别把
  排查方向指到数值路径去（与 0.1.12 拆出 `InvalidNational` 同一个判据）。
  回归：`src/text_field_error_category_test.mbt`。
- COMP 二进制：按字节数用**大端**读取，有符号用补码。**十进制容量按 PIC 声明双向强制**：
  `S9(4) COMP` 的 2 字节容器放得下 32767，但字段声明只有 4 位十进制数，
  所以 decode 与 encode 都会拒绝越界值（报 `InvalidNumeric`，不截断、不静默取值）。
  详见 `docs/implementation.md` 第 9 节。
- COMP-1 / COMP-2：**字节解释方式由 `RecordLayout.float_mode` 决定**，两种互不兼容：
  - `Hfp`（默认）：IBM z/OS 主机十六进制浮点，1 符号位 + 7 位 excess-64 指数（base-16）
    + 24/56 位尾数
  - `Ieee754`：IEEE 754 binary32 / binary64，1 符号位 + 8/11 位 excess-127/1023 指数

  同一个 `1.5` 在 HFP 下是 `41 18 00 00`、在 IEEE 下是 `3F C0 00 00`。
  解码为 `CellValue::Float`。用 `compile_layout_with_float_mode` 或 CLI `--float-mode`
  指定；默认 `Hfp`（有测试锁定），不允许"猜"。
  **含 ODO 的布局在运行期重编译时也保留这个模式**（第十六轮，2026-12-14）：
  `decode` / `encode` / `render_jsonl` 按对象值重编译布局时走
  `compile_layout_with_counts_mode(specs, counts, layout.float_mode)`；旧实现调用
  固定 Hfp 的 `compile_layout_with_counts`，于是含 ODO 的 copybook 上
  `--float-mode ieee` 完全失效（写出 `41 18 00 00`、decode 读回 `0.046875`、
  `verify` 因两侧同错还报 byte-identical）。实测同一 copybook
  `05 N PIC 9(1). / 05 T OCCURS 0 TO 3 DEPENDING ON N. / 10 F1 COMP-1.` +
  `{"R.N":1,"R.T.F1(1)":1.5}`：`--float-mode ieee` → `F1 3F C0 00 00`，
  默认 → `F1 41 18 00 00`。**兼容入口 `compile_layout_with_counts` 仍固定 Hfp**。
  回归：`src/review16_l1_odo_float_mode_test.mbt`。
- `hfp_decode_short` / `hfp_decode_long`：输入短于容器宽度（`<4` / `<8` 字节）时
  返回 `+0.0`，**不再越界读/ trap**（第十六轮）。需要区分「真零」与「输入不全」
  的调用方先查 `bytes.length()`。签名：
  `pub fn hfp_decode_short(BytesView) -> Double` / `hfp_decode_long(BytesView) -> Double`；
  对应的 `hfp_encode_short/long` 仍返回 `Result[Array[Int32], DecodeError]`。
  回归：`src/review16_h1_hfp_short_input_test.mbt`。
- X/A 文本字段：EBCDIC 解码后 `trim_end` 空格（0x40）。
- NATIONAL：UTF-16BE；`PIC N(n)` 容纳 n 个 UTF-16 码元（**不是 n 个字符**），补充平面字符占两个码元。尾部 U+0020 是填充，编码不足部分写 `00 20`。非法代理项报带绝对字节偏移的 `InvalidNational`，不替换字符。**encode 侧同类别同文案**（第十六轮）：`encode_record` 对孤立/错序代理项报 `invalid national text at offset N: … UTF-16BE … surrogate`，不再落进 `InvalidNumeric`；偏移按码元位置 × 2 给出（第二个码元 → offset 2）。回归：`src/review16_h2_national_surrogate_test.mbt`。
  容量按码元数校验：`PIC N(1)` 只有 1 码元容量，存 emoji（U+1F600，代理对 `D8 3D DE 00`）会报 `InvalidNational`（`text exceeds NATIONAL code-unit capacity`）；要存 emoji 必须声明 `PIC N(2)`。锁定测试见 `src/national_capacity_test.mbt`。
  （`InvalidNational` 是 0.1.12 追加的独立类别：NATIONAL 的错都是「码元结构/容量」错，与数值半字节无关，旧实现复用 `InvalidNumeric` 会把排查方向指错。）
  **「奇数字节」触发不可达**（第五轮评审）：`PIC N(n)` 宽度恒为 `digits×2`（偶数），
  宽度守卫先于解码校验；手建 `FieldLayout` 的 slot 与 PIC 不符时先报
  `FieldOutOfBounds`，不会落到 `InvalidNational`。
- P 缩放位（`PIC PP9(3)` / `PIC 9(3)PP`）不占存储：存储宽度按
  `storage_digits`；数值语义折算进 `scale`（前导 P 增大 scale，
  尾随 P 使 scale 为负）。值 = coefficient × 10^(-scale)。
- **绝不静默修正非法数据**，返回 `DecodeError`。

## 5. 编码（往返）`src/encode.mbt`

```moonbit
pub fn encode_record(layout : RecordLayout, values : Map[String, CellValue]) -> Result[Bytes, DecodeError]
pub fn encode_records(layout : RecordLayout, rows : Array[Map[String, CellValue]]) -> Result[Bytes, DecodeError]

/// 往返自检：返回第一个不同字节的偏移（None = 逐字节相同）
pub fn roundtrip_check(layout : RecordLayout, record : BytesView) -> Result[Int32?, DecodeError]
```

要求：`decode → encode` 必须逐字节还原（写往返测试，随机数据 500 条）。

`roundtrip_check(layout, record)` **只比较布局实际覆盖的前 N 字节**
（C13，2026-11-17 审计；第十六轮把 N 改成实际布局长度）：`decode_record`
接受长于布局的输入（真实文件的 RDW/BDW 头与自定义尾部填充，见第 7 节
`--record-length`），所以「超出布局长度的尾部字节不参与往返比较」——调用方
若要连它们一起校验，需先自行切片。此前 `roundtrip_check` 逐字节比到
`record.length()`，然后因「重编码只有布局长」返回 `Some(byte_length)`，被读成
「第一个不同字节在 N」；`cmd_verify` 自己切片绕开了，库级调用方没有。

**ODO 记录的 N 是运行期实际布局长度，不是静态上界（第十六轮）**：`roundtrip_check`
现在用 `RecordLayout::record_length_for_data` 求 cover（与 encode 写出的字节数、
与 CLI `verify` 同源）。实测 `CNT PIC 9(1)` + `T OCCURS 1 TO 4 TIMES DEPENDING ON CNT`
+ `Z PIC 9(4)`（静态 9 字节、`CNT=1` 时实际 6 字节）喂一条 9 字节记录：返回
`Ok(None)`；旧实现返回 `Ok(Some(9))` —— 一个记录里根本不存在的越界偏移。
回归：`src/review16_h3_odo_roundtrip_test.mbt`。

`compile_layout` 将所有叶子 OCCURS 展开为带下标路径、`occurs == 1` 的字段。
记录编解码 API 同时保留对手工构造的 `FieldLayout.occurs > 1` 的兼容支持：
解码生成 `PATH(1)`、`PATH(2)` 等键，编码按相同键逐元素读取。
编码缺失的元素使用默认零/空格；未给第一项下标键时，裸路径和裸名仅作为第一项的后备值，显式下标键优先。
**JSONL 入口也接受这些逐元素键（第十六轮）**：`parse_jsonl_row(s)` 认
`R.A(1)` / `R.A(2)` / `R.A(3)`（旧实现报 `unknown field key 'R.A(1)'`，而它
「建议」的写法正是它自己拒收的），仍认裸路径 `R.A` / 裸名 `A`（只写第一项）；
超出 `occurs` 的下标（`R.A(4)`）照旧报未知键。回归：
`src/review16_j1_occurs_jsonl_test.mbt`。
**导出与旁路也对齐（第五轮评审）**：`render_jsonl` 对手建 `occurs > 1` 按
`PATH(1)…PATH(n)` 逐元素写出，`__nibbles` / `__float_hex` 旁路键同样按 `PATH(i)`
逐元素匹配（第一项仍可裸名）；`render_table` 每元素一列、列头为 `PATH(k)`。
`parse_jsonl_row` 的逐元素键与旁路键因此能与 decode 的键集一致。回归：
`src/review17_occurs_jsonl_bypass_test.mbt`、`src/review17_l4_table_occurs_test.mbt`。
**裸名只服务第一项（第十八轮）**：`__nibbles` / `__float_hex` 的裸名回退现在只在
摊平后下标全为 `(1)` 的元素上尝试，且显式下标键优先；此前首元素给出 `R.F(1)` 后
裸名 `F` 又落到第二元素，exit 0 写出错误字节。回归：`src/review18_codec_jsonl_test.mbt`。

> **`BLANK WHEN ZERO` 的零形态（第五轮评审）**：带符号字段的负零也按 BWZ 写全
> `0x40`（`{"R.A":-0}` 在 `PIC S9(3) BLANK WHEN ZERO` 上 → `40 40 40`，以前是
> `F0 F0 D0`）；decode 读到的非空格零形态（`F0 F0 F0` / `F0 F0 C0` / `F0 F0 D0` /
> `F0 F0 F0 60` 等）仍按 `sign_nibble` 原样写回。回归：
> `src/review17_n5_bwz_signed_zero_test.mbt`。

## 6. 输出格式 `src/output.mbt`

```moonbit
/// JSONL：每行一个 JSON 对象
pub fn render_jsonl(layout : RecordLayout, rows : Array[Map[String, CellValue]]) -> String

/// 定宽文本表格（给人看）
///
/// 列宽按**显示宽度**算（2026-12-13 第十一轮引入，第十二轮补齐）：East Asian
/// Wide/Fullwidth 记 2 列、组合符/零宽记 0、其余 1。控制字符（C0 / DEL / C1，
/// U+0000..U+001F、U+007F..U+009F）先转义成 `\xHH` 再参与宽度计算；组合符
/// 零宽区间含 U+3099/U+309A（第十八轮）。
/// 第十一轮只把**填充**改成了 display_width，列宽本身仍按码点数取 max，
/// 于是 CJK 单元格比列宽还宽、表头与分隔线仍错位；0.1.16 把取 max 也换成
/// display_width（回归：`src/review13_table_width_display_wbtest.mbt`）。
/// **非 BMP 字符按 2 列**（0.1.17）：`PIC N(2)` 里的 U+1F680 占 2 个 UTF-16 码元、
/// 也占 2 列，于是表格逐行终端列数相等（旧实现按「一个码元一列」算，emoji 那一
/// 行比表头少一列）。回归：`src/review14_table_width_wbtest.mbt`。
/// **`Null` 印成 `<null>`**（第十六轮）：空串仍印空白，两者在 encode 侧结论相反
/// （null = 写默认零/空格，空串在数值字段上是「没有值」→ 数据错误）。
pub fn render_table(layout : RecordLayout, rows : Array[Map[String, CellValue]]) -> String

/// 布局报告：字段名 / 偏移 / 长度 / 类型
///
/// TYPE 列宽 = `max(16, 最长 TYPE 串的显示宽度)`（0.1.17）：`S9(10)V9(21) COMP-3`
/// 这类长 TYPE 串不再把 NAME 列挤到不同列上（旧实现固定 16 列宽，超宽时整行右溢，
/// 同一张表里一行 NAME 从第 42 列开始、另一行从第 61 列开始）。TYPE 都短时下限
/// 16 不变，既有输出逐字符不变。回归：`src/review14_layout_test.mbt`。
pub fn render_layout(layout : RecordLayout) -> String
```

> **render 无错误通道：越界字段跳过（第五轮评审）**：手建布局的 `occurs = 0`、越界
> 偏移/跨度或 PIC 写入宽度与槽位不符时，`render_jsonl` 不写该字段的键、
> `render_table` 不生成该列（判据与五条 codec 入口的 `FieldOutOfBounds` 同源）。
> 调用方应以 decode/encode 的 `FieldOutOfBounds` 为准。
>
> **手建 `FieldLayout.occurs > 1` 按元素展开（第五轮评审）**：`render_table` 第 k 列
> 键为 `PATH(k)`、列头带下标、值用 `field_value(elem, row)`；`render_jsonl` 同键集，
> 旁路键逐元素。parser 产物已展开成 `occurs == 1`，输出不变。回归：
> `src/review17_l3_render_bounds_test.mbt`、`src/review17_l4_table_occurs_test.mbt`。

`render_jsonl` 的数值表示：`Int` / `Decimal` / 有限 `Float` 输出 JSON
number（带十进制 repr 原文）。**COMP-1 / COMP-2 的 ±Inf / NaN 不是合法
JSON 字面量**，按 IEEE 754 文本约定输出带引号字符串 `"Infinity"` /
`"-Infinity"` / `"NaN"`；`parse_jsonl_row` 能把这三个串解回
`CellValue::Float`。

**浮点 `-0` 在三处显示面上保真（0.1.18）**：`render_table` / `CellValue::to_display`
/ `Show` 此前把 `-0` 塌成 `0`，而 JSONL 一直是 `-0` —— 同一份数据 `--format jsonl`
与 `--format table` 对同一格给出两种文本，`FloatRaw` 的旁路字节又证明符号位本来
就在。现在三处都印 `-0`。实测（`05 F1 PIC X(1). 05 F2 COMP-1.`，记录
`C1 80 00 00 00`）：

```text
$ copybook decode --copybook fneg.cpy --data fneg.dat
{"R.F1":"A","R.F2":-0}
$ copybook decode --copybook fneg.cpy --data fneg.dat --format table
F1  F2
--  --
A   -0
```

回归：`src/review15_d3_neg_zero_display_test.mbt`。

**表格的 `<null>` 与空串必须分得开（第十六轮，2026-12-14）**：`Null` 与
`Text("")` 在 `to_display` 上都是空串，但同一格在 encode 上结论相反 ——
数值字段的 `null`/缺键写默认零（exit 0），`""` 是「本行没给值」→ 数据错误
（exit 1）。所以 `render_table` 只对 `Null` 印 `<null>`；`CellValue::to_display(Null)`
仍是空串（JSONL 的 `null` 与 `Show` 依赖它）。实测表格两行：

```text
R.N
----------
<null>
（空）
```

回归：`src/review16_d4_null_vs_empty_table_test.mbt`。

**COMP-1 / COMP-2 的 `Text` 单元格在表格与 JSONL 同形（0.1.23 起原样显示）**：
`parse_jsonl_row` 把 JSON number 存成原文 `Text`；`cell_text(pic, v)` 对
`Text` 直接返回原串（不再 `parse_double` 归一化），只有 `Float` / `FloatRaw`
走 `format_json_number`。于是 `PIC X` 上的 `"007"`、COMP-1 上的
`0.00000000000000020848244276918748` 都在表格与 JSONL 中保持原样；JSONL 对
合法 JSON number 文本写 number、对其余文本写 JSON 字符串。实测
`05 A COMP-1.`、记录 `33 F0 5D 28` 仍印 `2.0848244276918748e-16`（decode 给出
`Float`）；而 parse 得到的固定十进制文本原样保留。回归：
`src/review16_d3_comp_text_cell_test.mbt`、`src/review20_test.mbt`。

`render_layout` / `pic_type_name` 的 PIC 数值域（2026-11-21 审计；0.1.16 与数据面
同源）：`digits` / `storage_digits` 非负，且 `Numeric` 的 `|scale|` 不超过
**该类别推导出来的上界** —— `DISPLAY` 与 `Numeric + COMP-3` 31（`ARITH(EXTEND)`）、
其余普通数值 18（`MAX_DECIMAL_SCALE`）、非 `Numeric` 类别（编辑型走
纯文本路径，`pic_type_name` 不展开 scale）不设 scale 上界。手建 `PicClause` 越域时
`pic_type_name` 返回 `<PIC out of range: digits=… scale=… storage=…>`、
`render_layout` 在该行追加 `[PIC: out of supported decimal domain]` 并在
末尾汇总 WARNING（不再按 scale 逐位展开；`scale=2e9` 曾把报告命令跑到
进程崩溃，`Int32::MIN` 曾把尾随 P 静默吞掉）。解析器产出的 PIC 恒在域内。

**编辑型字段的 TYPE 列印源模式串（0.1.18）**：`pic_type_name` 对 `Edited` 不再印
`EDITED(digits)`（`digits` 只是整数位数，`ZZ9` 与 `ZZ9.99-` 都是 3，两个宽度不同
的字段印出同一串），改为回放 `pic_text`，于是 `ZZ9` / `ZZ9.99-` / `9(3)CR` /
`$$,$$9.99` 四者两两不同（`$$,$$9.99` 更不会印成 `EDITED(1)`）。手建的
`PicClause`（没有 `pic_text`）仍回落到 `EDITED(digits)`。实测（`layout`）：

```
OFFSET  LENGTH  OCCURS  TYPE               NAME
     0       3       1  ZZ9 DISPLAY        R.A
     3       7       1  ZZ9.99- DISPLAY    R.B
    10       5       1  9(3)CR DISPLAY     R.C
    15       9       1  $$,$$9.99 DISPLAY  R.D
```

回归：`src/review15_o6_edited_type_test.mbt`。

> **0.1.16 之前这里写死 `|scale| <= 18`**，于是第十二轮把数据面抬到 31 位
> COMP-3 之后，`PIC S9(10)V9(21) COMP-3`（parser 可达、能解码、能编码）在报告
> 里仍被印成 `<PIC out of range>` 并附「decode/encode reject such a layout」——
> 同一份布局两个结论。回归：`src/review13_report_domain_wbtest.mbt`。

### 6.1 同一行再渲染一次：幂等、数值类型、ODO 不编造键

`render_jsonl(layout, [parse_jsonl_row(layout, line)])` 必须与 `line` 相同（0.1.18；
三处都是「`decode` 的输出喂回 `decode` 的入口出不来原样」）：

| 项 | 现在（实测 / 锁定） | 旧行为 |
|---|---|---|
| 旁路键幂等 | 行里已带 `__filler_hex` / `__filler_gap` / `__tail_hex` / `__tail_gap` / `__nibbles` / `__float_hex` 时，再渲染**继续写出**（`render(decode(x))` 与 `render(parse(render(decode(x))))` 逐字节相同，且第二次的输出仍能 `encode_record` 回原记录） | `layout_filler_gap_bytes` 只从 `__record_bytes` 派生字节，而 `parse_jsonl_row` 只还原 `__*_hex`，于是旁路键整块消失；再喂 `encode` 会被 CB-20-3 直接拒绝 |
| 数值类型稳定 | 数值类字段（zoned / COMP / COMP-3 / COMP-5 与 COMP-1/2）经一次 `parse` 再 `render` 仍是 JSON **number**（`{"R.N":123,"R.C":10}`）；字符类与编辑型仍是字符串 | `parse_jsonl_row` 把 `Json::Number` 一律存成 `Text`，`render_jsonl` 按单元格类型决定 JSON 类型，于是无符号 zoned / COMP / COMP-5 变成 `"123"` |
| ODO 重编译失败 | 不编造 `null` 键：布局重编译失败时按记录里**实际存在**的元素渲染（`ARR` 只有 1 个元素就只出 `R.ARR.V(1)`） | 用静态上界布局渲染，写出记录里不存在的 `ARR(2)` / `ARR(3)`（值为 `null`），这一行再喂 `encode` 报 `OCCURS DEPENDING ON object '…' is missing from the row` |
| ODO 富余元素键 | 静态有、运行期不存在的元素键**按原值写出**，把判决留给 `encode` 已有的 surplus 报错（与 `render_table` 仍印该列、`encode_record` 报错一致） | `render_jsonl` 静默删掉富余键：`{"R.CNT":"0","R.T.X(1)":"Q","R.TAIL":"T"}` 渲染成 `{"R.CNT":0,"R.TAIL":"T"}`，把一条会被 `encode` 拒收的行洗成能接受的行 |

回归：`src/review15_o1_jsonl_reexport_test.mbt`、`src/review15_o2_number_reexport_test.mbt`、
`src/review15_o3_odo_reexport_test.mbt`、`src/review16_d5_odo_surplus_render_test.mbt`。

**HFP COMP-2 的条件旁路（0.1.22）**：`__float_hex` 不再只在「尾数低 3 位非零」
时出现。`Double` 可表示的值经最短十进制文本再按 56 位 HFP 精确舍入时仍可能
落到相邻网格点（`01 80 00 00 00 00 00 00` → `…02`），因此 `render_jsonl` 会在
「按将要写出的文本重算字节与真实字节不一致」时补挂 `__float_hex`；能正常
还原的值输出不变。parse→render 对 float 字段的合法 JSON number 原文（含指数）
原样保留，两次导出逐字节相同。回归：`src/review19_test.mbt`。

**`__float_hex` 的值感知要比较零的符号（0.1.22）**：`0` 与 `-0` 数值相等但
字节不同；文本显式改零符号（`-0` ↔ `0`）视为编辑，旧旁路不再覆盖。
回归：`src/jsonl_float_invalid_bypass_test.mbt` 补充的用例。

**旁路键按字段类型门控（0.1.22）**：`render_jsonl` 只给 zoned / COMP-3 写
`__nibbles`、只给 COMP-1/COMP-2 写 `__float_hex`；此前把带 `sign_nibble` 的
`Decimal` 写在 COMP/字符字段上会产出 `parse_jsonl_row` 自己拒绝的行。手建
`occurs>1` 布局的裸名/合成键也按「只服务第一项」与消费侧同源。

**0.1.23 的入口收口**：
- 浮点字段的 Text 只有合法 JSON number 字面量（含指数）才写成 number，其余
  文本（`"inf"`、`"nan"`、`"1_000"`、`".5"` 等）一律写 JSON 字符串，render
  始终是可再解析的合法 JSONL；`render_table` 也直接显示该文本，与 JSONL 同形。
- `render_jsonl` 对无符号 COMP-3/zoned 的负零 Decimal 不再写 sign 11/13
  （encode 会归一为正零），parse 侧可读回。
- `decode_record_strict` 与宽容入口一样在静态空洞布局挂 `__record_bytes`
  （strict 只改变视图失败是否报错），成功解码行可直接 encode_record 往返。
- 当传入的是「最小 count 模板布局」（例如 CLI 对 ODO 声明上界超预算时的数据
  入口），`parse_jsonl_row` / `parse_jsonl_rows` 在解析失败后会按行内 ODO 对象值
  重编译布局并重试，使模板布局可用；正常静态布局的 surplus 键仍先解析成功
  再由 encode 报错。0.1.24 起模板布局的名字/裸名歧义按 `source_specs` 的完整
  声明判定，`render_jsonl` 保留声明域内的富余键（encode 报 surplus），
  `render_table` 对 ODO 取实际列并集；模板解析优先报告 ODO 计数错误而不是
  unknown key。0.1.25 起模板布局在解析前按行内 ODO 对象值重编译，裸路径/裸名
  键映射到第一元素不再丢值；声明域内未物化的键解析入 out（surplus 由 encode
  报错），render_jsonl 在 ODO 重编译失败时也保留这些声明域键。0.1.26 起声明
  下标键必须严格规范（字段路径大小写一致、下标无前导零）；裸路径/裸名的取值
  优先级固定为「完整路径 → 裸路径 → 裸名」（与 field_value 同源），不依赖
  Map 插入顺序。0.1.29 起精确完整路径始终优先：裸路径/裸名候选若本身是任意
  字段的精确路径（如顶层 `A` 与另一 01 的 `B.A` 同名），不会作为该字段的后备
  被再次消费。同一规则贯通 `__nibbles` / `__float_hex` 的裸名回退与模板 ODO
  计数解析；手建 `occurs > 1` 的字段路径按展开后的 `PATH(k)` 计为精确键，裸
  `PATH` 仍仅作为第一项后备。

### 6.2 保留键（`__` 前缀）与解析错误面

**保留键（`__` 前缀）**：JSONL 行里的这些键不是字段，而是字节保真的旁路
信息；`parse_jsonl_row` 还原它们，`encode_record` 消费它们。

**解析入口的错误面是 `DecodeError`**（0.1.10 起；此前是裸 `String`）：

```moonbit
pub fn parse_jsonl_row(layout : RecordLayout, line : String) -> Result[Map[String, CellValue], DecodeError]
pub fn parse_jsonl_rows(layout : RecordLayout, lines : Array[String]) -> Array[Result[Map[String, CellValue], DecodeError]]
```

具体原因包在 `DecodeError::InvalidJson(detail)` 里，`to_display()` 给出
`invalid JSONL row: <detail>`。这样调用方能按类别匹配（`InvalidJson` vs
解码/编码错误），不必和字符串比 `<`；CLI 的 `encode: line N:` 前缀仍在，
两者拼起来就是 `encode: line 3: invalid JSONL row: __nibbles must be an object …`。

**坏 JSON 的底层行列位置会带出来（第十六轮）**：旧实现对 `@json.parse` 的任何
失败都返回同一句 `invalid JSON`，三种完全不同的坏法逐字相同；现在 detail 是
`invalid JSON: <底层 ParseError>`，例如：

```text
$ copybook encode --copybook r.cpy --json bad.jsonl --out out.dat   # {"R.A":"AB" "N":1}
encode: line 1: invalid JSONL row: invalid JSON: Invalid character '"' at line 1, column 12
exit 1
```

合法行与「顶层不是对象」等既有裁决不变（`must be an object` 优先，不被语法错误
顶掉）。回归：`src/review16_j2_invalid_json_position_test.mbt`。

| 键 | 含义 | 何时写出 |
|---|---|---|
| `__nibbles` | 每个 zoned / packed 字段的符号与填充半字节 | 存在半字节信息时 |
| `__float_hex` | COMP-1 / COMP-2 字段的原始字节 | `Double` 存不下尾数（56 位 vs 53 位），或按最短十进制重算会改变 56 位字节时（0.1.22） |
| `__tail_hex` | 尾部空洞（只有重定义视图覆盖、且该视图解不出的字节），小写 hex | 有尾部空洞时（**全 `0x40` 也写**，CB-27） |
| `__tail_gap` | 上段字节的**区间**：`[[6,10]]`（左闭右开） | 与 `__tail_hex` 成对 |
| `__filler_hex` | 中部空洞（FILLER 区 / 叶子间裂缝）字节 | 同上（**全 `0x40` 也写**，CB-27） |
| `__filler_gap` | 中部空洞的区间 | 与 `__filler_hex` 成对 |

> **CB-27（2026-11-29）**：`__tail_hex` / `__filler_hex` 原先对「全 `0x40`」的
> 空洞不写（未赋值工作存储区惯例），但那条规则与本节的「缺键 = 数据缺失 ⇒
> `InvalidBypass`」叠起来，正好把 `decode` 自己的合法输出判成非法输入：
> `decode > out.jsonl && encode --json out.jsonl` 在 FILLER 区填空格的记录上
> `exit 1`（同一份数据 `verify` 却报 byte-identical）。现在空洞字节一律写出，
> 「缺键」才真正只可能来自删键/手写/过滤。

**重复的 JSON 键是解析期拒绝（0.1.18）**。上一版文档把它写成 last-wins（后者
覆盖前者），实际行为已经是硬拒：

```text
$ copybook encode --copybook r.cpy --json dup.jsonl --out out.dat     # {"R.B":1,"R.B":2}
encode: line 1: invalid JSONL row: duplicate key 'R.B' at character 10: the same key already appears at character 2 of this JSON object (a JSONL row must not declare a key twice — the later value would silently replace the earlier one)
exit 1
```

- **嵌套对象同样拒**（`{"R.B":1,"X":{"__a":1,"__a":2}}` → 报 `'__a'` 的两个字符位置）。
- **键按解码后的名字比较**：`{"R.\u0042":1,"R.B":2}` 是同一个键，被判重复
  （旧文档写成「按原文比较、不算重复」，与实际行为相反）。转义拼写同样进入
  判重，消息印解码后的名字。
- **数组里两个对象各写同一键不算重复**：`{"R.B":1,"ARR":[{"k":1},{"k":1}]}` 不会被
  这条判据拦下（它随后按未知字段键报错），重复检测只在同一个 JSON 对象内生效。
- 跨行同名键当然不算重复：每行是独立的 JSON 对象。

**判重实现改成 `@json.parse(reject_duplicate_keys=true)`（第十六轮）**：旧实现
在每次 `parse_jsonl_row` 入口对整行做一遍扫描（所有键 `to_owned()` 再逐个插
`Map`），无重复键的正常行也要付「键数 × 一次分配 + 一次 Map 写」，5000 行 × 20
字段端到端 +29.9%。现在让解析器在本来就要建对象 map 的那一趟里顺手判重，只有
它真的报 `DuplicateKey` 才回头跑带两处位置与解码后键名的诊断扫描。行为不变：
重复键仍拒绝、消息仍带两处位置、转义拼写仍判重、顶层不是对象时不被判重抢先。
回归：`src/review15_r1_jsonl_dup_key_test.mbt`（7 条）、
`src/review16_j3_dup_key_prescreen_test.mbt`（6 条）。

理由与「缺键 = 数据缺失」同族：`core/json` 取后者，于是 `{"R.B":1,"R.B":2}` 会
静默编码成 2，而写这一行的人以为自己表达了 `1` 和 `2` 两件事。

**兼容性（B1，2026-11-12）**：`__tail_gap` / `__filler_gap` 是输出格式的
扩展。旧 JSONL 没有这两个键时，`encode_record` 的行为与扩展前**逐字一致**
（「长度匹配 → 按空洞顺序回填」「当前空洞为零 → 丢弃过时快照」「长度等于
超集 → 按超集绝对位置回填」「其余长度 → `InvalidBypass`」四条分支都不变），
不做任何「猜位置」的静默修补。带几何时按区间做绝对位置映射，已由字段值
覆盖的字节丢弃（编辑优先）；几何与 `__*_hex` 字节数不符、区间越界或落在
主视图区、或只有几何没有字节时，报 `InvalidBypass`。

几何还必须是 **decode 可能的输出**（2026-11-13 审计，三条都只拦「不可能是
decode 输出」的形态）：区间**升序且互不相交**（`complement_gaps` 恒产出
极大不相交区间，重叠会让 `__*_hex` 的字节被错位消费）、`__tail_gap` 必须
**结束在记录末尾**（尾部空洞恒为记录的一个后缀：`[max(写者结束),
byte_length)`），且 `__tail_gap` 必须是**恰好一个区间**（2026-11-15 审计：
多区间带「中洞」的形态逐段都落在超集内，但洞里的字节不在快照中，会被
静默填成 `0x40`；合法编辑只会让空洞从左端收缩，同样产出单区间）。
不满足时报 `InvalidBypass` 而不是把剩下的真实空洞静默填成 `0x40`。
`__filler_gap` 允许多个区间：中部空洞的两端由主视图字段决定，可以停在中部，
且两个 FILLER 天然产出两个区间。几何与字节不能一起截断静态 FILLER / 布局裂缝：
当前空洞中不在任何 REDEFINES 视图内的位置必须由快照覆盖，否则报 `InvalidBypass`；
视图被编辑成 `Null` 后新暴露的位置没有旧字节可恢复，仍按未赋值存储处理。

**尾部几何没有「必须覆盖当前空洞左端」这条判据，是刻意的**（2026-11-17 审计
C7）。尾部空洞的每个位置都必然落在某个非主字段（视图）的跨度内 —— `byte_length`
就是那个视图的末端 —— 所以「几何比当前空洞短」与「某个视图刚被置成 `null`」
在编码器可见的信息里完全同形，两者都只能按上一条处理：被省略的位置写未赋值
存储（`0x40`）。加严会打掉合法的视图编辑形态（`jsonl_gap_geometry_test` 的
shape 2 即此）。静态 FILLER / 布局裂缝那条**有**判据（见上），因为那里的位置
可能根本不在任何视图内。

**空几何 `[]` 是「显式未赋值」，缺键是「数据缺失」（CB-20-3，2026-11-28）**：
这是一个**对外契约扩张**，调用方必须分清两种写法：

| 行里怎么写的 | encode 的行为 | 含义 |
|---|---|---|
| 空洞非空、且 `__tail_hex` / `__filler_hex` / `__record_bytes` 一个都没有、且该段没有字段值覆盖 | `InvalidBypass`（`exit 1`），**不产出文件**；消息点名「几字节空洞**没有字节来源，因此这一行被拒绝**（refused, not patched）」 | **数据缺失**：字节本来存在，但这一行拿不到 |
| `"__tail_gap":[]`（+ `"__tail_hex":""`）或 `"__filler_gap":[]`（+ `"__filler_hex":""`） | 正常编码，那几字节写成未赋值存储 `0x40` | **显式未赋值**：调用方声明「这里确实没有原始字节」 |
| 视图被编辑成有值、把空洞覆盖掉 | 正常编码，字节由字段值生成 | 编辑优先（B1） |

为什么需要区分：`0x40` 是**合法空格**，所以「补 `0x40`」产出的记录在
字节层面看着完全正常，没有任何下游能发现丢了东西——正因如此，缺键时
编码器**不补**，直接拒绝（CB-20-3）。缺键与显式空几何只在**调用方有没有
说清楚**这一点上不同：只有它自己知道这份行是从哪儿来的，所以判定权交给它，
编码器拒绝替它猜。
空数组此前在 `gap_spec_ranges` 里被判 `malformed`（对聚合 API 无害，因为
JSONL 端从不产出空数组），本轮放行，否则「未赋值 `0x40`」没有任何写法能
表达，只能靠「原始字节碰巧也是 `0x40`」蒙混。

**一条方法论教训（写在这里因为它会重演）**：这条缺陷在仓库里活了很久，
因为 4 条既有测试的原始记录**恰好**是 `0x40` 空洞（`C1-C2-40-40-C5-C6`）——
旧实现写出 `0x40`，于是 `assert_eq(encode(...), record)` 恒绿。断言挑对了
内容（往返保真），但**样本落在缺陷的驻点上**，缺陷不改变输出，断言就测
不出缺陷。同一份断言把样本换成 `C1-C2-FF-FF-C5-C6` 立刻红
（`audit/2026-11-28/pivot-OLD.log` 与 `pivot-NEW.log`）。凡是「缺陷的默认
行为恰好等于某个合法值」的场合，测试样本必须同时覆盖「非该值」的形态。

**空串 `""` 在数值 / 浮点字段上是「没有值」（A2，2026-11-12）**：它等价于
`null` 或缺键，**绝不等于 0**。规则如下（`parse_jsonl_row` + `encode_record`
共同保证，`src/empty_string_no_value_test.mbt` 逐条锁定）：

| 字段类别 | `""` 的语义 |
|---|---|
| COMP-1 / COMP-2 | 没有值。有 `__float_hex` 旁路时按旁路写回**原始字节**；没有旁路时是 data error（CLI `exit 1`），消息里带字段路径，**不写 `0x00`** |
| 数值（`PIC 9` / COMP / COMP-3） | 没有值。有覆盖（重定义视图）则用覆盖的字节；否则是带字段路径的 data error（`exit 1`），**不写 0** |
| 文本 `X` / `N` / 数值编辑型 | 合法值：若干空格（`0x40` / `0x0020` 单元）。**行为不变** |

三个配套事实：

- **显式零仍可写**：`0` / `0.0` / `"0"` 写出 +0 的字节，`"-0"` 写出负零
  （HFP 与 IEEE 都是符号位 + 全零尾数）。「不写零」只针对空串，不针对 0。
- **`null` 语义不变**：decode 对解不出的重定义视图写 `null`，encode 继续
  接受 —— 数值字段的 `null` 写未赋值存储的 0、浮点写 +0.0、视图跳过不写。
  `null` 是 decode 自己的输出，`""` 是手写行的「我没给值」，两者在「无值时
  是否报错」上刻意不同。
- **视图跳过**：`""` 落在重定义视图上时跳过写入，该段字节由主视图决定
  （与 `null` 的视图语义一致），不是错误。

**非法单元格不许被旁路键放过（C4，0.1.17）**：`__float_hex` 里的字节声明不会
给同一个字段的非法单元格开后门。三档语义（实测）：

| 行里这个字段的值 | `__float_hex` | 行为 |
|---|---|---|
| `null` / 缺键 / `""` | 有 | 按字节真值物化：`{"R.F1":null,"__float_hex":{"R.F1":"41180000"}}` → `41 18 00 00`，`exit 0` |
| `true`（非数值单元格） | 有或没有 | `encode: invalid numeric at offset 0: expected a numeric value, got a non-numeric cell`，`exit 1`、不产出文件。旧实现会被旁路「救活」：写出旧字节、`exit 0`，`true` 无声消失 |
| 数组 / 对象 | 有 | 更早一层就拒绝：`line 1: invalid JSONL row: field 'R.F1': expected a string/number/null, got an array` |

口径必须与 `__nibbles` 一致 —— 那条分支对同样的 `true` 一直是交给 encode 报错的
（`_ => ()` 不动单元格）。回归：`src/review14_c4_float_hex_invalid_cell_test.mbt`。

**非零浮点字面量塌成 0 一律报错（C1，0.1.17）**：`{"R.F1":1e-400}` 这类字面量在
HFP（最小可表示 `2^-260`）与 IEEE（`COMP-1` 为 binary32、最小非零 `2^-149`；`COMP-2` 为 binary64、最小非零 `2^-1074`）下都舍入成 0。
现在两侧都在编码前拦下、不写输出文件：

```
encode: invalid numeric at offset 0: value is smaller than the smallest IBM HFP magnitude (2^-260): the literal is nonzero but rounds to zero before IBM HFP encoding
```

旧实现 `exit 0` 并写出 `00 00 00 00`：一个非零的数被静默换成 0，往返两条路径
都不会报警（`verify` 比较的是「decode → encode」两侧，而这一行根本没进过 decode）。
回归：`src/review14_c1_float_literal_collapse_test.mbt`。

**超范围指数也不再静默变 0（第十六轮，2026-12-14；两处）**：`{"R.A":1e-4096}`
（`PIC 9(3)V99`）旧实现 `exit 0` 写 `F0 F0 F0 F0 F0`，现在报
`cannot parse '1e-4096' as a decimal number`；`{"R.F1":1e-4096}`（COMP-1 +
`--float-mode ieee`）旧实现写 0，现在报
`value is smaller than the smallest IEEE binary32 magnitude (2^-149): the literal is nonzero but rounds to zero before IEEE encoding`。

```text
$ copybook encode --copybook r.cpy --json exp_dec.jsonl --out out.dat       # {"R.A":1e-4096}
encode: line 1: record 0: invalid numeric at offset 0: cannot parse '1e-4096' as a decimal number   # exit 1
$ copybook encode --copybook r.cpy --json exp_float.jsonl --out out.dat --float-mode ieee
encode: line 1: record 0: invalid numeric at offset 5: value is smaller than the smallest IEEE binary32 magnitude (2^-149): the literal is nonzero but rounds to zero before IEEE encoding   # exit 1
```

**COMP-2 的有限字面量上溢改报 overflows（第五轮评审）**：`{"R.A":1e309}` 是合法十进制
文本、只是超出 binary64 指数域，以前被 `@string.parse_double` 的异常兜成
`cannot parse '1e309' as a float`；现在报 `value overflows COMP-2 (|v| >
1.7976931348623157e308 is not representable in IEEE binary64): the literal is finite
but exceeds the exponent range`。number 与 string 两种输入同结论；`COMP-1` 同理报
`value overflows COMP-1`；真正的语法错误仍报 `cannot parse`。回归：
`src/review17_n3_float_overflow_test.mbt`。

**字符字段（`PIC X`）不经过 Decimal**：`{"R.C":1e-4096}` 保留原文
`1e-4096`（旧实现落成 `0`），`encoded 1 record(s), 19 bytes`、`exit 0`，
decode 回来仍是 `{"R.C":"1e-4096"}`。与 C1 的 HFP 文案同族：非零字面量不得在
编码前被静默换成 0。本条由 CLI 实测锁定（命令见上）；邻近判据的回归：
`src/review10_exponent_decimal_wbtest.mbt`、
`src/review14_c1_float_literal_collapse_test.mbt`。

**>38 位数字字面量的拒收只作用于定点字段（C3，0.1.17）**：字符类（`PIC X(45)` /
`PIC N(n)`）与编辑型走纯文本路径、不经过 `Decimal`，所以 41 位 JSON 数字照原样
落盘：`{"R.X45":<41 位>}` → `encoded 1 record(s), 45 bytes`、`exit 0`。定点数值
字段仍拒绝该行（`decimal coefficient would need 40 digits after scale alignment, at most 38 are
supported`）。旧实现对字符字段也按「`Decimal` 装不下」拒收 —— 那个理由对该字段
不成立。回归：`src/review14_c3_decimal_literal_domain_test.mbt`。

**38 位判定在 scale 对齐之后（第五轮评审）**：多写的尾随零不算超限——
`PIC 9(31) COMP-3` 收 `1.000…0`（原文 1+38 个 0、39 位；对齐后系数只有 1 位），
number 与 string 两种 JSONL 输入结论与文案一致；真正对齐后超过 38 位的系数仍拒收。
回归：`src/review17_n2_decimal_scale_test.mbt`。

`render_layout` 示例输出（**必须长这样，数字是权威答案**）：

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

**行数契约（CB-21-3，2026-11-29 修订；2026-12-10 补 SYNC；2026-12-13 补 ODO 与
inert 空声明）**：

| 布局有空洞？ | 行数 |
|---|---|
| 无 | `2 + 1 + fields.length()`（标题 + 空行 + 表头 + 每个字段一行） |
| 有 | `2 + 1 + fields.length() + 2`（末尾多「空行 + `HOLES:` 行」） |

**SYNC 另计**（2026-12-04 实现 IBM 对齐后新增的输出，此前契约没跟上）：布局里
有 `SYNC`/`SYNCHRONIZED` 项时，再追加「空行 + 一行 `NOTE:`（说明 slack 字节的
来源与归属）」，并在受影响的字段行加 `[SYNC: aligned to <m>]` 标注。所以带 SYNC
且带洞的布局实测是 `2 + 1 + fields + 2 + 2` 行。

**standalone level-77 另计**（0.1.10）：有 level-01 时，77 不属于这条记录，
因此不出现在字段表里；为了让「用户写的声明」不凭空消失，报告再追加
「空行 + 一行 `NOTE:`」列出这些 77 的路径（`RecordLayout::find` 仍可查到它们）。
所以带 77 的布局是 `2 + 1 + fields + 2` 行，叠加 SYNC / HOLES 时再各加 2 行。

**ODO 另计**（0.1.16，第十二轮评审）：布局里有 `OCCURS DEPENDING ON` 项时，
再追加「空行 + 一行 `NOTE:`」说明这些表是按**声明上界**展开的。三类 `NOTE:`
（SYNC / 77 / ODO）各自**至多一条**，同一份布局全中时最多三条 —— 早先版本写的
「`NOTE:` 只出现一次」在三类并存时为假，已按此订正。所以
`fields=7、无洞、无 SYNC、无 77、有 ODO` 的布局实测 **12 行**
（`2+1+7 + 2`），而不是 10 行。

**inert 空声明另计**（0.1.17，第十四轮评审）：组项上写了 `SYNC` / `SYNCHRONIZED`
但组内没有任何基本项受影响时，报告多一行 `WARNING: N group item(s) declare
SYNC/SYNCHRONIZED but no basic item inside them is affected by it …`。它自成一行，
且与 `NOTE:` **可以并存**：`NOTE:` 已经在时它紧跟其后（+1 行），没有 `NOTE:` 时
它同样带一个空行（+2 行）。实测一份 fields=3、1 个空洞、1 个受影响项、1 个 inert
组的布局是 **11 行**：

```
 1  RECORD: R                                        LENGTH: 6 bytes
 2  （空行）
 3  OFFSET  LENGTH  OCCURS  TYPE              NAME
 4       0       1       1  X(1) DISPLAY      R.A
 5       2       2       1  S9(4) COMP        R.B   [SYNC: aligned to 2-byte boundary (slack bytes precede this item)]
 6       4       2       1  X(2) DISPLAY      R.G.C   [SYNC: no effect for this USAGE]
 7  （空行）
 8  NOTE: 1 field(s) declare SYNC/SYNCHRONIZED. …
 9  WARNING: 1 group item(s) declare SYNC/SYNCHRONIZED but no basic item inside them is affected by it … R.G.
10  （空行）
11  HOLES: 1 segment(s), 1 byte(s)
```

对拍方式：`2 + 1 + 3 + 2（NOTE 块）+ 1（WARNING 行）+ 2（HOLE 块）= 11`。旧契约
表只写了「有洞 +2、SYNC +2」，按它算出来是 10 行 —— 差的那一行就是这个 WARNING。
只有 inert 组、没有受影响项的布局实测 **6 行**（`2 + 1 + 1 + 2`，最后 2 行是
「空行 + WARNING」）。

**SYNC 逐行标注的判据是「起点前一字节是否被非视图字段覆盖」（0.1.17）**：被覆盖
才写 `already aligned at offset <n>: no slack bytes needed`，否则写 `slack bytes
precede this item`。这样它和同一份报告的 `HOLES:` 行同源。实测：

```cobol
05  A   PIC X(3).
05  V   REDEFINES A PIC X(4).
05  C   PIC S9(4) COMP SYNC.
```

`C` 在 offset 4（本身就是 2 的倍数），但它前面那一字节（offset 3）只被**视图** `V`
覆盖，所以标注里带的是 `slack bytes precede this item`（完整形态：
`[SYNC: aligned to 2-byte boundary (slack bytes precede this item)]`），报告末尾的
`HOLES: 1 segment(s), 1 byte(s)` 指的正是同一段字节。旧判据只看「偏移是不是 m 的
倍数」，于是说 `already aligned` —— 同一份报告里两处对同一段字节给出相反描述。
组级 `OCCURS` 展开出的各元素用同一判据，不会出现「第一个说
already aligned、第二个说 slack precedes」。回归：`src/review14_layout_test.mbt`
（L1 / L2）。

**`sync_summary.affected_leaves` 按展开后的叶子出现次数计（0.1.17）**：

```cobol
05  P   PIC X(1).
05  T   OCCURS 3 TIMES.
    10  B   PIC S9(4) COMP SYNC.
    10  C   PIC X(1).
```

报告写 `NOTE: 3 field(s) declare SYNC/SYNCHRONIZED.`，与三行逐行标注、
`HOLES: 3 segment(s), 3 byte(s)` 一致（不是 1：旧实现数的是「声明了几处 SYNC」，
组级 `OCCURS` 只算一次）。

**`FILLER` 按祖先前缀的展开倍数计（0.1.18）**：`all_fields` 里 FILLER 永远是一条
声明一条条目（组级摊平只重写 `fields`），所以这一半此前仍按声明数一次：

```cobol
05  T   OCCURS 3 TIMES.
    10  FILLER PIC S9(4) COMP SYNC.
    10  A      PIC X(2).
```

`layout` 实测 `NOTE: 3 field(s) declare SYNC/SYNCHRONIZED.` + `HOLES: 3 segment(s),
9 byte(s)`（旧实现报 1）。两层 `OCCURS 2 × 3` 报 **6**。所以这个数**可以大于表里
可见的 SYNC 标注行数**：FILLER 不进 `fields`，一行标注都没有，但它确实被对齐了
三次。登记契约不变（FILLER 仍不进 `fields`、`all_fields` 里仍是一份条目、
`is_synced` / `!is_group` / `!declares_redefines` / `sync_alignment_boundary > 0`
的判据一个字不动），改的只是**计数**。实测口径与 `HOLES:` 的段数对拍：两者必须
说的是同一批字节。回归：`src/review15_r2_occurs_filler_count_test.mbt`。

**`HOLES:` 是新增的对外输出**（不是「补上一直缺的」）——它回答一个此前
四个子命令都没有回答的问题：「这份布局有几段没有字段承载、只能靠旁路键
保真的字节」。格式固定为

```
HOLES: <段数> segment(s), <字节数> byte(s)
```

无洞时**不追加**（包括不追加空行），所以无洞布局的输出与本轮之前逐字节
相同。这是有意为之：`render_layout` 的样例输出被 `src/output_test.mbt` 与
`docs/DEMO.md` 逐字符锁死，任何无条件追加都会打破那些断言。

判据与 `src/encode.mbt` 的 `filler_gaps` / `primary_tail_gaps` 同源
（`RecordLayout::layout_static_gaps` 只是把两者在 `values = None` 下的结果
并起来），不新起一套区间逻辑。

**`HOLES:` 是上界，不是这一行的实际缺口**（CB-22-4，2026-11-27 补）：

| 谁 | 看什么 | 得到什么 |
|---|---|---|
| `HOLES:` 行 / `layout_static_gaps` | `values = None`，即**每个视图都不解出** | **静态上界**：这份布局最多能有多少字节无字段承载 |
| `gap_carrier_report` / `__tail_gap` / `__filler_gap` | 这一行**实际写了什么** | **实际缺口**：这一行还剩多少字节无归属 |

两者不必相等，也不该相等。实测（`M X(4)` + `V2 REDEFINES M X(6)` + `V3
REDEFINES M X(8)`，记录 8 字节）：

```
layout  : HOLES: 1 segment(s), 4 byte(s)      <- 三视图全不解出时的宽度
decode  : {"R.M":"ABCD","R.V2":"ABCDEF","R.V3":null,
           "__tail_hex":"ffee","__tail_gap":[[6,8]]}   <- 这一行只露 2 字节
```

`V2` 解出来了、写到 6，尾部洞缩成 `[6,8)`。**上界只在「所有视图都解不出」
时取到**；某一行的实际洞是它的子集。读 `HOLES:` 时把它当「这份布局的风险
面积」，不要当「这一行丢了几字节」——后者看该行的 `__*_gap`。回归：
`src/holes_bound_vs_actual_wbtest.mbt`。

`decode` / `encode` / `verify` 在读到同一份布局时，会在 **stderr** 上打
同一条告警（`layout_hole_warning`），说明那几段字节**只活在
`decode → JSONL → encode` 这条旁道里**：一旦离开（手写 JSONL、外部工具
过滤 `__` 键、把值喂给下游），它们会静默变成 `0x40` —— 合法空格，损坏的
记录看着仍然正常。`layout` 子命令**不**重复打到 stderr（报告里已有
`HOLES:` 行，重复会让 `2>&1` 合并后出现两遍）。回归：
`src/layout_hole_warning_test.mbt`、`cmd/copybook/hole_warning_wiring_wbtest.mbt`。

**wasm-gc 后端没有独立 stderr**（2026-12-10 评审实测）：`wasm-gc` 上
`eprintln` 与 stdout 合流，`js` / `wasm` 各自独立。因此在这个后端上，Advisory
（空洞告警、SYNC 提示）的落点由 **`has_stderr || !machine_output`** 决定
（0.1.17 订正措辞：不是「一律丢弃」）。`--record-length` 超长**不再归入可压的
Advisory**（第十六轮）：它丢掉的字节没有承载键，提示被压掉就等于静默改数据：

| 诊断类别 | wasm / js | wasm-gc |
|---|---|---|
| `decode --format jsonl --record-length N`，且 N 大于实际布局、确有字节被丢 | stderr warning，`exit 0` | **直接拒绝输出**：`Fatal`（`exit 2`），不写任何 JSONL 行；消息说明尾部几字节会被静默丢弃、本后端没有 stderr |
| Advisory，且 stdout 是**机读正文**（空洞告警 / SYNC 提示；只有 `decode --format jsonl` 是） | stderr | **被丢弃**（宁可少一行提示，也不把正文变成非 JSON） |
| Advisory，其余命令（`layout` 报告 / `verify` / `encode` / `decode --format table`） | stderr | **落进 stdout**（正文本来就是给人看的报告，丢提示只是少信息） |
| Fatal（`decode: ...` 等错误与 `verify` / `encode` 的结论行） | stderr | **落进 stdout**，且**不受那条闸管辖**（`Fatal` 恒发：丢掉它等于把失败伪装成什么都没发生） |

错误文案（实测，wasm-gc）：

```text
decode: --record-length 8 exceeds the layout length (the trailing 3 byte(s) of each record are outside the copybook and would be silently dropped, and this backend has no stderr for the advisory while writing machine-readable JSONL); refusing to write output (use --record-length equal to the actual record length, or --format table)
# exit 2
```

没有字节会被丢时（N == 实际布局长度）照常输出，`exit 0`。回归：
`cmd/copybook/review16_b1_record_length_gate_wbtest.mbt`。

`machine_output` 的判据是「这条命令行真的会往 stdout 写 jsonl」，不是「出现了
`--json`」（`--json` 是 encode 的**输入**）也不是「出现了 `--format`」（`csv` 不被
任何子命令接受）。后果很具体：`moon run --target wasm-gc cmd/copybook -- decode
... --format jsonl > out.jsonl` 失败时，`out.jsonl` 里会混进一行英文错误句
（`wasm` 上是 0 字节）。机读输出请跑 `wasm` 或 `js`，或先检查退出码再读文件。
实测（`sync_view.cpy`：1 个 SYNC 项 + 1 字节空洞）：`decode --format jsonl`
在 wasm-gc 上只输出那一行 JSONL；`decode --format table` 先输出 `NOTE:` 与
`warning:` 两行、再输出表格；`verify` 同样把 `NOTE:` / `warning:` / 结论行一起
写进 stdout。回归：`cmd/copybook/wasm_gc_stdout_regression_wbtest.mbt`、
`cmd/copybook/wasm_gc_diag_policy_wbtest.mbt`。

## 7. CLI `cmd/copybook/main.mbt`

**ODO 上界超摊平预算时的数据入口（0.1.23）**：静态 `compile_layout` 按声明上界
展开，`OCCURS 0 TO 3000000` 会触发 2,000,000 条摊平上限。`layout` 子命令仍严格
按静态上界（报 flattening limit），但 `decode` / `encode` / `verify` 在静态失败
且错误是 flattening limit 时，用每个 ODO 的最小 count 编译模板布局（对象字段
按规则都在表之前，模板足以读出对象值）；运行期由 `record_length_for_data` /
`decode` / `encode_record` 按记录的实际 count 重编译；`encode` 的 JSONL 解析
在模板布局报 unknown key 时按行内对象值重编译后重试。

```
copybook layout --copybook <file.cpy> [--float-mode hfp|ibm|hex|ieee|ieee754|binary]
copybook decode --copybook <file.cpy> --data <file.dat> [--format jsonl|table] [--record-length N] [--float-mode hfp|ibm|hex|ieee|ieee754|binary]
copybook encode --copybook <file.cpy> --json <file.jsonl> --out <file.dat> [--float-mode hfp|ibm|hex|ieee|ieee754|binary]
copybook verify --copybook <file.cpy> --data <file.dat> [--record-length N] [--float-mode hfp|ibm|hex|ieee|ieee754|binary]   # 往返自检
```

退出码：0 成功，1 数据错误，2 用法错误。

**两个默认值写在 usage 里也写在代码里**（0.1.17 补齐文档）：

- `--float-mode` 的默认值是 **`hfp`**。它接受两种语义、**各三种拼写**，六个
  拼写全部合法且成对等价：`hfp` / `ibm` / `hex` = IBM z/OS 主机十六进制浮点；
  `ieee` / `ieee754` / `binary` = IEEE 754 binary32 / binary64。usage 与报错文案
  由同一张表派生（`cmd/copybook/review14_float_mode_contract_wbtest.mbt` 逐拼写
  对拍），实测 `--help` 里六种拼写并排列出、`--float-mode bogus` 的报错也列全
  六种。
- `decode --format` 的默认值是 **`jsonl`**：不给 `--format` 就是 JSONL，不给
  等价于 `--format jsonl`（实测 `decode --copybook examples/customer.cpy --data
  examples/customer.dat` 首行即 `{"CUSTOMER-RECORD.CUST-ID":1001,…}`）。`table`
  必须显式写。

`copybook --help` 打印上面四行。**帮助词在「键位」上生效**（0.1.17）：`--help` /
`-h` / `help` 出现在**选项键**的位置时，就打印该子命令的用法并 `exit 0`，前后还有
别的选项也一样 —— `copybook layout --copybook r.cpy --help` 打印 `layout` 那一行
（旧实现报 `error: unknown option '--help'`、`exit 2`）。**值位与 `--` 之后仍是
错误**：帮助不能抢先吞掉一个缺值。

| 命令行 | 结果（实测） |
|---|---|
| `copybook --help` | 四行总用法，`exit 0` |
| `copybook layout --copybook r.cpy --help` | 只打印 `layout` 那一行，`exit 0` |
| `copybook layout -h` / `copybook decode help` | 同上（该子命令那一行），`exit 0` |
| `copybook layout --copybook --help` | `error: option --copybook requires a value, but the next token '--help' looks like another option …`，`exit 2` |
| `copybook layout --copybook r.cpy -- --help` | `error: unexpected argument '--help' after '--' (this command takes no positional arguments)`，`exit 2` |
| `copybook frobnicate --help` | `error: unknown subcommand 'frobnicate'` + 四行总用法，`exit 2`（0.1.18：此前报 `error: unknown option '--help'`，把「子命令不存在」诬称为「选项不存在」，排查方向正好反了） |

usage 的选项集合由 `allowed_options` 派生，有回归逐行对拍「usage 写出来的 ==
真正接受的」，不允许再手写漂移（0.1.16：此前 `verify` 的 `--record-length` 被
接受却不在 usage 里）。回归：`cmd/copybook/review14_help_position_wbtest.mbt`、
`cmd/copybook/review13_subcommand_usage_wbtest.mbt`。

**`--out` 不许指向输入文件**（0.1.13，0.1.14 补大小写，0.1.16 补路径同一性，
0.1.17 补 Win32 语法归一）：
`--out` 与 `--json` / `--copybook` 指向同一文件是用法错误（exit 2），一个字节都
不写。旧实现 exit 0 并把那份 JSONL 原地覆盖成定长记录流 —— 它通常是上游唯一的
产物，覆盖后 `decode` 也读不回来。判定是**词法**的：反斜杠、重复分隔符、`./`
前缀、末尾分隔符、**文件名大小写**、**出现在中段的 `.`**，以及**相对路径 vs
绝对路径**都归一到同一路径再比（0.1.16：`--json rows.jsonl --out .\rows.jsonl`
与 `--json rows.jsonl --out D:\…\rows.jsonl` 此前都 exit 0 原地覆盖）。
相对路径会补上当前工作目录，`..` 按分量做纯词法出栈。

**Win32 语法归一（0.1.17）**：Windows 的路径身份不只由字符串决定 —— 尾随空格与
尾随点会被文件系统吃掉、`\\?\` 是「关掉归一」的前缀、`D:name` 是**盘符相对**。三条
都补进了同一个判据（都实测 `exit 2`、一个字节不写、输入文件哈希不变）：

| `--json` | `--out` | 判定 |
|---|---|---|
| `rows.jsonl` | `"rows.jsonl "`（尾随空格） | 同一文件：每个路径分量都 rtrim 尾随空格 |
| `rows.jsonl` | `rows.jsonl.`（尾随点） | 同一文件：尾随点同样是文件系统看不见的尾巴 |
| `rows.jsonl` | `\\?\D:\…\rows.jsonl` | 同一文件：剥掉 `\\?\` / `\\.\` 前缀再归一再比 |
| `rows.jsonl` | `C:rows.jsonl`（当前目录在 `D:`） | **拒绝写**：盘符相对路径且与当前工作目录不同盘，这个名字在这里无法确定 |

`.` / `..` 分量**不**参与 rtrim（否则父目录语义会被抹掉）。回归：
`cmd/copybook/review14_out_path_win32_wbtest.mbt`。

符号链接**仍不**做 realpath 解析（那会让判定依赖文件系统状态，同一个命令行在
不同机器上结论不同）。但 0.1.18 的**内容同一性**判据把「`--out` 是指向 `--json`
的符号链接」这一类补上了：读到的字节与输入逐字节相同就拒写（实测 `exit 2`）。
残余边界只剩「内容不同的别名」—— 那既不是同一份数据，也不构成覆盖输入的风险。
回归：`cmd/copybook/out_path_conflict_wbtest.mbt`、`cmd/copybook/review13_out_path_identity_wbtest.mbt`。

**再补一层「内容同一性」（0.1.18）**：目标已存在、且内容与 `--json` / `--copybook`
**逐字节相同**时同样拒写（`exit 2`、一个字节不写、输入文件哈希不变）。理由是
路径拼写比较有一个能证明的上限：8.3 短名（`ROWS_F~1.JSO`）、硬链接、符号链接
都是**同一个文件的不同名字**，词法归一一个也看不见。实测三条：

```text
$ copybook encode --copybook r.cpy --json rows.jsonl --out ROWS_F~1.JSO
encode: --out '…\ROWS_F~1.JSO' already exists and its content is byte-identical to --json '…\rows.jsonl': that makes it very likely the same file under another name (an 8.3 short name, a hard link, or a symlink), which no comparison of path spellings can detect — refusing to overwrite an input file with the encoded record stream (pass a different --out path)
# exit 2；硬链接、符号链接给出同一条消息
```

代价是**误拦**：一个内容恰好与输入相同的独立文件也会被拦。这条取舍是单向的
（多拦一次只需换个路径，漏拦是丢文件），且消息点名了「换个 `--out` 路径」这一
唯一动作。回归：`cmd/copybook/review15_c1_out_alias_wbtest.mbt`。

`--record-length N` 语义：按 N 字节切分数据文件，每条记录按布局解码
前 `布局长度` 字节；`N > 布局长度` 时每条记录**超出布局的尾部字节被跳过**
（适合自定义尾部填充；RDW/BDW 头仍需先剥离），`encode` 不会还原这些字节——
decode 会在 stderr 打一条 warning 说明每条跳过多少字节，退出码仍为 0。

**这里的「布局长度」是这条记录实际的布局长度，不是静态上界（0.1.18）**：带
`OCCURS DEPENDING ON` 的布局按对象值重编译后可能远短于 `layout` 报告的上界。
实测（`CNT PIC 9(1)` + `T OCCURS 1 TO 4 TIMES DEPENDING ON CNT` + `Z PIC 9(4)`，
静态上界 9、记录里 `CNT=1` 时实际 6 字节，数据是 9 字节/条）：

```text
$ copybook decode --copybook odo9.cpy --data odo9pad.dat --record-length 9
{"R.CNT":1,"R.T.X(1)":"A","R.Z":0}
warning: --record-length 9 exceeds the layout length 6; the trailing 3 byte(s) of each record are outside the copybook and are skipped on decode (they are NOT restored by encode)   # exit 0
$ copybook verify --copybook odo9.cpy --data odo9pad.dat --record-length 9
verify: 1 record(s) OK, first 6 byte(s) of each record roundtrip byte-identical; the trailing 3 byte(s) per record are outside the copybook and are NOT part of the roundtrip   # exit 0
```

旧实现按静态上界 9 算，于是 decode 一个字都不警告（那 3 字节看起来在布局内），
`verify` 反而报越界的 `byte mismatch at offset 9` —— 同一份数据两条命令互相矛盾。
回归：`cmd/copybook/review15_c2_odo_record_length_wbtest.mbt`。
**混合 ODO 长度（第十八轮）**：同一文件各条记录的实际布局长度不同时，结论句报告
覆盖区间：`first A to B byte(s) … trailing C to D byte(s)`，不再用最小覆盖长度
声称每条固定的尾部字节都在 copybook 之外。回归：`cmd/copybook/review18_cli_wbtest.mbt`。

**`--record-length` 是权威，不给才自动推导**（2026-12-10 评审）：
- 不给时，非 ODO 布局取 `layout.byte_length`；带 `OCCURS DEPENDING ON` 的
  布局取**首条记录按对象值重编译后的实际长度**（`RecordLayout::record_length_for_data`）。
  同一文件里各记录 count 不同时请显式给 N —— 本工具没有 RDW，一条记录多长
  本来就只能由调用方声明。
- 给了就按 N 切，绝不再用记录内容覆盖它。旧实现分不出「没给」与「给的正好等于
  静态上界」，于是 `decode --record-length 9` 被悄悄按 6 切（exit 0），而同一
  份数据的 `verify --record-length 9` 报 byte mismatch（exit 1）——两个子命令
  对同一条命令给出相反结论。
- `N < 布局长度` 是用法错误（exit 2）**只对非 ODO 布局成立**：ODO 的合法记录
  本来就可能短于静态上界，所以 ODO 上 N 小于上界不算用法错误；N 与数据对不上
  时按数据错误 exit 1 报（`RecordRemainder`）。

`encode` **只产出定长记录流**（2026-12-10 评审）：`OCCURS DEPENDING ON` 让每条
记录的字节数由行里的对象值决定，`encode` 逐行重编译布局；一旦两张行算出的长度
不同，`encode_records` 返回 `DecodeError::VariableRecordLength(row, first_length,
this_length)`、CLI exit 1、**不写输出文件**。此前它照拼不误：两行 `CNT=2` /
`CNT=3` 写出 6 + 7 = 13 字节、报 `encoded 2 record(s), 13 bytes`、exit 0，而
同一份文件 `decode` / `verify` 都读不回（RDW/BDW 未实现，见第 7 节末尾的路线图）。

空数据文件对 decode / verify 都 exit 1（"data file ... is empty"），
不是「成功处理了 0 条记录」。

**encode 第二阶段的错误带行号与记录号（第十六轮，2026-12-14）**：解析阶段
（`parse_jsonl_row`）的错误本来是 `encode: line N: …`，但编码阶段只拿到批量
入口的一个 `Err`，于是旧文案是 `encode: invalid numeric at offset 0: value 9999
has 4 digits, field holds 3` —— 一万行里找不到哪行。现在逐行 encode 时补上
`line {源行号}: record {0 起下标}`：

```text
$ copybook encode --copybook r.cpy --json rows.jsonl --out out.dat
# rows.jsonl 第 2 行 {"R.A":9999}
encode: line 2: record 1: invalid numeric at offset 0: value 9999 has 4 digits, field holds 3
# exit 1
```

回归：CLI 实测（命令与输出见上）；行号前缀与 `parse_jsonl_row` 的
`encode: line N:` 同源，N 是源文件行号（空行也占位），`record` 是 0 起下标。

**文件级错误不再被记录级错误替换（0.1.18）**：`--record-length 5` 而数据是
18 字节时，`decode` 与 `verify` 现在报同一句话：

```text
$ copybook decode --copybook len5.cpy --data d18.dat --record-length 5
decode: data length 18 is not a multiple of record length 5: 3 complete record(s) plus 3 trailing byte(s)   # exit 1
$ copybook verify --copybook len5.cpy --data d18.dat --record-length 5
verify: data length 18 is not a multiple of record length 5   # exit 1
```

旧实现里 `decode` 会先切出前 15 字节、再去解码那 3 条完整记录，于是真正的
原因（文件长度不是整数倍）被一条记录级错误盖住 —— 同一份数据两条命令指向
两个不同的排查方向。现在 `decode` 先把 `RecordRemainder` 这一级（文件级）报
出来，两段文案本来就来自同一处，decode 只是把后半句也印出来。回归：
`cmd/copybook/review15_c3_decode_filelevel_wbtest.mbt`。

## 8. 测试要求

至少覆盖：
- EBCDIC 全 256 往返
- 每种 PIC/USAGE 组合的字节数（表驱动）
- zoned/packed 正负数解码
- OCCURS 展开
- REDEFINES
- 记录过短报错
- 随机数据 create→decode→encode→compare（属性测试）


