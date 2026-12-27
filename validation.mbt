///|
fn validation_issue(
  code : ValidationCode,
  tag : Int32,
  index : Int32,
  detail : String,
) -> ValidationIssue {
  { code, tag, field_index: index, detail, }
}

///|
fn find_field_definition(
  dictionary : Dictionary,
  tag : Int32,
) -> FieldDefinition? {
  for definition in dictionary.fields {
    if definition.tag == tag {
      return Some(definition)
    }
  }
  None
}

///|
fn find_message_definition(
  dictionary : Dictionary,
  msg_type : String,
) -> MessageDefinition? {
  for definition in dictionary.messages {
    if definition.msg_type == msg_type {
      return Some(definition)
    }
  }
  None
}

///|
fn contains_int(values : Array[Int32], expected : Int32) -> Bool {
  for value in values {
    if value == expected {
      return true
    }
  }
  false
}

///|
fn contains_string(values : Array[String], expected : String) -> Bool {
  for value in values {
    if value == expected {
      return true
    }
  }
  false
}

///|
fn number_of_tag(fields : Array[Field], tag : Int32) -> Int32 {
  let mut count = 0
  for field in fields {
    if field.tag == tag {
      count += 1
    }
  }
  count
}

///|
// Omitting metadata must not disable the codec's standard Length/Data rules.
fn effective_length(field : FieldDefinition) -> Int32? {
  match length_tag_for(field.tag) {
    Some(length) => Some(length)
    None => field.length_tag
  }
}

///|
fn group_allows_pair(
  group : GroupDefinition,
  length : Int32,
  data : Int32,
) -> Bool {
  if group.count_tag == length || group.count_tag == data {
    return false
  }
  for i, tag in group.member_tags {
    if tag == data && (i == 0 || group.member_tags[i - 1] != length) {
      return false
    }
    if tag == length &&
      (i + 1 == group.member_tags.length() || group.member_tags[i + 1] != data) {
      return false
    }
  }
  true
}

///|
// Widths refer to octets, not to Unicode characters.
fn kind_accepts_width(kind : ValueKind, size : Int32) -> Bool {
  match kind {
    BooleanValue | CharacterValue => size == 1
    UtcTimestampValue => size == 17 || (size >= 19 && size <= 30)
    TextValue | DecimalValue | IntegerValue => size > 0
  }
}

///|
// The same count field may have different bounds in different messages.
fn group_has_allowed_count(
  dictionary : Dictionary,
  definition : MessageDefinition,
  group : GroupDefinition,
  values : Array[String],
) -> Bool {
  if values.is_empty() {
    return true
  }
  let mut limit = group.max_entries
  for tag in group.member_tags {
    if find_field_definition(dictionary, tag) is Some(item_def) &&
      !item_def.repeatable &&
      (
        tag == group.delimiter_tag ||
        item_def.required ||
        contains_int(definition.required_tags, tag)
      ) {
      // A mandatory singleton cannot occur once in each of multiple entries.
      limit = 1
      break
    }
  }
  values.any(value => parse_length(value) is Some(n) && n > 0 && n <= limit)
}

