///|
/// Sequence findings are scoped to a FIX CompID pair, not to a whole file.
pub(all) enum CaptureFindingCode {
  CaptureFramingError
  CaptureSequenceGap
  CaptureDuplicateSequence
  CaptureOutOfOrderSequence
  CaptureMissingSequence
  CaptureMissingCompId
}

///|
/// One stable, position-aware finding produced while reading an offline capture.
pub(all) struct CaptureFinding {
  code : CaptureFindingCode
  byte_offset : Int32
  message_index : Int32
  expected_sequence : Int32?
  actual_sequence : Int32?
  sender : String
  target : String
  detail : String
}

///|
/// Metadata retained for a successfully framed capture message.
pub(all) struct CaptureRecord {
  byte_offset : Int32
  wire_length : Int32
  message_index : Int32
  begin_string : String
  message_type : String
  sequence_number : Int32?
  possible_duplicate : Bool
  reset_sequence_numbers : Bool
  sender : String
  target : String
}

///|
/// A deterministic offline capture audit. Records and findings follow wire order.
pub(all) struct CaptureAudit {
  records : Array[CaptureRecord]
  findings : Array[CaptureFinding]
  bytes_consumed : Int32
  trailing_bytes : Int32
}

///|
priv struct CaptureSequenceState {
  exhausted : Bool
  next_expected : Int32?
}

///|
fn capture_unique_field(message : Message, tag : Int32) -> String? {
  let mut value : String? = None
  for field in message.fields {
    if field.tag == tag {
      if value is Some(_) {
        return None
      }
      value = Some(field.value)
    }
  }
  value
}

///|
fn capture_integer(message : Message, tag : Int32) -> Int32? {
  match capture_unique_field(message, tag) {
    None => None
    Some(value) =>
      match parse_decimal(value, 0) {
        Ok(number) => if number > 0 { Some(number) } else { None }
        Err(_) => None
      }
  }
}

///|
fn capture_finding(
  code : CaptureFindingCode,
  byte_offset : Int32,
  message_index : Int32,
  expected_sequence : Int32?,
  actual_sequence : Int32?,
  sender : String,
  target : String,
  detail : String,
) -> CaptureFinding {
  {
    code,
    byte_offset,
    message_index,
    expected_sequence,
    actual_sequence,
    sender,
    target,
    detail,
  }
}

///|
fn capture_record(
  offset : Int32,
  length : Int32,
  index : Int32,
  message : Message,
) -> CaptureRecord {
  let seq = capture_integer(message, 34)
  {
    byte_offset: offset,
    wire_length: length,
    message_index: index,
    begin_string: message.begin_string,
    message_type: capture_unique_field(message, 35).unwrap_or(""),
    sequence_number: seq,
    possible_duplicate: capture_unique_field(message, 43) == Some("Y"),
    reset_sequence_numbers: capture_unique_field(message, 35) == Some("A") &&
    capture_unique_field(message, 141) == Some("Y") &&
    seq == Some(1) &&
    (
      number_of_tag(message.fields, 43) == 0 ||
      capture_unique_field(message, 43) == Some("N")
    ),
    sender: capture_unique_field(message, 49).unwrap_or(""),
    target: capture_unique_field(message, 56).unwrap_or(""),
  }
}

///|
fn find_capture_start(
  wire : String,
  start : Int32,
  until~ : Int32 = wire.length(),
) -> Int32? {
  let mut cursor = start
  while cursor < until && cursor + 1 < wire.length() {
    if wire[cursor] == '8' && wire[cursor + 1] == '=' {
      return Some(cursor)
    }
    cursor += 1
  }
  None
}

///|
// During recovery only, a positive Length and the exact paired Data header
// delimit opaque bytes even if the capture stops before the final SOH.
// Clamp before adding: an untrusted length may be Int32::max_value.
fn recovery_data_span(
  wire : String,
  data : Int32,
  value : Int32,
  end : Int32,
) -> (Int32, Int32)? {
  guard parse_decimal(wire, value, from=value, until=end) is Ok(n) && n > 0 else {
    return None
  }
  let start = end + 1
  let header = data.to_string() + "="
  guard header.length() <= wire.length() - start &&
    wire[start:start + header.length()].to_owned() == header else {
    return None
  }
  let first = start + header.length()
  Some((first, first + Int32::min(n, wire.length() - first)))
}

