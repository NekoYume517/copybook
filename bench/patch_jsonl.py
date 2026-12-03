"""Hoist parse_jsonl_row's per-line key index out of the per-line path.

The index (exact field paths, name -> owning base paths, base paths) depends
only on the layout. It was rebuilt for every single line, costing
split_index_suffix + three map builds per line. Now:

  * `parse_jsonl_row(layout, line)` keeps its exact signature and behaviour
    (it builds the index and parses one line).
  * `parse_jsonl_rows(layout, lines)` is a new entry that builds it once.
"""

PATH = "src/jsonl.mbt"

OLD_SIG = """pub fn parse_jsonl_row(
  layout : RecordLayout,
  line : String,
) -> Result[Map[String, CellValue], String] {
  let parsed = try @json.parse(line, preserve_number_repr=true) catch {"""

NEW_SIG = """pub fn parse_jsonl_row(
  layout : RecordLayout,
  line : String,
) -> Result[Map[String, CellValue], String] {
  parse_jsonl_row_indexed(layout, row_key_index(layout), line)
}

///|
/// 批量解析：**键索引只建一次**（2026-12-03 性能轮）。
///
/// `parse_jsonl_row` 每行都要建三张只依赖布局的表（精确路径集合、
/// 裸名 → 归属基路径、基路径集合），建一次的成本是
/// `字段数 × (一次 split_index_suffix + 三次 map 插入)`。`encode` 是逐行调用
/// 它，于是同一份索引被重建了「行数」遍 —— 实测在 70 字段 × 5000 行的输入上
/// 占 `parse_jsonl_row` 自身时间的近一半，全是重复劳动。
///
/// 语义与逐行调用 `parse_jsonl_row` **逐字节相同**：单行入口走的还是同一条
/// `parse_jsonl_row_indexed`，只是索引从外面传进来。
///
/// 返回值与输入行一一对应（含 `Err`），由调用方决定遇到错误时是否继续。
pub fn parse_jsonl_rows(
  layout : RecordLayout,
  lines : Array[String],
) -> Array[Result[Map[String, CellValue], String]] {
  let index = row_key_index(layout)
  let out : Array[Result[Map[String, CellValue], String]] = []
  for line in lines {
    out.push(parse_jsonl_row_indexed(layout, index, line))
  }
  out
}

///|
/// 只依赖布局的键索引 —— 「这一行允许出现哪些键」的权威判据。
///
/// 三张表的含义见 `parse_jsonl_row_indexed` 里的注释。它是 `priv`，因为它是
/// 实现细节：调用方要么用单行入口（自己建），要么用批量入口（建一次）。
priv struct RowKeyIndex {
  /// 精确的完整字段路径集合（`R.A(1)`）
  field_paths : Map[String, Bool]
  /// 裸名 → 它归属的**基路径**（去下标），多于一个即歧义
  name_owners : Map[String, Array[String]]
  /// 基路径集合（`R.A`，某个字段完整路径去掉下标后的形态）
  base_paths : Map[String, Bool]
}

///|
/// 建键索引。遍历一次 `layout.fields`，与旧实现逐行做的那件事同源。
fn row_key_index(layout : RecordLayout) -> RowKeyIndex {
  let name_owners : Map[String, Array[String]] = Map([])
  let field_paths : Map[String, Bool] = Map([])
  let base_paths : Map[String, Bool] = Map([])
  for field in layout.fields {
    field_paths[field.path] = true
    let (base, _) = split_index_suffix(field.path)
    if field.path != base {
      base_paths[base] = true
    }
    let owners = match name_owners.get(field.name) {
      Some(a) => a
      None => {
        let a : Array[String] = []
        name_owners[field.name] = a
        a
      }
    }
    if !owners.contains(base) {
      owners.push(base)
    }
  }
  { field_paths, name_owners, base_paths, }
}

///|
/// 单行解析的实体：索引由调用方提供（单行入口自己建，批量入口建一次）。
fn parse_jsonl_row_indexed(
  layout : RecordLayout,
  index : RowKeyIndex,
  line : String,
) -> Result[Map[String, CellValue], String] {
  let parsed = try @json.parse(line, preserve_number_repr=true) catch {"""

# The inline index build inside the Object branch is replaced by reads from
# `index`. Its block spans from the three `let` bindings through the
# `ambiguity_of` closure.
OLD_INDEX = """      let name_owners : Map[String, Array[String]] = Map([])
      let field_paths : Map[String, Bool] = Map([])
"""

NEW_INDEX = """      let name_owners = index.name_owners
      let field_paths = index.field_paths
"""

OLD_BASEPATHS = """      let base_paths : Map[String, Bool] = Map([])
      for field in layout.fields {
        field_paths[field.path] = true
        let (base, _) = split_index_suffix(field.path)
        if field.path != base {
          base_paths[base] = true
        }
        let owners = match name_owners.get(field.name) {
          Some(a) => a
          None => {
            let a : Array[String] = []
            name_owners[field.name] = a
            a
          }
        }
        if !owners.contains(base) {
          owners.push(base)
        }
      }
"""

NEW_BASEPATHS = """      let base_paths = index.base_paths
"""


def main() -> None:
    with open(PATH, encoding="utf-8") as f:
        s = f.read()

    assert s.count(OLD_SIG) == 1, s.count(OLD_SIG)
    s = s.replace(OLD_SIG, NEW_SIG)

    assert s.count(OLD_INDEX) == 1, s.count(OLD_INDEX)
    s = s.replace(OLD_INDEX, NEW_INDEX)

    assert s.count(OLD_BASEPATHS) == 1, s.count(OLD_BASEPATHS)
    s = s.replace(OLD_BASEPATHS, NEW_BASEPATHS)

    with open(PATH, "w", encoding="utf-8", newline="\n") as f:
        f.write(s)
    print("patched", PATH)


if __name__ == "__main__":
    main()
