///|
fn group_has_tag(definition : GroupDefinition, tag : Int32) -> Bool {
  for member_tag in definition.member_tags {
    if member_tag == tag {
      return true
    }
  }
  false
}

///|
/// Parse a flat FIX repeating group while preserving every field's wire order.
/// The parser consumes only fields named by the group definition.
/// A repeated count reports the second field's zero-based index in `offset`.
/// A missing count retains offset 0; `validate_message` reports it at -1.
pub fn parse_group(
  message : Message,
  definition : GroupDefinition,
) -> Result[GroupParse, CodecError] {
  if definition.count_tag <= 0 ||
    definition.delimiter_tag <= 0 ||
    definition.max_entries <= 0 ||
    definition.member_tags.length() == 0 ||
    group_has_tag(definition, definition.count_tag) ||
    definition.member_tags[0] != definition.delimiter_tag {
    return Err(
      codec_error(InvalidGroupCount, 0, "invalid repeating-group definition"),
    )
  }
  for i, tag in definition.member_tags {
    if tag <= 0 {
      return Err(
        codec_error(InvalidGroupCount, 0, "group member tags must be positive"),
      )
    }
    for j in (i + 1)..<definition.member_tags.length() {
      if definition.member_tags[j] == tag {
        return Err(
          codec_error(
            InvalidGroupCount,
            0,
            "repeating-group member tags must be unique",
          ),
        )
      }
    }
  }
  let mut count_index = -1
  for index, field in message.fields {
    if field.tag == definition.count_tag {
      if count_index >= 0 {
        return Err(
          codec_error(
            InvalidGroupCount,
            index,
            "group count field must occur exactly once",
          ),
        )
      }
      count_index = index
    }
  }
  if count_index < 0 {
    return Err(
      codec_error(InvalidGroupCount, 0, "group count field is missing"),
    )
  }
  let count = match
    parse_decimal(message.fields[count_index].value, count_index) {
    Ok(value) => value
    Err(_) =>
      return Err(
        codec_error(
          InvalidGroupCount,
          count_index,
          "group count must be a positive integer",
        ),
      )
  }
  if count > definition.max_entries {
    return Err(
      codec_error(
        GroupLimit,
        count_index,
        "group entry count exceeds configured limit",
      ),
    )
  }
  let entries : Array[GroupEntry] = []
  let mut cursor = count_index + 1
  let mut entry_index = 0
  while entry_index < count {
    if cursor >= message.fields.length() ||
      message.fields[cursor].tag != definition.delimiter_tag {
      return Err(
        codec_error(
          GroupDelimiterMissing,
          cursor,
          "each group entry must start with its delimiter",
        ),
      )
    }
    let first_index = cursor
    let entry_fields : Array[Field] = []
    let mut last_member_order = -1
    while cursor < message.fields.length() &&
          group_has_tag(definition, message.fields[cursor].tag) {
      let field = message.fields[cursor]
      if field.tag == definition.delimiter_tag && cursor != first_index {
        break
      }
      if number_of_tag(entry_fields, field.tag) > 0 {
        return Err(
          codec_error(
            GroupFieldUnexpected,
            cursor,
            "a group member cannot repeat within one entry",
          ),
        )
      }
      let mut member_order = -1
      for order, tag in definition.member_tags {
        if tag == field.tag {
          member_order = order
        }
      }
      if member_order < last_member_order {
        return Err(
          codec_error(
            GroupFieldUnexpected,
            cursor,
            "group fields violate dictionary order",
          ),
        )
      }
      entry_fields.push(field)
      last_member_order = member_order
      cursor += 1
    }
    entries.push({ fields: entry_fields, first_field_index: first_index, })
    entry_index += 1
  }
  for i, field in message.fields {
    if (i < count_index || i >= cursor) && group_has_tag(definition, field.tag) {
      return Err(
        codec_error(
          GroupFieldUnexpected,
          i,
          "group member outside declared entries",
        ),
      )
    }
  }
  if count == 0 {
    return Err(
      codec_error(
        InvalidGroupCount,
        count_index,
        "omit an unused group instead of declaring zero entries",
      ),
    )
  }
  Ok({ count_tag_index: count_index, entries, next_field_index: cursor, })
}

