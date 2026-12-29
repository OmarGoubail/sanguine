package main

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"math"
	"regexp"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

type jacketArt struct {
	ground, title, hash string
	count               int
	shapes              []jacketShape
}
type jacketShape struct {
	kind, fill, stroke, path string
	width                    float64
	coords                   []float64
	count                    int
	child                    *jacketShape
}

var shapeGeometry = map[string]string{"rect": "x y w h", "circle": "cx cy r", "ellipse": "cx cy rx ry", "line": "x1 y1 x2 y2", "polygon": "points", "polyline": "points", "path": "d", "repeat": "dx dy rotate cx cy"}
var pathArity = map[string]int{"M": 2, "L": 2, "H": 1, "V": 1, "Q": 4, "C": 6, "Z": 0}
var pathNumber = regexp.MustCompile(`^-?[0-9]+(\.[0-9]+)?$`)

func (v input) role(none bool) string {
	s := v.str()
	if s != "paper" && s != "ink" && s != "accent" && !(none && s == "none") {
		msg := "must be paper, ink, accent"
		if none {
			msg += " or none"
		}
		v.invalid(msg)
	}
	return s
}
func roundCoord(x float64) float64 { return math.Floor(x*100+0.5) / 100 }
func coord(x float64) string       { return strconv.FormatFloat(roundCoord(x), 'f', -1, 64) }
func (v input) number(lo, hi float64) float64 {
	n, ok := v.value.(json.Number)
	f, err := n.Float64()
	if !ok || err != nil {
		v.invalid("must be a finite number")
		return 0
	}
	if f < lo || f > hi {
		v.invalid(fmt.Sprintf("must be from %g to %g", lo, hi))
		return 0
	}
	return roundCoord(f)
}
func (v input) drawingPath() string {
	d, ok := v.value.(string)
	if !ok {
		v.invalid("must be a string")
		return ""
	}
	if len(d) > 2048 {
		v.invalid("is longer than 2048 characters")
		return ""
	}
	if strings.Trim(d, "MLHVQCZ0123456789 .-") != "" {
		v.invalid("may use only M L H V Q C Z, numbers and spaces")
		return ""
	}
	tokens := strings.Fields(d)
	if len(tokens) == 0 || tokens[0] != "M" {
		v.invalid("must start with M")
		return ""
	}
	for i, n := 0, 0; i < len(tokens); n++ {
		cmd := tokens[i]
		arity, ok := pathArity[cmd]
		if !ok || n >= 128 {
			v.invalid("invalid command or more than 128 commands")
			return ""
		}
		i++
		for j := 0; j < arity; j++ {
			if i >= len(tokens) || !pathNumber.MatchString(tokens[i]) {
				v.invalid(fmt.Sprintf("%s needs %d numbers", cmd, arity))
				return ""
			}
			x := v
			x.value = json.Number(tokens[i])
			tokens[i] = coord(x.number(-40, 180))
			i++
		}
	}
	return strings.Join(tokens, " ")
}
func (v input) shape(nested bool, tally *int) jacketShape {
	s := jacketShape{kind: v.get("kind").str(), fill: "none", stroke: "none"}
	if v.fields == nil {
		v.invalid("must be an object")
		return s
	}
	keys, ok := shapeGeometry[s.kind]
	if !ok {
		v.get("kind").invalid("must be rect, circle, ellipse, line, polyline, polygon, path or repeat")
		return s
	}
	if s.kind == "repeat" {
		if nested {
			v.get("kind").invalid("a repeat cannot hold a repeat")
			return s
		}
		v.schema("kind count shape", keys)
		s.count = v.get("count").integer(2, 24)
		s.coords = []float64{0, 0, 0, 70, 56}
		for i, k := range strings.Fields(keys) {
			if v.has(k) {
				s.coords[i] = v.get(k).number([]float64{-140, -140, -180, -40, -40}[i], []float64{140, 140, 180, 180, 180}[i])
			}
		}
		child := v.get("shape").shape(true, tally)
		s.child = &child
		*tally += s.count - 1
		if *tally > 400 {
			v.get("count").reject("too_many_shapes", "makes more than 400 shapes")
		}
		return s
	}
	optional := "stroke width"
	if s.kind != "line" {
		optional += " fill"
	}
	v.schema("kind "+keys, optional)
	for _, k := range strings.Fields(keys) {
		g := v.get(k)
		switch k {
		case "points":
			if len(g.list) < 2 || len(g.list) > 64 {
				g.invalid("must hold 2 to 64 pairs")
				return s
			}
			for _, pt := range g.list {
				if len(pt.list) != 2 {
					pt.invalid("must be [x, y]")
					return s
				}
				s.coords = append(s.coords, pt.list[0].number(-40, 180), pt.list[1].number(-40, 180))
			}
		case "d":
			s.path = g.drawingPath()
		case "r", "rx", "ry":
			s.coords = append(s.coords, g.number(0, 120))
		case "w", "h":
			s.coords = append(s.coords, g.number(0, 180))
		default:
			s.coords = append(s.coords, g.number(-40, 180))
		}
	}
	if v.has("fill") {
		s.fill = v.get("fill").role(true)
	}
	if v.has("stroke") {
		s.stroke = v.get("stroke").role(true)
	}
	if s.stroke != "none" {
		s.width = 2
		if v.has("width") {
			s.width = v.get("width").number(.5, 8)
		}
	} else if v.has("width") {
		v.get("width").invalid("needs a stroke")
	}
	if s.fill == "none" && s.stroke == "none" {
		if s.kind == "line" {
			v.invalid("needs a stroke")
		} else {
			v.invalid("draws nothing: set fill or stroke")
		}
	}
	*tally++
	if *tally > 400 {
		v.reject("too_many_shapes", "makes more than 400 shapes")
	}
	return s
}

