package main

import (
	"image"
	"math"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/fogleman/gg"
)

// Render only parsed geometry into a clipped bitmap. Neither the original
// JSON nor a server-supplied SVG ever goes to a renderer.
func (s jacketShape) draw(dc *gg.Context, colors map[string]string) {
	p := s.coords
	switch s.kind {
	case "repeat":
		for i := 0; i < s.count; i++ {
			k := float64(i)
			dc.Push()
			dc.Translate(k*p[0], k*p[1])
			dc.RotateAbout(k*p[2]*math.Pi/180, p[3], p[4])
			s.child.draw(dc, colors)
			dc.Pop()
		}
		return
	case "rect":
		dc.DrawRectangle(p[0], p[1], p[2], p[3])
	case "circle":
		dc.DrawCircle(p[0], p[1], p[2])
	case "ellipse":
		dc.DrawEllipse(p[0], p[1], p[2], p[3])
	case "line":
		dc.DrawLine(p[0], p[1], p[2], p[3])
	case "polygon", "polyline":
		dc.MoveTo(p[0], p[1])
		for i := 2; i < len(p); i += 2 {
			dc.LineTo(p[i], p[i+1])
		}
		if s.kind == "polygon" {
			dc.ClosePath()
		}
	case "path":
		tokens := strings.Fields(s.path)
		i := 0
		num := func() float64 { f, _ := strconv.ParseFloat(tokens[i], 64); i++; return f }
		var x, y, x0, y0 float64
		for i < len(tokens) {
			cmd := tokens[i]
			i++
			switch cmd {
			case "M":
				x, y = num(), num()
				x0, y0 = x, y
				dc.MoveTo(x, y)
			case "L":
				x, y = num(), num()
				dc.LineTo(x, y)
			case "H":
				x = num()
				dc.LineTo(x, y)
			case "V":
				y = num()
				dc.LineTo(x, y)
			case "Q":
				a, b := num(), num()
				x, y = num(), num()
				dc.QuadraticTo(a, b, x, y)
			case "C":
				a, b, c, d := num(), num(), num(), num()
				x, y = num(), num()
				dc.CubicTo(a, b, c, d, x, y)
			case "Z":
				dc.ClosePath()
				x, y = x0, y0
			}
		}
	}
	if s.fill != "none" {
		dc.SetHexColor(colors[s.fill])
		dc.FillPreserve()
	}
	if s.stroke != "none" {
		dc.SetHexColor(colors[s.stroke])
		dc.SetLineWidth(2 * s.width)
		dc.Stroke()
	} else {
		dc.ClearPath()
	}
}
func (art jacketArt) paint(out []byte, font, theme, title string, authors []string) bool {
	dc := gg.NewContext(290, 408)
	c := art.colors(theme)
	dc.SetHexColor(c[art.ground])
	dc.Clear()
	dc.Scale(290./140, 408./208)
	dc.SetLineCapButt()
	dc.DrawRectangle(0, 0, 140, 112)
	dc.Clip()
	for _, s := range art.shapes {
		s.draw(dc, c)
	}
	dc.ResetClip()
	dc.SetHexColor(c[art.title])
	dc.SetLineWidth(6)
	dc.DrawLine(6, 118, 134, 118)
	dc.Stroke()
	size, lines, by := jacketText(title, authors)
	dc.Identity()
	if dc.LoadFontFace(font+"-Bold.ttf", size*2) != nil {
		return false
	}
	for i, l := range lines {
		w, _ := dc.MeasureString(l)
		dc.Push()
		dc.Translate(24, (126+size+float64(i)*size*1.1)*408/208)
		if w > 246 {
			dc.Scale(246/w, 1)
		}
		dc.DrawString(l, 0, 0)
		dc.Pop()
	}
	if dc.LoadFontFace(filepath.Join(filepath.Dir(font), "FiraSans-Regular.ttf"), 16) != nil {
		return false
	}
	w, _ := dc.MeasureString(by)
	dc.Translate(24, 392)
	if w > 246 {
		dc.Scale(246/w, 1)
	}
	dc.DrawString(by, 0, 0)
	return copy(out, dc.Image().(*image.RGBA).Pix) == 290*408*4
}