///|
/// Check the dictionary's internal references and uniqueness constraints.
pub fn validate_dictionary(dictionary : Dictionary) -> Array[ValidationIssue] {
  let issues : Array[ValidationIssue] = []
  if dictionary.version.length() == 0 {
    issues.push(
      validation_issue(
        InvalidDictionary,
        0,
        -1,
        "dictionary version cannot be empty",
      ),
    )
  }
  for i, field in dictionary.fields {
    if field.tag <= 0 || field.name.length() == 0 {
      issues.push(
        validation_issue(
          InvalidDictionary,
          field.tag,
          -1,
          "field definitions need a positive tag and a name",
        ),
      )
    }
    if field.length_tag is Some(length_tag) && length_tag <= 0 {
      issues.push(
        validation_issue(
          InvalidDictionary,
          field.tag,
          -1,
          "length tag must be positive",
        ),
      )
    }
    if field.length_tag is Some(length) {
      let standard = length_tag_for(field.tag)
      let partner = data_tag_for(length)
      if (standard is Some(_) && standard != Some(length)) ||
        (partner is Some(_) && partner != Some(field.tag)) ||
        data_tag_for(field.tag) is Some(_) ||
        length_tag_for(length) is Some(_) ||
        field.tag == 35 ||
        length == 35 {
        issues.push(
          validation_issue(
            InvalidDictionary,
            field.tag,
            -1,
            "a pair cannot reassign a standard Length, Data or MsgType tag",
          ),
        )
      }
    }
    if data_tag_for(field.tag) is Some(data) &&
      find_field_definition(dictionary, data) is None {
      issues.push(
        validation_issue(
          InvalidDictionary,
          field.tag,
          -1,
          "a standard Length needs its Data definition",
        ),
      )
    }
    match effective_length(field) {
      None => ()
      Some(length_tag) => {
        if length_tag == field.tag {
          issues.push(
            validation_issue(
              InvalidDictionary,
              field.tag,
              -1,
              "a data field cannot use itself as its length tag",
            ),
          )
        }
        match find_field_definition(dictionary, length_tag) {
          Some(length_field) if length_field.kind is IntegerValue => {
            if length_field.repeatable != field.repeatable ||
              effective_length(length_field) is Some(_) {
              issues.push(
                validation_issue(
                  InvalidDictionary,
                  length_tag,
                  -1,
                  "length and data must agree on repeatability and not form a chain",
                ),
              )
            }
            // Match lengths numerically: a permitted "003" represents three octets.
            if !length_field.allowed_values.is_empty() {
              let sizes : Map[Int32, Bool] = Map([])
              for value in length_field.allowed_values {
                if parse_length(value) is Some(size) && size > 0 {
                  if kind_accepts_width(field.kind, size) {
                    sizes[size] = true
                  }
                } else {
                  issues.push(
                    validation_issue(
                      InvalidDictionary,
                      length_tag,
                      -1,
                      "Length enum values must be positive byte counts",
                    ),
                  )
                }
              }
              if sizes.is_empty() ||
                (
                  !field.allowed_values.is_empty() &&
                  !field.allowed_values.any(v => sizes.contains(v.length()))
                ) {
                issues.push(
                  validation_issue(
                    InvalidDictionary,
                    field.tag,
                    -1,
                    "Length enum has no width compatible with the Data type and values",
                  ),
                )
              }
            }
          }
          Some(_) =>
            issues.push(
              validation_issue(
                InvalidDictionary,
                length_tag,
                -1,
                "a length tag must have an integer field definition",
              ),
            )
          None =>
            issues.push(
              validation_issue(
                InvalidDictionary,
                length_tag,
                -1,
                "a length tag must have a field definition",
              ),
            )
        }
        for j in (i + 1)..<dictionary.fields.length() {
          if effective_length(dictionary.fields[j]) == Some(length_tag) {
            issues.push(
              validation_issue(
                InvalidDictionary,
                length_tag,
                -1,
                "a length tag cannot be shared by multiple data fields",
              ),
            )
          }
        }
      }
    }
    for j in (i + 1)..<dictionary.fields.length() {
      if dictionary.fields[j].tag == field.tag {
        issues.push(
          validation_issue(
            InvalidDictionary,
            field.tag,
            -1,
            "field tags must be unique",
          ),
        )
      }
    }
    for j, value in field.allowed_values {
      if wire_value_error({ tag: field.tag, value, }) is Some(_) ||
        !value_matches(field.kind, value) {
        issues.push(
          validation_issue(
            InvalidDictionary,
            field.tag,
            -1,
            "enum value cannot satisfy the field type or wire format",
          ),
        )
      }
      for k in (j + 1)..<field.allowed_values.length() {
        if field.allowed_values[k] == value {
          issues.push(
            validation_issue(
              InvalidDictionary,
              field.tag,
              -1,
              "enum values must be unique",
            ),
          )
        }
      }
    }
  }
  for i, definition in dictionary.messages {
    if !contains_int(definition.allowed_tags, 35) ||
      definition.groups.any(g => g.count_tag == 35 || group_has_tag(g, 35)) {
      issues.push(
        validation_issue(
          InvalidDictionary,
          35,
          -1,
          "MsgType must be allowed outside groups",
        ),
      )
    }
    if find_field_definition(dictionary, 35) is Some(mt) {
      if wire_value_error({ tag: 35, value: definition.msg_type, }) is Some(_) ||
        !value_matches(mt.kind, definition.msg_type) ||
        (
          !mt.allowed_values.is_empty() &&
          !contains_string(mt.allowed_values, definition.msg_type)
        ) {
        issues.push(
          validation_issue(
            InvalidDictionary,
            35,
            -1,
            "message type conflicts with the MsgType field",
          ),
        )
      }
    }
    for field in dictionary.fields {
      if effective_length(field) is Some(length) {
        if contains_int(definition.allowed_tags, length) !=
          contains_int(definition.allowed_tags, field.tag) ||
          definition.groups.any(g => !group_allows_pair(g, length, field.tag)) {
          issues.push(
            validation_issue(
              InvalidDictionary,
              field.tag,
              -1,
              "Length and Data must be allowed together and adjacent in the same scope",
            ),
          )
        }
      }
    }
    if definition.msg_type.length() == 0 || definition.name.length() == 0 {
      issues.push(
        validation_issue(
          InvalidDictionary,
          35,
          -1,
          "message definitions need a MsgType and a name",
        ),
      )
    }
    for j in (i + 1)..<dictionary.messages.length() {
      if dictionary.messages[j].msg_type == definition.msg_type {
        issues.push(
          validation_issue(
            InvalidDictionary,
            35,
            -1,
            "message types must be unique",
          ),
        )
      }
    }
    for tags in [definition.required_tags, definition.allowed_tags] {
      let seen : Map[Int32, Bool] = Map([])
      for tag in tags {
        if seen.contains(tag) {
          issues.push(
            validation_issue(
              InvalidDictionary,
              tag,
              -1,
              "tags must be unique within a required or allowed list",
            ),
          )
        }
        seen[tag] = true
      }
    }
    for tag in definition.required_tags {
      if !contains_int(definition.allowed_tags, tag) {
        issues.push(
          validation_issue(
            InvalidDictionary,
            tag,
            -1,
            "required tags must also be allowed",
          ),
        )
      }
      if find_field_definition(dictionary, tag) is None {
        issues.push(
          validation_issue(
            InvalidDictionary,
            tag,
            -1,
            "required tag has no field definition",
          ),
        )
      }
    }
    for tag in definition.allowed_tags {
      if tag == 8 || tag == 9 || tag == 10 {
        issues.push(
          validation_issue(
            InvalidDictionary,
            tag,
            -1,
            "framing tags cannot be body fields",
          ),
        )
      }
      if find_field_definition(dictionary, tag) is None {
        issues.push(
          validation_issue(
            InvalidDictionary,
            tag,
            -1,
            "allowed tag has no field definition",
          ),
        )
      }
    }
    for i, group in definition.groups {
      if group.count_tag <= 0 ||
        group.delimiter_tag <= 0 ||
        group.max_entries <= 0 ||
        group.member_tags.length() == 0 {
        issues.push(
          validation_issue(
            InvalidDictionary,
            group.count_tag,
            -1,
            "group requires positive tags, members, and a limit",
          ),
        )
      }
      if group.member_tags.is_empty() ||
        group.member_tags[0] != group.delimiter_tag {
        issues.push(
          validation_issue(
            InvalidDictionary,
            group.delimiter_tag,
            -1,
            "group delimiter must be its first member",
          ),
        )
      }
      if group_has_tag(group, group.count_tag) {
        issues.push(
          validation_issue(
            InvalidDictionary,
            group.count_tag,
            -1,
            "group count tag must not also be a member",
          ),
        )
      }
      if !contains_int(definition.allowed_tags, group.count_tag) {
        issues.push(
          validation_issue(
            InvalidDictionary,
            group.count_tag,
            -1,
            "group count tag must be allowed by its message",
          ),
        )
      }
      match find_field_definition(dictionary, group.count_tag) {
        Some(field) if field.kind is IntegerValue =>
          if !group_has_allowed_count(
              dictionary,
              definition,
              group,
              field.allowed_values,
            ) {
            issues.push(
              validation_issue(
                InvalidDictionary,
                group.count_tag,
                -1,
                "group count enum permits no realizable entry count",
              ),
            )
          }
        Some(_) | None =>
          issues.push(
            validation_issue(
              InvalidDictionary,
              group.count_tag,
              -1,
              "group count tag must have an integer field definition",
            ),
          )
      }
      for tag in group.member_tags {
        if !contains_int(definition.allowed_tags, tag) ||
          find_field_definition(dictionary, tag) is None {
          issues.push(
            validation_issue(
              InvalidDictionary,
              tag,
              -1,
              "group members must be defined and message-allowed",
            ),
          )
        }
      }
      for i, tag in group.member_tags {
        for j in (i + 1)..<group.member_tags.length() {
          if group.member_tags[j] == tag {
            issues.push(
              validation_issue(
                InvalidDictionary,
                tag,
                -1,
                "group member tags must be unique",
              ),
            )
          }
        }
      }
      for j in (i + 1)..<definition.groups.length() {
        let other = definition.groups[j]
        if other.count_tag == group.count_tag {
          issues.push(
            validation_issue(
              InvalidDictionary,
              group.count_tag,
              -1,
              "group count tags must be unique within a message",
            ),
          )
        }
        if group_has_tag(group, other.count_tag) ||
          group_has_tag(other, group.count_tag) {
          issues.push(
            validation_issue(
              InvalidDictionary,
              other.count_tag,
              -1,
              "group count tags must not overlap another group's members",
            ),
          )
        }
        for tag in group.member_tags {
          if group_has_tag(other, tag) {
            issues.push(
              validation_issue(
                InvalidDictionary,
                tag,
                -1,
                "group member tags must not overlap within a message",
              ),
            )
          }
        }
      }
    }
  }
  issues
}

