"""Linux desk benchmark. Run from engine/ after blood build desk.main -o build/desk:

    timeout 90 taskset -c 0 python3 -I bench/session/desk.py --runs 21
    timeout 300 taskset -c 0 python3 -I bench/session/desk.py --oracle

Add --counter build/desk-count to check every page start against that binary's
paginate replies (--oracle), or keep it busy on another CPU during the lifecycle
(use taskset -c 0,1). A fresh count starts before launch; warm repeats the entire
book in the same process. Neither uses a client cache.

Times run from launch (fresh) or request write (warm) through the reply newline,
including drawing, serialization and pipes, excluding client JSON and pixel decoding.
No OS cache flush. Peak KiB is the desk process's VmHWM, not Python's. The oracle
uses only open and next, never a count API. Its array is indexed by spine.
"""
import argparse
import base64
from collections import defaultdict
from contextlib import contextmanager
import hashlib
import json
import multiprocessing as mp
import os
from pathlib import Path
import re
import resource
import signal
import subprocess
from time import perf_counter_ns


BASE = dict(width=600, height=800, size=24, margin=32)
REFLOW = dict(width=520, height=600, size=26, margin=20)
# First deliberate turn in each middle chapter with BASE and the bundled Literata.
# Fixed passages catch a changed normalization, a wrong turn, or a shifted resume.
BOOKS = [
    ('bench/controlled/hiawatha.epub', 3,
     'sanguine:1:1:660:704f0fb0dd187d67c6b8b2ef75a175bc9cce2fc9417d5f46d0b69998fcfbf98c',
     'Should you ask where Nawadaha'),
    ('../prototypes/assets/books/warpeace.epub', 368,
     'sanguine:1:184:823:9a844fe1fea6297672f0a3eafddb81fc858fcffdcbcbca46a03e60b9ba715756',
     'in French, German, and Latin,'),
]


def require(ok, reason):
    if not ok:
        raise RuntimeError(reason)


def timeout(signum, frame):
    raise TimeoutError('desk did not reply within 5 seconds')


def peak_kib(reader):
    status = Path(f'/proc/{reader.pid}/status').read_text()
    return int(re.search(r'VmHWM:\s+(\d+)', status)[1])


