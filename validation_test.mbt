///|
fn order_dictionary() -> @moonfix.Dictionary {
  {
    version: "test-1",
    fields: [
      {
        tag: 35,
        name: "MsgType",
        kind: @moonfix.TextValue,
        required: true,
        repeatable: false,
        allow_empty: false,
        allowed_values: ["D"],
        length_tag: None,
      },
      {
        tag: 11,
        name: "ClOrdID",
        kind: @moonfix.TextValue,
        required: true,
        repeatable: false,
        allow_empty: false,
        allowed_values: [],
        length_tag: None,
      },
      {
        tag: 38,
        name: "OrderQty",
        kind: @moonfix.DecimalValue,
        required: true,
        repeatable: false,
        allow_empty: false,
        allowed_values: [],
        length_tag: None,
      },
      {
        tag: 54,
        name: "Side",
        kind: @moonfix.CharacterValue,
        required: true,
        repeatable: false,
        allow_empty: false,
        allowed_values: ["1", "2"],
        length_tag: None,
      },
      {
        tag: 95,
        name: "RawDataLength",
        kind: @moonfix.IntegerValue,
        required: false,
        repeatable: false,
        allow_empty: false,
        allowed_values: [],
        length_tag: None,
      },
      {
        tag: 96,
        name: "RawData",
        kind: @moonfix.TextValue,
        required: false,
        repeatable: false,
        allow_empty: true,
        allowed_values: [],
        length_tag: Some(95),
      },
    ],
    messages: [
      {
        msg_type: "D",
        name: "NewOrderSingle",
        required_tags: [35, 11, 38, 54],
        allowed_tags: [35, 11, 38, 54, 95, 96],
        groups: [],
      },
    ],
  }
}

///|
fn order_dictionary_with_groups(
  groups : Array[@moonfix.GroupDefinition],
) -> @moonfix.Dictionary {
  let base = order_dictionary()
  {
    version: base.version,
    fields: base.fields,
    messages: [
      {
        msg_type: "D",
        name: "NewOrderSingle",
        required_tags: [35, 11, 38, 54],
        allowed_tags: [35, 11, 38, 54, 95, 96],
        groups,
      },
    ],
  }
}

///|
test "dictionary validation accepts valid fields and length pairs" {
  let msg = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 11, value: "client-17", },
    { tag: 38, value: "12.5", },
    { tag: 54, value: "1", },
    { tag: 95, value: "3", },
    { tag: 96, value: "abc", },
  ])
  let report = @moonfix.validate_message(order_dictionary(), msg)
  assert_true(report.valid)
  assert_eq(report.checked_fields, 6)
  assert_eq(report.message_type, "D")
}

///|
test "dictionary validation reports missing required, enum and type errors" {
  let msg = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 38, value: "twelve", },
    { tag: 54, value: "9", },
  ])
  let report = @moonfix.validate_message(order_dictionary(), msg)
  assert_true(!report.valid)
  let mut type_error = false
  let mut enum_error = false
  let mut required_error = false
  for issue in report.issues {
    if issue.code is @moonfix.InvalidValue && issue.tag == 38 {
      type_error = true
    }
    if issue.code is @moonfix.InvalidEnum && issue.tag == 54 {
      enum_error = true
    }
    if issue.code is @moonfix.MissingRequiredField && issue.tag == 11 {
      required_error = true
    }
  }
  assert_true(type_error)
  assert_true(enum_error)
  assert_true(required_error)
}

///|
test "dictionary validation catches duplicate singleton and unknown tags" {
  let msg = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 11, value: "one", },
    { tag: 11, value: "two", },
    { tag: 38, value: "1", },
    { tag: 54, value: "1", },
    { tag: 9999, value: "x", },
  ])
  let report = @moonfix.validate_message(order_dictionary(), msg)
  let mut duplicate = false
  let mut unknown = false
  for issue in report.issues {
    assert_false(
      issue.code is @moonfix.DuplicateField && issue.field_index == 1,
    )
    if issue.code is @moonfix.DuplicateField &&
      issue.tag == 11 &&
      issue.field_index == 2 {
      duplicate = true
    }
    if issue.code is @moonfix.UnknownTag && issue.tag == 9999 {
      unknown = true
    }
  }
  assert_true(duplicate)
  assert_true(unknown)
}

