///|
/// Local lifecycle state; this reducer performs no I/O or clock reads.
pub(all) enum SessionStatus {
  AwaitingLogon
  Active
  Terminated
}

///|
pub(all) struct SessionState {
  begin_string : String
  status : SessionStatus
  next_inbound_seq : Int32
  next_outbound_seq : Int32
  heartbeat_seconds : Int32
  pending_test_request : String?
  // (local, peer) in the order used for outbound SenderCompID/TargetCompID.
  outbound_comp_ids : (String, String)?
}

///|
pub(all) enum SessionAction {
  SendMessage(Message)
  DeliverApplication(Message)
  DuplicateIgnored(Int32)
  SessionEstablished
  PeerLoggedOut
  ResendRequested(Int32, Int32)
  SequenceAdvanced(Int32)
  PeerRejected(Int32?)
}

///|
pub(all) enum SessionErrorKind {
  MissingSessionField
  InvalidSessionField
  UnexpectedSequence
  InvalidTransition
  InvalidReset
}

///|
pub(all) struct SessionError {
  kind : SessionErrorKind
  tag : Int32
  detail : String
}

///|
pub(all) struct SessionTransition {
  state : SessionState
  accepted : Bool
  actions : Array[SessionAction]
}

///|
pub fn new_session_state(
  begin_string : String,
  next_inbound_seq : Int32,
  next_outbound_seq : Int32,
) -> Result[SessionState, SessionError] {
  if begin_string.length() == 0 ||
    contains_non_ascii(begin_string) ||
    contains_soh(begin_string) ||
    next_inbound_seq <= 0 ||
    next_outbound_seq <= 0 {
    return Err({
      kind: InvalidSessionField,
      tag: 0,
      detail: "begin string and initial sequence numbers must be valid",
    })
  }
  Ok({
    begin_string,
    status: AwaitingLogon,
    next_inbound_seq,
    next_outbound_seq,
    heartbeat_seconds: 0,
    pending_test_request: None,
    outbound_comp_ids: None,
  })
}

///|
/// Start an active-session liveness probe and remember the ID to match on Heartbeat.
pub fn start_test_request(
  state : SessionState,
  request_id : String,
) -> Result[SessionTransition, SessionError] {
  if !(state.status is Active) || request_id.length() == 0 {
    return Err(
      session_error(
        InvalidTransition,
        112,
        "TestRequest needs an active session and a nonempty ID",
      ),
    )
  }
  if state.pending_test_request is Some(_) {
    return Err(
      session_error(InvalidTransition, 112, "a TestRequest is already pending"),
    )
  }
  let (request, next_outbound) = match
    make_send_action(state, "1", [{ tag: 112, value: request_id, }]) {
    Ok(pair) => pair
    Err(e) => return Err(e)
  }
  let next = with_sequences(
    state,
    state.next_inbound_seq,
    next_outbound,
    Active,
    state.heartbeat_seconds,
    Some(request_id),
  )
  Ok(session_transition(next, true, [request]))
}

///|
/// Send a sequenced Heartbeat, optionally echoing a TestReqID.
pub fn send_heartbeat(
  state : SessionState,
  test_request_id~ : String? = None,
) -> Result[SessionTransition, SessionError] {
  if !(state.status is Active) {
    return Err(
      session_error(
        InvalidTransition,
        35,
        "Heartbeat requires an active session",
      ),
    )
  }
  let extra : Array[Field] = []
  match test_request_id {
    None => ()
    Some(value) if value.length() > 0 => extra.push({ tag: 112, value, })
    Some(_) =>
      return Err(
        session_error(InvalidSessionField, 112, "TestReqID cannot be empty"),
      )
  }
  let (action, next_outbound) = match make_send_action(state, "0", extra) {
    Ok(pair) => pair
    Err(e) => return Err(e)
  }
  let next = with_sequences(
    state,
    state.next_inbound_seq,
    next_outbound,
    state.status,
    state.heartbeat_seconds,
    state.pending_test_request,
  )
  Ok(session_transition(next, true, [action]))
}

