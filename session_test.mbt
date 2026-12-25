///|
fn logon_message(seq : String) -> @moonfix.Message {
  @moonfix.message("FIX.4.4", [
    { tag: 35, value: "A", },
    { tag: 34, value: seq, },
    { tag: 98, value: "0", },
    { tag: 108, value: "30", },
  ])
}

///|
fn heartbeat_message(seq : String, id : String?) -> @moonfix.Message {
  let fields : Array[@moonfix.Field] = [
    { tag: 35, value: "0", },
    { tag: 34, value: seq, },
  ]
  match id {
    Some(value) => fields.push({ tag: 112, value, })
    None => ()
  }
  @moonfix.message("FIX.4.4", fields)
}

///|
test "session reducer establishes logon and answers test requests" {
  let state = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let established = match @moonfix.apply_inbound(state, logon_message("1")) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  assert_true(established.accepted)
  assert_true(established.state.status is @moonfix.Active)
  assert_eq(established.state.next_inbound_seq, 2)
  assert_eq(established.state.next_outbound_seq, 2)
  assert_true(established.actions[0] is @moonfix.SessionEstablished)
  let test_request = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "1", },
    { tag: 34, value: "2", },
    { tag: 112, value: "ping-1", },
  ])
  let answered = match @moonfix.apply_inbound(established.state, test_request) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  assert_eq(answered.state.next_inbound_seq, 3)
  assert_true(answered.actions[0] is @moonfix.SendMessage(_))
  let probe = match @moonfix.start_test_request(answered.state, "probe-1") {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let pong = match
    @moonfix.apply_inbound(probe.state, heartbeat_message("3", Some("probe-1"))) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  assert_true(pong.state.pending_test_request is None)
}

///|
test "Logon ResetSeqNumFlag resets both directions before sequence checks" {
  let stale = match @moonfix.new_session_state("FIX.4.4", 13, 27) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let reset_logon = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "A", },
    { tag: 34, value: "1", },
    { tag: 98, value: "0", },
    { tag: 108, value: "30", },
    { tag: 141, value: "Y", },
  ])
  let transition = match @moonfix.apply_inbound(stale, reset_logon) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  assert_eq(transition.state.next_inbound_seq, 2)
  assert_eq(transition.state.next_outbound_seq, 2)
  let response = match transition.actions[1] {
    @moonfix.SendMessage(message) => message
    _ => fail("Logon response must be sent after establishment")
  }
  assert_eq(response.fields[1].value, "1")
  assert_true(response.fields.any(f => f.tag == 141 && f.value == "Y"))
}

///|
test "Logon ResetSeqNumFlag rejects invalid and repeated values" {
  let state = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let invalid = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "A", },
    { tag: 34, value: "1", },
    { tag: 98, value: "0", },
    { tag: 108, value: "30", },
    { tag: 141, value: "X", },
  ])
  match @moonfix.apply_inbound(state, invalid) {
    Ok(_) => fail("ResetSeqNumFlag must be Y or N")
    Err(error) => assert_eq(error.tag, 141)
  }
  let duplicate = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "A", },
    { tag: 34, value: "1", },
    { tag: 98, value: "0", },
    { tag: 108, value: "30", },
    { tag: 141, value: "Y", },
    { tag: 141, value: "N", },
  ])
  match @moonfix.apply_inbound(state, duplicate) {
    Ok(_) => fail("ResetSeqNumFlag must not be repeated")
    Err(error) => assert_eq(error.tag, 141)
  }
}

///|
test "session reducer emits resend request for a gap without advancing inbound state" {
  let state = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let invalid_logon = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "A", },
    { tag: 34, value: "3", },
    { tag: 108, value: "30", },
  ])
  assert_true(
    @moonfix.apply_inbound(state, invalid_logon) is Err({ tag: 98, .. }),
  )
  let state = @moonfix.apply_inbound(state, logon_message("1")).unwrap().state
  let gap = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "0", },
    { tag: 34, value: "3", },
  ])
  let transition = match @moonfix.apply_inbound(state, gap) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  assert_true(!transition.accepted)
  assert_eq(transition.state.next_inbound_seq, 2)
  guard transition.actions[0] is @moonfix.SendMessage(request) else {
    fail("missing request")
  }
  assert_eq(request.fields[0].value, "2")
  assert_eq(request.fields[2].value, "2")
  assert_eq(request.fields[3].value, "2")
}

