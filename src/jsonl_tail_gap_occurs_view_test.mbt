// `__tail_gap` 的两条判据互相矛盾（CB-45，2026-12-03 第四十三轮审计）
//
// ## 缺陷
//
// `decode` 产出的 JSONL 自己吃不下，而 `verify` 报 `byte-identical roundtrip`。
// 最小复现（6 字节记录）：
//
//     01 REC.
//        05 G.
//           10 M PIC X(1) OCCURS 2 TIMES.
//        05 V REDEFINES G OCCURS 3 TIMES.
//           10 A PIC X(1).
//           10 B PIC 9(1).
//
//     $ copybook decode ... --format jsonl
//     {"REC.M(1)":"A",...,"__tail_gap":[[3,4],[5,6]]}     <- 两个区间
//     $ copybook encode ... --json 上面那一行
//     encode: invalid bypass key: __tail_gap must be a single interval ending at
//             the record end (offset 6)                        <- exit 1
//     $ copybook verify ...
//     verify: 1 record(s) OK, byte-identical roundtrip        <- 内存路径说没事
//
// ## 机理
//
// 两条判据各自都有充分的审计依据，但它们描述的不是同一个几何：
//
//   - `tail_spec_reaches_record_end`（encode.mbt，2026-11-15 审计）要求
//     `__tail_gap` 是**恰好一个**后缀区间，理由是"decode 的尾部空洞恒为单个
//     后缀区间" —— 该结论对 `redefines_occurs_tail_roundtrip_test.mbt` 那种
//     「视图嵌在 OCCURS 组里」的形态成立；
//   - 但 `OCCURS` 直接写在 **REDEFINES 项自身**上时（parser 接受，见
//     `field_will_write_mirror_wbtest.mbt`），视图的每个元素都在主视图
//     `M` 的元素**之间**留洞：`V(1)` 覆盖 0..2、`V(2)` 覆盖 2..4、`V(3)`
//     覆盖 4..6，而主视图只覆盖 0..2。于是尾部区间 [2,6) 里 3 和 5 两个字节
//     无人写入 —— **两个**区间，正是 decode 自己产出的形态。
//     （目标 `G` 自身没有 OCCURS，带 OCCURS 的是它的子项 `M` 与视图 `V`，
//     满足 IBM 对被重定义项 data-name-2 的约束。）
//
// 后果不是"少保真几个字节"，而是 `decode → JSONL → encode` 这条 README /
// API.md 明文承诺的往返**在 parser 接受的合法 copybook 上直接不可用**
// （encode exit 1、不写输出文件），而 verify 报 OK —— 与 CB-44 同一族：
// 两条路径结论矛盾，静默的那条看起来是绿的。
//
// ## 修法
//
// 不改判据的**语义**（"多区间带中洞必须拒绝"是 B3 审计的正确结论），只改
// 它对"decode 可能的输出"的刻画：把「恰好一个后缀区间」放宽成「**恰好等于
// 布局在当前值下真实存在的尾部空洞集**」。那个集合由 `primary_tail_gaps`
// 算出，本身就是 `decode` 写 `__tail_gap` 时用的同一个函数 —— 判据与产出
// 同源，中洞形态（`[[6,7],[8,10]]` 落在单个 [6,10) 空洞里）依旧被拒。

///|
fn tail_gap_occurs_view_layout() -> RecordLayout raise ParseError {
  compile_layout(
    parse_copybook(
      "01 REC.\n  05 G.\n    10 M PIC X(1) OCCURS 2 TIMES.\n  05 V REDEFINES G OCCURS 3 TIMES.\n    10 A PIC X(1).\n    10 B PIC 9(1).\n",
    ),
  )
}

///|
/// 6 字节：M(1)=0..1、M(2)=1..2；V 的 A 元素在 0/2/4，B 元素在 1/3/5。
/// 0x40 让 A 解成空格、B 解不出（zoned 区号 0x4）→ Null → 3 和 5 是洞。
fn tail_gap_occurs_view_record() -> Bytes {
  b"\xC1\x40\xC2\x40\xC3\x40"
}

///|
test "decode 自己产出的多区间 __tail_gap 必须能被 encode 接受（CB-45）" {
  let layout = tail_gap_occurs_view_layout()
  let original = tail_gap_occurs_view_record()
  let row = decode_record(layout, original).unwrap()
  let jsonl = render_jsonl(layout, [row])
  // 先钉住"decode 确实产出两个区间"这个前提：如果哪天 decode 改成别的形态，
  // 这条用例要跟着改，而不是悄悄退化成单区间、把下面的往返变成空断言。
  assert_true(jsonl.contains("\"__tail_gap\":[[3,4],[5,6]]"))
  let parsed = parse_jsonl_row(layout, jsonl).unwrap()
  match encode_record(layout, parsed) {
    Ok(b) => assert_eq(b, original)
    Err(e) =>
      fail(
        "encode rejected the JSONL decode itself produced: \{e.to_display()}",
      )
  }
}

///|
test "多区间带中洞的 __tail_gap 仍然必须被拒绝（B3 判据不退化）" {
  // [3,4) 与 [5,6) 是真实空洞；[2,3) 是 V(2).A 写着的字节，不在空洞里。
  // 把它塞进几何就是"中洞"形态，必须继续报错 —— 放宽判据不能把这条放走。
  let layout = tail_gap_occurs_view_layout()
  let line = "{\"REC.G.M(1)\":\"A\",\"REC.V.A(1)\":\"A\",\"REC.G.M(2)\":\"\",\"REC.V.B(1)\":null,\"REC.V.A(2)\":\"B\",\"REC.V.B(2)\":null,\"REC.V.A(3)\":\"C\",\"REC.V.B(3)\":null,\"__tail_hex\":\"404040\",\"__tail_gap\":[[2,3],[3,4],[5,6]]}"
  let parsed = parse_jsonl_row(layout, line).unwrap()
  match encode_record(layout, parsed) {
    Ok(b) =>
      fail(
        "tail geometry covering a written byte must be rejected, got \{b.length()} byte(s)",
      )
    Err(e) => assert_true(e.to_display().contains("__tail_gap"))
  }
}
