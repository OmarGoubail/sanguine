# Reading paths

A reading path turns a goal, such as "understand why some nations grow rich", into books, chapters and parts of chapters. It is optional. Sanguine works the same without it. This is a design proposal. Nothing here is implemented yet.

**Lead with one next step, keep the tree behind it.** Show the reader the next item to read. Show the whole tree as an outline the reader can open. An assistant may propose a tree, but only the reader accepts it. Every chapter it names must match the reader's own edition before the reader can start it.

```text
Goal: Understand why some nations grow rich            rev 3 · accepted
│
├─ How markets divide work
│   └─ Wealth of Nations, Book I, ch. 1–3      verified   read 100%   understood
│
└─ Money ─ read one of ─────────────────────── After: ch. 1–3 (uses the division of labour)
    ├─ Wealth of Nations, Book I, ch. 4        verified   read 40%    learning    ◀ Next up
    └─ Felix Martin, Money                     not in library  (cannot start)
```

The rest of this document gives the evidence from other learning products, the data contract and the open work.

## Other products point to one path with a visible map

| Pattern | Product and source | What Sanguine takes | What it leaves |
| --- | --- | --- | --- |
| Linear path replaces a free tree | Duolingo replaced its skill tree with one path in 2022. Learners "were not always sure how to navigate the tree" ([whitepaper](http://duolingo-papers.s3.amazonaws.com/reports/Duolingo_whitepaper_language_read_listen_write_speak_2024.pdf), [blog](https://blog.duolingo.com/new-duolingo-home-screen-design/), [handbook](http://handbook.duolingo.com/)). | One pinned next step. | Forced order. Some learners lost the map they liked ([NBC](https://www.nbcnews.com/tech/tech-news/duolingos-update-redesign-luis-von-ahn-interview-rcna44655)). Sanguine keeps the outline. |
| Prerequisite graph with "read one of" resources | Metacademy lists resources as "read one of the following". Dependencies must be needed, not only helpful, and the graph must be acyclic. Each dependency has a reason ([database format](https://github.com/metacademy/metacademy-content/wiki/Database-format), [editing guidelines](https://github.com/metacademy/metacademy-content/wiki/Editing-guidelines)). | Choice groups, few prerequisites, a reason on each. | Global concept graph. A Sanguine path belongs to one reader. |
| Mark topics done, learning or skipped | roadmap.sh lets a user mark each node done, learning or skipped, and can generate a roadmap with AI ([about](https://roadmap.sh/about), [premium](https://roadmap.sh/premium)). | Reader-set learning marks, including skipped. | Server-only accounts and team views. |
| Mastery comes from checks, not from viewing | Khan Academy raises a skill level only through exercises, quizzes and tests. Videos do not count ([mastery levels](https://support.khanacademy.org/hc/en-us/articles/5548760867853--How-do-Khan-Academy-s-Mastery-levels-work), [videos answer](https://support.khanacademy.org/hc/en-us/community/posts/360073652392)). | Reading progress never sets a learning mark. | Scores and points. |
| Chapters per session, with an optional alternative | MIT OpenCourseWare 14.01SC assigns "Chapter 4 … Sections 4.1-4.2" and marks a second textbook "(optional)" ([session page](https://ocw.mit.edu/courses/14-01sc-principles-of-microeconomics-fall-2011/pages/unit-1-supply-and-demand/applying-supply-and-demand), [syllabus](https://ocw.mit.edu/courses/14-01sc-principles-of-microeconomics-fall-2011/pages/syllabus/syllabus)). | Exact partial chapters and optional items. | Lecture schedules. |
| Daily plans that forgive missed days | YouVersion's Catch Me Up moves "today" to the last unfinished day. It does not mark missed days complete ([help](https://help.youversion.com/l/en/article/7de8qv7xuc-catch-me-up-on-android)). | Missed work never stacks and never counts as done. | Fixed calendars. Pacing is later work. |

Sanguine's own field guide already defers reading goals and streaks (`prototypes/studio/guide.html`). The earlier Reader hub practice in the `reading-with-amp` skill stored curriculum items as approximate text fractions and ticked them from furthest progress. It also noted that a tick does not prove understanding. This design keeps that warning and replaces the fractions with exact positions.

## Recommended interaction

| Option | Good for | Problem for Sanguine |
| --- | --- | --- |
| Path only | Knowing what to do next | Hides alternatives and the reason for the order |
| Map or graph only | Seeing the whole field | Too much on a phone or e-ink screen. No clear next step. |
| Day-by-day plan | Habit | Punishes missed days. Reading time varies by chapter. |
| **Path first, outline tree behind it** | Next step plus control | Needs clear states for choices and drafts |

Use the last option. The tree prototype (`prototypes/studio/paths.html`) follows it:

1. The goal is the heading. The current book and one primary action, "Continue reading", follow it.
2. "See the path" opens a table of contents grouped by topic. Each row shows one status. Open the step for details or reveal an alternative below it.
3. Map connects each reading to the ones that build on it, even across topics. Independent starting points stack on phones. The final note names its sources instead of crossing branches with lines.
4. Review an assistant draft separately. Accept individual changes or the whole draft. The current path stays in place until then.
5. Path settings holds history, agent access and pace. Catch me up moves "today" forward. It marks nothing done.

## Three signals, three owners

**Reading coverage is not learning.** Keep them separate in data and on screen.

| Signal | Values | Who sets it | Stored where |
| --- | --- | --- | --- |
| Reading coverage | Fraction of the item's range that the reader has reached | Derived from confirmed progress on the same edition | Nowhere. Each client computes it. |
| Learning mark | not started, learning, understood, skipped | Only the reader | `pathMark` records |
| Check state | verified, not in library, unresolved, changed | The owner's client and local engine | Computed locally when the path opens |

Coverage uses the furthest confirmed position, not the chosen one, so a rewind does not hide earlier reading. The client derives the furthest `(spine, offset)` per edition from the progress changes it already pulls from `/v1/changes`. A jump followed by a turn can raise coverage. That is why coverage never sets a learning mark.

## An item names an exact range in one edition

A reading item points to one edition and keeps two things:

- `contents`: the book's own contents entries, as the engine's `contents` reply gives them (`label`, `spine`, `fragment`). This is the human name and the way to resolve the range again.
- `range`: a half-open range `{start, end}` of [version 1 positions](reading-position.md). `end` is exclusive and may equal the chapter length, as for highlights.

`contents` holds the start entry and, when the range stops early, the end entry. A whole book has no range. A chapter runs from its contents entry to the next entry at the same or a lower depth. A range that crosses spine entries ends at the length of its last included entry, so its hash names text the range contains. A partial chapter uses `startQuote` or `endQuote`, at most 200 characters each, to set the start or the end.

Example from the controlled fixture `engine/bench/controlled/hiawatha.epub`. The engine reports the Introduction as spine 1 with no fragment. Its chapter text is 1900 bytes. Byte 206 starts "With their frequent repetitions,".

```json
{
  "id": "r9",
  "parent": null,
  "kind": "reading",
  "title": "Introduction, opening lines",
  "edition": "<edition of hiawatha.epub>",
  "contents": [{ "label": "Introduction", "spine": 1, "fragment": "" }],
  "range": {
    "start": "sanguine:1:1:0:704f0fb0dd187d67c6b8b2ef75a175bc9cce2fc9417d5f46d0b69998fcfbf98c",
    "end": "sanguine:1:1:206:704f0fb0dd187d67c6b8b2ef75a175bc9cce2fc9417d5f46d0b69998fcfbf98c"
  },
  "endQuote": "With their frequent repetitions,"
}
```

For the whole Introduction, `end` is `sanguine:1:1:1900:704f…`. Never store a percentage as the range.

## Validation stops invented books and chapters

Language models invent references. In one study, 18% of GPT-4 citations were fabricated, and 70% of the 23 book chapters it cited were fabricated. Many fabricated chapters named books that do not exist ([Walters and Wilder 2023](https://doi.org/10.1038/s41598-023-41032-5)). So an assistant's title or chapter name is a claim, not data.

The owner's client checks each proposed item with the local engine. The assistant never receives the result.

| Check state | Rule | Reader can |
| --- | --- | --- |
| verified | The edition is live in the library and its file digest matches. The contents entry exists with the same label. The range resolves and the engine can show its start. An optional quote matches the chapter text exactly once at the resolved place. | Start it |
| not in library | A candidate book: title, authors and optional identifiers only. No range. | See "Not in your library". Any chapter name shows as "AI says …, cannot check until the book is in your library". |
| unresolved | The label, entry or quote does not match, or the quote matches more than once. | Pick the right entry from the book's own contents |
| changed | The chapter fingerprint differs from the stored range, for example after a parser change or a new edition | Resolve again from the stored `contents` |

Rules:

- Never fix a range by searching for a repeated quote. A quote may set a place only when it matches exactly once, and the reader confirms it.
- Never move a range to another edition, even with the same title. Resolve it again from `contents` on the new edition.
- Open Library can confirm that a candidate book exists ([Search API](https://openlibrary.org/dev/docs/api/search), [ISBN API](https://openlibrary.org/dev/docs/api/books)). That is optional, needs the network, and does not verify a chapter.
- An agent names an edition only inside its grant. An edition outside the grant fails at intake as unknown, so the agent sends a candidate instead. Only the owner's client may show that the reader owns that candidate.

## Records and HTTP contract

The local copy is primary. The server holds a copy to sync devices, as the [local-first ideals](https://www.inkandswitch.com/essay/local-first) recommend. Paths use the existing `POST /v1/operations` envelope and `GET /v1/changes` feed from [reading-position.md](reading-position.md) and `server/README.md`.

| Kind | Entity | Written by | `edition` | Patch |
| --- | --- | --- | --- | --- |
| `path` | One tree | Owner only | empty | The whole tree below |
| `pathMark` | One mark for one node | Owner only | empty | `{pathID, nodeID, mark, on, note?}` |
| `pathDraft` | One assistant proposal | Agent grant with `paths.draft` | empty | Defined in [agent-access.md](agent-access.md), "Learning path proposals" |

The server already accepts `vocabulary` and `review` without an edition. It needs `path` and `pathMark` in its kind list and field checks. Marks are separate from the tree so that marking an item never conflicts with editing the tree.

A `path` patch:

```json
{
  "format": "sanguine-path/1",
  "title": "Understand why some nations grow rich",
  "goal": "Why are some countries rich and others poor?",
  "state": "active",
  "next": null,
  "agentDrafts": "allowed",
  "nodes": [
    { "id": "b1", "parent": null, "kind": "branch", "title": "How markets divide work" },
    { "id": "r1", "parent": "b1", "kind": "reading", "title": "Wealth of Nations, Book I, ch. 1–3",
      "edition": "<edition>", "contents": [{ "label": "<as the engine reports it>", "spine": 0, "fragment": "" }],
      "range": { "start": "sanguine:1:…", "end": "sanguine:1:…" } },
    { "id": "c1", "parent": null, "kind": "choice", "title": "Money: read one",
      "requires": [{ "id": "r1", "reason": "Uses the division of labour" }] },
    { "id": "r2", "parent": "c1", "kind": "reading", "title": "Wealth of Nations, Book I, ch. 4",
      "edition": "<edition>", "contents": [], "range": { "start": "sanguine:1:…", "end": "sanguine:1:…" } },
    { "id": "r3", "parent": "c1", "kind": "reading", "title": "Money: The Unauthorised Biography",
      "candidate": { "title": "Money: The Unauthorised Biography", "authors": ["Felix Martin"], "identifiers": [] } },
    { "id": "s1", "parent": null, "kind": "step", "title": "Write one paragraph: what makes a nation rich?" }
  ]
}
```

| Field | Rule |
| --- | --- |
| `id` | Unique in the path. Accepted draft steps keep their draft IDs. A draft step's `label` becomes `title`, its `quote` becomes `startQuote`, and its `end` entry becomes the second `contents` entry. |
| `kind` | `branch` and `choice` have only a title. A choice means "read one of its children". `reading` has `edition` and `range`, or `candidate`, never both. `step` is a task with no book, such as a closing summary. |
| `requires` | Node IDs in the same path, each with a reason of at most 120 characters. The graph must be acyclic. It never blocks starting an item. |
| `state` | `active`, `paused`, `finished` or `archived`. Archived paths keep their marks. |
| `next` | A node the reader pinned, or `null` to compute "Next up". |
| `agentDrafts` | `allowed` or `locked`. Locked refuses new drafts for this path. |
| Limits | 200 nodes, depth 6. Path title 80 characters, node title 120, note 280, quote 200, plain text only. The whole patch stays below the 1 MiB body limit. |

Revisions follow the existing rules. Send the confirmed `path` revision as `baseRevision`. A stale `path` write becomes `needsReview` and the reader chooses, as for a stale progress choice. A stale `pathMark` write merges when no field changed since its base, as for annotations. The same operation ID with the same body returns the first receipt.

Accepting a draft is one `path` write by the owner. The client also records which draft steps it accepted. The agent reads only the outcome: pending, accepted, declined or partly accepted, with the accepted step IDs. The agent never sees check states, ranges, coverage or marks.

## Offline and editing behaviour

- Store each path, its marks and pending operations in one local file per path, saved together, like `sync.json`. Edits, marks and "Next up" work offline.
- Coalesce unsent edits to one path before assigning an operation ID. After sending, retry the exact request.
- A draft that arrives while the reader edits the same path stays a draft against its base revision. The client shows it against the current revision. It never merges a draft by itself.
- Removing a book from the library, or trashing it, turns its items into "not in library". Marks remain.
- Deleting a node removes its marks from the display. The `pathMark` records stay until the reader deletes the path, so an undo restores them.
- A new edition of the same book does not move ranges. The items show "changed" until the reader resolves them again.

## Open work and limits

1. **Exact chapter starts need one engine call.** `jump` puts a fragment at the top of a page. It does not return the fragment's byte offset in the chapter text. Add a layout-free `locate {spine, fragment}` to `desk` that returns that offset. Until then, use whole spine entries or a unique quote. This document did not test fragment entries.
2. **Coverage across spine entries needs chapter lengths.** The client can cache each entry's text length when it parses it. Without lengths, show reached chapters out of total chapters.
3. **The server needs `path` and `pathMark`** in `server/sync.blood`, with field checks and model tests for stale edits and replays.
4. **The example uses one fixture.** The Hiawatha anchors above came from the local `desk` build on 29 December 2026. The economics anchors are placeholders until a Wealth of Nations edition is in a test library.
5. **No user testing.** The interaction choice comes from product documentation and published studies, not from Sanguine readers.
