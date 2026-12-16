# CHANGELOG

面向使用者的版本记录。格式参照 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，
版本号遵循 SemVer（`0.x` 期间 API 仍可能微调，破坏性变更会在下面显式写出）。

`0.1.0`～`0.1.8` 的逐轮修复记录不随包发布（历史留在五仓合并的上级工作区，不进
`copybook` 这个单独仓）。本文件从 `0.1.9` 起逐版追加。

## [0.1.43] — 2026-12-17（VALUE 容量校验 + SYNC 重复检测）

评审者视角第三轮：解析层仍把 VALUE 字面量与 PIC 声明分开处理，重复 SYNC 也被
静默覆盖。按 IBM《VALUE clause》《SYNCHRONIZED clause》补齐，测试 1559 → 1564
（新增 `src/review36_value_and_sync_syntax_test.mbt` 5 条）。

### Fixed

- **VALUE 字面量与 PIC 容量不一致被接受**（parser）：`PIC 9(3) VALUE 12345`、
  `PIC X(2) VALUE "ABCDE"`、`PIC 9(2) VALUE 1.5` 此前 exit 0，声明了一个编码路径
  写不进去的初值。现在解析期按类别校验容量（数值按整数位/有效小数位，字符按字符数，
  N 按 UTF-16 码元），超限即拒绝，不截断、不四舍五入；比喻常量与 ALL 形式不受影响。
- **同一数据项重复写 SYNC / SYNCHRONIZED 被静默接受**（parser）：与 PIC / USAGE /
  SIGN / OCCURS / REDEFINES / VALUE / JUSTIFIED / BLANK WHEN ZERO 同一判据，现在解析期拒绝。

### Changed

- `FieldSpec` 新增 `value_line` / `value_col`（诊断定位，不参与布局）；手建 FieldSpec
  的测试补这两个字段。
- 既有测试中 3 处「VALUE 小数位超过 PIC」的夹具改为 PIC 带对应小数位（语义不变）。
- 文档同步：`README.md` / `SCOPE.md` / `STANDARD.md` / `API.md` / `docs/implementation.md` /
  `PLAN.md` / `SUBMISSION-NOTES.md` / `docs/DEMO.md` 版本 `0.1.43`、测试数 `1564`。

## [0.1.42] — 2026-12-17（数据描述子句的 IBM 语法约束）

评审者视角第二轮：解析 / 布局层仍把若干 IBM 语法约束当「布局透明」照收。本轮按
IBM《REDEFINES clause》《JUSTIFIED clause》《EXTERNAL clause》《GLOBAL clause》
补齐，测试 1553 → 1559（新增 `src/review35_data_description_syntax_test.mbt` 6 条）。

### Fixed

- **REDEFINES 子句位置**（parser）：`05 B PIC X(2) REDEFINES A.` 此前照收；IBM 要求
  REDEFINES 是名字后的第一个子句，现在解析期拒绝。
- **REDEFINES 相邻性**（layout）：重定义项必须紧邻被重定义存储，中间插入定义新存储的
  兄弟此前照收。改为线性 block 扫描（O(n)），多个连续视图与 `C REDEFINES B` 链式写法
  仍合法。
- **被重定义项自身含 OCCURS**（layout）：`05 M OCCURS 2 ... 05 V REDEFINES M` 此前照收；
  IBM 禁止被重定义项的数据描述项含 OCCURS（它可以有带 OCCURS 的子项），现在布局期拒绝。
- **REDEFINES 子树含 VALUE**（parser）：重定义项及其从属项不得含 VALUE，此前照收。
- **JUSTIFIED LEFT**（parser）：IBM《JUSTIFIED clause》格式只有 `JUSTIFIED [RIGHT]`，
  LEFT 是省略子句时的默认对齐。此前字符类上接受并当作“显式默认”，现在任何类别都解析期拒绝。
- **EXTERNAL / GLOBAL**（parser）：IBM 只允许 level-01；此前所有层级静默吞掉，现在
  level-02..49 上写、或同一项重复写都解析期拒绝。

### Changed

- 既有测试中 9 处「视图跨过中间兄弟」的夹具改为「视图紧邻目标、被覆盖的兄弟放在视图
  之后」，语义（视图长于目标、覆盖后续字节）保持不变；`JUSTIFIED LEFT` 相关旧契约改为
  验证解析期拒绝。
- 文档同步：`README.md` / `SCOPE.md` / `STANDARD.md` / `API.md` / `docs/implementation.md` /
  `PLAN.md` / `SUBMISSION-NOTES.md` / `docs/DEMO.md` 版本 `0.1.42`、测试数 `1559`。

## [0.1.41] — 2026-12-16（COBOL 数据描述语义修正 + 遗留清理）

评审者视角审查 parser / layout / 文档契约，修复 5 类会把声明语义静默改写的缺陷，
测试 1547 → 1553（新增 `src/review34_cobol_semantics_test.mbt` 6 条，并重写旧用例）。

### Fixed

- **SIGN 子句写在 COMP 族上被接受并忽略**（parser）：`PIC S9(3) COMP-3 SIGN IS ...`、
  `COMP-1 SIGN ...` 等被当成合法声明，实际一个字节都不改。IBM《SIGN clause》只允许
  在 PIC 含 `S` 的 DISPLAY/NATIONAL 数值基本项（或至少含一个这种基本项的组项）上写 SIGN，
  其余 USAGE 解析期拒绝；组级 SIGN 没有可作用的 DISPLAY 数值叶子也拒绝。
- **COMP-1 / COMP-2 基本项带 PIC 被接受**（parser + layout）：`PIC S9(4) COMP-1`
  曾被接受，报告印 `S9(4) COMP-1`，实际宽度却固定为 4/8 字节，位数、scale、SIGN
  全是摆设。按 IBM《Computational items》改为解析期拒绝；手建 `PicClause` 走
  `compile_layout` 时也拒绝非零 digits/scale/storage。
- **组级 COMP-1 / COMP-2 继承失效**（parser）：`05 G USAGE COMP-1. 10 A.`
  曾把 `G` 当作浮动基本项，子项被误报「基本项不能有下级项」。现在无 PIC 的
  COMP-1/2 先按浮动基本项解析，建树确认有子项后转为组项并正常下传宽度 4/8 字节；
  组项上的 VALUE / JUSTIFIED / BLANK WHEN ZERO 仍按组项专属子句拒绝。
- **无 PIC 叶子继承 COMP / COMP-3 被静默丢弃**（parser）：`05 G USAGE COMP-3. 10 A.`
  中 `A` 没有 PIC、没有子项，旧实现把它当零宽度空组从布局里抹掉，后续字段偏移全部
  前移且 `verify` 仍自洽通过。现在按有效 USAGE（显式或继承）在解析期拒绝并要求补 PIC。
- **纯 77 copybook 多个独立项互相覆盖**（layout）：`77 A PIC X(3). 77 B PIC X(5).`
  曾把 `B` 的偏移也报成 0、记录长度取最大值 5。77 是 Working-Storage 独立项，
  现在按声明顺序连续分配（偏移 0 / 3，长度 8），并补了解码/编码往返回归。

### Changed

- 旧测试中约 50 处 `PIC ... COMP-1/2` 的非法写法改为裸 `COMP-1/2`；`SIGN` 相关旧用例
  改为验证 COMP 族/组级空 SIGN 的解析期拒绝（zoned SIGN 行为不变）。
- 删除不再使用、也不随包发布的内部提交脚本 `scripts/commit-with-date.ps1`。
- 文档同步：`README.md` / `SCOPE.md` / `STANDARD.md` / `API.md` / `docs/DEMO.md` /
  `PLAN.md` / `SUBMISSION-NOTES.md` / 申报书版本 `0.1.41`、测试数 `1553`。

## [0.1.39] — 2026-12-15（文档：版本一致性 · 无代码变更）

- 版本号推进到 `0.1.39`，README / SCOPE / SUBMISSION-NOTES 的当前版本与测试数
  （1547）与 `moon.mod` 对齐。无源码与测试变更。

## [0.1.38] — 2026-12-15（文档：测试数与版本一致性 · 无代码变更）

- README / SCOPE / STANDARD / SUBMISSION-NOTES 的版本与测试数（1547）收口；
  无源码与测试变更。该版本补记历史条目，避免 CHANGELOG 与 Git 发布记录脱节。

## [0.1.40] — 2026-12-15（文档一致性 + moon.mod 格式 · 无代码变更）

评审会视角的一致性收口：把随包发布的文档里「当前版本 / 当前测试数」更新到 `0.1.40` / `1547`，
消除文档与 `moon.mod`、发布包之间的版本漂移。**无源码与测试变更**（测试仍 1547 / 1547 全绿）。

### Docs

- `README.md`：库依赖说明里的「当前版本」`0.1.35` → `0.1.40`。
- `SCOPE.md`：版本锚点 `0.1.35` → `0.1.40`。
- `STANDARD.md`：测试总数锁定 `1537` → `1547`（与 `PLAN.md` / `docs/DEMO.md` 同源）。
- `SUBMISSION-NOTES.md`：复审抬头「当前版本 / 当前测试」`0.1.35` / `1537` → `0.1.40` / `1547`。

## [0.1.37] — 2026-12-15（第三轮反打 · 数值 PIC 尾随 P 自洽）

第三轮评审（往返/数值 P 一致性/JSONL 幂等）反打，测试 1546 → 1547。

### Fixed

- **零整数位 + 尾随 P 的数值 PIC（`V99PP` / `V9PP` / `SV99PP`）parse 成功但
  layout 拒绝**（layout）：`check_numeric_pic_consistency` 把 `digits==0 &&
  scale<=0` 一律当成「零位零标度」要求 `storage==0`，于是合法的「V 之后全是
  小数位、再接尾随 P」形态（digits=0、scale<0、storage>=1）被误拒 —— 同一份
  copybook parse 成功、`compile_layout` 必报 `expected 0 storage digit(s)`，
  parser 与 layout 自相矛盾。修后该形态按尾随 P 语义接受（宽度 = 存储位数）。

### Tests

- `src/review32_test.mbt` 补 1 条（V99PP/V9PP/SV99PP 的 digits/scale/storage
  三投影与布局宽度自洽）。测试 1546 → 1547。

### 说明

- 第三轮另两条候选经复现判定为**误报**，未改代码：①「`9(3)V99PP` 的 V99 被
  尾随 P 丢弃」——IBM 规定尾随 P 时假定小数点移到 P 右侧，V 的位置被 P 覆盖，
  当前 `scale=-trailing_p` 正确；②「相邻 `__tail_gap` 区间 parse 接受、encode
  拒绝」——这是本项目既定的两阶段校验（parse 做结构校验、encode 做语义校验，
  见 `jsonl_tail_gap_occurs_view_test` 的「多区间带中洞」用例），非缺陷。

## [0.1.36] — 2026-12-15（第三十二轮评审 · 精简与遗留清理）

以评审者视角对仓库做多面审查（parser / layout / codec / jsonl+output / CLI），
修复确认的缺陷、清理误置的历史遗留文件，测试 1537 → 1546。

### Fixed

- **numeric-edited 的零插入字符 `0` 被当成数字位**（parser）：`PIC 0` / `PIC 00` /
  `PIC 0B` 这类「没有任何真实数字位」的非法 COBOL 被整份接受，且公开字段
  `PicClause.digits` 被 `0` 的个数虚增（`PIC 9(3)0` → digits=4）。`0` 是
  zero-insertion 字符，占存储但非 digit position；只有 `9/Z/*/P` 才是数字位
  （与同文件 `edited_digit_position_count` 口径一致）。修后 `PIC 0` 解析期拒绝，
  `PIC 90` 的 `digits` 正确为 1。
- **numeric-edited 的缩放位 `P` 未折算 scale**（parser）：`PIC ZZ9PP` 的 `scale`
  恒为 0（应为 -2）。P 是 digit position，位置决定小数点落点；修后尾随 P →
  负 scale、前导 P → 正 scale，与数值分支同一套折算。
- **`gap_bytes_through_spec` 载体比几何长时静默截断**（output）：`__tail_hex` /
  `__filler_hex` 长度大于几何时，多余字节被无声丢弃，与 `gap_bytes_from_row`
  docstring「长度不符 → 无载体(None)」相反。修后长度必须等于几何总长，否则退回
  None 让 encode 显式拒绝。
- **`__tail_gap` / `__filler_gap` 乱序/重叠区间被接受**（jsonl）：解析期只校验单项，
  乱序几何随后被 render 静默丢弃，与 encode 明确拒绝相反。修后解析期即按 encode
  同源判据拒绝非升序/重叠区间。
- **verify 对变长 ODO 记录按首条长度切分**（CLI）：各记录 count 不同时（record0
  CNT=1 实际 2 字节、record1 CNT=3 实际 4 字节）会错位解读、假通过或假 mismatch。
  修后「ODO 且未显式给 `--record-length`」时逐条按各自实际长度前进。
- **verify ODO 探测失败被当成静态上界**（CLI，第二轮反打）：`record_layout_length`
  在计数越界时静默退回静态上界，造出用户没写过的长度、撞越界守卫后报假
  `--record-length` 措辞与错误退出码（EXIT_USAGE）。修后直接取
  `record_length_for_data` 的 Err，归因到记录号并 return EXIT_DATA。
- **`machine_output_from_args` 忽略 `-h`/`--help`**（CLI，第二轮反打）：`decode -h`
  的 stdout 是用法文本而非 jsonl，却被判成机读、在无 stderr 后端压掉 advisory。
  修后 `help_in_key_position` 命中时一律非机读。
- **SYNC 组级 OCCURS 尾部 slack 的 m 计算未排除组项**（layout）：靠「组项合成 PIC
  恒为 Display、m=0」的巧合兜底；显式排除 `is_group`，与 `sync_summary` 的
  `qualifies` 及 IBM「any elementary item」口径同源。
- **`machine_output_from_args` 读取子命令之前的 `--format`**（CLI）：`run_cli` 用
  `args[1]` 当子命令、`parse_options` 只解析 `args[2:]`，子命令前的 `--format`
  根本不被消费；判据改为只认子命令之后的 `--format`，与 `parse_options` 同源。

### Removed

- **`CONTRACT-FIX.md`**：内容全部关于 recall / lincheck 兄弟仓（Scheduler /
  CardState / ReviewLog / Model / Sm2），与 copybook 的 COBOL 编解码无关，属误置的
  历史遗留文件，从仓库删除。

### Tests

- 新增 `src/review32_test.mbt`（6 条）与 `cmd/copybook/review32_verify_odo_wbtest.mbt`
  （3 条）；同步 `cmd/copybook/wasm_gc_diag_policy_wbtest.mbt` 中把「子命令前
  `--format`」锁成旧行为的断言（该形状实为未知子命令，不写机读正文）。测试 1537 → 1546。

## [0.1.35] — 2026-12-15（标准兼容收口 · 回应报名初审）

针对报名初审「仅覆盖数据描述子集、排除 INDEXED BY、拒绝 ARITH(EXTEND) 19..31 位
DISPLAY」的驳回意见，按申报最终目标完成标准兼容收口，测试 1532 → 1537。

### Added / Fixed

- **完整标准兼容交付范围**：新增 [STANDARD.md](STANDARD.md)，声明交付物为 ISO/IEC 1989:1985
  数据描述部分 + IBM Enterprise COBOL for z/OS（ARITH(EXTEND)）的完整 copybook 编译器与
  字节编解码器；README/SCOPE/API/SUBMISSION-NOTES 同步，不再自称「COBOL 数据描述子集」。
- **ARITH(EXTEND) DISPLAY 19..31 位全链路支持**：parser `check_pic_digit_limit` 对
  `USAGE DISPLAY`（zoned）放行 1..31 位；layout `pic_is_reportable` 与 decode
  `check_pic_scale` 的 scale 上界同为 31；zoned decode/encode 与 JSONL 宽十进制
  （`Decimal.wide_digits`）支持 19..31 位值和 `S9(10)V9(21)` 等带 scale 声明。
  `COMP`/`COMP-4`/`BINARY`/`COMP-5` 仍按 18 位容器上限，`PIC 9(32)` 仍解析期拒绝。
- **OCCURS 表处理子句解析支持**：`OCCURS ... INDEXED BY index-name...`、
  `ASCENDING KEY [IS] data-name...`、`DESCENDING KEY [IS] data-name...` 由 parser
  解析校验（必须依附 OCCURS、BY/KEY 与至少一个名字、重复子句报错），不改变存储布局；
  不再作为排除项。回归 `src/standard_compat_test.mbt`（5 条）。

### Tests / Docs

- 更新旧 18 位上限断言（audit/acceptance/report guard）为 ARITH(EXTEND) 新口径；
- README/SCOPE/API/PLAN/DEMO/docs/implementation/SUBMISSION-NOTES/STANDARD 同步，
  测试数 1537。

## [0.1.34] — 2026-12-15（第十九轮评审 · 收敛）

第三十一轮最终复核修掉 1 条表格列序回归，测试 1531 → 1532。

### Fixed

- **ODO 表格列排序按叶路径分组导致多叶 OCCURS 组变成叶主序**：
  `T OCCURS ... (A,B)` 被排成 A(1),A(2),A(3),B(1)...，而存储/JSONL 是
  A(1),B(1),A(2),B(2)...。新增 `table_order_key`：按声明树递归构造排序键，
  在每个兄弟列表记录兄弟序号、遇到 OCCURS 维度插入该层元素下标，得到
  occurrence-major 存储序；替换 `table_decl_rank`/`compare_table_paths`。