///|
test "session reducer ignores a valid duplicate and applies sequence reset" {
  let initial = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let state = match @moonfix.apply_inbound(initial, logon_message("1")) {
    Ok(value) => value.state
    Err(error) => fail(error.detail)
  }
  let duplicate = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "0", },
    { tag: 34, value: "1", },
    { tag: 43, value: "Y", },
    { tag: 122, value: "20261124-12:00:00", },
  ])
  let ignored = match @moonfix.apply_inbound(state, duplicate) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  assert_true(ignored.actions[0] is @moonfix.DuplicateIgnored(1))
  let reset = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "4", },
    { tag: 34, value: "2", },
    { tag: 36, value: "9", },
    { tag: 123, value: "Y", },
  ])
  let advanced = match @moonfix.apply_inbound(state, reset) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  assert_eq(advanced.state.next_inbound_seq, 9)
}

///|
test "reset mode ignores MsgSeqNum while gap fill follows session ordering" {
  let initial = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let active = match @moonfix.apply_inbound(initial, logon_message("1")) {
    Ok(value) => value.state
    Err(error) => fail(error.detail)
  }
  let reset = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "4", },
    { tag: 34, value: "40", },
    { tag: 36, value: "8", },
    { tag: 123, value: "N", },
  ])
  let reset_result = match @moonfix.apply_inbound(active, reset) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  assert_true(reset_result.accepted)
  assert_eq(reset_result.state.next_inbound_seq, 8)

  let gap_fill_gap = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "4", },
    { tag: 34, value: "40", },
    { tag: 36, value: "8", },
    { tag: 123, value: "Y", },
  ])
  let gap_result = match @moonfix.apply_inbound(active, gap_fill_gap) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  assert_true(!gap_result.accepted)
  assert_eq(gap_result.state.next_inbound_seq, 2)
  assert_true(gap_result.actions[0] is @moonfix.SendMessage(_))
}

///|
test "sequence reset rejects a NewSeqNo that does not move forward" {
  let initial = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let active = match @moonfix.apply_inbound(initial, logon_message("1")) {
    Ok(value) => value.state
    Err(error) => fail(error.detail)
  }
  let reset = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "4", },
    { tag: 34, value: "40", },
    { tag: 36, value: "2", },
  ])
  match @moonfix.apply_inbound(active, reset) {
    Ok(_) => fail("reset mode must advance beyond the next expected sequence")
    Err(error) => assert_true(error.kind is @moonfix.InvalidReset)
  }
}

///|
test "session reducer terminates on logout and rejects invalid logon heartbeat" {
  let state = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let invalid = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "A", },
    { tag: 34, value: "1", },
    { tag: 98, value: "0", },
    { tag: 108, value: "0", },
  ])
  match @moonfix.apply_inbound(state, invalid) {
    Ok(_) => fail("zero heartbeat must be rejected")
    Err(error) => assert_true(error.kind is @moonfix.InvalidSessionField)
  }
  let missing_encrypt_method = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "A", },
    { tag: 34, value: "1", },
    { tag: 108, value: "30", },
  ])
  match @moonfix.apply_inbound(state, missing_encrypt_method) {
    Ok(_) => fail("Logon without EncryptMethod must be rejected")
    Err(error) => {
      assert_true(error.kind is @moonfix.MissingSessionField)
      assert_eq(error.tag, 98)
    }
  }
  let unsupported_encrypt_method = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "A", },
    { tag: 34, value: "1", },
    { tag: 98, value: "1", },
    { tag: 108, value: "30", },
  ])
  match @moonfix.apply_inbound(state, unsupported_encrypt_method) {
    Ok(_) => fail("unsupported encrypted Logon must be rejected")
    Err(error) => {
      assert_true(error.kind is @moonfix.InvalidSessionField)
      assert_eq(error.tag, 98)
    }
  }
  let duplicate_encrypt_method = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "A", },
    { tag: 34, value: "1", },
    { tag: 98, value: "0", },
    { tag: 98, value: "0", },
    { tag: 108, value: "30", },
  ])
  match @moonfix.apply_inbound(state, duplicate_encrypt_method) {
    Ok(_) => fail("duplicate EncryptMethod must be rejected")
    Err(error) => assert_true(error.kind is @moonfix.InvalidSessionField)
  }
  let malformed_encrypt_method = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "A", },
    { tag: 34, value: "1", },
    { tag: 98, value: "none", },
    { tag: 108, value: "30", },
  ])
  match @moonfix.apply_inbound(state, malformed_encrypt_method) {
    Ok(_) => fail("non-numeric EncryptMethod must be rejected")
    Err(error) => assert_true(error.kind is @moonfix.InvalidSessionField)
  }
  let active = match @moonfix.apply_inbound(state, logon_message("1")) {
    Ok(value) => value.state
    Err(error) => fail(error.detail)
  }
  let logout = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "5", },
    { tag: 34, value: "2", },
  ])
  let ended = match @moonfix.apply_inbound(active, logout) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  assert_true(ended.state.status is @moonfix.Terminated)
  assert_true(ended.actions[0] is @moonfix.PeerLoggedOut)
}

