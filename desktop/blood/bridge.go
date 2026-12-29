package main

/*
#include <stdint.h>
#include <stddef.h>
*/
import "C"
import (
	"cmp"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"time"
	"unsafe"
)

var desktop *app
var response []byte

func main() {}
func initApp() (*app, error) {
	s, e := openStore(os.Getenv("SANGUINE_HOME"))
	if e != nil {
		return nil, e
	}
	exe, _ := os.Executable()
	font := os.Getenv("SANGUINE_FONT")
	if font == "" {
		base := filepath.Dir(exe)
		if runtime.GOOS == "darwin" {
			base = filepath.Join(base, "..", "Resources")
		}
		font = filepath.Join(base, "fonts", "Literata")
	}
	a := &app{db: s, font: font, rev: -1, w: 1120, h: 780}
	a.reload()
	a.screen = a.l.Settings.View
	return a, nil
}

type rows = [][]string

func (a *app) model() object {
	p := a.prefs()
	t := a.style()
	r := a.r
	m := object{"screen": a.screen, "panel": a.panel, "input": a.input, "extra": a.extra, "notice": a.notice, "clipboard": a.clipboard, "palette": p.palette(), "fine": p.Fine, "round": p.Round, "font": a.font, "sort": p.Sort, "sidebar": a.sidebar(), "header": !p.Quiet || a.peek, "reader": r != nil, "title": "", "tab": "", "chapter": "", "progress": 0, "back": "", "note": "", "selection": "", "picked": false, "pw": 0, "ph": 0, "texts": []string{}, "exact": false, "rows": rows{}, "books": rows{}, "controls": rows{}, "hint": "", "hint2": "", "submit": ""}
	m["coverRevision"] = a.coverRevision
	list := rows{}
	if r != nil {
		m["title"] = a.l.find(r.digest).Title
		m["tab"] = r.tab
		m["chapter"] = r.chapter()
		if label := r.pageLabel(); label != "" {
			m["page"] = label
		}
		m["progress"] = int(r.pages[0].Percentage*100 + .5)
		m["note"] = r.note
		m["pw"] = r.g.W
		m["ph"] = r.g.H
		m["exact"] = r.exact
		if r.back != "" {
			m["back"] = r.backLabel
		}
		if r.selection != nil {
			m["selection"] = r.selection.Quote
			m["picked"] = r.selection.ID != ""
		}
		text := []string{}
		for _, pg := range r.pages[:min(r.g.Cols, len(r.pages))] {
			text = append(text, pg.Text)
		}
		m["texts"] = text
		if a.sidebar() {
			switch r.tab {
			case "Contents":
				for i, h := range r.toc {
					cmd := fmt.Sprintf("jump %d", i)
					if h.Spine < 0 {
						cmd = ""
					}
					list = append(list, []string{strings.Repeat("  ", min(h.Depth, 5)) + h.Label, cmd, ""})
				}
				m["active"] = fmt.Sprintf("jump %d", r.current)
			case "Highlights":
				for _, h := range a.l.Highlights[r.digest] {
					list = append(list, []string{h.Quote, "mark " + h.ID, h.Color})
				}
			case "Search":
				m["hint"] = "Search in book"
				m["submit"] = "find"
				for i, h := range r.hits {
					list = append(list, []string{h.Before + h.Quote + h.After, fmt.Sprintf("hit %d", i), h.Quote})
				}
				if r.cursor != "" {
					list = append(list, []string{"More results", "more", ""})
				}
				if r.partial {
					list = append(list, []string{"Incomplete results", "", ""})
				}
			}
		}
	} else {
		books := slices.Clone(a.l.Books)
		slices.SortStableFunc(books, func(x, y book) int {
			switch p.Sort {
			case "Title":
				return cmp.Compare(x.Title, y.Title)
			case "Author":
				return cmp.Compare(x.Author, y.Author)
			case "Progress":
				return cmp.Compare(y.Percentage, x.Percentage)
			}
			return cmp.Compare(max(y.Added, y.Opened), max(x.Added, x.Opened))
		})
		shown := rows{}
		for _, b := range books {
			if !strings.Contains(strings.ToLower(b.Title+" "+b.Author), strings.ToLower(a.filter)) {
				continue
			}
			status := "On this device"
			if b.ServerID != 0 {
				status = "Synced copy"
			}
			if b.Progress != "" {
				status += fmt.Sprintf("  ·  %.0f%%", 100*b.Percentage)
			}
			shown = append(shown, []string{b.Title, b.Author, b.Digest, status})
		}
		m["books"] = shown
	}
	switch a.panel {
	case "":
		if r == nil {
			switch a.screen {
			case "Journal":
				list = a.journalView(m)
			case "Statistics":
				list = a.statistics(m)
			case "Devices", "Agents", "Server":
				list = a.remoteView(m)
			case "Jackets", "Paths":
				list = a.reviewView(m)
			default:
				m["submit"] = "filter"
			}
		}
	case "Reading log", "Dates", "Thought", "Review", "Highlight note", "Export", "Impressions", "Clear history":
		list = a.journalView(m)
	case "Pair", "Approve", "Device", "Agent", "Confirm", "Grant access", "Share book", "New collection", "Collections":
		list = a.remoteView(m)
	case "Import":
		m["hint"] = "Path to an EPUB"
		m["submit"] = "import"
		list = rows{{"Choose a file…", "browse", ""}, {"Open EPUB at this path", "import", ""}}
	case "Position":
		list = rows{{"Start from the beginning", "restart", ""}, {"Library", "library", ""}}
	case "Appearance":
		scope := "DEFAULT TYPE"
		if r != nil {
			scope = "THIS BOOK"
		}
		m["controls"] = rows{{scope}, {fmt.Sprintf("%d pt", t.Size), "−", "size -", "+", "size +"}, {t.Family, "Literata", "font Literata", "Fira Sans", "font Fira Sans"}, {t.Columns, "Auto", "columns Auto", "One", "columns One", "Two", "columns Two"}, {t.Flow, "Flip / Scroll", "flow"}, {t.Spacing, "Tight", "spacing Tight", "Normal", "spacing Normal", "Loose", "spacing Loose"}, {t.Margins, "Small", "margins Small", "Normal", "margins Normal", "Large", "margins Large"}, {t.Align, "Left", "align Left", "Justified", "align Justified"}, {"", "Reset book", "reset", "Make default", "default"}, {"ALL BOOKS"}, {p.Theme, "Blood", "theme Blood", "Ink", "theme Ink", "Linen", "theme Linen"}, {p.Theme, "Sage", "theme Sage", "Slate", "theme Slate", "Ember", "theme Ember", "Night", "theme Night"}, {"", "Contrast", "contrast", "Rules", "rules", "Corners", "corners"}, {"", "Reset appearance", "resetAppearance"}, {"THIS DEVICE"}, {"", "Quiet", "quiet", "Sidebar", "sidebar"}}
	}
	if strings.HasPrefix(a.panel, "Jacket") || strings.HasPrefix(a.panel, "Path") {
		list = a.reviewView(m)
	}
	if r == nil && a.screen == "Journal" && a.panel != "" {
		if b := a.l.find(a.chosen); b != nil {
			m["title"] = b.Title
			if a.panel == "Export" {
				m["summary"] = a.selectedExport()
			} else if j := a.l.Journals[a.chosen]; j != nil {
				m["summary"] = a.export(a.chosen, false, true, false)
			}
		}
	}
	if list == nil {
		list = rows{}
	}
	m["rows"] = list
	return m
}