///|
fn all_digits(value : String, start : Int32, end : Int32) -> Bool {
  if start < 0 || end > value.length() || start >= end {
    return false
  }
  for i in start..<end {
    let digit = value.code_unit_at(i).to_int() - 48
    if digit < 0 || digit > 9 {
      return false
    }
  }
  true
}

///|
fn is_integer(value : String) -> Bool {
  if value.length() == 0 {
    return false
  }
  let start = if value[0] == '-' { 1 } else { 0 }
  all_digits(value, start, value.length())
}

///|
fn is_decimal(value : String) -> Bool {
  if value.length() == 0 {
    return false
  }
  let start = if value[0] == '-' { 1 } else { 0 }
  if start >= value.length() {
    return false
  }
  let mut dot = -1
  for i in start..<value.length() {
    if value[i] == '.' {
      if dot >= 0 {
        return false
      }
      dot = i
    } else {
      let digit = value.code_unit_at(i).to_int() - 48
      if digit < 0 || digit > 9 {
        return false
      }
    }
  }
  // A leading or trailing point is valid if there is at least one digit.
  dot < 0 || value.length() - start > 1
}

///|
fn integer_slice(value : String, start : Int32, end : Int32) -> Int32 {
  let mut number = 0
  for i in start..<end {
    number = number * 10 + value.code_unit_at(i).to_int() - 48
  }
  number
}

