# MoonFIX

[简体中文](README.zh-CN.md)

MoonFIX is a MoonBit library and offline capture auditor for the classic FIX 4.4 TagValue protocol. It parses SOH-delimited frames, checks `BodyLength` and `CheckSum`, and exposes caller-owned dictionary validation, flat repeating-group parsing, deterministic session transitions, and JSON Lines capture reports.

The current source distinguishes an empty Data value from a NUL byte: omit both optional fields when there is no payload. Recovery from damaged frames is best effort. See [protocol behavior and limits](docs/protocol-behavior.md).

## Workflows

- Gateway and client developers parse inbound frames into ordered fields and encode outbound messages with calculated framing fields.
- Integration QA engineers feed messages into the pure session reducer to inspect supported Logon, heartbeat, sequence-gap, resend, and GapFill behavior without a counterparty connection.
- Operations and tooling authors audit raw captures and consume stable JSONL messages and findings in scripts. Findings produce exit status 1.

These workflows are derived from established FIX integration practices; they are not claims of user interviews or production-trading validation.

## Implemented scope

- Ordered TagValue parsing and encoding with octet, field-count, size, `BodyLength`, terminator, and checksum checks.
- Caller-supplied dictionary validation for message types, required/repeated tags, enumerations, value types, and Length/Data pairing.
- Flat repeating-group parsing with delimiter, order, and entry-limit checks.
- Pure state transitions for the implemented Logon/Logout, heartbeat/TestRequest, sequence-gap, ResendRequest, and SequenceReset branches. Logon requires `EncryptMethod=0`; `ResetSeqNumFlag=Y` resets both sequence directions. GapFill and Reset have distinct sequence handling.
- Capture resynchronization, CR/LF separators between messages, sequence gap/duplicate/out-of-order findings, and deterministic JSONL output.
- A Node.js file CLI: clean audit exits 0, findings exit 1, and usage errors exit 2.

## Boundaries

MoonFIX does not implement sockets/TLS, venue connectivity, order execution, FIXT or FIX 5.x, a complete Orchestra compiler, distributed dictionaries, nested repeating groups, full timers/session lifecycle, or binary SBE. All 16 FIX 4.4 Length/Data pairs support embedded SOH. File and stdin inputs are limited to 64 MiB each. Callers supply business dictionaries; none are bundled. Two sample exchanges with QuickFIX/J are not full FIX 4.4 certification. Do not use this implementation in an unvalidated live trading path. See [protocol behavior](docs/protocol-behavior.md) for observable details.

## Install

```sh
moon add 228sydddd/moonfix@0.2.2
```

The library is checked on `wasm`, `wasm-gc`, and `js`. The file CLI requires Node.js and the MoonBit JavaScript target. The library has no external MoonBit runtime dependency.

## Library example

In an empty directory, create `moon.mod` containing `name = "demo/check"`, then run the `moon add` above. Create `moon.pkg` and `main.mbt` as follows:

`moon.pkg`

```text
import {
  "228sydddd/moonfix",
}

pkgtype(kind: "executable")
```

`main.mbt`

```moonbit
fn main {
  let pair = @moonfix.data_fields(96, b"A\x01B").unwrap()
  let logon = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "A" }, { tag: 49, value: "SENDER" },
    { tag: 56, value: "TARGET" }, { tag: 34, value: "1" },
    { tag: 52, value: "20261212-09:30:00" },
    { tag: 98, value: "0" }, { tag: 108, value: "30" },
    pair[0], pair[1], { tag: 141, value: "N" },
  ])
  let wire = @moonfix.encode_bytes(logon).unwrap()
  let decoded = @moonfix.parse_bytes(wire).unwrap()
  guard decoded.fields[8].octets().unwrap() == b"A\x01B" else { abort("Data") }
  guard decoded.fields[9].tag == 141 else { abort("next field") }
  let state = @moonfix.new_session_state("FIX.4.4", 1, 1).unwrap()
  let next = @moonfix.apply_inbound(state, decoded).unwrap().state
  println("141=" + decoded.fields[9].value + "; next=" + next.next_inbound_seq.to_string())
}
```

Run `moon run . --target js` and expect `141=N; next=2`. The example unwraps known fixtures only. For untrusted input, handle `Err` and inspect `offset` and `detail`. `data_fields` derives the length from bytes; the encoder rejects inconsistent manual lengths.

Use a peer-specific `Dictionary` with `validate_message`. `apply_inbound` returns new state and ordered actions without I/O. For `send_heartbeat` and `send_resend_request`, carry the returned state forward. [API](pkg.generated.mbti) · [0.2.2: field matrix, test log and licensing](docs/data-fields.md)

When the peer supplies both CompIDs (49/56), replies use the reverse direction. Omitting both remains valid for unaddressed simulations. The caller supplies any real sending time. Only one `TestRequest` can be pending. **Upgrading to 0.2.0:** if you build `SessionState` directly, add `outbound_comp_ids: None` for an unbound session or restore `Some((local_id, peer_id))`. `new_session_state` needs no changes.

Always run the returned actions in order, even when `accepted=false`. Hold an ordinary high-sequence input and resubmit it once its sequence is expected. Do not resubmit a serviced `ResendRequest`: honor `ResendRequested` before sending the recovery request. Replayed control messages cannot trigger login, logout or probe responses.

## Capture CLI

From the project root:

```sh
moon run cmd/main --target js -- examples/heartbeat.fix
# POSIX shell (binary pipe)
cat examples/heartbeat.fix | moon run cmd/main --target js -- -
```

Each output line is a `message` or `finding` JSON object suitable for tools such as `jq`. Input is a raw byte capture with SOH-delimited messages and optional CR/LF between messages, not a space-delimited dump. Node.js `node:fs` provides file access. Other targets can use the library API but are not supported by this file CLI.

## Verify

```sh
moon info
moon fmt --check
moon check --target wasm
moon check --target wasm-gc
moon check --target js
moon test --target wasm
moon test --target wasm-gc
moon test --target js
moon build --target wasm
moon build --target wasm-gc
moon build --target js
moon check cmd/main --target js --deny-warn
moon build cmd/main --target js
moon run cmd/main --target js -- examples/heartbeat.fix
```

Tests cover framing boundaries, checksum failures, dictionary errors, repeating groups, session transitions, capture resynchronization, and sequence auditing. The examples are project-authored vectors; no third-party fixtures are included.

## References and license

FIX Trading Community FIX 4.4 materials inform TagValue, field, and session behavior. QuickFIX/J is an external interoperability test dependency, not a runtime dependency. This repository does not redistribute the standard text, third-party dictionaries, upstream source, or upstream fixtures.

MoonSBE is adjacent but targets FIX SBE XML schemas and binary codecs/code generation. MoonFIX targets classic FIX 4.4 TagValue, caller-owned dictionaries, session processing, and binary-safe captures. MoonFIX does not implement SBE and does not use or copy MoonSBE source or fixtures. See the [bounded duplication review](docs/competition/duplicate-check.md).

Apache-2.0; see [LICENSE](LICENSE). AI tools assisted with implementation, tests, and documentation. Contributors should review protocol behavior, edge cases, and reference compliance.
