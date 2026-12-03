"""Make intervals_subtract a single-pass merge instead of O(|a| * |b|).

The first version restarted the scan of `b` for every interval of `a`, which is
quadratic when both sides have many intervals — exactly the shape a layout with
hundreds of FILLER holes produces. One pass with a monotone cursor over `b`
gives O(|a| + |b|).
"""

PATH = "src/encode.mbt"

OLD = """fn intervals_subtract(
  a : Array[(Int32, Int32)],
  b : Array[(Int32, Int32)],
) -> Array[(Int32, Int32)] {
  let out : Array[(Int32, Int32)] = []
  for (as_, ae) in a {
    let mut cur = as_
    for (bs, be) in b {
      if be <= cur {
        continue
      }
      if bs >= ae {
        break
      }
      if bs > cur {
        out.push((cur, bs))
      }
      if be > cur {
        cur = be
      }
      if cur >= ae {
        break
      }
    }
    if cur < ae {
      out.push((cur, ae))
    }
  }
  out
}
"""

NEW = """fn intervals_subtract(
  a : Array[(Int32, Int32)],
  b : Array[(Int32, Int32)],
) -> Array[(Int32, Int32)] {
  let out : Array[(Int32, Int32)] = []
  // 单调游标：`b` 已升序且互不相交，所以「已经结束于 cur 之前的 b 段」对
  // 后面所有 `a` 段都不再有意义，`j` 只前进不回退 —— 单趟 O(|a| + |b|)。
  // 首版对每个 `a` 段都从头扫 `b`，在「几百个 FILLER 洞」的布局上是
  // O(|a| × |b|)，把上一步刚省下的时间又还了回去。
  let mut j = 0
  for (as_, ae) in a {
    let mut cur = as_
    while j < b.length() && b[j].1 <= cur {
      j = j + 1
    }
    let mut k = j
    while k < b.length() {
      let (bs, be) = b[k]
      if bs >= ae {
        break
      }
      if bs > cur {
        out.push((cur, bs))
      }
      if be > cur {
        cur = be
      }
      if cur >= ae {
        break
      }
      k = k + 1
    }
    if cur < ae {
      out.push((cur, ae))
    }
  }
  out
}
"""


def main() -> None:
    with open(PATH, encoding="utf-8") as f:
        s = f.read()
    assert s.count(OLD) == 1, s.count(OLD)
    s = s.replace(OLD, NEW)
    with open(PATH, "w", encoding="utf-8", newline="\n") as f:
        f.write(s)
    print("patched", PATH)


if __name__ == "__main__":
    main()