# Limits

These checks hold Sanguine to what a reader repeats once a chapter is open, and to the memory the whole process uses on Linux. Each one has a control that must fail, so a check that cannot fail does not pass.

```sh
bench/limits/check.sh               # budgets and bytes, about 8 seconds; exits 1 on any failure
bench/limits/check.sh calibrate     # the lowest address-space limit the book passes with, and the resident peak
bench/limits/steps.sh pkg/sanguine/budget_tests.blood warm_turn "stay inside"   # about 40 seconds
blood run bench/limits/thread_counters.blood
```

## What each number counts

| Measure | Counts | Per | Where |
| --- | --- | --- | --- |
| `heap_allocs` | allocations | thread | `@budget(max_heap_allocs)`, `std.perf.heap_allocs()` |
| `heap_bytes` | bytes asked for; never goes down on free | thread | `std.perf.heap_bytes()`, no budget |
| `buffer_copies` | clones of an owned buffer; not bytes pushed into a buffer with room | thread | `@budget(max_buffer_copies)` |
| steps | Blood's own work count, the same in `--dev` and `--release` | thread | `@budget(max_steps)`; `std.perf.steps()` is 0 in native tests |
| resident peak | pages in memory (VmHWM) | process | the render tool prints `peak` |
| address space | everything mapped, with thread stacks and allocator arenas | process | `prlimit --as` enforces it |

## Budgets in pkg/sanguine/budget_tests.blood

The fixture is a 40-paragraph chapter in Literata at 1236×1648, size 44, margin 96: 285 lines on 14 pages.

| Wrapper | Allocations | Bytes | Copies | Steps: lowest pass → budget |
| --- | --- | --- | --- | --- |
| `warm_lay_out`, a layout with a breaker kept from the last one | 5 | 17232 | 0 | 5381557 → 5920000 |
| `warm_turn`, one page with a kept glyph cache and page buffer | 0 | 0 | 0 | 38712550 → 42600000 |
| a layout with a fresh breaker | 25 | | | |
| `lay_out_all` on 3 chapters, on one thread | 76 | | 0 | |

Allocations and copies are exact, because they do not vary. Each step budget is its lowest pass plus about a tenth, so a small rewrite does not trip it, and a real regression does. Ragged lines measure their looseness against a fixed room at their end, which raised `warm_lay_out`'s lowest pass about 2%, from 5272558.

`check.sh budgets` writes a control name to `build/budget-control`, and the first test then runs that control instead:

| Control | The regression it stands for | Trap |
| --- | --- | --- |
| `layout-heap` | the breaker is not kept | `heap_budget_exceeded` in `break_para` |
| `turn-heap` | the glyph cache is not kept | `heap_budget_exceeded` in `GlyphCache.sheet` |
| `turn-copy` | a turn keeps a clone of the page | `buffer_copy_budget_exceeded` |
| `layout-steps` | a quarter more text, on no more pages | `step_budget_exceeded` in `break_para` |
| `turn-steps` | a 2000-pixel-tall screen, everything warm | `step_budget_exceeded` in `fill_bytes_upto` |

Most of a page turn is clearing the page. A full page at size 30 with 24-pixel margins has 2451 glyphs, against 961, and still fits the turn budget. A bigger screen goes over it.

## Workers count on their own threads

`@budget` and every counter belong to one thread. With `PoolTasks`, `thread_counters.blood` shows the caller's count at 1 while its workers made 640 allocations on other threads. So a budget on a caller of `lay_out_all` or `Book.prepare` does not see the workers' work. Count inside the worker's closure, or run on one thread. The tests use `Tasks.Deterministic`, which runs every task on the caller's thread. Each chapter of `lay_out_all` costs 25 allocations because it makes a fresh `Breaker`.

## Bytes in check.sh

The book is `make_epub.py`'s default: 12 chapters of 60 paragraphs, 264 pages. The render tool runs on one thread (`BLOOD_THREADS=1`) and lays out the book twice and turns 132 pages. This gate builds `build/render-compact` with `--opt z`. The default speed build exceeded 10 MiB after MathML and multilingual layout were added. With SVG gradients, `--opt s` also exceeded the limit in repeated runs. Use `--opt z` for the smallest executable at some cost to layout speed. Do not attribute the compact build's memory results to the speed build.

| Check | Limit | Measured | Control |
| --- | --- | --- | --- |
| address space, enforced by `prlimit --as` | 16384 KiB | see `check.sh calibrate` | 8192 KiB must die with `arena_out_of_memory` (exit 101) |
| resident peak, read from VmHWM | 10240 KiB | about 10000 KiB on Europa | a 4000×4000 page must peak over the limit |

Set `AS_LIMIT_KIB`, `RSS_LIMIT_KIB` and `AS_CONTROL_KIB` for another book or tool, after `calibrate`.

Linux does not enforce a resident limit for one process (`RLIMIT_RSS` does nothing), so the resident check reads the peak after the run. Only a cgroup (`memory.max`) can enforce one, and that is a system setting, which these checks do not change.

Threads cost address space more than resident memory. Without a limit, 4 threads took about 374 MB of address space and 9.7 MB resident, against 12 MB and 8.3 MB on one thread. Under the 16384 KiB limit, a 4-thread run still passed, at about the one-thread speed. The pool probably started fewer threads, but nothing here shows that directly.

## For another package

1. Put each repeated step in a `priv fn` with `@budget(max_heap_allocs: N, max_buffer_copies: N, max_steps: HIGH)`, and call it once from a test.
2. Measure allocations, bytes and copies around the same call without the budget, and assert the exact numbers.
3. Run `steps.sh FILE FN TEST` for each wrapper, and set `max_steps` to its result plus about a tenth.
4. Add one control for each budget, which breaks only that budget, and add it to `check.sh budgets` with its trap.
