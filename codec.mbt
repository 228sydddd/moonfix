///|
/// Parse one complete FIX message from an octet string (one code unit per byte).
pub fn parse_message(
  wire : String,
  limits~ : ParseLimits = default_parse_limits(),
) -> Result[Message, CodecError] {
  match verify_envelope(wire, limits) {
    Err(error) => Err(error)
    Ok((begin, start)) => parse_body(wire, begin, start, limits)
  }
}

///|
/// Only a validated length and checksum may establish a trusted recovery point.
fn verify_envelope(
  wire : String,
  limits : ParseLimits,
) -> Result[(String, Int32), CodecError] {
  if wire.length() > limits.max_message_bytes {
    return Err(
      codec_error(FramingLimit, 0, "message exceeds configured byte limit"),
    )
  }
  if check_frame_octets(wire) is Err(e) {
    return Err(e)
  }
  let first = match read_field(wire, 0, wire.length()) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  if first.0.tag != 8 {
    return Err(
      codec_error(InvalidField, 0, "first field must be BeginString (8)"),
    )
  }
  if first.0.value.length() == 0 {
    return Err(codec_error(InvalidField, 2, "BeginString cannot be empty"))
  }
  let second = match read_field(wire, first.1, wire.length()) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  if second.0.tag != 9 {
    return Err(
      codec_error(InvalidField, first.1, "second field must be BodyLength (9)"),
    )
  }
  let body_length = match parse_decimal(second.0.value, first.1 + 2) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let body_start = second.1
  if body_length > wire.length() - body_start - 7 {
    return Err(
      codec_error(
        BodyLengthMismatch,
        body_start,
        "BodyLength extends beyond input",
      ),
    )
  }
  let checksum_start = body_start + body_length
  if checksum_start + 7 != wire.length() {
    return Err(
      codec_error(
        BodyLengthMismatch,
        checksum_start,
        "BodyLength does not locate terminal CheckSum",
      ),
    )
  }
  match verify_trailer(wire, 0, wire.length()) {
    Err(e) => Err(e)
    Ok(_) => Ok((first.0.value, body_start))
  }
}

///|
fn check_frame_octets(wire : String) -> Result[Unit, CodecError] {
  let mut i = 0
  while i < wire.length() {
    if wire.code_unit_at(i).to_int() > 255 {
      return Err(
        codec_error(NonAscii, i, "wire code units must fit in one byte"),
      )
    }
    i += 1
  }
  Ok(())
}

///|
fn trailer_checksum(wire : String, end : Int32) -> Result[Int32, CodecError] {
  let checksum_start = end - 7
  if wire[checksum_start:checksum_start + 3] != "10=" ||
    wire[end - 1] != '\u{1}' {
    return Err(
      codec_error(
        InvalidChecksum,
        checksum_start,
        "terminal field must be 10=ddd<SOH>",
      ),
    )
  }
  parse_three_digits(
    wire[checksum_start + 3:checksum_start + 6].to_owned(),
    checksum_start + 3,
  )
}

///|
fn wire_sum(wire : String, start : Int32, end : Int32) -> Int32 {
  let mut sum = 0
  let mut i = start
  while i < end {
    sum = (sum + wire.code_unit_at(i).to_int()) % 256
    i += 1
  }
  sum
}

///|
// The envelope reader has already bounded `end` against the input. Check the
// existing buffer in place so oversized records need no full-frame copy.
fn verify_trailer(
  wire : String,
  start : Int32,
  end : Int32,
  blocks~ : Array[Int32]? = None,
) -> Result[Unit, CodecError] {
  let checksum_start = end - 7
  let supplied = match trailer_checksum(wire, end) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let sum = match blocks {
    None => wire_sum(wire, start, checksum_start)
    Some(table) => capture_sum(wire, start, checksum_start, table)
  }
  if supplied != sum {
    return Err(
      codec_error(
        ChecksumMismatch,
        checksum_start + 3,
        "CheckSum does not match message prefix",
      ),
    )
  }
  Ok(())
}