///|
/// Request retransmission of an inclusive sequence range; EndSeqNo zero means infinity.
pub fn send_resend_request(
  state : SessionState,
  begin_sequence : Int32,
  end_sequence : Int32,
) -> Result[SessionTransition, SessionError] {
  if !(state.status is Active) {
    return Err(
      session_error(
        InvalidTransition,
        35,
        "ResendRequest requires an active session",
      ),
    )
  }
  if resend_range_error(begin_sequence, end_sequence) is Some(error) {
    return Err(error)
  }
  let (action, next_outbound) = match
    make_send_action(state, "2", [
      { tag: 7, value: begin_sequence.to_string(), },
      { tag: 16, value: end_sequence.to_string(), },
    ]) {
    Ok(pair) => pair
    Err(e) => return Err(e)
  }
  let next = with_sequences(
    state,
    state.next_inbound_seq,
    next_outbound,
    state.status,
    state.heartbeat_seconds,
    state.pending_test_request,
  )
  Ok(session_transition(next, true, [action]))
}

///|
/// Send Logout and terminate the local session, optionally including Text (58).
pub fn send_logout(
  state : SessionState,
  text~ : String? = None,
) -> Result[SessionTransition, SessionError] {
  if !(state.status is Active) {
    return Err(
      session_error(InvalidTransition, 35, "Logout requires an active session"),
    )
  }
  let extra : Array[Field] = []
  match text {
    None => ()
    Some(value) if value.length() > 0 => extra.push({ tag: 58, value, })
    Some(_) =>
      return Err(
        session_error(InvalidSessionField, 58, "Logout Text cannot be empty"),
      )
  }
  let (action, next_outbound) = match make_send_action(state, "5", extra) {
    Ok(pair) => pair
    Err(e) => return Err(e)
  }
  let next = with_sequences(
    state,
    state.next_inbound_seq,
    next_outbound,
    Terminated,
    state.heartbeat_seconds,
    None,
  )
  Ok(session_transition(next, true, [action]))
}

///|
fn session_error(
  kind : SessionErrorKind,
  tag : Int32,
  detail : String,
) -> SessionError {
  { kind, tag, detail, }
}

///|
fn session_field(message : Message, tag : Int32) -> String? {
  for field in message.fields {
    if field.tag == tag {
      return Some(field.value)
    }
  }
  None
}

///|
fn session_int(message : Message, tag : Int32) -> Int32? {
  match session_field(message, tag) {
    Some(value) => parse_length(value)
    None => None
  }
}

///|
fn session_type(message : Message) -> String? {
  session_field(message, 35)
}

///|
fn with_sequences(
  state : SessionState,
  inbound : Int32,
  outbound : Int32,
  status : SessionStatus,
  heartbeat : Int32,
  pending : String?,
) -> SessionState {
  {
    ..state,
    status,
    next_inbound_seq: inbound,
    next_outbound_seq: outbound,
    heartbeat_seconds: heartbeat,
    pending_test_request: pending,
  }
}

///|
// Callers can restore this public struct without using new_session_state.
// A nonpositive expectation would create an illegal ResendRequest range.
fn session_header_error(state : SessionState) -> SessionError? {
  if state.next_inbound_seq <= 0 || state.next_outbound_seq <= 0 {
    return Some(
      session_error(
        InvalidSessionField,
        34,
        "session sequence numbers must be positive",
      ),
    )
  }
  if state.begin_string.is_empty() ||
    contains_non_ascii(state.begin_string) ||
    contains_soh(state.begin_string) {
    return Some(
      session_error(InvalidSessionField, 8, "invalid session BeginString"),
    )
  }
  if state.outbound_comp_ids is Some((local_id, peer)) {
    if wire_value_error({ tag: 49, value: local_id, }) is Some(_) {
      return Some(
        session_error(InvalidSessionField, 49, "invalid local CompID"),
      )
    }
    if wire_value_error({ tag: 56, value: peer, }) is Some(_) {
      return Some(session_error(InvalidSessionField, 56, "invalid peer CompID"))
    }
  }
  if state.pending_test_request is Some(id) &&
    wire_value_error({ tag: 112, value: id, }) is Some(_) {
    return Some(
      session_error(InvalidSessionField, 112, "invalid pending TestReqID"),
    )
  }
  None
}