///|
// After a damaged field, recognize a new pair only at a field boundary.
fn aligned_data_span(wire : String, start : Int32) -> (Int32, Int32)? {
  let limit = wire.length()
  // Rejected Length headers must not rescan the rest of a corrupt capture
  // for every line. Only the header is text; Data can contain CR and LF.
  let mut stop = start
  while stop < limit && wire[stop] != '\u{1}' {
    if (wire[stop] < '0' || wire[stop] > '9') && wire[stop] != '=' {
      return None
    }
    stop += 1
  }
  guard stop < limit else { return None }
  guard read_field_span(wire, start, stop + 1) is Ok((tag, value, end)) else {
    return None
  }
  guard data_tag_for(tag) is Some(data) else { return None }
  recovery_data_span(wire, data, value, end)
}

///|
fn next_capture_start(
  wire : String,
  start : Int32,
  limits : ParseLimits,
  blocks : Array[Int32],
) -> Int32? {
  let mut cursor = start
  while cursor + 1 < wire.length() {
    if wire[cursor] == '8' && wire[cursor + 1] == '=' {
      return Some(cursor)
    }
    if (
        cursor == start ||
        wire[cursor - 1] == '\u{1}' ||
        wire[cursor - 1] == '\r' ||
        wire[cursor - 1] == '\n'
      ) &&
      wire[cursor] >= '1' &&
      wire[cursor] <= '9' &&
      aligned_data_span(wire, cursor) is Some((first, last)) {
      if last == wire.length() {
        return None
      }
      if limits.max_message_bytes > 0 &&
        crossing_frame(wire, first, last, limits, blocks) is Some(candidate) {
        return Some(candidate)
      }
      cursor = if wire[last] == '\u{1}' { last + 1 } else { last }
    } else {
      cursor += 1
    }
  }
  None
}

///|
// Never rescan a recognized Length/Data payload as a new message, even if
// its last separator or trailer is missing. A broken header or Length leaves
// no reliable boundary: resume the search after the last known payload.
fn recovery_offset(
  wire : String,
  start : Int32,
  limits : ParseLimits,
  blocks : Array[Int32],
) -> Int32 {
  // Decode limits reject records, but cannot establish a resync point.
  // Look for field boundaries without copying unbounded values. Even a
  // damaged first field can be followed by a recognizable Data pair.
  let limit = wire.length()
  if limits.max_message_bytes <= 0 {
    return wire.length()
  }
  let mut sep = start + 2
  let mut line_start = start
  while sep < wire.length() && wire[sep] != '\u{1}' {
    if wire[sep] == '\r' || wire[sep] == '\n' {
      line_start = sep + 1
    }
    sep += 1
  }
  if sep == wire.length() {
    return sep
  }
  if crossing_frame(wire, start + 2, sep, limits, blocks) is Some(candidate) {
    return candidate
  }
  // The first SOH after an unterminated BeginString can actually belong
  // to the Length header at the beginning of the next line.
  let mut safe_offset = if line_start > start &&
    aligned_data_span(wire, line_start) is Some(_) {
    line_start
  } else {
    sep + 1
  }
  let mut cursor = safe_offset
  let mut previous_tag = 8
  while cursor < limit {
    let (tag, value_start, end) = match read_field_span(wire, cursor, limit) {
      Err(_) => break
      Ok(pair) => pair
    }
    // A cut can merge the next 8 into the previous value (141=8=FIX.4.4).
    // Do not walk across a second header and skip the next frame's Data.
    if tag == 8 ||
      (tag == 9 && previous_tag != 8) ||
      (tag == 35 && previous_tag != 9) {
      break
    }
    if tag == 10 {
      if end - value_start == 3 && all_digits(wire, value_start, end) {
        return end + 1
      }
      break
    }
    previous_tag = tag
    cursor = end + 1
    if data_tag_for(tag) is Some(data) {
      guard recovery_data_span(wire, data, value_start, end)
        is Some((first, payload_end)) else {
        break
      }
      if payload_end == limit {
        return limit
      }
      // A truncated Data value can overlap the start of a real next frame.
      // Only a checksummed frame extending *outside* the declared payload
      // can override its length. A complete embedded frame is never evidence.
      if crossing_frame(wire, first, payload_end, limits, blocks)
        is Some(candidate) {
        return candidate
      }
      safe_offset = payload_end
      if wire[safe_offset] != '\u{1}' {
        break
      }
      cursor = safe_offset + 1
      safe_offset = cursor
    }
  }
  next_capture_start(wire, safe_offset, limits, blocks).unwrap_or(wire.length())
}

