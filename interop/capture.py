"""Black-box file and stdin checks using independent Python wire bytes."""
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CLI = ['node', str(ROOT / '_build/js/debug/build/cmd/main/main.js')]
PAIRS = [(90, 91), (93, 89), (95, 96), (212, 213), (348, 349), (350, 351),
         (352, 353), (354, 355), (356, 357), (358, 359), (360, 361), (362, 363),
         (364, 365), (445, 446), (618, 619), (621, 622)]


def frame(seq, fields=b''):
    body = b'35=A\00149=S\00156=T\00134=%d\00198=0\001108=30\001' % seq + fields + b'141=N\001'
    prefix = b'8=FIX.4.4\0019=%d\001' % len(body) + body
    return prefix + b'10=%03d\001' % (sum(prefix) % 256)


def invoke(status, *args, data=b''):
    p = subprocess.run([*CLI, *args], input=data, capture_output=True, timeout=30)
    if p.returncode != status:
        raise RuntimeError((p.returncode, p.stderr[:400]))
    return p


def test(path):
    def audit(data, status):
        path.write_bytes(data)
        output = invoke(status, str(path)).stdout
        assert output == invoke(status, '-', data=data).stdout
        return [json.loads(line) for line in output.splitlines()]

    capture = bytearray()
    expected = []
    for i, (length, tag) in enumerate(PAIRS, 1):
        payload = b'A\001B\0\001\xff\x80=' + frame(99) + bytes(range(256))
        if i == 3:
            payload += b'x' * 65536  # crosses a Node read boundary
        record = frame(i, b'%d=%d\001%d=' % (length, len(payload), tag) + payload + b'\001')
        expected.append((len(capture), len(record), i))
        capture.extend(record + b'\r\n')
    rows = audit(capture, 0)
    assert [(r['offset'], r['length'], r['seq_num']) for r in rows] == expected
    for pair, result in zip(PAIRS, expected):
        print('%d/%d file+stdin OK' % pair, 'offset,length,seq', result)
    good = frame(1, b'95=3\00196=A\001B\001')
    for bad in [frame(1, b'95=1\00196=z' + frame(88) + b'\001'), good[:-10],
                frame(1, b'95=2147483647\00196=A\001'), good[:-4] + b'999\001']:
        rows = audit(bad + good, 1)
        assert [r['offset'] for r in rows if r['type'] == 'message'] == [len(bad)]
        assert any(r['type'] == 'finding' and r['offset'] < len(bad) for r in rows)
    inner = frame(99)
    nested = frame(2, b'95=%d\00196=' % len(inner) + inner + b'\001')
    for damaged in [nested[:-4] + b'999\001', nested[:-5], nested[:-10], nested[:-14]]:
        rows = audit(damaged + good, 1)
        assert [(r['seq_num'], r['offset']) for r in rows if r['type'] == 'message'] == [(1, len(damaged))]
    # A capture may start mid-message, or the original header may be lost.
    # Aligned, intact Length/Data pairs still delimit opaque octets.
    fragments = bytearray()
    expected = []
    for length, tag in PAIRS:
        pair = b'%d=%d\001%d=' % (length, len(inner), tag) + inner + b'\001'
        for prefix in (b'', b'=FIX.4.4\0019=bad\00135=A\001', b'8=BAD\001X\001',
                       b'bad\r', b'bad\n', b'bad\r\n', b'8=bad\r\n', b'8=bad\001\r\n'):
            fragments.extend(prefix + pair)
            seq = len(expected) + 1
            expected.append((seq, len(fragments)))
            fragments.extend(frame(seq))
    rows = audit(fragments, 1)
    assert [(r['seq_num'], r['offset']) for r in rows if r['type'] == 'message'] == expected
    assert len(rows) > len(expected)
    assert all(r['code'] == 'framing_error' for r in rows[len(expected):])
    # Force loose recovery before a truncated pair. A complete frame quoted
    # in Data is not a message, but a real successor can cross its boundary.
    for length, tag in PAIRS:
        cut = b'8=FIX.4.4\0019=200\00135=5\001347=\001%d=%d\001%d=' % (length, len(inner) + 13, tag) + inner
        for tail in (b'', frame(2)):
            rows = audit(good + cut + tail, 1)
            expected = [(1, 0)] + ([(2, len(good) + len(cut))] if tail else [])
            assert [(r['seq_num'], r['offset']) for r in rows if r['type'] == 'message'] == expected
            assert [r['code'] for r in rows if r['type'] == 'finding'] == ['framing_error']
    # Many invalid envelopes point to one shared checksum. Checking each
    # complete suffix separately would make even a 210 KB capture stall.
    k = 11000
    stride = len(b'8=FIX.4.4\0019=000000\001')
    damaged = b''.join(b'8=FIX.4.4\0019=%06d\001' % (stride * i)
                       for i in reversed(range(k))) + b'10=999\001'
    rows = audit(damaged + good, 1)
    assert len(rows) == k + 1 and rows[0]['offset'] == len(damaged) and rows[0]['seq_num'] == 1
    assert all(r['code'] == 'framing_error' for r in rows[1:])
    assert [r['offset'] for r in rows[1:-1]] == list(range(0, stride * (k - 1), stride))
    assert rows[-1]['offset'] == len(damaged) - 4
    # A damaged envelope can contain dense false starts. In the last case
    # the real next frame starts in the same ASCII run and extends beyond Data.
    for payload in [b'8=' * 131072, b'8=' * 4096 + b'\x019=12\x01bad',
                    b'8=' * 4096 + b'\xff' + inner]:
        outer = frame(2, b'95=%d\00196=' % len(payload) + payload + b'\001')
        damaged = outer[:-4] + b'999\001'
        rows = audit(damaged + good, 1)
        assert [(r['seq_num'], r['offset']) for r in rows if r['type'] == 'message'] == [(1, len(damaged))]
    for prefix in [b'8=' * 17, b'8=\xff8=\x01', b'\0\xff', b'8=FIX.4.4\0019=x\001']:
        outer = frame(2, b'95=%d\00196=' % (len(prefix) + 5) + prefix + b'ABCDE\001')
        damaged = outer[:outer.index(b'96=') + 3 + len(prefix)]
        rows = audit(damaged + good, 1)
        assert [r['offset'] for r in rows if r['type'] == 'message'] == [len(damaged)]
    # Broken first headers must not cause one scan per apparent start.
    # The cut prefix creates several equal checksums; prefer the FIX.4.4 header.
    for suffix in [b'bad\xff\x01', b'bad\x01', b'cut']:
        damaged = b'8=' * 32768 + suffix
        rows = audit(damaged + good, 1)
        assert [r['offset'] for r in rows if r['type'] == 'message'] == [len(damaged)]
        assert 1 <= sum(r['type'] == 'finding' for r in rows) <= 2
    # A tuple key separates identifiers even when they contain delimiters.
    def direction(sender, target, seq):
        body = b'35=D\00149=%s\00156=%s\00134=%d\001' % (sender, target, seq)
        head = b'8=FIX.4.4\0019=%d\001' % len(body) + body
        return head + b'10=%03d\001' % (sum(head) % 256)
    ids = [(b'A:B', b'C'), (b'A', b'B:C')] + [(b'S%d' % i, b'T') for i in range(2048)]
    data = b''.join(direction(s, t, i + 1) for i, (s, t) in enumerate(ids))
    data += b''.join(direction(s, t, i + 2) for i, (s, t) in reversed(list(enumerate(ids))))
    assert len(audit(data, 0)) == 2 * len(ids)
    # Decode limits can bisect either header field. The outer checksum still
    # identifies the whole record, never promote a complete frame from Data.
    body = nested.split(b'\x01', 2)[2][:-7]
    for key, padding in [(b'FIX.4.4', b'0' * 1048576), (b'A' * 1048576, b''),
                         (b'FIX.\xff.4', b'')]:
        head = b'8=%s\x019=%s%d\x01' % (key, padding, len(body)) + body
        rejected = head + b'10=%03d\x01' % (sum(head) % 256)
        rows = audit(rejected + good, 1)
        assert len(rows) == 2 and rows[0]['offset'] == len(rejected)
        assert rows[0]['seq_num'] == 1 and rows[1]['code'] == 'framing_error'
    # Escaped identifiers can expand the report beyond V8's single-string
    # limit. Use a small sink to force drain/resume without writing gigabytes.
    sender = b'\0' * 512
    batch = b''.join(direction(sender, b'Z', 2 * i + 1) for i in range(256))
    rows = audit(batch, 1)
    assert len(rows) == 511 and all(r['sender'] == sender.decode() for r in rows)
    assert [r['index'] for r in rows[:256]] == list(range(256))
    assert [(r['index'], r['expected_seq'], r['actual_seq']) for r in rows[256:]] == [
        (i, 2 * i, 2 * i + 1) for i in range(1, 256)]
    sink = """
        const stream = process.stdout, write = stream.write.bind(stream);
        let blocked = false;
        stream.write = text => {
          if (blocked || text.length > 131072) throw Error('unbounded output');
          blocked = true;
          const ready = write(text);
          if (ready) setImmediate(() => { blocked = false; stream.emit('drain'); });
          else stream.once('drain', () => { blocked = false; });
          return false;
        };
        require(process.argv[1]);
    """
    bounded = subprocess.run(['node', '-e', sink, CLI[1], '-'], input=batch,
                             capture_output=True, timeout=30)
    assert bounded.returncode == 1 and not bounded.stderr, bounded.stderr[:300]
    assert bounded.stdout == invoke(1, '-', data=batch).stdout
    padded = frame(1).split(b'\001', 2)[2][:-7].replace(b'34=1\001', b'34=0001\001').replace(b'141=N', b'141=Y')
    prefix = b'8=FIX.4.4\0019=%d\001' % len(padded) + padded
    reset = prefix + b'10=%03d\001' % (sum(prefix) % 256)
    assert audit(frame(9) + reset + frame(2), 0)[1]['reset_seq_num'] is True
    rows = audit(good + b'\r\nBAD' + frame(2), 1)
    assert rows[-1]['offset'] == len(good) + 2
    # Every possible truncated prefix, including cuts in 8=, 98= and Data.
    record = frame(1, b'95=32\00196=' + b'AbC$' * 8 + b'\001')
    data = bytearray()
    expected = []
    damaged_ranges = []
    for cut in range(1, len(record)):
        damaged_ranges.append((len(data), len(data) + cut))
        data.extend(record[:cut])
        expected.append((len(data), cut))
        data.extend(frame(cut) + b'\r\n')
    rows = audit(data, 1)
    assert [(r['offset'], r['seq_num']) for r in rows if r['type'] == 'message'] == expected
    offsets = [r['offset'] for r in rows if r['type'] == 'finding']
    assert all(any(a <= n < b for a, b in damaged_ranges) for n in offsets)
    assert all(any(a <= n < b for n in offsets) for a, b in damaged_ranges)
    print('Recovered every truncated prefix:', len(expected))
    rows = audit(good + frame(3) + frame(2) + frame(0), 1)
    assert [r['code'] for r in rows[4:]] == ['sequence_gap', 'out_of_order_sequence', 'missing_sequence']
    rows = audit(frame(2147483647) + frame(2), 1)
    assert rows[-1]['expected_seq'] is None and rows[-1]['code'] == 'out_of_order_sequence'
    assert audit(b'', 0) == []
    assert b'usage:' in invoke(2).stderr
    with path.open('wb') as f:
        f.truncate(64 * 1024 * 1024 + 1)
    assert b'64 MiB' in invoke(1, str(path)).stderr
    print('OK: nested frame, truncation, length overflow, checksum, gap, order, zero/max seq, empty, usage, 64 MiB+1')


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('assertions must be enabled')
    subprocess.run(['moon', 'build', 'cmd/main', '--target', 'js', '--deny-warn'], cwd=ROOT, check=True)
    with tempfile.TemporaryDirectory(prefix='fix-cli-') as tmp:
        test(Path(tmp) / 'data.fix')
