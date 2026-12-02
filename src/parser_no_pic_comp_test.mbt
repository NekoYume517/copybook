// 无 PIC 的 `COMP` / `COMP-3` 被静默丢弃（CB-46，2026-12-03 第四十三轮审计）
//
// ## 缺陷
//
// `parse_entry_clauses` 的 `final_pic` 只有一支会为「没有 PIC 子句的浮动项」
// 合成 PicClause —— `Some(Comp1) | Some(Comp2)`（4 / 8 字节固定宽度，位数
// 无关紧要）。`COMP` / `COMP-3` 落进 `_ => None`，于是这项变成
// `pic == None` 的**零长度组项**：不进 leaves、不占字节、不报错。
//
//     $ copybook layout <<'EOF'
//         01 R.
//            05 A PIC X(1).
//            05 B COMP-3.
//            05 C PIC X(1).
//     EOF
//     RECORD: R                    LENGTH: 2 bytes      <- 少了 B 的字节
//     OFFSET  LENGTH  TYPE        NAME
//          0       1  X(1)        R.A
//          1       1  X(1)        R.C                 <- 静默前移
//     exit 0，stderr 一个字节都没有
//
// 危害不是"少了一个字段"，而是**它后面每个字段的偏移都错**：真实记录里
// `C` 在偏移 2 之后，布局说 1；`decode` 从错位处读出来的每个值都是别的
// 字段的字节，而 `verify` 只按这份错布局自洽地往返，报 `byte-identical`。
//
// ## 为什么不能"照旧静默"
//
// 无 PIC 的 COMP-1 / COMP-2 合法（宽度固定），`layout_test.mbt` 已锁定；
// 但 COMP / COMP-3 的字节宽度**完全由 PIC 位数决定**
// （`ceil((digits+1)/2)` / `2|4|8`），没有 PIC 就没有宽度可言。COBOL 里
// `05 B COMP-3.` 没有 PIC 时各方言给出的默认宽度不一致，本项目既没声明
// 支持也没声明拒绝 —— 而「不声明就静默变成零长度」正是「绝不静默修正」
// 要拒绝的形态（与 CB-19-2 把 COMP-1 从空组救回来同族）。
//
// 修法取**显式拒绝**：`COMP` / `COMP-3` 没有 PIC 时在解析期报错，指出
// 缺什么。这样既不会静默丢字段，也不去猜一个方言相关的默认宽度。

///|
/// 解析结果收成 `Result`（`parse_copybook` / `compile_layout` 都 raise）。
fn no_pic_comp_specs(src : String) -> Result[Array[FieldSpec], ParseError] {
  try Ok(parse_copybook(src)) catch {
    e => Err(e)
  } noraise {
    v => v
  }
}

///|
fn no_pic_comp_layout(src : String) -> Result[RecordLayout, ParseError] {
  match no_pic_comp_specs(src) {
    Err(e) => Err(e)
    Ok(specs) =>
      try Ok(compile_layout(specs)) catch {
        e => Err(e)
      } noraise {
        v => v
      }
  }
}

///|
test "无 PIC 的 COMP-3 必须被拒绝，而不是静默变成零长度组项（CB-46）" {
  let src = "01 R.\n  05 A PIC X(1).\n  05 B COMP-3.\n  05 C PIC X(1).\n"
  match no_pic_comp_layout(src) {
    Ok(layout) =>
      fail(
        "COMP-3 without PIC was accepted silently: record length \{layout.byte_length}, \{layout.fields.length()} leaf field(s) (expected a parse error; B has no width without PIC)",
      )
    Err(e) =>
      assert_true(
        e.to_display().contains("PIC"),
        msg="the rejection must name the missing PIC clause, got: \{e.to_display()}",
      )
  }
}

///|
test "无 PIC 的 COMP 必须被拒绝，而不是静默变成零长度组项（CB-46）" {
  let src = "01 R.\n  05 A PIC X(1).\n  05 B COMP.\n  05 C PIC X(1).\n"
  match no_pic_comp_layout(src) {
    Ok(layout) =>
      fail(
        "COMP without PIC was accepted silently: record length \{layout.byte_length}, \{layout.fields.length()} leaf field(s) (expected a parse error; B has no width without PIC)",
      )
    Err(e) =>
      assert_true(
        e.to_display().contains("PIC"),
        msg="the rejection must name the missing PIC clause, got: \{e.to_display()}",
      )
  }
}

///|
/// 边界：`USAGE COMP-3` 写法与裸 `COMP-3` 同罪，必须同样被拒。
test "USAGE COMP-3 没有 PIC 同样必须被拒绝（CB-46）" {
  match no_pic_comp_layout("01 R.\n  05 A PIC X(1).\n  05 B USAGE COMP-3.\n") {
    Ok(_) => fail("USAGE COMP-3 without PIC was accepted silently")
    Err(e) =>
      assert_true(
        e.to_display().contains("PIC"),
        msg="must name the missing PIC clause",
      )
  }
}

///|
/// 边界：无 PIC 的 COMP-1 / COMP-2 仍然合法（宽度固定 4 / 8），
/// 这条确认修复没有打掉 `layout_test.mbt` 锁定的既有契约。
test "无 PIC 的 COMP-1 / COMP-2 仍然合法（CB-46 边界）" {
  match
    no_pic_comp_layout(
      "01 R.\n  05 A COMP-1.\n  05 B COMP-2.\n  05 C PIC X(1).\n",
    ) {
    Err(e) => fail("bare COMP-1 / COMP-2 must stay legal: \{e.to_display()}")
    Ok(layout) => {
      assert_eq(layout.byte_length, 13)
      assert_eq(layout.fields.length(), 3)
    }
  }
}
