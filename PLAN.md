# 项目计划书 — copybook：MoonBit 的 COBOL copybook 编解码器

> 仓库：<https://github.com/NekoYume517/copybook>
> 赛事：MoonBit Hackathon 2026
> 状态：已交付（`moon check` 0 错误 · 1564 测试全绿 · 本地四门全绿 · wasm 构建通过）

---

## 1. 背景与动机

主机（mainframe）系统至今承载着银行核心账务、保险保单、航空订座与政府批处理。这些系统的数据交换格式是 **COBOL copybook**：用 `PIC` 子句描述定长记录的字节布局，用 EBCDIC 编码、zoned decimal / COMP-3 存数。只要主机还在，这些数据就要被导出、转换、喂进现代系统。

MoonBit 生态里没有任何处理这个格式的工具（以 mooncakes 注册表检索为证，关键词 `copybook / ebcdic / comp-3 / cobol` 零命中）。现实中的替代方案要么是商业 ETL（IBM InfoSphere、Syncsort，昂贵且不开放），要么是每个工程师手写的 `struct.unpack` 脚本——后者在四个地方**反复出错**：

1. zoned decimal 的末字节符号覆盖（`F1 F2 D3` 是 -123）
2. COMP-3 的半字节对齐与填充（`ceil((n+1)/2)` 字节，偶数位补 0）
3. `OCCURS` 展开（布局层算对总长、数据面漏掉第 2..n 份）
4. `REDEFINES` 联合体（同一段字节的两种读法，不能累加长度）

## 2. 目标

**做**：一份 copybook → 一套字节布局 → 双向编解码（EBCDIC 记录 ↔ JSONL/表格），带字节级布局报告与逐字节往返自检。

**不做**（范围控制，防止做成半成品 ETL）：

- 不做完整 COBOL 语言（只覆盖数据描述项：PIC / USAGE / OCCURS / REDEFINES / SIGN / VALUE / 88 / 66）
- 不做多记录型态文件（多个 `01` 按 IBM 隐式重定义共享同一存储起点，长度取 max；README 已声明）
- 不做字符集转换（EBCDIC ↔ Unicode 单向映射 cp037，足够 US/Canada 数据）

## 3. 技术方案

五层单向依赖，每层可独立测试：

```
lexer → parser → layout → decode/encode → output
                                  ↘ verify（往返自检）
```

三个决定成败的设计决策：

**布局层是唯一的摊平权威。** `OCCURS`（组级与叶子级）在 `compile_field` 构造期展开成带下标的独立叶子（`PATH(1)..PATH(n)`）。第一版在 decode 运行时展开叶子级，导致 decode 写 `R.A(1)` 而 render 查 `R.A`、输出 `{"R.A":null}`——两套展开机制两套键空间。修复后数据面四条路径（decode/render/jsonl/encode）只见过摊平后条目，一致性靠构造保证而不是靠约定。

**数值永远携带 (coefficient, scale)。** JSON 没有定点类型，`5.00` 序列化成 `5`，读回来 scale=0。如果编码器直接采用，scale=2 的字段会把 500 分写成 5 分——静默 100 倍损坏。所有数值输入（Decimal/Int/Text）统一过 `align_scale` 对齐到 PIC 声明的 scale；放不下就报错，绝不截断。**系数本身是任意精度十进制**（窄 `Int64` / 宽十进制数字串，表示上限 38 位）：`PIC S9(31) COMP-3` 的 20..31 位合法值因此可以精确解出并逐字节写回，不会在 9.2e18 处被实现限制挡下（`src/wide_decimal_test.mbt`）。

**错误带绝对偏移。** `InvalidNumeric(offset, ...)` 指到记录内的字节位置，不是"第几条记录第几个字段"。二进制数据没有行号，偏移是唯一能定位的坐标。

## 4. 实施里程碑

