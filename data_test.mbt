///|
test "Logon control decode" {
  match
    @moonfix.parse_message(
      "8=FIX.4.4\u{1}9=81\u{1}35=A\u{1}49=SENDER\u{1}56=TARGET\u{1}34=1\u{1}52=20261212-09:30:00\u{1}98=0\u{1}108=30\u{1}95=3\u{1}96=ABC\u{1}141=N\u{1}10=041\u{1}",
    ) {
    Ok(m) => {
      assert_eq(m.fields.length(), 10)
      assert_eq(m.fields[8].value, "ABC")
      assert_eq(m.fields[9].tag, 141)
    }
    Err(e) => fail(e.detail)
  }
}

///|
test "Logon control encode" {
  match
    @moonfix.encode_message(
      @moonfix.message("FIX.4.4", [
        { tag: 35, value: "A", },
        { tag: 49, value: "SENDER", },
        { tag: 56, value: "TARGET", },
        { tag: 34, value: "1", },
        { tag: 52, value: "20261212-09:30:00", },
        { tag: 98, value: "0", },
        { tag: 108, value: "30", },
        { tag: 95, value: "3", },
        { tag: 96, value: "ABC", },
        { tag: 141, value: "N", },
      ]),
    ) {
    Ok(w) =>
      assert_eq(
        w, "8=FIX.4.4\u{1}9=81\u{1}35=A\u{1}49=SENDER\u{1}56=TARGET\u{1}34=1\u{1}52=20261212-09:30:00\u{1}98=0\u{1}108=30\u{1}95=3\u{1}96=ABC\u{1}141=N\u{1}10=041\u{1}",
      )
    Err(e) => fail(e.detail)
  }
}

///|
test "Logon embedded_soh decode" {
  match
    @moonfix.parse_message(
      "8=FIX.4.4\u{1}9=81\u{1}35=A\u{1}49=SENDER\u{1}56=TARGET\u{1}34=1\u{1}52=20261212-09:30:00\u{1}98=0\u{1}108=30\u{1}95=3\u{1}96=A\u{1}B\u{1}141=N\u{1}10=231\u{1}",
    ) {
    Ok(m) => {
      assert_eq(m.fields.length(), 10)
      assert_eq(m.fields[8].value, "A\u{1}B")
      assert_eq(m.fields[9].tag, 141)
    }
    Err(e) => fail(e.detail)
  }
}

///|
test "Logon embedded_soh encode" {
  match
    @moonfix.encode_message(
      @moonfix.message("FIX.4.4", [
        { tag: 35, value: "A", },
        { tag: 49, value: "SENDER", },
        { tag: 56, value: "TARGET", },
        { tag: 34, value: "1", },
        { tag: 52, value: "20261212-09:30:00", },
        { tag: 98, value: "0", },
        { tag: 108, value: "30", },
        { tag: 95, value: "3", },
        { tag: 96, value: "A\u{1}B", },
        { tag: 141, value: "N", },
      ]),
    ) {
    Ok(w) =>
      assert_eq(
        w, "8=FIX.4.4\u{1}9=81\u{1}35=A\u{1}49=SENDER\u{1}56=TARGET\u{1}34=1\u{1}52=20261212-09:30:00\u{1}98=0\u{1}108=30\u{1}95=3\u{1}96=A\u{1}B\u{1}141=N\u{1}10=231\u{1}",
      )
    Err(e) => fail(e.detail)
  }
}

///|
// Independent fixture framing: the production encoder is not the oracle.
fn frame(body : String) -> String {
  let prefix = "8=FIX.4.4\u{1}9=" + body.length().to_string() + "\u{1}" + body
  let mut sum = 0
  for c in prefix {
    sum += c.to_int()
  }
  let digits = (1000 + sum % 256).to_string()
  prefix + "10=" + digits[1:].to_owned() + "\u{1}"
}

