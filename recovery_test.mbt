///|
fn resent_control(
  kind : String,
  seq : Int32,
  extra : Array[@moonfix.Field],
) -> @moonfix.Message {
  let m = @moonfix.message(
    "FIX.4.4",
    [
      { tag: 35, value: kind, },
      { tag: 49, value: "CLIENT", },
      { tag: 56, value: "SERVER", },
      { tag: 34, value: seq.to_string(), },
      { tag: 43, value: "Y", },
      { tag: 52, value: "20261201-01:02:04", },
      { tag: 122, value: "20261201-01:02:00", },
      ..extra,
    ],
  )
  @moonfix.parse_bytes(@moonfix.encode_bytes(m).unwrap()).unwrap()
}

///|
test "replayed control messages consume only their sequence, never session effects" {
  let s = @moonfix.start_test_request(live(), "probe").unwrap().state
  for kind in ["0", "1", "2", "5", "A"] {
    let fields : Array[@moonfix.Field] = match kind {
      "0" | "1" => [{ tag: 112, value: "probe", }]
      "2" => [{ tag: 7, value: "1", }, { tag: 16, value: "0", }]
      "A" => [{ tag: 98, value: "0", }, { tag: 108, value: "42", }]
      _ => []
    }
    for n in [1, 2, 3] {
      let tr = @moonfix.apply_inbound(s, resent_control(kind, n, fields)).unwrap()
      assert_true(tr.state.status is @moonfix.Active)
      assert_eq(tr.state.heartbeat_seconds, s.heartbeat_seconds)
      assert_eq(tr.state.pending_test_request, Some("probe"))
      assert_true(tr.state.outbound_comp_ids is None)
      assert_eq(tr.accepted, n == 2)
      assert_eq(tr.state.next_inbound_seq, if n == 2 { 3 } else { 2 })
      assert_eq(tr.state.next_outbound_seq, if n == 3 { 4 } else { 3 })
      match n {
        1 => assert_true(tr.actions is [@moonfix.DuplicateIgnored(1)])
        2 => assert_true(tr.actions.is_empty())
        _ => check_session_output(tr.actions, 3, ["2"])
      }
    }
  }
  let ack = @moonfix.apply_inbound(s, heartbeat_message("2", Some("probe"))).unwrap()
  assert_true(ack.state.pending_test_request is None)
  let app = resent_control("D", 2, [{ tag: 11, value: "order", }])
  assert_true(
    @moonfix.apply_inbound(s, app).unwrap().actions
    is [@moonfix.DeliverApplication(_)],
  )
  let reject = resent_control("3", 2, [{ tag: 45, value: "1", }])
  assert_true(
    @moonfix.apply_inbound(s, reject).unwrap().actions
    is [@moonfix.PeerRejected(Some(1))],
  )
}

///|
test "historical Logon cannot establish, rebind or reset a session" {
  let m = resent_control("A", 1, [
    { tag: 98, value: "0", },
    { tag: 108, value: "30", },
    { tag: 141, value: "Y", },
  ])
  for
    s in [
      waiting(),
      @moonfix.new_session_state("FIX.4.4", 7, 9).unwrap(),
      live(),
    ] {
    let tr = @moonfix.apply_inbound(s, m).unwrap()
    assert_false(tr.accepted)
    assert_true(tr.actions is [@moonfix.DuplicateIgnored(1)])
    assert_eq(tr.state.next_inbound_seq, s.next_inbound_seq)
    assert_eq(tr.state.next_outbound_seq, s.next_outbound_seq)
    assert_true(tr.state.outbound_comp_ids is None)
    assert_eq(tr.state.status is @moonfix.Active, s.status is @moonfix.Active)
  }
}

///|
fn fill(first : Int32, after : Int32) -> @moonfix.Message {
  let m = resent_control("4", first, [
    { tag: 123, value: "Y", },
    { tag: 36, value: after.to_string(), },
  ])
  m.fields.remove(1) |> ignore
  m.fields.remove(1) |> ignore
  m
}

