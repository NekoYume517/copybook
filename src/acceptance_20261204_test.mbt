// 2026-12-04 验收修复回归：上一轮 Lead 用外部 IBM COBOL 规范查出的 8 条
// 真实缺陷（D3 / D1 / ODO / COMP-5 / 符号半字节 / SIGN SEPARATE CHARACTER /
// PIC 9(19..31) COMP-3 / 多个 01 隐式重定义）。
//
// 每条都对应一个**修复前实测**的错误形态；这些形态的共同点是
// `decode∘encode` 自洽，所以旧测试全绿也抓不到。判据只取 IBM 规范原文
// （见 `audit/IBM_DIVERGENCE.md` §1），不拿 README / API / 测试注释当判据。

///|
fn acc20261204_layout(src : String) -> RecordLayout raise ParseError {
  compile_layout(parse_copybook(src))
}

///|
/// 「错误消息 / ok」：本轮给 `SEPARATE CHARACTER LEADING` 那条改成「必须被拒」
/// 的断言，需要一个不抛异常的取值口。
fn acc20261204_err(src : String) -> String {
  try {
    let _ = acc20261204_layout(src)
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
}

///|
fn acc20261204_bytes(vals : Array[Int32]) -> Bytes {
  let out : Array[Byte] = []
  for v in vals {
    out.push(v.to_byte())
  }
  Bytes::from_array(out)
}

// ---------------------------------------------------------------------------
// 1. D3：REDEFINES 视图长于目标时，视图不得推进游标
// ---------------------------------------------------------------------------

///|
test "D3: a longer REDEFINES view does not advance the cursor (C@4, record 6)" {
  let layout = acc20261204_layout(
    "01 R.\n  05 A PIC X(4).\n  05 B REDEFINES A PIC X(6).\n  05 C PIC X(1).\n",
  )
  assert_eq(layout.byte_length, 6)
  inspect(layout.find("R.A").unwrap().offset, content="0")
  inspect(layout.find("R.B").unwrap().offset, content="0")
  inspect(layout.find("R.C").unwrap().offset, content="4")
  // 数据面：C 必须是第 4 字节（IBM 口径），不是第 6 字节（旧实现）
  let rec = acc20261204_bytes([0xC1, 0xC1, 0xC1, 0xC1, 0xC2, 0xC2, 0xD7])
  match decode_record(layout, rec) {
    Ok(m) =>
      match m.get("R.C") {
        Some(Text(s)) => assert_eq(s, "B")
        _ => fail("R.C must decode")
      }
    Err(e) => fail("decode must accept a longer record: " + e.to_display())
  }
}

// ---------------------------------------------------------------------------
// 2. D1：FILLER + SYNC 在 OCCURS 组内，组元素尾部 slack 必须取未展开的
//    基本项（含 FILLER）的最大 m
// ---------------------------------------------------------------------------

///|
test "D1: FILLER + SYNC inside OCCURS contributes to the trailing slack (17 bytes)" {
  let layout = acc20261204_layout(
    "01 R.\n  05 A PIC X(1).\n  05 T OCCURS 2 TIMES.\n    10 X1 PIC X(1).\n    10 FILLER PIC S9(5) COMP SYNC.\n",
  )
  assert_eq(layout.byte_length, 17)
  // 记录长度 = 1 + 2 * 8：FILLER 不进 fields，但它的 m=4 必须参与组元素
  // 尾部 slack；修复前是 15（元素步长 7）。
  assert_eq(layout.fields.length(), 3)
}

// ---------------------------------------------------------------------------
// 3. ODO：按运行时对象值决定实际元素数与后续字段偏移
// ---------------------------------------------------------------------------

///|
test "ODO: runtime count 2 makes TAIL follow the actual table (TAIL@4, record 6)" {
  let layout = acc20261204_layout(
    "01 R.\n  05 CNT PIC 9(2).\n  05 T OCCURS 1 TO 5 TIMES DEPENDING ON CNT.\n    10 X PIC X(1).\n  05 TAIL PIC X(2).\n",
  )
  // 静态报告仍是上界（9），但 decode 必须按 CNT 重编译成 6。
  assert_eq(layout.byte_length, 9)
  assert_true(render_layout(layout).contains("OCCURS DEPENDING ON item(s)"))
  let rec = acc20261204_bytes([0xF0, 0xF2, 0xC1, 0xC2, 0xC3, 0xC4])
  let row = match decode_record(layout, rec) {
    Ok(m) => m
    Err(e) => fail("ODO decode must use the runtime count: " + e.to_display())
  }
  assert_eq(row.get("R.CNT").unwrap().to_display(), "2")
  assert_eq(row.get("R.T.X(1)").unwrap().to_display(), "A")
  assert_eq(row.get("R.T.X(2)").unwrap().to_display(), "B")
  assert_eq(row.get("R.TAIL").unwrap().to_display(), "CD")
  assert_true(row.get("R.T.X(3)") is None)
  // 编码同样按实际 count，6 字节逐字节还原
  assert_eq(encode_record(layout, row).unwrap(), rec)
  // **decode → JSONL → encode** 必须闭环（2026-12-04 ODO 闭环）：
  // parse_jsonl_row 把 JSON 数字落成 Text，encode 侧必须能按 Text 解析出
  // ODO 对象值，否则 decode 自己的合法输出会被 encode 拒绝。
  let jsonl = render_jsonl(layout, [row])
  let parsed = match parse_jsonl_row(layout, jsonl) {
    Ok(p) => p
    Err(e) => fail("ODO JSONL row must parse: " + e.to_display())
  }
  match encode_record(layout, parsed) {
    Ok(b) => assert_eq(b, rec)
    Err(e) =>
      fail("decode → JSONL → encode rejected the row: " + e.to_display())
  }
  // 对象值越出声明范围必须拒绝，不能按上界静默读
  let bad = acc20261204_bytes([0xF0, 0xF9, 0xC1, 0xC2])
  assert_true(decode_record(layout, bad) is Err(_))
}

// ---------------------------------------------------------------------------
// 4. COMP-5：native binary 满量程
// ---------------------------------------------------------------------------

///|
test "COMP-5: full native range decodes and re-encodes byte-identically" {
  let s = acc20261204_layout("01 R.\n  05 A PIC S9(4) COMP-5.\n")
  let u = acc20261204_layout("01 R.\n  05 A PIC 9(4) COMP-5.\n")
  let smax = acc20261204_bytes([0x7F, 0xFF])
  let umax = acc20261204_bytes([0xFF, 0xFF])
  assert_eq(
    decode_record(s, smax).unwrap().get("R.A").unwrap().to_display(),
    "32767",
  )
  assert_eq(
    decode_record(u, umax).unwrap().get("R.A").unwrap().to_display(),
    "65535",
  )
  assert_eq(encode_record(s, decode_record(s, smax).unwrap()).unwrap(), smax)
  assert_eq(encode_record(u, decode_record(u, umax).unwrap()).unwrap(), umax)
}

// ---------------------------------------------------------------------------
// 5. 符号半字节：A/C/E/F 正，B/D 负
// ---------------------------------------------------------------------------

///|
test "sign nibbles: zoned A/E are positive, B is negative, all byte-identical" {
  let layout = acc20261204_layout("01 R.\n  05 A PIC S9(3).\n")
  for
    (rec, neg) in [
      (acc20261204_bytes([0xF1, 0xF2, 0xA3]), false),
      (acc20261204_bytes([0xF1, 0xF2, 0xE3]), false),
      (acc20261204_bytes([0xF1, 0xF2, 0xB3]), true),
    ] {
    let row = match decode_record(layout, rec) {
      Ok(m) => m
      Err(e) => fail("legal zoned sign rejected: " + e.to_display())
    }
    match row.get("R.A").unwrap() {
      Decimal(d) => {
        assert_eq(d.coefficient, 123L)
        assert_eq(d.negative, neg)
      }
      _ => fail("expected Decimal")
    }
    assert_eq(encode_record(layout, row).unwrap(), rec)
  }
}

///|
test "sign nibbles: packed A/E are positive, B is negative, all byte-identical" {
  let layout = acc20261204_layout("01 R.\n  05 A PIC S9(3) COMP-3.\n")
  for
    (rec, neg) in [
      (acc20261204_bytes([0x12, 0x3A]), false),
      (acc20261204_bytes([0x12, 0x3E]), false),
      (acc20261204_bytes([0x12, 0x3B]), true),
    ] {
    let row = match decode_record(layout, rec) {
      Ok(m) => m
      Err(e) => fail("legal packed sign rejected: " + e.to_display())
    }
    match row.get("R.A").unwrap() {
      Decimal(d) => {
        assert_eq(d.coefficient, 123L)
        assert_eq(d.negative, neg)
      }
      _ => fail("expected Decimal")
    }
    assert_eq(encode_record(layout, row).unwrap(), rec)
  }
}

// ---------------------------------------------------------------------------
// 6. SIGN IS ... SEPARATE CHARACTER
// ---------------------------------------------------------------------------

///|
test "SIGN clause: SEPARATE CHARACTER is parsed and adds exactly one byte" {
  let layout = acc20261204_layout(
    "01 R.\n  05 F PIC S9(3) SIGN IS LEADING SEPARATE CHARACTER.\n",
  )
  assert_eq(layout.byte_length, 4)
  assert_true(layout.find("R.F").unwrap().pic.sign_separate)
  assert_true(layout.find("R.F").unwrap().pic.sign_leading)
  // `SEPARATE CHARACTER LEADING`（SEPARATE 在位置词之前）在 2026-12-13 第十五轮
  // 评审（R3）按 IBM 语法收窄为解析期错误：LEADING/TRAILING 是必需词，
  // SEPARATE 只能跟在它们后面。锁移到
  // `src/review15_r3_sign_separate_test.mbt`（本文件只留合法形态）。
  assert_true(
    acc20261204_err(
      "01 R.\n  05 F PIC S9(3) SIGN IS SEPARATE CHARACTER LEADING.\n",
    ) !=
    "ok",
  )
}

// ---------------------------------------------------------------------------
// 7. PIC 9(19..31) COMP-3 (ARITH(EXTEND))
// ---------------------------------------------------------------------------

///|
test "PIC 9(19..31) DISPLAY and COMP-3 are accepted under ARITH(EXTEND)" {
  let l19 = acc20261204_layout("01 R.\n  05 P PIC 9(19) COMP-3.\n")
  let l25 = acc20261204_layout("01 R.\n  05 P PIC 9(25) COMP-3.\n")
  let l31 = acc20261204_layout("01 R.\n  05 P PIC 9(31) COMP-3.\n")
  assert_eq(l19.byte_length, 10)
  assert_eq(l25.byte_length, 13)
  assert_eq(l31.byte_length, 16)
  // ARITH(EXTEND) 下 DISPLAY（zoned）同样允许 19..31 位
  for digits in [19, 25, 31] {
    let cpy = "01 R.\n  05 A PIC 9(\{digits}).\n"
    let l = acc20261204_layout(cpy)
    assert_eq(l.byte_length, digits)
  }
  // 超过 31 位仍拒收
  let msg = try {
    let _ = acc20261204_layout("01 R.\n  05 A PIC 9(32).\n")
    "ok"
  } catch {
    e => e.to_display()
  } noraise {
    _ => "ok"
  }
  assert_true(msg.contains("31"))
}

// ---------------------------------------------------------------------------
// 8. 多个 01：隐式重定义（同一存储起点，长度取 max）
// ---------------------------------------------------------------------------

///|
test "multiple 01: implicit redefinition starts every record at 0 and takes max length" {
  let layout = acc20261204_layout(
    "01 REC-A.\n  05 A-KEY PIC X(4).\n  05 A-DATA PIC X(6).\n01 REC-B.\n  05 B-KEY PIC X(4).\n  05 B-DATA PIC X(20).\n  05 B-TAIL PIC X(6).\n",
  )
  assert_eq(layout.byte_length, 30)
  inspect(layout.find("REC-A.A-KEY").unwrap().offset, content="0")
  inspect(layout.find("REC-A.A-DATA").unwrap().offset, content="4")
  // 第二个 01 从同一存储起点开始，不是接在第一个 01 之后
  inspect(layout.find("REC-B.B-KEY").unwrap().offset, content="0")
  inspect(layout.find("REC-B.B-DATA").unwrap().offset, content="4")
  inspect(layout.find("REC-B.B-TAIL").unwrap().offset, content="24")
}