@contextmanager
def session(desk, book, samples):
    env = dict(os.environ, BLOOD_THREADS='1', SANGUINE_PUBLISHER_FONTS='1')
    env.pop('SANGUINE_MATH_FONT', None)
    env.pop('SANGUINE_FALLBACK_FONTS', None)
    start = perf_counter_ns()
    with subprocess.Popen([desk, book, 'assets/fonts/Literata'], env=env, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as reader:
        def ask(op, label=None, **args):
            nonlocal start
            request = json.dumps(dict(op=op, **args)).encode() + b'\n'
            signal.alarm(5)
            before = start or perf_counter_ns()
            reader.stdin.write(request)
            reader.stdin.flush()
            line = reader.stdout.readline(1024 * 1024)
            elapsed = perf_counter_ns() - before
            signal.alarm(0)
            start = None
            require(line.endswith(b'\n'), f'{op}: missing, truncated or oversized reply')
            reply = json.loads(line)
            require(reply.get('ok') is True, f"{op}: {str(reply.get('error'))[:160]}")
            if label:
                samples[label].append(elapsed / 1e6)
            if op not in ('quote', 'paginate'):
                width, height = reply['width'], reply['height']
                if 'width' in args:
                    require((width, height) == (args['width'], args['height']), f'{op}: wrong size')
                pixels = base64.b64decode(reply['pixels'], validate=True)
                require(len(pixels) == width * height, f'{op}: wrong raster length')
            return reply

        try:
            yield ask, reader
            reader.stdin.close()
            require(reader.wait(timeout=5) == 0, 'desk failed on EOF')
        finally:
            signal.alarm(0)
            if reader.poll() is None:
                reader.kill()


def same(a, b):
    for key in ('progress', 'spine', 'text', 'cells', 'pixels'):
        require(a[key] == b[key], f'restored page changed: {key}')


def lifecycle(desk, book, spines, saved, quote, samples, peaks):
    middle = spines // 2
    offset = int(saved.split(':')[3])

    def check(ask, page):
        require(page['progress'] == saved and page['spine'] == middle, 'wrong saved position')
        require(any(c[0] == offset for c in page['cells']), 'saved byte not visible')
        text = ask('quote', start=offset, end=offset + len(quote.encode()))['quote']
        require(text == quote and quote in page['text'], 'wrong passage')

    with session(desk, book, samples) as (ask, reader):
        first = ask('open', 'fresh_open', **BASE)
        peaks['open'].append(peak_kib(reader))
        same(first, ask('open', 'warm_open', **BASE))
        chapter = ask('jump', 'jump', spine=middle)
        require(chapter['spine'] == middle, 'jump missed middle chapter')
        turned = ask('next', 'next')
        check(ask, turned)
        same(chapter, ask('back', 'back'))
        require(ask('jump', 'jump_away', spine=middle + 1)['spine'] == middle + 1, 'jump failed')
        same(chapter, ask('jump', 'jump_back', spine=middle))
        same(turned, ask('next'))
        resized = ask('resize', 'resize', **REFLOW)
        check(ask, resized)
        same(turned, ask('resize', 'resize_back', **BASE))
        same(resized, ask('open', 'warm_resume', progress=saved, **REFLOW))
        check(ask, resized)
        peaks['lifecycle'].append(peak_kib(reader))
    with session(desk, book, samples) as (ask, reader):
        resumed = ask('open', 'fresh_resume', progress=saved, **REFLOW)
        same(resized, resumed)
        check(ask, resumed)
        peaks['resume'].append(peak_kib(reader))


def oracle(desk, book, spines, settings):
    starts = [[] for _ in range(spines)]
    digest = hashlib.sha256()
    with session(desk, book, {}) as (ask, reader):
        page = ask('open', **settings)
        require(page['spine'] == 0, 'did not open first spine')
        for _ in range(12000):
            spine = page['spine']
            starts[spine].append(int(page['progress'].split(':')[3]))
            digest.update((page['progress'] + '\n').encode())
            following = ask('next')
            if page['progress'] == following['progress']:
                require(spine == spines - 1, f'premature stop at spine {spine}')
                same(page, following)
                counts = list(map(len, starts))
                return starts, dict(settings=settings, pages=sum(counts), by_spine=counts,
                                    progress_sha256=digest.hexdigest(), peak_kib=peak_kib(reader))
            if following['spine'] == spine:
                require(int(following['progress'].split(':')[3]) > starts[spine][-1],
                        f'non-forward turn at spine {spine}')
            else:
                require(spine < following['spine'] < spines, 'non-forward chapter change')
            page = following
    raise RuntimeError('no end within 12000 pages')


def count(counter, book, settings, starts):
    fresh, warm, peaks = [], [], []
    for _ in range(3):
        before = perf_counter_ns()
        with session(counter, book, {}) as (ask, reader):
            for samples in (fresh, warm):
                for i, offsets in enumerate(starts):
                    reply = ask('paginate', spine=i, **settings)
                    require(reply['spine'] == i and reply['spineCount'] == len(starts)
                            and reply['starts'] == offsets, f'page starts differ at spine {i}')
                samples.append((perf_counter_ns() - before) / 1e6)
                before = perf_counter_ns()
            peaks.append(peak_kib(reader))
    return dict(fresh_ms=stats(fresh), warm_ms=stats(warm), peak_kib=stats(peaks))


def background(counter, book, spines, cpu, pipe):
    os.sched_setaffinity(0, {cpu})
    signal.signal(signal.SIGALRM, timeout)
    with session(counter, book, {}) as (ask, reader):
        for i in range(20000):
            reply = ask('paginate', spine=i % spines, **BASE)
            require(reply['spine'] == i % spines and reply['spineCount'] == spines, 'wrong spine')
            if i == 0:
                pipe.send('ready')
            if pipe.poll():
                pipe.send(dict(entries=i + 1, peak_kib=peak_kib(reader)))
                return
    raise RuntimeError('background count exceeded 20000 entries')


def stats(values):
    values = sorted(values)
    n = len(values)
    return dict(n=n, p50=round(values[(n - 1) // 2], 3),
                p95=round(values[(95 * n - 1) // 100], 3), max=round(values[-1], 3))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--desk', default='build/desk')
    parser.add_argument('--runs', type=int, default=21)
    parser.add_argument('--oracle', action='store_true')
    parser.add_argument('--counter')
    args = parser.parse_args()
    if not 1 <= args.runs <= 100:
        parser.error('use 1 to 100 runs')
    signal.signal(signal.SIGALRM, timeout)
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    resource.setrlimit(resource.RLIMIT_AS, (512 << 20, 512 << 20))
    cpus = sorted(os.sched_getaffinity(0))
    if args.counter and not args.oracle:
        require(len(cpus) >= 2, 'concurrent counting needs two CPUs')
        os.sched_setaffinity(0, {cpus[0]})
    for book, spines, saved, quote in BOOKS:
        if args.oracle:
            for settings in (BASE, REFLOW):
                starts, result = oracle(args.desk, book, spines, settings)
                if args.counter:
                    result['count'] = count(args.counter, book, settings, starts)
                print(json.dumps(dict(book=book, **result)), flush=True)
        else:
            times, peaks = defaultdict(list), defaultdict(list)
            concurrent = None
            if args.counter:
                parent, child = mp.Pipe()
                worker = mp.Process(target=background, args=(args.counter, book, spines, cpus[1], child))
                worker.start()
                child.close()
            try:
                if args.counter:
                    require(parent.poll(6) and parent.recv() == 'ready', 'counter failed to start')
                for _ in range(args.runs):
                    lifecycle(args.desk, book, spines, saved, quote, times, peaks)
            finally:
                if args.counter:
                    parent.send('stop')
                    worker.join(6)
                    if worker.is_alive():
                        worker.kill()
                        worker.join()
                    require(worker.exitcode == 0, 'counter failed')
                    concurrent = parent.recv()
                    parent.close()
            print(json.dumps(dict(book=book, ms={k: stats(v) for k, v in times.items()},
                                  peak_kib={k: stats(v) for k, v in peaks.items()},
                                  concurrent=concurrent)), flush=True)
