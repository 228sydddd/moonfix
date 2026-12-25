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
