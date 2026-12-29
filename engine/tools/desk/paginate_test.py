"""Run from engine/ after building build/desk. Compare the counter with actual page turns."""
import json
import subprocess
import tempfile
import zipfile
from contextlib import contextmanager
from pathlib import Path
from threading import Timer

layout = dict(width=320, height=400, size=20, margin=20)
wide = dict(width=600, height=800, size=24, margin=32)


@contextmanager
def reader(book):
    with subprocess.Popen(['build/desk', book, 'assets/fonts/Literata'],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as desk:
        def request(op, **fields):
            desk.stdin.write(json.dumps(dict(op=op, **fields)).encode() + b'\n')
            desk.stdin.flush()
            line = desk.stdout.readline(256 * 1024 if op == 'paginate' else 1 << 20)
            assert line.endswith(b'\n'), 'missing or oversized desk reply'
            return json.loads(line)

        timeout = Timer(15, desk.kill)
        timeout.start()
        try:
            yield request
            desk.stdin.close()
            assert desk.wait(timeout=5) == 0
        finally:
            timeout.cancel()
            if desk.poll() is None:
                desk.kill()


def offset(page):
    return int(page['progress'].split(':')[3])


hiawatha = 'bench/controlled/hiawatha.epub'
with reader(hiawatha) as request:
    counted = request('paginate', spine=1, **layout)
    # Changing family invalidates the cached faces. A later request with no family uses serif again.
    sans = request('paginate', spine=1, **layout, family='sans')
    assert sans['starts'] != counted['starts']
    assert request('paginate', spine=1, **layout) == counted
    assert request('next')['error'] == 'no book is open'
    assert request('open', **layout)['ok']
    first = request('jump', spine=1)
    second = request('next')
    other = request('paginate', spine=1, **wide)
    assert other['ok'] and other['starts'] != counted['starts']
    assert not request('paginate', spine=3, **wide)['ok']
    assert request('back') == first
    assert request('next') == second

    starts = [offset(first)]
    page = second
    while page['spine'] == 1:
        assert len(starts) < 32, 'reader did not leave the chapter'
        starts.append(offset(page))
        page = request('next')
    assert page['spine'] == 2 and len(starts) > 1
    assert counted == dict(ok=True, spine=1, spineCount=3, starts=starts)

    # A chosen point inside a page survives counting, even if reflow leads to different turns.
    mid = first['cells'][len(first['cells']) // 2][0]
    point = f"sanguine:1:1:{mid}:{first['progress'].split(':')[4]}"
    assert mid not in starts and request('open', progress=point, **layout)['progress'] == point
    assert request('paginate', spine=1, **layout) == counted
    assert request('resize', **wide)['progress'] == point


def fixture(book, chapters):
    with zipfile.ZipFile(hiawatha) as src, zipfile.ZipFile(book, 'w') as dst:
        for name in src.namelist():
            dst.writestr(name, chapters.get(name, src.read(name)))


with tempfile.TemporaryDirectory() as folder:
    book = Path(folder) / 'limits.epub'
    # One line per page. Use the last entry to test source size before parsing.
    full = b'<body>' + b'<p>x</p>' * 32768 + b'</body>'
    chapters = {'OEBPS/before.xhtml': full.ljust(524288),
                'OEBPS/intro.xhtml': full.replace(b'</body>', b'<p>x</p></body>'),
                'OEBPS/after.xhtml': b'<body/>'.ljust(524289)}
    fixture(book, chapters)
    with reader(book) as request:
        tiny = dict(width=40, height=40, size=20, margin=0)
        for spine in (1, 2):
            refused = request('paginate', spine=spine, **tiny)
            assert not refused['ok'] and 'starts' not in refused and 'limit' in refused['error']
        assert len(request('paginate', spine=0, **tiny)['starts']) == 32768

    blanks = b'<body><p>alpha' + b'<br/>' * 31 + b'omega</p><pre>x' + b'\n' * 18 + b'y</pre></body>'
    fixture(book, {'OEBPS/intro.xhtml': blanks, 'OEBPS/after.xhtml': b'<body/>'})
    with reader(book) as request:
        assert request('paginate', spine=2, **layout)['starts'] == []
        counted = request('paginate', spine=1, **layout)['starts']
        request('open', **layout)
        pages = [request('jump', spine=1)] + [request('next') for _ in range(4)]
        assert counted == list(map(offset, pages))
        assert pages[2]['cells'][0][6] > 0 and counted[2] == 36

    # The first chapter uses all 16 publisher slots. The second needs a different, wider face.
    rules = ''.join(f'@font-face{{font-family:F{i};src:url(f{i}.ttf)}}' for i in range(17))
    spans = ''.join(f'<span style="font-family:F{i}">x </span>' for i in range(16))
    text = 'wide words for measuring the face of this chapter ' * 40
    fixture(book, {
        'OEBPS/before.xhtml': f'<html><head><style>{rules}</style></head><body><p>{spans}</p></body></html>'.encode(),
        'OEBPS/intro.xhtml': f'<html><head><style>{rules}</style></head><body><p style="font-family:F16">{text}</p></body></html>'.encode(),
    })
    with zipfile.ZipFile(book, 'a') as dst:
        for i in range(16):
            dst.write('assets/fonts/test/FiraAscii-Regular.ttf', f'OEBPS/f{i}.ttf')
        dst.write('assets/fonts/Literata-Bold.ttf', 'OEBPS/f16.ttf')
    with reader(book) as request:
        fresh = request('paginate', spine=1, **layout)['starts']
    with reader(book) as request:
        assert request('paginate', spine=0, **layout)['starts'] == [0]
        assert request('paginate', spine=1, **layout)['starts'] == fresh
        assert request('open', **layout)['spine'] == 0
        turns = []
        for _ in range(12):
            page = request('next')
            if page['spine'] == 2:
                break
            turns.append(offset(page))
        assert turns == fresh
