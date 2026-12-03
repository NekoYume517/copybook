"""Kill the quadratic in check_redefine_overlap for REDEFINES chains.

The scan walks every leaf whose offset < ve and skips `other.redefine_group ==
view.redefine_group` one leaf at a time. A chain `V1 REDEFINES V0`,
`V2 REDEFINES V1`, ... puts *all* leaves in one group at one offset, so every
view scans all n leaves and skips all of them: O(n^2) for zero findings
(feathers: 16000 redefines -> 7.7 s).

Fix: precompute, for each leaf index, the end of the maximal run of following
leaves that share its redefine_group. Leaves are already offset-sorted, so a
run is a contiguous index range, and the scan jumps over a run instead of
stepping through it. Same-group runs are skipped in O(1); the candidate set and
the iteration order are unchanged, so the reported offender is byte-identical.
"""

PATH = "src/layout.mbt"

OLD_PREFIX = """  let premax_end : Array[Int64] = []
  let mut best = 0L
  for f in leaves {
    let e = f.offset.to_int64() + f.total_length.to_int64()
    if e > best {
      best = e
    }
    premax_end.push(best)
  }
"""

NEW_PREFIX = """  let premax_end : Array[Int64] = []
  let mut best = 0L
  for f in leaves {
    let e = f.offset.to_int64() + f.total_length.to_int64()
    if e > best {
      best = e
    }
    premax_end.push(best)
  }
  // **同组连跑区间**（2026-12-03 性能轮）：`run_end[i]` 是从 i 开始、与
  // `leaves[i]` 同一个 `redefine_group` 的连续段的下一个下标（不含）。
  //
  // 判据里 `other.redefine_group == view.redefine_group` 一律 `continue`
  // —— 也就是「同组的一个都不看」。而 REDEFINES 链
  // (`V1 REDEFINES V0`, `V2 REDEFINES V1`, …) 把**全部**叶子放进同一个组、
  // 落在同一个偏移上，于是每个视图都要扫完 n 个叶子、再逐个跳过：
  // 零发现的 O(n²)。实测 4000 条 0.77 s、8000 条 2.03 s、16000 条 7.73 s，
  // 而同样规模不带 REDEFINES 的布局只要 0.2 s。
  //
  // 叶子已按 offset 升序（`compile_layout` 保证），同组叶子在同一偏移附近，
  // 因此一段同组叶子是**连续下标**。预计算之后，跳过一整段是 O(1)，
  // 候选集合与遍历顺序都不变（报错指向的字段与旧实现相同）。
  let run_end : Array[Int32] = []
  let mut i = 0
  while i < n {
    let mut k = i + 1
    while k < n && leaves[k].redefine_group == leaves[i].redefine_group {
      k = k + 1
    }
    let mut j = i
    while j < k {
      run_end.push(k)
      j = j + 1
    }
    i = k
  }
"""

OLD_LOOP = """    let mut j = start
    while j < n {
      let other = leaves[j]
      if other.offset >= ve {
        break
      }
      j = j + 1
      if other.redefine_group == view.redefine_group {
        continue
      }
"""

NEW_LOOP = """    let mut j = start
    while j < n {
      let other = leaves[j]
      if other.offset >= ve {
        break
      }
      if other.redefine_group == view.redefine_group {
        // 跳过整段同组叶子，而不是一个一个 continue（见 run_end 的说明）
        j = run_end[j]
        continue
      }
      j = j + 1
"""


def main() -> None:
    with open(PATH, encoding="utf-8") as f:
        s = f.read()
    assert s.count(OLD_PREFIX) == 1, s.count(OLD_PREFIX)
    s = s.replace(OLD_PREFIX, NEW_PREFIX)
    assert s.count(OLD_LOOP) == 1, s.count(OLD_LOOP)
    s = s.replace(OLD_LOOP, NEW_LOOP)
    with open(PATH, "w", encoding="utf-8", newline="\n") as f:
        f.write(s)
    print("patched", PATH)


if __name__ == "__main__":
    main()