///|
test "dictionary validator rejects unresolved references" {
  let broken : @moonfix.Dictionary = {
    version: "broken",
    fields: [
      {
        tag: 35,
        name: "MsgType",
        kind: @moonfix.TextValue,
        required: false,
        repeatable: false,
        allow_empty: false,
        allowed_values: [],
        length_tag: None,
      },
    ],
    messages: [
      {
        msg_type: "Z",
        name: "Broken",
        required_tags: [999],
        allowed_tags: [35],
        groups: [],
      },
    ],
  }
  let issues = @moonfix.validate_dictionary(broken)
  assert_true(issues.length() > 0)
  assert_true(issues[0].code is @moonfix.InvalidDictionary)
}

///|
test "dictionary rejects repeating groups with ambiguous tag ownership" {
  let first : @moonfix.GroupDefinition = {
    count_tag: 95,
    delimiter_tag: 96,
    member_tags: [96],
    max_entries: 8,
  }
  let duplicate_count : @moonfix.GroupDefinition = {
    count_tag: 95,
    delimiter_tag: 96,
    member_tags: [96],
    max_entries: 4,
  }
  let duplicate_count_issues = @moonfix.validate_dictionary(
    order_dictionary_with_groups([first, duplicate_count]),
  )
  assert_true(
    duplicate_count_issues.any(i => {
      i.code is @moonfix.InvalidDictionary && i.tag == 95
    }),
  )

  let overlapping_member : @moonfix.GroupDefinition = {
    count_tag: 11,
    delimiter_tag: 96,
    member_tags: [96],
    max_entries: 4,
  }
  let overlap_issues = @moonfix.validate_dictionary(
    order_dictionary_with_groups([first, overlapping_member]),
  )
  assert_true(
    overlap_issues.any(i => i.code is @moonfix.InvalidDictionary && i.tag == 96),
  )
}

///|
test "dictionary validates Length Data references and ownership" {
  let base = order_dictionary()
  let raw_data = base.fields[5]
  let missing_length_fields = [
    base.fields[0],
    base.fields[1],
    base.fields[2],
    base.fields[3],
    raw_data,
  ]
  let missing_length : @moonfix.Dictionary = {
    version: base.version,
    fields: missing_length_fields,
    messages: base.messages,
  }
  assert_true(
    @moonfix.validate_dictionary(missing_length).any(i => {
      i.code is @moonfix.InvalidDictionary && i.tag == 95
    }),
  )

  let wrong_type_fields = base.fields.copy()
  wrong_type_fields[4] = {
    tag: 95,
    name: "RawDataLength",
    kind: @moonfix.TextValue,
    required: false,
    repeatable: false,
    allow_empty: false,
    allowed_values: [],
    length_tag: None,
  }
  let wrong_type : @moonfix.Dictionary = {
    version: base.version,
    fields: wrong_type_fields,
    messages: base.messages,
  }
  assert_true(
    @moonfix.validate_dictionary(wrong_type).any(i => {
      i.code is @moonfix.InvalidDictionary && i.tag == 95
    }),
  )
  assert_eq(@moonfix.validate_dictionary(base).length(), 0)
}

///|
test "a dictionary cannot accept a length without its data" {
  let m = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 11, value: "c", },
    { tag: 38, value: "12", },
    { tag: 54, value: "1", },
    { tag: 95, value: "3", },
  ])
  assert_true(
    @moonfix.validate_message(order_dictionary(), m).issues.any(i => {
      i.code is @moonfix.InvalidLengthPair
    }),
  )
}

///|
test "length must be immediately before its data" {
  let m = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 11, value: "c", },
    { tag: 38, value: "12", },
    { tag: 95, value: "3", },
    { tag: 54, value: "1", },
    { tag: 96, value: "abc", },
  ])
  assert_true(
    @moonfix.validate_message(order_dictionary(), m).issues.any(i => {
      i.code is @moonfix.InvalidLengthPair
    }),
  )
}

