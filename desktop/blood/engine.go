package main

/*
#include <stdint.h>
#include <stddef.h>
extern uint64_t sanguine_create(const void*, size_t, const void*, size_t);
extern uint64_t sanguine_request(uint64_t, const void*, size_t);
extern uint64_t sanguine_copy(uint64_t, void*, size_t);
extern uint64_t sanguine_close(uint64_t);
*/
import "C"
import (
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"sort"
	"strconv"
	"strings"
	"unsafe"
)

type engine C.uint64_t

func newEngine(path, font string) engine {
	return engine(C.sanguine_create(unsafe.Pointer(unsafe.StringData(path)), C.size_t(len(path)), unsafe.Pointer(unsafe.StringData(font)), C.size_t(len(font))))
}
func (e engine) close() {
	if e != 0 {
		C.sanguine_close(C.uint64_t(e))
	}
}

type heading struct {
	Label, Fragment string
	Spine, Depth    int
	located         bool
	offset          int
}
type hit struct {
	Before, Quote, After, OpenProgress, Progress, EndProgress string
	Spine                                                     int
}
type page struct {
	OK, Link, More                             bool
	EndProgress                                string
	Error, Note, Quote, Text, Progress, Cursor string
	Spine, Width, Height, SpineCount, Offset   int
	Percentage                                 float64
	Pixels                                     []byte
	Cells                                      [][7]int
	Items                                      []heading
	Hits                                       []hit
	Skipped, Starts                            []int
}

func (e engine) call(q object) (page, error) {
	var p page
	data, err := json.Marshal(q)
	if err != nil {
		return p, err
	}
	n := C.sanguine_request(C.uint64_t(e), unsafe.Pointer(&data[0]), C.size_t(len(data)))
	if n == 0 || n > 16<<20 {
		return p, errors.New("Cannot read this page")
	}
	out := make([]byte, n)
	if C.sanguine_copy(C.uint64_t(e), unsafe.Pointer(&out[0]), C.size_t(n)) != n {
		return p, errors.New("Incomplete page")
	}
	if err = json.Unmarshal(out, &p); err != nil {
		return p, err
	}
	if !p.OK {
		return p, errors.New(p.Error)
	}
	if p.Width > 0 && (len(p.Pixels) != p.Width*p.Height || p.Progress == "") {
		return p, errors.New("Invalid page")
	}
	return p, nil
}
func offset(s string) int {
	parts := strings.Split(s, ":")
	if len(parts) != 5 {
		return -1
	}
	n, _ := strconv.Atoi(parts[3])
	return n
}
func (p page) point(i int) string {
	return fmt.Sprintf("sanguine:1:%d:%d:%s", p.Spine, i, p.Progress[strings.LastIndexByte(p.Progress, ':')+1:])
}

type layout struct {
	W, H, Cols int
	Type       typography
}

func (g layout) request(op string) object {
	t := g.Type
	family := "serif"
	if t.Family == "Fira Sans" {
		family = "sans"
	}
	return object{"op": op, "width": g.W, "height": g.H, "size": 2 * t.Size, "family": family, "justify": t.Align == "Justified", "leading": map[string]float64{"Tight": 1.3, "Normal": 1.5, "Loose": 1.75}[t.Spacing], "margin": map[string]int{"Small": 30, "Normal": 64, "Large": 104}[t.Margins]}
}

type reader struct {
	engine                                      engine
	digest, back, backLabel, tab, query, cursor string
	pages                                       []page
	toc                                         []heading
	hits                                        []hit
	partial, exact                              bool
	g                                           layout
	selection                                   *mark
	match                                       *mark
	note                                        string
	follow                                      object
	current                                     int
	scroll                                      int
	advance, trim                               int
	previous                                    []string
	starts                                      [][]int
	total                                       int
	counted                                     chan [][]int
	stop                                        chan struct{}
}

