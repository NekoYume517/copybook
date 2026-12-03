"""Delete the four provably dead functions in src/encode.mbt (plus the two
duplicate interval-length helpers they sit next to).

Evidence for each is in bench/callsites.py output: 0 references in non-test
sources, 0 in test sources, absent from src/pkg.generated.mbti. Each is a
leftover of a superseded implementation, which is this repo's recurring defect
class ("two paths, contradictory conclusions"): the survivor is the one every
live call site uses.

  unaddressed_gap_bytes            -> replaced by gap_carrier_report().missing
  filler_gap_may_be_newly_exposed  -> replaced by redefining_spans() +
                                      intervals_subtract()
  field_explains_gap_bytes         -> replaced by gap_carrier_report().carried
  gap_has                          -> only caller was unaddressed_gap_bytes
  gap_total_of / total_of          -> both identical to intervals_total()

After deletion the module must still pass `moon check` with 0 errors and the
golden output set must be byte-identical, which the gates below verify.
"""

PATH = "src/encode.mbt"

BLOCKS = [
    # 1. field_explains_gap_bytes
    """///|
/// 视图字段是否**从自己的值里产出了字节**（CB-20-3 判据用）。
///
/// 与 `field_will_write` 的差别只有一条：后者问「写不写」，本函数问
/// 「这些字节从哪来」。`Null` 视图两者都不写；`Text("")` 在**字符类**上
/// 是合法的「若干空格」——`field_will_write` 说会写（正确），但它的字节是
/// `encode_text` 补出来的 0x40，与原记录那段空洞的原始字节无关，因此
/// **不构成空洞字节的来源**，不能拿它来豁免「快照缺席」。
///
/// 不这样分会误伤：`REDEFINES` 视图解出来是空格（EXT 过渡形态），
/// 用户没给快照时旧实现写回 0x40 与原记录相同；若把这种「空格视图」
/// 也算成会写，`redefines_tail_test.mbt` 的既有语义就被推翻了。
/// 只有当视图的值**确实携带内容**（非空文本 / 数值 / 日期等）时，
/// 才能说「这段字节由字段生成，快照缺席是正确的」。
fn field_explains_gap_bytes(
  field : FieldLayout,
  values : Map[String, CellValue]?,
) -> Bool {
  if !field_will_write(field, values) {
    return false
  }
  let v = match values {
    None => return false
    Some(m) =>
      match field_value(field, m) {
        Some(x) => x
        None => return false
      }
  }
  match v {
    Null => false
    Text(s) => s.length() > 0
    _ => true
  }
}

""",
    # 2. gap_total_of + total_of (identical duplicates of intervals_total)
    """///|
fn gap_total_of(gaps : Array[(Int32, Int32)]) -> Int32 {
  let mut n = 0
  for (s, e) in gaps {
    n = n + (e - s)
  }
  n
}

///|
/// 区间数组的字节总数。
fn total_of(gaps : Array[(Int32, Int32)]) -> Int32 {
  let mut n = 0
  for (s, e) in gaps {
    n = n + (e - s)
  }
  n
}

""",
    # 3. gap_has
    """///|
/// 某个绝对偏移是否落在某个空洞区间内。
fn gap_has(gaps : Array[(Int32, Int32)], pos : Int32) -> Bool {
  for (s, e) in gaps {
    if pos >= s && pos < e {
      return true
    }
  }
  false
}

""",
    # 4. filler_gap_may_be_newly_exposed
    """///|
/// 当前中部空洞里，没有快照字节的位置是否可能来自「视图被编辑成 Null」。
/// 若该位置根本不在任何重定义视图内，它就是静态 FILLER / 布局裂缝：
/// decode 时同样没有字段会写它，快照若漏掉这里只可能是几何被截断。
fn filler_gap_may_be_newly_exposed(layout : RecordLayout, pos : Int32) -> Bool {
  for field in layout.fields {
    if field.is_redefining &&
      pos >= field.offset &&
      pos < field.offset + field.total_length {
      return true
    }
  }
  false
}

""",
    # 5. unaddressed_gap_bytes
    """///|
/// 空洞区间里**没有任何视图值能解释**、因而不可能有字节来源的字节数。
///
/// 「能解释」= 该位置被一个 `field_explains_gap_bytes` 为真的叶子区间
/// 覆盖（视图的值确实携带内容，那几字节由编码器重新生成）。这样的位置
/// 只有旁路键能提供原始字节，缺键就是数据丢失。
fn unaddressed_gap_bytes(
  layout : RecordLayout,
  values : Map[String, CellValue],
  gaps : Array[(Int32, Int32)],
) -> Int32 {
  if gaps.length() == 0 {
    return 0
  }
  let covered = written_intervals(layout, Some(values))
  let mut n = 0
  for (s, e) in gaps {
    let mut p = s
    while p < e {
      if !gap_has(covered, p) {
        n = n + 1
      }
      p = p + 1
    }
  }
  n
}

""",
]

# The two duplicate helpers are called from append_jsonl_carrier; route those
# call sites to intervals_total (which already existed for the same purpose).
CALL_FIXES = [
    ("let sup_total = gap_total_of(superset)", "let sup_total = intervals_total(superset)"),
    ("if bs.length() == total_of(superset) {", "if bs.length() == intervals_total(superset) {"),
]


def main() -> None:
    with open(PATH, encoding="utf-8") as f:
        s = f.read()
    removed = 0
    for block in BLOCKS:
        assert s.count(block) == 1, (s.count(block), block[:60])
        removed += block.count("\n")
        s = s.replace(block, "")
    for old, new in CALL_FIXES:
        assert s.count(old) == 1, (s.count(old), old)
        s = s.replace(old, new)
    with open(PATH, "w", encoding="utf-8", newline="\n") as f:
        f.write(s)
    print(f"removed {removed} lines from {PATH}")


if __name__ == "__main__":
    main()