///|
fn is_leap_year(year : Int32) -> Bool {
  year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

///|
/// Validate FIX UTCTimestamp lexical form YYYYMMDD-HH:MM:SS[.sss...].
fn is_utc_timestamp(value : String) -> Bool {
  if !kind_accepts_width(UtcTimestampValue, value.length()) {
    return false
  }
  if value[8] != '-' || value[11] != ':' || value[14] != ':' {
    return false
  }
  if !all_digits(value, 0, 8) ||
    !all_digits(value, 9, 11) ||
    !all_digits(value, 12, 14) ||
    !all_digits(value, 15, 17) {
    return false
  }
  let year = integer_slice(value, 0, 4)
  let month = integer_slice(value, 4, 6)
  let day = integer_slice(value, 6, 8)
  let hour = integer_slice(value, 9, 11)
  let minute = integer_slice(value, 12, 14)
  let second = integer_slice(value, 15, 17)
  if year == 0 ||
    month < 1 ||
    month > 12 ||
    hour > 23 ||
    minute > 59 ||
    second > 60 {
    return false
  }
  let days = if month == 2 {
    if is_leap_year(year) {
      29
    } else {
      28
    }
  } else if month == 4 || month == 6 || month == 9 || month == 11 {
    30
  } else {
    31
  }
  // Check the possible UTC insertion window, not a historical IERS table.
  if second == 60 && (hour != 23 || minute != 59 || day != days) {
    return false
  }
  if day < 1 || day > days {
    return false
  }
  if value.length() == 17 {
    return true
  }
  value[17] == '.' && all_digits(value, 18, value.length())
}

///|
fn value_matches(kind : ValueKind, value : String) -> Bool {
  match kind {
    TextValue => true
    IntegerValue => is_integer(value)
    DecimalValue => is_decimal(value)
    BooleanValue => value == "Y" || value == "N"
    CharacterValue => value.length() == 1
    UtcTimestampValue => is_utc_timestamp(value)
  }
}

///|
fn parse_length(value : String) -> Int32? {
  match parse_decimal(value, 0) {
    Ok(n) => Some(n)
    Err(_) => None
  }
}

///|
/// Validate a decoded message with a caller-owned dictionary and stable issue codes.
pub fn validate_message(
  dictionary : Dictionary,
  message : Message,
) -> ValidationReport {
  let issues = validate_dictionary(dictionary)
  if message.begin_string.is_empty() ||
    contains_soh(message.begin_string) ||
    contains_non_ascii(message.begin_string) {
    issues.push(validation_issue(InvalidValue, 8, -1, "invalid BeginString"))
  }
  let mut msg_type = ""
  let mut msg_type_count = 0
  for i, field in message.fields {
    if field.tag == 35 {
      if i != 0 && msg_type_count == 0 {
        issues.push(
          validation_issue(InvalidValue, 35, i, "MsgType must be first"),
        )
      }
      if msg_type_count == 0 {
        msg_type = field.value
      }
      msg_type_count += 1
      if msg_type_count > 1 {
        issues.push(
          validation_issue(DuplicateField, 35, i, "MsgType must appear once"),
        )
      }
    }
  }
  if msg_type_count == 0 {
    issues.push(
      validation_issue(MissingMsgType, 35, -1, "message has no MsgType (35)"),
    )
  }
  let message_def = find_message_definition(dictionary, msg_type)
  if msg_type_count > 0 && message_def is None {
    issues.push(
      validation_issue(
        UnknownMessageType,
        35,
        -1,
        "message type is not defined",
      ),
    )
  }
  let seen : Map[Int32, Bool] = Map([])
  for i, field in message.fields {
    let repeated = seen.contains(field.tag)
    seen[field.tag] = true
    match find_field_definition(dictionary, field.tag) {
      None =>
        issues.push(
          validation_issue(UnknownTag, field.tag, i, "field tag is not defined"),
        )
      Some(field_def) => {
        if field.value.length() == 0 &&
          (!field_def.allow_empty || length_tag_for(field.tag) is Some(_)) {
          issues.push(
            validation_issue(
              EmptyValue,
              field.tag,
              i,
              "field value cannot be empty",
            ),
          )
        } else if wire_value_error(field) is Some(detail) {
          issues.push(validation_issue(InvalidValue, field.tag, i, detail))
        } else if !value_matches(field_def.kind, field.value) {
          issues.push(
            validation_issue(
              InvalidValue,
              field.tag,
              i,
              "value does not match its declared type",
            ),
          )
        }
        if field_def.allowed_values.length() > 0 &&
          !contains_string(field_def.allowed_values, field.value) {
          issues.push(
            validation_issue(
              InvalidEnum,
              field.tag,
              i,
              "value is outside the declared enum",
            ),
          )
        }
        if !field_def.repeatable && repeated && field.tag != 35 {
          issues.push(
            validation_issue(
              DuplicateField,
              field.tag,
              i,
              "field is not repeatable",
            ),
          )
        }
        // Match occurrences, not the first tag anywhere in the message.
        if effective_length(field_def) is Some(length_tag) {
          if i == 0 ||
            message.fields[i - 1].tag != length_tag ||
            parse_length(message.fields[i - 1].value) !=
            Some(field.value.length()) ||
            !fits_octets(field.value) {
            issues.push(
              validation_issue(
                InvalidLengthPair,
                field.tag,
                i,
                "Data needs an adjacent Length equal to its octet count",
              ),
            )
          }
        }
        for data in dictionary.fields {
          if effective_length(data) == Some(field.tag) &&
            (
              i + 1 >= message.fields.length() ||
              message.fields[i + 1].tag != data.tag
            ) {
            issues.push(
              validation_issue(
                InvalidLengthPair,
                field.tag,
                i,
                "Length must be followed by its Data field",
              ),
            )
          }
        }
      }
    }
    match message_def {
      Some(definition) =>
        if !contains_int(definition.allowed_tags, field.tag) {
          issues.push(
            validation_issue(
              DisallowedField,
              field.tag,
              i,
              "field is not allowed for this MsgType",
            ),
          )
        }
      None => ()
    }
  }
  match message_def {
    Some(definition) => {
      // Required members are scoped to entries, not the entire message.
      for tag in definition.required_tags {
        if definition.groups.any(g => group_has_tag(g, tag)) {
          continue
        }
        if number_of_tag(message.fields, tag) == 0 {
          issues.push(
            validation_issue(
              MissingRequiredField,
              tag,
              -1,
              "required message field is missing",
            ),
          )
        }
      }
      for field in dictionary.fields {
        if field.required &&
          !definition.groups.any(g => group_has_tag(g, field.tag)) &&
          contains_int(definition.allowed_tags, field.tag) &&
          !contains_int(definition.required_tags, field.tag) &&
          number_of_tag(message.fields, field.tag) == 0 {
          issues.push(
            validation_issue(
              MissingRequiredField,
              field.tag,
              -1,
              "required field is missing",
            ),
          )
        }
      }
      for group in definition.groups {
        let has_count = seen.contains(group.count_tag)
        if !has_count && !group.member_tags.any(tag => seen.contains(tag)) {
          continue
        }
        match parse_group(message, group) {
          Ok(parsed) =>
            for tag in group.member_tags {
              let required = contains_int(definition.required_tags, tag) ||
                find_field_definition(dictionary, tag)
                is Some({ required: true, .. })
              if !required {
                continue
              }
              for index, entry in parsed.entries {
                if number_of_tag(entry.fields, tag) == 0 {
                  issues.push(
                    validation_issue(
                      MissingRequiredField,
                      tag,
                      entry.first_field_index,
                      "missing required member in group " +
                      group.count_tag.to_string() +
                      ", entry " +
                      (index + 1).to_string(),
                    ),
                  )
                }
              }
            }
          Err(error) =>
            issues.push(
              validation_issue(
                InvalidGroup,
                group.count_tag,
                // A missing count has no field; offset 0 can also be a real index.
                if has_count {
                  error.offset
                } else {
                  -1
                },
                error.detail,
              ),
            )
        }
      }
    }
    None => ()
  }
  {
    valid: issues.length() == 0,
    message_type: msg_type,
    checked_fields: message.fields.length(),
    issues,
  }
}