///|
test "session reducer rejects a mismatched BeginString before consuming sequence" {
  let state = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let wrong_version = @moonfix.message("FIX.4.2", [
    { tag: 35, value: "A", },
    { tag: 34, value: "1", },
    { tag: 98, value: "0", },
    { tag: 108, value: "30", },
  ])
  match @moonfix.apply_inbound(state, wrong_version) {
    Ok(_) => fail("a different BeginString must not enter this session")
    Err(error) => {
      assert_true(error.kind is @moonfix.InvalidSessionField)
      assert_eq(error.tag, 8)
    }
  }
  assert_eq(state.next_inbound_seq, 1)
}

///|
test "send_logout emits a sequenced Logout and terminates local state" {
  let initial = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let active = match @moonfix.apply_inbound(initial, logon_message("1")) {
    Ok(value) => value.state
    Err(error) => fail(error.detail)
  }
  let transition = match
    @moonfix.send_logout(active, text=Some("maintenance")) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  assert_true(transition.state.status is @moonfix.Terminated)
  assert_eq(transition.state.next_outbound_seq, active.next_outbound_seq + 1)
  let logout = match transition.actions[0] {
    @moonfix.SendMessage(message) => message
    _ => fail("send_logout must produce a Logout message")
  }
  assert_eq(logout.fields[0].value, "5")
  assert_eq(logout.fields[1].value, active.next_outbound_seq.to_string())
  assert_eq(logout.fields[2].tag, 58)
  assert_eq(logout.fields[2].value, "maintenance")
}

///|
test "send_heartbeat emits an active-session message with optional TestReqID" {
  let initial = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let active = match @moonfix.apply_inbound(initial, logon_message("1")) {
    Ok(value) => value.state
    Err(error) => fail(error.detail)
  }
  let transition = match
    @moonfix.send_heartbeat(active, test_request_id=Some("probe-7")) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let heartbeat = match transition.actions[0] {
    @moonfix.SendMessage(message) => message
    _ => fail("send_heartbeat must produce a Heartbeat")
  }
  assert_eq(heartbeat.fields[0].value, "0")
  assert_eq(heartbeat.fields[1].value, active.next_outbound_seq.to_string())
  assert_eq(heartbeat.fields[2].tag, 112)
  assert_eq(heartbeat.fields[2].value, "probe-7")
  assert_eq(transition.state.next_outbound_seq, active.next_outbound_seq + 1)
}

///|
test "send_heartbeat rejects inactive sessions and empty TestReqID" {
  let initial = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  match @moonfix.send_heartbeat(initial) {
    Ok(_) => fail("Heartbeat must require an active session")
    Err(error) => assert_true(error.kind is @moonfix.InvalidTransition)
  }
  let active = match @moonfix.apply_inbound(initial, logon_message("1")) {
    Ok(value) => value.state
    Err(error) => fail(error.detail)
  }
  match @moonfix.send_heartbeat(active, test_request_id=Some("")) {
    Ok(_) => fail("an explicitly empty TestReqID must be rejected")
    Err(error) => assert_eq(error.tag, 112)
  }
}

///|
test "send_resend_request emits inclusive and open-ended ranges" {
  let initial = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let active = match @moonfix.apply_inbound(initial, logon_message("1")) {
    Ok(value) => value.state
    Err(error) => fail(error.detail)
  }
  let transition = match @moonfix.send_resend_request(active, 4, 0) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let request = match transition.actions[0] {
    @moonfix.SendMessage(message) => message
    _ => fail("send_resend_request must produce a message")
  }
  assert_eq(request.fields[0].value, "2")
  assert_eq(request.fields[2].tag, 7)
  assert_eq(request.fields[2].value, "4")
  assert_eq(request.fields[3].tag, 16)
  assert_eq(request.fields[3].value, "0")
  assert_eq(transition.state.next_outbound_seq, active.next_outbound_seq + 1)
}

