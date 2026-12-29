package main

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type jacketCase struct {
	Name, Body, BookEdition, Theme, Title, Hash, SVGSHA256 string
	Authors                                                []string
	OK                                                     bool
	Shapes, SVGBytes                                       int
	Error                                                  refusal
}

func jacketCases(t *testing.T) []jacketCase {
	t.Helper()
	var f struct{ Cases []jacketCase }
	b, err := os.ReadFile("../Fixtures/jackets.json")
	if err != nil || json.Unmarshal(b, &f) != nil || len(f.Cases) == 0 {
		t.Fatalf("Invalid jacket fixtures: %v", err)
	}
	return f.Cases
}

// The desktop paints native bitmaps. Frame the budgeted art in the Studio
// template here to compare geometry, palette and metadata with its goldens.
func (f jacketCase) svg(art *jacketArt) string {
	c := art.colors(f.Theme)
	text := c[art.title]
	size, lines, authors := jacketText(f.Title, f.Authors)
	esc := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;", "'", "&apos;").Replace
	var b strings.Builder
	fmt.Fprintf(&b, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 140 208" width="140" height="208" role="img" aria-label="Jacket for %s"><rect x="0" y="0" width="140" height="208" fill="%s"/><svg x="0" y="0" width="140" height="112" viewBox="0 0 140 112" overflow="hidden">`, esc(jacketCut(f.Title, 200, false)), c[art.ground])
	for _, s := range art.shapes {
		b.WriteString(s.svg(c))
	}
	fmt.Fprintf(&b, `</svg><path d="M 6 118 H 134" fill="none" stroke="%s" stroke-width="3"/>`, text)
	for i, l := range lines {
		fmt.Fprintf(&b, `<text x="12" y="%s" font-family="Georgia,serif" font-weight="700" font-size="%g" fill="%s">%s</text>`, coord(126+size+float64(i)*size*1.1), size, text, esc(l))
	}
	fmt.Fprintf(&b, `<text x="12" y="200" font-family="ui-monospace,monospace" font-size="8" letter-spacing="1" fill="%s">%s</text></svg>`, text, esc(authors))
	return b.String()
}
func TestReviewJacketGoldens(t *testing.T) {
	for _, f := range jacketCases(t) {
		t.Run(f.Name, func(t *testing.T) {
			v := parseInput([]byte(f.Body), "", 16384)
			ed := f.BookEdition
			if ed == "" {
				ed = v.get("edition").str()
			}
			art, e := checkJacket(v, ed)
			if !f.OK {
				if e == nil || e.Status != f.Error.Status || e.Code != f.Error.Code || e.Pointer != f.Error.Pointer || e.Error() != f.Error.Message {
					t.Fatalf("got %+v, want %+v", e, f.Error)
				}
				return
			}
			if e != nil || art.count != f.Shapes || art.hash != f.Hash {
				t.Fatal("wrong normalized spec", e)
			}
			svg := f.svg(art)
			if len(svg) != f.SVGBytes || fmt.Sprintf("%x", sha256.Sum256([]byte(svg))) != f.SVGSHA256 {
				t.Fatalf("SVG mismatch (%d vs %d bytes)", len(svg), f.SVGBytes)
			}
			if !art.paint(make([]byte, 290*408*4), "../../engine/assets/fonts/Literata", f.Theme, f.Title, f.Authors) {
				t.Fatal("cannot paint jacket")
			}
		})
	}
}

func inboxDraft(t *testing.T, a *app, file, body string) {
	t.Helper()
	dir := filepath.Join(a.db.root, "agent", "inbox", "not-a-grant")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, file+".json"), []byte(body), 0600); err != nil {
		t.Fatal(err)
	}
}
func reviewSteps(t *testing.T, a *app, cmds ...string) {
	t.Helper()
	for _, cmd := range cmds {
		if err := a.action(cmd, "", ""); err != nil {
			t.Fatal(cmd, err)
		}
		deadline := time.Now().Add(8 * time.Second)
		for a.review.pending != nil || a.review.checking != nil {
			if time.Now().After(deadline) {
				t.Fatal("timeout", cmd)
			}
			if !a.reviewPoll() {
				time.Sleep(time.Millisecond)
			}
		}
		_ = a.model()
	}
}

func TestReviewJacketIntakeAndUndo(t *testing.T) {
	a := openFixture(t)
	defer a.reviewClose()
	digest := a.chosen
	spec := jacketCases(t)[0].Body
	spec = strings.Replace(spec, parseInput([]byte(spec), "", 16384).get("edition").str(), digest, 1)
	body := fmt.Sprintf(`{"draftID":%q,"book":%q,"spec":%s}`, uuid(), digest, spec)
	inboxDraft(t, a, "1", body)
	inboxDraft(t, a, "2", body)
	inboxDraft(t, a, "3", strings.Replace(body, `"cx":98`, `"cx":4`, 1))
	inboxDraft(t, a, "4", strings.Replace(body, `"cx":98`, `"cx":4,"cx":98`, 1))
	reviewSteps(t, a, "view Jackets", "review preview 0")
	s := a.review.data
	if len(s.Drafts) != 1 || len(s.Rejected) != 2 || s.Rejected[0].Code != "draft_id_reused" || s.Rejected[1].Pointer != "/spec/shapes/0/cx" {
		t.Fatal("bad intake", s.Rejected)
	}
	if strings.Contains(fmt.Sprint(a.model()), "not-a-grant") {
		t.Fatal("showed inbox as an agent")
	}
	pixels := make([]byte, 290*408*4)
	if !a.reviewCover(a.model()["jacket"].(string), pixels) || a.reviewCover(digest, pixels) {
		t.Fatal("preview changed cover")
	}
	reviewSteps(t, a, "review accept", "view Jackets", "review accepted", "review preview 0", "review original")
	if a.reviewCover(digest, pixels) {
		t.Fatal("did not restore original")
	}
	reviewSteps(t, a, "review undo")
	if !a.reviewCover(digest, pixels) || a.db.verify(digest) != nil {
		t.Fatal("undo or ebook changed")
	}
}

