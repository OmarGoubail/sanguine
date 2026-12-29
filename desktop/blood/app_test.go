package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func openFixture(t *testing.T) *app {
	t.Helper()
	home := t.TempDir()
	if err := os.Chmod(home, 0700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("SANGUINE_HOME", home)
	t.Setenv("SANGUINE_SERVER_CONFIG", "")
	t.Setenv("SANGUINE_FONT", "../../engine/assets/fonts/Literata")
	a, err := initApp()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { a.closeBook(); a.db.lock.Close() })
	if err = a.action("import", "../../prototypes/assets/books/moby.epub", ""); err != nil {
		t.Fatal(err)
	}
	for i, h := range a.r.toc {
		if strings.Contains(h.Label, "Loomings") {
			if err = a.action(fmt.Sprintf("jump %d", i), "", ""); err != nil {
				t.Fatal(err)
			}
			return a
		}
	}
	t.Fatal("missing contents")
	return nil
}

func TestFailedEditsKeepVisibleAndDurableReadingTogether(t *testing.T) {
	a := openFixture(t)
	d := a.chosen
	if err := a.action("pointer 0 134 119 273 120", "", ""); err != nil || a.r.selection == nil {
		t.Fatal("select", err)
	}
	if err := a.action("color blue", "", ""); err != nil {
		t.Fatal(err)
	}
	pos := a.l.find(d).Progress
	path := filepath.Join(a.db.root, "desktop.json")
	if err := os.Rename(path, path+".old"); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(path, 0700); err != nil {
		t.Fatal(err)
	}
	if err := a.action("next", "", ""); err == nil || a.r.pages[0].Progress != pos || a.l.find(d).Progress != pos {
		t.Fatal("showed uncommitted position")
	}
	if err := a.action("pointer 0 134 119 134 119", "", ""); err != nil || a.r.selection == nil {
		t.Fatal("select saved mark", err)
	}
	if err := a.action("color remove", "", ""); err == nil || len(a.l.Highlights[d]) != 1 {
		t.Fatal("removed an unsaved highlight")
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if err := a.action("next", "", ""); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	l, err := decodeLibrary(data)
	if err != nil || l.find(d).Progress == pos || len(l.Highlights[d]) != 1 {
		t.Fatal("bad recovery", err)
	}
}

func TestLateSyncCannotUndoTurn(t *testing.T) {
	a := openFixture(t)
	received, release := make(chan struct{}), make(chan struct{})
	gen := uuid()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/v1/changes":
			close(received)
			select {
			case <-release:
			case <-r.Context().Done():
				return
			}
			fmt.Fprintf(w, `{"libraryID":%q,"cursor":%q,"more":false,"items":[]}`, uuid(), gen+":0")
		case "/v1/books":
			fmt.Fprint(w, `{"total":0,"offset":0,"items":[]}`)
		case "/v1/collections":
			w.Header().Set("X-Sanguine-Collection-Generation", gen)
			fmt.Fprint(w, "[]")
		default:
			t.Errorf("unexpected request %s", r.URL.Path)
			w.WriteHeader(400)
		}
	}))
	defer srv.Close()
	token := filepath.Join(a.db.root, "token")
	config := filepath.Join(a.db.root, "config")
	data, _ := json.Marshal(object{"url": srv.URL, "tokenFile": token})
	if err := os.WriteFile(config, data, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(token, []byte(uuid()), 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("SANGUINE_SERVER_CONFIG", config)
	if err := a.action("sync", "", ""); err != nil {
		t.Fatal(err)
	}
	select {
	case <-received:
	case <-time.After(2 * time.Second):
		close(release)
		t.Fatal("no request")
	}
	initial := a.r.pages[0].Progress
	err := a.action("next", "", "")
	close(release)
	if err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(3 * time.Second)
	for !a.poll() {
		if time.Now().After(deadline) {
			t.Fatal("no response")
		}
		time.Sleep(time.Millisecond)
	}
	if !strings.Contains(a.notice, "Reading changed") || a.l.find(a.chosen).Progress == initial || a.r.pages[0].Progress != a.l.find(a.chosen).Progress {
		t.Fatal("late checkpoint", a.notice)
	}
}

func TestJournalPrivacyAndReadingClock(t *testing.T) {
	a := openFixture(t)
	a.last = time.Date(2026, 12, 2, 23, 59, 48, 0, time.Local)
	end := a.last.Add(21 * time.Second)
	a.credit("next", end)
	a.credit("back", end.Add(121*time.Second))
	if a.l.Stats.Days["2026-12-02"][a.chosen] != 12 || a.l.Stats.Days["2026-12-03"][a.chosen] != 9 {
		t.Fatal(a.l.Stats.Days)
	}
	for _, cmd := range []string{"panel Thought", "privacy", "write", "view Journal", "journal " + a.chosen, "rate 4", "edit Export", "export md"} {
		if e := a.action(cmd, map[string]string{"write": "Secret thought"}[cmd], ""); e != nil {
			t.Fatal(e)
		}
	}
	if strings.Contains(a.clipboard, "Secret") || !strings.Contains(a.clipboard, "- **Rating:** 4 of 5") {
		t.Fatal(a.clipboard)
	}
	if e := a.action("privacy", "", ""); e != nil {
		t.Fatal(e)
	}
	if e := a.action("export text", "", ""); e != nil || !strings.Contains(a.clipboard, "Secret thought") {
		t.Fatal(e, a.clipboard)
	}
}

func TestDropAndExportSelectedBooks(t *testing.T) {
	a := openFixture(t)
	first := a.chosen
	path := filepath.Join(t.TempDir(), "War & Peace.EPUB")
	source, err := filepath.Abs("../../prototypes/assets/books/warpeace.epub")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(source, path); err != nil {
		t.Fatal(err)
	}
	if err := a.drop("file://other-host" + source); err == nil || len(a.l.Books) != 1 {
		t.Fatal("accepted a remote URI")
	}
	u := &url.URL{Scheme: "file", Path: path}
	if err := a.drop("# Books\r\n" + u.String() + "\r\n"); err != nil {
		t.Fatal(err)
	}
	second := a.chosen
	if first == second || len(a.l.Books) != 2 {
		t.Fatal("did not open dropped book")
	}
	for _, digest := range []string{first, second} {
		j := a.l.Journals[digest]
		j.Thoughts = []thought{{Text: "Shared " + digest}, {Text: "Private " + digest, Private: true}}
	}
	if err := a.save(); err != nil {
		t.Fatal(err)
	}
	for _, cmd := range []string{"view Journal", "journal " + first, "edit Export", "exportBook " + second, "export md"} {
		if err := a.action(cmd, "", ""); err != nil {
			t.Fatal(err)
		}
	}
	if !strings.Contains(a.clipboard, first) || !strings.Contains(a.clipboard, second) || strings.Contains(a.clipboard, "Private") {
		t.Fatal(a.clipboard)
	}
	if !strings.HasPrefix(a.clipboard, "# Reading journal\n\n2 books, exported from Sanguine on ") || strings.Count(a.clipboard, "\n## ") != 2 || a.model()["summary"] != a.clipboard {
		t.Fatal("incorrect batch headings or preview", a.clipboard)
	}
	if err := a.action("exportBook "+first, "", ""); err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(t.TempDir(), "journal.txt")
	if err := a.action("export text", file, ""); err != nil {
		t.Fatal(err)
	}
	if err := a.action("export md", file, ""); err == nil {
		t.Fatal("overwrote an existing export")
	}
	data, err := os.ReadFile(file)
	if err != nil || strings.Contains(string(data), first) || !strings.Contains(string(data), second) || strings.Contains(string(data), "Private") {
		t.Fatal(err, string(data))
	}
	for _, cmd := range []string{"privacy", "escape", "journal " + first, "edit Export", "export text"} {
		if err := a.action(cmd, "", ""); err != nil {
			t.Fatal(err)
		}
	}
	if !strings.Contains(a.clipboard, first) || strings.Contains(a.clipboard, second) || strings.Contains(a.clipboard, "Private") {
		t.Fatal("selection or private entries leaked across exports", a.clipboard)
	}
	if !strings.Contains(a.clipboard, "\nby Herman Melville\n\nStatus: Reading\nStarted: ") || !strings.Contains(a.clipboard, "\nExported from Sanguine on ") || a.model()["summary"] != a.clipboard {
		t.Fatal(a.clipboard)
	}
}

func TestFirstLaunchKeepsSwiftJournalPrivate(t *testing.T) {
	root := filepath.Join(t.TempDir(), "copy")
	if err := os.MkdirAll(filepath.Join(root, "journal"), 0700); err != nil {
		t.Fatal(err)
	}
	d := strings.Repeat("c", 64)
	for path, body := range map[string]string{
		"library.json":           `[{"digest":"` + d + `","title":"Sample"}]`,
		"settings.json":          `{"theme":"Night","type":{"size":22},"books":{"` + d + `":{"family":"sans"}}}`,
		"journal/" + d + ".json": `{"reads":[{"n":1,"status":"finished","review":"Secret review","reviewPrivate":true}],"thoughts":[{"read":1,"text":"Secret thought","isPrivate":true}]}`,
		"stats.json":             `{"counting":false,"days":{"2026-01-01":{"` + d + `":731}}}`,
	} {
		if err := os.WriteFile(filepath.Join(root, path), []byte(body), 0600); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("SANGUINE_HOME", root)
	a, err := initApp()
	if err != nil {
		t.Fatal(err)
	}
	defer a.db.lock.Close()
	if err = a.action("journal "+d, "", ""); err != nil {
		t.Fatal(err)
	}
	typ := a.l.Settings.Overrides[d]
	if typ.Size != 22 || typ.Family != "Fira Sans" || !a.l.Stats.Paused || a.l.Stats.Days["2026-01-01"][d] != 731 {
		t.Fatal("lost local preferences or history")
	}
	public, all := a.export(d, true, false, false), a.export(d, true, true, false)
	if strings.Contains(public, "Secret") || !strings.Contains(public, "Finished") || strings.Count(all, "Secret") != 2 {
		t.Fatal(public, all)
	}
}

func TestPaginationUsesTheNewLayoutWithoutMovingTheReader(t *testing.T) {
	a := openFixture(t)
	at := a.r.pages[0].Progress
	if err := a.action("size +", "", ""); err != nil {
		t.Fatal(err)
	}
	if err := a.layout(); err != nil {
		t.Fatal(err)
	}
	select {
	case starts := <-a.r.counted:
		if len(starts) < 2 || len(starts[1]) < 2 || a.r.pages[0].Progress != at {
			t.Fatal("incomplete or displaced")
		}
	case <-time.After(25 * time.Second):
		t.Fatal("missing count")
	}
}
