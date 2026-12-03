"""One-shot patch: split decode_record_impl into a single-record wrapper plus a
batch form that takes precomputed LayoutFacts."""

PATH = "src/decode.mbt"

OLD_HEAD = """fn decode_record_impl(
  layout : RecordLayout,
  record : BytesView,
  strict : Bool,
) -> Result[Map[String, CellValue], DecodeError] {
"""

NEW_HEAD = """fn decode_record_impl(
  layout : RecordLayout,
  record : BytesView,
  strict : Bool,
) -> Result[Map[String, CellValue], DecodeError] {
  decode_record_with(layout, layout_facts(layout), record, strict)
}

///|
/// `decode_record_impl` 的批量形态：布局事实由调用方算一次。
///
/// 语义与单记录入口**逐字节相同** —— 区别只是那三项只依赖布局的工作
/// （边界校验、尾部空洞、中部空洞）不再按记录重算。详见 `LayoutFacts`。
fn decode_record_with(
  layout : RecordLayout,
  facts : LayoutFacts,
  record : BytesView,
  strict : Bool,
) -> Result[Map[String, CellValue], DecodeError] {
"""

OLD_BOUNDS = """  match check_layout_encode_bounds(layout) {
    Some(e) => return Err(e)
    None => ()
  }
  if record.length() < layout.byte_length {
    return Err(RecordTooShort(layout.byte_length, record.length()))
  }
  let out : Map[String, CellValue] = Map([])
"""

NEW_BOUNDS = """  match facts.bounds_error {
    Some(e) => return Err(e)
    None => ()
  }
  if record.length() < layout.byte_length {
    return Err(RecordTooShort(layout.byte_length, record.length()))
  }
  let out : Map[String, CellValue] = Map([])
"""

# The gap-attachment condition, which must read the precomputed totals.
OLD_GAPS = """  if !strict &&
    primary_tail_gaps(layout, None).length() +
    filler_gaps(layout, None).length() >
    0 {
    out["__record_bytes"] = Bytes(record.to_bytes())
  }
"""

NEW_GAPS = """  if !strict && facts.has_static_gaps() {
    out["__record_bytes"] = Bytes(record.to_bytes())
  }
"""


def main() -> None:
    with open(PATH, encoding="utf-8") as f:
        s = f.read()

    assert s.count(OLD_HEAD) == 1, s.count(OLD_HEAD)
    s = s.replace(OLD_HEAD, NEW_HEAD)

    # OLD_BOUNDS appears twice: decode_record_with (just inserted) and
    # decode_record_ordered. Patch only the first.
    # decode_record_ordered collects Array[CellValue], so its bounds block
    # differs; only the block just inserted into decode_record_with matches.
    assert s.count(OLD_BOUNDS) == 1, s.count(OLD_BOUNDS)
    s = s.replace(OLD_BOUNDS, NEW_BOUNDS)

    assert s.count(OLD_GAPS) == 1, s.count(OLD_GAPS)
    s = s.replace(OLD_GAPS, NEW_GAPS)

    with open(PATH, "w", encoding="utf-8", newline="\n") as f:
        f.write(s)
    print("patched", PATH)


if __name__ == "__main__":
    main()
