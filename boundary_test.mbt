///|
fn replay(sent : String, original : String) -> @moonfix.Message {
  @moonfix.message("FIX.4.4", [
    { tag: 35, value: "0", },
    { tag: 34, value: "2", },
    { tag: 43, value: "Y", },
    { tag: 52, value: sent, },
    { tag: 122, value: original, },
  ])
}

///|
test "replay timestamp ordering uses full precision and zero-pads fractions" {
  let s = live()
  let time = "20261212-09:30:00"
  for
    (sent, original) in [
      (".123456789", ".123456788"),
      (".123", ".123000000000"),
      ("", ".000"),
      (".000000000001", ""),
    ] {
    assert_true(
      @moonfix.apply_inbound(s, replay(time + sent, time + original)).unwrap().accepted,
    )
  }
  for later in [".001", ".000000000001"] {
    assert_true(
      @moonfix.apply_inbound(s, replay(time, time + later))
      is Err({ tag: 122, .. }),
    )
  }
  assert_true(
    @moonfix.apply_inbound(s, replay(time, "20261212-10:00:00"))
    is Err({ tag: 122, .. }),
  )
  let duplicate = replay(time, time)
  duplicate.fields.push({ tag: 52, value: time, })
  assert_true(@moonfix.apply_inbound(s, duplicate) is Err({ tag: 52, .. }))
}

///|
test "UTC timestamps reject invalid leap seconds and excess precision" {
  let s = live()
  let end = "20161231-23:59:60"
  assert_true(@moonfix.apply_inbound(s, replay(end, end)).unwrap().accepted)
  for
    invalid in [
      "20161231-09:30:60",
      "20161230-23:59:60",
      end + ".1234567890123",
    ] {
    assert_true(
      @moonfix.apply_inbound(s, replay(invalid, end)) is Err({ tag: 52, .. }),
    )
  }
}

///|
test "a present group needs a positive count with the delimiter listed first" {
  let d = party_roles(field_required=true)
  let g = d.messages[0].groups[0]
  let m = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "D", },
    { tag: 453, value: "0", },
  ])
  assert_true(
    @moonfix.parse_group(m, g) is Err({ kind: @moonfix.InvalidGroupCount, .. }),
  )
  assert_false(@moonfix.validate_message(d, m).valid)
  g.member_tags[0] = 452
  g.member_tags[1] = 448
  assert_false(@moonfix.validate_dictionary(d).is_empty())
  m.fields[1] = { tag: 453, value: "1", }
  m.fields.push({ tag: 448, value: "A", })
  assert_true(
    @moonfix.parse_group(m, g) is Err({ kind: @moonfix.InvalidGroupCount, .. }),
  )
}

///|
test "ambiguous session identity cannot change either sequence baseline" {
  for tag in [49, 56] {
    let bad = capture_test_message(100, extra=[{ tag, value: "OTHER", }])
    let audit = @moonfix.audit_capture(
      capture_test_message(1) + bad + capture_test_message(2),
    )
    assert_eq(audit.findings.length(), 1)
    assert_true(audit.findings[0].code is @moonfix.CaptureMissingCompId)
  }
}

///|
test "checksum failure or truncation must not turn RawData into a new record" {
  let inner = capture_test_message(99)
  let outer = capture_test_message(2, extra=[
    { tag: 95, value: inner.length().to_string(), },
    { tag: 96, value: inner, },
  ])
  let limits = @moonfix.ParseLimits::{
    max_message_bytes: outer.length() - 1,
    max_fields: 100,
  }
  let capped = @moonfix.audit_capture(outer + capture_test_message(3), limits~)
  assert_true(capped.records is [{ sequence_number: Some(3), .. }])
  assert_true(capped.findings is [{ code: @moonfix.CaptureFramingError, .. }])
  let part = outer[:outer.length() - 4].to_owned()
  for
    bad in [
      part + "999\u{1}",
      part,
      outer[:outer.length() - 7].to_owned(),
      outer[:outer.length() - 8].to_owned(),
    ] {
    let audit = @moonfix.audit_capture(
      capture_test_message(1) + bad + capture_test_message(3),
    )
    assert_eq(audit.records.length(), 2)
    assert_true(audit.records[1].sequence_number == Some(3))
    assert_eq(@moonfix.audit_capture(bad).records.length(), 0)
  }
}