// Count on a separate handle. A layout change abandons both its cursor and
// result channel; a late reply can never change the new layout's footer.
func (a *app) countPages() {
	r := a.r
	if r.stop != nil {
		close(r.stop)
	}
	r.starts = nil
	r.total = 0
	r.stop = make(chan struct{})
	r.counted = make(chan [][]int, 1)
	stop, out, g, path, font := r.stop, r.counted, r.g, a.db.path(r.digest), a.font
	go func() {
		e := newEngine(path, font)
		defer e.close()
		starts := [][]int{}
		q := g.request("paginate")
		for i := 0; i < 10000; i++ {
			select {
			case <-stop:
				return
			default:
			}
			q["spine"] = i
			p, err := e.call(q)
			if err != nil || p.Spine != i {
				return
			}
			starts = append(starts, p.Starts)
			if len(starts) == p.SpineCount {
				out <- starts
				return
			}
		}
	}()
}

func (r *reader) pageLabel() string {
	p := r.pages[0]
	if p.Spine >= len(r.starts) || r.total == 0 {
		return ""
	}
	n := sort.SearchInts(r.starts[p.Spine], offset(p.Progress)+1)
	for _, starts := range r.starts[:p.Spine] {
		n += len(starts)
	}
	return fmt.Sprintf("%d / %d", max(1, n), r.total)
}

func (r *reader) openAt(progress string) (page, error) {
	q := r.g.request("open")
	q["progress"] = progress
	return r.engine.call(q)
}
func (r *reader) spread(left page) error {
	r.pages = []page{left}
	r.scroll = 0
	r.advance, r.trim = r.g.H, 0
	if r.g.Cols == 2 || r.g.Type.Flow == "Scroll" {
		next, e := r.engine.call(object{"op": "next"})
		if e != nil {
			return e
		}
		if next.Progress != left.Progress {
			r.pages = append(r.pages, next)
			if r.g.Type.Flow == "Scroll" {
				// Remove only white rows, including on illustrated pages. Keep a
				// half-em gap and leave enough of the second page to fill the view.
				bottom, top := len(left.Pixels), 0
				for bottom > 0 && left.Pixels[bottom-1] == 255 {
					bottom--
				}
				for top < len(next.Pixels) && next.Pixels[top] == 255 {
					top++
				}
				if bottom > 0 && top < len(next.Pixels) {
					r.trim = top / r.g.W
					r.advance = max(1, min(r.g.H, (bottom+r.g.W-1)/r.g.W+r.g.Type.Size-r.trim))
				}
			}
		}
	}
	return nil
}
func (r *reader) focus(i int) error {
	if len(r.pages) == 1 {
		return nil
	}
	_, err := r.openAt(r.pages[i].Progress)
	return err
}
func (r *reader) chapter() string {
	p := r.pages[0]
	return r.chapterAt(p.Spine, offset(p.Progress))
}
func (r *reader) chapterAt(spine, pos int) string {
	label := fmt.Sprintf("Section %d", spine+1)
	best := -1
	r.current = -1
	for i := range r.toc {
		h := &r.toc[i]
		if h.Spine != spine {
			continue
		}
		if !h.located {
			h.located = true
			h.offset = -1
			target, err := r.engine.call(object{"op": "locate", "spine": h.Spine, "fragment": h.Fragment})
			if err == nil && target.Spine == spine {
				h.offset = target.Offset
			}
		}
		if h.offset > best && h.offset <= pos {
			label = h.Label
			best = h.offset
			r.current = i
		}
	}
	return label
}
func (r *reader) search(more bool) error {
	if len([]rune(strings.TrimSpace(r.query))) < 2 {
		return errors.New("Enter at least two letters")
	}
	if !more {
		r.hits = nil
		r.cursor = ""
		r.partial = false
	}
	for i := 0; i < 64; i++ {
		q := object{"op": "search", "query": r.query, "exact": r.exact, "limit": 60}
		if r.cursor != "" {
			q["cursor"] = r.cursor
		}
		p, e := r.engine.call(q)
		if e != nil {
			r.partial = true
			return e
		}
		r.hits = append(r.hits, p.Hits...)
		r.partial = r.partial || len(p.Skipped) > 0
		r.cursor = p.Cursor
		if !p.More {
			r.cursor = ""
			return nil
		}
		if len(p.Hits) > 0 {
			return nil
		}
	}
	r.partial = true
	return nil
}
func (p page) cell(x, y int) ([7]int, bool) {
	best := math.MaxInt
	var hit [7]int
	for _, c := range p.Cells {
		dx := max(0, c[2]-x, x-c[2]-c[4])
		dy := max(0, c[3]-y, y-c[3]-c[5])
		dist := dx + dy*4
		if dist < best {
			hit = c
			best = dist
		}
	}
	return hit, best < 48
}
func (r *reader) selectText(i, x, y, u, v int) error {
	p := r.pages[i]
	a, ok := p.cell(x, y)
	b, ok2 := p.cell(u, v)
	if !ok || !ok2 {
		return nil
	}
	start, end := min(a[0], b[0]), max(a[1], b[1])
	if end-start > 4096 {
		return errors.New("Select up to 4096 bytes")
	}
	if err := r.focus(i); err != nil {
		return err
	}
	q, err := r.engine.call(object{"op": "quote", "start": start, "end": end})
	if err != nil {
		return err
	}
	if q.Quote != "" {
		r.selection = &mark{Start: p.point(start), End: p.point(end), Quote: q.Quote, Spine: p.Spine, Color: "blue", Created: now()}
	}
	return nil
}