// Only the Blood window thread calls these exports. No native buffer is retained.
//
//export ink_action
func ink_action(cp unsafe.Pointer, cn C.size_t, vp unsafe.Pointer, vn C.size_t, xp unsafe.Pointer, xn C.size_t) C.uint64_t {
	cmd := C.GoStringN((*C.char)(cp), C.int(cn))
	v := C.GoStringN((*C.char)(vp), C.int(vn))
	x := C.GoStringN((*C.char)(xp), C.int(xn))
	var err error
	if desktop == nil {
		desktop, err = initApp()
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 0
		}
	}
	a := desktop
	if cmd == "tick" {
		a.input = v
		a.extra = x
		changed := a.poll()
		if a.reviewPoll() {
			a.coverRevision++
			changed = true
		}
		if r := a.r; r != nil {
			select {
			case r.starts = <-r.counted:
				for _, starts := range r.starts {
					r.total += len(starts)
				}
				changed = true
			default:
			}
		}
		a.clipboard = ""
		select {
		case list := <-drops:
			err = a.drop(list)
			changed = true
		default:
		}
		if err == nil && !a.scrollDue.IsZero() && !time.Now().Before(a.scrollDue) {
			a.reload()
			err = a.savePosition()
		} else if !changed {
			return 0
		}
	} else if cmd == "close" {
		a.reviewClose()
		a.reload()
		a.credit("close", time.Now())
		if !a.scrollDue.IsZero() {
			err = a.savePosition()
		} else if a.r != nil {
			err = a.save()
		}
		a.closeBook()
		a.db.mu.Lock()
		a.db.revision++
		a.db.lock.Close()
		a.db.mu.Unlock()
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
		}
		return 0
	} else if cmd != "init" {
		err = a.action(cmd, v, x)
	}
	if err == nil {
		err = a.layout()
	}
	if err != nil {
		a.notice = err.Error()
	}
	response, _ = json.Marshal(a.model())
	return C.uint64_t(len(response))
}

//export ink_read
func ink_read(ptr unsafe.Pointer, n C.size_t) C.uint64_t {
	return C.uint64_t(copy(unsafe.Slice((*byte)(ptr), int(n)), response))
}

//export ink_cover
func ink_cover(dp unsafe.Pointer, dn C.size_t, ptr unsafe.Pointer, n C.size_t) C.uint64_t {
	d := C.GoStringN((*C.char)(dp), C.int(dn))
	if int(n) != 290*408*4 {
		return 0
	}
	out := unsafe.Slice((*byte)(ptr), int(n))
	if desktop.reviewCover(d, out) {
		return C.uint64_t(n)
	}
	d = strings.TrimPrefix(d, "original:")
	if !digestOK(d) {
		return 0
	}
	if _, _, e := metadata(desktop.db.path(d), out); e != nil {
		return 0
	}
	return C.uint64_t(n)
}

//export ink_pixels
func ink_pixels(index C.uint64_t, ptr unsafe.Pointer, n C.size_t) C.uint64_t {
	a := desktop
	r := a.r
	if r == nil || int(index) >= len(r.pages) || int(n) != r.g.W*r.g.H*4 {
		return 0
	}
	out := unsafe.Slice((*byte)(ptr), int(n))
	marks := a.l.Highlights[r.digest]
	if r.selection != nil && r.selection.ID == "" {
		marks = append(slices.Clip(marks), *r.selection)
	}
	if r.match != nil {
		marks = append(slices.Clip(marks), *r.match)
	}
	r.pages[index].paint(out, a.prefs().palette(), marks, -r.scroll, 0)
	if r.g.Type.Flow == "Scroll" && len(r.pages) > 1 {
		r.pages[1].paint(out, a.prefs().palette(), marks, r.advance-r.scroll, r.trim)
	}
	return C.uint64_t(n)
}
