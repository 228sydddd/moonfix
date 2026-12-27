///|
fn capture_test_message(
  seq : Int32,
  extra~ : Array[@moonfix.Field] = [],
  sender~ : String = "BUY",
  message_type~ : String = "0",
) -> String {
  let fields = [
    @moonfix.Field::{ tag: 35, value: message_type, },
    @moonfix.Field::{ tag: 49, value: sender, },
    @moonfix.Field::{ tag: 56, value: "SELL", },
    @moonfix.Field::{ tag: 34, value: seq.to_string(), },
    ..extra,
  ]
  match @moonfix.encode_message(@moonfix.message("FIX.4.4", fields)) {
    Ok(wire) => wire
    Err(_) => ""
  }
}

///|
test "capture Logon reset establishes a new directional sequence baseline" {
  let wire = capture_test_message(12) +
    capture_test_message(
      1,
      extra=[@moonfix.Field::{ tag: 141, value: "Y", }],
      message_type="A",
    ) +
    capture_test_message(2)
  let audit = @moonfix.audit_capture(wire)
  assert_eq(audit.records.length(), 3)
  assert_true(audit.records[1].reset_sequence_numbers)
  assert_true(!audit.records[0].reset_sequence_numbers)
  assert_eq(audit.findings.length(), 0)
  let json = @moonfix.capture_audit_jsonl(audit)
  assert_true(json.contains("\"reset_seq_num\":true"))
}

///|
test "capture JSONL preserves PossDupFlag for downstream replay analysis" {
  let wire = capture_test_message(1, extra=[
    @moonfix.Field::{ tag: 43, value: "Y", },
  ])
  let audit = @moonfix.audit_capture(wire)
  assert_true(audit.records[0].possible_duplicate)
  assert_true(
    @moonfix.capture_audit_jsonl(audit).contains("\"possible_duplicate\":true"),
  )
}

///|
test "capture ignores Logon reset flags that do not establish sequence one" {
  let wire = capture_test_message(12) +
    capture_test_message(
      3,
      extra=[@moonfix.Field::{ tag: 141, value: "Y", }],
      message_type="A",
    )
  let audit = @moonfix.audit_capture(wire)
  assert_true(!audit.records[1].reset_sequence_numbers)
  assert_eq(audit.findings.length(), 1)
  assert_true(audit.findings[0].code is @moonfix.CaptureOutOfOrderSequence)
}

///|
test "capture does not treat non-Logon reset tag as a session reset" {
  let wire = capture_test_message(1, extra=[
      @moonfix.Field::{ tag: 141, value: "Y", },
    ]) +
    capture_test_message(2)
  let audit = @moonfix.audit_capture(wire)
  assert_true(!audit.records[0].reset_sequence_numbers)
  assert_eq(audit.findings.length(), 0)
}

///|
test "capture accepts concatenated frames and CRLF separators" {
  let wire = capture_test_message(1) + "\r\n" + capture_test_message(2)
  let audit = @moonfix.audit_capture(wire)
  assert_eq(audit.records.length(), 2)
  assert_eq(audit.findings.length(), 0)
  assert_eq(audit.records[0].byte_offset, 0)
  assert_eq(audit.records[1].message_index, 1)
}

///|
test "capture distinguishes gaps duplicate retransmits and ordinary reordering" {
  let wire = capture_test_message(2) +
    capture_test_message(4) +
    capture_test_message(4, extra=[@moonfix.Field::{ tag: 43, value: "Y", }]) +
    capture_test_message(3)
  let audit = @moonfix.audit_capture(wire)
  assert_eq(audit.findings.length(), 3)
  assert_true(audit.findings[0].code is @moonfix.CaptureSequenceGap)
  assert_eq(audit.findings[0].expected_sequence, Some(3))
  assert_true(audit.findings[1].code is @moonfix.CaptureDuplicateSequence)
  assert_true(audit.findings[2].code is @moonfix.CaptureOutOfOrderSequence)
}

///|
test "capture high-water mark survives late messages" {
  let wire = capture_test_message(1) +
    capture_test_message(3) +
    capture_test_message(2) +
    capture_test_message(4)
  let audit = @moonfix.audit_capture(wire)
  assert_eq(audit.findings.length(), 2)
  assert_true(audit.findings[0].code is @moonfix.CaptureSequenceGap)
  assert_true(audit.findings[1].code is @moonfix.CaptureOutOfOrderSequence)
}

///|
test "capture reports malformed frame and resynchronizes at next message" {
  let valid = capture_test_message(1)
  let corrupt = valid[0:valid.length() - 3].to_owned() + "999\u{1}"
  let audit = @moonfix.audit_capture(corrupt + valid)
  assert_eq(audit.records.length(), 1)
  assert_true(audit.findings.any(f => f.code is @moonfix.CaptureFramingError))
  assert_eq(audit.records[0].byte_offset, corrupt.length())
}