///|
test "all sixteen FIX44 data pairs accept every octet and preserve the next field" {
  let pairs = [
    (90, 91),
    (93, 89),
    (95, 96),
    (212, 213),
    (348, 349),
    (350, 351),
    (352, 353),
    (354, 355),
    (356, 357),
    (358, 359),
    (360, 361),
    (362, 363),
    (364, 365),
    (445, 446),
    (618, 619),
    (621, 622),
  ]
  let raw = Bytes::makei(256, i => i.to_byte())
  let text = String::from_array(Array::makei(256, i => i.to_char().unwrap()))
  for pair in pairs {
    let (length, data) = pair
    let head = "35=A\u{1}49=S\u{1}56=T\u{1}34=1\u{1}"
    let input = frame(
      head +
      length.to_string() +
      "=256\u{1}" +
      data.to_string() +
      "=" +
      text +
      "\u{1}141=N\u{1}",
    )
    let msg = @moonfix.parse_message(input).unwrap()
    assert_eq(msg.fields[5].tag, data)
    assert_eq(msg.fields[5].octets().unwrap(), raw)
    assert_eq(msg.fields[6].tag, 141)
    assert_eq(msg.fields[6].value, "N")
    let supplied = @moonfix.data_fields(data, raw).unwrap()
    assert_eq(supplied[0].tag, length)
    assert_eq(supplied[0].value, "256")
    let wire = @moonfix.encode_bytes(msg).unwrap()
    assert_eq(
      wire,
      Bytes::makei(input.length(), i => input.code_unit_at(i).to_byte()),
    )
    assert_eq(@moonfix.parse_bytes(wire).unwrap().fields[5].value, text)
    assert_eq(@moonfix.audit_capture(input).findings.length(), 0)
  }
}

///|
test "multiple pairs, NUL payload, ordinary Length and delimiter-like bytes" {
  let data = "\u{1}10=020\u{1}8=FIX.4.4\u{1}\u{0}\u{ff}\u{1}"
  let input = frame(
    "35=A\u{1}383=512\u{1}95=1\u{1}96=\u{0}\u{1}354=" +
    data.length().to_string() +
    "\u{1}355=" +
    data +
    "\u{1}95=3\u{1}96=\u{1}\u{1}\u{1}\u{1}141=N\u{1}",
  )
  let msg = @moonfix.parse_message(input).unwrap()
  assert_eq(msg.fields[3].value, "\u{0}")
  assert_eq(msg.fields[5].value, data)
  assert_eq(msg.fields[7].value, "\u{1}\u{1}\u{1}")
  assert_eq(@moonfix.encode_message(msg).unwrap(), input)
  assert_true(@moonfix.data_fields(383, b"foo") is Err(_))
}

///|
test "invalid data is bounded to the body with a localized error and recovery" {
  let head = "35=A\u{1}49=S\u{1}56=T\u{1}34=1\u{1}"
  let next = frame(head + "95=3\u{1}96=A\u{1}B\u{1}141=N\u{1}")
  for
    bad in [
      "95=3\u{1}", "96=abc\u{1}", "95=3\u{1}355=abc\u{1}", "95=3\u{1}58=X\u{1}96=abc\u{1}",
      "95=1\u{1}96=ab\u{1}", "95=3\u{1}96=ab\u{1}", "95=-1\u{1}96=a\u{1}", "95=2147483647\u{1}96=A\u{1}",
      "95=2147483648\u{1}96=A\u{1}", "95=2\u{1}96=A\u{1}", "95=1\u{1}96=x",
    ] {
    let broken = frame(head + bad)
    let error = @moonfix.parse_message(broken).unwrap_err()
    assert_true(
      error.offset >= head.length() && error.offset <= broken.length() - 7,
    )
    let audit = @moonfix.audit_capture(broken + next)
    assert_eq(audit.records.length(), 1)
    assert_eq(audit.records[0].byte_offset, broken.length())
    assert_eq(audit.findings[0].byte_offset, error.offset)
  }
  let short = next[:next.length() - 10].to_owned()
  let recovered = @moonfix.audit_capture(short + next)
  assert_eq(recovered.records.length(), 1)
  assert_eq(recovered.records[0].byte_offset, short.length())
}

///|
test "wire bounds and pair limits apply before slicing" {
  let wire = frame("35=A\u{1}95=3\u{1}96=A\u{1}B\u{1}")
  let limits = @moonfix.ParseLimits::{
    max_fields: 3,
    max_message_bytes: wire.length(),
  }
  assert_true(@moonfix.parse_message(wire, limits~) is Ok(_))
  assert_true(
    @moonfix.parse_message(wire, limits={ ..limits, max_fields: 2, }) is Err(_),
  )
  assert_true(
    @moonfix.parse_message(wire, limits={
      ..limits,
      max_message_bytes: wire.length() - 1,
    })
    is Err(_),
  )
  for i in 0..<wire.length() {
    assert_true(@moonfix.parse_message(wire[:i].to_owned()) is Err(_))
  }
  for huge in ["2147483647", "2147483648", "99999999999999999999"] {
    let broken = "8=FIX.4.4\u{1}9=" + huge + "\u{1}" + wire
    assert_true(@moonfix.parse_message(broken) is Err(_))
    assert_eq(@moonfix.audit_capture(broken).records.length(), 1)
  }
}

