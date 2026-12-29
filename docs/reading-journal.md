# Private reading journal

The journal keeps one reader's private record of each book: reads, status, dates, an optional rating, liked and disliked, a review, chapter thoughts, highlights and notes. **Nothing in it is posted anywhere.** The reader can export it as Markdown or plain text, for one book or many.

The working prototype is [journal.html](../prototypes/studio/journal.html). It runs offline in one file, at 390 px and on desktop, in the Ink theme with square corners and bold rules. It keeps its data in memory, so a reload restores the sample.

| Journal part | Where the reader meets it | Required |
| --- | --- | --- |
| Chapter thought | One quiet line between chapters: "End of Chapter II · + Thought" | No. The line never opens by itself. A setting removes it. |
| Finish a book | Finish in the reader bar, or Finish this book in the journal | Status only. Ink fills in the dates. Add a rating or review is optional. |
| Highlights and notes | Made in the reader; listed in the journal by location | No |
| Previous reads | Read again keeps each earlier read with its own entries | No |
| Export | Export in the journal, per book or for selected books | Reader chooses books, format, fields and private entries |

The list groups books by reading status. A line from the journal helps the reader recognize each book. Desktop shows the selected book beside the list. On a phone, tap a title to read the entries.

## Entry points

The prototype opens a state from its URL hash or from a parent message. A message can arrive at any time. It replaces the current state.

| Hash | Message | Opens |
| --- | --- | --- |
| `#chapter` | `{goal:'chapter'}` | War and Peace, end of Chapter II, quiet line closed |
| `#moby-chapter` | `{goal:'chapter', book:'Moby-Dick'}` | Moby-Dick, end of Chapter 3, The Spouter-Inn |
| — | `{goal:'chapter', book, chapter}` | The composer for that chapter, open and focused |
| `#finish`, `#moby-finish` | `{goal:'finish', book?, chapter?}` | The finish sheet. A book with a finished read opens Edit read instead. |
| `#export`, `#moby-export` | `{goal:'export', book?}` | Export. A named book is the only one selected. Otherwise all books are selected. |
| `#journal`, `#moby-book` | `{goal:'journal'}` | The book list, or one book's journal |

`book` is an exact title: War and Peace, Moby-Dick, The Brothers Karamazov, Anna Karenina or Pride and Prejudice. `chapter` is the reader's own label, such as `Ch. 3 · The Spouter-Inn`. The page shows sample prose only when the label matches the sample chapter. Any other chapter gets the end-of-chapter line and composer without prose. The thought keeps the reader's label, so demo text is never attributed to the wrong chapter.

**Back to reader** appears only when a parent message asked for the page. The page then sends `parent.postMessage({ink:'back'}, '*')`. A direct visit, a hash, or `{goal:'journal'}` shows no Back to reader. A message can set `from: 'reader'` or `from: 'tab'` to make the intent explicit.

## Export format

One export is one UTF-8 file with `\n` line endings and no byte order mark. The name is `<title-slug>-journal-<date>.md` for one book and `reading-journal-<date>.md` for several. Plain text uses `.txt`. The date in the name keeps a later export from replacing an earlier one.

This is the actual Moby-Dick export with default choices. The private highlight is left out.

```markdown
# Moby-Dick

by Herman Melville

- **Status:** Reading
- **Read:** 2nd time
- **Started:** 2 Dec 2026

## Chapter thoughts

### Chapter 1 · Loomings

*3 Dec 2026*

Funnier than I remembered. He sounds like a man talking himself into a bad idea.

## Highlights and notes

> Better sleep with a sober cannibal than a drunken Christian.

Chapter 3 · The Spouter-Inn, paragraph 70 · 28 Dec 2026

**Note:** Fear turns to friendship in one line.

## Previous reads

### Read 1: 12 Mar 2019 to 30 Apr 2019

- **Status:** Finished
- **Started:** 12 Mar 2019
- **Finished:** 30 Apr 2019
- **Rating:** 3 of 5
- **Liked:** Ishmael’s voice. The Spouter-Inn.
- **Disliked:** The whale anatomy chapters.

#### Review

Read it for a class. I skimmed the cetology and rushed the ending.

#### Highlights and notes

> I love to sail forbidden seas, and land on barbarous coasts.

Chapter 1 · Loomings, paragraph 14 · 13 Mar 2019

*Exported from Sanguine on 29 Dec 2026.*
```

The same entries in plain text:

```text
HIGHLIGHTS AND NOTES
--------------------

Chapter 3 · The Spouter-Inn, paragraph 70 (28 Dec 2026)
    Better sleep with a sober cannibal than a drunken Christian.
    Note: Fear turns to friendship in one line.
```

A batch starts with `# Reading journal` and a line such as `5 books, exported from Sanguine on 29 Dec 2026.` Each book then moves down one heading level.