///|
test "repeated pairs use each adjacent length, including binary data" {
  let dict = order_dictionary()
  for i in [4, 5] {
    dict.fields[i] = { ..dict.fields[i], repeatable: true, }
  }
  let m = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 11, value: "c", },
    { tag: 38, value: "12", },
    { tag: 54, value: "1", },
    { tag: 95, value: "1", },
    { tag: 96, value: "X", },
    { tag: 95, value: "3", },
    { tag: 96, value: "a\u{1}b", },
  ])
  let decoded = @moonfix.parse_bytes(@moonfix.encode_bytes(m).unwrap()).unwrap()
  assert_eq(@moonfix.validate_message(dict, decoded).issues.length(), 0)
  decoded.fields[6] = { tag: 95, value: "1", }
  assert_true(
    @moonfix.validate_message(dict, decoded).issues.any(i => {
      i.code is @moonfix.InvalidLengthPair
    }),
  )
}

///|
test "quantity and integer lexical boundaries checked against QuickFIX/J" {
  let d = order_dictionary()
  let msg = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 11, value: "x", },
    { tag: 38, value: "1", },
    { tag: 54, value: "1", },
  ])
  for value in [".23", "23.", "-23.5", "-.5", "-1.", "0", "00023.00"] {
    msg.fields[2] = { tag: 38, value, }
    assert_true(@moonfix.validate_message(d, msg).valid)
  }
  for value in ["+23", "-", ".", "-.", "1..1", "2E3", " 1", "1 "] {
    msg.fields[2] = { tag: 38, value, }
    assert_false(@moonfix.validate_message(d, msg).valid)
  }
  d.fields[2] = { ..d.fields[2], kind: @moonfix.IntegerValue, }
  for value in ["-10", "000", "1"] {
    msg.fields[2] = { tag: 38, value, }
    assert_true(@moonfix.validate_message(d, msg).valid)
  }
  for value in ["+1", "1.", "-.5"] {
    msg.fields[2] = { tag: 38, value, }
    assert_false(@moonfix.validate_message(d, msg).valid)
  }
}

///|
fn data_dictionary() -> @moonfix.Dictionary {
  let d = order_dictionary()
  {
    ..d,
    fields: [d.fields[0], d.fields[4], d.fields[5]],
    messages: [
      { ..d.messages[0], required_tags: [35], allowed_tags: [35, 95, 96], },
    ],
  }
}

///|
test "implicit standard pair is checked on each occurrence in either direction" {
  let d = data_dictionary()
  d.fields[2] = { ..d.fields[2], length_tag: None, }
  let m = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 95, value: "3", },
    { tag: 96, value: "A\u{1}B", },
  ])
  assert_true(@moonfix.validate_message(d, m).valid)
  assert_true(@moonfix.encode_bytes(m) is Ok(_))
  m.fields[1] = { tag: 95, value: "2", }
  assert_true(@moonfix.encode_bytes(m) is Err(_))
  assert_true(
    @moonfix.validate_message(d, m).issues.any(i => {
      i.code is @moonfix.InvalidLengthPair
    }),
  )
  for lone in [m.fields[1], m.fields[2]] {
    let partial = @moonfix.message("FIX.4.4", [m.fields[0], lone])
    assert_false(@moonfix.validate_message(d, partial).valid)
  }
}

///|
test "standard length and data cannot be reassigned but independent custom pairs work" {
  let d = data_dictionary()
  for
    (length, data) in [
      (95, 355),
      (95, 5002),
      (5001, 96),
      (96, 5002),
      (5001, 95),
      (35, 5002),
    ] {
    d.fields[1] = { ..d.fields[1], tag: length, }
    d.fields[2] = { ..d.fields[2], tag: data, length_tag: Some(length), }
    d.messages[0] = { ..d.messages[0], allowed_tags: [35, length, data], }
    assert_false(@moonfix.validate_dictionary(d).is_empty())
    let m = @moonfix.message("FIX.4.4", [
      { tag: 35, value: "D", },
      { tag: length, value: "1", },
      { tag: data, value: "B", },
    ])
    assert_false(@moonfix.validate_message(d, m).valid)
  }
  d.fields[1] = { ..d.fields[1], tag: 5001, }
  d.fields[2] = { ..d.fields[2], tag: 5002, length_tag: Some(5001), }
  d.messages[0] = { ..d.messages[0], allowed_tags: [35, 5001, 5002], }
  let msg = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 5001, value: "1", },
    { tag: 5002, value: "B", },
  ])
  assert_true(@moonfix.validate_message(d, msg).valid)
  msg.fields[1] = { tag: 5001, value: "2", }
  assert_false(@moonfix.validate_message(d, msg).valid)
}

