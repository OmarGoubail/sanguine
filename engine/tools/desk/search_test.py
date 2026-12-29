"""Run from engine/ after building build/desk. Exercise the bridge against a disposable EPUB."""
import hashlib
import json
import signal
import subprocess
import tempfile
import zipfile
from pathlib import Path


def ask(op, ok=True, **fields):
    reader.stdin.write(json.dumps(dict(op=op, **fields)).encode() + b'\n')
    reader.stdin.flush()
    line = reader.stdout.readline(256 * 1024)
    assert line.endswith(b'\n'), 'missing or oversized reply'
    reply = json.loads(line)
    assert reply['ok'] == ok, (op, reply.get('error'))
    return reply


def timeout(*_):
    raise TimeoutError('desk timed out')


signal.signal(signal.SIGALRM, timeout)
settings = dict(width=320, height=240, size=18, margin=12)
with tempfile.TemporaryDirectory() as folder:
    book = Path(folder) / 'test.epub'
    # A fragment inside a line, repeated text across runs, a width-changing fold and overlapping matches.
    text = '中 Café & Cafe\u0301\u0327 K ababa'
    chapter = '<body><p>中  Caf<i>é</i> &amp; <span id="two">Cafe\u0301\u0327</span> K ababa<a id="tail"/></p></body>'
    with zipfile.ZipFile('bench/controlled/hiawatha.epub') as src, zipfile.ZipFile(book, 'w') as dst:
        for name in src.namelist():
            data = src.read(name)
            if name == 'OEBPS/intro.xhtml':
                data = chapter.encode()
            elif name == 'OEBPS/content.opf':
                data = data.replace(b'</manifest>', b'<item id="empty" href="empty.xhtml" media-type="application/xhtml+xml"/></manifest>')
                data = data.replace(b'<itemref idref="c2"', b'<itemref idref="empty"/><itemref idref="c2"')
            elif name == 'OEBPS/after.xhtml':
                # One match crosses the parser's 8192-byte seam. Another crosses the search budget.
                seam = b'x ' * 4094 + b'left right '
                filler = b'x ' * ((2**21 - 3 - len(seam)) // 2)
                data = b'<body><p>' + seam + filler + b'Needle</p><p>Heading Needle</p></body>'
            dst.writestr(name, data)
        dst.writestr('OEBPS/empty.xhtml', '<body/>')

    digest = hashlib.sha256(text.encode()).hexdigest()
    with subprocess.Popen(['build/desk', book, 'assets/fonts/Literata'],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as reader:
        signal.alarm(15)
        try:
            original = ask('open', **settings)
            place = ask('locate', spine=1, fragment='two')
            assert place['offset'] == 12 and place['chapterBytes'] == len(text.encode())
            assert place['progress'] == f'sanguine:1:1:12:{digest}'
            assert place['endProgress'] == f'sanguine:1:1:{len(text.encode())}:{digest}'
            assert ask('locate', spine=1, fragment='tail')['progress'] == ask('locate', spine=3)['progress']
            ask('locate', ok=False, spine=2)
            hits = ask('search', query='CAFÉ')['hits']
            assert [(h['start'], h['end'], h['quote']) for h in hits] == [(4, 9, 'Café'), (12, 20, 'Cafe\u0301\u0327')]
            for query in ['cafe', 'CAFE\u0301', 'cafê']:
                assert ask('search', query=query, spine=1)['hits'] == hits
            assert hits[1]['before'] + hits[1]['quote'] + hits[1]['after'] == text
            assert hits[1]['progress'] == place['progress'] and hits[1]['endProgress'] == f'sanguine:1:1:20:{digest}'
            assert ask('search', query='Café', exact=True, spine=1)['hits'] == hits[:1]
            assert ask('search', query='Cafe', exact=True, spine=1)['hits'][0]['quote'] == 'Cafe'
            ask('search', ok=False, query='\u0301')
            assert not ask('search', query='CAFÉ', exact=True)['hits']
            assert not ask('search', query='Café', spine=2)['hits']
            assert ask('search', query='left right', spine=3)['hits'][0]['start'] == 8188
            assert not ask('search', query='NeedleHeading', spine=3, cursor='3:2097100')['hits']
            cursor = ''
            found = []
            for _ in range(5):
                batch = ask('search', query='Needle', cursor=cursor)
                assert not batch['skipped']
                found.extend(batch['hits'])
                if not batch['more']:
                    break
                assert batch['cursor'] != cursor
                cursor = batch['cursor']
            assert not batch['more'] and [h['start'] for h in found] == [2**21 - 3, 2**21 + 11]
            assert not found[0]['after'] and found[1]['before'] == 'Heading '
            assert ask('search', query='k', spine=1)['hits'][0]['quote'] == 'K'
            first = ask('search', query='aba', exact=True, limit=1, spine=1)
            assert first['more'] and first['hits'][0]['start'] == 25
            last = ask('search', query='aba', exact=True, limit=1, spine=1, cursor=first['cursor'])
            assert not last['more'] and last['hits'][0]['start'] == 27
            assert last['hits'][0]['endProgress'] == place['endProgress']
            for extra in [dict(limit=0), dict(limit=61), dict(cursor='1:1'), dict(cursor='1:999'),
                          dict(cursor='1:0', spine=2), dict(cursor='01:0'), dict(cursor='2:0:')]:
                ask('search', ok=False, query='aba', **extra)
            for query in ['', '   ', '中' * 201]:
                ask('search', ok=False, query=query)
            ask('locate', ok=False, spine=1, fragment='missing')
            ask('locate', ok=False, spine=4)
            assert ask('resize', **settings) == original
            assert ask('jump', spine=1, fragment='tail')['spine'] == 3
            hit = ask('search', query=' cafe', spine=1)['hits'][1]
            assert hit['start'] == 11 and hit['quote'] == ' Cafe\u0301\u0327'
            point = hit['openProgress']
            assert point == hits[1]['progress']
            assert ask('open', progress=point, **settings)['progress'] == point
            assert ask('quote', start=hit['start'], end=hit['end'])['quote'] == hit['quote']
            assert ask('resize', width=220, height=280, size=24, margin=16)['progress'] == point
        finally:
            reader.kill()
            signal.alarm(0)
