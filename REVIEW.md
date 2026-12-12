# REVIEW — 2026-12-12（第九轮评审）

> 评审对象：`NekoYume517/copybook` `0.1.12`（review 前）。
> 评审方式：**从使用面黑盒打**（`moon run cmd/copybook -- …` 的参数矩阵、JSONL
> 旁路组合、输出路径、报告排版），不重复前八轮已经打透的数值保真度。
> 结论：核心编解码仍然没找到功能性错误；修掉**一条数据丢失**、**一条错误类别**
> （与 0.1.12 同根因，但上一轮只修了 decode 侧）以及三处诊断/排版问题。
> 版本推进到 `0.1.13`，测试 983 → 995。

---

## 1. 为什么换角度

前八轮的证据链已经覆盖：cp037 256/256、独立 Python oracle 的 350 条随机记录
往返、HFP 对 IBM 官方示例、COMP-5 满量程、31 位 `COMP-3`、ODO 实际长度、SYNC
对齐、`REDEFINES`、JSONL 旁路键、三后端。继续在同一个面上加大样本量，边际
信息量已经很低。

这一轮问的是另一个问题：**用户坐在这条 CLI 前面，哪些形态会让他拿到错的东西
或者丢掉东西** —— 也就是错误面的正确性、路径的安全、输出的可读性。前八轮的
判据（「实现与自己的文档一致」不算证据）在这里同样适用：判定标准是**实测行为**
与**工具自己声明的原则**（宁拒不改、不静默截断）是否自洽。

---

## 2. 发现

### 2.1 已修 —— `encode --out` 撞上输入文件，把输入覆盖掉（数据丢失）

```
$ copybook encode --copybook r.cpy --json rows.jsonl --out rows.jsonl
encoded 1 record(s), 8 bytes -> rows.jsonl        # exit 0
$ head -c 8 rows.jsonl
c1 c2 40 40 f0 f0 f1 f2                           # 原 JSONL 没了
$ copybook decode --copybook r.cpy --data rows.jsonl
decode: 'rows.jsonl' is not valid UTF-8: …        # 也读不回来
```

`rows.jsonl` 通常是上游唯一的产物（`decode --format jsonl > rows.jsonl` 的
下一步就是把它编回去，复制粘贴命令行时最容易撞）。旧实现 exit 0、零提示。

这与本仓其它判据直接冲突：原子写出（失败不产出文件）、`InvalidBypass` 宁拒
不改 `0x40`、文本超宽报错不截断。现在**用法错误（exit 2），一个字节都不写**，
检查排在读文件之前。

路径判定是词法的：反斜杠、重复分隔符、`./` 前缀、末尾分隔符归一到同一路径。
**重复分隔符必须折叠**不是洁癖 —— Windows 把 `.\\s1.jsonl`（两个字面反斜杠）
也解析成 `s1.jsonl`，第一版没折叠，实测仍绕过去了（`exit 0`）。`..`、符号
链接、盘符大小写不归一，作为已知边界写进 `API.md`。

### 2.2 已修 —— `PIC X/A` 的写出失败被报成 "invalid numeric"

```
$ copybook encode --copybook r.cpy --json c1.jsonl --out c.dat
encode: invalid numeric at offset 0: text contains characters not representable in cp037 EBCDIC
$ copybook encode --copybook r.cpy --json c3.jsonl --out c.dat
encode: invalid numeric at offset 0: text length 7 exceeds field width 4
```

字段是纯文本，没有数字半字节；第二句「numeric」与「text」自相矛盾。**这与
0.1.12 修掉的 NATIONAL 是同一个根因**，只是上一轮只看了解码侧：`encode_text`
里两条非数值失败仍走 `InvalidNumeric`，而 `TextNotEncodable` 就在同一个函数里
五行之外用着（不可打印码点那一支）。

**这类缺陷能躺住，是因为测试把它锁成了契约**：`src/encode_test.mbt:247`
「文本超长报错不截断」断言的是 `Err(InvalidNumeric(…))`。回归再全绿也发现不了
类别错 —— 判据是错的，绿灯只证明「实现没变」。本轮连同该断言一起改。

### 2.3 已修 —— ODO 计数越界的报错偏移恒为 0

`layout_with_odo_counts_from_bytes` / `…_from_values` 把收尾的
`compile_layout_with_counts` raised 错误包成 `InvalidNumeric(0, …)`。这条错误
的典型来源是「数据里的计数项超出声明的 `OCCURS min TO max`」：

```cobol
01  R.
    05  HDR  PIC X(20).
    05  CNT  PIC 9(1).
    05  ARR  PIC X(2) OCCURS 0 TO 3 TIMES DEPENDING ON CNT.
    05  TAIL PIC X(1).
```

实测（0.1.12）：

```
encode: invalid numeric at offset 0: OCCURS DEPENDING ON 'R.ARR' has runtime count 9,
outside the declared range 0 TO 3 (object 'CNT', line 4)
```

计数项在 offset 20，报 0 让用户去 `xxd` HDR 的一片 `A`。现在报 `offset 20`。

### 2.4 已修 —— `layout` 的长记录名标题行粘连

```
RECORD: A-VERY-LONG-RECORD-NAME-THAT-EXCEEDS-FORTY-COLUMNSLENGTH: 4 bytes
```