### Tests / Docs

- 新增 `src/review31_test.mbt`（1 条：多叶 ODO 组列序 A B C D）；同步版本与
  测试数 1532。

## [0.1.33] — 2026-12-15（第十八轮评审 · 收敛）

第三十轮复核修掉 2 条 render_table 一致性问题，测试 1529 → 1531。

### Fixed

- **手建 occurs>1 且 PATH 自带 `(1)` 时首列取错后备**：render_table 对
  `occurs_originals` 命中的第一列不再先对拼出的 elem 调 field_value（会被
  `split_index_suffix` 再剥一层下标），改为显式 `PATH(1)` 优先、缺失时用原
  字段取裸路径/裸名后备，与 render_jsonl/encode 完全同源。
- **模板 ODO 表格列序错乱**：静态列先推 + 实际列后补会把尾随字段插到新元素
  之前（CNT X Z X）。ODO 分支收集列后按声明叶路径声明序 + 各维数字下标排序
  （`table_decl_rank`/`compare_table_paths`），列序恢复为 CNT X X Z，与
  JSONL/静态布局/字节序一致。

### Tests / Docs

- 新增 `src/review30_test.mbt`（2 条：带下标 PATH 的首列显式优先、模板 ODO
  列序）；同步版本与测试数 1531。

## [0.1.32] — 2026-12-15（第十七轮评审 · 收敛）

第二十九轮复核修掉 2 条（render_table 精确路径集合、implementation 文档），
测试 1528 → 1529。

### Fixed

- **render_table 的 table_exact 只由列路径构造**：手建 occurs>1 字段展开后丢失
  原字段 PATH，另一字段的裸名仍会消费该键（表格 B.A 显示 AB，而 render_jsonl/
  encode 为 null/忽略）。table_exact 改为 `layout_exact_paths(layout)` 并入列
  路径；手建 occurs>1 第一列在显式 PATH(1) 缺失时用原字段取裸路径/裸名后备
  （occurs_originals 映射），与 render_jsonl k==1 同源。
- **docs/implementation.md §15 仍称 COMP Text 走 format_json_number**：更正为
  0.1.23 起 Text 原样显示、仅 Float/FloatRaw 格式化，旧行为列入历史列。

### Tests / Docs

- 新增 `src/review29_test.mbt`（1 条：render_table 不泄露另一字段裸名）；
  同步版本与测试数 1529。

## [0.1.31] — 2026-12-15（第十六轮评审 · 收敛）

第二十八轮复核修掉 4 条（手建 occurs>1 精确/别名统一、wasm-gc 解码退出码、
API 旧描述），测试 1525 → 1528。

### Fixed

- **手建 occurs>1 的精确键集合与旁路裸名不一致**：
  - `layout_exact_paths` 重新包含字段自身声明 `PATH`（同时保留 `PATH(k)`），
    用于挡住另一字段的裸名/裸路径消费；`field_value` 对自身基路径
    `field.name == base` 仍允许裸名首项后备。
  - `render_jsonl` 的 occurs>1 元素循环改为：`PATH(k)` 显式键优先，k==1 缺失时
    用**原字段**（未展开 path）调 field_value 取裸路径/裸名后备，避免展开后的
    elem 被自身 PATH 判成另一字段精确路径而输出 null。
  - `__nibbles`/`__float_hex` 裸名回退允许 `field.name == base`（本字段基路径）
    或不在 `field_paths` 中；顶层手建 occurs>1 的裸名旁路不再被自身声明 PATH
    屏蔽，B.A 也不会消费顶层 A 的精确键。
- **wasm-gc 上空/过短数据被 --record-length 丢字节闸报 exit 2**：`cmd_decode`
  把空文件检查前移到丢字节闸之前；wasm-gc 的 exit 2 闸门仅在
  `data.length() >= rec_len`（确有完整记录）时触发；过短/残片交由
  decode_records 报数据错误 exit 1。非机读输出的既有 warning 文案保持不变。
- **API.md 仍称 COMP-1/COMP-2 的 Text 经 parse_double/format_json_number
  归一化**：更新为 0.1.23 起 Text 原样显示、只有 Float/FloatRaw 走
  format_json_number；同步 review16_d3 测试顶部注释。

### Tests / Docs

- 新增 `src/review28_test.mbt`（3 条：手建 occurs>1 裸名旁路、跨字段裸名不泄露、
  手建裸路径 JSONL 首元素）；同步版本与测试数 1528。

## [0.1.30] — 2026-12-15（第十五轮评审 · 收敛）

第二十七轮复核修掉 4 条 exact_paths 贯通/手建 OCCURS 回归，测试 1521 → 1525。

### Fixed

- **手建未展开 OCCURS 的裸路径在 render_jsonl 渲染成 null**：`layout_exact_paths`
  对 `occurs > 1` 字段把精确键展开为 `PATH(k)`、不再把自身声明 `PATH` 当精确路径；
  `render_jsonl` 的 `R.A(1)` 重新能用裸路径 `R.A` 作为第一项后备，与 encode/
  render_table/parse 同值（review27）。
- **`__nibbles` / `__float_hex` 裸名回退不按精确路径判定**：字段循环增加
  `!field_paths.contains(field.name)` 条件；顶层 `A` 的精确路径不再被 B.A 的
  裸名消费，4 字节 `__float_hex` 正确落到 COMP-1 字段。
- **模板 ODO 计数解析把另一字段的精确路径当裸名后备**：
  `layout_with_odo_counts_from_json_line` 取对象值时若 `dep.name` 是布局精确路径
  则不再回退；`01 CNT` 的精确键不能充当 `R.CNT` 的 ODO 计数。

### Tests / Docs

- 新增 `src/review27_test.mbt`（4 条：手建 occurs>1 JSONL 首元素裸路径、
  `__nibbles`/`__float_hex` 精确路径优先、模板 ODO 计数精确路径优先）；同步
  版本与测试数 1525 到 README/API/SCOPE/FIDELITY/INVARIANTS/implementation/
  REVIEW/PLAN/DEMO/CHANGELOG。

## [0.1.29] — 2026-12-15（第十四轮评审 · 收敛）

第二十六轮做最终收敛复核，修掉 2 条数据语义/提示缺陷，测试 1519 → 1521。

### Fixed

- **顶层基本项的完整路径与另一字段裸名重合时，一个键被写入两个字段**：
  `01 A PIC X(5).` + `01 B. 05 FILLER... 05 A PIC X(2).` 下输入
  `{"A":"AB"}` 会把 A 的值同时当成 B.A 的裸名后备，CLI exit 0 并把 B.A 字节
  改成 AB。`field_value` 现在接收 `exact_paths`（`layout_exact_paths`）：裸路径/
  裸名候选若本身是任意字段的精确完整路径则跳过该后备；encode、field_will_write、
  occurs_element_values、decode ODO 计数、parse、render_jsonl、render_table 与
  `row_value_for_target` 全部传入所在布局（或列集合）的精确路径集合。回归
  `{"A":"AB"}` 只写 A，B.A 保持未赋值。
- **嵌套 OCCURS 的 unknown-key 错误提示建议了被自己拒收的键形**：原文
  `nested one G(1).A` 与实际键空间 `G.H.A(1)(1)` 不一致；提示改为「每个 OCCURS
  维度按声明顺序在完整叶路径后追加规范 `(i)` 下标，如 `G.A(1)`、`G.H.A(1)(1)`」。

### Tests / Docs

- 新增 `src/review26_test.mbt`（2 条：路径/裸名重合只写精确字段、嵌套提示示例
  可解析）；README/API/SCOPE/FIDELITY/INVARIANTS/implementation/REVIEW/PLAN/
  DEMO/CHANGELOG 同步版本与测试数 1521。

## [0.1.28] — 2026-12-15（第十三轮评审 · 收敛）

第二十五轮做最终收敛复核，修掉 3 条性能/数据完整性缺陷，测试 1517 → 1519。

### Fixed

- **render_table / render_jsonl 声明别名逐键重建声明表**：0.1.27 的模板别名
  合成列修复让静态 ODO 大布局 render_table 从 1s 退化到 34s（每个裸名键都
  `collect_declared_leaf_names + find_declared_leaf_info`）。新增
  `build_declared_index`（一次递归收集叶路径/PIC/维度与唯一裸名别名）与
  `declared_index_target`（O(1) 下标/别名查询）；render_jsonl、render_table、
  模板 parse 补循环、encode surplus 对账统一用该索引。
