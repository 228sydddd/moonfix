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
  assert_true(!@moonfix.validate_message(d, msg).valid)
  msg.fields.push({ tag: 453, value: "1", })
  msg.fields.push({ tag: 448, value: "valid", })
  assert_true(!@moonfix.validate_message(d, msg).valid)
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