///|
// All possible 8= starts within one ASCII run share the same BodyLength,
// trailer and checksum suffix. Inspect each run once, even for binary Data
// containing thousands of apparent starts. Only a frame crossing the Data
// boundary can be evidence of a truncated outer message.
fn crossing_frame(
  wire : String,
  start : Int32,
  payload_end : Int32,
  limits : ParseLimits,
  blocks : Array[Int32],
) -> Int32? {
  let limit = payload_end +
    Int32::min(wire.length() - payload_end, limits.max_message_bytes)
  let mut probe = start
  while probe < payload_end {
    let first = match find_capture_start(wire, probe, until=payload_end) {
      Some(pos) => pos
      None => break
    }
    let mut sep = first + 2
    while sep < limit &&
          wire[sep] != '\u{1}' &&
          wire.code_unit_at(sep).to_int() <= 127 {
      sep += 1
    }
    if sep >= limit {
      break
    }
    probe = sep + 1
    if wire[sep] != '\u{1}' ||
      sep == first + 2 ||
      limit - probe < 4 ||
      wire[probe] != '9' ||
      wire[probe + 1] != '=' {
      continue
    }
    let end = match capture_end_from_length(wire, probe, limit) {
      Ok((_, n)) if n > payload_end => n
      _ => continue
    }
    let left = Int32::max(first, end - limits.max_message_bytes)
    let right = Int32::min(payload_end, sep - 2)
    if left >= right {
      continue
    }
    let expected = match trailer_checksum(wire, end) {
      Ok(n) => n
      Err(_) => continue
    }
    // Several starts can have the same checksum modulo 256. During
    // recovery prefer an exact FIX.4.4 header over a prefix of garbage;
    // otherwise preserve the earliest checksummed ASCII BeginString.
    let mut fallback = None
    let mut sum = capture_sum(wire, left, end - 7, blocks)
    for pos in left..<right {
      if sum == expected && wire[pos] == '8' && wire[pos + 1] == '=' {
        if sep - pos == 9 && wire[pos + 2:sep].to_owned() == "FIX.4.4" {
          return Some(pos)
        }
        if fallback is None {
          fallback = Some(pos)
        }
      }
      sum = (sum + 256 - wire.code_unit_at(pos).to_int()) % 256
    }
    if fallback is Some(_) {
      return fallback
    }
  }
  None
}

///|
// Damaged headers may claim the same long suffix many times. Cache the
// running sum once per 512 octets, and scan at most two partial blocks per
// overlapping range. Normal short records need no cache lookups or copies.
fn capture_sum(
  wire : String,
  start : Int32,
  end : Int32,
  blocks : Array[Int32],
) -> Int32 {
  if end - start < 1024 {
    return wire_sum(wire, start, end)
  }
  let left = (start + 511) / 512
  let right = end / 512
  while blocks.length() <= right {
    let i = blocks.length() - 1
    blocks.push((blocks[i] + wire_sum(wire, i * 512, (i + 1) * 512)) % 256)
  }
  let edges = wire_sum(wire, start, left * 512) +
    wire_sum(wire, right * 512, end)
  (edges + 256 + blocks[right] - blocks[left]) % 256
}

///|
fn capture_envelope(
  wire : String,
  start : Int32,
  limits : ParseLimits,
) -> Result[(Int32, Int32, Int32), CodecError] {
  if limits.max_message_bytes <= 0 {
    return Err(codec_error(FramingLimit, start, "invalid byte limit"))
  }
  // A checksummed envelope may cross the cap inside tag 8 or tag 9.
  // Locate its trailer first; audit_capture enforces the cap before copying.
  let limit = wire.length()
  let first = match read_field_span(wire, start, limit) {
    Ok(field) => field
    Err(error) => return Err(error)
  }
  if first.0 != 8 {
    return Err(
      codec_error(
        InvalidField,
        start,
        "capture record must begin with BeginString (8)",
      ),
    )
  }
  match capture_end_from_length(wire, first.2 + 1, limit) {
    Err(e) => Err(e)
    Ok((body_start, end)) => Ok((first.2, body_start, end))
  }
}