补空格循环 `for i = name_end; i < 49` 在名字到 49 列时一次都不执行。
41 字符以上的 01 级名在真实 copybook 里很常见
（`RPT-CUSTOMER-MONTHLY-BALANCE-EXTRACT-RECORD` 就 43 字符）。修法保证至少
一个空格；短名那一行逐字符不变（`API.md` 样例有测试锁住）。

### 2.5 已修 —— 写失败不提文件名

`cannot write output file` → `cannot write output file 'nodir/x.dat'`。
`encode` 至少三个路径参数，旧文案分辨不出是目录不存在、目标是目录、还是权限。

---

## 3. 打过了、确认正确（不必再查）

| 面 | 形态 | 实测 |
|---|---|---|
| 参数矩阵 | 无参 / 未知子命令 / 未知选项 / `--opt=值` / 缺值 / 不存在的文件 / 目录当文件 | 退出码 2 / 2 / 2 / 0 / 2 / 1 / 1，与 `DEMO.md` 逐条相符 |
| `--record-length` | `abc` / `0` / `-8` | 全 exit 2，文案 `expects a positive integer, got '…'` |
| `--format` | `bogus` / `table` | exit 2 并列出合法值 / 列宽与右对齐正确 |
| 空数据 | 0 字节文件（decode / verify） | exit 1，`data file '…' is empty (expected 54-byte records)` |
| ODO | 逐元素键 `R.ARR(1)`、`CNT=0/1/2/3`、`CNT` 缺键、`CNT="-1"`、`CNT` 超上界、给了 `ARR(4)` | 实际长度/偏移/往返全对；越界与缺键逐条显式报错 |
| JSONL 保留键 | `__record_bytes` 出现在 JSONL、`__nibbles.sign=13` 落无符号字段 | 拒收，文案列出六个合法保留键 / 说明 decode 从不写 D 符号 |
| JSONL 数字 | 5 位进 `9(4)`、负数进无符号、`-0`、数字写成字符串 | 前两条 exit 1 带「几位/几位」，后两条按字段 PIC 解析正确 |
| JSON 转义 | `\uD800` 孤立代理 | 拒收为 `invalid JSON`（不替换字符） |
| 输入编码 | CRLF 的 `.cpy` / `.jsonl`、带 BOM 的 `.jsonl` | 全部正常（BOM 由 CLI 显式剥、词法层也剥） |
| 冲突不误伤 | `rows.jsonl.bak`、`a/rows.jsonl` 当 `--out` | 不拦（前缀相同不等于同文件） |

---

## 4. 记录、不改

- **JSONL 重复键**（`{"R.X":"AA","R.X":"BB"}`）静默取后者。JSON 本身允许重复
  名字，主流解析器都取最后一个；把它做成错误会拒掉真实存在的生产数据。
  收益小于风险，记为已知语义。
- **JSONL 里的数组**（`"R.ARR":["AA","BB"]`）不是合法输入形态：本工具的键空间
  是 `R.ARR(1)` 这种扁平的逐元素路径（`decode` 就按这个形状输出）。文案已经
  指路（`expected a string/number/null, got an array` + `check OCCURS naming:
  a group OCCURS element is written G.A(1)`），不额外加「数组展开」语法。
- **`--out` 指向不存在的目录** exit 1 而不是 2：与「读不到 copybook 也 exit 1」
  同一套既有口径（`DEMO.md` 有记载），这一轮只补了文件名，不动退出码。
- **`cannot read copybook '.'`**（目录当文件）文案没有进一步区分 —— 跨后端
  拿不到可用的 `errno`/`IsADirectory`，与其猜不如原样。

---

## 5. 回归

| 门 | 结果 |
|---|---|
| `moon test`（wasm） | 995 / 995 |
| `moon test --target wasm-gc` | 995 / 995 |
| `moon test --target js` | 995 / 995 |
| `moon check`（wasm / wasm-gc / js） | 0 错误 |
| `moon fmt --check` | 干净 |
| `moon info` 接口快照 | 无差异（本轮无公开签名变更） |

新增 12 条测试：

- `src/text_field_error_category_test.mbt`（3）：类别 + 文案 + 「不含 invalid numeric」
- `src/odo_count_error_offset_test.mbt`（3）：行值路径 / 字节路径 / 前提自检
- `src/layout_header_long_name_test.mbt`（2）：长名不粘连 / 短名逐字符不变
- `cmd/copybook/out_path_conflict_wbtest.mbt`（4）：五种同路径写法、撞 copybook、
  不误伤、归一化边界

反证（每条都实测过「改回旧行为即变红」）：文本两条改回 `InvalidNumeric`、
ODO 两处改回 `0`、`length_col` 改回常量 49、折叠分隔符去掉 —— 对应测试分别变红。

---

## 6. 结论

`0.1.12` 的编解码依旧干净：这一轮 20 多种边角形态没有一个让值变错。问题都在
**错误面与路径面**：一条会丢文件的路径（`--out` 撞输入）、一条把排查方向指错的
类别（文本报成数值，且被测试锁死）、一条偏移恒为 0 的报错、一处排版粘连。

值得记下来的是 2.2 的机制：**上一轮修了同一个根因的一半，另一半躺在测试的
「契约」里**。评审要看的不是「这条断言绿不绿」，而是「这条断言锁的判据对不对」。
发布 `0.1.13`。
