"""Rewrite render_jsonl's per-row body: one pass over fields, and skip the gap
machinery entirely when the layout has no static gaps.

Two independent facts justify this:
  * `field_value` was called three times per (row, field) — once for the value
    map, once for __nibbles, once for __float_hex. One pass produces all three.
  * dynamic gaps ⊆ static gaps: `written_intervals(layout, Some(row))` can only
    add fields to the writing set (a redefining view with a value writes; with
    None it is assumed not to), so `complement_gaps` can only shrink. Therefore
    "this layout has no static gap" implies "no row has a gap", and the two
    per-row calls to primary_tail_gaps / filler_gaps are pure waste.
"""

PATH = "src/output.mbt"

OLD = """  let sb = StringBuilder()
  for row in rows {
    let obj : Map[String, Json] = Map([])
    for field in layout.fields {
      // 取值口径与 encode_field / parse_jsonl_row / field_will_write 同一个
      // `field_value`（C4）：完整路径 → 裸路径 → 裸名，裸键只服务第一项。
      let v = match field_value(field, row) {
        Some(x) => x
        None => Null
      }
      obj[field.path] = cell_to_json(v)
    }
""" 

NEW = """  let sb = StringBuilder()
  // **没有静态空洞 = 没有动态空洞**（2026-12-03 性能轮）：
  // `written_intervals(layout, Some(row))` 只会比 `written_intervals(layout,
  // None)` 多（值为非 Null 的重定义视图会写，而 `None` 一律按「不写」估），
  // 所以 `complement_gaps` 的动态结果只能是静态结果的**子集**。静态洞集为
  // 空时，逐行再算两遍空洞是纯浪费 —— 而且那两遍各带一次排序。
  // 绝大多数真实布局没有洞，这条短路把每条记录省下两次 O(字段数 log 字段数)。
  let has_gaps = layout_static_gaps(layout).length() > 0
  for row in rows {
    let obj : Map[String, Json] = Map([])
    let nib : Map[String, Json] = Map([])
    let floats : Map[String, Json] = Map([])
    // **一遍遍历产出三份旁路信息**（2026-12-03 性能轮）：此前这里对
    // `layout.fields` 走了三趟，每趟都为每个字段调一次 `field_value`
    // （一次 map 查找 + 可能一次下标剥离）。值是同一个值，查三遍没有意义。
    // 键的插入顺序保持不变（先全部字段，再按 __nibbles / __float_hex /
    // __tail_hex / __tail_gap / __filler_hex / __filler_gap 追加），
    // 输出与旧实现逐字节相同。
    for field in layout.fields {
      // 取值口径与 encode_field / parse_jsonl_row / field_will_write 同一个
      // `field_value`（C4）：完整路径 → 裸路径 → 裸名，裸键只服务第一项。
      let v = match field_value(field, row) {
        Some(x) => x
        None => Null
      }
      obj[field.path] = cell_to_json(v)
      match v {
        Decimal(d) =>
          match (d.sign_nibble, d.pad_nibble) {
            (None, None) => ()
            (sn, pn) => {
              let entry : Map[String, Json] = Map([])
              match sn {
                Some(n) => entry["sign"] = Json::number(n.to_double())
                None => ()
              }
              match pn {
                Some(n) => entry["pad"] = Json::number(n.to_double())
                None => ()
              }
              nib[field.path] = Json::object(entry)
            }
          }
        FloatRaw(_, raw) =>
          floats[field.path] = Json::string(bytes_to_hex_lower(raw))
        _ => ()
      }
    }
"""


def main() -> None:
    with open(PATH, encoding="utf-8") as f:
        s = f.read()
    assert s.count(OLD) == 1, s.count(OLD)
    s = s.replace(OLD, NEW)

    # Drop the now-dead nibbles loop (its body moved into the merge above).
    old_nib = """    let nib : Map[String, Json] = Map([])
    for field in layout.fields {
      let v = match field_value(field, row) {
        Some(x) => x
        None => Null
      }
      match v {
        Decimal(d) =>
          match (d.sign_nibble, d.pad_nibble) {
            (None, None) => ()
            (sn, pn) => {
              let entry : Map[String, Json] = Map([])
              match sn {
                Some(n) => entry["sign"] = Json::number(n.to_double())
                None => ()
              }
              match pn {
                Some(n) => entry["pad"] = Json::number(n.to_double())
                None => ()
              }
              nib[field.path] = Json::object(entry)
            }
          }
        _ => ()
      }
    }
"""
    assert s.count(old_nib) == 1, s.count(old_nib)
    s = s.replace(old_nib, "")

    old_floats = """    let floats : Map[String, Json] = Map([])
    for field in layout.fields {
      let v = match field_value(field, row) {
        Some(x) => x
        None => Null
      }
      match v {
        FloatRaw(_, raw) =>
          floats[field.path] = Json::string(bytes_to_hex_lower(raw))
        _ => ()
      }
    }
"""
    assert s.count(old_floats) == 1, s.count(old_floats)
    s = s.replace(old_floats, "")

    # Gate the two per-row gap computations on the static-gap short circuit.
    old_tail = """    let tail = layout_tail_gap_bytes(layout, row)
    if tail is Some((hex, gaps)) {"""
    new_tail = """    let tail = if has_gaps { layout_tail_gap_bytes(layout, row) } else { None }
    if tail is Some((hex, gaps)) {"""
    assert s.count(old_tail) == 1, s.count(old_tail)
    s = s.replace(old_tail, new_tail)

    old_fill = """    let filler = layout_filler_gap_bytes(layout, row)
    if filler is Some((hex, gaps)) {"""
    new_fill = """    let filler = if has_gaps {
      layout_filler_gap_bytes(layout, row)
    } else {
      None
    }
    if filler is Some((hex, gaps)) {"""
    assert s.count(old_fill) == 1, s.count(old_fill)
    s = s.replace(old_fill, new_fill)

    with open(PATH, "w", encoding="utf-8", newline="\n") as f:
        f.write(s)
    print("patched", PATH)


if __name__ == "__main__":
    main()