///|
test "encoder refuses mismatched lengths, stray data, and non-octets" {
  let kind = @moonfix.Field::{ tag: 35, value: "A", }
  let len = @moonfix.Field::{ tag: 95, value: "3", }
  let raw = @moonfix.Field::{ tag: 96, value: "abc", }
  for
    fs in [
      [kind, len],
      [kind, raw],
      [kind, len, { ..raw, value: "ab", }],
      [kind, len, { ..raw, value: "ab\u{100}", }],
      [kind, len, { ..raw, tag: 355, }],
      [kind, { tag: 58, value: "A\u{1}B", }],
      [kind, kind],
    ] {
    assert_true(
      @moonfix.encode_bytes(@moonfix.message("FIX.4.4", fs)) is Err(_),
    )
  }
}

///|
test "valid frame inside Data is not a second record" {
  let inner = frame("35=0\u{1}49=S\u{1}56=T\u{1}34=2\u{1}")
  let outer = frame(
    "35=A\u{1}49=S\u{1}56=T\u{1}34=1\u{1}95=" +
    inner.length().to_string() +
    "\u{1}96=" +
    inner +
    "\u{1}",
  )
  let a = @moonfix.audit_capture(outer + "\r\n" + inner)
  assert_eq(a.records.length(), 2)
  assert_eq(a.records[1].byte_offset, outer.length() + 2)
  assert_eq(a.findings.length(), 0)
}

///|
test "do not trust a nested frame inside a bad pair with a verified envelope" {
  let inner = frame("35=0\u{1}49=S\u{1}56=T\u{1}34=1\u{1}")
  let outer = frame("35=A\u{1}95=1\u{1}96=z" + inner + "\u{1}")
  let audit = @moonfix.audit_capture(outer + inner)
  assert_eq(audit.findings.length(), 1)
  assert_eq(audit.records.length(), 1)
  assert_eq(audit.records[0].byte_offset, outer.length())
}

///|
test "binary Logon through codec and inbound session" {
  let msg = @moonfix.parse_bytes(
    b"8=FIX.4.4\x019=81\x0135=A\x0149=SENDER\x0156=TARGET\x0134=1\x0152=20261212-09:30:00\x0198=0\x01108=30\x0195=3\x0196=A\x01B\x01141=N\x0110=231\x01",
  ).unwrap()
  let state = @moonfix.new_session_state("FIX.4.4", 1, 1).unwrap()
  let accepted = @moonfix.apply_inbound(state, msg).unwrap()
  assert_eq(accepted.state.next_inbound_seq, 2)
  assert_eq(accepted.state.next_outbound_seq, 2)
  assert_eq(msg.fields[8].octets().unwrap(), b"A\x01B")
}

///|
test "invalid Data length is a field error, not BodyLength" {
  for
    suffix in [
      "95=X\u{1}96=B\u{1}", "354=X\u{1}355=B\u{1}", "93=X\u{1}89=B\u{1}",
    ] {
    let wire = frame("35=A\u{1}" + suffix)
    guard @moonfix.parse_message(wire) is Err(e) else { fail("invalid length") }
    assert_true(e.kind is @moonfix.InvalidField)
    assert_true(wire[e.offset] == 'X')
  }
  assert_true(
    @moonfix.parse_message("8=FIX.4.4\u{1}9=X\u{1}35=A\u{1}10=123\u{1}")
    is Err({ kind: @moonfix.InvalidBodyLength, .. }),
  )
}

///|
test "capture errors stay in the damaged prefix before a recovered message" {
  let good = frame("35=0\u{1}49=S\u{1}56=T\u{1}34=1\u{1}")
  let bad = "8=FIX.4.4\u{1}9="
  let report = @moonfix.audit_capture(bad + good)
  assert_eq(report.records.length(), 1)
  assert_eq(report.records[0].byte_offset, bad.length())
  assert_false(report.findings.is_empty())
  assert_true(
    report.findings.all(f => f.byte_offset >= 0 && f.byte_offset < bad.length()),
  )
}
