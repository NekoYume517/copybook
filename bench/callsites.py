"""Callsite scan over non-test MoonBit sources.

For every declared function / struct / enum, count references in:
  * non-test sources (src/*.mbt minus *_test.mbt, cmd/copybook/*.mbt minus *_wbtest.mbt)
  * test sources
  * the published API surface (pkg.generated.mbti)

A declaration with 0 non-test references and 0 test references and not in the
mbti is dead. A declaration with 0 non-test references but present in the mbti
is advertised API (deletion would break a contract).

MoonBit identifiers are lowercase_with_underscores for values and
UpperCamelCase for types; both are matched case-sensitively as whole tokens.
"""

import json
import re
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

DECL_RE = re.compile(
    r"^(?:(?:pub(?:\(all\))?)\s+)?"
    r"(?:(?:async)\s+)?"
    r"(?:fn|let|const|struct|enum|type|traitalias)\b"
)


def is_test(path: Path) -> bool:
    n = path.name
    return n.endswith("_test.mbt") or n.endswith("_wbtest.mbt")


def strip_comments(src: str) -> str:
    """Remove // line comments and /* */ blocks, preserving line count."""
    out = []
    i = 0
    n = len(src)
    while i < n:
        c = src[i]
        if c == '"':
            # string literal: copy through, handling escapes
            out.append(c)
            i += 1
            while i < n:
                if src[i] == "\\":
                    out.append(src[i])
                    i += 1
                    if i < n:
                        out.append(src[i])
                        i += 1
                    continue
                out.append(src[i])
                if src[i] == '"':
                    i += 1
                    break
                i += 1
            continue
        if c == "/" and i + 1 < n and src[i + 1] == "/":
            while i < n and src[i] != "\n":
                i += 1
            continue
        if c == "/" and i + 1 < n and src[i + 1] == "*":
            i += 2
            while i + 1 < n and not (src[i] == "*" and src[i + 1] == "/"):
                if src[i] == "\n":
                    out.append("\n")
                i += 1
            i += 2
            continue
        out.append(c)
        i += 1
    return "".join(out)


def collect_decls(files):
    """(name, kind, file, line) for every top-level declaration."""
    decls = []
    for f in files:
        src = strip_comments(f.read_text(encoding="utf-8", errors="replace"))
        for lineno, line in enumerate(src.split("\n"), 1):
            if not DECL_RE.match(line):
                continue
            # `fn Name(` / `fn[T] Name(` / `fn Name::method(` / `struct Name`
            m = re.search(
                r"\bfn\s*(?:\[[^\]]*\])?\s*([A-Za-z_][A-Za-z0-9_]*)", line
            )
            if m:
                decls.append((m.group(1), "fn", f, lineno, line.strip()))
                continue
            m = re.search(r"\b(?:let|const)\s+(?:mut\s+)?([A-Za-z_][A-Za-z0-9_]*)", line)
            if m:
                decls.append((m.group(1), "value", f, lineno, line.strip()))
                continue
            m = re.search(r"\b(?:struct|enum|type)\s+([A-Za-z_][A-Za-z0-9_]*)", line)
            if m:
                decls.append((m.group(1), "type", f, lineno, line.strip()))
    return decls


def main():
    src_dir = ROOT / "src"
    cmd_dir = ROOT / "cmd"
    prod_files = [
        p
        for p in sorted(list(src_dir.glob("*.mbt")) + list(cmd_dir.rglob("*.mbt")))
        if not is_test(p)
    ]
    test_files = [
        p
        for p in sorted(list(src_dir.glob("*.mbt")) + list(cmd_dir.rglob("*.mbt")))
        if is_test(p)
    ]
    bench_files = sorted((ROOT / "bench").glob("*.mbt"))

    prod_text = {p: strip_comments(p.read_text(encoding="utf-8", errors="replace")) for p in prod_files}
    test_text = {p: strip_comments(p.read_text(encoding="utf-8", errors="replace")) for p in test_files}
    bench_text = {p: strip_comments(p.read_text(encoding="utf-8", errors="replace")) for p in bench_files}

    mbti_path = src_dir / "pkg.generated.mbti"
    mbti = mbti_path.read_text(encoding="utf-8") if mbti_path.exists() else ""

    decls = collect_decls(prod_files)
    # also declarations in bench (to attribute references)
    decls += collect_decls(bench_files)

    token_re = {name: re.compile(r"\b" + re.escape(name) + r"\b") for name, *_ in decls}

    def count(name, texts, exclude=None):
        n = 0
        for p, t in texts.items():
            if exclude is not None and p == exclude[0]:
                # subtract the declaration line itself
                t2 = "\n".join(
                    ("" if i == exclude[1] else ln)
                    for i, ln in enumerate(t.split("\n"), 1)
                )
                n += len(token_re[name].findall(t2))
            else:
                n += len(token_re[name].findall(t))
        return n

    rows = []
    for name, kind, f, lineno, decl_line in decls:
        if name in ("main", "init", "unused_function"):
            pass
        prod = count(name, prod_text, exclude=(f, lineno) if f in prod_text else None)
        test = count(name, test_text)
        bench = count(name, bench_text, exclude=(f, lineno) if f in bench_text else None)
        in_mbti = bool(re.search(r"\b" + re.escape(name) + r"\b", mbti))
        rows.append(
            {
                "name": name,
                "kind": kind,
                "file": str(f.relative_to(ROOT)),
                "line": lineno,
                "decl": decl_line,
                "prod_refs": prod,
                "test_refs": test,
                "bench_refs": bench,
                "in_mbti": in_mbti,
            }
        )

    rows.sort(key=lambda r: (r["prod_refs"], r["test_refs"], r["name"]))
    out = ROOT / "bench" / "callsites.json"
    out.write_text(json.dumps(rows, indent=1), encoding="utf-8")

    dead = [r for r in rows if r["prod_refs"] == 0 and r["test_refs"] == 0 and not r["in_mbti"]]
    dead_bench_only = [
        r for r in rows if r["prod_refs"] == 0 and r["test_refs"] == 0 and r["bench_refs"] > 0 and not r["in_mbti"]
    ]
    pub_unused = [r for r in rows if r["prod_refs"] == 0 and r["in_mbti"]]

    print(f"declarations scanned: {len(rows)}")
    print(f"prod files: {len(prod_files)}  test files: {len(test_files)}")
    print(f"\n=== dead: 0 prod refs, 0 test refs, not in mbti ({len(dead)}) ===")
    for r in dead:
        print(f"  {r['file']}:{r['line']}  {r['kind']:6} {r['name']}   | {r['decl'][:90]}")
    print(f"\n=== bench-only ({len(dead_bench_only)}) ===")
    for r in dead_bench_only:
        print(f"  {r['file']}:{r['line']}  {r['kind']:6} {r['name']}")
    print(f"\n=== advertised (in mbti) but 0 prod refs ({len(pub_unused)}) ===")
    for r in pub_unused:
        print(f"  {r['file']}:{r['line']}  {r['kind']:6} {r['name']}  test_refs={r['test_refs']}")


if __name__ == "__main__":
    main()