func TestReviewPathChecksAndNavigation(t *testing.T) {
	a := openFixture(t)
	defer a.reviewClose()
	digest := a.chosen
	before := a.l.find(digest).Progress
	var h heading
	for _, entry := range a.r.toc {
		if strings.Contains(entry.Label, "Loomings") {
			h = entry
			break
		}
	}
	reading := fmt.Sprintf(`"kind":"reading","edition":%q,"spine":%d,"fragment":%q`, digest, h.Spine, h.Fragment)
	inboxDraft(t, a, "path", fmt.Sprintf(`{"draftID":%q,"path":{"format":"sanguine-path/1","tree":null,"baseRevision":0,"title":"Voyages","steps":[{"kind":"branch","id":"topic","label":"The ocean"},{"id":"one","parent":"topic",%s,"label":%q,"quote":"Call me Ishmael"},{"id":"wrong",%s,"label":"Wrong title"},{"id":"several",%s,"label":%q,"quote":"the"},{"id":"task","kind":"step","label":"Compare narrators","requires":[{"id":"wrong","reason":"Read first"}]}]}}`, uuid(), reading, h.Label, reading, reading, h.Label))
	reviewSteps(t, a, "view Paths", "review draft 0", "review node 0", "review toggle")
	r := &a.review
	if !r.checks["one"].verified() || r.checks["wrong"].verified() || r.checks["several"].verified() {
		t.Fatalf("checks: %+v", r.checks)
	}
	if s := a.model()["summary"].(string); !strings.Contains(s, "top level") || !strings.Contains(s, "no longer waits") {
		t.Fatal(s)
	}
	reviewSteps(t, a, "review acceptPath")
	f := r.data.Paths[r.selected]
	if len(f.Path.Nodes) != 2 || f.Path.Nodes[0].Parent != "" || len(f.Path.Nodes[1].Requires) != 0 || f.Path.Nodes[0].Range == nil {
		t.Fatal(f)
	}
	reviewSteps(t, a, "review undo", "review decline", "review undo", "review acceptPath", "review node 0", "review mark understood")
	if r.data.Paths[r.selected].nextUp(r.checks) != 1 {
		t.Fatal("mark did not move next up")
	}
	reviewSteps(t, a, "review undo", "review map", "review next")
	if a.r == nil || !strings.Contains(a.r.chapter(), "Loomings") || a.l.find(digest).Progress != before {
		t.Fatal("path navigation changed saved position")
	}
}

func TestReviewPathRevisions(t *testing.T) {
	a := openFixture(t)
	defer a.reviewClose()
	add := func(file, tree string, rev int, steps string) {
		inboxDraft(t, a, file, fmt.Sprintf(`{"draftID":%q,"path":{"format":"sanguine-path/1","tree":%s,"baseRevision":%d,"title":"Voyages","steps":[%s]}}`, uuid(), tree, rev, steps))
	}
	add("new", "null", 0, `{"kind":"step","id":"one","label":"Compare ships"}`)
	reviewSteps(t, a, "view Paths", "review draft 0", "review acceptPath", "review node 0", "review mark learning")
	id := a.review.selected
	tree := fmt.Sprintf("%q", id)
	for _, name := range []string{"1", "2"} {
		add(name, tree, 1, `{"kind":"step","id":"two","label":"Compare crews"}`)
	}
	add("3", tree, 1, `{"kind":"step","id":"three","label":"Compare captains"}`)
	add("cycle", tree, 1, `{"kind":"step","id":"a","label":"A","requires":[{"id":"b","reason":"B"}]},{"kind":"step","id":"b","label":"B","requires":[{"id":"a","reason":"A"}]}`)
	reviewSteps(t, a, "view Paths", "review draft 1", "review acceptPath", "review draft 2")
	if len(a.review.data.Rejected) != 1 || a.action("review acceptPath 2", "", "") == nil {
		t.Fatal("accepted cyclic or colliding steps")
	}
	reviewSteps(t, a, "review draft 3")
	if a.action("review acceptPath", "", "") == nil || a.review.data.Paths[id].Revision != 2 {
		t.Fatal("silently accepted stale revision")
	}
	reviewSteps(t, a, "review acceptPath 2")
	if a.review.data.Paths[id].Revision != 3 {
		t.Fatal("revision missing")
	}
	reviewSteps(t, a, "review undo", "view Paths")
	f := a.review.data.Paths[id]
	if f.Revision != 2 || len(f.Path.Nodes) != 2 || f.Marks["one"].Mark != "learning" || a.review.data.Proposals[3].Status != "pending" {
		t.Fatal("undo lost marks or history")
	}
}

func TestReviewResumeBounds(t *testing.T) {
	p := func(off int, r string) string { return fmt.Sprintf("sanguine:1:7:%d:%s", off, strings.Repeat(r, 64)) }
	r := pathRange{p(10, "a"), p(40, "a")}
	for _, outside := range []string{p(9, "a"), p(40, "a"), p(30, "b"), "invalid"} {
		if r.resume(outside) != r.Start {
			t.Fatal("resumed outside verified range")
		}
	}
	if r.resume(p(39, "a")) != p(39, "a") {
		t.Fatal("did not resume inside range")
	}
}
