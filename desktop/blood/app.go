package main

import (
	"errors"
	"fmt"
	"maps"
	"math"
	"os"
	"os/exec"
	"reflect"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"time"
)

type journal struct {
	Reads          []read
	Thoughts       []thought
	Private        map[string]bool
	Notes          map[string]string
	HighlightReads map[string]int
	Locations      map[string]string
}
type read struct {
	Status, Started, Ended, Review, Liked, Disliked string
	Rating                                          int
	Private                                         bool
}
type thought struct {
	Read                          int
	Chapter, Position, Date, Text string
	Private                       bool
}
type statistics struct {
	Days   map[string]map[string]float64
	Paused bool
}

func today() string { return time.Now().Format(time.DateOnly) }

type app struct {
	db                                                                   *store
	net                                                                  network
	review                                                               reviewState
	coverRevision                                                        int
	readIndex, thoughtIndex                                              int
	private                                                              bool
	exportBooks                                                          map[string]bool
	plainPreview                                                         bool
	markID                                                               string
	l                                                                    library
	rev, w, h                                                            int
	font, screen, panel, notice, input, extra, filter, chosen, clipboard string
	r                                                                    *reader
	preview                                                              *preferences
	peek, overlay                                                        bool
	last                                                                 time.Time
	scrollDue                                                            time.Time
}

