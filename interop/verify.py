"""Two-way fixture exchange with QuickFIX/J. Run from a source checkout."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
SRC = HERE.parent
JARS = {
    'org/quickfixj/quickfixj-core/2.3.2/quickfixj-core-2.3.2.jar':
        'c0d288aace96dac9c013e68087a41f35ad17dc9aafc3017c7ebefa89e3015c85',
    'org/quickfixj/quickfixj-messages-fix44/2.3.2/quickfixj-messages-fix44-2.3.2.jar':
        '97cf4169f2c9c0ad83aa4edd3de9cb7febfb38af830313d0da642f92eeb3fe62',
    'org/slf4j/slf4j-api/1.7.36/slf4j-api-1.7.36.jar':
        'd3ef575e3e4979678dc01bf1dcce51021493b4d11fb7f1be8ad982877c16a1c0',
}


def exchange(tmp):
    def run(*args):
        subprocess.run(args, cwd=tmp, check=True, timeout=90)

    jars = []
    for path, expected in JARS.items():
        name = Path(path).name
        if os.environ.get('QF_JARS'):
            shutil.copyfile(Path(os.environ['QF_JARS']) / name, tmp / name)
        else:
            run('curl', '-fsSL', '--max-time', '60', 'https://repo.maven.apache.org/maven2/' + path, '-o', name)
        if hashlib.sha256((tmp / name).read_bytes()).hexdigest() != expected:
            raise ValueError('Unexpected jar digest: ' + name)
        jars.append(name)
    cp = os.pathsep.join(['.'] + jars)
    run('javac', '-cp', cp, '-d', '.', str(HERE / 'QuickFixProbe.java'))
    run('java', '-cp', cp, 'QuickFixProbe', 'generate')
    for f in [SRC / 'moon.mod', SRC / 'moon.pkg', *SRC.glob('*.mbt')]:
        if not f.name.endswith('_test.mbt'):
            shutil.copyfile(f, tmp / f.name)
    (tmp / 'exchange').mkdir()
    shutil.copyfile(SRC / 'cmd/main/moon.pkg', tmp / 'exchange/moon.pkg')
    shutil.copyfile(HERE / 'exchange.mbt.in', tmp / 'exchange/main.mbt')
    run('moon', 'run', 'exchange', '--target', 'js')
    for tag in [96, 355]:
        for ext in ('in', 'out'):
            frame = (tmp / f'{tag}.{ext}').read_bytes()
            _, size, rest = frame.split(b'\x01', 2)
            if int(size[2:]) != len(rest) - 7 or frame[-7:] != b'10=%03d\x01' % (sum(frame[:-7]) % 256):
                raise ValueError('BodyLength/CheckSum mismatch')
            print(tag, ext, 'bytes:', len(frame), 'BodyLength:', int(size[2:]), 'CheckSum:', frame[-4:-1].decode(), flush=True)
    run('java', '-cp', cp, 'QuickFixProbe', 'check')


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(prefix='fix-interop-') as directory:
        exchange(Path(directory))