///|
test "capture reports non-separator bytes between messages" {
  let wire = capture_test_message(1) + "noise" + capture_test_message(2)
  let audit = @moonfix.audit_capture(wire)
  assert_eq(audit.records.length(), 2)
  assert_true(audit.findings.any(f => f.code is @moonfix.CaptureFramingError))
}

///|
test "capture reports missing sequence and CompIDs" {
  let wire = match
    @moonfix.encode_message(
      @moonfix.message("FIX.4.4", [@moonfix.Field::{ tag: 35, value: "0", }]),
    ) {
    Ok(value) => value
    Err(_) => ""
  }
  let audit = @moonfix.audit_capture(wire)
  assert_true(
    audit.findings.any(f => f.code is @moonfix.CaptureMissingSequence),
  )
  assert_true(audit.findings.any(f => f.code is @moonfix.CaptureMissingCompId))
}

///|
test "capture JSONL escapes user controlled identifiers" {
  let wire = capture_test_message(1, sender="BUY\"\\DESK")
  let audit = @moonfix.audit_capture(wire)
  let json = @moonfix.capture_audit_jsonl(audit)
  assert_true(json.contains("BUY\\\"\\\\DESK"))
  assert_true(json.has_suffix("\n"))
}

///|
test "recovery after damaged lines keeps binary fields opaque and resumes at the next real frame" {
  let first = capture_test_message(1)
  let last = capture_test_message(2)
  let inner = capture_test_message(99)
  let pair = "95=" + inner.length().to_string() + "\u{1}96=" + inner + "\u{1}"
  for prefix in ["bad", "8=bad", "8=bad\u{1}", "58=cut", "8=A\u{1}9=bad"] {
    for sep in ["\r", "\n", "\r\n", "\n\r\n"] {
      let prior = first + prefix + sep + pair + "\r\n"
      let audit = @moonfix.audit_capture(prior + last)
      assert_eq(audit.records.length(), 2)
      assert_eq(audit.records[0].sequence_number, Some(1))
      assert_eq(audit.records[1].sequence_number, Some(2))
      assert_eq(audit.records[1].byte_offset, prior.length())
      assert_false(audit.findings.is_empty())
      for finding in audit.findings {
        assert_true(finding.code is @moonfix.CaptureFramingError)
        assert_true(
          finding.byte_offset >= first.length() &&
          finding.byte_offset < prior.length(),
        )
      }
    }
  }
}

///|
test "replayed Logon and ambiguous flags never reset the audit direction" {
  let base = capture_test_message(1) + capture_test_message(2)
  for flags in [["Y"], ["N", "N"], ["Y", "N"], ["invalid"], ["N"]] {
    let fields : Array[@moonfix.Field] = [{ tag: 141, value: "Y", }]
    for v in flags {
      fields.push({ tag: 43, value: v, })
    }
    if flags[0] == "Y" {
      fields.push({ tag: 122, value: "20261201-01:02:00", })
    }
    let wire = base + capture_test_message(1, message_type="A", extra=fields)
    if flags is ["N"] {
      let clean = @moonfix.audit_capture(wire + capture_test_message(2))
      assert_true(clean.records[2].reset_sequence_numbers)
      assert_true(clean.findings.is_empty())
      continue
    }
    let audit = @moonfix.audit_capture(wire + capture_test_message(3))
    assert_false(audit.records[2].reset_sequence_numbers)
    assert_eq(audit.findings.length(), 1)
    assert_eq(audit.findings[0].actual_sequence, Some(1))
    if flags is ["Y"] {
      assert_true(audit.findings[0].code is @moonfix.CaptureDuplicateSequence)
    }
    let late = @moonfix.audit_capture(wire + capture_test_message(2))
    assert_eq(late.findings.length(), 2)
    assert_true(late.findings[1].code is @moonfix.CaptureOutOfOrderSequence)
  }
}

///|
test "overlapping replayed GapFill reports duplicate start and preserves the new high water mark" {
  let wire = capture_test_message(4) +
    capture_test_message(3, message_type="4", extra=[
      { tag: 43, value: "Y", },
      { tag: 122, value: "20261201-01:02:00", },
      { tag: 123, value: "Y", },
      { tag: 36, value: "8", },
    ]) +
    capture_test_message(8)
  let audit = @moonfix.audit_capture(wire)
  assert_eq(audit.findings.length(), 1)
  assert_true(audit.findings[0].code is @moonfix.CaptureDuplicateSequence)
}