func (a *app) reload() {
	data, rev := a.db.snapshot()
	if rev != a.rev {
		a.l, _ = decodeLibrary(data)
		a.rev = rev
	}
}
func (a *app) save() error {
	if e := a.db.save(a.l, &a.rev); e != nil {
		a.rev = -1
		a.reload()
		return fmt.Errorf("Not saved: %w", e)
	}
	return nil
}
func (a *app) prefs() *preferences {
	if a.preview != nil {
		return a.preview
	}
	return &a.l.Settings
}
func (a *app) style() typography {
	p := a.prefs()
	if a.r != nil {
		if t, ok := p.Overrides[a.r.digest]; ok {
			return t
		}
	}
	return p.Default
}
func (a *app) sidebar() bool {
	return a.r != nil && (a.panel == "" || a.panel == "Appearance") && ((a.w >= 900 && !a.prefs().Hidden && !a.prefs().Quiet) || a.overlay)
}
func (a *app) geometry() layout {
	t := a.style()
	w, h := a.w, a.h
	if !a.prefs().Quiet || a.peek {
		h -= 88
	}
	if a.sidebar() {
		w -= 282
	} else if a.panel != "" && a.panel != "Appearance" {
		w -= 360
	}
	n := 1
	if t.Flow == "Flip" && ((t.Columns == "Auto" && w >= 45*t.Size+128) || (t.Columns == "Two" && w >= 720)) {
		n = 2
	}
	return layout{2 * min(1050, max(210, w/n)), 2 * min(1900, max(220, h)), n, t}
}
func (a *app) layout() error {
	if a.r == nil {
		return nil
	}
	r := a.r
	g := a.geometry()
	if r.g == g {
		return nil
	}
	old := r.g
	r.g = g
	at := r.pages[0].Progress
	if r.scroll > 0 {
		at = a.l.find(r.digest).Progress
	}
	p, e := r.openAt(at)
	if e != nil {
		r.g = old
		return e
	}
	r.previous = nil
	a.countPages()
	return r.spread(p)
}
func (a *app) closeBook() {
	if a.r != nil {
		if a.r.stop != nil {
			close(a.r.stop)
		}
		a.r.engine.close()
	}
	a.r = nil
	a.peek = false
	a.overlay = false
	a.last = time.Time{}
	a.scrollDue = time.Time{}
}
func (a *app) open(d string, start bool) error {
	at := ""
	if b := a.l.find(d); b != nil && !start {
		at = b.Progress
	}
	return a.openAtPosition(d, at)
}
func (a *app) openAtPosition(d, at string) error {
	b := a.l.find(d)
	if b == nil {
		return errors.New("Book is not in the library")
	}
	if e := a.db.verify(d); e != nil {
		return e
	}
	a.closeBook()
	a.panel = ""
	a.input = ""
	a.chosen = d
	r := &reader{digest: d, tab: "Contents", engine: newEngine(a.db.path(d), a.font)}
	a.r = r
	r.g = a.geometry()
	p, e := r.openAt(at)
	if e != nil {
		a.closeBook()
		if at != "" {
			a.panel = "Position"
			return errors.New("Cannot open the saved position. It is still on disk")
		}
		return e
	}
	if e = r.spread(p); e != nil {
		a.closeBook()
		return e
	}
	toc, _ := r.engine.call(object{"op": "contents"})
	r.toc = toc.Items
	a.countPages()
	b.Opened = now()
	a.ensureJournal(d)
	a.last = time.Now()
	return a.save()
}
func (a *app) ensureJournal(d string) *journal {
	j := a.l.Journals[d]
	if j == nil {
		j = &journal{Private: map[string]bool{}, Notes: map[string]string{}}
		a.l.Journals[d] = j
	}
	if len(j.Reads) == 0 {
		j.Reads = []read{{Status: "Reading", Started: today()}}
	}
	if j.HighlightReads == nil {
		j.HighlightReads = map[string]int{}
	}
	if j.Locations == nil {
		j.Locations = map[string]string{}
	}
	for _, h := range a.l.Highlights[d] {
		if j.HighlightReads[h.ID] == 0 {
			j.HighlightReads[h.ID] = j.readOf(h)
		}
	}
	return j
}
func (a *app) savePosition() error {
	a.scrollDue = time.Time{}
	r := a.r
	p := r.pages[0]
	b := a.l.find(r.digest)
	b.Progress = p.Progress
	b.Percentage = p.Percentage
	if r.scroll > 0 {
		for i, page := range r.pages {
			for _, c := range page.Cells {
				if c[3]+i*r.advance >= r.scroll {
					b.Progress = page.point(c[0])
					b.Percentage = page.Percentage
					return a.save()
				}
			}
		}
	}
	return a.save()
}
func (a *app) move(op string, q object) error {
	r := a.r
	before := *r
	old := r.pages[0]
	var p page
	var e error
	if r.note != "" && op != "follow" {
		r.note = ""
		return nil
	}
	label := r.chapter()
	back := op == "back"
	turn := op == "next" || back
	switch {
	case back && len(r.previous) > 0:
		p, e = r.openAt(r.previous[len(r.previous)-1])
		if e == nil {
			r.previous = r.previous[:len(r.previous)-1]
		}
	case turn:
		anchor := old
		if !back && r.g.Cols > 1 {
			anchor = r.pages[len(r.pages)-1]
		}
		if _, e = r.openAt(anchor.Progress); e != nil {
			return e
		}
		p, e = r.engine.call(object{"op": op})
		if e == nil && p.Progress == anchor.Progress {
			return nil
		}
		if e == nil && back && r.g.Cols == 2 {
			p, e = r.engine.call(object{"op": "back"})
		}
	case op == "return":
		if r.back == "" {
			return nil
		}
		p, e = r.openAt(r.back)
	case op == "open":
		p, e = r.openAt(q["progress"].(string))
	default:
		p, e = r.engine.call(q)
	}
	if e != nil {
		return e
	}
	if op == "next" {
		r.previous = append(r.previous, old.Progress)
	}
	if !turn {
		r.previous = nil
		if op == "return" {
			r.back = ""
		} else {
			r.back = old.Progress
			r.backLabel = label
		}
		a.overlay = false
	}
	r.note = ""
	r.selection = nil
	r.match = nil
	if e = r.spread(p); e == nil {
		e = a.savePosition()
	}
	if e != nil {
		*r = before
		_, _ = r.openAt(old.Progress)
	}
	return e
}
func (a *app) pointer(arg string) error {
	r := a.r
	var i, x, y, u, v int
	if n, _ := fmt.Sscanf(arg, "%d %d %d %d %d", &i, &x, &y, &u, &v); n != 5 || i < 0 || i >= len(r.pages) {
		return nil
	}
	x, y, u, v = x*2, y*2, u*2, v*2
	if r.selection != nil {
		r.selection = nil
		return nil
	}
	if r.note != "" {
		r.note = ""
		return nil
	}
	if a.overlay {
		a.overlay = false
		return nil
	}
	if math.Hypot(float64(x-u), float64(y-v)) > 10 {
		y += r.scroll
		v += r.scroll
		if (y >= r.advance+r.trim) != (v >= r.advance+r.trim) {
			return nil
		}
		if y >= r.advance+r.trim {
			i++
			y -= r.advance
			v -= r.advance
		}
		if i < len(r.pages) && y < r.g.H && v < r.g.H {
			return r.selectText(i, x, y, u, v)
		}
		return nil
	}
	y += r.scroll
	if y >= r.advance+r.trim {
		i++
		y -= r.advance
	}
	if i >= len(r.pages) {
		return nil
	}
	if err := r.focus(i); err != nil {
		return err
	}
	q := object{"op": "note", "x": x, "y": y}
	p, e := r.engine.call(q)
	if e != nil {
		return e
	}
	if p.Link {
		q["op"] = "follow"
		if p.Note == "" {
			return a.move("follow", q)
		}
		r.note = p.Note
		r.follow = q
		return nil
	}
	pg := r.pages[i]
	if c, ok := pg.cell(x, y); ok {
		for _, m := range a.l.Highlights[r.digest] {
			if m.Spine == pg.Spine && c[1] > offset(m.Start) && c[0] < offset(m.End) {
				r.selection = &m
				return nil
			}
		}
	}
	if r.g.Type.Flow != "Scroll" {
		if i == 0 && x < r.g.W/4 {
			return a.move("back", nil)
		}
		if i == len(r.pages)-1 && x > 3*r.g.W/4 {
			return a.move("next", nil)
		}
	}
	if a.prefs().Quiet {
		a.peek = !a.peek
	}
	return nil
}
func (a *app) highlight(color string) error {
	r := a.r
	if r.selection == nil {
		return nil
	}
	m := *r.selection
	items := a.l.Highlights[r.digest]
	if m.ID != "" {
		i := slices.IndexFunc(items, func(v mark) bool { return v.ID == m.ID })
		if i < 0 || items[i].Updated != m.Updated {
			return errors.New("Highlight changed. Select it again")
		}
		items = slices.Delete(items, i, i+1)
	}
	if color != "remove" {
		if m.ID == "" {
			m.ID = uuid()
			j := a.ensureJournal(r.digest)
			j.HighlightReads[m.ID] = len(j.Reads)
			j.Locations[m.ID] = r.chapterAt(m.Spine, offset(m.Start))
		}
		m.Color = color
		m.Updated = now()
		items = append(items, m)
	}
	a.l.Highlights[r.digest] = items
	if e := a.save(); e != nil {
		return e
	}
	r.selection = nil
	return nil
}
func (a *app) appearance(op, arg string) error {
	p := a.prefs()
	t := a.style()
	switch op {
	case "appearance":
		v := *p
		v.Overrides = maps.Clone(p.Overrides)
		a.preview = &v
		a.panel = "Appearance"
		return nil
	case "cancel", "done":
		a.preview = nil
		a.panel = ""
		if reflect.DeepEqual(*p, a.l.Settings) {
			return nil
		}
		if op == "cancel" {
			a.notice = "Appearance put back as it was"
			return nil
		}
		a.l.Settings = *p
		a.notice = "Appearance saved"
		return a.save()
	case "theme":
		p.Theme = arg
	case "contrast":
		p.Soft = !p.Soft
	case "rules":
		p.Fine = !p.Fine
	case "corners":
		p.Round = !p.Round
	case "resetAppearance":
		p.Theme = "Blood"
		p.Soft = false
		p.Fine = false
		p.Round = false
	case "quiet":
		p.Quiet = !p.Quiet
		a.peek = false
	case "sidebar":
		if a.w < 900 || p.Quiet {
			a.overlay = !a.overlay
			return nil
		}
		p.Hidden = !p.Hidden
	case "default":
		p.Default = t
	default:
		switch op {
		case "size":
			steps := []int{14, 16, 18, 20, 22, 24, 28, 32, 36}
			if arg == "-" {
				slices.Reverse(steps)
			}
			for _, n := range steps {
				if arg == "+" && n > t.Size || arg == "-" && n < t.Size {
					t.Size = n
					break
				}
			}
			if a.preview == nil {
				a.notice = fmt.Sprintf("%d pt · this book", t.Size)
			}
		case "font":
			t.Family = arg
		case "columns":
			t.Columns = arg
		case "flow":
			if t.Flow == "Flip" {
				t.Flow = "Scroll"
			} else {
				t.Flow = "Flip"
			}
		case "spacing":
			t.Spacing = arg
		case "margins":
			t.Margins = arg
		case "align":
			t.Align = arg
		case "reset":
			t = p.Default
		default:
			return errors.New("Unknown setting")
		}
		if a.r == nil {
			p.Default = t
		} else if t == p.Default {
			delete(p.Overrides, a.r.digest)
		} else {
			p.Overrides[a.r.digest] = t
		}
	}
	if a.preview == nil {
		return a.save()
	}
	return nil
}
func (a *app) action(command, value, extra string) error {
	a.reload()
	op, arg, _ := strings.Cut(command, " ")
	i, _ := strconv.Atoi(arg)
	r := a.r
	a.notice = ""
	a.clipboard = ""
	a.input = value
	a.extra = extra
	if r != nil && op != "wheel" && !a.scrollDue.IsZero() {
		if err := a.savePosition(); err != nil {
			return err
		}
	}
	if op != "resize" {
		a.credit(op, time.Now())
	}
	switch op {
	case "review":
		a.coverRevision++
		return a.reviewAction(arg, value, extra)
	case "sync", "network", "remoteRow", "confirm", "memberships", "grantBook":
		return a.remote(op, arg, value, extra, i)
	case "journal", "read", "status", "rate", "edit", "saveReview", "details", "dates", "privacy", "thought", "write", "place", "note", "annotate", "export", "exportBook", "pause", "clearStats":
		return a.journalAction(op, arg, value, extra, i)
	case "resize":
		fmt.Sscanf(arg, "%d %d", &a.w, &a.h)
		return nil
	case "open":
		return a.open(arg, false)
	case "restart":
		return a.open(a.chosen, true)
	case "browse":
		if os.Getenv("SANGUINE_SCRIPT") != "" {
			return errors.New("Enter an EPUB path in replay mode")
		}
		picker := exec.Command("zenity", "--file-selection", "--title=Add EPUB", "--file-filter=EPUB | *.epub *.EPUB")
		if runtime.GOOS == "darwin" {
			picker = exec.Command("/usr/bin/osascript", "-e", `POSIX path of (choose file of type {"org.idpf.epub-container"})`)
		}
		path, e := picker.Output()
		if e != nil {
			var exit *exec.ExitError
			if errors.As(e, &exit) {
				return nil
			}
			return errors.New("No file chooser. Enter a path instead.")
		}
		return a.action("import", strings.TrimSuffix(string(path), "\n"), "")
	case "import":
		if arg != "" {
			value = arg
		}
		d, e := a.db.admit(&a.l, strings.TrimSpace(value))
		if e != nil {
			return fmt.Errorf("Cannot add book: %w", e)
		}
		if e = a.save(); e != nil {
			return e
		}
		return a.open(d, false)
	case "library", "view":
		a.closeBook()
		a.panel = ""
		a.preview = nil
		a.input = ""
		a.extra = ""
		a.filter = ""
		if arg == "" {
			arg = a.l.Settings.View
		}
		a.screen = arg
		if slices.Contains([]string{"Reading", "Covers", "Index"}, arg) {
			a.l.Settings.View = arg
		}
		if e := a.save(); e != nil {
			return e
		}
		if arg == "Jackets" || arg == "Paths" {
			return a.reviewAction("", "", "")
		}
		if a.net.pending == nil {
			switch arg {
			case "Server", "Devices":
				return a.start(request{"op": "status"})
			case "Agents":
				return a.start(request{"op": "agents"})
			}
		}
		return nil
	case "sort":
		a.l.Settings.Sort = arg
		return a.save()
	case "filter":
		a.filter = value
		a.input = value
		return nil
	case "panel":
		a.panel = arg
		a.input = ""
		a.extra = ""
		a.private = false
		if arg == "Thought" {
			a.thoughtIndex = -1
			if r != nil {
				a.extra = r.chapter()
				a.readIndex = len(a.ensureJournal(r.digest).Reads) - 1
			}
		}
		return nil
	case "escape":
		if r != nil && r.selection != nil {
			r.selection = nil
		} else if r != nil && r.note != "" {
			r.note = ""
		} else if a.preview != nil {
			return a.appearance("done", "")
		} else if a.panel != "" {
			a.panel = ""
		} else if a.overlay {
			a.overlay = false
		} else if a.peek {
			a.peek = false
		} else if r != nil && r.back != "" {
			return a.move("return", nil)
		} else {
			return a.action("library", "", "")
		}
		return nil
	case "appearance", "done", "cancel", "theme", "contrast", "rules", "corners", "resetAppearance", "quiet", "sidebar", "default", "size", "font", "columns", "flow", "spacing", "margins", "align", "reset":
		return a.appearance(op, arg)
	}
	if r == nil {
		return nil
	}
	switch op {
	case "next", "back", "return":
		return a.move(op, nil)
	case "stay":
		r.back = ""
	case "header":
		a.peek = !a.peek
	case "tab":
		if a.sidebar() && r.tab == arg {
			return a.appearance("sidebar", "")
		}
		r.tab = arg
		a.input = ""
		if !a.sidebar() {
			return a.appearance("sidebar", "")
		}
	case "jump":
		if i >= 0 && i < len(r.toc) {
			h := r.toc[i]
			return a.move("jump", object{"op": "jump", "spine": h.Spine, "fragment": h.Fragment})
		}
	case "exact":
		r.exact = !r.exact
		r.hits = nil
		r.cursor = ""
		a.input = value
	case "find", "more":
		more := op == "more" && r.query == value
		a.input = value
		r.query = value
		return r.search(more)
	case "hit":
		if i >= 0 && i < len(r.hits) {
			h := r.hits[i]
			if e := a.move("open", object{"progress": h.OpenProgress}); e != nil {
				return e
			}
			r.match = &mark{Start: h.Progress, End: h.EndProgress, Spine: h.Spine, Color: "outline"}
		}
	case "mark":
		for _, m := range a.l.Highlights[r.digest] {
			if m.ID == arg {
				return a.move("open", object{"progress": m.Start})
			}
		}
	case "pointer":
		return a.pointer(arg)
	case "follow":
		return a.move("follow", r.follow)
	case "color":
		return a.highlight(arg)
	case "copy":
		if r.selection != nil {
			a.clipboard = r.selection.Quote
			r.selection = nil
		}
	case "wheel":
		if i == 0 {
			return nil
		}
		if r.g.Type.Flow == "Scroll" {
			y := r.scroll + 2*i
			if y >= r.advance && len(r.pages) > 1 {
				y -= r.advance
				if err := a.move("next", nil); err != nil {
					return err
				}
			} else if y < 0 {
				at := r.pages[0].Progress
				if err := a.move("back", nil); err != nil {
					return err
				}
				if at != r.pages[0].Progress {
					y += r.advance
				}
			}
			r.scroll = max(0, min(y, r.advance-1))
			if len(r.pages) < 2 {
				r.scroll = 0
			}
			a.scrollDue = time.Now().Add(250 * time.Millisecond)
		} else if i > 0 {
			return a.move("next", nil)
		} else {
			return a.move("back", nil)
		}
	}
	return nil
}
