///|
/// FIX 4.4 Length tags paired with a Data field. BodyLength and
/// MaxMessageSize are not Data prefixes. Signature is the exception to n+1.
fn data_tag_for(length : Int32) -> Int32? {
  match length {
    93 => Some(89)
    90
    | 95
    | 212
    | 348
    | 350
    | 352
    | 354
    | 356
    | 358
    | 360
    | 362
    | 364
    | 445
    | 618
    | 621 => Some(length + 1)
    _ => None
  }
}

///|
fn length_tag_for(data : Int32) -> Int32? {
  if data == 89 {
    Some(93)
  } else if data > 1 && data_tag_for(data - 1) == Some(data) {
    Some(data - 1)
  } else {
    None
  }
}

///|
/// One code unit per octet, including NUL, SOH and 0xff. Not UTF-8.
fn octet_string(bytes : Bytes) -> String {
  let out = StringBuilder()
  for b in bytes {
    out.write_char(b.to_char())
  }
  out.to_string()
}

///|
fn checked_octets(s : String) -> Result[Bytes, CodecError] {
  for i in 0..<s.length() {
    if s.code_unit_at(i).to_int() > 255 {
      return Err(codec_error(InvalidField, i, "value is not an octet string"))
    }
  }
  Ok(Bytes::makei(s.length(), i => s.code_unit_at(i).to_byte()))
}

///|
/// Convert a decoded field back to bytes without text transcoding.
pub fn Field::octets(self : Field) -> Result[Bytes, CodecError] {
  checked_octets(self.value)
}

///|
/// Construct a standard FIX 4.4 Length/Data pair from the Data tag and bytes.
pub fn data_fields(
  data_tag : Int32,
  payload : Bytes,
) -> Result[Array[Field], CodecError] {
  match length_tag_for(data_tag) {
    None => Err(codec_error(InvalidTag, 0, "not a standard FIX 4.4 Data tag"))
    Some(_) if payload.is_empty() =>
      Err(
        codec_error(
          InvalidField,
          0,
          "Data cannot be empty; omit both optional fields",
        ),
      )
    Some(tag) =>
      Ok([
        { tag, value: payload.length().to_string(), },
        { tag: data_tag, value: octet_string(payload), },
      ])
  }
}

///|
/// Decode one complete binary frame. Offsets and limits are in octets.
pub fn parse_bytes(
  wire : Bytes,
  limits~ : ParseLimits = default_parse_limits(),
) -> Result[Message, CodecError] {
  if wire.length() > limits.max_message_bytes {
    return Err(
      codec_error(FramingLimit, 0, "message exceeds configured byte limit"),
    )
  }
  parse_message(octet_string(wire), limits~)
}

///|
/// Encode one complete frame as bytes, preserving the original Data payloads.
pub fn encode_bytes(message : Message) -> Result[Bytes, CodecError] {
  match encode_message(message) {
    Ok(wire) => checked_octets(wire)
    Err(e) => Err(e)
  }
}