///|
test "send_resend_request rejects invalid ranges and inactive sessions" {
  let initial = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  match @moonfix.send_resend_request(initial, 1, 0) {
    Ok(_) => fail("ResendRequest must require an active session")
    Err(error) => assert_true(error.kind is @moonfix.InvalidTransition)
  }
  let active = match @moonfix.apply_inbound(initial, logon_message("1")) {
    Ok(value) => value.state
    Err(error) => fail(error.detail)
  }
  match @moonfix.send_resend_request(active, 0, 1) {
    Ok(_) => fail("BeginSeqNo must be positive")
    Err(error) => assert_eq(error.tag, 7)
  }
  match @moonfix.send_resend_request(active, 5, 4) {
    Ok(_) => fail("EndSeqNo cannot precede BeginSeqNo")
    Err(error) => assert_eq(error.tag, 7)
  }
}

///|
test "send_logout rejects inactive sessions and empty reason text" {
  let initial = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  match @moonfix.send_logout(initial) {
    Ok(_) => fail("Logout must require an active session")
    Err(error) => assert_true(error.kind is @moonfix.InvalidTransition)
  }
  let active = match @moonfix.apply_inbound(initial, logon_message("1")) {
    Ok(value) => value.state
    Err(error) => fail(error.detail)
  }
  match @moonfix.send_logout(active, text=Some("")) {
    Ok(_) => fail("provided empty reason text must be rejected")
    Err(error) => assert_eq(error.tag, 58)
  }
}

///|
test "session reducer rejects repeated control fields" {
  let initial = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let active = match @moonfix.apply_inbound(initial, logon_message("1")) {
    Ok(value) => value.state
    Err(error) => fail(error.detail)
  }
  let ambiguous_duplicate = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "0", },
    { tag: 34, value: "1", },
    { tag: 43, value: "Y", },
    { tag: 122, value: "20261125-12:00:00", },
    { tag: 122, value: "20261125-12:00:01", },
  ])
  match @moonfix.apply_inbound(active, ambiguous_duplicate) {
    Ok(_) => fail("duplicate OrigSendingTime must not be accepted as a replay")
    Err(error) => {
      assert_true(error.kind is @moonfix.InvalidSessionField)
      assert_eq(error.tag, 122)
    }
  }
  let duplicate_resend_range = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "2", },
    { tag: 34, value: "2", },
    { tag: 7, value: "1", },
    { tag: 7, value: "2", },
    { tag: 16, value: "0", },
  ])
  match @moonfix.apply_inbound(active, duplicate_resend_range) {
    Ok(_) => fail("duplicate ResendRequest range fields must be rejected")
    Err(error) => assert_eq(error.tag, 7)
  }
}

///|
test "session replay headers require a valid OrigSendingTime only with PossDupFlag Y" {
  let initial = match @moonfix.new_session_state("FIX.4.4", 1, 1) {
    Ok(value) => value
    Err(error) => fail(error.detail)
  }
  let cases : Array[Array[@moonfix.Field]] = [
    [@moonfix.Field::{ tag: 43, value: "Y", }],
    [
      @moonfix.Field::{ tag: 43, value: "N", },
      @moonfix.Field::{ tag: 122, value: "20261125-12:00:00", },
    ],
    [@moonfix.Field::{ tag: 43, value: "X", }],
    [
      @moonfix.Field::{ tag: 43, value: "Y", },
      @moonfix.Field::{ tag: 122, value: "not-a-timestamp", },
    ],
  ]
  for fields in cases {
    let message = @moonfix.message(
      "FIX.4.4",
      [
        @moonfix.Field::{ tag: 35, value: "0", },
        @moonfix.Field::{ tag: 34, value: "1", },
        ..fields,
      ],
    )
    match @moonfix.apply_inbound(initial, message) {
      Ok(_) => fail("invalid PossDupFlag/OrigSendingTime pair must be rejected")
      Err(error) => assert_true(error.kind is @moonfix.InvalidSessionField)
    }
  }
}

///|
test "large sequence numbers do not wrap or hit a framing limit" {
  let s = @moonfix.new_session_state("FIX.4.4", 50000001, 1).unwrap()
  let t = @moonfix.apply_inbound(s, logon_message("50000001")).unwrap()
  assert_eq(t.state.next_inbound_seq, 50000002)
}

///|
test "refuse sequence exhaustion rather than emitting negative numbers" {
  let s = @moonfix.new_session_state("FIX.4.4", 1, 2147483647).unwrap()
  assert_true(@moonfix.apply_inbound(s, logon_message("1")) is Err(_))
}

