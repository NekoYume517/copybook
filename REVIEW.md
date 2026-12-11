# REVIEW — 2026-12-12（第八轮评审）

> 评审对象：`NekoYume517/copybook` `0.1.11`（review 前）。
> 评审方式：**读源码 + 用独立第二实现交叉核对 + 三后端回归**，不以「代码与自身
> 文档一致」为判据（这条判据在 SYNC 那一轮已经翻过车，见 README / `INVARIANTS.md` C-7）。
> 结论：**核心编解码路径未发现功能性错误**；修掉一处用户可见的错误归类，删掉一处
> 指向不存在文件的文档引用。版本推进到 `0.1.12`。

---

## 1. 评审范围

| 层 | 关注点 |
|---|---|
| 解析 / 词法 | `PIC` / `USAGE` / `OCCURS` / `REDEFINES` / `SIGN` / 固定格式列 7·73-80 |
| 布局 | 各 USAGE 的字节宽度、`OCCURS` 展开、`REDEFINES` 叠加、SYNC slack、多 `01` 隐式重定义 |
| 编解码 | zoned / packed / COMP / COMP-5 / COMP-1·2（HFP & IEEE）/ 文本 / NATIONAL / 编辑型 |
| 数据面 | JSONL 四个旁路键、`OCCURS DEPENDING ON`、错误面与退出码 |
| 工程 | 三后端（wasm / wasm-gc / js）、`fmt --check`、`check`、接口快照、CI、打包 |

---

## 2. 独立交叉核对（不复用本仓任何代码）

所有对照实现都是**另写的 Python 脚本**，只把 CLI 当黑盒（`moon run cmd/copybook -- …`）。

| 核对项 | 方法 | 结果 |
|---|---|---|
| EBCDIC cp037 | 导出 `src/ebcdic.mbt` 的 256 项表，与 Python 标准库 `cp037` 逐项比 | 256/256 全等，单射（256 个互异码点） |
| IBM HFP | 独立实现 HFP 编解码，先复算 IBM 官方示例（1.5→`41 18 00 00` 等）自检，再与 CLI decode 逐值比 | 0 失配 |
| 数值往返 | Python 独立实现 zoned / packed / COMP / COMP-5 / HFP，随机 **350 条记录** → `decode → JSONL → encode` | **逐字节恒等**，数值 0 失配 |
| 边界 | COMP 十进制容量越界、COMP-5 容器满量程（含 8 字节无符号 `2^64−1`）、31 位 COMP-3 | 与文档一致 |
| NATIONAL | 孤立高/低代理、错序代理、`PIC N(1)` 存 emoji | 逐条显式报错带偏移，不替换、不截断 |
| ODO | `OCCURS DEPENDING ON` + TAIL，count = 0 / 2 / 3 | 实际记录长度 / 偏移正确，往返恒等 |
| encode 原子性 | 中途某行非法时对已存在输出文件与新建文件分别观测 | 出错**不改写**既有文件、**不产出**新文件 |

覆盖的记录生成包含：`S9(n)`、`S9(i)V9(f)`、`SIGN SEPARATE`（LEADING/TRAILING）、
COMP-3（1..9 位）、COMP / COMP-5（2/4/8 字节）、COMP-1/COMP-2（HFP）、
`X/A`、编辑型（`$9,999.99` / `ZZ9.99` / `9(5)CR`）、`OCCURS` 叶级 / 组级、嵌套组、
`REDEFINES`。

---

## 3. 发现

### 3.1 已修 —— NATIONAL 码元结构错误被误报成 `invalid numeric`

`PIC N(n)`（UTF-16BE）的非法字节（奇数字节、孤立/错序代理对、码元容量越界）
此前复用 `DecodeError::InvalidNumeric`，CLI 把一个**没有数字**的文本字段报成：

```
decode: invalid numeric at offset 0: truncated UTF-16BE surrogate pair
```

类别与文案都把排查方向指错。`0.1.12` 增加独立变体
`DecodeError::InvalidNational(offset, detail)`，文案 `invalid national text at
offset N: …`。属**追加变体**，不是签名变更；`to_display` / `API.md` /
`SCOPE.md` 错误面表同步，回归见 `src/national_standard_test.mbt`（同时断言类别
与文案）与 `src/national_capacity_test.mbt`。

### 3.2 已修 —— `CHANGELOG` 指向不存在的文件

开头让读者去看「仓库根的 `HANDOVER.md`」，但本仓（单独 git 仓）里没有该文件。
已改为：0.1.0～0.1.8 的逐轮记录不随包发布，本文件从 0.1.9 起逐版追加。

### 3.3 记录、不改（范围外或已属正确行为）

- **上层工作区 README** 里 copybook 的测试条数写成 917，实际 983 —— 那是五仓合并的
  上级目录，不属于本仓 git，不在本仓改动范围；此处记录备查。
- 编辑型 PIC 走**纯文本往返**（`README` / `SCOPE` 已声明）：非法但可打印的编辑型文本
  也能原样往返，这不是静默修正，而是「文本路径不做数值求值」的既定边界。
- `PIC A(n)` 不校验「全字母」：同样属布局/字节工具不承担 COBOL 语义求值的边界。

---

## 4. 回归

| 门 | 结果 |
|---|---|
| `moon test`（wasm） | 983 / 983 |
| `moon test --target wasm-gc` | 983 / 983 |
| `moon test --target js` | 983 / 983 |
| `moon fmt --check` | 干净 |
| `moon check`（wasm / wasm-gc / js） | 0 错误 |
| `moon info` 接口快照 | 无差异（`InvalidNational` 已进 `.mbti`） |

---

## 5. 结论

`0.1.11` 的实现质量很高：数值与浮点编解码、布局、ODO、错误面、原子写出都在独立
oracle 下与文档承诺一致。本轮唯一的功能性改动是把 NATIONAL 的错误类别从数值里
拆出来（诊断正确性），其余为文档一致性。发布 `0.1.12`。