///|
test "message definitions must permit MsgType and the entire pair" {
  let d = data_dictionary()
  for
    (allowed, required) in [
      ([95, 96], [96]),
      ([35, 96], [35, 96]),
      ([35, 95], [35, 95]),
      ([35, 95], [35]),
    ] {
    d.messages[0] = {
      ..d.messages[0],
      allowed_tags: allowed,
      required_tags: required,
    }
    assert_false(@moonfix.validate_dictionary(d).is_empty())
  }
  d.messages[0] = {
    ..d.messages[0],
    allowed_tags: [35, 95, 96],
    required_tags: [35, 96],
  }
  assert_true(@moonfix.validate_dictionary(d).is_empty())
  d.fields[0] = { ..d.fields[0], allowed_values: ["A"], }
  assert_false(@moonfix.validate_dictionary(d).is_empty())
}

///|
test "reject impossible group placement of pair fields" {
  let d = data_dictionary()
  d.fields.push({ ..d.fields[1], tag: 453, })
  let group : @moonfix.GroupDefinition = {
    count_tag: 453,
    delimiter_tag: 95,
    member_tags: [95, 96],
    max_entries: 1,
  }
  d.messages[0] = {
    ..d.messages[0],
    allowed_tags: [35, 453, 95, 96],
    groups: [group],
  }
  let m = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 453, value: "1", },
    { tag: 95, value: "1", },
    { tag: 96, value: "Z", },
  ])
  assert_true(@moonfix.validate_message(d, m).valid)
  for members in [[96, 95], [95], [96], [35, 95, 96]] {
    d.messages[0].groups[0] = {
      ..group,
      member_tags: members,
      delimiter_tag: members[0],
    }
    assert_false(@moonfix.validate_dictionary(d).is_empty())
  }
}

///|
test "constructed messages must obey framing and octet constraints before encoding" {
  let d = order_dictionary()
  let fields : Array[@moonfix.Field] = [
    { tag: 35, value: "D", },
    { tag: 11, value: "x", },
    { tag: 38, value: "1", },
    { tag: 54, value: "1", },
  ]
  let msg = @moonfix.message("FIX.4.4", fields)
  assert_true(@moonfix.validate_message(d, msg).valid)
  for value in ["X\u{1}Y", "\u{100}"] {
    fields[1] = { tag: 11, value, }
    assert_true(@moonfix.encode_bytes(msg) is Err(_))
    assert_false(@moonfix.validate_message(d, msg).valid)
  }
  fields[0] = { tag: 11, value: "x", }
  fields[1] = { tag: 35, value: "D", }
  assert_false(@moonfix.validate_message(d, msg).valid)
  fields[0] = { tag: 35, value: "D", }
  fields[1] = { tag: 11, value: "x", }
  for begin in ["", "A\u{1}B", "\u{100}"] {
    assert_false(
      @moonfix.validate_message(d, @moonfix.message(begin, fields)).valid,
    )
  }
  for tag in [8, 9, 10] {
    let bad = data_dictionary()
    bad.fields.push({ ..bad.fields[0], tag, })
    bad.messages[0].allowed_tags.push(tag)
    assert_false(@moonfix.validate_dictionary(bad).is_empty())
  }
}

///|
test "required field and pair enums must have representable values" {
  for
    (index, value) in [
      (1, "a\u{1}b"),
      (1, "\u{100}"),
      (2, "+3"),
      (3, "12"),
      (4, "0"),
      (4, "-1"),
      (4, "2147483648"),
    ] {
    let d = order_dictionary()
    d.fields[index] = {
      ..d.fields[index],
      required: true,
      allowed_values: [value],
    }
    assert_true(
      @moonfix.validate_dictionary(d).any(i => {
        i.code is @moonfix.InvalidDictionary && i.tag == d.fields[index].tag
      }),
    )
  }
  let d = data_dictionary()
  d.fields[1] = { ..d.fields[1], allowed_values: ["2", "003"], required: true, }
  d.fields[2] = { ..d.fields[2], allowed_values: ["A\u{1}B"], required: true, }
  assert_true(@moonfix.validate_dictionary(d).is_empty())
  d.fields[1] = { ..d.fields[1], allowed_values: ["2"], required: true, }
  assert_false(@moonfix.validate_dictionary(d).is_empty())
}