///|
fn parse_body(
  wire : String,
  begin_string : String,
  body_start : Int32,
  limits : ParseLimits,
) -> Result[Message, CodecError] {
  let checksum_start = wire.length() - 7
  let fields : Array[Field] = []
  let mut pending : (Int32, Int32)? = None
  let mut i = body_start
  while i < checksum_start {
    if fields.length() >= limits.max_fields {
      return Err(
        codec_error(FramingLimit, i, "message exceeds configured field limit"),
      )
    }
    let parsed = match read_field(wire, i, checksum_start, pending~) {
      Ok(value) => value
      Err(error) => return Err(error)
    }
    if parsed.0.tag == 8 || parsed.0.tag == 9 || parsed.0.tag == 10 {
      return Err(
        codec_error(
          ReservedTag,
          i,
          "framing tags are not allowed inside message body",
        ),
      )
    }
    if (fields.length() == 0) != (parsed.0.tag == 35) {
      return Err(
        codec_error(
          InvalidField,
          i,
          "MsgType must be the first and unique body tag 35",
        ),
      )
    }
    pending = match data_tag_for(parsed.0.tag) {
      None => None
      Some(data) =>
        match
          parse_decimal(parsed.0.value, parsed.1 - parsed.0.value.length() - 1) {
          Err(e) if e.kind is InvalidBodyLength =>
            return Err(
              codec_error(
                InvalidField,
                e.offset,
                "invalid Length for tag " + parsed.0.tag.to_string(),
              ),
            )
          Err(e) => return Err(e)
          Ok(n) => Some((data, n))
        }
    }
    fields.push(parsed.0)
    i = parsed.1
  }
  if pending is Some(_) || fields.is_empty() {
    return Err(
      codec_error(InvalidField, i, "message ends before required field"),
    )
  }
  Ok({ begin_string, fields, })
}

///|
// The reducer also accepts hand-built messages. Check the same invariants
// there without allocating an encoded copy of the entire frame.
fn check_wire_message(message : Message) -> Result[Unit, CodecError] {
  if message.begin_string.length() == 0 || contains_soh(message.begin_string) {
    return Err(codec_error(InvalidField, 0, "BeginString cannot be empty"))
  }
  if contains_non_ascii(message.begin_string) {
    return Err(codec_error(NonAscii, 2, "BeginString must be ASCII"))
  }
  let mut pending : Int32? = None
  for i, field in message.fields {
    if field.tag <= 0 {
      return Err(
        codec_error(InvalidTag, i, "field tags must be positive integers"),
      )
    }
    if field.tag == 8 || field.tag == 9 || field.tag == 10 {
      return Err(
        codec_error(ReservedTag, i, "framing tags are generated by the encoder"),
      )
    }
    if (i == 0) != (field.tag == 35) {
      return Err(
        codec_error(
          InvalidField,
          i,
          "MsgType must be the first and unique body tag 35",
        ),
      )
    }
    if pending != length_tag_for(field.tag) {
      return Err(
        codec_error(
          InvalidField,
          i,
          "missing or mismatched Length/Data partner",
        ),
      )
    }
    if wire_value_error(field) is Some(detail) {
      return Err(codec_error(InvalidField, i, detail))
    }
    match data_tag_for(field.tag) {
      Some(data) => {
        if i + 1 >= message.fields.length() || message.fields[i + 1].tag != data {
          return Err(
            codec_error(
              InvalidField,
              i,
              "Length must immediately precede matching Data",
            ),
          )
        }
        let actual = message.fields[i + 1].value.length()
        if parse_length(field.value) != Some(actual) {
          return Err(
            codec_error(
              InvalidField,
              i,
              "declared length differs from Data byte count",
            ),
          )
        }
        pending = Some(field.tag)
      }
      None => pending = None
    }
  }
  if message.fields.is_empty() {
    return Err(codec_error(InvalidField, 0, "missing MsgType"))
  }
  Ok(())
}

///|
/// Encode a message with computed BodyLength and CheckSum fields.
pub fn encode_message(message : Message) -> Result[String, CodecError] {
  if check_wire_message(message) is Err(e) {
    return Err(e)
  }
  let builder = StringBuilder()
  for field in message.fields {
    builder.write_string(field.tag.to_string())
    builder.write_char('=')
    // Preserve validated spelling, including zero-padded Length enums.
    builder.write_string(field.value)
    builder.write_char('\u{1}')
  }
  let body = builder.to_string()
  let prefix = "8=" +
    message.begin_string +
    "\u{1}9=" +
    body.length().to_string() +
    "\u{1}" +
    body
  let sum = wire_sum(prefix, 0, prefix.length())
  let checksum = if sum < 10 {
    "00" + sum.to_string()
  } else if sum < 100 {
    "0" + sum.to_string()
  } else {
    sum.to_string()
  }
  Ok(prefix + "10=" + checksum + "\u{1}")
}

///|
fn read_field(
  wire : String,
  start : Int32,
  limit : Int32,
  pending~ : (Int32, Int32)? = None,
) -> Result[(Field, Int32), CodecError] {
  match read_field_span(wire, start, limit, pending~) {
    Err(e) => Err(e)
    Ok((tag, value_start, end)) =>
      Ok(({ tag, value: wire[value_start:end].to_owned(), }, end + 1))
  }
}