///|
test "crossed requests service the peer first and converge after loss on both sides" {
  // Both peers lose #2. Each peer sees the other's #3 and sends request #4.
  let a = @moonfix.send_heartbeat(live()).unwrap().state
  let b = @moonfix.send_heartbeat(live()).unwrap().state
  let mut left = @moonfix.send_heartbeat(a).unwrap()
  let mut right = @moonfix.send_heartbeat(b).unwrap()
  for step in 0..<4 {
    let from_left = left.actions[left.actions.length() - 1]
    let from_right = right.actions[right.actions.length() - 1]
    guard from_left is @moonfix.SendMessage(l) else {
      fail("missing left message")
    }
    guard from_right is @moonfix.SendMessage(r) else {
      fail("missing right message")
    }
    left = @moonfix.apply_inbound(left.state, r).unwrap()
    right = @moonfix.apply_inbound(right.state, l).unwrap()
    if step == 0 {
      continue
    }
    for tr in [left, right] {
      if step == 3 {
        assert_true(tr.actions is [@moonfix.ResendRequested(3, 0)])
        assert_true(tr.accepted)
        assert_eq(tr.state.next_inbound_seq, 7)
        assert_eq(tr.state.next_outbound_seq, 7)
      } else {
        guard tr.actions
          is [@moonfix.ResendRequested(lo, hi), @moonfix.SendMessage(req)] else {
          fail("serve before requesting")
        }
        assert_false(tr.accepted)
        assert_eq(lo, 2)
        assert_eq(hi, if step == 1 { 2 } else { 0 })
        assert_eq(req.fields[0].value, "2")
        assert_eq(req.fields[2].value, (step + 1).to_string())
        assert_eq(req.fields[3].value, "0")
      }
    }
    // Process the peer's reply before its next request. Open range ends just
    // before its newly issued request. All missing messages are administrative.
    let response = match step {
      1 => fill(2, 3)
      2 => fill(2, 6)
      _ => fill(3, 7)
    }
    left = {
      ..left,
      state: @moonfix.apply_inbound(left.state, response).unwrap().state,
    }
    right = {
      ..right,
      state: @moonfix.apply_inbound(right.state, response).unwrap().state,
    }
  }
  for s in [left.state, right.state] {
    assert_true(
      @moonfix.apply_inbound(s, heartbeat_message("7", None)).unwrap().accepted,
    )
  }
}

///|
test "invalid ResendRequest ranges cannot trigger either side of recovery" {
  for seq in ["2", "7"] {
    for
      (lo, hi, tag) in [
        ("0", "0", 7),
        ("x", "0", 7),
        ("3", "2", 16),
        ("1", "-1", 16),
        ("2", "2147483648", 16),
      ] {
      let req = @moonfix.message("FIX.4.4", [
        { tag: 35, value: "2", },
        { tag: 34, value: seq, },
        { tag: 7, value: lo, },
        { tag: 16, value: hi, },
      ])
      guard @moonfix.apply_inbound(live(), req) is Err(error) else {
        fail("accepted an invalid resend range")
      }
      assert_true(error.kind is @moonfix.InvalidSessionField)
      assert_eq(error.tag, tag)
    }
  }
}

///|
test "an omitted resend bound is missing, not a malformed number" {
  for seq in ["2", "7"] {
    for (provided, missing) in [(7, 16), (16, 7)] {
      let req = @moonfix.message("FIX.4.4", [
        { tag: 35, value: "2", },
        { tag: 34, value: seq, },
        { tag: provided, value: "1", },
      ])
      guard @moonfix.apply_inbound(live(), req) is Err(error) else {
        fail("accepted an incomplete resend range")
      }
      assert_true(error.kind is @moonfix.MissingSessionField)
      assert_eq(error.tag, missing)
    }
  }
}

///|
test "only the unseen suffix of an overlapping retransmitted GapFill can advance" {
  let s = @moonfix.apply_inbound(live(), fill(2, 5)).unwrap().state
  for after in [4, 5, 8] {
    let tr = @moonfix.apply_inbound(s, fill(3, after)).unwrap()
    assert_eq(tr.accepted, after > 5)
    assert_eq(tr.state.next_inbound_seq, if after > 5 { 8 } else { 5 })
  }
  let reset = resent_control("4", 1, [
    { tag: 36, value: "11", },
    { tag: 123, value: "N", },
  ])
  assert_eq(
    @moonfix.apply_inbound(s, reset).unwrap().state.next_inbound_seq,
    11,
  )
}

///|
test "re-submit a held application once its missing predecessor is filled" {
  let m = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 34, value: "3", },
    { tag: 11, value: "order-3", },
  ])
  let first = @moonfix.apply_inbound(live(), m).unwrap()
  assert_false(first.accepted)
  assert_true(first.actions is [@moonfix.SendMessage(_)])
  let ready = @moonfix.apply_inbound(first.state, fill(2, 3)).unwrap().state
  let tr = @moonfix.apply_inbound(ready, m).unwrap()
  assert_true(tr.actions is [@moonfix.DeliverApplication(_)])
  assert_eq(tr.state.next_inbound_seq, 4)
  assert_true(@moonfix.apply_inbound(tr.state, m) is Err(_))
}