// The normalized spec has a fixed property order. Only checked roles, numbers
// and the restricted path grammar enter these templates, never agent markup.
func (s jacketShape) normalized() string {
	var b strings.Builder
	fmt.Fprintf(&b, `{"kind":%q`, s.kind)
	if s.child != nil {
		fmt.Fprintf(&b, `,"count":%d`, s.count)
	}
	for i, k := range strings.Fields(shapeGeometry[s.kind]) {
		fmt.Fprintf(&b, `,%q:`, k)
		switch k {
		case "d":
			fmt.Fprintf(&b, "%q", s.path)
		case "points":
			b.WriteByte('[')
			for j := 0; j < len(s.coords); j += 2 {
				if j > 0 {
					b.WriteByte(',')
				}
				fmt.Fprintf(&b, "[%s,%s]", coord(s.coords[j]), coord(s.coords[j+1]))
			}
			b.WriteByte(']')
		default:
			b.WriteString(coord(s.coords[i]))
		}
	}
	if s.child != nil {
		fmt.Fprintf(&b, `,"shape":%s}`, s.child.normalized())
	} else {
		fmt.Fprintf(&b, `,"fill":%q,"stroke":%q,"width":%s}`, s.fill, s.stroke, coord(s.width))
	}
	return b.String()
}

func checkJacket(v input, edition string) (*jacketArt, *refusal) {
	v.schema("format edition seenRevision ground title shapes", "")
	if v.get("format").str() != "sanguine-jacket/1" {
		v.get("format").invalid("must be sanguine-jacket/1")
	}
	ed := v.get("edition")
	if !digestOK(ed.str()) {
		ed.invalid("must be 64 lowercase hex characters")
	} else if ed.str() != edition {
		ed.reject("edition_mismatch", "names another edition")
	}
	rev := v.get("seenRevision").integer(0, 1<<31)
	art := &jacketArt{ground: v.get("ground").role(false), title: v.get("title").role(false)}
	if art.title == art.ground {
		v.get("title").invalid("must differ from ground")
	}
	shapes := v.get("shapes")
	if len(shapes.list) == 0 {
		shapes.invalid("must hold at least one shape")
	}
	if len(shapes.list) > 48 {
		shapes.reject("too_many_shapes", "holds more than 48 shapes")
	}
	if *v.problem != nil {
		return nil, *v.problem
	}
	var normalized []string
	for _, x := range shapes.list {
		s := x.shape(false, &art.count)
		if *v.problem != nil {
			return nil, *v.problem
		}
		art.shapes = append(art.shapes, s)
		normalized = append(normalized, s.normalized())
	}
	budget := 120 << 10
	for i, s := range art.shapes {
		budget -= len(s.svg(art.colors("Blood")))
		if budget < 0 {
			shapes.list[i].reject("svg_too_large", "draws more than the SVG budget")
			return nil, *v.problem
		}
	}
	spec := fmt.Sprintf(`{"format":"sanguine-jacket/1","edition":%q,"seenRevision":%d,"ground":%q,"title":%q,"shapes":[%s]}`, edition, rev, art.ground, art.title, strings.Join(normalized, ","))
	art.hash = fmt.Sprintf("%x", sha256.Sum256([]byte(spec)))
	return art, nil
}