///|
test "repeating group parses entries and preserves member order" {
  let msg = message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 453, value: "2", },
    { tag: 448, value: "A", },
    { tag: 447, value: "D", },
    { tag: 448, value: "B", },
    { tag: 447, value: "D", },
    { tag: 11, value: "id", },
  ])
  let shape : GroupDefinition = {
    count_tag: 453,
    delimiter_tag: 448,
    member_tags: [448, 447],
    max_entries: 16,
  }
  let parsed = match parse_group(msg, shape) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  assert_eq(parsed.entries.length(), 2)
  assert_eq(parsed.entries[0].fields.length(), 2)
  assert_eq(parsed.entries[1].fields[0].value, "B")
  assert_eq(parsed.next_field_index, 6)
}

///|
test "repeating group rejects missing delimiter and oversized count" {
  let shape : GroupDefinition = {
    count_tag: 453,
    delimiter_tag: 448,
    member_tags: [448, 447],
    max_entries: 1,
  }
  let missing = message("FIX.4.4", [
    { tag: 453, value: "1", },
    { tag: 447, value: "D", },
  ])
  match parse_group(missing, shape) {
    Ok(_) => fail("entry delimiter must be present")
    Err(error) => assert_true(error.kind is GroupDelimiterMissing)
  }
  let oversized = message("FIX.4.4", [{ tag: 453, value: "2", }])
  match parse_group(oversized, shape) {
    Ok(_) => fail("configured group bound must be enforced")
    Err(error) => assert_true(error.kind is GroupLimit)
  }
}

///|
test "repeating group enforces a unique count and exact member extent" {
  let shape : GroupDefinition = {
    count_tag: 453,
    delimiter_tag: 448,
    member_tags: [448, 447],
    max_entries: 16,
  }
  let zero_with_members = message("FIX.4.4", [
    { tag: 453, value: "0", },
    { tag: 448, value: "A", },
  ])
  match parse_group(zero_with_members, shape) {
    Ok(_) => fail("zero entries must not leave group members unconsumed")
    Err(error) => assert_true(error.kind is GroupFieldUnexpected)
  }
  let underreported = message("FIX.4.4", [
    { tag: 453, value: "1", },
    { tag: 448, value: "A", },
    { tag: 448, value: "B", },
  ])
  match parse_group(underreported, shape) {
    Ok(_) => fail("members after the declared entry count must be rejected")
    Err(error) => assert_true(error.kind is GroupFieldUnexpected)
  }
  let duplicate_count = message("FIX.4.4", [
    { tag: 453, value: "0", },
    { tag: 453, value: "0", },
  ])
  match parse_group(duplicate_count, shape) {
    Ok(_) => fail("the group count tag must occur exactly once")
    Err(error) => assert_true(error.kind is InvalidGroupCount)
  }
}

///|
test "repeating group rejects ambiguous member definitions" {
  let msg = message("FIX.4.4", [{ tag: 453, value: "0", }])
  let duplicate_members : GroupDefinition = {
    count_tag: 453,
    delimiter_tag: 448,
    member_tags: [448, 447, 447],
    max_entries: 16,
  }
  match parse_group(msg, duplicate_members) {
    Ok(_) => fail("member order must not contain duplicate tags")
    Err(error) => assert_true(error.kind is InvalidGroupCount)
  }
}

///|
test "repeating group rejects duplicate members within one entry" {
  let msg = message("FIX.4.4", [
    { tag: 453, value: "1", },
    { tag: 448, value: "A", },
    { tag: 447, value: "D", },
    { tag: 447, value: "C", },
  ])
  let shape : GroupDefinition = {
    count_tag: 453,
    delimiter_tag: 448,
    member_tags: [448, 447],
    max_entries: 16,
  }
  match parse_group(msg, shape) {
    Ok(_) => fail("duplicate non-delimiter group members must be rejected")
    Err(error) => assert_true(error.kind is GroupFieldUnexpected)
  }
}