///|
test "EOF inside Data does not expose a complete embedded frame" {
  let inner = capture_test_message(99)
  let payload = inner + "abcdefghijklmnopqrstuvwx"
  let outer = capture_test_message(2, extra=[
    { tag: 95, value: payload.length().to_string(), },
    { tag: 96, value: payload, },
  ])
  let short = outer[:outer.length() - 20].to_owned()
  assert_true(@moonfix.audit_capture(short).records.is_empty())
  assert_true(
    @moonfix.audit_capture(short + capture_test_message(3)).records
    is [{ sequence_number: Some(3), .. }],
  )
}

///|
test "a malformed field before truncated Data cannot expose an embedded frame" {
  let first = capture_test_message(7)
  let inner = capture_test_message(99)
  let next = capture_test_message(8)
  let trace = "trace: " + inner + "\r\nmore"
  let broken = "8=FIX.4.4\u{1}9=200\u{1}35=5\u{1}347=\u{1}354="
  for missing in [0, 1, 13] {
    let fragment = broken +
      (trace.length() + missing).to_string() +
      "\u{1}355=" +
      trace
    let audit = @moonfix.audit_capture(first + fragment)
    assert_true(audit.records is [{ sequence_number: Some(7), .. }])
    assert_true(audit.findings is [{ code: @moonfix.CaptureFramingError, .. }])
    assert_eq(audit.bytes_consumed, first.length())
    assert_eq(audit.trailing_bytes, fragment.length())
    // Unlike the quoted frame, this one ends outside the declared payload.
    let restored = @moonfix.audit_capture(first + fragment + next)
    assert_true(
      restored.records
      is [{ sequence_number: Some(7), .. }, { sequence_number: Some(8), .. }],
    )
    assert_eq(
      restored.records[1].byte_offset,
      first.length() + fragment.length(),
    )
    assert_true(
      restored.findings is [{ code: @moonfix.CaptureFramingError, .. }],
    )
  }
}

///|
test "only a matching positive Length and Data header can shield bytes at EOF" {
  let next = capture_test_message(8)
  for
    bad in [
      "95=0\u{1}96=", "95=2147483648\u{1}96=", "95=200\u{1}355=", "x95=200\u{1}96=",
    ] {
    let audit = @moonfix.audit_capture(bad + next)
    assert_true(audit.records is [{ sequence_number: Some(8), .. }])
    assert_eq(audit.records[0].byte_offset, bad.length())
  }
  let cut = "bad\r\n95=2147483647\u{1}96=" + next
  assert_true(@moonfix.audit_capture(cut).records.is_empty())
}

///|
test "capture discards an oversized envelope even when the limit bisects its header" {
  let inner = capture_test_message(99)
  let next = capture_test_message(2)
  let fields = [
    @moonfix.Field::{ tag: 35, value: "D", },
    { tag: 95, value: inner.length().to_string(), },
    { tag: 96, value: inner, },
  ]
  let outer = @moonfix.encode_message(
    @moonfix.message("A".repeat(inner.length()), fields),
  ).unwrap()
  for
    n in [
      inner.length(),
      inner.length() + 2,
      inner.length() + 4,
      inner.length() + 6,
      outer.length() - 1,
    ] {
    let audit = @moonfix.audit_capture(outer + next, limits={
      max_message_bytes: n,
      max_fields: 32,
    })
    assert_true(audit.records is [{ sequence_number: Some(2), .. }])
    assert_eq(audit.records[0].byte_offset, outer.length())
    assert_true(
      audit.findings
      is [{ code: @moonfix.CaptureFramingError, byte_offset: 0, .. }],
    )
  }
}

///|
test "an invalid BeginString must not expose a complete frame in a known Data field" {
  let inner = capture_test_message(99)
  let outer = capture_test_message(1, extra=[
    { tag: 95, value: inner.length().to_string(), },
    { tag: 96, value: inner, },
  ])
  let damaged = "8=\u{ff}" + outer[3:].to_owned()
  let audit = @moonfix.audit_capture(damaged + capture_test_message(2))
  assert_true(audit.records is [{ sequence_number: Some(2), .. }])
  assert_eq(audit.records[0].byte_offset, damaged.length())
  assert_true(
    audit.findings
    is [{ code: @moonfix.CaptureFramingError, byte_offset: 2, .. }],
  )
}
