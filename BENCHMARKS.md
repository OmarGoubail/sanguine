# Benchmarks

> **Initial findings only. Do not treat these numbers as fact yet.** They come from one controlled run on one machine with one book. Sanguine's engine has changed since, and nobody has repeated the run on a phone or an e-reader. Expect the numbers to move.

These results compare Sanguine's layout engine with two other EPUB engines:

- **Blaze**, the engine in Kobalt.
- **CREngine**, the engine in KOReader and CoolReader.

## Results

Each engine laid out *The Song of Hiawatha*, with cached files, on one CPU core of a Linux desktop. Each engine ran in 31 fresh processes, and every time below is a median. First page does not include process start or font loading.

| Measure | Sanguine | Blaze (Kobalt) | CREngine (KOReader) |
| --- | ---: | ---: | ---: |
| First page | **1.09 ms** | 2.27 ms | 3.58 ms |
| Page turn | **0.044 ms** | 0.303 ms | 0.258 ms |
| Jump to a place | 0.263 ms | 1.257 ms | **0.104 ms** |
| Peak memory in a session | **14.86 MiB** | 22.35 MiB | 23.25 MiB |

Lower is better. Bold marks the lowest value in each row.

```text
First page (ms)   Sanguine  ███▏               1.09
                  Blaze     ██████▍            2.27
                  CREngine  ██████████         3.58

Page turn (ms)    Sanguine  █▍                 0.044
                  Blaze     ██████████         0.303
                  CREngine  ████████▌          0.258
```

## Why these are not conclusions yet

- **One book, one machine.** Hiawatha is short and simple. Long books, heavy CSS, images and other scripts may change the ranking.
- **The engines do different work.** CREngine lays out the whole book when it opens and jumps faster afterwards. Sanguine and Blaze lay out only what they show. A row says how fast each engine does that row's step, not which engine is faster overall.
- **The text must match.** We compare the full passage each engine draws. Earlier runs had differences after a size change and on *Moby-Dick*, which made those rankings invalid. A faster result with missing text is not a win.
- **These numbers are old.** They predate later engine work, including the ragged-line change, which added about 2% to the layout step count.
- **Not device timings.** Phone, Mac and e-ink timings will differ.

## Reproduce

The harness and drivers are in [engine/bench](engine/bench). [engine/README.md](engine/README.md) explains how to build Blaze and CREngine from their own sources and run `bench first`, `bench full`, `bench lines` and the session run on `bench/controlled/hiawatha.epub`. Run nothing else on the machine while you time.
