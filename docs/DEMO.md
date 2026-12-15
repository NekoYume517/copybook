# 演示与复现

评审可以直接按顺序跑下面每一步。所有命令都在仓库根目录执行，不需要网络、不需要额外数据。

## 环境

```bash
# MoonBit 工具链
curl -fsSL https://cli.moonbitlang.com/install/unix.sh | bash
export PATH="$HOME/.moon/bin:$PATH"
moon version   # 需要 1.0：moon 0.1.20261126 / moonc v1.0.0-rc1
```

Windows：

```powershell
# 安装后
$env:MOON_HOME="$env:USERPROFILE\.moon"
$env:Path="$env:MOON_HOME\bin;"+$env:Path
moon version
```

## 一、clone 后立刻能跑的三条命令

```bash
moon check     # 类型检查，0 error
moon test      # 1547 个测试，全绿
moon build --target wasm
```

预期输出（`moon test`）：

```
Total tests: 1547, passed: 1547, failed: 0.
```

> `Total tests` 由 `cmd/copybook/doc_test_count_lock_wbtest.mbt` 锁住（数源码树里
> `test "` 的条数并与本行比对）；逐轮维护记录见项目维护日志。

## 二、看字节布局（这是项目最有说服力的输出）

```bash
moon run cmd/copybook -- layout --copybook examples/customer.cpy
```

预期：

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

**可以验证的点**：`S9(7)V99 COMP-3` 占 5 字节（`ceil((7+2+1)/2)`），`FLAGS` 组的两个子字段在 offset 51 和 52，总计正好 54。

## 三、解码真实 EBCDIC 数据

```bash
moon run cmd/copybook -- decode --copybook examples/customer.cpy --data examples/customer.dat --format table
```

预期：

```
CUST-ID  CUST-NAME      BALANCE     OPEN-DATE  ACTIVE  TIER
-------  -------------  ----------  ---------  ------  ----
   1001  ADA LOVELACE   1234567.89   20240115  Y          3
   1002  ALAN TURING     -98765.43   20230602  Y          1
   1003  GRACE HOPPER         5.00   19920101  N          5
   1004  K JOHNSON            0.00   20201231  Y          2
   1005  J VON NEUMANN       -0.01   19550608  N          4
```

**可以验证的点**：
- 负数通过 COMP-3 的符号半字节（`0xD`）正确解出
- `-0.01` 是最小非零负值，边界正确
- 名字尾部有 EBCDIC 空格填充（`0x40`），被正确 trim

## 四、往返自检

```bash
moon run cmd/copybook -- verify --copybook examples/customer.cpy --data examples/customer.dat
```

预期：

```
verify: 5 record(s) OK, byte-identical roundtrip
```

## 五、完整工作流（decode → JSON → encode）

```bash
moon run cmd/copybook -- decode --copybook examples/customer.cpy --data examples/customer.dat --format jsonl > out.jsonl
moon run cmd/copybook -- encode --copybook examples/customer.cpy --json out.jsonl --out roundtrip.dat
```

预期（`encode` 那一条的输出）：

```
encoded 5 record(s), 270 bytes -> roundtrip.dat
```

然后比较两个文件：

```bash
cmp examples/customer.dat roundtrip.dat && echo "byte identical"
```

Windows：

```powershell
(Get-FileHash examples/customer.dat).Hash -eq (Get-FileHash roundtrip.dat).Hash
```

**这是本项目最容易被忽略、但最容易出错的一条路径**：JSON 没有定点小数类型，`5.00` 会序列化成 `5`。编码器按 PIC 声明的 scale 还原，所以仍然写回 500 分而不是 5 分。这条路径有专门的回归测试（`src/json_roundtrip_test.mbt`），因为早期版本在这里有过 100 倍的数据损坏。

## 六、数据的来源可以审计

`examples/customer.dat` 不是手搓的，也不是 MoonBit 代码生成的：

```bash
python3 scripts/gen_copybook_data.py
```

这个脚本自己实现了 cp037 码表、zoned decimal、COMP-3 打包，**与 MoonBit 实现零共享代码**。所以两边结果一致是真正的交叉验证，而不是同一份逻辑跑两遍。

## 七、错误处理演示

`examples/empty.dat`（0 字节）与 `examples/short.dat`（20 字节）是**故意**入库的
两个畸形夹具：这里每一条都要能逐字跑出来，指向一个不存在的文件只会得到
`cannot read data file`，与下面写的输出不符（2026-12-12 第十轮评审）。

```bash
# 空数据文件（examples/empty.dat 是 0 字节）
moon run cmd/copybook -- decode --copybook examples/customer.cpy --data examples/empty.dat
# → decode: data file 'examples/empty.dat' is empty (expected 54-byte records)   exit 1

# 记录长度不匹配（examples/short.dat 是 20 字节，一条记录要 54）
moon run cmd/copybook -- decode --copybook examples/customer.cpy --data examples/short.dat
# → decode: record too short: expected 54 bytes, got 20   exit 1

# 文件不存在
moon run cmd/copybook -- layout --copybook nope.cpy
# → cannot read copybook 'nope.cpy'   exit 1

# 参数缺失（用法错误）
moon run cmd/copybook -- decode --data examples/customer.dat
# → decode: --copybook is required   exit 2

# 参数拼错（用法错误）
moon run cmd/copybook -- decode --copybook examples/customer.cpy --data examples/customer.dat --format json
# → decode: unknown --format 'json' (expected jsonl or table)   exit 2
```