///|
test "inbound cannot deliver a wire-invalid message or advance state on it" {
  let s = @moonfix.new_session_state("FIX.4.4", 1, 1).unwrap()
  let active = @moonfix.apply_inbound(s, logon_message("1")).unwrap().state
  let invalid = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 34, value: "2", },
    { tag: 95, value: "3", },
    { tag: 96, value: "AB", },
  ])
  assert_true(@moonfix.encode_bytes(invalid) is Err(_))
  assert_true(@moonfix.apply_inbound(active, invalid) is Err(_))
}

///|
test "inbound must reject empty message type rather than DeliverApplication" {
  let s = @moonfix.new_session_state("FIX.4.4", 1, 1).unwrap()
  let active = @moonfix.apply_inbound(s, logon_message("1")).unwrap().state
  let m = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "", },
    { tag: 34, value: "2", },
  ])
  assert_true(@moonfix.encode_bytes(m) is Err(_))
  assert_true(@moonfix.apply_inbound(active, m) is Err(_))
}

///|
test "a misplaced MsgType must not establish a session" {
  let s = @moonfix.new_session_state("FIX.4.4", 1, 1).unwrap()
  let m = @moonfix.message("FIX.4.4", [
    { tag: 34, value: "1", },
    { tag: 35, value: "A", },
    { tag: 98, value: "0", },
    { tag: 108, value: "30", },
  ])
  assert_true(@moonfix.encode_bytes(m) is Err(_))
  assert_true(@moonfix.apply_inbound(s, m) is Err(_))
}

///|
test "reject malformed fields before gap, reset, or delivery; allow binary Data" {
  let s = @moonfix.new_session_state("FIX.4.4", 1, 1).unwrap()
  let active = @moonfix.apply_inbound(s, logon_message("1")).unwrap().state
  for (kind, seq) in [("D", "2"), ("D", "9"), ("4", "2"), ("5", "2")] {
    let m = @moonfix.message("FIX.4.4", [
      { tag: 35, value: kind, },
      { tag: 34, value: seq, },
    ])
    if kind == "4" {
      m.fields.push({ tag: 36, value: "10", })
    }
    for tag in [0, 8, 9, 10, 96, 58] {
      let bad = @moonfix.message(
        "FIX.4.4",
        [..m.fields, { tag, value: "A\u{1}B", }],
      )
      assert_true(
        @moonfix.apply_inbound(active, bad)
        is Err({ kind: @moonfix.InvalidSessionField, .. }),
      )
    }
  }
  let pair = @moonfix.data_fields(96, b"\x00\x01\xff").unwrap()
  let good = @moonfix.message(
    "FIX.4.4",
    [{ tag: 35, value: "D", }, { tag: 34, value: "2", }, ..pair],
  )
  let tr = @moonfix.apply_inbound(active, good).unwrap()
  assert_eq(tr.state.next_inbound_seq, 3)
  assert_true(tr.actions is [@moonfix.DeliverApplication(_)])
}

///|
test "restored counters cannot generate an invalid recovery range or advance" {
  let s = @moonfix.new_session_state("FIX.4.4", 1, 1).unwrap()
  let active = @moonfix.apply_inbound(s, logon_message("1")).unwrap().state
  for n in [0, -1, -2147483648] {
    for
      bad in [
        { ..active, next_inbound_seq: n, },
        { ..active, next_outbound_seq: n, },
      ] {
      assert_true(
        @moonfix.apply_inbound(bad, heartbeat_message("2", None))
        is Err({ tag: 34, .. }),
      )
      assert_true(
        @moonfix.apply_inbound(bad, heartbeat_message("4", None))
        is Err({ tag: 34, .. }),
      )
      assert_true(@moonfix.send_heartbeat(bad) is Err({ tag: 34, .. }))
      assert_true(
        @moonfix.start_test_request(bad, "probe") is Err({ tag: 34, .. }),
      )
      assert_true(
        @moonfix.send_resend_request(bad, 1, 0) is Err({ tag: 34, .. }),
      )
      assert_true(@moonfix.send_logout(bad) is Err({ tag: 34, .. }))
    }
  }
  let broken = { ..active, begin_string: "\u{100}", }
  assert_true(
    @moonfix.send_heartbeat(broken, test_request_id=Some("id"))
    is Err({ tag: 8, .. }),
  )
  let valid = @moonfix.apply_inbound(active, heartbeat_message("4", None)).unwrap()
  guard valid.actions is [@moonfix.SendMessage(request)] else {
    fail("missing recovery action")
  }
  assert_eq(request.fields[2].value, "2")
  assert_eq(request.fields[3].value, "3")
  assert_eq(active.next_inbound_seq, 2)
}