///|
fn capture_end_from_length(
  wire : String,
  length_start : Int32,
  limit : Int32,
) -> Result[(Int32, Int32), CodecError] {
  let (tag, value_start, end) = match
    read_field_span(wire, length_start, limit) {
    Ok(field) => field
    Err(error) => return Err(error)
  }
  if tag != 9 {
    return Err(
      codec_error(
        InvalidField,
        length_start,
        "BodyLength (9) must follow BeginString",
      ),
    )
  }
  let body_start = end + 1
  let body_length = match
    parse_decimal(wire, value_start, from=value_start, until=end) {
    Ok(length) => length
    Err(error) => return Err(error)
  }
  if body_length > wire.length() - body_start - 7 {
    return Err(
      codec_error(BodyLengthMismatch, body_start, "capture record is truncated"),
    )
  }
  let end = body_start + body_length + 7
  Ok((body_start, end))
}

///|
fn append_record_findings(
  sequence_states : Map[(String, String, String), CaptureSequenceState],
  findings : Array[CaptureFinding],
  record : CaptureRecord,
  message : Message,
) -> Unit {
  if record.sequence_number is None {
    findings.push(
      capture_finding(
        CaptureMissingSequence,
        record.byte_offset,
        record.message_index,
        None,
        None,
        record.sender,
        record.target,
        "message has no valid MsgSeqNum (34)",
      ),
    )
  }
  if record.sender.length() == 0 || record.target.length() == 0 {
    findings.push(
      capture_finding(
        CaptureMissingCompId,
        record.byte_offset,
        record.message_index,
        None,
        record.sequence_number,
        record.sender,
        record.target,
        "sequence audit requires unique SenderCompID (49) and TargetCompID (56)",
      ),
    )
    return
  }
  let key = (record.begin_string, record.sender, record.target)
  let state = sequence_states
    .get(key)
    .unwrap_or({ exhausted: false, next_expected: None, })
  match record.sequence_number {
    None => ()
    Some(_) if record.reset_sequence_numbers =>
      sequence_states[key] = { exhausted: false, next_expected: Some(2), }
    Some(actual) => {
      if state.exhausted {
        let code = if record.possible_duplicate {
          CaptureDuplicateSequence
        } else {
          CaptureOutOfOrderSequence
        }
        findings.push(
          capture_finding(
            code,
            record.byte_offset,
            record.message_index,
            None,
            Some(actual),
            record.sender,
            record.target,
            "sequence range exhausted; reset required",
          ),
        )
        return
      }
      let mut next_number = if actual == 2_147_483_647 {
        None
      } else {
        Some(actual + 1)
      }
      if record.message_type == "4" {
        let mode = reset_mode(message)
        // Reset ignores MsgSeqNum for ordering. GapFill is sequenced like a
        // regular message and must advance past its own sequence number.
        let gap_fill = mode is Ok(true)
        let minimum = if gap_fill {
          actual
        } else {
          state.next_expected.unwrap_or(0)
        }
        match (mode, reset_target(message, minimum)) {
          (Ok(false), Ok(n)) => {
            sequence_states[key] = { ..state, next_expected: Some(n), }
            return
          }
          (Ok(true), Ok(n)) => next_number = Some(n)
          _ => {
            findings.push(
              capture_finding(
                CaptureFramingError,
                record.byte_offset,
                record.message_index,
                state.next_expected,
                Some(actual),
                record.sender,
                record.target,
                "invalid SequenceReset: check GapFillFlag and NewSeqNo",
              ),
            )
            return
          }
        }
      }
      match state.next_expected {
        None => ()
        Some(expected) =>
          if actual > expected {
            findings.push(
              capture_finding(
                CaptureSequenceGap,
                record.byte_offset,
                record.message_index,
                Some(expected),
                Some(actual),
                record.sender,
                record.target,
                "sequence number skips one or more messages in this direction",
              ),
            )
          } else if actual < expected {
            let duplicate = record.possible_duplicate
            let code = if duplicate {
              CaptureDuplicateSequence
            } else {
              CaptureOutOfOrderSequence
            }
            let detail = if duplicate {
              "PossDupFlag (43)=Y marks a retransmitted sequence"
            } else {
              "sequence number is behind the next expected value without PossDupFlag"
            }
            findings.push(
              capture_finding(
                code,
                record.byte_offset,
                record.message_index,
                Some(expected),
                Some(actual),
                record.sender,
                record.target,
                detail,
              ),
            )
          }
      }
      if state.next_expected is None ||
        (
          state.next_expected is Some(value) &&
          (
            actual >= value ||
            (
              record.possible_duplicate &&
              record.message_type == "4" &&
              next_number is Some(n) &&
              n > value
            )
          )
        ) {
        sequence_states[key] = {
          exhausted: next_number is None,
          next_expected: next_number,
        }
      }
    }
  }
}