| 阶段 | 内容 | 验收标准 |
|---|---|---|
| M1 词法与语法 | 固定列 + 自由格式 tokenizer，PIC 语义解析 | cp037 全 256 项往返；三份真实 copybook 解析通过 |
| M2 布局计算 | 偏移/长度/摊平，REDEFINES 单游标 | 布局字节数与 Python 独立实现一致（54/103/29） |
| M3 编解码 | zoned / packed / COMP / COMP-1/2 / 编辑型 | 500 条随机记录字节级往返；JSONL 路径往返 |
| M4 CLI 与自检 | layout/decode/encode/verify，退出码 0/1/2 | README 每条命令实测；示例数据可审计 |

里程碑之间发生的真实返工（都值得记录）：M2 的 REDEFINES 父组求和算出 35（应 29）；M3 的 JSON scale 对齐缺失造成 100 倍损坏；M4 发现 `verify` 的内存往返掩盖了文本往返的缺陷——由此衍生出 `json_roundtrip_test.mbt` 专项。

## 5. 质量保障

- **1564 个测试**（当前）。2026-12-17 第三十六轮（评审 + VALUE/SYNC 语法）：新增 `src/review36_value_and_sync_syntax_test.mbt` 5 条，修复 VALUE 字面量与 PIC 容量不一致（数值整数位/有效小数位、字符数、N 码元）、重复 SYNC 静默覆盖。2026-12-17 第三十五轮（评审 + 数据描述语法约束）：新增 `src/review35_data_description_syntax_test.mbt` 6 条，修复 REDEFINES 子句位置/相邻性/被重定义项含 OCCURS/子树含 VALUE、JUSTIFIED LEFT 非 IBM 语法、EXTERNAL/GLOBAL 仅 level-01。2026-12-16 第三十四轮（评审 + 语义修正 + 遗留清理）：新增
  `src/review34_cobol_semantics_test.mbt` 6 条，并改写既有用例中约 50 处非法
  `PIC ... COMP-1/2` 写法。修复：COMP-1/2 基本项不得带 PIC（解析期拒绝，手建
  `PicClause` 也在布局层拒绝）；`SIGN` 子句在 COMP 族上不再「照收后忽略」（IBM 只允许
  PIC 含 S 的 DISPLAY/NATIONAL 数值基本项，解析期拒绝），组级 SIGN 无可作用叶子也拒绝；
  组级 COMP-1/2 继承不再把组项当浮动基本项；
  无 PIC 叶子继承 COMP/COMP-3 不再被静默当零宽度空组；纯 77 copybook 的多个
  独立项按声明顺序分配（不再重叠）。删除内部遗留脚本 `scripts/commit-with-date.ps1`。
  2026-12-15 第三十二轮（评审 + 遗留清理）：新增 `src/review32_test.mbt` 6 条 + `cmd/copybook/review32_verify_odo_wbtest.mbt` 3 条 + 第三轮反打补 1 条（V99PP parse/layout 自洽），覆盖 numeric-edited 的 `0`（零插入字符，非数字位）与 `P`（缩放位，折算 scale）口径修正、`gap_bytes_through_spec` 载体长度校验、`__tail_gap`/`__filler_gap` 升序校验、verify 变长 ODO 逐条切分；删除误置于本仓的 `CONTRACT-FIX.md`（内容属 recall/lincheck 兄弟仓）。2026-12-15 标准兼容收口（0.1.35，回应报名初审）：新增 `src/standard_compat_test.mbt` 5 条，覆盖 ARITH(EXTEND) DISPLAY 19/31 位往返、`S9(10)V9(21)` scale、32 位与 COMP 19 位拒绝、OCCURS `INDEXED BY` / `ASCENDING|DESCENDING KEY` 解析与布局不变、畸形子句拒绝；同步 [STANDARD.md](STANDARD.md) 与 README/SCOPE/API。2026-12-15 第三十一轮（第十九轮评审）补 1 条（`src/review31_test.mbt`）：多叶 OCCURS 组 occurrence-major 表格列序。2026-12-15 第三十轮（第十八轮评审）补 2 条（`src/review30_test.mbt`）：带下标 PATH 的手建 occurs>1 首列显式优先、模板 ODO 表格列序。2026-12-15 第二十九轮（第十七轮评审）补 1 条（`src/review29_test.mbt`）：render_table 手建 occurs>1 别名不泄露。2026-12-15 第二十八轮（第十六轮评审）补 3 条（`src/review28_test.mbt`）：手建 occurs>1 裸名旁路、跨字段裸名不泄露、裸路径 JSONL 首元素。2026-12-15 第二十七轮（第十五轮评审）补 4 条（`src/review27_test.mbt`）：手建 occurs>1 JSONL 裸路径首元素、`__nibbles`/`__float_hex` 精确路径优先、模板 ODO 计数精确路径优先。2026-12-15 第二十六轮（第十四轮评审）补 2 条（`src/review26_test.mbt`）：顶层路径键与另一字段裸名重合只写精确字段、嵌套 OCCURS 错误提示示例可解析。2026-12-15 第二十五轮（第十三轮评审）补 2 条（`src/review25_test.mbt`）：ODO count=0 裸别名 encode 报错、count=1 裸别名正确编码。2026-12-15 第二十四轮（第十二轮评审）补 2 条（`src/review24_test.mbt`）：模板表格别名富余与显式下标优先级、普通布局裸名仍可用。2026-12-15 第二十三轮（第十一轮评审）补 4 条（`src/review23_test.mbt`）：非规范大小写/前导零下标键拒绝与大小写别名碰撞、模板/静态 ODO 对象大小写一致、FILLER-only ODO 模板计数校验、render_jsonl 别名优先级确定性。2026-12-15 第二十二轮（第十轮评审）补 5 条（`src/review22_test.mbt`）：模板裸路径/裸名 ODO 键保真、模板 surplus parse、模板重编译失败 render、HFP 等价拼写原字节、缺 ODO 对象错误。2026-12-15 第二十一轮（第九轮评审）补 13 条（`src/review21_test.mbt` 11 + `cmd/copybook/review21_cli_wbtest.mbt` 2）：长十进制尾随零精确 HFP、一致精确文本 render 保留、无符号非零负号半字节、IEEE Text NaN canonical、模板表格 ODO 列、模板富余键导出/拒绝、模板 ODO 计数错误面、模板裸名歧义、count0 重复字段校验、自由格式 88 行误判定长、DEPENDING ON 限定 FILLER、CLI table/用法换行。2026-12-15 第二十轮（第八轮评审）补 11 条（`src/review20_test.mbt` 10 + `cmd/copybook/review20_cli_wbtest.mbt` 1）：HFP COMP-2 精确文本编辑优先、非法浮点文本 render 合法 JSON、表格/JSONL 同形、无符号负零旁路、strict 载体、嵌套表区间、ODO count=1 O(k²) 与 count=0 短路、自由格式 6 位数字误判、DEPENDING ON FILLER、CLI big-ODO 模板。2026-12-15 第十九轮（第七轮评审）补 15 条（`src/review19_test.mbt`）：HFP COMP-2 条件 `__float_hex` 与精确文本保留、`__float_hex` ±0 编辑、无符号 COMP-3 负零、canonical NaN、ODO 实际 count 预算与表区间相交、FILLER 增量预算、同名 01、REDEFINES 同父判据回归、固定格式 D、分隔符 `,`/`;`、编辑型 digit-position、自由格式数字误判、render 旁路门控、合成键对账、保留键转义。2026-12-15 第十八轮（第六轮评审）补 19 条（`src/review18_*.mbt` 与 `cmd/copybook/review18_cli_wbtest.mbt`）：IEEE32/HFP short/long 的十进制一次精确舍入（BigInt）、浮点文本语法收紧、JSONL 非有限字符串仅浮点字段、numeric-edited `Infinity` 往返、旁路裸名仅第一项、错误消息控制字符转义、verify 混合 ODO 覆盖区间、表格 C1 转义与组合符宽度、ODO 目标类型/自身约束、REDEFINES 层号、SYNC 组 count=1 尾部 slack、FILLER 摊平预算、手建 PIC 自洽、裸 SIGN / `.5` VALUE / 自由格式数字字面量 / 88 未知 token 的解析修复。2026-12-14 第十七轮（第五轮评审的文档收口）补 29 条（`src/review17_*.mbt`）：Decimal → COMP-1/2 正确舍入、38 位上限改到 scale 对齐之后判、COMP-2 有限字面量上溢文案、编辑型只收文本单元格、BWZ 负零、非字符项拒绝 JUSTIFIED LEFT、手建组级 SYNC 继承、过期索引线性兜底、render 跳过越界字段、手建 `occurs>1` 的表格列与 JSONL 旁路键、`parse_pic_clause` 大小写不敏感。2026-12-14 第十六轮（第四轮评审的文档收口）补 85 条（`src/review16_*.mbt` 与 `cmd/copybook/review16_b1_record_length_gate_wbtest.mbt`）：`compile_layout_with_counts(_mode)` / `LayoutIndex` / `DecodeError::InvalidRecordLength` 与 `decode_records(..., whole_record_bytes?)` 的公开契约；ODO 重编译保留 `float_mode`、多个 `01` 登记为视图、手建 `PicClause` 自洽判据、`find` 预存索引；`decode_record_ordered` 静态列数、`roundtrip_check` 的实际 cover、`decode_records` 空数据/非正记录长度、`hfp_decode_*` 短输入、NATIONAL encode 侧类别；表格 `<null>`、COMP-1/2 的 `Text` 与 JSONL 同形、ODO 富余键、手建 `occurs>1` 的 `PATH(i)` 键、坏 JSON 位置、重复键预筛、超范围指数、encode 行号、wasm-gc 的 `--record-length` 丢字节闸。2026-12-13 第十五轮（深水第二轮）补 137 条（`src/review15_*.mbt` 与 `cmd/copybook/review15_*.mbt`，按 `test "` 块计）：解析期新拒绝（`SIGN` 子句语法收窄到 `SIGN [IS] {LEADING|TRAILING} [SEPARATE [CHARACTER]]`、编辑型上写任何 `SIGN`、`88`/`66` 条目缺句点且点名级别号、`88` 缺 `VALUE`、组项上的 `VALUE`、编辑型 PIC 的位置判据 `P`/数字位/逗号/浮动符号）、限定名（`REDEFINES R.G.A`、`DEPENDING ON R.G.CNT`、`RENAMES`）、`DEPENDING ON` 的目标必须唯一解析且不可变址（祖先不得含 `OCCURS n>1`、声明序不得在含 ODO 的项之后）；数据面（`decode_record_ordered` 与 `decode_record` 同语义、浮点 `-0` 在 `render_table` / `to_display` / `Show` 上保真、`RecordLayout::find` 的查询域写成四步规则、`FieldSpec.occurs_depending_on` 与 `ConditionName.parent` 存唯一绝对路径、`SyncSummary.inserted_slack` 与 `layout_sync_warning_for`）；JSONL 与报告（重复键解析期拒绝、`render_jsonl` 对同一行幂等、数值类字段经一次 parse 再 render 仍是 JSON number、ODO 重编译失败时不编造 `null` 键、编辑型 TYPE 列回放源模式串、组级 `OCCURS` 里 FILLER 的 SYNC 计数按祖先前缀的展开倍数）；CLI（`--out` 补内容同一性判据、ODO 上 `--record-length` 的警告与 verify 覆盖区间改用实际布局长度、`decode` 不再用记录级错误替换文件级错误、未知子命令带 `--help` 报 `unknown subcommand`）。2026-12-13 第十四轮评审补 91 条（`src/review14_*.mbt` 与 `cmd/copybook/review14_*.mbt`，按 `test "` 块计）：解析期新拒绝（重复 `JUSTIFIED` / `BLANK WHEN ZERO`、残缺 `BLANK`、编辑型配数值 `USAGE`、字符类 PIC 里的 `S`/`V`/`P`、`DEPENDING ON` 目标名不存在、自由格式行首负数 `VALUE`）、非零浮点字面量塌成 0 的报错、无符号字段的符号半字节 B(11)、>38 位字面量的作用面收到定点字段、`__float_hex` 旁非法单元格、SYNC 逐行标注与 `affected_leaves` 的口径、TYPE 列宽与非 BMP 宽字符排版、`--out` 的 Win32 路径归一、`--help` 的键位、`--float-mode` 的六种拼写；同一轮改写 `src/decimal_float_scale_test.mbt` 的极端 scale 用例（10^-309 落成真 denormal、超出 binary64 值域报错）。2026-12-13 第十二轮评审补 57 条：`VALUE` 的 10..18 位整数字面量（`src/review13_value_long_integer_wbtest.mbt` 6 条）、`OCCURS ... DEPENDING ON` 缺目标名的解析拒绝（`src/review13_odo_missing_target_wbtest.mbt` 2 条）、定长兜底扩展（序号区右对齐/5 位、列 7 `/`，`src/review13_fixed_format_fallback_wbtest.mbt` 5 条）、字符项 `BLANK WHEN ZERO` 拒绝（`src/review13_blank_when_zero_char_wbtest.mbt` 3 条）、`CR`/`DB` 形态校验（`src/review13_edited_cr_db_wbtest.mbt` 3 条）、ODO 空洞几何与越界守卫（`src/review13_encode_odo_geometry_wbtest.mbt` 3 条）、视图浮点旁路（`src/review13_float_view_null_wbtest.mbt` 1 条）、十进制字面量 38 位域（`src/review13_decimal_literal_digits_wbtest.mbt` 1 条）、ODO 多余元素键（`src/review13_odo_surplus_element_wbtest.mbt` 1 条）、PIC scale 域（`src/review13_pic_scale_domain_wbtest.mbt` 2 条）、报告面 scale 域（`src/review13_report_domain_wbtest.mbt` 3 条）、表格列宽取 max（`src/review13_table_width_display_wbtest.mbt` 3 条）、SYNC 汇总与 already-aligned 文案（`src/review13_sync_redefines_affected_wbtest.mbt` 5 条）、组级 SYNC 空声明文案（`src/review13_sync_group_wording_wbtest.mbt` 3 条）、裸 `COMP-1`/`COMP-2` 的 TYPE 名（`src/review13_comp_float_type_wbtest.mbt` 3 条）、`--out` 路径同一性（`cmd/copybook/review13_out_path_identity_wbtest.mbt` 7 条）、usage 与选项白名单同源（`cmd/copybook/review13_subcommand_usage_wbtest.mbt` 6 条）。2026-12-13 第十一轮评审（§2.7 三条记录项）补 14 条：SYNC 标注与实测 offset 一致（`src/review11_sync_annotation_wbtest.mbt` 5 条）、无序号定长的格式兜底（`src/review11_fixed_format_fallback_wbtest.mbt` 5 条）、表格显示宽度（`src/review11_table_width_wbtest.mbt` 4 条）。2026-12-12 第十轮评审补 29 条：无符号小数 `VALUE` 的词法（`src/review10_value_decimal_wbtest.mbt` 5 条）、`PIC IS` / `PICTURE IS` 与 PIC 模式串大小写（`src/review10_pic_is_wbtest.mbt` 3 条）、定长格式 PIC 报错列号（`src/review10_fixed_pic_col_wbtest.mbt` 3 条）、JSONL 指数记法的无损展开（`src/review10_exponent_decimal_wbtest.mbt` 3 条）、IEEE 浮点越界（`src/review10_ieee_overflow_test.mbt` 4 条）、表格单元格控制字符与列宽（`src/review10_table_cell_wbtest.mbt` 4 条）、`CellValue` 的 `Show`（`src/review10_show_test.mbt` 2 条）、CLI 侧的记录号与尾部换行（`cmd/copybook/review10_cli_wbtest.mbt` 4 条），并改写 `cmd/copybook/out_path_conflict_wbtest.mbt` 里那条把「大小写不归一」锁成契约的断言。2026-12-12 第九轮评审补 12 条：文本字段错误类别（`TextNotEncodable` 替代 `InvalidNumeric`，`src/text_field_error_category_test.mbt` 3 条）、ODO 计数越界的报错偏移（`src/odo_count_error_offset_test.mbt` 3 条）、`layout` 长记录名标题行不粘连（`src/layout_header_long_name_test.mbt` 2 条）、`encode --out` 撞输入文件的判定（`cmd/copybook/out_path_conflict_wbtest.mbt` 4 条）；同时改写 `src/encode_test.mbt` 里那条把错误类别锁死的断言。2026-12-11 复审修订补 8 条（`src/wide_decimal_test.mbt`）：31 位 `COMP-3` 正负值精确解出、JSONL 路径逐字节往返、19 位窄/宽边界、31 位带小数、scale 对齐填入宽系数、32 位拒绝不截断、19 位进 18 位 zoned 拒绝、`COMP-5` 8 字节有符号/无符号满量程；同时把 `manual_numeric_overflow_test.mbt`（19 位手工布局：拒绝 → 精确解出）、`packed_standard_test.mbt`（31 位超 `Int64`：拒绝 → 精确解出）、`comp5_range_test.mbt`（8 字节无符号上半段：拒绝 → 满量程）改写为新契约。历史演进从 728 个测试开始（2026-11-22 第十五轮日常维护补 1 条：词法层超长数字的报错带真实行列（P3，`parse_digits` 曾硬写 `0:0`）；2026-11-21 第十四轮日常维护补 41 条：JUSTIFIED RIGHT 的尾随填充保真与 NATIONAL 右对齐入口（P2 ×2）、报告面 PIC scale 域守卫与 decode_record_ordered 共享布局边界（P2 ×2）、字符字段拒收 Bytes 单元格（P3）、CLI 值位不吞选项（P3）、编辑型 CR/DB 宽度与浮点 repr 形态锁；2026-11-20 日常维护 660 → 686（+11 前序 + 15 本条：Decimal scale 边界、非法 float 文本旁路、SEPARATE LEADING 偏移、手工 PIC 槽位双向域、OCCURS 跨度不变量、gap offset 累加、PIC 宽度分配）；2026-11-17-b 第十三轮对抗审计补 21 条：手工布局「PIC 写入宽度 > byte_length」的 encode 越界守卫（P1，pic_write_width）、组级 OCCURS 下嵌套 REDEFINES 豁免区间按元素复制（P2，合法 copybook 不再被误拒）、
