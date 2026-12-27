///|
fn party_dictionary() -> @moonfix.Dictionary {
  let msg = order_dictionary().fields[0]
  let count = @moonfix.FieldDefinition::{
    ..msg,
    tag: 453,
    name: "NoPartyIDs",
    kind: @moonfix.IntegerValue,
    required: false,
    allowed_values: [],
  }
  let party = @moonfix.FieldDefinition::{
    ..msg,
    tag: 448,
    name: "PartyID",
    repeatable: true,
    required: false,
    allowed_values: [],
  }
  {
    version: "demo",
    fields: [msg, count, party],
    messages: [
      {
        msg_type: "D",
        name: "NewOrderSingle",
        required_tags: [35],
        allowed_tags: [35, 453, 448],
        groups: [
          {
            count_tag: 453,
            delimiter_tag: 448,
            member_tags: [448],
            max_entries: 3,
          },
        ],
      },
    ],
  }
}

///|
test "message validator accepts two actual group entries for a single count field" {
  let d = party_dictionary()
  let m = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 453, value: "2", },
    { tag: 448, value: "A", },
    { tag: 448, value: "B", },
  ])
  assert_eq(
    @moonfix.parse_group(m, d.messages[0].groups[0]).unwrap().entries.length(),
    2,
  )
  assert_true(@moonfix.validate_message(d, m).valid)
}

///|
test "absent optional group is different from orphaned members" {
  let d = party_dictionary()
  let msg = @moonfix.message("FIX.4.4", [{ tag: 35, value: "D", }])
  assert_true(@moonfix.validate_message(d, msg).valid)
  msg.fields.push({ tag: 448, value: "orphan", })
  assert_true(
    @moonfix.parse_group(msg, d.messages[0].groups[0])
    is Err({ kind: @moonfix.InvalidGroupCount, offset: 0, .. }),
  )
  let missing = @moonfix.validate_message(d, msg)
  assert_false(missing.valid)
  assert_eq(missing.issues.length(), 1)
  assert_true(missing.issues[0].code is @moonfix.InvalidGroup)
  assert_eq(missing.issues[0].tag, 453)
  assert_eq(missing.issues[0].field_index, -1)
  msg.fields.push({ tag: 453, value: "1", })
  msg.fields.push({ tag: 448, value: "valid", })
  let outside = @moonfix.validate_message(d, msg)
  assert_false(outside.valid)
  assert_eq(outside.issues.length(), 1)
  assert_true(outside.issues[0].code is @moonfix.InvalidGroup)
  assert_eq(outside.issues[0].field_index, 1)
}

///|
test "duplicate group count points to the second count, not MsgType" {
  let d = party_dictionary()
  let group = d.messages[0].groups[0]
  let msg = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 453, value: "1", },
    { tag: 448, value: "A", },
    { tag: 453, value: "1", },
    { tag: 448, value: "B", },
  ])
  let report = @moonfix.validate_message(d, msg)
  assert_false(report.valid)
  assert_eq(report.issues.length(), 2)
  assert_true(report.issues.any(i => i.code is @moonfix.DuplicateField))
  assert_true(report.issues.any(i => i.code is @moonfix.InvalidGroup))
  for issue in report.issues {
    assert_eq(issue.tag, 453)
    assert_eq(issue.field_index, 3)
  }
  msg.fields.push({ tag: 453, value: "1", })
  assert_true(
    @moonfix.parse_group(msg, group)
    is Err({ kind: @moonfix.InvalidGroupCount, offset: 3, .. }),
  )
}

///|
test "a malformed count at field zero still has a field location" {
  let msg = @moonfix.message("FIX.4.4", [
    { tag: 453, value: "0", },
    { tag: 35, value: "D", },
  ])
  let report = @moonfix.validate_message(party_dictionary(), msg)
  assert_true(
    report.issues.any(i => {
      i.code is @moonfix.InvalidGroup && i.tag == 453 && i.field_index == 0
    }),
  )
}

///|
test "a field-level requirement applies when allowed by this message" {
  let d = order_dictionary()
  d.messages[0] = { ..d.messages[0], required_tags: [35], }
  let msg = @moonfix.message("FIX.4.4", [{ tag: 35, value: "D", }])
  assert_true(
    @moonfix.validate_message(d, msg).issues.any(i => {
      i.code is @moonfix.MissingRequiredField && i.tag == 11
    }),
  )
}