///|
// Keep framing probes allocation-free even when a rejected header or a
// field in a damaged frame is much larger than the decode budget.
fn read_field_span(
  wire : String,
  start : Int32,
  limit : Int32,
  pending~ : (Int32, Int32)? = None,
) -> Result[(Int32, Int32, Int32), CodecError] {
  if start >= limit {
    return Err(
      codec_error(
        InvalidField,
        start,
        "expected a field before message boundary",
      ),
    )
  }
  let mut equals = start
  while equals < limit && wire.code_unit_at(equals).to_int() != 61 {
    let unit = wire.code_unit_at(equals).to_int()
    if unit < 48 || unit > 57 || (unit == 48 && equals == start) {
      return Err(
        codec_error(
          InvalidTag,
          equals,
          "tag must start with 1..9 and contain only digits",
        ),
      )
    }
    equals += 1
  }
  if equals == limit {
    return Err(
      codec_error(InvalidField, start, "field has no equals delimiter"),
    )
  }
  if equals == start {
    return Err(codec_error(InvalidTag, start, "field tag cannot be empty"))
  }
  let tag = match parse_decimal(wire, start, from=start, until=equals) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  if tag == 0 {
    return Err(codec_error(InvalidTag, start, "field tags must be positive"))
  }
  let value_start = equals + 1
  let mut end = value_start
  match pending {
    Some((expected, n)) => {
      if tag != expected {
        return Err(
          codec_error(InvalidField, start, "Length followed by wrong Data tag"),
        )
      }
      // Do not add an untrusted length until it fits inside this body's boundary.
      if n == 0 {
        return Err(
          codec_error(InvalidField, value_start, "Data cannot be empty"),
        )
      }
      if n >= limit - value_start {
        return Err(
          codec_error(
            InvalidField,
            value_start,
            "Data crosses message boundary",
          ),
        )
      }
      end += n
      if wire[end] != '\u{1}' {
        return Err(
          codec_error(
            InvalidField,
            end,
            "expected SOH after declared Data length",
          ),
        )
      }
    }
    None => {
      if length_tag_for(tag) is Some(_) {
        return Err(
          codec_error(
            InvalidField,
            start,
            "Data requires its preceding Length tag",
          ),
        )
      }
      while end < limit && wire[end] != '\u{1}' {
        if tag == 8 && wire.code_unit_at(end).to_int() > 127 {
          return Err(codec_error(NonAscii, end, "BeginString must be ASCII"))
        }
        end += 1
      }
      if end == limit || end == value_start {
        return Err(
          codec_error(
            InvalidField,
            end,
            "expected nonempty field ending in SOH",
          ),
        )
      }
    }
  }
  Ok((tag, value_start, end))
}

///|
fn parse_decimal(
  value : String,
  offset : Int32,
  from~ : Int32 = 0,
  until~ : Int32 = value.length(),
) -> Result[Int32, CodecError] {
  if from == until {
    return Err(
      codec_error(InvalidBodyLength, offset, "expected decimal digits"),
    )
  }
  let mut number = 0
  let mut i = from
  while i < until {
    let digit = value.code_unit_at(i).to_int() - 48
    if digit < 0 || digit > 9 {
      return Err(
        codec_error(
          InvalidBodyLength,
          offset + (i - from),
          "expected decimal digits",
        ),
      )
    }
    if number > (2_147_483_647 - digit) / 10 {
      return Err(
        codec_error(
          FramingLimit,
          offset + (i - from),
          "decimal field exceeds safe limit",
        ),
      )
    }
    number = number * 10 + digit
    i += 1
  }
  Ok(number)
}

///|
fn parse_three_digits(
  value : String,
  offset : Int32,
) -> Result[Int32, CodecError] {
  if value.length() != 3 {
    return Err(
      codec_error(InvalidChecksum, offset, "CheckSum must contain three digits"),
    )
  }
  let mut result = 0
  let mut i = 0
  while i < 3 {
    let digit = value.code_unit_at(i).to_int() - 48
    if digit < 0 || digit > 9 {
      return Err(
        codec_error(
          InvalidChecksum,
          offset + i,
          "CheckSum must contain decimal digits",
        ),
      )
    }
    result = result * 10 + digit
    i += 1
  }
  Ok(result)
}

///|
fn contains_soh(value : String) -> Bool {
  let mut i = 0
  while i < value.length() {
    if value[i] == '\u{1}' {
      return true
    }
    i += 1
  }
  false
}

///|
fn contains_non_ascii(value : String) -> Bool {
  let mut i = 0
  while i < value.length() {
    if value.code_unit_at(i).to_int() > 127 {
      return true
    }
    i += 1
  }
  false
}

///|
fn fits_octets(value : String) -> Bool {
  for i in 0..<value.length() {
    if value.code_unit_at(i).to_int() > 255 {
      return false
    }
  }
  true
}

///|
// Shared by preflight validation and encoding of caller-constructed messages.
fn wire_value_error(field : Field) -> String? {
  if field.value.is_empty() ||
    (length_tag_for(field.tag) is None && contains_soh(field.value)) {
    Some("fields cannot be empty; SOH requires a Data field")
  } else if !fits_octets(field.value) {
    Some("field contains a non-octet code unit")
  } else {
    None
  }
}
