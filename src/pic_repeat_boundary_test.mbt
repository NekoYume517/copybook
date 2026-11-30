///|
test "PIC rejects adjacent repetition groups instead of partially re-expanding" {
  let result : Result[PicClause, ParseError] = Ok(
    parse_pic_clause("X(2)(3)", 1, 1),
  ) catch {
    e => Err(e)
  }
  match result {
    Ok(_) => fail("malformed PIC repetition was accepted")
    Err(err) => assert_true(err.to_display().contains("adjacent repetition"))
  }
}