var themes = map[string][3]int{
	"Blood": {0xfff8f0, 0x261518, 0x991b32}, "Ink": {0xffffff, 0x101010, 0x101010}, "Linen": {0xf6e7c9, 0x392416, 0x392416}, "Sage": {0xd8e6d7, 0x142f28, 0x142f28}, "Slate": {0xdfe8f5, 0x152d50, 0x152d50}, "Ember": {0x311a19, 0xffd6b6, 0xffd6b6}, "Night": {0x111519, 0xe0e5ea, 0xe0e5ea},
}

func mix(a, b, n int) int {
	c := 0
	for i := 0; i < 24; i += 8 {
		c |= (((a>>i&255)*(255-n) + (b>>i&255)*n + 127) / 255) << i
	}
	return c
}
func (s preferences) palette() [3]int {
	t := themes[s.Theme]
	if s.Soft {
		t[1] = mix(t[1], t[0], 51)
	}
	return t
}
func (p page) paint(out []byte, t [3]int, marks []mark, shift, trim int) {
	var lut [256][4]byte
	for i := range lut {
		c := mix(t[1], t[0], i)
		lut[i] = [4]byte{byte(c >> 16), byte(c >> 8), byte(c), 255}
	}
	for i, g := range p.Pixels[trim*p.Width:] {
		j := i + (shift+trim)*p.Width
		if j >= 0 && j < len(out)/4 {
			copy(out[j*4:], lut[g][:])
		}
	}
	for _, m := range marks {
		if m.Spine != p.Spine {
			continue
		}
		lo, hi := offset(m.Start), offset(m.End)
		color := map[string]int{"yellow": 0xfacc33, "green": 0x5cbf73, "blue": 0x4d9eea, "red": 0xe6555c, "purple": 0xa86bd9}[m.Color]
		// Adjacent glyph boxes can overlap by a pixel. Tint each pixel once.
		spans := map[int][][2]int{}
		for _, c := range p.Cells {
			if c[1] <= lo || c[0] >= hi {
				continue
			}
			for y := max(0, c[3]+shift); y < min(p.Height, c[3]+c[5]+shift); y++ {
				l, h := max(0, c[2]), min(p.Width, c[2]+c[4])
				line := spans[y]
				for j := 0; j < len(line); {
					if line[j][0] <= h+1 && line[j][1] >= l-1 {
						l = min(l, line[j][0])
						h = max(h, line[j][1])
						line = append(line[:j], line[j+1:]...)
					} else {
						j++
					}
				}
				spans[y] = append(line, [2]int{l, h})
			}
		}
		for y, line := range spans {
			for _, span := range line {
				for x := span[0]; x < span[1]; x++ {
					j := (y*p.Width + x) * 4
					if m.Color == "outline" {
						if x < span[0]+3 || x >= span[1]-3 || spans[y-3] == nil || spans[y+3] == nil {
							out[j] = byte(t[2] >> 16)
							out[j+1] = byte(t[2] >> 8)
							out[j+2] = byte(t[2])
						}
						continue
					}
					for k := 0; k < 3; k++ {
						out[j+k] = byte((int(out[j+k])*2 + (color >> (16 - 8*k) & 255)) / 3)
					}
				}
			}
		}
	}
}