///|
/// Scan concatenated length-framed FIX messages and audit framing and per-session sequence order.
/// Newline/CRLF separators between messages are tolerated; other garbage is reported and resynchronized.
pub fn audit_capture(
  wire : String,
  limits~ : ParseLimits = default_parse_limits(),
) -> CaptureAudit {
  let records : Array[CaptureRecord] = []
  let findings : Array[CaptureFinding] = []
  let sequence_states : Map[(String, String, String), CaptureSequenceState] = Map([],
  )
  let mut cursor = 0
  let mut consumed = 0
  let blocks = [0]
  while cursor < wire.length() {
    while cursor < wire.length() &&
          (wire[cursor] == '\r' || wire[cursor] == '\n') {
      cursor += 1
    }
    if cursor == wire.length() {
      break
    }
    match next_capture_start(wire, cursor, limits, blocks) {
      None => {
        if cursor < wire.length() {
          findings.push(
            capture_finding(
              CaptureFramingError,
              cursor,
              records.length(),
              None,
              None,
              "",
              "",
              "unrecognized trailing bytes do not begin a FIX message",
            ),
          )
        }
        cursor = wire.length()
      }
      Some(start) => {
        if start > cursor {
          findings.push(
            capture_finding(
              CaptureFramingError,
              cursor,
              records.length(),
              None,
              None,
              "",
              "",
              "bytes between FIX messages are not CR or LF separators",
            ),
          )
        }
        match capture_envelope(wire, start, limits) {
          Err(error) => {
            // A truncated frame may have consumed bytes of its successor.
            // Never attribute that failure to the recovered good frame.
            cursor = recovery_offset(wire, start, limits, blocks)
            findings.push(
              capture_finding(
                CaptureFramingError,
                if error.offset >= cursor {
                  start
                } else {
                  error.offset
                },
                records.length(),
                None,
                None,
                "",
                "",
                error.detail,
              ),
            )
          }
          Ok((begin_end, body_start, end)) => {
            // Validate in place before copying or scanning the body. A trusted
            // envelope is indivisible even when it exceeds the decode limit.
            let trailer = verify_trailer(wire, start, end, blocks=Some(blocks))
            cursor = match trailer {
              Ok(_) => end
              Err(_) => recovery_offset(wire, start, limits, blocks)
            }
            let parsed = if end - start > limits.max_message_bytes {
              Err(
                codec_error(
                  FramingLimit,
                  0,
                  "message exceeds configured byte limit",
                ),
              )
            } else if trailer is Err(error) {
              Err({ ..error, offset: error.offset - start, })
            } else {
              let frame = wire[start:end].to_owned()
              match check_frame_octets(frame) {
                Err(e) => Err(e)
                Ok(_) =>
                  parse_body(
                    frame,
                    wire[start + 2:begin_end].to_owned(),
                    body_start - start,
                    limits,
                  )
              }
            }
            match parsed {
              Err(error) =>
                findings.push(
                  capture_finding(
                    CaptureFramingError,
                    // A bad length can put the claimed checksum inside the
                    // next recovered message. Never blame its good bytes.
                    if error.offset >= cursor - start {
                      start
                    } else {
                      start + error.offset
                    },
                    records.length(),
                    None,
                    None,
                    "",
                    "",
                    error.detail,
                  ),
                )
              Ok(message) => {
                let record = capture_record(
                  start,
                  end - start,
                  records.length(),
                  message,
                )
                append_record_findings(
                  sequence_states, findings, record, message,
                )
                records.push(record)
                consumed = end
              }
            }
          }
        }
      }
    }
  }
  {
    records,
    findings,
    bytes_consumed: consumed,
    trailing_bytes: wire.length() - consumed,
  }
}