| Export rule | Reason |
| --- | --- |
| Leave out an empty field or section. | A skipped rating must not read as zero. |
| Dates as `2 Dec 2026`. | Day and month cannot be mixed up between regions. |
| Location as part, chapter and paragraph in this edition. | People can find the passage. The engine's byte locator stays in the app. |
| Escape only Markdown structure: line-start `#`, `>`, `-`, `+`, `=`, `\|`, `1.`, and inline `` ` * _ [ ] < \ ``. | Raw files stay readable. User text renders as text in CommonMark. |
| Do not hard-wrap. Collapse three or more blank lines to one. | Editors wrap. Paragraph breaks survive. |
| Do not mention left-out private entries in the file. | A shared file must not show that private entries exist. The app shows the count. |
| Plain text indents quotes and notes by four spaces. | Quotes often begin with their own quotation marks. |

## Decisions

1. **The chapter-end prompt is a line, not a dialog.** It sits in the page flow between chapters. Turning the page passes it. Not now closes it with no record. Saved thoughts appear above the line on later visits.
2. **Only the status is required to finish.** Mark as finished records the status and end date. Open Add a rating or review now or later.
3. **Finishing is honest about progress.** The sheet says "You are at Chapter II" and offers Stopped and Paused next to Finished.
4. **A reread is a new read.** Read again starts read 2. Read 1 keeps its dates, rating, review and entries. Exports list it under Previous reads.
5. **Privacy is per entry.** A review, thought or highlight can be private. Export leaves private entries out unless the reader ticks Include private entries.
6. **The preview is the fallback.** Choose what to include opens the field list. The preview shows the exact file text. If Download or Copy fails, use Select the text.
7. **No integrations.** There is no Goodreads, Obsidian or other service. Markdown and plain text work in any editor or notes app.
8. **Batch export makes one file.** Browsers block several downloads from one click. One file also keeps a backup in one place.

## Ownership

| Thing | Owner | Notes |
| --- | --- | --- |
| Reads, status, dates, rating, liked, disliked, review, chapter thoughts | The reader's journal (proposed `journal` records) | Private to one library user |
| Highlights and their notes | Existing `annotation` records | The journal reads them. A `private` flag is new. |
| Where the chapter-end line appears, and the composer label | The reader (phone, desktop, e-reader) | Sends `{goal, book, chapter}` |
| Export text | The client, from its local copy | No server call. Works offline. |
| This prototype and this document | `prototypes/studio/journal.html`, `docs/reading-journal.md` | `build.py` bundles every `*.html`. `index.template` has no Journal tab yet. |

## Sync and reliability (proposal)

The server accepts `annotation`, `progress`, `vocabulary` and `review` operations today. `review` grades a saved word. Do not reuse it for book reviews.

1. Add one operation kind, `journal`, with two entity types: `read` and `thought`. Give each a UUID. Use the same envelope as annotations: `operationID`, `deviceID`, `entityID`, `baseRevision`, `action` and `patch`.
2. Apply a stale edit when none of its fields changed since its base. Otherwise keep it as `needsReview`, as annotations do. Two devices can then edit the rating and the review of one read without a conflict.
3. Save the local change and its outbox entry together. Retry with the same `operationID`. A deleted entry becomes a tombstone. Replaying an old save does not restore it.
4. Store a chapter thought's place as a version 1 Sanguine position at the chapter's end, plus the reader's chapter label. Use the label in exports. Use the position to open the chapter. See [reading position](reading-position.md).
5. Add an optional boolean `private` to the annotation patch. Old clients keep the field unchanged.
6. Keep journal data out of KOSync and Calibre imports. Calibre ratings can become a read later, as an explicit import.
7. The current app token has broad access. A journal is personal, so per-user scoping must exist before a shared library stores it.

Exports are one-way snapshots in v1. Import from them is not planned.

## Test cases

A scripted suite drove the prototype in Chromium (agent-browser). All 54 checks passed with no page errors.

| Area | Cases checked |
| --- | --- |
| Markdown file | Name `moby-dick-journal-2026-12-29.md`. Title and author. Private highlight left out (1 counted). Previous read with `3 of 5`. `Read: 2nd time`. Location line. One final newline. |
| Plain text file | `.txt` name. Underlined title. No Markdown marks. Four-space quote and note. Raw user text not escaped. |
| Batch | `reading-journal-2026-12-29.md`. Five `##` book headings. 3 private entries left out. The word "private" never appears. A skipped rating has no line. A two-paragraph review keeps its blank line. |
| Field choices | Rating, Previous reads, Notes, and Status and dates each switch off. Notes depend on Highlights. With everything off, only the title, author and export line remain. |
| Escaping | `# not a heading`, `> nor a quote`, `- nor a list`, `1. nor this`, `*stars*`, `<b>`, `[link](x)`. CR removed. Blank runs collapsed. CommonMark (markdown-it) renders each as literal text. |
| Chapter thoughts | `#chapter` shows the closed line. Not now adds nothing. An explicit Moby-Dick chapter opens the focused composer and saves to Chapter 3 · The Spouter-Inn, read 2. Chapter III of War and Peace shows no Chapter II prose. A Karamazov chapter keeps the label `Book VI · Chapter 1`. |
| Finish and edit | Defaults: Finished, today, no rating. Mark as finished works with the review fields closed. An end date before the start date blocks Save. Edit saves rating 4 and a review. Stopped relabels the end date. A reread shows the earlier read. A finished book opens the editor. Read again keeps read 1. |
| Export sheet | A named book preselects only that book. No book selects all five. Preview equals the export text. The format switch renames the file. None disables Download. Select the text selects the whole preview. |
| Downloads | Markdown (961 B), plain text (976 B) and batch with private entries (3,068 B) downloaded. Each file matched the preview byte for byte as UTF-8. |
| Embedding | A Journal tab visit and `{goal:'journal'}` show no back button. A reader message shows Back to reader, which sent `{ink:'back'}`. In a `sandbox="allow-scripts"` frame, the composer opened and Download selected the preview text, because the browser blocked the file without an error. |

Screenshots of each state are in `.amp/in/ux/journal-*.png`.

## Limitations

- In a sandboxed frame, downloads need `allow-downloads` and Copy needs clipboard permission. Without them, the page selects the text for the reader to copy.
- Paragraph numbers exist only for the sample text. The real app needs engine positions to number paragraphs per edition.
- Date fields use the browser's date format. Exports always use `2 Dec 2026`.
- In rendered Markdown, a single line break inside a paragraph joins two lines. Blank lines separate paragraphs.
- Data lives in memory. A reload restores the sample.