///|
fn outgoing(
  state : SessionState,
  msg_type : String,
  extra : Array[Field],
) -> Result[(Message, Int32), SessionError] {
  if session_header_error(state) is Some(e) {
    return Err(e)
  }
  if state.next_outbound_seq == 2_147_483_647 {
    return Err(
      session_error(InvalidSessionField, 34, "outbound sequence exhausted"),
    )
  }
  let fields : Array[Field] = [{ tag: 35, value: msg_type, }]
  if state.outbound_comp_ids is Some((local_id, peer)) {
    fields.push({ tag: 49, value: local_id, })
    fields.push({ tag: 56, value: peer, })
  }
  fields.push({ tag: 34, value: state.next_outbound_seq.to_string(), })
  for field in extra {
    fields.push(field)
  }
  let result = message(state.begin_string, fields)
  // Session actions must be encodable before callers can commit the new state.
  match check_wire_message(result) {
    Err(e) => {
      let tag = if e.offset >= 2 && e.offset < fields.length() {
        fields[e.offset].tag
      } else {
        8
      }
      Err(session_error(InvalidSessionField, tag, e.detail))
    }
    Ok(_) => Ok((result, state.next_outbound_seq + 1))
  }
}

///|
fn make_send_action(
  state : SessionState,
  msg_type : String,
  extra : Array[Field],
) -> Result[(SessionAction, Int32), SessionError] {
  match outgoing(state, msg_type, extra) {
    Ok((response, next)) => Ok((SendMessage(response), next))
    Err(e) => Err(e)
  }
}

///|
fn session_transition(
  state : SessionState,
  accepted : Bool,
  actions : Array[SessionAction],
) -> SessionTransition {
  { state, accepted, actions, }
}

///|
// Both inputs are validated UTC timestamps. Right-pad fractional digits so
// .123 and .123000 compare equal, without rounding a picosecond to a float.
fn timestamp_after(a : String, b : String) -> Bool {
  for i in 0..<Int32::max(a.length(), b.length()) {
    if i == 17 {
      continue
    }
    let left = if i < a.length() { a.code_unit_at(i).to_int() } else { 48 }
    let right = if i < b.length() { b.code_unit_at(i).to_int() } else { 48 }
    if left != right {
      return left > right
    }
  }
  false
}

///|
fn reset_mode(input : Message) -> Result[Bool, SessionError] {
  if number_of_tag(input.fields, 123) > 1 {
    return Err(session_error(InvalidSessionField, 123, "duplicate GapFillFlag"))
  }
  match session_field(input, 123) {
    Some("Y") => Ok(true)
    Some("N") | None => Ok(false)
    Some(_) =>
      Err(session_error(InvalidSessionField, 123, "GapFillFlag must be Y or N"))
  }
}

///|
fn reset_target(
  input : Message,
  previous : Int32,
) -> Result[Int32, SessionError] {
  match session_int(input, 36) {
    Some(n) if n > previous && number_of_tag(input.fields, 36) == 1 => Ok(n)
    _ =>
      Err(
        session_error(
          InvalidReset,
          36,
          "one NewSeqNo greater than the expected sequence is required",
        ),
      )
  }
}

///|
fn resend_range_error(begin_seq : Int32, end_seq : Int32) -> SessionError? {
  if begin_seq <= 0 {
    return Some(
      session_error(InvalidSessionField, 7, "BeginSeqNo must be positive"),
    )
  }
  if end_seq != 0 && end_seq < begin_seq {
    return Some(
      session_error(
        InvalidSessionField,
        16,
        "EndSeqNo must be zero or at least BeginSeqNo",
      ),
    )
  }
  None
}