- **layout_is_odo_template 的 FILLER-only 判定多 ODO 仍 O(#ODO×#叶子)**：先建
  叶子路径集合与前缀集合（每叶按路径长度展开），再对每个 ODO 项 O(1) 判定，
  与“单趟 O(n)”声明一致。
- **encode_record 在 ODO count=0 时静默丢弃裸路径/裸名别名值**：surplus 对账
  先用声明索引把别名解析到实际目标键（如 `A`/`R.T.A` → `R.T.A(1)`），目标不在
  运行期布局即报 surplus，count=1 时正确取值编码。

### Tests / Docs

- 新增 `src/review25_test.mbt`（2 条：count=0 别名拒绝、count=1 别名编码）；
  README/API/SCOPE/FIDELITY/INVARIANTS/implementation/REVIEW/PLAN/DEMO/CHANGELOG
  同步版本与测试数 1519。

## [0.1.27] — 2026-12-15（第十二轮评审 · 收敛）

第二十四轮做最终收敛复核，修掉 3 条性能/一致性缺陷，测试 1515 → 1517。

### Fixed

- **普通布局裸名/裸路径解析 O(n²)**：parse_jsonl_row_indexed 的声明域补循环
  对每个裸键都重建声明叶子表并全树查找（2000 字段×100 行 105s，0.1.24 为
  0.56s）。现在补循环只在 `layout_is_odo_template(layout)` 为真时执行；普通
  布局的 field_value 字段循环已处理全部别名与上界键，不再逐键扫描。
- **含 ODO 布局的模板判定每行 O(n²)**：`layout_is_odo_template` 原对每个声明
  叶调用 `find_declared_leaf_info` 全树查找；现在一次递归收集 `(path, dims)`
  （`collect_declared_leaf_dims`）后线性比较最大路径，FILLER-only 判定复用
  同一份叶子表。1000/2000 字段×100 行从 8.7s/38s 回到线性量级。
- **render_table 模板 ODO 富余别名与 JSONL 不一致**：合成列补列改用
  `declared_key_target`（与 render_jsonl/parse 同源，裸别名映射到第一元素
  键）；显式下标键优先于裸名由 field_value 的固定优先级保证。

回归：`src/review24_test.mbt`（2 条），总计 1517；README/API/SCOPE/FIDELITY/
INVARIANTS/implementation/PLAN/DEMO/REVIEW 同步。

## [0.1.26] — 2026-12-15（第十一轮评审 · 收敛）

第二十三轮在 `0.1.25` 上做反打与综合模糊测试，修掉 6 条（含 1 条文档），
测试 1511 → 1515。

### Fixed

- **非规范下标/大小写键被接受却按原拼写存入 map，静默丢值**：
  `{"r.a(1)":"AB"}`、`{"R.A(01)":"AB"}` 在 `declared_key_target` 通过校验后
  原样作为目标键，普通布局 encode 读不到、exit 0 写空格。现在声明键严格匹配
  规范大小写与无前导零下标（`parse_subscript_list` 拒绝 `(01)`），非规范键
  按 unknown field key 拒绝；case alias 折叠碰撞自然消失。
- **模板预重编译取 ODO 对象按精确拼写、与静态布局不一致**：取消大小写不敏感
  别名后，静态与模板对小写 `r.n` 都拒绝（unknown/缺失计数），结论一致。
- **FILLER-only ODO 模板漏判**：`layout_is_odo_template` 现在按 ODO 项本身
  检查；表内没有可解码叶子时按模板处理，parse 会校验缺失/越界 count。
- **parse_jsonl_row 每键重建声明叶子表导致普通布局性能平方化**：声明域补
  循环先跳过 out 已含键；下标键先处理、裸别名后处理且按 field_value 优先级
  （完整路径→裸路径→裸名）取值，O(1) 判定常见路径（review23 的 400 字段
  300 行退化回线性）。
- **render_jsonl 别名映射按 Map 插入序先到先得**：两个分支都改用
  `row_value_for_target` 的固定优先级，显式下标键/裸路径优先于裸名，JSONL 与
  表格同值且不依赖插入顺序。
- **docs/implementation.md 未随 0.1.25 同步**：补第二十二轮与第二十三轮小节，
  总计更新到 1515。

### Tests / Docs

- 新增 `src/review23_test.mbt`（4 条）；README/API/SCOPE/FIDELITY/INVARIANTS/
  implementation/REVIEW/CHANGELOG 同步版本与测试数 1515。

## [0.1.25] — 2026-12-15（第十轮评审 · 收敛）

第二十二轮在 `0.1.24` 上反打模板布局/数值/解析/CLI 四面，修掉 **5 条**，
测试 1506 → 1511。

### Fixed

- **模板布局的裸路径/裸名 ODO 键被接受却静默丢值**：row_key_index 在 0.1.24
  把声明名加入白名单后，`parse_jsonl_row(tmpl, {"R.N":2,"R.T.A":"AB"})` 成功
  但值不入 map、encode 写空格。现在识别模板/缩小布局（`layout_is_odo_template`：
  声明上界路径未物化），先在解析前按行内 ODO 对象值重编译实际 count 布局；
  裸路径/裸名经 `field_value` 映射到第一元素；未物化的声明键由
  `declared_key_target` 挂到第一索引路径或保留为 surplus。
- **模板布局的声明域富余键 parse 报 unknown、render 输出不可回读**：
  parse 值循环后把声明域内未物化键解析入 out（surplus 交给 encode 报错）；
  render_jsonl 的 surplus 分支与 `!odo_resolved` 分支都使用
  `declared_key_target`（含裸别名映射到第一索引路径）。
- **模板 ODO 重编译失败时 render_jsonl 删掉行内元素键**：与 API §6.1 的
  「不编造 null、不丢已有键」统一，失败分支保留声明域内的非保留键。
- **HFP COMP-2 显示文本的等价拼写被当成编辑**：`6.9089348440755560e-77`
  与 `6.908934844075556e-77` 数值相同但文本不同；现在先做十进制规范化比较，
  等价拼写保留 `FloatRaw` 原字节，只有真正不同的精确值才按 Text 编码。
- **文档补齐 10000 位十进制上限**：README/API/FIDELITY 明确写出有效数字超过
  10000 位时显式报错（不再静默回退 binary64）。

### Docs / Tests

- 新增 `src/review22_test.mbt`（5 条：模板别名保真、surplus 往返、重编译失败
  保留键、HFP 等价拼写、缺 ODO 对象报错）。
- README/API/SCOPE/FIDELITY/INVARIANTS/implementation/REVIEW/CHANGELOG 同步
  版本、测试数 1511 与上述契约。

## [0.1.24] — 2026-12-15（第九轮评审 · 收敛）

第二十一轮在 `0.1.23` 上反打模板布局/数值/解析/CLI 四面，去重后修掉 **13 条**，
测试 1493 → 1506。

### Fixed — 数值精度与入口

- **超长十进制字面量（>1000 位）静默回退 binary64 舍入**：先去掉尾随零规范化
  （1100 个尾随零与短字面量同值同字节），超过 10000 位有效数字时显式报
  `decimal literal has N significant digits; exact float conversion supports at most 10000 digits`，
  不再静默二次舍入。
- **带匹配 `__float_hex` 的精确 HFP COMP-2 文本在 consistent 分支被转成 FloatRaw**：
  render 缩成 binary64 最短文本；精确文本（与显示文本不同但字节一致）现在保留
  Text，parse→render 原文与字节都保真。
- **render_jsonl 对无符号非零 Decimal 的负号半字节**（B/D 但值非负）生成
  parse_jsonl_row 自拒的行；与 encode 同源省略该被归一的半字节。
- **IEEE COMP-2 的 Text("NaN") 经 API 写 `7ff8000000000001`**（宿主 payload），
  与 JSONL 入口 canonical 不同；Text 的 `NaN`/`±Infinity` 在 IEEE 模式直接写
  固定位模式（binary32/binary64）。

### Fixed — ODO 模板与渲染

- **模板布局裸键绕过歧义检查**：`row_key_index` 只看模板 fields（min count），
  表内同名项缺失导致 `{"N":"AA"}` 丢弃；现在从 `source_specs` 补入全部声明叶子
  的名字/基路径，模板下同样报 ambiguous。
- **模板布局 render_jsonl 丢弃/encode_record 放过 ODO 富余键**：新增
  `declared_indexed_path_pic` 按完整声明（路径 + 各维 OCCURS 上界）校验下标键；
  render 保留声明域内但未物化的富余键，encode 报 surplus。
- **decode --format table 在 big-ODO 模板下静默缺 ODO 列**：render_table 对
  ODO 按每行实际 count 重编译布局并取列并集（模板静态列 + 实际列 + 声明域内
  富余键列），缺列显示 `<null>`。
- **模板解析的 ODO 计数非法/越界被报成 unknown field key**：
  `layout_with_odo_counts_from_json_line` 区分「不适用」与「计数错误」，后者
  直接返回计数错误文本。
- **count=0 早退跳过子树重复字段校验**：新增 `check_unique_declared_leaf_paths`
  在编译前按声明名检查重复路径，模板回退不能接受 layout 拒绝的 copybook。

### Fixed — 解析 / 性能 / CLI

- **自由格式 6 位数字行 + 形似级别号的第二字面量仍误判定长**（`123456 05.`/
  `123456 1.`）：主判定对空白指示符要求代码区是“级别号 空白+ 字母开头名字”的
  真实数据项形态；`05.`/`1.` 不含名字，不再触发；真正的固定格式仍由失败后的
  `numbered_fixed_plausible` 兜底。
- **count>1 的 OCCURS 组展开逐叶 remove+insert O(L²×N)**：改为一次弹出源叶子、
  按原顺序追加展开副本；50k 源字段×10 的 500k 叶子不再平方级退化。
- **`DEPENDING ON FILLER.CNT` 经限定名绕过 FILLER 拒绝**：检查目标路径每一段，
  任一为 FILLER 即解析期拒绝。
- **错误路径的多行 usage 被逃逸成字面 `\x0a`**：`emit_diag` 对静态 `usage_text()`
  不转义（换行真实输出），用户输入诊断仍转义。

### Tests / Docs

- 新增 `src/review21_test.mbt`（11 条）与 `cmd/copybook/review21_cli_wbtest.mbt`（2 条）。
- README/SCOPE/API/FIDELITY/INVARIANTS/implementation 同步测试数 1506 与上述契约。

## [0.1.23] — 2026-12-15（第八轮评审 · 收敛）

第二十轮在 `0.1.22` 上做反打与独立 oracle 复核：四个面共报告 15 条，去重后
修掉 **11 条**唯一缺陷，测试 1482 → 1493。

### Fixed — 静默编辑丢失 / 非法输出

- **HFP COMP-2 的 `__float_hex` 值感知用 Double 粗比较**：`8.0000000000000002`
  与旁路 `4180000000000000` 都被当成 8.0，旧字节覆盖精确十进制编辑；且编辑
  分支会把文本重新 parse 成 `Float` 丢掉 56 位精度。现在 HFP COMP-2 先按
  decode 的显示文本比对，否则按精确十进制 → 56 位 HFP 重算字节比较；编辑
  分支保留原始 Text。
- **render_jsonl 对浮点字段的 `"inf"` / `"nan"` 等文本输出裸 `Infinity`/`NaN`**
  （非法 JSON，本库 parse 自己拒绝）。浮点字段只把合法 JSON number 原文写成
  number，其余文本一律保持 JSON 字符串；`render_table` 也不再 parse_double
  缩精度，与 JSONL 文本同形。
- **render_jsonl 对无符号 COMP-3/zoned 的负零 Decimal 带出 sign 11/13**：
  parse_jsonl_row 拒绝该半字节；现在与 encode 一致省略归一后的负号半字节。
- **decode_record_strict 不挂 `__record_bytes`**：FILLER/SYNC 空洞布局下成功
  解码的 strict 行无法 encode_record；strict 现在与宽容入口同样挂静态载体
  （strict 只控制视图失败是否报错）。

### Fixed — 布局 / 解析 / 性能

- **嵌套 OCCURS 表只检查第一份 occurrence**：外层展开没有复制 table_spans，
  第二份起的对象-表区间相交漏检；现在 table_spans 按路径保存多段区间并随
  外层展开平移复制，检查逐段判交。
- **ODO count=1 组的 O(k²) 重写**：`expand_slots` 对 count=1 逐叶
  remove+insert，4 万子叶 layout 19s、count0 解码 1 字节耗时 26s；现在
  count=1 原地改路径、count=0 直接返回零宽组不递归/不物化。
- **运行期 count=0 外层组仍先编译大内层 OCCURS**：被 2M 预算误拒；现在
  count=0 组提前短路，只保留一个零宽组项。
- **自由格式 6 位数字行仍误判定长**：独占一行的 `123456`、`123456 789.`
  会把整份文件翻成定长；空白指示符现在要求列 8 起是真正的合法级别号
  （1-2 位 + 空白/句点）。
- **`DEPENDING ON FILLER` 被接受**：IBM 规定 FILLER 不得显式引用；解析期拒绝。

### Fixed — CLI ODO 模板

- **CLI 数据命令仍被 ODO 声明上界的静态预算挡死**：
  `OCCURS 0 TO 3000000 ... DEPENDING ON N`（N=2）在 decode/verify/encode 全部
  exit 1。现在 `load_layout_with_text` 仅在静态失败于 flattening limit 且有
  ODO 时，用每个 ODO 的最小 count 编一份模板布局；`layout` 子命令仍严格按
  声明上界。`parse_jsonl_row` 在模板布局报 unknown key 时按行内 ODO 对象值
  重编译后重试，`parse_jsonl_rows` 对 ODO 布局逐行走该路径，encode 端到端成功。

### Docs

- API/SCOPE/FIDELITY/INVARIANTS/implementation：严格解码载体、render 文本
  保留与非法文本、ODO 模板与区间、依赖 FILLER 拒绝、测试数 1493。
- 新增 `src/review20_test.mbt`（10 条）与 `cmd/copybook/review20_cli_wbtest.mbt`（1 条）。

## [0.1.22] — 2026-12-15（第七轮评审 · 反打与 Oracle）

第十九轮在 `0.1.21` 上继续四面评审（新代码反打 / 数值编码 oracle / 解析布局 /
CLI JSONL 文档），修掉 17 条，测试 1467 → 1482。并纠正 `0.1.21` 引入的一条
过窄判据：`REDEFINES` 要求同父层级而不是层号数字相等。

### Fixed — 静默改字节 / 丢精度

- **HFP COMP-2 的 Double 可表示值经 JSONL 往返改字节**：decode 对尾数低 3 位为 0
  的值返回 `Float` 不挂 `__float_hex`，但 `Double` 最短十进制只唯一标识 binary64，
  按 56 位 HFP 精确舍入时可能落到相邻网格点（`01 80 00 … 00` → `… 02`）。
  现在 `render_jsonl` 对「按输出文本重新精确舍入会改变字节」的 HFP COMP-2 值
  补挂 `__float_hex`（可正常还原的值输出不变）。`verify` 与 JSONL 路径结论一致。
- **render_jsonl 把精确 COMP-2 十进制文本缩成 binary64 最短表示**：parse→render
  会把 `8 + 2^-52` 变成 `8`。现在 float 字段的合法 JSON number 原文（含指数）
  原样保留；parse_jsonl_row 对浮点字段的指数数字也保留原文，保证两次导出一致。
- **`__float_hex` 一致性判定把 `+0` 与 `-0` 当相等**：显式把负零改成正零（或反向）
  时旁路旧字节静默覆盖编辑。符号位不同视为编辑生效（`review18` 的「编辑优先」
  口径）。
- **无符号 COMP-3 经公开 API 收到负零 Decimal（sign_nibble B/D）**：写出
  decode 自己拒绝的 `00 0D` / `00 0B`；现在与无符号 zoned 一致归为正零。
- **新建 IEEE `"NaN"` 文本跨后端字节不同**：native 的 `0.0/0.0` 带符号位、js 不带；
  JSONL 解析改为固定 canonical quiet NaN（binary32 `7fc00000` / binary64
  `7ff8000000000000`）。

### Fixed — 布局 / 解析

- **ODO 运行期重编译被声明上界误拒**：`0.1.21` 的全局摊平预算用声明 `occurs`
  扫描 specs，`OCCURS 0 TO 3000000 ... DEPENDING ON N` 在运行时 count=2 也被拒。
  现在预算在 `compile_field` 内按**实际生效的 occurs** 增量累计（含 FILLER）；
  FILLER 多叶子/嵌套组超限在物化前拒绝，不再先物化数千万条。
- **ODO 对象不得位于表存储范围内**：多个 01 共享记录起点时目标可与表区间重叠，
  encode 写 2 个元素而 decode 读回 1 个。现在按编译后的绝对区间检查并报
  `InvalidLayout`（同表与跨 01 隐式重定义都判）。
- **同名 01**：两个同名 `level-01` 记录绕过 duplicate path、第二个不被标为隐式
  视图、encode 用默认值覆盖第一记录的值；现在显式报 duplicate level-01。
- **REDEFINES 层号**：撤回 `0.1.21` 的「层号数字必须相等」校验 —— IBM
  Enterprise COBOL 只要求同一层级（同父），层号数字可以不同；跨父仍拒绝。
- **固定格式调试行 `D`**：列 7 的 `D` 原被当作代码编译，布局静默多出调试字段；
  默认（NODEBUG）按注释整行忽略。
- **分隔符 `,` / `;`**：字符串与 PIC 外的 `, ` / `; `（后跟空白或行尾）按
  COBOL separator 跳过；PIC 扫描也会在该 separator 前停下。修正
  `05 A; PIC X(1).` 这类合法写法。
- **numeric-edited 数字位上限**：`0` 是零插入字符不计、`P` 计入 digit position；
  `PIC 9(31)0` 合法（宽度 32），`PIC Z(31)P` 因 32 位被拒。
- **自由格式行首 6 位数字 + 列 7 空白 + 非级别号代码**：不再误判为定长格式
  （`123456 COMP-3.` 这类换行字面量）。

### Fixed — JSONL / 输出 / 文档

- **render_jsonl 无条件按 CellValue 变体写旁路键**：把带 sign_nibble 的 Decimal
  写到 COMP/字符字段时产出自己的 parse_jsonl_row 拒绝的行；现在按字段类型门控
  （`__nibbles` 只给 zoned/COMP-3，`__float_hex` 只给 COMP-1/2）。
- **手建 `occurs>1` 布局的合成键 `F(2)`**：被末尾对账接受但消费循环从不读，
  声明被静默丢弃；现在对账与消费同源（裸名只服务第一项）。
- **保留键错误消息的剩余未转义分支**：`__nibbles[..]` / `__float_hex[..]` 的
  类型/值域错误仍原样回显 ESC/C1；全部改为 `\xNN`。
- **文档**：README/SCOPE 澄清「同层」= 同父（层号数字可不同）；序号区探测限定
  为 1-6 列数字/空白；FIDELITY §5.1 改为「Conditionally attaches `__float_hex`」；
  API/SCOPE/FIDELITY/INVARIANTS 同步上述契约与测试数 1482。

## [0.1.21] — 2026-12-15（第六轮评审 · 四面并行）

这一轮换了四个新面：真实世界 COBOL 语法 / 词法与解析器、数值与编码的 Python
oracle 差分、布局几何与手建 API 一致性、CLI/JSONL/渲染的健壮性模糊测试。
修掉 17 条，测试 1448 → 1467。`REDEFINES` 必须紧邻前项仍按 README 已声明的
简化不做（该一条按契约排除）。

### Fixed — 静默错值 / 丢字节

- **十进制 → COMP-1 / COMP-2 的二次舍入**：`Text` / `Decimal` 原先先变成
  `Double`，再交给 `Float::from_double`（binary32）或 `hfp_encode_short/long`
  （HFP 24/56 位尾数），目标精度低于 binary64 时会错 1 ulp。现在这三种目标
  直接从精确十进制有理数用 BigInt 做一次最近偶数舍入（IEEE binary64 仍走
  `@string.parse_double`）。实测 `16777217.000000001` 进 IEEE COMP-1 现在是
  `4b800001`（旧 `4b800000`）；HFP COMP-1 的
  `1.000000476837158204` → `41100001`；HFP COMP-2 在 8 附近的 56 位尾数
  `8.00000000000000011102230246251565404237` → `4180000000000001`。
- **numeric-edited 的文本 `"Infinity"` / `"NaN"` 被不可逆地改判为 Float**：
  JSONL 解析层曾对任何字段把这三个串转成 `CellValue::Float`，`PIC Z(8)` 上
  `verify` 报 byte-identical，但 decode→JSONL→encode 报「只接受文本单元格」。
  现在只在 COMP-1/COMP-2 字段上转，其余字段保留文本。
- **COMP-1/COMP-2 文本接受主机扩展拼写**：`"1_000"` / `"inf"` / `"nan"` 经
  `@string.parse_double` 被当作合法数（IEEE 模式还会静默写出 Inf/NaN）。现在
  先按十进制字面量文法校验，只放行文档化的 `Infinity` / `-Infinity` / `NaN`。
- **OCCURS 组 count=1 丢尾部 SYNC slack**：`compile_field` 原先只在 `occurs > 1`
  时把组内最大对齐边界取整并补末尾 slack；ODO 运行时 count=1 与显式
  `OCCURS 1 TIMES` 的组因此算短、后续字段前移。现在按「带 OCCURS（或 ODO）」
  判定；`FieldSpec` 新增 `has_occurs` 记录是否真的写了 OCCURS，手建树仍可用
  `occurs > 1` 或 `occurs_depending_on` 表达。

### Fixed — 合法输入被拒 / 非法输入被接受

- **裸 `SIGN` / `SIGN IS`**（以及 `SIGN IS VALUE 1`）被接受并静默按默认
  TRAILING：现在与裸 `SEPARATE` 同口径解析期拒绝，`LEADING` / `TRAILING`
  是必需词。
- **合法的行首小数 `VALUE .5` / `VALUE -.5`** 被词法层拆成语句终止符与数字：
  现在 `.` 后紧跟数字按小数开头，`-.5` / `+.5` 同样接受。
- **自由格式行首 6 位以上数字字面量被误判为定长格式**：定长信号改为「前 6 列
  全数字且第 7 列是合法指示符（空白 / `-` / `*` / `/` / `D`）」，换行书写的
  `123456789012.` 不再把整份文件截成列 8 起。
- **88 条件名的 VALUE 列表遇到未知 token 静默 break**：拼错的 `THUR 'Z'`
  原先被 `skip_to_dot` 吞掉、`ConditionName.values` 静默只剩 `'Y'`；现在解析期
  报出意外 token，正确的 `THRU` 仍解析成两个条目。
- **ODO 目标校验缺口**：目标可以是表项自身、表项内部项、含自身 OCCURS 的表项、
  `PIC X` 文本、编辑型、带小数或 COMP-1/2；parse 与 layout 接受，decode 却把
  文本数字当计数或到运行期才报不相干的错。现在解析期要求目标是不带 OCCURS 的
  无小数数值基本项。
- **REDEFINES 未校验层号相同**：`10 H` 下的 `08 Y REDEFINES H` 被接受并共享
  字节；现在按「同父 + 同层」判据拒绝，并区分「同名但层号不同」的诊断。
- **FILLER-only OCCURS 组绕过摊平预算**：`OCCURS 2000001` + FILLER 因 `leaves`
  不增长而通过，随后 `sync_summary` 按 occurrence 物化 200 万份。现在总预算把
  FILLER（含祖先组倍数）计入，`sync_summary` 改为「代表 + 倍数」算术累计。
- **手建 PicClause 自洽判据的漏口**：`digits=0, scale=0` 时不再跳过
  `storage_digits` 检查；Edited 的空 `pic_text` 不再产出 0 字节字段。

### Fixed — JSONL / CLI / 报表

- **`__nibbles` / `__float_hex` 的裸名回退命中所有 OCCURS 元素**：解析层按
  `field.name` 逐个查找，导致首个元素给出下标键后，裸名又被第二个元素消费，
  exit 0 静默写出错误字节。现在裸名只在摊平后的第一项且没有显式下标键时作为
  后备（与 `field_value` / `only_first_indices` 同源）。
- **错误消息回显用户键名 / 数值原文未转义**：JSONL 违反键 / 重复键 / 非法数值
  文本里的 ESC 与换行原本原样进 stderr，可伪造第二条诊断行。现在 JSONL/encode
  的消息与 CLI 诊断出口都转义 C0 / DEL / C1 为 `\xNN`。
- **`verify` 在混合 ODO 长度上谎报所有尾字节都在 copybook 之外**：结论句现在
  按覆盖长度区间输出 `first A to B byte(s) … trailing C to D byte(s)`；等长时
  保持原句。
- **表格宽度把 U+3099/U+309A 等组合符算成 2 列**：补齐零宽区间（正好在宽区间
  之前判定），并补齐 U+0EB4..0EBC、0x0F71..0F84、0x1160..11FF、0x1CD0..1CFF 等。
- **表格漏转义 C1 控制字符**：`escape_cell_controls` 与 `escape_control_for_message`
  的判据扩到 U+007F..U+009F，PIC N 里的 U+0085 / U+009B 不再以原始 UTF-8 写进
  表格正文。

### API / Docs

- `FieldSpec` 新增 `has_occurs : Bool`（值语义变更，0.x 允许）：区分
  `OCCURS 1` 与「未写 OCCURS」。既有 `FieldSpec` 字面量构造点需补该字段。
- `README` / `API.md` / `SCOPE.md` / `FIDELITY.md` / `INVARIANTS.md` 同步
  上述契约：精确舍入的适用范围、ODO 目标类型、浮点文本拼写、旁路裸名第一项、
  `verify` 区间结论、表格 C1 转义、版本 0.1.21。
- 新增 `src/float_exact.mbt`（BigInt 一次舍入）与 `src/review18_*.mbt` /
  `cmd/copybook/review18_cli_wbtest.mbt` 回归 19 条；1448 → 1467。

## [0.1.20] — 2026-12-14（第五轮评审 · oracle 复核）

这一轮首次用**外部 oracle** 复核数值与码表层（Python 的 `cp037` 编解码器、`utf-16-be`、
`struct` 与 `fractions.Fraction`），并把上一轮列进「无法裁决」的手建布局与 `parse_pic_clause`
一项项收口。cp037 全表 256 项双向 0 差异、HFP 抽样 0 差异；修掉 13 条，测试 1419 → 1448。

### Fixed — 静默错值（都是外部 oracle 抓出来的）

**`Decimal → COMP-1/COMP-2` 的转换偏差 1 ulp**：旧实现用 `pow10` 循环累乘 `10.0`，
scale ≥ 23 起引入中间舍入：

```
Decimal::from_parts(1, 23) + IEEE COMP-2  →  3b282db34012b252（旧）
JSONL 文本 "1e-23"                         →  3b282db34012b251（对，Python Fraction 也是这个）
```

同一数值走「Decimal 单元格」与「JSONL 数字」两个入口字节不同。现在转成规范十进制
文本交给 `@string.parse_double`（正确舍入），`decimal_float_scale_test` 的边界断言同步更新。

**`numeric-edited` 字段收到数值单元格时按普通字符串左对齐**：`PIC ZZZ9` + `{"R.A":123}` →
`F1 F2 F3 40`（"123 "）；合法的编辑图像是 `40 F1 F2 F3`（" 123"）。`PIC +9(3)` + 123 → 缺 `+`；
`PIC 9(3)CR` + -123 → 缺 `CR`。编辑型是**纯文本路径**，现在数值单元格报 `TextNotEncodable`
（`field 'R.A' is numeric-edited and accepts only a text cell`），往返不受影响（decode 产出 Text）。

**`BLANK WHEN ZERO` 有符号字段收到负零写 `F0 F0 D0` 而不是全空格**：`{"R.A":-0}` →
`F0 F0 D0`；无符号字段同值 → `40 40 40`，两个入口相反。现在手写/API 的 -0 一律写空格；
decode 得到的非空格零形态（`F0F0D0`/`F0F0F0`/`F0F0F060`）仍原样写回（SIGN SEPARATE 的零
不论正负都置哨兵）。

### Fixed — 拒绝合法 / 报告撒谎

- **38 位系数上限改到 scale 对齐之后判**：`PIC 9(31) COMP-3` 收 `1.000…0`（39 位，数值是 1）
  被拒；`align_scale` 自己都能丢掉全零低位。现在 number 与 string 两种输入同结论。
- **COMP-2 的 IEEE 有限字面量上溢**报 `cannot parse '1e309' as a float`（number 形态还把
  310 位原文整个印出来）；COMP-1 上同样的输入报的是 `overflows COMP-1`。现在
  `value overflows COMP-2 (|v| > 1.7976931348623157e308 …)`。
- **`JUSTIFIED LEFT` 在数值/编辑型/组项/COMP-1 上被接受且静默忽略**，而 `JUSTIFIED RIGHT`
  解析期拒绝 —— 同一条 IBM 规则只修了一半。现在两边同判据拒绝。
- **`parse_pic_clause`（pub）拒绝小写 PIC**，而 `parse_copybook` 接受（COBOL 的 PIC 大小写
  不敏感）：`parse_pic_clause("x(3)", …)` 报非法字符。现在转 ASCII 大写后解析；API.md 补了
  它的三参数语义（`line`/`column` 只是 SyntaxError 位置前缀）。
- **过期 `LayoutIndex` 的假 None**：指纹只看首/中/末，换掉中间字段的 path/name 后
  `find("R.ZZ")` 返回 `None`（清空索引则 `Some`）。现在所有查表 miss 后回退 `find_linear`。

### Fixed — 手建布局（上一轮「无法裁决」中可判定的部分）

- **`FieldSpec` 组级 `SYNC` 在 `compile_layout` 里继承**：手建树与 parse 树 len/offset 一致。
  `group_usage` 仍不被 `compile_layout` 读取 —— parse 产物已把继承值填进每个叶子，手建现场
  无法区分「显式 Display」与「默认 Display」；API.md 写明了这一边界。
- **手建 `occurs > 1` 的渲染与旁路键**：`render_jsonl` / `render_table` 按 `PATH(i)` 逐元素
  展开（原来只查 `field.path`，值全丢成 `<null>`），`__nibbles` / `__float_hex` 也按元素键
  匹配。
- **render 跳过越界字段**：`occurs = 0` 的手建布局上五条 codec 入口报 `FieldOutOfBounds`，
  两个 renderer 却渲染出值。现在越界字段不写键、不生成列（render 无错误通道，docstring 写明）。

### Docs

`InvalidNational` 的「奇数字节」触发不可达（PIC N 宽度恒偶、宽度守卫先报 `FieldOutOfBounds`）；
EBCDIC `0x00..0x3F` 是 C0(32) + C1(31) + DEL(1) 不是纯 C0；`JUSTIFIED RIGHT` 全空白字段 decode
返回 `""`（「不 trim」的全空白例外）；`decode_record_ordered` 的列数按 `occurs` 展开后计。

## [0.1.19] — 2026-12-14（第四轮评审 · 换面）

前三轮审的是「同一份布局在两个入口上给出相反结论」。这一轮**换面**：审那些从未被
专门看过的维度 —— 公开 API 表面（mbti / 文档 / 行为三方一致）、错误体系（可达性 /
类别 / 位置）、性能与资源、跨后端差异、字段级文档、以及全部入口两两配对的一致性矩阵。
修掉 24 条，测试 1332 → 1419。

### Fixed — 静默错值（本轮最贵的三条）

**含 ODO 的 copybook 上 `--float-mode ieee` 完全无效**：`compile_layout_with_counts`
（运行期按 ODO 计数重编译布局的那个函数）在收尾写死 `float_mode: Hfp`。于是同一份
带 `COMP-1` 的布局，只要里面有 `OCCURS DEPENDING ON`：

```
--float-mode ieee  + {"R.N":1,"R.T.F1(1)":1.5}  →  41 18 00 00（HFP）
同字段去掉 ODO                                   →  3F C0 00 00（IEEE）
decode 同一串 41 18 00 00                         →  0.046875
verify 同一份文件                                 →  byte-identical roundtrip, exit 0
```

两侧同错所以 `verify` 是绿的。现在三个入口（decode / encode / render_jsonl）的重编译
都带上 `layout.float_mode`。

**多个 `01` 的隐式重定义在数据面不当视图**：`01 R1. 05 A PIC X(2). 01 R2. 05 N PIC 9(2).`
是 IBM 的隐式重定义（文档一直这么写），但布局层只把游标归零，既不分配
`redefine_group` 也不置 `is_redefining`。后果：

```
encode {"R1.A":"AB"}  →  F0 F0（把主视图字节覆盖成零，exit 0）
decode C1 C2          →  record 0: invalid numeric at offset 0（整条报错）
```

显式 `REDEFINES` 的同形态是「视图失败置 Null、encode 跳过」。现在第 2 个及以后的
`01` 与显式 `REDEFINES` 登记进同一张表，两条路径行为一致。

**超范围指数在 JSONL 入径被换成 double 文本，非零值静默写成 0**：

```
{"R.A":1e-4095}（PIC 9(3)V99）→ exit 1  value has more fractional digits than the field allows
{"R.A":1e-4096}                → exit 0  写 F0 F0 F0 F0 F0（0.00）
```

指数超过展开上限时旧代码回落到 `format_json_number(parse_double(...))`，而
`parse_double("1e-4096")` 是 0。现在展开失败时保留**原文**，交回 encode：定点字段报
`cannot parse '1e-4096' as a decimal number`，浮点字段命中 0.1.17 立的「非零字面量塌成
0 一律报错」守卫，字符字段则原样保留 `1e-4096`（以前变成 `0`）。

### Fixed — 崩溃（wasm 上 trap 即崩）

| 入口 | 旧行为 |
|---|---|
| `hfp_decode_short` / `hfp_decode_long` 收 0/1/3/7 字节 | 越界读 → `RuntimeError`；现在返回 `0.0`（内部调用点已先判长度） |
| `DecodeError::RecordRemainder(_, 0, _).to_display()`（`Show` 同源） | 除零 → `divide by zero`；现在只说「不是 0 的整数倍」 |
| `Decimal::to_string` 的 `|scale|` 接近 Int32 两端 | `±2147483647` → `unreachable`；`Int32::MIN` → `-scale` 回绕、静默返回错值；`2e6` → 真的分配 200 万字符。现在 `|scale| > 4096` 印 `<Decimal scale N out of range>`，且 `render_jsonl` 把它写成 JSON 字符串（不是非法 JSON） |

### Fixed — 两个入口给相反结论

- **`decode_records(layout, b"", n)` → `Ok([])`**，而 `decode_record(l, b"")` → `Err(record too short)`，
  API §4 的残缺口径表也要求 `total < record_length → RecordTooShort`。现在 `RecordTooShort(n, 0)`；
  `record_length <= 0` 改用新变体 `InvalidRecordLength`（以前借用 `RecordTooShort`，
  把「参数非法」说成「记录太短」）。
- **`decode_record_ordered` 的列数按运行期布局给**，而文档承诺「恒等于 `layout.fields`」。
  ODO 收缩时数组直接变短、下标整体前移：`CNT=1` 的记录 `[1][A][T]`，按下标 zip 会把
  `TAIL` 的值读成 `R.T.X(2)`。现在按静态列回填、运行期不存在的元素置 `Null`。
- **`roundtrip_check` 对 ODO 记录返回 `Ok(Some(9))`**：cover 取静态上界，`Some(9)` 是
  「第一个不同字节的偏移」——而那条记录只有 0..8。CLI 侧 0.1.18 已按实际长度夹取，
  库层没跟。现在 `Ok(None)`。
- **表格里 `Null` 与空串都印空白**，而两者的 encode 结果相反（`null` 写默认零/空格、
  空串在填空字段上被拒）。现在表格印 `<null>`。
- **COMP-1/COMP-2 的 `Text` 单元格**：一次 parse 之后，表格印展开式
  `0.00000000000000020852572085883626`、JSONL 印指数式 `2.0852572085883626e-16`（列宽 22→34）。
  现在两处都走 `format_json_number`。
- **`render_jsonl` 静默丢掉 ODO 富余元素键**：行 `{"R.CNT":"0","R.T.X(1)":"Q","R.TAIL":"T"}`
  渲染成 `{"R.CNT":0,"R.TAIL":"T"}`（Q 消失），而 `render_table` 仍印 Q、`encode_record`
  报 surplus 错误 —— 同一行三个结论。现在按原值写出，让 encode 用它已有的报错拒绝。
- **手建 `occurs > 1` 布局的 JSONL 拒收 `R.A(1)`**（并「建议」用户改写成正是它自己拒收的形态），
  于是 `decode → render_jsonl → parse → encode` 把三个元素全丢（`C1 C2 C3` → `40 40 40`）。
  现在逐元素键被接受（`R.A` 仍兼容，写第一项）。

### Fixed — 报告与诊断

- **ODO 计数越界消息把表项的行号挂在对象名后面**：`(object 'R.CNT', line 6)` 而 `CNT` 在
  第 5 行。现在指对象的声明行。
- **NATIONAL 代理对错误在 encode 侧落进 `InvalidNumeric`**（decode 侧是 `InvalidNational`）：
  `invalid numeric at offset 0: invalid UTF-16 surrogate pair`。现在两侧同类别、同文案前缀。
- **CLI `encode` 的第二阶段错误不带行号**：一万行的文件里
  `encode: invalid numeric at offset 0: value 9999 has 4 digits, field holds 3` 指不出哪行
  （解析阶段与 `decode`/`verify` 都带）。现在 `encode: line 2: record 1: …`。
- **JSONL 坏 JSON 只剩 `invalid JSON`**，而底层异常本来就带 `Invalid character '}' at line 1,
  column 13`。现在带位置。
- **wasm-gc 上 `decode --format jsonl --record-length N`（N 大于实际布局）把唯一的「尾部字节
  被丢弃」告知整条压掉**：exit 0、正文里什么都没有、JSONL 里也没有承载键（空洞字节有
  `__tail_hex`/`__filler_hex`，这条没有），16 字节文件被悄悄写成 10 字节。现在直接拒绝
  输出（`exit 2`）——「丢掉字节」不属于可以压掉的提示。
- **`layout_sync_inert_warning([])`** 以前拼出一句 `WARNING: 0 group item(s) … : .`，现在返回空串
  （与 `layout_sync_warning_for` 同口径）。

### Changed — 手建布局的判据与性能

- **手建 `PicClause` 的宽度一致性**：`{category: Numeric, digits: 5, storage_digits: 0}` 以前被
  接受成 **0 字节**（`COMP-3` 给 1 字节），报告照印 `9(5) DISPLAY`；`Alphanumeric` 的负宽度
  （`-1`）也能进布局。现在 Numeric 要求 `storage_digits == digits + scale`（尾随 P 另算）、
  其余类别同走 `checked_pic_width`。
- **`RecordLayout::find` 加索引**：2000 字段上裸名命中 `0.624 ms → 0.3 µs`、未命中
  `1.505 ms → 56 µs`、精确命中 `0.155 ms → <0.5 µs`（wasm release，2000 字段表）。四步语义不变。
- **`decode_records` 默认只挂空洞字节**（`__tail_hex`/`__filler_hex` + `*_gap`），不再给每行
  复制整条 `__record_bytes`：40004 B 记录 × 5000 行，进程峰值 1360.8 MB → 1159.8 MB
  （−201 MB），输出 JSONL 逐字节相同。单条入口仍是整条 `__record_bytes`；
  `whole_record_bytes? = true` 可退回旧行为。
- **JSONL 重复键判重改走 `@json.parse` 的 `reject_duplicate_keys`**：每行不再多一遍整行扫描，
  5000 行 × 20 字段端到端 −9~11%；行为不变（含 `"__n\u0069bbles"` 与 `"__nibbles"` 判重）。

### Added — 公开 API

- `compile_layout_with_counts(specs, counts)`（原私有）与 `compile_layout_with_counts_mode(specs, counts, float_mode)`。
- `LayoutIndex` 结构 + `RecordLayout.index`（`find` 的缓存索引；手建布局可留空，`find` 会回退到线性扫描）。
- `DecodeError::InvalidRecordLength(Int32, Int32)`。
- `decode_records(..., whole_record_bytes? : Bool)`。

## [0.1.18] — 2026-12-13（第十四轮评审 · 深水第二轮）

第一轮修完 21 条之后，同一天又开了一轮**深水**：七个面（parser 深水、PIC/编辑型全符号面、
布局几何组合、decode 侧、fuzz 不变量、CLI 深水、文档全量对拍）重新侦察，本轮把
**上一轮「记录不改」的四条里三条修掉、第四条维持并补测试锁住**（见 §Records），另外修了 18 条新缺陷。测试 1187 → 1332。

这一轮的形状和上一轮不同：上一轮是「报告自己跟自己矛盾」，这一轮是**同一份布局
在两个入口、或两条路径上给出相反结论**：

| 一处 | 另一处 |
|---|---|
| `encode` 写出 6 字节、`exit 0` | `decode`/`verify` 读不回同一串（`field 'CNT2' out of bounds`） |
| `layout` 印 `NOTE: … re-derive the actual element count` | `decode` 报 `object 'R.G.CNT' … is not present in the layout`（真实路径 `R.CNT`） |
| `decode_record` → `Ok`（视图 `Null`） | `decode_record_ordered` → `Err invalid EBCDIC byte`（连 `examples/redefines.cpy` 都解不动） |
| `decode` 报 `record 0: record too short` | `verify` 同一命令行报 `data length 18 is not a multiple of record length 5` |
| SYNC 逐行全 `already aligned`、零 `HOLES` | 汇总 NOTE 说 `slack bytes are inserted … they surface as hole segment(s)` |
| `--format table` 印 `0` | 同一条记录的 JSONL 是 `-0` |

### Fixed — 静默错值 / 静默丢数据

**`--out` 用 8.3 短名指向输入文件时静默覆盖**（丢文件级的第五次）：

```
encode --copybook r.cpy --json rows_for_alias_repro.jsonl --out ROWS_F~1.JSO
→ exit 0，rows_for_alias_repro.jsonl 22 字节被覆盖成 6 字节
```

词法判据只能比字符串，短名与长名是两个不同的字符串；wasm/js 上没有 `GetLongPathName`。
判据补的是**内容同一性**：目标已存在、且内容与 `--json`/`--copybook` 逐字节相同 ⇒ `exit 2`
不写（覆盖 8.3 短名、硬链接、符号链接）。这是三个后端都成立的唯一判据；代价是「真要用
相同内容覆盖另一个文件」也会被拦，属既定取舍（多拦一次只需换路径，漏拦是丢文件）。

**`88` / `66` 条目缺句点时静默吞掉下一个数据描述项**：

```cobol
01  R.
    05  A PIC X(2).
    88  FLAG VALUE 'Y'          ← 少了句点
    05  B PIC X(2).
    05  C PIC X(1).
```

`layout` → `exit 0`、`LENGTH: 3`（正确 5）、字段表只有 `R.A` 与 `R.C` —— **B 整条消失、
C 的偏移从 4 挪到 2**，`encode` 照写 3 字节。同一个解析器对普通数据项的缺句点是硬拒。
现在报「条目缺少句点」并点名级别号。

**`OCCURS … DEPENDING ON` 的目标不在表的同一父项下时，`decode`/`encode`/`verify` 全拒**：

```cobol
01 R.
    05 CNT PIC 9(1).
    05 G.
        10 T OCCURS 0 TO 3 TIMES DEPENDING ON CNT.
            15 A PIC X(1).
    05 TAIL PIC X(1).
```

`layout` 成功并承诺运行期重算；`decode` 报 `object 'R.G.CNT' … is not present in the layout`
—— 那个路径在布局里不存在（真实是 `R.CNT`）。根因：运行期用「ODO 项的父前缀 + 对象名」
拼路径，只在「计数器是表的同级兄弟」时成立。现在交给 `RecordLayout::find` 解析。

**变址的 ODO 目标被接受，`encode` 写出 `decode` 读不回的字节**：计数器跟在含 ODO 的项之后
（或位于外层 `OCCURS` 之内）时，它的偏移随前一张表的实际长度浮动。IBM 明确禁止
（`OCCURS DEPENDING ON clause`：object 不能 variably located）。现在解析期拒绝并点名原因。

### Fixed — 声明被静默吞掉

| 输入 | 旧行为 | 现在 |
|---|---|---|
| `88 F VALUES ARE 'Y' 'N'.` | 值列表为空（`nvals=0`），`exit 0` | 与 `VALUE IS` 等价解析；`88 F.`（无 VALUE）报错 |
| `88` 的 parent | 指向「上一次的基本项」——跨组、跨 `01`，甚至空串 | 指向紧邻前一项的**完整路径**（可以是组项） |
| `05 G VALUE 'ABC'.`（组项） | 接受并保留，消费者读到一个没有语义的默认值 | 解析期拒绝（与组项上的 `JUSTIFIED`/`BLANK WHEN ZERO` 同口径） |
| `05 A PIC 9(3)- SIGN IS TRAILING.` | 接受、零效果（落盘与不写 `SIGN` 逐字节相同） | 解析期拒绝：编辑型的符号位置由模式串表达 |
| `PIC Z9P9` / `PIC $$` / `PIC V` / `PIC 9.99,99` | 全部接受（`Z9P9` 的 `P` 夹在数字位之间、`$$` 印成 `EDITED(0)`） | 位置判据补齐：`P` 在最左/最右、数字位 ≥1、逗号在小数点左、`+`/`-` 一段且在最外端 |

### Fixed — 合法输入被拒

**限定名**（`REDEFINES R.G.A`、`DEPENDING ON R.G.CNT`、`66 … RENAMES R.G.A`）以前被拒，
报错还是 `期望数据描述项（以级别号开头），得到 标识符 'G'` —— 名字里的点被当成条目终止
句点。现在接受点分名，并把「名字里的点」与「终止句点」分开。

### Fixed — 两个入口 / 两条路径互相矛盾

- **`decode_record_ordered` 对 REDEFINES 记录整条报错**，而 `decode_record` 返回 `Ok`
  （视图 `Null`）：项目自己的 `examples/redefines.cpy` 也解不动。现在两者逐值一致，
  严格语义只留在 `decode_record_strict`。
- **`decode` 用记录级错误替换文件级错误**：`--record-length 5` + 18 字节数据时
  `decode` 报「第 0 条记录太短」、`verify` 报「长度不整除」。现在按错误构造子分流。
- **`RecordLayout::find` 的查询域与 `fields` 不一致**，而且叶级/组级 `OCCURS` 方向相反
  （组级 `find("R.T.A(1)")` → `None`、叶级 `find("R.A")` → `None`）。现在写成四步规则：
  精确 `fields` → 不带下标时取第一个元素 → 精确 `all_fields` → 名字/后缀匹配。
- **SYNC 汇总 NOTE 谎称插入了 slack**：逐行全是 `already aligned`、报告零 `HOLES` 时，
  NOTE 仍说 `slack bytes are inserted … they surface as hole segment(s)`。`SyncSummary`
  新增 `inserted_slack`，NOTE 按实际值分两支措辞（CLI 的 stderr 也改用它）。

### Fixed — 报告撒谎

- **浮点 `-0`** 在 `--format table` / `to_display` / `Show` 上塌成 `0`（JSONL 一直是 `-0`）。
- **TYPE 列的编辑型**：`ZZ9`、`ZZ9.99-`、`9(3)CR`、`$$,$$9.99` 全印 `EDITED(n)`
  （`$$,$$9.99` 还印成 `EDITED(1)`）。现在回放源模式串，四个字段两两不同。
- **ODO 上的 `--record-length` = 静态上界**：`decode` 零提示丢字节、`verify` 报越界的
  `byte mismatch at offset 9`。现在警告与覆盖区间都用「该记录实际的布局长度」。

### Fixed — 库层幂等（fuzz 发现）

- **`render_jsonl` 在 parse 之后丢掉 `__filler_hex` / `__tail_hex`**：`decode → render →
  parse → render` 第二次输出少两个键，再喂回 `encode` 会静默改字节或被拒。
- **数值类型翻转**：无符号 zoned / COMP / COMP-5 经一次 parse 再 render，从 JSON number
  变成字符串。现在按 PIC 类别分派，字符类与编辑型仍是字符串。
- **ODO 重编译失败时编造 `null` 键**：`render_jsonl` 回落到静态上界布局，输出记录里
  不存在的 `ARR(2)`/`ARR(3)`，把这一行喂回 `encode` 直接报错。

### Records — 上一轮「记录不改」的四条：三条收口、一条维持

1. **重复 JSON 键**：`{"a":1,"a":2}` 从 last-wins 改为**解析期拒绝**（消息给两处字符位置）；
   嵌套对象同样拒绝，数组内各对象独立一份键表，键按原文比较。
2. **组级 `OCCURS` 里的 FILLER**：`affected_leaves` 按祖先前缀的展开倍数计（`OCCURS 3` + FILLER
   → 3，两层 `2×3` → 6；叶级 `OCCURS` 不重乘）。NOTE 口径写进文档：数的是「被对齐的基本项
   （含不进数据面的 FILLER）」，可以大于表里可见的标注行数。
3. **`SIGN` 的裸 `SEPARATE`**：按 IBM 的 `SIGN [IS] {LEADING|TRAILING} [SEPARATE [CHARACTER]]`
   收窄 —— 裸 `SEPARATE` 与错序 `SEPARATE LEADING` 一律拒绝（以前前者被接受并 `+1` 字节）。
4. **`OCCURS 1 TO 5 TIMES`（不写 `DEPENDING ON`）**：维持「按上界展开」的兼容读法
   （GnuCOBOL / Micro Focus 接受定长上界），本轮补测试把这条口径锁住并在代码里写明理由。

### Fixed — 收敛复核（同一天第三次侦察，7 条）

第二轮修完之后又跑了一轮独立复核（大样本 fuzz + 「反打本轮新代码」+ 文档二次对拍），
找出来的都是**修复自己的边上**留下的洞：

- **`find` 的裸路径只补一层 `(1)`**：`05 G OCCURS 3. 10 F OCCURS 2. 15 X PIC X(1).` 上
  `find("R.G.F")` 返回 `None`，而 `encode_record` 对同一个裸路径是认的（写到第一个元素）——
  同一路径两个入口一个认一个不认。现在剥掉**全部**尾随下标再比，并且不再把
  `R.G.F(1)` 这种「部分下标链」的摊平残片当成记录键。
- **SYNC NOTE 只做了「全插 / 全不插」两支**：混合布局（B 前插了 1 字节、C 本来就对齐）
  仍对「each such item」宣称插入，被同一份报告的逐行标注当众反驳。现在有第三支，
  按 `inserted_slack` 与 `affected_leaves` 两个真实计数写。
- **`decode` 把记录级 `record too short` 判成文件级**（上一轮 C3 修过头）：ODO 上
  `layout_len` 是静态上界，一条记录按自己 count 需要 6 字节时判据恰好成立，于是
  `decode` 报「没有记录号」、`verify` 报 `record 1`。现在只有「数据连一条记录都不满」
  才是文件级。
- **`--record-length` 的「每条记录尾部 N 字节」取自第一条记录**：混合长度数据上，
  那句「the trailing 4 byte(s) of each record … are skipped on decode」被紧跟的
  `V(2)…V(5)` 直接否定。现在按逐条实际长度给区间（全相等时与旧文案逐字相同）。
- **`SIGN LEADING SEPARATE CHARACTER SEPARATE` 的第二个 `SEPARATE`** 被报成「缺少
  LEADING 或 TRAILING」—— 用户第 13 列就写着 `LEADING`。现在走 `reject_duplicate_clause`。
- **重复 JSON 键只比源文本**：`{"__nibbles":{…},"__n\u0069bbles":{}}` 既不算重复也不报错，
  后一份空对象把 `sign` 声明整体替换掉、`exit 0`（与「整行没写 `__nibbles`」逐字节相同）。
  现在按 JSON 语义**解码后**比较名字（`\u0042` ≡ `B`），消息印解码后的名字。
- **ODO 目标可以是 level-77 stand-alone 项**：`77 CNT` 的字节既不被 decode 读也不被
  encode 写，`layout` 自己的两条 NOTE 互相拆台，`decode` 与 `verify` 对「decode 成功
  没成功」给互斥结论。现在解析期拒绝。

三轮合计：**39 条代码缺陷 + 3 条记录项收口 + 7 条收敛修复 + 7 条文档契约**，
测试 1095 → 1332。

## [0.1.17] — 2026-12-13（第十四轮评审）

这一轮**六个面并行打**（lexer/parser、layout+output、decode/encode/hfp、jsonl 旁路、
CLI、文档契约），每个面在独立克隆里从零读代码、先做可复现样例再判真假。
结果：**21 条修掉**（18 条代码 + 3 条「文档撒谎」）外加 4 条契约对齐，另有
**4 条记录不改**（见末尾）。测试 1095 → 1187。

最贵的一条是**丢文件**：`encode --out "rows.jsonl "`（尾随空格）或
`--out rows.jsonl.`（尾随点）与 `--json rows.jsonl` 是同一个文件，判据没归一，
于是上游唯一的 JSONL 产物被原地覆盖成二进制，`exit 0`、`stderr` 空。
同一族在 `0.1.13`（撞输入）、`0.1.14`（大小写）、`0.1.16`（中段 `.`、相对 vs 绝对）
各补过一次 —— 这已经是第四次，所以这次补的是**Win32 语法层**（分量尾随点/空格、
`\\?\` 前缀、盘符相对），而不是再枚举拼写。

第二贵的一组是**非零值被静默换成 0**：`{"R.F1":1e-400}` 写 `00 00 00 00`、
库层 `Decimal::from_parts(1, 309)` 把可表示的 denormal `10^-309` 塌成 `+0`
（同一份代码对 `1e-309` 却报下溢）。两条都改成报错/保真。

### Fixed — 静默错值 / 静默丢数据（`exit 0`、零提示）

**`--out` 与输入的同一文件判据漏 Win32 归一，静默覆盖输入**：

```
encode --copybook r.cpy --json rows.jsonl --out "rows.jsonl "   → exit 0，rows.jsonl 21 → 4 字节
encode --copybook r.cpy --json rows.jsonl --out rows.jsonl.     → exit 0，同上
encode --copybook r.cpy --json rows.jsonl --out "\\?\D:\…\rows.jsonl" → exit 0，同上
```

现在三条都 `exit 2`（`--out '…' is the same file as --json '…'`）且一个字节都不写；
盘符相对形式 `D:name` 在与 CWD 不同盘时直接拒绝写（身份判不出就不动文件）。
回归：`cmd/copybook/review14_out_path_win32_wbtest.mbt`。

**非零浮点字面量塌成 `+0` 被写成全零字节**：

```
{"R.F1":1e-309}  → exit 1  value is smaller than the smallest IBM HFP magnitude (2^-260)
{"R.F1":1e-400}  → exit 0  写 00 00 00 00（旧行为；1e-324 / 1e-325 / 330 位小数同）
```

同一字段、同一类输入（非零但小于可表示下限）两个结论，静默那条把值换成 0。
现在两侧都报错：`…: the literal is nonzero but rounds to zero before IBM HFP encoding`，
`--float-mode ieee` 报 `smallest IEEE binary64 magnitude (2^-1074)`。
回归：`src/review14_c1_float_literal_collapse_test.mbt`。

**`Decimal` 的极端 `scale` 短路把可表示的值也塌掉**：`from_parts(1, 309)` 的真值
`10^-309` 在 IEEE binary64 里是**可表示的 denormal**（最小约 `4.94e-324`），旧实现
`scale > 308 → 0.0` 写成 `+0`、`scale < -308 → +Inf` 写成 `+Inf`，两者都 `exit 0`。
现在按 300 一档分块缩放：`|scale| <= 308` 的舍入一位不变，`309` 落成真 denormal，
真超出 binary64 值域（`2000000000`、`-309`、`Int32::MIN`）报错。
回归：`src/decimal_float_scale_test.mbt`（旧断言锁的是那个错值，已改）。

**符号半字节 `0xB`（B，负号）在两条路上被区别对待**：

```
PIC 9(3)            + {"__nibbles":{"R.B":{"sign":13}}}  → exit 1（正确）
PIC 9(3)            + {"__nibbles":{"R.B":{"sign":11}}}  → exit 0，写 F0 F0 F0（声明被丢）
PIC S9(3)、本行没给值 + {"__nibbles":{"R.N":{"sign":11}}}  → exit 0，写 F0 F0 C0（B 掉成 C）
```

`decode` 自己把 `0xB` 算负号并写进 `__nibbles.sign`，守卫却只认 `0xD`。现在
「负号半字节 = B 或 D」是同一条判据，三处共用；无符号字段的拒收文案也改对了 ——
`decode` 对无符号 `PIC 9(3)` 能产出 `10 (A) / 12 (C) / 14 (E) / 15 (F)`，
旧文案却写「12 和 15」。回归：`src/review14_c2_sign_nibble_b_test.mbt`。

### Fixed — 声明被静默吞掉、几何因此错位

| 输入 | 旧行为 | 现在 |
|---|---|---|
| `PIC X(5) JUSTIFIED RIGHT JUSTIFIED LEFT` | 后者覆盖，落成左对齐（与不写子句逐字节相同） | `重复的 JUSTIFIED 子句`，`exit 1` |
| `PIC 9(3) BLANK.` / `BLANK WHEN.` | 当成完整 `BLANK WHEN ZERO`，零值从 `F0F0F0` 变全空格 | `BLANK 子句不完整`，`exit 1` |
| `PIC Z(3) COMP-3.` | `USAGE` 静默忽略，报告 TYPE 列却印 `COMP-3`，宽度按文本 3 | `不能配 USAGE COMP-3`，`exit 1` |
| `PIC A(2)P(3)` / `PIC X(3)V` / `PIC SX(2)` | `S`/`V`/`P` 静默丢弃，字段变窄、其后偏移整体前移 | `S / V / P 只能出现在数值类 PICTURE 里`，`exit 1` |
| `OCCURS 1 TO 5 TIMES DEPENDING ON CNTT`（拼错） | `layout` 按上界静默展开并承诺运行期重算；`decode`/`encode` 报 `invalid numeric at offset 0`（指向一个合法字段） | 解析期 `DEPENDING ON 目标 'CNTT' …不存在`，附最接近的可用名字，`exit 1` |

前四条与 `0.1.10` 收掉的六种子句重复是同一类：**接受一个用户没写全/写不下的声明，
再让它在字节层凭空生效**。回归：`src/review14_parser_clause_test.mbt`、
`src/review14_parser_odo_test.mbt`。

### Fixed — 合法输入被拒

- **自由格式里行首的负数 `VALUE` 字面量**：`05 A PIC S9(3) VALUE` 换行 `-5.` 被当成
  「续行符 `-` 用在列 7 以外」拒收，而同一个 `-5` 写在同行、写 `+5`、写成定长格式都通过。
  现在 `-` 后面紧跟数字即交回字面量词法（`-` 后面是空格/行尾仍是续行标记错误）。
- **`--help` 只在第一个 token 生效**：`layout --copybook r.cpy --help` 报
  `unknown option '--help'`；而 `layout --help --copybook=r.cpy` 又静默忽略后者。
  现在 `--help` / `-h` / `help` 在**任意键位**上都打印该子命令用法并 `exit 0`，
  值位（`--copybook --help`）与 `--` 之后仍是错误。
- **41 位数字进字符字段**：`PIC X(45)` 喂 `1234…`（41 位）被按「`Decimal` 装不下 38 位」
  拒收，理由是假的（该字段走纯文本路径），同一串加引号却能过。现在只有走定点十进制的
  字段拒收，字符类原样落盘。

### Fixed — 报告与自己列出的证据矛盾

- **SYNC 逐行标注**：`A X(3)` + `V REDEFINES A X(4)` + `C S9(4) COMP SYNC` 的 C 说
  `already aligned at offset 4: no slack bytes needed`，而同一份报告
  `HOLES: 1 segment(s), 1 byte(s)` —— 那 1 字节就是 SYNC 插的 slack。组级 `OCCURS` 更
  直接：B(1) 说已经对齐、B(2) 说插了 slack，同一张表零个洞。判据改成「起点前一字节是否
  被**非视图**字段覆盖」后，两处都与自身证据一致。
- **`sync_summary.affected_leaves` 少报**：`05 T OCCURS 3 TIMES.` + `10 B … COMP SYNC`
  报 `1 field(s) declare SYNC`，同一份报告有 3 行标注、`HOLES: 3 segment(s)`；
  叶子级 `OCCURS` 的同形态数 3。现在按**展开后的叶子出现次数**数（FILLER 仍计入）。
- **TYPE 列固定 16 列**：合法的 `PIC S9(10)V9(21) COMP-3`（TYPE 串 35 字符）把 NAME
  挤到第 61 列，同一张表另一行在第 42 列。现在列宽 `max(16, 最长 TYPE 串)`。
- **非 BMP 宽字符**：`PIC N(2)` 里的 🚀 记 1 列，表格数据行比表头多一列。现在 emoji
  区间按 East_Asian_Width = W 记 2 列。
- **解析期错误列号硬写 1**：缩进的 copybook 报 `2:1`、`1:1`，而项目在第 5 列。

### Docs — 三条「读者会据此做错判断」

- `FIDELITY.md` §4 的默认写法表把**有符号** zoned 正号写成 `0xF`（实现是 `0xC`，
  IBM 题解 `PIC S9999 DISPLAY` +1234 = `F1 F2 F3 C4` 也是 `0xC`），而它自称「有测试锁定」——
  那条测试只测了 packed，一个 zoned 字段都没建。表已改，测试补上 zoned 三档。
- `docs/implementation.md` §1 说 `SIGN … SEPARATE` 对**任意** PIC 都 `+1`；实际只有
  zoned 数值项 `+1`，COMP 族 `+0`（API.md 自己也是这么写的）。
- `README.md` 把 `0.1.16` 那次修复记作「第十三轮」，其余四份文档与 `git log` 都是第十二轮。

契约对齐：`--format` 的默认值（`jsonl`）补进 API；`--float-mode` 的六种拼写
（`hfp|ibm|hex` 与 `ieee|ieee754|binary`）写进 usage 与报错；wasm-gc 上 Advisory
提示只有「stdout 是机读正文」时被丢弃（其余子命令落 stdout）；`layout` 行数契约补上
组级 SYNC 空声明那一行 `WARNING`。

### Records — 记录、不改（四条）

1. **重复 JSON 键 last-wins**：`{"__nibbles":{坏},"__nibbles":{}}` 后一份覆盖前一份，
   `exit 0`。`core/json` 不报告重复键，要拒绝得自写键扫描；边界已在 `API.md` §6。
2. **组级 `OCCURS` 里的 FILLER 只计一次**：`all_fields` 对组级 `OCCURS` 不展开，
   所以 `affected_leaves` 里 FILLER 那一份不按元素数算。FILLER 从不被逐行标注，
   不产生新的报告矛盾；要彻底一致需布局层把 FILLER 也按元素展开。
3. **`SIGN` 的裸 `SEPARATE` / 裸 `LEADING`**：`SIGN SEPARATE LEADING` 被拒而
   `SIGN SEPARATE` 被接受。仓库内没有 IBM 的 `SIGN` 子句语法图，无法裁决「`SIGN` 本身
   是否必需词」，留待裁定。
4. **`OCCURS 1 TO 5 TIMES`（不写 `DEPENDING ON`）**按定长上界展开：IBM 的变长表格式
   里 `TO` 与 `DEPENDING ON` 成对，GnuCOBOL 则接受定长上界。两种读法都能自圆其说。

## [0.1.16] — 2026-12-13（第十二轮评审）

这一轮**四个面并行打**（parser/lexer、layout+output、encode/decode/jsonl、CLI+文档），
每条 finding 都必须先跑出可复现样例再判。结果：**17 条代码缺陷 + 4 条文档契约漂移**，
全部修掉；另有 3 条**记录不改**（见末尾）。测试 1038 → 1095。
`0.1.15` 当时只提交未发布，本版把它一并发出。

四条最贵的都是**静默**的：一条静默丢值、一条静默覆盖主视图编辑、一条把金额末位
舍掉、一条把上游唯一的 JSONL 产物原地覆盖成二进制 —— 全部 `exit 0`、零提示。

### Fixed — 静默错值 / 静默丢数据（`exit 0`，四条）

**ODO 行里超出运行期 `count` 的元素值被静默丢弃**（`scratch` 实测「EF」消失）：

```cobol
01  ODO-REC.
    05  CNT   PIC 9(1).
    05  ITEMS OCCURS 1 TO 5 TIMES DEPENDING ON CNT PIC X(2).
    05  TAIL  PIC X(2).
```

`{"CNT":2,"ITEMS(1)":"AB","ITEMS(2)":"CD","ITEMS(3)":"EF","TAIL":"XY"}` 一行
`encode` 得 `encoded 1 record(s), 7 bytes`，`EF` 不在产物里，`stderr` 零字节，
`verify` 还报 `byte-identical`。同一个键写成 `ITEMS(6)`（超声明上界）反而 `exit 1`。
根因：`encode_record_with` 重编译出 `actual_layout` 后只遍历它的字段，输入 map 里
「静态有、按本行 count 没有」的普通键从来没人对账（保留键有对账）。
现在显式报 `field 'R.ITEMS(3)' lies outside the runtime OCCURS DEPENDING ON count 2`。
回归：`src/review13_odo_surplus_element_wbtest.mbt`。

**`__float_hex` 把 `null` 的重定义视图物化成 `FloatRaw`，静默覆盖主视图的编辑**：

```cobol
01  R.
    05  M PIC X(8).
    05  V REDEFINES M.
        10  F PIC S9(9) COMP-2.
```

把 decode 出来的行改成 `{"R.M":"ZZZZZZZZ","R.V.F":null,"__float_hex":{…原来那串…}}`
再 `encode`：`exit 0`，落盘还是**旧字节** —— `M` 的编辑与视图的 `null` 一起被丢。
删掉 `__float_hex` 则 `M` 生效，说明旁路键把它俩都劫持了。根因：`jsonl.mbt` 的
`__float_hex` 分支把「缺键 / `null` / 空串」一律物化成 `FloatRaw`，而同文件
`__nibbles` 分支有 `!field.is_redefining` 守卫 —— 两条旁路两套规则。
回归：`src/review13_float_view_null_wbtest.mbt`。

**有效数字超过 38 位的定点字面量经 `Double` 舍入后落盘**：

```
{"R.A":1.234567890123456789012345678901234567890}   → 落盘 …1234567890123456700C
{"R.A":1234567890123456789012345678901234567890}   → 拒收（正确）
```

`parse_decimal_text` 因 >38 位返回 `None`，调用方分不清「不是十进制字面量」与
「是十进制但超域」，于是回落 `Double`：19 位有效数字被改成 17 位、`exit 0`、零提示。
现在显式报 `decimal coefficient would need 40 digits, at most 38 are supported` 并
拒绝该行；指数记法的无损展开不受影响（展开结果不参与 38 位判定）。
回归：`src/review13_decimal_literal_digits_wbtest.mbt`。

**`encode --out` 与 `--json` 是同一文件的另一种拼写时，仍原地覆盖输入**：

```bash
copybook encode --copybook r.cpy --json rows.jsonl --out .\rows.jsonl   # exit 0，267 → 54 字节
copybook encode --copybook r.cpy --json ..\s\rows.jsonl --out D:\…\s\rows.jsonl  # 同型
```

完全同拼写与「只差大小写」都正确 `exit 2`，只有**中段 `.`** 与**相对/绝对同一文件**
漏判。断言判据从裸词法比较换成 `path_identity`：按分量折叠 `.`、相对路径补 CWD、
`..` 纯词法出栈（仍不 `realpath`、不解符号链接 —— 已声明边界）。
回归：`cmd/copybook/review13_out_path_identity_wbtest.mbt`。

### Fixed — 合法输入被拒（三条）

**`VALUE` 的 10..18 位整数字面量被词法层按「级别号安全上限」拒收**：

```
05  A PIC 9(10) VALUE 1000000000.   → 2:27: 数字 '1000000000' 超出 Int32 范围（最多 9 位）
```

同一个数值写成 `VALUE +1000000000` / `VALUE 1000000000.00` / `VALUE '1000000000'` 全部
通过，`88 C VALUE 1234567890.` 同样中招。9 位上限本来只该约束「级别号 / OCCURS 计数 /
PIC 重复次数」，却落在承载 `VALUE` 字面量的同一条分支上。
回归：`src/review13_value_long_integer_wbtest.mbt`。

**定长格式判定漏判两类合法 copybook（序号区 5 位/右对齐；列 7 `/`）**：

```
00100  01 R.          → 1:1: 期望级别号，得到数字 '100'
      / PAGE          → 1:7: 无法识别的字符 '/'
```

同一内容写 6 位序号就正常；把 `/` 换成 `*` 也正常。序号区（列 1-6）按 COBOL 一律忽略，
列 7 的 `/` 是合法指示符。修法走第十一轮已建好的**失败路径兜底**（新增
`numbered_fixed_plausible` / `slash_comment_fixed_plausible`），不放宽静态判定 ——
73 列起是字母的文件仍不翻转、>72 列的自由格式长行仍不截断。
回归：`src/review13_fixed_format_fallback_wbtest.mbt`。

**`PIC S9(10)V9(21) COMP-3`（31 位、scale 21）被 `|scale| <= 18` 拒收**：

```
invalid numeric: PIC scale 21 is outside the supported range [-18, 18] (COBOL allows at
most 18 digits, P included); a hand-built PicClause with a larger scale has no meaningful
byte layout …
```

这是 parser 可达的合法声明（ARITH(EXTEND) 下 31 位打包十进制），而错误文案把
parser 自己读出来的东西诬称为「hand-built」。守卫改为按类别与 USAGE 推导上界：
普通 `Numeric` 18、`Numeric + COMP-3` 31、非 `Numeric`（编辑型走纯文本路径）完全跳过；
手建 `scale = 2e9` 仍被拒，文案不再诬称手建。
回归：`src/review13_pic_scale_domain_wbtest.mbt`。

### Fixed — 非法输入被接受（三条）

**`OCCURS ... DEPENDING ON` 缺目标名时整条 ODO 声明被静默丢弃**：
`05 A PIC X(3) OCCURS 5 TIMES DEPENDING ON.` 今天 `exit 0`、零提示、按定长展开 5 个
元素，连 ODO 的 `NOTE:` 都不印（有目标名时才印）。COBOL 里 `DEPENDING ON` 是必填
identifier，没有「省略 = 定长」的读法；现在解析期报 `3:47: OCCURS ... DEPENDING ON
缺少目标字段名，得到 '.'`。回归：`src/review13_odo_missing_target_wbtest.mbt`。

**字符项上的 `BLANK WHEN ZERO` 被接受且永不生效**：`05 A PIC X(3) BLANK WHEN ZERO.`
`exit 0`、零提示，标志进了 `PicClause` 但只有 zoned 路径消费它。组项上写同一子句
反倒被拒 —— 两种「永远不生效」待遇不同。现在字符类基本项（`X`/`A`/`N`）上解析期报错
（编辑型与 `COMP` 族上的 no-op 是 SCOPE 已声明的限制，不动）。
回归：`src/review13_blank_when_zero_char_wbtest.mbt`。

**编辑型 `CR`/`DB` 没有「只能一次、只能在最右端」校验**：`PIC 9(5)CRCR` 被接受、占
**9 字节**（正确 7），后续字段整体后移两字节，`exit 0`；`PIC 9(3)BD` 也被接受。
现在 `C` 必须紧跟 `R`、`D` 必须紧跟 `B`，`CR`/`DB` 各只能一次且必须在模式串最右端。
合法写法（`9(5)CR` / `9(5)DB` = 7 字节）宽度与偏移逐字节不变。
回归：`src/review13_edited_cr_db_wbtest.mbt`。

### Fixed — `encode_record` 与 `encode_records` 对同一行给出相反结论（含越界 trap）

`encode_record` 用**静态上界**布局做 ODO 的空洞几何校验，于是**拒收 `decode` 自己
产出的 JSONL**（`__tail_gap must lie inside this record's tail gap(s)` /
`__filler_gap must lie inside this record's FILLER gap(s)`），而 `encode_records`
对同一行成功并逐字节还原；更糟的是构造几何时 `restore_overlaps` 会 `Array::set`
越界，`wasm` 上是 trap 而不是 `DecodeError`。现在两个入口共用运行期 `actual_layout`，
回填路径加「区间 ⊆ 记录长度」守卫（越界报 `InvalidBypass`）。
回归：`src/review13_encode_odo_geometry_wbtest.mbt`（3 条）。

### Fixed — 报告面（三条）

- **`table` 的列宽仍是「判据用显示宽度、赋值用码点数」**：`PIC N(3)` 里的 `中文中` 显示
  6 列、码点 3 个，列宽被写成 3，于是表头 `NAME1`（5 列）、分隔线（3 列）、CJK 行
  （6 列）、ASCII 行（3 列）四种相位。第十一轮只把**填充**改对了。现在取 max 也用
  `display_width`。回归：`src/review13_table_width_display_wbtest.mbt`。
- **SYNC 汇总把「带 SYNC 的 `REDEFINES` 视图」算成受影响**，于是同一份报告里逐行印
  `[SYNC: REDEFINES view, no slack inserted]`、末尾又印 `slack bytes are inserted
  immediately before each such item`，而该布局一个字节都没动、也没有 `HOLES`。
  顺带把 `(slack bytes precede this item)` 按真实偏移分支：本来就落在边界上的项
  改印 `(already aligned at offset N: no slack bytes needed)`。
  回归：`src/review13_sync_redefines_affected_wbtest.mbt`（5 条）。
- **组级 SYNC 空声明的警告否认组里有基本项**：`05 G SYNC. / 10 TX PIC X(2).` 的字段行
  刚把 `R.G.TX` 当基本项列出来，警告却写 `contain no basic item: R.G`。改成
  「组内没有任何基本项受它影响（DISPLAY / COMP-3 不对齐，视图由源程序对齐）」。
  回归：`src/review13_sync_group_wording_wbtest.mbt`。
- **裸 `COMP-1` / `COMP-2` 的 TYPE 列印成 `9(0) COMP-1`**：源 copybook 里没有 PIC，
  `9(0)` 不是合法图画、拿报告回查源文件的人找不到它。现在印 `COMP-1` / `COMP-2`，
  带 PIC 的浮点输出逐字不变。回归：`src/review13_comp_float_type_wbtest.mbt`。

### Fixed — 报告面与数据面域不同源（0.1.16 随上条一并收口）

数据面把 scale 域抬到 31 位之后，报告面仍写死 `|scale| <= 18`：`PIC S9(10)V9(21)
COMP-3` 在 `layout` 里被印成 `<PIC out of range: …>`，并警告「decode/encode reject
such a layout」—— 同一份布局两个结论。现在两边用同一条推导。
回归：`src/review13_report_domain_wbtest.mbt`。

### Fixed — `--help` / usage 与实际接受的选项不一致

usage 的 `verify` 行漏了 `--record-length`（实际接受）、四个子命令都漏 `--float-mode`；
`copybook layout --help` 报 `unknown option '--help'` 且 `exit 2`，而 `copybook --help`
`exit 0`。现在 `option_signatures` 是唯一真源：`allowed_options` 从它派生、usage 逐行
从它渲染，子命令位置的 `--help` / `-h` / `help` 打印自己那一行并 `exit 0`
（值位上的 `--help` 仍按「缺值」报错，未知子命令仍按子命令错处理）。
回归：`cmd/copybook/review13_subcommand_usage_wbtest.mbt`（含「usage 写出来的选项集合
== `allowed_options` 逐项对拍」，防同一次漂移再犯）。

### 文档契约订正（4 条）

- `API.md`：`FieldSpec.occurs_min` 写的是「无 TO 时等于 `occurs`」，实现与
  `parser_test` 都是 **1**（IBM: "If integer-1 is omitted, a value of 1 is assumed"）。
  改文档，不改代码 —— 改回 `occurs` 会让 `OCCURS 5 TIMES DEPENDING ON x` 的
  `count=2` 记录被区间检查拒绝（正是 0.1.10 的 ODO-1 修掉的缺陷）。
- `API.md`：布局报告的行数契约漏了 ODO 的 `+2`，且「`NOTE:` 只出现一次」在
  SYNC / 77 / ODO 三类并存时为假（实测一份布局出 3 条 `NOTE:`、16 行）。
  现在写明三类各至多一条、最多三条。
- `API.md`：`--out` 的已知边界更新（中段 `.`、相对 vs 绝对已纳入判定；
  仍不解析符号链接），并补上 usage 的同源说明。
- `README.md`：工具链下限写 `0.1.20261124`，而 `.github/workflows/ci.yml` 的
  `MOONBIT_MIN_VERSION` 是 `0.1.20261126` —— 按 README 自查会得出相反结论。
  `SCOPE.md` 的版本锚点从 `0.1.12` 更新到本版。

### 记录、不改（三条）

- **`layout_sync_warning` 的 NOTE 正文对「本来就对齐、一格 slack 都没插」的项仍不成立**
  （`R.B@2` 已对齐，NOTE 仍说 `slack bytes are inserted immediately before each such
  item`）。这是「`affected_leaves` 到底数不数『潜在受影响但无需插字节』」的口径问题，
  被 `layout` / `decode` / `encode` / `verify` 四个子命令共用并被多条 CLI 文案测试逐字
  依赖，应由下一轮单独裁定语义，本轮只修了「视图不该计数」与逐行文案。
- **重复 JSON 键是 last-wins**：`{"A":…,"__nibbles":{"A":{"sign":99}},"__nibbles":{}}` 的
  损坏声明会被后一份合法声明覆盖，`exit 0`。`core/json` 不报告重复键，要做「拒绝」
  得自写键扫描；本轮记入 `API.md` 的边界，不实现。
- **`OCCURS` 组内「视图长于目标」时元素尺寸被抬高**（实测 `LENGTH 13`、`A(2)@6`；
  按「重定义项不分配存储」读法 IBM 口径应是元素 2 字节、记录 5 字节）。找不到可执行
  权威例题裁决，先记下，不动代码。

## [0.1.15] — 2026-12-13（**未单独发布，随 0.1.16 一并发出**，只提交）

第十一轮评审：把 `0.1.14` REVIEW §2.7「记录、不改」的三条逐条做出可复现
失败样例与修改方案，然后三条全修掉。测试 1024 → 1038。

### Fixed — `layout` 的 SYNC 标注对「REDEFINES 视图的下属基本项」说谎

```cobol
01  R.
    05  F   PIC S9(1) COMP-3.
    05  V   REDEFINES F.
        10  K   PIC S9(1) COMP-3.
        10  B   PIC S9(4) COMP SYNC.
```

`R.V.B` 实测在 offset **2**（`K` 占 `[1,2)`，自然落点 1）—— 确实插了 1 字节
slack，末尾 `HOLES` 也把它算进去了；而括号里印的是
`[SYNC: REDEFINES view, no slack inserted (source must align it)]`。报告与自己
同一行的 OFFSET 列自相矛盾。

根因：渲染层用**会向下继承**的 `FieldLayout.is_redefining` 判「这一项是不是
视图」，布局层用的是「本项**自身**是否写了 REDEFINES」。现在 `FieldLayout`
多一个不继承的 `declares_redefines`（**公开结构体加字段**：只读它的消费方
不受影响，手写结构体字面量的会编译失败 —— 与本仓此前给 `PicClause` /
`FieldLayout` 加 `justified_right` / `is_synced` / `is_group` 同一形态）。
顺带把判断顺序改成「先看该 USAGE 有没有对齐效果，再看是不是视图」，于是
`DISPLAY` 上的视图 SYNC 报「no effect」而不是「view」。

### Fixed — 无序号定长 + 列 73-80 标识区 + 无续行 → 被判自由格式

同一内容，1-6 列填了序号就正常、留空就报 `1:73: 期望级别号，得到数字 '100'`。
静态判定只有「某行 1-6 列全数字」与「列 7 是 `-`」两个信号，这类文件都不满足。

**不在静态判定里加信号**（会把跨过列 72 的自由格式长数字字面量误判成标识区），
改成**失败路径兜底**：自由格式解析失败、且文件形态像无序号定长
（`unnumbered_fixed_plausible`：1-6 列全空、第 7 列是合法指示符、8-72 列有
代码、至少一行超 72 列且 73-80 只含数字、81 列之后为空）时，才按定长再读
一次。成功路径（含 >72 列的自由格式长行）零影响。

### Fixed — `table` 列宽按码点数算（CJK / 组合字符 / 零宽字符错位）

`PIC N(4)` 里的 `中文` 是两个码点、四个显示列，按码点补空格后整列右移两格；
`e`+U+0301、`U+200B`+`ABC` 同样错位（JSONL 数据本身是对的，只有排版错）。
`render_table` 与 `pad_left/pad_right` 现在一律按 `display_width`（终端列数：
Wide/Fullwidth 2、组合/零宽 0、其余 1）计算，自带一份 wcwidth 口径的区间表
（`moonbitlang/x/unicode` 没有宽度函数）。纯 ASCII 表格逐字节不变。

### 文档

- `SCOPE.md`：固定格式检测补「无序号 + 标识区」的兜底说明；`table` 排版补
  「按显示宽度」。
- `API.md`：`FieldLayout` 增 `declares_redefines`；`--format table` 的宽度口径。

## [0.1.14] — 2026-12-12

第十轮评审。这一轮**换了四个面并行打**（parser/lexer 的语法鲁棒性、layout 的
偏移计算、encode/decode 未被打过的取值子面、CLI 与消费者使用面），四份侦察
共 13 条候选缺陷，修掉 10 条、记 3 条不改。测试 995 → 1024。

两条最贵的缺陷都是**静默**的：一个常见写法把整份布局算错，一个把金额的高位
尾数改掉。第三条与 0.1.13 修的是同一件事的另一半（`--out` 撞大小写）。

### Fixed — 无符号小数 `VALUE` 让布局静默错位（`VALUE 1.01` 把后续字段塞进另一个 `01`）

```cobol
01  R.
    05  A PIC 9(3) VALUE 1.01.
    05  B PIC X(4).
```

0.1.13 的输出（exit 0、零提示）：

```
RECORD: R                                        LENGTH: 4 bytes      ← 正确是 7
     0       3       1  9(3) DISPLAY      R.A
     0       4       1  X(4) DISPLAY      FILLER.B     ← B 覆盖在 A 上
```

`VALUE 0.00`（金额默认值最常见的写法）更直接：整份 copybook 报
`期望级别号，得到数字 '0'`，`decode` / `encode` / `verify` 全跑不起来。

根因在词法层：无符号数字分支只吃连续数字，`1.01` 的 `.` 被当语句终止符、
`01` 被当下一行的级别号（带符号分支 `-1.5` 早就吃了小数点，2026-12-10 的修法
只覆盖了带符号形态）。COBOL 的语句终止符 `.` 后面必须是空白或行尾，所以
「`.` 紧跟数字」只有一个合法读法 —— 现在按小数处理，原文以字面量承载，
精度在词法层不可能丢。回归：`src/review10_value_decimal_wbtest.mbt`。

### Fixed — `PIC IS` / `PICTURE IS` 被拒（`IS` 是可选的）

```
copybook parse error: 2:12: PIC 模式串中出现非法字符 'I'      ← 0.1.13
```

IBM 与 GnuCOBOL 的语法都是 `PIC[TURE] [IS] picture-string`。现在只吞独立成词的
`IS`（`ISOMETHING` 仍按模式串报错，错报在正确位置）。

邻着这条还发现同一个函数里更基础的一个洞：**PIC 模式串大小写不敏感**是 COBOL
的常识，而 `is_pic_char` 只认大写、折叠又发生在校验**之后** —— 于是
`PIC X(3)` 通过、`PIC x(3)` 报「非法字符 'x'」。现在校验前先折叠。
回归：`src/review10_pic_is_wbtest.mbt`。

### Fixed — JSONL 的指数记法经 `Double` 中转，金额被静默改值

```
{"A":1.234567890123456789e20}   → 落盘 123456789012345680000（原文 …678900）
{"A":123456789012345678900}     → 落盘 123456789012345678900（精确）
```

同一个数、同一个字段：写指数记法变成 17 位有效数字，写完整十进制精确，
exit 0、零提示 —— 直接证伪「定点数两条路径都不经过 `Double`」的声明。
同一入口两端还各自任意：`1e21` / `1e-7` 报 `cannot parse`，`1e20` / `1e-6`
正常。现在先把指数按**字符串搬移**展开成定点文本（不做浮点运算，展开结果与
原字面量逐位相同），展开不了才回落；病态指数（`1e999999`）拒绝展开，不让一份
手写 JSONL 变成内存放大器。回归：`src/review10_exponent_decimal_wbtest.mbt`。

### Fixed — `--float-mode ieee` 下 `COMP-1` 越界被静默写成 ∞ / 0

```
{"F":1e40}   --float-mode ieee  → exit 0，字节 7F 80 00 00（记录里是 +∞）
{"F":1e-50}  --float-mode ieee  → exit 0，字节 00 00 00 00（非零被冲成 0）
```

同一份 JSONL 用默认 HFP 模式两条都报错。`SCOPE.md` 把 `COMP-1` 的越界行为定成
`overflows COMP-1`，README 又专门提醒 GnuCOBOL 来源的数据要加 `--float-mode ieee`
—— 两条最容易被同时读到的说明在这条路径上互相矛盾。现在只拦**塌陷**（有限 →
非有限、非零 → 零），普通舍入（`0.1` → `0.100000001`）与 `Infinity` / `NaN`
入口照旧。回归：`src/review10_ieee_overflow_test.mbt`。

### Fixed — `encode --out` 与输入同名但大小写不同（NTFS 上是同一个文件）

```
$ copybook encode --copybook r.cpy --json rows.jsonl --out ROWS.jsonl
encoded 1 record(s), 4 bytes -> ROWS.jsonl        # exit 0
$ Format-Hex rows.jsonl → C1 C2 F1 F2             # 原 JSONL 没了，也读不回来
```

0.1.13 的 `--out` 撞车检查是纯词法比较、不折叠大小写，于是在大小写不敏感的文件
系统上整样绕过 —— **与 0.1.13 修掉的那条逐字节同结果**。现在折叠文件名大小写
（`..` 与符号链接仍不归一并记在 `API.md`）。判据是「多拦一次只是让用户改个输出
路径，漏拦是丢文件」。

**这一条能躺住，是因为测试把它锁成了契约**：`out_path_conflict_wbtest.mbt` 里
有一条断言 `normalize_path("A.jsonl") != normalize_path("a.jsonl")`，把「不折叠」
写成了正确行为。本轮连同该断言一起改（与 0.1.13 §2.2 同型的机制）。

### Fixed — 剩下的四条使用面 / 诊断面

- **`decode` 的逐记录错误不带记录号**（`verify` 一直带）：一万条记录的文件里，
  `offset 4` 每条都有，用户无从知道是哪一条坏。现在报 `decode: record 17: …`。
- **`table` 把字段里的控制字符原样吐给终端**：`PIC N` 的一个 `U+000A` 把一行
  表格撕成两行、一个 `U+001B` 直接进终端（同一份数据的 JSONL 侧是 `\n` /
  `\u001b`）。现在按 `\xHH` 转义（与错误消息同一约定），列宽按转义后算。
- **`table` 比另两个渲染器多一个尾部空行**：`render_table` 每行自带 `\n`，
  `println` 再补一个；JSONL 分支早就剥过。现在两条分支共用一个剥离函数。
- **`CellValue` 没实现 `Show`**：`decode_record` 返回 `Map[String, CellValue]`，
  而 `Map` 的 `Show` 要求元素也实现 —— 消费者最自然的第一步
  `println(@copybook.decode_record(...))` 编译不过（错误只说 `Map` 的约束，
  看不出该调什么）。README 的库用法示例因此在真实消费者工程里跑不通。
  现在 `impl Show for CellValue` 复用 `to_display`，不引入第三套格式。
  接口快照只多这一行。

### Docs — 两处「文档写的话跑不出来」

- README 的库用法把 `moon.pkg` 的 `import` 那一行和 `.mbt` 代码放在同一个代码块，
  逐字复制编译不过。现在拆成两块并注明 `import` 属于 `moon.pkg`。
- `docs/DEMO.md` 第 7 节的两条错误演示指向仓里不存在的 `empty.dat` / `short.dat`，
  跑出来是 `cannot read data file`。现在这两个畸形夹具真的入库
  （`examples/empty.dat` 0 字节、`examples/short.dat` 20 字节），并逐条核对过
  输出与退出码。

### Recorded — 记录、不改

- **`layout` 的 SYNC 逐行标注对「`REDEFINES` 视图的下属基本项」说了假话**：
  `05 B PIC S9(4) COMP SYNC` 在视图里实测确实插了 1 字节 slack，报告却印
  `[SYNC: REDEFINES view, no slack inserted]`，与同一行的 OFFSET 列自相矛盾。
  要修得给 `FieldLayout` 加「本项自身是否写了 REDEFINES」字段（公开类型变更），
  这一轮不动，记为已知缺陷。
- **无序号定长 copybook + 列 73-80 标识区、且无续行**时被判定为自由格式，
  标识号泄进正文而报错。触发条件是「序号区空 + 有标识号 + 无续行」，真实
  大型机 copybook 多数有序号行；收窄格式判定信号会回退既有的无序号续行能力，
  权衡后不动。
- **`table` 列宽按码点数算而不是显示宽度**：`PIC N` 里的中文/组合字符/零宽字符
  会让列错位。控制字符已经转义（见上），显示宽度要引入 East Asian Width 表，
  这一轮不做。

## [0.1.13] — 2026-12-12

第九轮评审。这一轮从**使用面**入手（前八轮做的是数值保真度与独立 oracle 交叉
核对）：跑 CLI 的参数矩阵、JSONL 旁路组合、输出路径、报告排版，找「用户会撞到
但测试没锁住」的形态。四条修掉、一条记录不改。

### Fixed — `encode --out` 撞上输入文件时把输入覆盖掉（数据丢失）

```bash
$ copybook encode --copybook r.cpy --json rows.jsonl --out rows.jsonl
encoded 1 record(s), 8 bytes -> rows.jsonl        # exit 0
$ head -c 8 rows.jsonl
c1 c2 40 40 f0 f0 f1 f2                           # 原 JSONL 没了
```

`rows.jsonl` 往往是上游唯一的产物；覆盖后既读不回来（`decode` 报
`not valid UTF-8`），旧实现也一个字都没提示。本仓其余地方一律「宁可拒绝也不
静默损坏」（原子写出、`InvalidBypass` 不填 `0x40`、文本超宽报错不截断），这条
判断与它们同源：现在 `--out` 与 `--json` / `--copybook` 指向同一文件是**用法
错误（exit 2）**，检查排在读文件之前，一个字节都不写。

路径判定是**词法**的（反斜杠、重复分隔符、`./` 前缀、末尾分隔符归一），不假装
是 `realpath`：不解析 `..`、符号链接、Windows 盘符大小写——这些留作已知边界，
写进 `API.md`。误拦只是让用户改个输出路径，漏拦才是丢文件。

### Fixed — `PIC X/A` 的写出失败被报成 "invalid numeric"

```bash
$ copybook encode --copybook r.cpy --json c1.jsonl --out c.dat
encode: invalid numeric at offset 0: text contains characters not representable in cp037 EBCDIC
$ copybook encode --copybook r.cpy --json c3.jsonl --out c.dat
encode: invalid numeric at offset 0: text length 7 exceeds field width 4
```

字段是纯文本，没有数字半字节；第二句甚至「numeric」与「text」自相矛盾。这与
`0.1.12` 修掉的 NATIONAL 是同一个根因（类别把排查方向指错），而
`TextNotEncodable` 就在同一个函数里五行之外用着。现在两条都走
`TextNotEncodable`，文案 `text is not encodable at offset N: field 'R.X' …`。

**这类缺陷能躺住，是因为测试把它锁成了契约**：`src/encode_test.mbt` 里那条
「文本超长报错不截断」断言的是 `Err(InvalidNumeric(…))`——回归再全绿也发现不了
类别错。本轮连同该断言一起改，并补 3 条断言文案与类别的测试。

### Fixed — ODO 计数越界的报错偏移恒为 0

`layout_with_odo_counts_from_bytes` / `…_from_values` 的收尾把
`compile_layout_with_counts` 抛出的错误包成 `InvalidNumeric(0, …)`。这条错误的
典型来源是「数据里的计数项超出声明的 `OCCURS min TO max`」，而计数项通常不在
第 0 字节：

```cobol
01  R.
    05  HDR  PIC X(20).
    05  CNT  PIC 9(1).
    05  ARR  PIC X(2) OCCURS 0 TO 3 TIMES DEPENDING ON CNT.
    05  TAIL PIC X(1).
```

旧输出 `invalid numeric at offset 0: … runtime count 9, outside the declared
range 0 TO 3`，按偏移去 `xxd` 会看到 HDR 的一片 `A`。现在报的是计数项自己的
偏移（`offset 20`）。

### Fixed — `layout` 报告的长记录名标题行粘连

记录名一到第 49 列，`RECORD:` 与 `LENGTH:` 就粘成一个词：

```
RECORD: A-VERY-LONG-RECORD-NAME-THAT-EXCEEDS-FORTY-COLUMNSLENGTH: 4 bytes
```

现在保证两者之间至少一个空格；短记录名那一行**逐字符不变**（`API.md` 的样例
输出有测试锁住）。

### Fixed — 写失败不提文件名

`cannot write output file` → `cannot write output file 'nodir/x.dat'`。`encode`
至少有三个路径参数，旧文案无法分辨是目录不存在、目标是目录、还是权限问题。

### Tests — 983 → 995

新增 12 条（`src/text_field_error_category_test.mbt` 3、
`src/odo_count_error_offset_test.mbt` 3、`src/layout_header_long_name_test.mbt` 2、
`cmd/copybook/out_path_conflict_wbtest.mbt` 4），改写 1 条既有断言。

### Docs

`API.md` 的退出码与 `--out` 说明、`SCOPE.md` 的错误面表（`TextNotEncodable`
增加「文本宽度越界」一栏）、`README.md` 的版本号、`PLAN.md` / `DEMO.md` /
`SUBMISSION-NOTES.md` 的测试条数同步；`REVIEW.md` 换成本轮记录。

## [0.1.12] — 2026-12-12

第八轮评审。这一轮用**独立的第二实现**做交叉核对（不复用本仓任何代码），
核心编解码路径**未发现功能性错误**；修掉一处**错误归类**的用户可见缺陷，
并删掉一处指向不存在文件的文档引用。

### 审查方法与证据（独立复核）

- **cp037 码表**：把 `src/ebcdic.mbt` 的 256 项表导出，与 Python 标准库
  `cp037` 编解码器逐项比对 —— 256/256 全等且单射（256 个互异码点）。
- **数值编解码往返**：用 Python 独立实现 EBCDIC / zoned / packed / COMP /
  COMP-5 / IBM HFP，随机生成 **350 条记录**（覆盖 `S9(n)`、`S9(i)V9(f)`、
  `SIGN SEPARATE` LEADING/TRAILING、COMP-3 1..9 位、COMP / COMP-5 的 2/4/8
  字节（含 8 字节无符号满量程 `2^64−1`）、COMP-1/COMP-2 HFP、`X`/`A`/编辑型、
  `OCCURS` 叶级与组级、嵌套组、`REDEFINES`），`decode → JSONL → encode`
  全部**逐字节恒等**；数值字段逐个与 Python 期望值比对，**0 失配**。
- **HFP**：独立实现 HFP 编解码，先对 IBM 官方示例复算自检
  （1.5→`41 18 00 00`、0.5→`40 80 00 00`、2.0→`41 20 00 00`），再对同一批
  字节与 CLI 的 decode 结果逐值比对，0 失配。
- **边界与错误面**：COMP 十进制容量越界、COMP-5 容器满量程、31 位 COMP-3、
  多 `01` 隐式重定义、`OCCURS DEPENDING ON`（含 TAIL 与 count=0/2/3）、
  NATIONAL 代理对（孤立高/低代理、错序）、`encode` 出错时**不产出/不改写**输出
  文件 —— 逐条实测符合文档承诺。
- **三后端**：wasm / wasm-gc / js 各跑一遍 983 测试全绿；`moon fmt --check`、
  `moon check` 干净；`moon info` 无差异。

### Fixed — NATIONAL 的码元结构错误被误报成 "invalid numeric"

`PIC N(n)`（UTF-16BE）的非法字节 —— 奇数字节、孤立/错序代理对、码元容量越界
—— 此前复用 `InvalidNumeric`，CLI 于是把一个**没有数字**的文本字段报成：

```
$ copybook decode --copybook n1.cpy --data lone.dat
decode: invalid numeric at offset 0: truncated UTF-16BE surrogate pair
```

类别和文案都把排查方向指错（去看数值半字节，实际问题在代理对）。现在 NATIONAL
有独立的 `DecodeError::InvalidNational(offset, detail)`，文案是
`invalid national text at offset N: …`。这是**追加变体**（与 `RecordRemainder`
/ `EncodeFailed` / `TextNotEncodable` 同类），不是签名变更；`to_display`、
`API.md`、`SCOPE.md` 错误面表同步。回归：`src/national_standard_test.mbt`
（malformed surrogate 用例同时断言类别与文案）、`src/national_capacity_test.mbt`。

### Docs — 去掉指向不存在文件的引用

`CHANGELOG` 开头曾让读者去看「仓库根的 `HANDOVER.md`」，但本仓库（`copybook`
单独 git 仓）里**没有**这个文件（它属于五仓合并的上级工作区）。改为：0.1.0～0.1.8
的逐轮修复记录不随包发布，本文件从 0.1.9 起逐版追加。

### Tests — 仍 983 条（只调整了两条既有 NATIONAL 断言，未新增 `test` 块）

## [0.1.11] — 2026-12-11

第七轮复审（两条意见）。第一条是**声明缺口**，第二条是**实现缺口**，
所以这一版先修实现、再把范围逐条写清楚（新增 `SCOPE.md`）。

### Changed — `Decimal` 的系数改为任意精度十进制（复审意见 2）

复审意见：「已声明支持的 COMP-3 字段仍会拒绝超过 Int64 容量的合法数值」。

属实。`PIC S9(31) COMP-3` 是 16 字节字段，IBM `ARITH(EXTEND)` 下合法值到
`10^31 − 1`；旧实现把系数收在 `Int64`（9.2e18，19 位），于是 20..31 位的
**合法数值**被拒收：

```
$ copybook decode --copybook v31.cpy --data v31.dat     # S9(31) COMP-3，31 个 9
decode: invalid numeric at offset 9: packed decimal exceeds supported Int64 magnitude
exit=1
```

现在的表示是两条：

| 表示 | 何时使用 | 权威字段 |
|---|---|---|
| 窄 | 幅值 ≤ `Int64::MAX`（含 `-2^63`，用 `Int64::MIN`） | `coefficient` |
| 宽 | 幅值 19..38 位 | `wide_digits : String` |

新增公开 API：`Decimal::magnitude_digits()` / `is_wide()` / `is_zero()` /
`as_int64()`；`Decimal` 新增 `wide_digits` 字段。不变式：`wide_digits` 为 `Some`
时 `coefficient` 恒为 0、串只含 `0`..`9` 且无前导零。

修复后：

```
$ copybook decode --copybook v31.cpy --data v31.dat --format jsonl
{"R.V":9999999999999999999999999999999,"__nibbles":{"R.V":{"sign":12}}}
$ copybook verify --copybook v31.cpy --data v31.dat
verify: 1 record(s) OK, byte-identical roundtrip
```

同一串 JSONL 再 `encode` 回去与原文件 SHA256 相同；32 位值进 31 位字段仍报
`value … has 32 digits, field holds 31`（不截断）。

覆盖范围：`decode_packed`、`decode_zoned`、`decode_binary`、`encode_packed`、
`encode_zoned`、`encode_binary`、`align_scale`、`parse_decimal_text`、
`Decimal::to_string`、JSONL 的 `__nibbles` 还原、表格/JSONL 输出、ODO 对象值、
浮点字段的 Decimal 入口（宽系数走数字串转 `Double`，不再把 10^30 读成占位 0）。

### Fixed — `COMP-5` 8 字节无符号满量程（同一族的实现边界）

`PIC 9(18) COMP-5` 的 8 字节无符号容器是 0..2^64−1；旧实现按 `Int64` 读，
上半段报 `unsigned COMP value exceeds supported Int64 magnitude`。现在按
`UInt64` 读位模式、十进制串落地：`FF FF FF FF FF FF FF FF` 解出
`18446744073709551615` 并逐字节写回；有符号 −2^63 仍精确。

### Changed — `align_scale` 的输出归一为「系数 = 幅值」

旧实现把负系数乘成负数并同时保留 `negative`（`from_parts(-7, 0, true)` 对齐到
scale 3 得到 `coefficient = -7000, negative = true`）。宽系数是数字串、没有
符号，两条表示必须收敛到同一契约：现在输出 `coefficient = 7000, negative = true`，
`to_string()` 仍是 `-7.000`。直接依赖旧内部形态的调用方需按 `magnitude_digits()` /
`negative` 读取。

### Changed — 表示层上限 38 位，decode/encode 两侧对称

手工构造的 `PicClause` 可以声明任意宽度；超过 38 位（GnuCOBOL 的十进制算术
口径）现在在 decode 与 encode **两侧**都显式报错，而不是产出一个 JSONL 读不回来
的值。

### Added — `SCOPE.md`：数据描述标准与兼容范围（复审意见 1）

复审意见：「申报书未说明最终完整兼容的目标数据描述标准和范围」。

新增 `SCOPE.md`，逐条列出：标准锚点（ISO/IEC 1989:1985 数据描述条目 + IBM
Enterprise COBOL Language Reference 的 PICTURE / USAGE / Computational items /
Slack bytes 各节，算术口径 ARITH(EXTEND)）、文件与记录形态、层号/子句/PIC/USAGE
支持矩阵、各 USAGE 的合法取值范围、scale 与符号规则、明确不在范围的项
（RDW/BDW、ASCII、88 求值、66 不参与布局、过程部；`INDEXED BY` / `ASCENDING KEY` /
`DESCENDING KEY` 当时未支持，0.1.35 起已解析接受并校验）、拒收面与
验证方式。README、API.md、申报书与 PLAN 都指向它。

### Tests — 975 → 983

新增 `src/wide_decimal_test.mbt`（8 条）；`manual_numeric_overflow_test.mbt`、
`packed_standard_test.mbt`、`comp5_range_test.mbt` 三处旧契约（「19/31 位拒绝」）
改写为「精确解出」。`decimal_align_scale_guard_test.mbt` 的乘法护栏断言随
表示上限改变。

## [0.1.10] — 2026-12-10

第三轮评审（评审清单的第 1、2、3 条）。三条都不是「再加一个功能」，而是把
既有实现的**静默面**收掉。

### Fixed — 重复子句被静默后者覆盖

同一个数据项上重复写同一个子句，旧实现让后者原地覆盖前者，**exit 0、stderr 零字节**：

```cobol
01 R.
  05 A PIC 9(3) PIC X(5).     * 第二个 PIC 生效，A 变 5 字节
  05 B PIC X(1).              * 整体后移 2 字节
```

错的是**字节布局**（下游按错偏移读整条记录）。COBOL 句法里每个子句至多出现
一次，现在解析期拒绝，并在消息里指出**首次声明所在行**。覆盖 `PIC` / `USAGE`
（含裸 `COMP` 族，与 `USAGE COMP` 混写也算重复）/ `SIGN` / `OCCURS` /
`REDEFINES` / `VALUE`。回归：`src/duplicate_clause_test.mbt`。

### Fixed — 字符项配数值 USAGE 的错误无法定位

`05 A PIC X(2) COMP.` 旧报 `PIC X/A cannot use numeric USAGE (...)`：**没有字段名、
没有行号、没有列号**；一百个字段的 copybook 里只能二分。组级继承
（`05 G USAGE COMP-3.` + `10 A PIC X(2).`）连 PIC 文本都看不出来。

校验上移到解析期（`build_children`，那里有 name/line/col 与合并后的最终 USAGE），
消息变成 `2:10: 基本项 'A' 的 PIC 'X(2)' 不能配 USAGE COMP-3：…`。`pic_byte_length`
的守卫保留，作为手建 `PicClause` 的兜底。顺带修了 `check_pic_digit_limit` 列号
硬写 `1` 的问题（`RawEntry` 现在带 `col`）。回归：`src/pic_usage_diagnostic_test.mbt`。

### Fixed — level-77 撑大记录长度，把可读的文件变成不可读

```cobol
01 R.
  05 A PIC X(4).
77 WS-FLAG PIC X(200).
```

旧实现报 `LENGTH: 200`，真实 4 字节记录被 `decode` 拒收（`expected 200, got 4`）：
只要 copybook 里带一个比记录长的 77 常量，这份 copybook 就读不了任何真实数据。
`record_name` 也取 `specs[0]`，77 写在前面时报告标题变成 77 的名字。

IBM 的 77 是 stand-alone item（分配在 WORKING-STORAGE，从不属于文件记录），所以：
- 有主项（level-01，或没有 01 时的任一非 77 顶层项）时，记录长度**只由主项决定**，
  77 不进 `decode` / `encode` 的数据面（`field 'WS-FLAG' out of bounds` 就是这么来的），
  但仍在 `all_fields` 里、`layout` 报告用一行 `NOTE:` 列出、`RecordLayout::find` 可查；
- 只有「全 77 的 copybook」才把 77 当作记录本身（取最大值）；
- 报告名取第一个 level-01。

回归：`src/level77_record_length_test.mbt`。

### Changed — `parse_jsonl_row` / `parse_jsonl_rows` 的错误类型（Breaking）

`Result[_, String]` → `Result[_, DecodeError]`，新增 `DecodeError::InvalidJson(detail)`
（`to_display()` 为 `invalid JSONL row: <detail>`）。这是全库唯一一处用裸字符串当
错误的地方：调用方只能拼字符串判断，也拿不到统一文案。同时手写
`pub impl Show for DecodeError`（`derive(Show)` 已被工具链标为弃用）。
`String` 版本的错误信息原样保留在 `detail` 里，所以既有断言只需改成
`e.to_display().contains(...)`。

### Removed

- `token_at` / `token_kinds_text`：除定义外**零引用**，直接删。
  词法与 EBCDIC 的其余内部函数（`tokenize`、`Token`、`TokenKind`、
  `ebcdic_char_to_unicode` 等）**本轮保留公开**：黑盒测试（`src/*_test.mbt` 经
  `@src.`）在用，它们事实上已是公开面；要收窄得先把这些测试改成白盒
  （`*_wbtest.mbt`），是一次独立的机械改造，记在下面「后续」。

### Tests

975 tests（+16：`duplicate_clause` 7、`pic_usage_diagnostic` 5、
`level77_record_length` 4），三后端（wasm / wasm-gc / js）全绿。

### Follow-up（未在本版做）

- 词法/EBCDIC 内部符号的公开面收窄：需要先把 `lexer_test` / `parser_test` /
  `ebcdic_test` / `continuation*_test` 从黑盒改为白盒，再逐个降级。
- `String` / `StringView` 入参风格统一（`pic_storage_len`、`parse_pic_clause`
  仍是 `String`）。

## [0.1.9] — 2026-12-10

评审轮（第八轮）：以「消费者视角 + 静默错值」为判据重审，修掉 3 个 P1 与若干文档错位。

### Fixed — 静默产出错误数据

- **`OCCURS 0 TO 1 ... DEPENDING ON`（声明上界为 1）的 ODO 表在运行期 count=0 时没有消失。**
  `expand_slots` 的判据带了 `spec.occurs > 1`，于是上界 1 的表既不展开也不抑制：
  - 组形态把后续字段（`TAIL`）的字节当成表元素输出，`decode` exit 0，
    `verify` 仍报 `byte-identical`——自洽往返把错值洗干净；
  - 叶形态把 `occurs=0、length=0` 的条目推进布局，合法记录被报成假越界
    （`field 'R.A' out of bounds: offset 1, length 0`）。
  现在只要声明了 `DEPENDING ON` 就展开，count=0 时这些键**缺席**。
  回归：`src/odo_declared_bound_one_test.mbt`。

- **显式 `--record-length` 在 ODO 布局上被静默改写。** `decode_records` 曾在
  `record_length == layout.byte_length` 时用首条记录的对象值重算长度，分不出
  「调用方没给」与「调用方给了上界」。同一份 18 字节 ODO 数据：
  `decode --record-length 9` 被悄悄按 6 切（3 条记录，exit 0），而
  `verify --record-length 9` 按 9 切并报 byte mismatch（exit 1）。
  现在默认长度由 CLI 用 `RecordLayout::record_length_for_data` 算好再传，
  库里对传入值不再二次猜测。回归：`cmd/copybook/odo_record_length_wbtest.mbt`。

- **批量 `encode` 会拼出长度不一的记录流。** ODO 各行 count 不同时逐行重编译
  后直接拼接，两行写出 6 + 7 = 13 字节、`encoded 2 record(s), 13 bytes`、exit 0，
  而同一份文件 `decode` / `verify` 都读不回。现在显式失败
  （`DecodeError::VariableRecordLength(row, first_length, this_length)`）：
  本工具只产出定长记录流（RDW/BDW 未实现）。回归：
  `src/encode_variable_record_length_test.mbt`。

### Fixed — 消费者侧

- `README.md` 的库用法片段缺 import 别名：包目录是 `src`，消费者不写别名时
  默别是 `@src`，照抄 `@copybook.` 会编译失败（`Cannot use @copybook: package
  copybook is not imported`）。现在给出
  `import { "NekoYume517/copybook/src" @copybook }`。
- 发布包不再携带开发脚手架：`bench/`（27 个文件，含 11 个一次性 `patch_*.py`）、
  `scripts/`、`PLAN.md`、`SUBMISSION-NOTES.md`、`CONTRACT-FIX.md`、
  `MOONBIT-GUIDE.md` 通过 `.gitignore` 排除。此前包里还带着
  `bench/show_callsites.py`，而它依赖的 `bench/callsites.json` 恰好被
  `.gitignore` 排除——装 0.1.8 的用户跑它必然崩。
- CI 的 `moonc` 版本闸门方向错了：`sort -V` 认为 `v1.0.0-rc1` 比 `v1.0.0` 新，
  工具链一升正式版 CI 就会把「升级」误报成「降级」。改成按语义版本比主版本。
  另外加了一步 `moon info` + `git diff --exit-code`，让 `.mbti` 漂移变红灯。

### Docs

- `README.md`：`5.00` 序列化说明（实测 JSONL 保留 PIC 的 scale，不会写成 `5`）、
  level-77 与记录长度的真实关系（取 max，77 更长时会撑大）、结构图补 `jsonl.mbt`。
- `API.md` / `FIDELITY.md` / `PLAN.md` / `docs/DEMO.md` / `INVARIANTS.md`：
  签名 `Int` → `Int32`、测试条数与实现节数订正、失效行号订正、
  ODO 与 `--record-length` 的语义写进契约。

### Tests

959 tests（+9：`odo_declared_bound_one` 3、`encode_variable_record_length` 3、
`odo_record_length` 3），三后端（wasm / wasm-gc / js）全绿。