（`--out` 撞上输入文件的那条在 README 与 API.md 里有完整演示，这里不重复：
本节每个块都由 `demo_replay_wbtest` 逐字节回放，多一个块就要多一份回放期望。）

退出码约定：`0` 成功 / `1` 数据错误（含文件不存在、内容不合法）/ `2` 用法错误（参数缺失或拼错）。

**空文件返回 1 而不是 0** 是有意的：解码 0 条记录不是成功，而是「没有数据可解」。静默返回 0 会让脚本误以为文件正常。

## 八、其他两份 copybook

```bash
# OCCURS 展开：103 字节 = 10 + 3 + 5 × 18
moon run cmd/copybook -- layout --copybook examples/order.cpy
```

预期：

```
RECORD: ORDER-LINES                              LENGTH: 103 bytes

OFFSET  LENGTH  OCCURS  TYPE              NAME
     0      10       1  9(10) DISPLAY     ORDER-LINES.ORDER-ID
    10       3       1  9(3) DISPLAY      ORDER-LINES.LINE-COUNT
    13      12       1  X(12) DISPLAY     ORDER-LINES.LINES.SKU(1)
    25       2       1  S9(4) COMP        ORDER-LINES.LINES.QTY(1)
    27       4       1  S9(5)V99 COMP-3   ORDER-LINES.LINES.PRICE(1)
    31      12       1  X(12) DISPLAY     ORDER-LINES.LINES.SKU(2)
    43       2       1  S9(4) COMP        ORDER-LINES.LINES.QTY(2)
    45       4       1  S9(5)V99 COMP-3   ORDER-LINES.LINES.PRICE(2)
    49      12       1  X(12) DISPLAY     ORDER-LINES.LINES.SKU(3)
    61       2       1  S9(4) COMP        ORDER-LINES.LINES.QTY(3)
    63       4       1  S9(5)V99 COMP-3   ORDER-LINES.LINES.PRICE(3)
    67      12       1  X(12) DISPLAY     ORDER-LINES.LINES.SKU(4)
    79       2       1  S9(4) COMP        ORDER-LINES.LINES.QTY(4)
    81       4       1  S9(5)V99 COMP-3   ORDER-LINES.LINES.PRICE(4)
    85      12       1  X(12) DISPLAY     ORDER-LINES.LINES.SKU(5)
    97       2       1  S9(4) COMP        ORDER-LINES.LINES.QTY(5)
    99       4       1  S9(5)V99 COMP-3   ORDER-LINES.LINES.PRICE(5)
```

```bash
# REDEFINES：29 字节，两个字段共享 offset 14
moon run cmd/copybook -- layout --copybook examples/redefines.cpy
```

预期：

```
RECORD: ACCOUNT-MASTER                           LENGTH: 29 bytes

OFFSET  LENGTH  OCCURS  TYPE              NAME
     0      12       1  9(12) DISPLAY     ACCOUNT-MASTER.ACCT-NO
    12       2       1  X(2) DISPLAY      ACCOUNT-MASTER.ACCT-TYPE
    14       6       1  S9(9)V99 COMP-3   ACCOUNT-MASTER.LIMIT-AMT
    14       6       1  X(6) DISPLAY      ACCOUNT-MASTER.ALT-VIEW.RAW-BYTE
    20       9       1  9(9) DISPLAY      ACCOUNT-MASTER.SSN
```

> 这两块输出由 `cmd/copybook/demo_replay_wbtest.mbt` **逐字节回放**锁住：
> 判据真的跑 `layout`、比 stdout、并把「回放了 11 块」当断言 —— 少一块就红。

`order.cpy` 的关键验证点：`QTY PIC S9(4) COMP` 按 IBM 规则占 **2 字节**，整条记录为 103 字节。

`redefines.cpy` 的关键验证点：`LIMIT-AMT` 和 `ALT-VIEW.RAW-BYTE` 都在 offset 14、各 6 字节，**不累加**。用「父组求和」的朴素实现会算出 35 而不是 29。

## 九、测试覆盖了哪些边界

```bash
moon test
```

值得单独看的几个测试文件：