///|
test "message lists cannot produce duplicate missing-field diagnostics" {
  for required in [true, false] {
    let d = order_dictionary()
    let m = d.messages[0]
    if required {
      m.required_tags.push(11)
    } else {
      m.allowed_tags.push(11)
    }
    assert_false(@moonfix.validate_dictionary(d).is_empty())
  }
}

///|
test "group count enum must permit a realizable count for this message" {
  let d = data_dictionary()
  d.fields.push({ ..d.fields[1], tag: 453, required: true, })
  let group : @moonfix.GroupDefinition = {
    count_tag: 453,
    delimiter_tag: 95,
    member_tags: [95, 96],
    max_entries: 2,
  }
  d.messages[0] = {
    ..d.messages[0],
    allowed_tags: [35, 453, 95, 96],
    groups: [group],
  }
  for bad in [["0", "-1", "3"], ["2147483648"], ["2"]] {
    d.fields[3] = { ..d.fields[3], allowed_values: bad, }
    assert_true(
      @moonfix.validate_dictionary(d).any(i => {
        i.code is @moonfix.InvalidDictionary && i.tag == 453
      }),
    )
  }
  // Both entries can now contain their mandatory delimiter pair.
  for i in 1..<3 {
    d.fields[i] = { ..d.fields[i], repeatable: true, }
  }
  d.fields[3] = { ..d.fields[3], allowed_values: ["002", "3"], }
  let m = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 453, value: "002", },
    { tag: 95, value: "1", },
    { tag: 96, value: "A", },
    { tag: 95, value: "1", },
    { tag: 96, value: "B", },
  ])
  assert_true(@moonfix.validate_message(d, m).valid)
  // A shared count field must have a permitted count in each message.
  d.messages.push({
    ..d.messages[0],
    msg_type: "E",
    groups: [{ ..group, max_entries: 1, }],
  })
  d.fields[0] = { ..d.fields[0], allowed_values: ["D", "E"], }
  assert_false(@moonfix.validate_dictionary(d).is_empty())
  d.fields[3] = { ..d.fields[3], allowed_values: ["1", "002", "3"], }
  assert_true(@moonfix.validate_dictionary(d).is_empty())
}

///|
test "a Length enum must admit at least one width of the Data type" {
  let d = data_dictionary()
  for
    kind in [
      @moonfix.CharacterValue,
      @moonfix.BooleanValue,
      @moonfix.UtcTimestampValue,
    ] {
    d.fields[2] = { ..d.fields[2], kind, }
    d.fields[1] = { ..d.fields[1], allowed_values: ["2", "18", "31"], }
    assert_true(
      @moonfix.validate_dictionary(d).any(i => {
        i.code is @moonfix.InvalidDictionary && i.tag == 96
      }),
    )
    d.fields[1] = { ..d.fields[1], allowed_values: ["001", "17", "19"], }
    assert_true(@moonfix.validate_dictionary(d).is_empty())
  }
}

///|
test "preserve validated zero-padded Length enums across the wire" {
  let d = data_dictionary()
  d.fields[1] = { ..d.fields[1], allowed_values: ["003"], }
  let m = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 95, value: "003", },
    { tag: 96, value: "A\u{1}B", },
  ])
  assert_true(@moonfix.validate_message(d, m).valid)
  let wire = @moonfix.encode_bytes(m).unwrap()
  let parsed = @moonfix.parse_bytes(wire).unwrap()
  assert_eq(parsed.fields[1].value, "003")
  assert_true(@moonfix.validate_message(d, parsed).valid)
  assert_eq(@moonfix.encode_bytes(parsed).unwrap(), wire)
  m.fields[1] = { tag: 95, value: "002", }
  assert_true(@moonfix.encode_bytes(m) is Err(_))
}