func (a jacketArt) colors(theme string) map[string]string {
	p := themes[theme]
	c := map[string]string{"paper": fmt.Sprintf("#%06x", p[0]), "ink": fmt.Sprintf("#%06x", p[1]), "accent": fmt.Sprintf("#%06x", p[2]), "none": "none"}
	if p[1] == p[2] {
		if a.ground == "ink" {
			c["accent"] = c["paper"]
		} else if a.ground == "accent" {
			c["ink"] = c["paper"]
		}
	}
	return c
}
func (s jacketShape) svg(c map[string]string) string {
	var b strings.Builder
	if s.child != nil {
		child := s.child.svg(c)
		p := s.coords
		for i := 0; i < s.count; i++ {
			k := float64(i)
			fmt.Fprintf(&b, `<g transform="translate(%s %s) rotate(%s %s %s)">%s</g>`, coord(p[0]*k), coord(p[1]*k), coord(p[2]*k), coord(p[3]), coord(p[4]), child)
		}
		return b.String()
	}
	fmt.Fprintf(&b, "<%s ", s.kind)
	for i, key := range strings.Fields(shapeGeometry[s.kind]) {
		switch key {
		case "d":
			fmt.Fprintf(&b, `d="%s" `, s.path)
		case "points":
			b.WriteString(`points="`)
			for j := 0; j < len(s.coords); j += 2 {
				if j > 0 {
					b.WriteByte(' ')
				}
				fmt.Fprintf(&b, "%s,%s", coord(s.coords[j]), coord(s.coords[j+1]))
			}
			b.WriteString(`" `)
		default:
			if key == "w" {
				key = "width"
			} else if key == "h" {
				key = "height"
			}
			fmt.Fprintf(&b, `%s="%s" `, key, coord(s.coords[i]))
		}
	}
	fmt.Fprintf(&b, `fill="%s" stroke="%s"`, c[s.fill], c[s.stroke])
	if s.stroke != "none" {
		fmt.Fprintf(&b, ` stroke-width="%s"`, coord(s.width))
	}
	return b.String() + "/>"
}

func jacketCut(s string, limit int, more bool) string {
	if !more && utf8.RuneCountInString(s) <= limit {
		return s
	}
	r := []rune(s)
	i := min(len(r), limit-1)
	for i > 0 && i < len(r) && (unicode.IsMark(r[i]) || r[i] == '\u200d' || r[i-1] == '\u200d' || r[i] >= 0x1f3fb && r[i] <= 0x1f3ff) {
		i--
	}
	return string(r[:i]) + "…"
}
func jacketText(title string, authors []string) (float64, []string, string) {
	plain := func(r rune) rune {
		if r < 32 || r == 127 {
			return -1
		}
		return r
	}
	words := strings.Fields(strings.Map(plain, title))
	if len(words) == 0 {
		words = []string{"Untitled"}
	}
	size, limit := 19., 12
	for _, w := range words {
		if utf8.RuneCountInString(w) > 12 {
			size, limit = 15, 15
		}
	}
	var lines []string
	line := ""
	for _, w := range words {
		if line != "" && utf8.RuneCountInString(line+" "+w) > limit {
			lines = append(lines, jacketCut(line, limit, len(lines) == 2))
			line = ""
			if len(lines) == 3 {
				break
			}
		}
		if line != "" {
			line += " "
		}
		line += w
	}
	if line != "" {
		lines = append(lines, jacketCut(line, limit, false))
	}
	return size, lines, jacketCut(strings.Map(plain, strings.ToUpper(strings.Join(authors, ", "))), 26, false)
}
