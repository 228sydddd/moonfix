///|
test "empty Data is not a one-octet NUL" {
  let body = "35=A\u{1}95=0\u{1}96=\u{1}141=N\u{1}"
  assert_true(@moonfix.data_fields(96, b"") is Err(_))
  assert_true(
    @moonfix.parse_message(frame(body))
    is Err({ kind: @moonfix.InvalidField, .. }),
  )
  let msg = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "A", },
    { tag: 95, value: "0", },
    { tag: 96, value: "", },
  ])
  assert_true(
    @moonfix.encode_bytes(msg) is Err({ kind: @moonfix.InvalidField, .. }),
  )
  assert_true(@moonfix.data_fields(96, b"\x00") is Ok(_))
}

///|
fn party_roles(field_required~ : Bool) -> @moonfix.Dictionary {
  let d = party_dictionary()
  d.fields.push({
    ..d.fields[2],
    tag: 452,
    name: "PartyRole",
    required: field_required,
  })
  let msg = d.messages[0]
  msg.allowed_tags.push(452)
  msg.groups[0].member_tags.push(452)
  if !field_required {
    msg.required_tags.push(452)
  }
  d
}

///|
test "each present party needs its own required role; the whole group may be absent" {
  for field_required in [false, true] {
    let d = party_roles(field_required~)
    assert_true(@moonfix.validate_dictionary(d).is_empty())
    let m = @moonfix.message("FIX.4.4", [{ tag: 35, value: "D", }])
    assert_true(@moonfix.validate_message(d, m).valid)
    m.fields.push({ tag: 453, value: "2", })
    m.fields.push({ tag: 448, value: "A", })
    m.fields.push({ tag: 452, value: "1", })
    m.fields.push({ tag: 448, value: "B", })
    let report = @moonfix.validate_message(d, m)
    assert_false(report.valid)
    assert_true(
      report.issues.any(i => {
        i.code is @moonfix.MissingRequiredField &&
        i.tag == 452 &&
        i.field_index == 4
      }),
    )
    m.fields.push({ tag: 452, value: "2", })
    assert_true(@moonfix.validate_message(d, m).valid)
  }
}

///|
fn waiting() -> @moonfix.SessionState {
  @moonfix.new_session_state("FIX.4.4", 1, 1).unwrap()
}

///|
fn live() -> @moonfix.SessionState {
  @moonfix.apply_inbound(waiting(), logon_message("1")).unwrap().state
}

///|
test "Logon response precedes recovery and GapFill closes the requested range" {
  assert_true(
    @moonfix.apply_inbound(waiting(), heartbeat_message("3", None))
    is Err({ tag: 35, .. }),
  )
  let tr = @moonfix.apply_inbound(waiting(), logon_message("3")).unwrap()
  assert_true(tr.accepted)
  assert_eq(tr.state.next_inbound_seq, 1)
  assert_eq(tr.state.next_outbound_seq, 3)
  guard tr.actions
    is [
      @moonfix.SessionEstablished,
      @moonfix.SendMessage(reply),
      @moonfix.SendMessage(req),
    ] else {
    fail("expected ordered Logon and recovery")
  }
  assert_eq(reply.fields[0].value, "A")
  assert_eq(req.fields[0].value, "2")
  assert_true(req.fields.any(f => f.tag == 7 && f.value == "1"))
  assert_true(req.fields.any(f => f.tag == 16 && f.value == "3"))
  let gap = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "4", },
    { tag: 34, value: "1", },
    { tag: 123, value: "Y", },
    { tag: 36, value: "4", },
  ])
  let recovered = @moonfix.apply_inbound(tr.state, gap).unwrap().state
  assert_eq(recovered.next_inbound_seq, 4)
  assert_true(
    @moonfix.apply_inbound(recovered, heartbeat_message("4", None)).unwrap().accepted,
  )
  assert_true(@moonfix.apply_inbound(recovered, logon_message("5")) is Err(_))
}

///|
test "invalid outbound actions do not consume a sequence or terminate the session" {
  let s = live()
  let id = "a\u{1}b"
  assert_true(@moonfix.new_session_state(id, 1, 1) is Err(_))
  assert_true(@moonfix.start_test_request(s, id) is Err(_))
  assert_true(@moonfix.send_heartbeat(s, test_request_id=Some(id)) is Err(_))
  assert_true(@moonfix.send_logout(s, text=Some("\u{4e2d}")) is Err(_))
  assert_eq(@moonfix.send_heartbeat(s).unwrap().state.next_outbound_seq, 3)
}

///|
test "Reject references exactly one positive sequence" {
  let s = live()
  let m = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "3", },
    { tag: 34, value: "2", },
  ])
  assert_true(@moonfix.apply_inbound(s, m) is Err({ tag: 45, .. }))
  m.fields.push({ tag: 45, value: "0", })
  for value in ["0", "-2", "x", "2147483648"] {
    m.fields[2] = { tag: 45, value, }
    assert_true(@moonfix.apply_inbound(s, m) is Err({ tag: 45, .. }))
  }
  m.fields[2] = { tag: 45, value: "1", }
  assert_true(
    @moonfix.apply_inbound(s, m).unwrap().actions
    is [@moonfix.PeerRejected(Some(1))],
  )
  m.fields.push({ tag: 45, value: "2", })
  assert_true(@moonfix.apply_inbound(s, m) is Err({ tag: 45, .. }))
}

///|
test "audit respects both SequenceReset modes, refuses bad targets and preserves direction" {
  let initial = capture_test_message(1)
  for mode in ["Y", "N", ""] {
    let extra : Array[@moonfix.Field] = [{ tag: 36, value: "5", }]
    if mode != "" {
      extra.push({ tag: 123, value: mode, })
    }
    let prefix = initial +
      capture_test_message(
        if mode == "Y" {
          2
        } else {
          90
        },
        message_type="4",
        extra~,
      )
    assert_true(
      @moonfix.audit_capture(prefix + capture_test_message(5)).findings.is_empty(),
    )
    let a = @moonfix.audit_capture(prefix + capture_test_message(3))
    assert_true(
      a.findings
      is [
        {
          code: @moonfix.CaptureOutOfOrderSequence,
          expected_sequence: Some(5),
          ..
        },
      ],
    )
  }
  for n in ["2", "x", "0"] {
    let bad = capture_test_message(2, message_type="4", extra=[
      { tag: 36, value: n, },
    ])
    let a = @moonfix.audit_capture(initial + bad + capture_test_message(2))
    assert_true(a.findings is [{ code: @moonfix.CaptureFramingError, .. }])
  }
}

///|
test "padded numeric reset works and CRLF is not part of the error" {
  let reset = frame(
    "35=A\u{1}49=BUY\u{1}56=SELL\u{1}34=0001\u{1}98=0\u{1}108=30\u{1}141=Y\u{1}",
  )
  let prefix = capture_test_message(90) + reset + "\r\n"
  for suffix in ["", capture_test_message(2)] {
    let audit = @moonfix.audit_capture(prefix + "BAD" + suffix)
    assert_true(audit.records[1].reset_sequence_numbers)
    assert_eq(audit.findings.length(), 1)
    assert_eq(audit.findings[0].byte_offset, prefix.length())
  }
}