| 文件 | 覆盖内容 |
|---|---|
| `src/ebcdic_test.mbt` | cp037 全 256 项往返 |
| `src/layout_test.mbt` | 每种 PIC / USAGE 组合的字节数 |
| `src/layout_examples_test.mbt` | 三份 examples 的布局逐字符比对 |
| `src/decode_test.mbt` | zoned / packed / COMP 的正负数与边界 |
| `src/encode_test.mbt` | 500 条随机记录字节级往返 |
| `src/json_roundtrip_test.mbt` | 经过 JSON 文本的往返（含 5.00 回归） |
| `src/output_test.mbt` | JSONL / 表格 / 布局报告的格式 |
| `src/gap_combo_test.mbt` | 中部 FILLER 空洞 + REDEFINES 尾部空洞**同时存在**时的往返（CB-15） |
| `src/view_gap_test.mbt` | 视图独占的中部区间保真，且「编辑视图后编辑必须生效」（CB-16） |
| `src/float_neg_zero_test.mbt` | HFP / IEEE 浮点负零（`80 00 00 00`）跨 JSONL 保住符号位（CB-17） |
| `src/comp_neg_capacity_test.mbt` | `S9(18) COMP` 负侧十进制容量强制（`-2^63` 拒收，CB-18） |
| `src/hfp_denormal_test.mbt` | HFP 未规格化尾数接受并原样写回 + `verify` 区分 decode/encode 失败来源（CB-19） |
| `src/wide_decimal_test.mbt` | 任意精度系数：`PIC S9(31) COMP-3` 的 20..31 位值精确解出、JSONL 路径逐字节恒等、32 位值仍拒收；`COMP-5` 8 字节满量程（0..2^64−1） |
| `src/duplicate_path_test.mbt` | 重复字段路径是编译错误；`G1.A`/`G2.A` 与 OCCURS 展开键不误杀（CB-20） |
| `src/sync_alignment_class_test.mbt` | SYNC 对齐族（13 条 / 39 用例）：m 边界表 `S9(1/4/5/9/10/18) COMP`（10-18 位存储 8 但边界 4）、小数位参与判位（总位数 vs 整数位）、前置 0..8 逐格扫 m=2/4、COMP-1(4)/COMP-2(8)、COMP-3 与 DISPLAY 上 SYNC 无效、组级 SYNC 向下继承（平铺+嵌套）、组 OCCURS 最大 m + 尾部 slack + 相位、REDEFINES 视图不对齐、无 SYNC 布局逐字节不变、**IBM WORK-RECORD 161 字节例题** |
| `src/review15_pa*.mbt` | 第十五轮解析期收窄（本轮 137 条里的 58 条）：`SIGN` 语法（位置词必需）、编辑型上的 `SIGN`、`88`/`66` 缺句点、`88` 的 `VALUE` 形态、组项上的 `VALUE`、编辑型 PIC 的位置判据、限定名 |
| `src/review15_pa6_odo_target_test.mbt` | `DEPENDING ON` 的目标必须唯一解析且不可变址（祖先含 `OCCURS n>1`、声明序在含 ODO 的项之后、同名歧义） |
| `src/review15_o1/o2/o3_*.mbt` | JSONL 再渲染：旁路键幂等、数值类字段仍是 JSON number、ODO 重编译失败不编造 `null` 键 |
| `src/review15_d2/d3_*.mbt` | `decode_record_ordered` 与 `decode_record` 同语义、浮点 `-0` 在表格与 `Show` 上保真 |
| `src/review15_o4_find_domain_test.mbt` | `RecordLayout::find` 的四步查询域（组级/叶级 `OCCURS` 两个方向对称） |
| `cmd/copybook/review15_c{1,2,3,4}_*.mbt` | `--out` 的内容同一性（8.3 短名/硬链接/符号链接）、ODO 上 `--record-length` 用实际布局长度、`decode` 不再用记录级错误替换文件级错误、未知子命令带 `--help` |
| `src/review16_*.mbt` / `cmd/copybook/review16_b1_*.mbt` | 第十六轮 85 条：公开 API（`compile_layout_with_counts(_mode)`、`LayoutIndex`、`InvalidRecordLength`、`decode_records` 载体）、ODO 重编译的 `float_mode`、多个 `01` 视图、手建 `PicClause` 宽度、`find` 索引、静态列数、实际 cover、空数据/非正记录长度、`<null>` 与 COMP 文本、ODO 富余键、`PATH(i)` JSONL 键、坏 JSON 位置、重复键预筛、超范围指数、wasm-gc 丢字节闸 |
| `src/review17_*.mbt` | 第十七轮 29 条：Decimal→COMP 正确舍入、38 位在 scale 对齐后判、COMP-2 有限字面量上溢文案、编辑型只收文本单元格、BWZ 负零、非字符项拒绝 JUSTIFIED LEFT、手建组级 SYNC 继承、find 过期索引线性兜底、render 跳过越界字段、手建 `occurs>1` 的表格列与 JSONL 旁路键、`parse_pic_clause` 大小写不敏感 |

## 十、看到这里还没被说服？

`docs/implementation.md` 记录了 17 节实现细节，其中 8 节是真实踩到的算术陷阱，每一条都对应一个曾经算错的具体数字（比如 REDEFINES 算出 35、`S9(4) COMP` 曾错算成 1 字节）；第 12、13 节是解析期报错的两批「静默取一个值」的输入（第十四轮五类 + 第十五轮九类），第 14 节是「同一个库的两个入口说法不同」的四条，第 15 节是第十六轮「公开 API / 载体 / 显示口径」的收口，第 16 节是第十七轮「数值桥 / 编辑型 / 手建布局」的收口，第 17 节是第十八轮「解析边界 / ODO 类型 / 精确浮点」的收口。这些不是假设性问题，是实际发生并被测试锁住的。