///|
fn resend_number(input : Message, tag : Int32) -> Result[Int32, SessionError] {
  let name = if tag == 7 { "BeginSeqNo" } else { "EndSeqNo" }
  guard session_field(input, tag) is Some(value) else {
    return Err(session_error(MissingSessionField, tag, name + " is required"))
  }
  guard parse_length(value) is Some(n) else {
    return Err(
      session_error(
        InvalidSessionField,
        tag,
        name + " must be a nonnegative integer",
      ),
    )
  }
  Ok(n)
}

///|
fn requested_range(input : Message) -> Result[SessionAction, SessionError] {
  let begin_seq = match resend_number(input, 7) {
    Ok(n) => n
    Err(e) => return Err(e)
  }
  let end_seq = match resend_number(input, 16) {
    Ok(n) => n
    Err(e) => return Err(e)
  }
  if resend_range_error(begin_seq, end_seq) is Some(error) {
    return Err(error)
  }
  Ok(ResendRequested(begin_seq, end_seq))
}

///|
/// Apply one inbound FIX message and return its deterministic state transition.
/// A sequence gap leaves inbound unchanged. Run actions in order even if not
/// accepted. Retain ordinary high inputs for resubmission after filling the gap;
/// a high ResendRequest has already been serviced and must not be resubmitted.
pub fn apply_inbound(
  state : SessionState,
  input : Message,
) -> Result[SessionTransition, SessionError] {
  if state.status is Terminated {
    return Err(
      session_error(
        InvalidTransition,
        35,
        "cannot process messages after session termination",
      ),
    )
  }
  if session_header_error(state) is Some(e) {
    return Err(e)
  }
  if input.begin_string != state.begin_string {
    return Err(
      session_error(
        InvalidSessionField,
        8,
        "message BeginString does not match the configured session version",
      ),
    )
  }
  if number_of_tag(input.fields, 34) != 1 {
    return Err(
      session_error(
        MissingSessionField,
        34,
        "message must contain exactly one MsgSeqNum",
      ),
    )
  }
  if number_of_tag(input.fields, 35) != 1 {
    return Err(
      session_error(
        MissingSessionField,
        35,
        "message must contain exactly one MsgType",
      ),
    )
  }
  // No gap, reset or delivery may be driven by a message the wire codec
  // would reject. Missing control fields keep their dedicated errors above.
  if check_wire_message(input) is Err(e) {
    let tag = if input.fields[0].tag != 35 {
      35
    } else {
      input.fields[e.offset].tag
    }
    return Err(session_error(InvalidSessionField, tag, e.detail))
  }
  let msg_type = match session_type(input) {
    Some(value) => value
    None =>
      return Err(session_error(MissingSessionField, 35, "MsgType is missing"))
  }
  let control_tags : Array[Int32] = [43, 49, 52, 56, 122]
  match msg_type {
    "A" => {
      control_tags.push(98)
      control_tags.push(108)
      control_tags.push(141)
    }
    "0" | "1" => control_tags.push(112)
    "2" => {
      control_tags.push(7)
      control_tags.push(16)
    }
    "3" => control_tags.push(45)
    "4" => {
      control_tags.push(36)
      control_tags.push(123)
    }
    "5" => control_tags.push(58)
    _ => ()
  }
  for tag in control_tags {
    if number_of_tag(input.fields, tag) > 1 {
      return Err(
        session_error(
          InvalidSessionField,
          tag,
          "session control fields must not be repeated",
        ),
      )
    }
  }
  // Keep minimal, unaddressed simulations usable. Only an accepted input
  // may bind a session; an out-of-order message can still receive a reply.
  let original = state
  let state = match (session_field(input, 49), session_field(input, 56)) {
    (None, None) => original
    (None, Some(_)) =>
      return Err(session_error(MissingSessionField, 49, "missing SenderCompID"))
    (Some(_), None) =>
      return Err(session_error(MissingSessionField, 56, "missing TargetCompID"))
    (Some(sender), Some(target)) =>
      if original.outbound_comp_ids is Some((local_id, peer)) {
        if sender != peer {
          return Err(
            session_error(InvalidSessionField, 49, "unexpected SenderCompID"),
          )
        }
        if target != local_id {
          return Err(
            session_error(InvalidSessionField, 56, "unexpected TargetCompID"),
          )
        }
        original
      } else {
        { ..original, outbound_comp_ids: Some((target, sender)), }
      }
  }
  let seq = match session_int(input, 34) {
    Some(value) if value > 0 => value
    _ =>
      return Err(
        session_error(
          InvalidSessionField,
          34,
          "MsgSeqNum must be a positive integer",
        ),
      )
  }
  let sending_time = session_field(input, 52)
  if sending_time is Some(sent) && !is_utc_timestamp(sent) {
    return Err(session_error(InvalidSessionField, 52, "invalid SendingTime"))
  }
  match session_field(input, 43) {
    None if session_field(input, 122) is Some(_) =>
      return Err(
        session_error(
          InvalidSessionField,
          122,
          "OrigSendingTime requires PossDupFlag=Y",
        ),
      )
    None => ()
    Some("N") if session_field(input, 122) is Some(_) =>
      return Err(
        session_error(
          InvalidSessionField,
          122,
          "OrigSendingTime requires PossDupFlag=Y",
        ),
      )
    Some("N") => ()
    Some("Y") =>
      match session_field(input, 122) {
        Some(value) if is_utc_timestamp(value) =>
          if sending_time is Some(sent) && timestamp_after(value, sent) {
            return Err(
              session_error(
                InvalidSessionField,
                122,
                "OrigSendingTime is later than SendingTime",
              ),
            )
          }
        _ =>
          return Err(
            session_error(
              InvalidSessionField,
              122,
              "PossDupFlag=Y requires a valid OrigSendingTime",
            ),
          )
      }
    Some(_) =>
      return Err(
        session_error(InvalidSessionField, 43, "PossDupFlag must be Y or N"),
      )
  }
  if msg_type != "A" && state.status is AwaitingLogon {
    return Err(
      session_error(
        InvalidTransition,
        35,
        "Logon must establish the session before other messages",
      ),
    )
  }
  // FIX Session Layer 4.8.7: a retransmitted control message can occupy
  // a sequence number but cannot start/stop the session or answer a probe.
  // Reject and application messages can be retransmitted. SequenceReset
  // has its own recovery semantics, including Reset with PossDupFlag=Y.
  let replay = session_field(input, 43) == Some("Y")
  let sequence_only = match msg_type {
    "0" | "1" | "2" | "5" | "A" => replay
    _ => false
  }
  if sequence_only && state.status is AwaitingLogon {
    return Ok(session_transition(original, false, [DuplicateIgnored(seq)]))
  }
  if msg_type == "A" && !sequence_only && state.status is Active {
    return Err(
      session_error(InvalidTransition, 35, "Logon is already complete"),
    )
  }
  let reset_logon = if msg_type == "A" && !sequence_only {
    let reset_count = number_of_tag(input.fields, 141)
    if reset_count > 1 {
      return Err(
        session_error(
          InvalidSessionField,
          141,
          "Logon must not repeat ResetSeqNumFlag",
        ),
      )
    }
    match session_field(input, 141) {
      None | Some("N") => false
      Some("Y") => {
        if seq != 1 {
          return Err(
            session_error(
              InvalidReset,
              141,
              "ResetSeqNumFlag Logon must use sequence number 1",
            ),
          )
        }
        true
      }
      Some(_) =>
        return Err(
          session_error(
            InvalidSessionField,
            141,
            "ResetSeqNumFlag must be Y or N",
          ),
        )
    }
  } else {
    false
  }
  if msg_type == "4" {
    let gap_fill = match reset_mode(input) {
      Ok(mode) => mode
      Err(e) => return Err(e)
    }
    // A response to a later, overlapping request can start in an already
    // filled prefix. Only its as-yet-uncovered suffix may advance the cursor.
    if gap_fill && replay && seq < state.next_inbound_seq {
      let target = match reset_target(input, seq) {
        Ok(value) => value
        Err(e) => return Err(e)
      }
      if target <= state.next_inbound_seq {
        return Ok(session_transition(original, false, [DuplicateIgnored(seq)]))
      }
      let next = { ..state, next_inbound_seq: target, }
      return Ok(session_transition(next, true, [SequenceAdvanced(target)]))
    }
    if !gap_fill {
      let new_seq = match reset_target(input, state.next_inbound_seq) {
        Ok(n) => n
        Err(e) => return Err(e)
      }
      let next = with_sequences(
        state,
        new_seq,
        state.next_outbound_seq,
        state.status,
        state.heartbeat_seconds,
        state.pending_test_request,
      )
      return Ok(session_transition(next, true, [SequenceAdvanced(new_seq)]))
    }
  }
  if !reset_logon && seq < state.next_inbound_seq {
    if replay {
      return Ok(session_transition(original, false, [DuplicateIgnored(seq)]))
    }
    return Err(
      session_error(
        UnexpectedSequence,
        34,
        "message sequence is older than the next expected value",
      ),
    )
  }
  let gap = !reset_logon && seq > state.next_inbound_seq
  if gap && (msg_type != "A" || sequence_only) {
    let actions : Array[SessionAction] = []
    // FIX Session Layer 4.8.8: service crossed requests first. Recover
    // through the peer's latest output, including its already handled
    // request, so neither side has to execute that request twice.
    let end_seq = if msg_type == "2" && !sequence_only {
      match requested_range(input) {
        Ok(action) => actions.push(action)
        Err(e) => return Err(e)
      }
      0
    } else {
      seq - 1
    }
    let (request, next_outbound) = match
      outgoing(state, "2", [
        { tag: 7, value: state.next_inbound_seq.to_string(), },
        { tag: 16, value: end_seq.to_string(), },
      ]) {
      Ok(pair) => pair
      Err(e) => return Err(e)
    }
    let next = { ..original, next_outbound_seq: next_outbound, }
    actions.push(SendMessage(request))
    return Ok(session_transition(next, false, actions))
  }
  if seq == 2_147_483_647 {
    return Err(
      session_error(InvalidSessionField, 34, "inbound sequence exhausted"),
    )
  }
  if sequence_only {
    let next = { ..original, next_inbound_seq: seq + 1, }
    return Ok(session_transition(next, true, []))
  }
  let next_inbound = if reset_logon {
    2
  } else if gap {
    state.next_inbound_seq
  } else {
    seq + 1
  }
  match msg_type {
    "A" => {
      let encrypt_method_count = number_of_tag(input.fields, 98)
      if encrypt_method_count == 0 {
        return Err(
          session_error(
            MissingSessionField,
            98,
            "Logon must contain exactly one EncryptMethod",
          ),
        )
      }
      if encrypt_method_count > 1 {
        return Err(
          session_error(
            InvalidSessionField,
            98,
            "Logon must not repeat EncryptMethod",
          ),
        )
      }
      match session_int(input, 98) {
        Some(0) => ()
        Some(_) =>
          return Err(
            session_error(
              InvalidSessionField,
              98,
              "only EncryptMethod NONE_OTHER (0) is supported",
            ),
          )
        None =>
          return Err(
            session_error(
              InvalidSessionField,
              98,
              "EncryptMethod must be a nonnegative integer",
            ),
          )
      }
      let heartbeat = match session_int(input, 108) {
        Some(value) if value > 0 && value <= 86_400 => value
        _ =>
          return Err(
            session_error(
              InvalidSessionField,
              108,
              "Logon HeartBtInt must be between 1 and 86400",
            ),
          )
      }
      let initial_outbound = if reset_logon {
        1
      } else {
        state.next_outbound_seq
      }
      let base = with_sequences(
        state,
        next_inbound,
        initial_outbound,
        Active,
        heartbeat,
        None,
      )
      let reply_fields : Array[Field] = [
        { tag: 98, value: "0", },
        { tag: 108, value: heartbeat.to_string(), },
      ]
      if reset_logon {
        reply_fields.push({ tag: 141, value: "Y", })
      }
      let (reply, next_outbound) = match outgoing(base, "A", reply_fields) {
        Ok(pair) => pair
        Err(e) => return Err(e)
      }
      let next = with_sequences(
        base,
        next_inbound,
        next_outbound,
        Active,
        heartbeat,
        None,
      )
      if gap {
        // Confirm the handshake before requesting recovery. Include the high
        // Logon itself so the sender can skip it with a final GapFill.
        let recovery = match
          send_resend_request(next, state.next_inbound_seq, seq) {
          Ok(value) => value
          Err(e) => return Err(e)
        }
        Ok(
          session_transition(
            recovery.state,
            true,
            [SessionEstablished, SendMessage(reply), ..recovery.actions],
          ),
        )
      } else {
        Ok(
          session_transition(next, true, [
            SessionEstablished,
            SendMessage(reply),
          ]),
        )
      }
    }
    "0" => {
      let pending = match state.pending_test_request {
        Some(request_id) if session_field(input, 112) == Some(request_id) =>
          None
        other => other
      }
      let next = with_sequences(
        state,
        next_inbound,
        state.next_outbound_seq,
        state.status,
        state.heartbeat_seconds,
        pending,
      )
      Ok(session_transition(next, true, []))
    }
    "1" => {
      let request_id = match session_field(input, 112) {
        Some(value) => value
        None =>
          return Err(
            session_error(
              MissingSessionField,
              112,
              "TestRequest requires TestReqID",
            ),
          )
      }
      let base = with_sequences(
        state,
        next_inbound,
        state.next_outbound_seq,
        state.status,
        state.heartbeat_seconds,
        state.pending_test_request,
      )
      let (reply, next_outbound) = match
        make_send_action(base, "0", [{ tag: 112, value: request_id, }]) {
        Ok(pair) => pair
        Err(e) => return Err(e)
      }
      let next = with_sequences(
        base,
        next_inbound,
        next_outbound,
        base.status,
        base.heartbeat_seconds,
        base.pending_test_request,
      )
      Ok(session_transition(next, true, [reply]))
    }
    "2" => {
      let action = match requested_range(input) {
        Ok(action) => action
        Err(e) => return Err(e)
      }
      let next = with_sequences(
        state,
        next_inbound,
        state.next_outbound_seq,
        state.status,
        state.heartbeat_seconds,
        state.pending_test_request,
      )
      Ok(session_transition(next, true, [action]))
    }
    "4" => {
      let new_seq = match reset_target(input, state.next_inbound_seq) {
        Ok(n) => n
        Err(e) => return Err(e)
      }
      let next = with_sequences(
        state,
        new_seq,
        state.next_outbound_seq,
        state.status,
        state.heartbeat_seconds,
        state.pending_test_request,
      )
      Ok(session_transition(next, true, [SequenceAdvanced(new_seq)]))
    }
    "5" => {
      let base = with_sequences(
        state,
        next_inbound,
        state.next_outbound_seq,
        Terminated,
        state.heartbeat_seconds,
        None,
      )
      let response_needed = state.status is Active
      if response_needed {
        let (reply, next_outbound) = match make_send_action(base, "5", []) {
          Ok(pair) => pair
          Err(e) => return Err(e)
        }
        let next = with_sequences(
          base,
          next_inbound,
          next_outbound,
          Terminated,
          base.heartbeat_seconds,
          None,
        )
        Ok(session_transition(next, true, [PeerLoggedOut, reply]))
      } else {
        Ok(session_transition(base, true, [PeerLoggedOut]))
      }
    }
    "3" => {
      let referenced = match session_int(input, 45) {
        Some(n) if n > 0 => Some(n)
        _ =>
          return Err(
            session_error(
              InvalidSessionField,
              45,
              "Reject requires a positive RefSeqNum",
            ),
          )
      }
      let next = with_sequences(
        state,
        next_inbound,
        state.next_outbound_seq,
        state.status,
        state.heartbeat_seconds,
        state.pending_test_request,
      )
      Ok(session_transition(next, true, [PeerRejected(referenced)]))
    }
    _ => {
      let next = with_sequences(
        state,
        next_inbound,
        state.next_outbound_seq,
        state.status,
        state.heartbeat_seconds,
        state.pending_test_request,
      )
      Ok(session_transition(next, true, [DeliverApplication(input)]))
    }
  }
}
