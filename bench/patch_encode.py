"""encode_record / encode_records: hoist layout-invariant work.

* `check_layout_encode_bounds` ran per record; it depends only on the layout.
* `gap_carrier_report` computed two gap sets per record. When the layout has no
  static gap, the dynamic report is provably empty: `carried`, `open_gaps` and
  `missing` are all derived from `gaps`, which is a subset of the static one.

Validation of bypass keys is untouched — malformed-geometry and
two-carriers-for-one-hole errors still fire on every row.
"""

PATH = "src/encode.mbt"

OLD_SIG = """pub fn encode_record(
  layout : RecordLayout,
  values : Map[String, CellValue],
) -> Result[Bytes, DecodeError] {
  // **唯一的区间守卫**（C1）：手工布局的越界字段在这里报 FieldOutOfBounds，
  // 而不是在 Writer::set 里越界 panic。详见 check_layout_encode_bounds 的注释。
  match check_layout_encode_bounds(layout) {
    Some(e) => return Err(e)
    None => ()
  }
  let w = Writer::new(layout.byte_length)
"""

NEW_SIG = """pub fn encode_record(
  layout : RecordLayout,
  values : Map[String, CellValue],
) -> Result[Bytes, DecodeError] {
  encode_record_with(layout, layout_facts(layout), values)
}

///|
/// `encode_record` 的批量形态：布局事实与空洞报告由调用方复用。
///
/// 语义与单记录入口**逐字节相同** —— 少做的只有那两项只依赖布局的工作
/// （边界校验、静态空洞判定）。详见 `LayoutFacts`。
fn encode_record_with(
  layout : RecordLayout,
  facts : LayoutFacts,
  values : Map[String, CellValue],
) -> Result[Bytes, DecodeError] {
  // **唯一的区间守卫**（C1）：手工布局的越界字段在这里报 FieldOutOfBounds，
  // 而不是在 Writer::set 里越界 panic。详见 check_layout_encode_bounds 的注释。
  match facts.bounds_error {
    Some(e) => return Err(e)
    None => ()
  }
  let w = Writer::new(layout.byte_length)
"""

OLD_REPORT = """  let report = gap_carrier_report(layout, values)
  match values.get("__record_bytes") {"""

NEW_REPORT = """  // **没有静态空洞 ⇒ 没有动态空洞**（2026-12-03 性能轮）：动态洞集是静态
  // 洞集的子集（`written_intervals(…, Some(row))` 只会比 `None` 多写，所以
  // `complement_gaps` 只会更小），静态为空时这份报告恒为空：`carried` /
  // `open_gaps` 皆空、`missing = 0`。于是回填是空操作、缺载体判据不可能命中。
  // 逐条记录重算两趟 `written_intervals`（每趟带一次排序）因此是纯浪费。
  //
  // 旁路键的**合法性**校验不受影响 —— 下面各分支的 malformed / 互斥判据
  // 照旧逐条记录执行，只有「算空洞集」这一步被跳过。
  let empty_gaps : Array[(Int32, Int32)] = []
  let report : GapCarrierReport = if facts.has_static_gaps() {
    gap_carrier_report(layout, values)
  } else {
    { gaps: empty_gaps, carried: empty_gaps, open_gaps: empty_gaps, missing: 0 }
  }
  match values.get("__record_bytes") {"""

OLD_BATCH = """  let out : Array[Byte] = []
  for row in rows {
    let r = encode_record(layout, row)
"""

NEW_BATCH = """  // **布局事实算一次**（2026-12-03 性能轮）：见 `LayoutFacts`。
  let facts = layout_facts(layout)
  let out : Array[Byte] = []
  for row in rows {
    let r = encode_record_with(layout, facts, row)
"""

OLD_RT = """  // 宽容版解码：主视图失败照样报错，重定义视图失败置 Null
  let values = match decode_record(layout, record) {
    Ok(v) => v
    Err(e) => return Err(e)
  }"""

NEW_RT = """  // **布局事实算一次**（2026-12-03 性能轮）：`verify` 的每条记录都要走
  // 「解码 + 编码」两遍，而两个方向此前各自重算同一批只依赖布局的事实。
  let facts = layout_facts(layout)
  // 宽容版解码：主视图失败照样报错，重定义视图失败置 Null
  let values = match decode_record_with(layout, facts, record, false) {
    Ok(v) => v
    Err(e) => return Err(e)
  }"""

OLD_RT2 = """  let reencoded = match encode_record(layout, values) {"""

NEW_RT2 = """  let reencoded = match encode_record_with(layout, facts, values) {"""


def main() -> None:
    with open(PATH, encoding="utf-8") as f:
        s = f.read()
    for old, new in (
        (OLD_SIG, NEW_SIG),
        (OLD_REPORT, NEW_REPORT),
        (OLD_BATCH, NEW_BATCH),
        (OLD_RT, NEW_RT),
        (OLD_RT2, NEW_RT2),
    ):
        assert s.count(old) == 1, (s.count(old), old[:60])
        s = s.replace(old, new)
    with open(PATH, "w", encoding="utf-8", newline="\n") as f:
        f.write(s)
    print("patched", PATH)


if __name__ == "__main__":
    main()