render_table 改用唯一取值函数 field_value（P3，C4 的第五份拷贝）、zoned 无符号负号报错指向真正带符号的字节（P3）、COMP-5 满量程语义的已声明限制锁定；2026-11-17 第十二轮对抗审计补 48 条：手工布局 encode 区间守卫与空洞回填越界（C1/C8）、COMP 族 SIGN SEPARATE 不再翻符号性（C2）、四条读值路径统一裸路径/裸名取值（C4）、未知 `__` 保留键白名单（C3）、encode 拒收不可打印 EBCDIC（C5）、裸名多命中报歧义（C9）、`__record_bytes` 键仲裁与长度守卫（C10）、`__tail_gap` 左端截断的已声明语义锁定（C7）、两条几何旁路并存的锁覆盖（C6）、PIC scale 合理域（C11）、全 FILLER 表格输出（C12）、`roundtrip_check` 只比布局覆盖前缀（C13）；2026-11-16 第十一轮对抗审计补 10 条：手工 OCCURS 重定义视图逐元素空洞镜像、`__float_hex` 整键类型、静态 FILLER 几何完整性、手工布局切片整数回绕、zoned/packed Int64 累加溢出；2026-11-15 第十轮对抗审计补 18 条：尾部空洞几何的单后缀判据（多区间中洞不再静默填 0x40）、数值重定义视图空串的空洞判定镜像 A2、`__nibbles` sign=13 域按字段符号性收敛、OCCURS on 01/77 解析期拒绝；2026-11-13 第九轮对抗审计补 20 条：组级 SYNC 下传、__nibbles 落在 null 视图上不再覆盖主视图、空洞几何的规范形态判据、字符项 SIGN 在解析期拒绝；2026-11-12 第八轮补 25 条：嵌套 REDEFINES、__float_hex/__nibbles 无值形态、过时空洞快照、空洞几何入 JSONL、空串即无值；2026-11-11 第七轮对抗审计补 9 条修复 + 1 个确定性随机字节往返测试：编辑型宽度 `V/P/S`、REDEFINES 组 id/目标按路径、组级子句拒绝、numeric-edited `S`/`P` 位置、BWZ 非空格零、旁路键类型对账、视图编辑与空洞旁路；此前 480 = 2026-11-10 审计的 55 条 + 425，更早为 337），其中对抗性审查贡献 31 个回归测试（`review_test.mbt` 19 个 + `audit_test.mbt` 12 个），2026-10-27 轮次另补 26 个（`gap_combo` 3 + `view_gap` 4 + `float_neg_zero` 5 + `comp_neg_capacity` 4 + `hfp_denormal` 4 + `duplicate_path` 6），2026-10-30 复审轮次补 4 个（`comp2_precision`，COMP-2 超精度旁路 CB-21），每条对应一个真实复现路径
- **独立实现交叉验证**：`scripts/gen_copybook_data.py` 用 Python 独立实现 cp037 / zoned / COMP-3，与 MoonBit 零共享代码——两边一致是证据，不是同义反复
- **两轮审查**：第一轮子代理对抗审计修复 13 个缺陷；第二轮外部复验确认 18 条修复、抓到 1 个回归并已修复
- **CI**：Linux runner 上 check / fmt / test --release / build wasm 四道门，依赖解析前显式 `moon update`