///|
fn finding_code_name(code : CaptureFindingCode) -> String {
  match code {
    CaptureFramingError => "framing_error"
    CaptureSequenceGap => "sequence_gap"
    CaptureDuplicateSequence => "duplicate_sequence"
    CaptureOutOfOrderSequence => "out_of_order_sequence"
    CaptureMissingSequence => "missing_sequence"
    CaptureMissingCompId => "missing_comp_id"
  }
}

///|
fn json_string(value : String) -> String {
  let out = StringBuilder()
  out.write_char('"')
  for char in value {
    match char {
      '"' => out.write_string("\\\"")
      '\\' => out.write_string("\\\\")
      '\n' => out.write_string("\\n")
      '\r' => out.write_string("\\r")
      '\t' => out.write_string("\\t")
      _ =>
        if char.to_int() < 32 {
          out.write_string("\\u00")
          out.write_string(hex_digit(char.to_int() / 16))
          out.write_string(hex_digit(char.to_int() % 16))
        } else {
          out.write_char(char)
        }
    }
  }
  out.write_char('"')
  out.to_string()
}

///|
fn hex_digit(value : Int32) -> String {
  match value {
    0 => "0"
    1 => "1"
    2 => "2"
    3 => "3"
    4 => "4"
    5 => "5"
    6 => "6"
    7 => "7"
    8 => "8"
    9 => "9"
    10 => "a"
    11 => "b"
    12 => "c"
    13 => "d"
    14 => "e"
    _ => "f"
  }
}

///|
fn json_optional_int(value : Int32?) -> String {
  match value {
    Some(number) => number.to_string()
    None => "null"
  }
}

///|
fn json_record(record : CaptureRecord) -> String {
  "{\"type\":\"message\",\"index\":" +
  record.message_index.to_string() +
  ",\"offset\":" +
  record.byte_offset.to_string() +
  ",\"length\":" +
  record.wire_length.to_string() +
  ",\"begin_string\":" +
  json_string(record.begin_string) +
  ",\"msg_type\":" +
  json_string(record.message_type) +
  ",\"seq_num\":" +
  json_optional_int(record.sequence_number) +
  ",\"possible_duplicate\":" +
  (if record.possible_duplicate { "true" } else { "false" }) +
  ",\"reset_seq_num\":" +
  (if record.reset_sequence_numbers { "true" } else { "false" }) +
  ",\"sender\":" +
  json_string(record.sender) +
  ",\"target\":" +
  json_string(record.target) +
  "}"
}

///|
fn json_finding(finding : CaptureFinding) -> String {
  "{\"type\":\"finding\",\"code\":" +
  json_string(finding_code_name(finding.code)) +
  ",\"index\":" +
  finding.message_index.to_string() +
  ",\"offset\":" +
  finding.byte_offset.to_string() +
  ",\"expected_seq\":" +
  json_optional_int(finding.expected_sequence) +
  ",\"actual_seq\":" +
  json_optional_int(finding.actual_sequence) +
  ",\"sender\":" +
  json_string(finding.sender) +
  ",\"target\":" +
  json_string(finding.target) +
  ",\"detail\":" +
  json_string(finding.detail) +
  "}"
}

///|
/// Render machine-stable JSON Lines: message rows first in wire order, then findings in detection order.
pub fn capture_audit_jsonl(audit : CaptureAudit) -> String {
  let output = StringBuilder()
  for record in audit.records {
    output.write_string(json_record(record))
    output.write_char('\n')
  }
  for finding in audit.findings {
    output.write_string(json_finding(finding))
    output.write_char('\n')
  }
  output.to_string()
}