## 6. 差异化

- **MoonBit 原生**：wasm 目标可跑在浏览器/边缘侧，传统主机工具链做不到
- **往返是硬承诺**：`verify` 逐字节比对，README 声称的能力矩阵每项都有测试背书
- **审查驱动**：开发过程本身包含两轮对抗性审查的完整记录（Issues、commits、修复纪律），可审计

## 7. 后续路线

1. `OCCURS DEPENDING ON` 的**逐记录变长流**（当前 decode/encode 按每行对象值重编译布局、且要求整个文件等长；真正的变长流要 RDW/BDW 头，见下一条）
2. RDW/BDW 记录头（变长记录流）
3. 更多码表（cp273、cp500）与 ASCII 模式
4. 布局差异比较工具（两个 copybook 版本间的字段级 diff）

## 8. 提交信息

- 仓库：<https://github.com/NekoYume517/copybook>
- 许可：Apache-2.0
- 演示：`docs/DEMO.md` 十步走完全部成果，每条命令与预期输出均实测
- 数据描述标准与完整兼容范围：`SCOPE.md`（层号 / 子句 / PIC / USAGE / 数值取值范围 / 拒收面逐条矩阵）
- 技术细节：`docs/implementation.md`（14 节：8 个算术陷阱 + 3 节验证方法/容量/宽度 + 2 节解析期拒绝与「第二条路径」的判据对照）与 `docs/ebcdic-notes.md`（cp037 三坑）






