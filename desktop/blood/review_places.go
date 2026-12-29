package main

import (
	"context"
	"fmt"
	"slices"
	"strconv"
	"strings"
)

type placeCheck struct {
	state, reason string
	span          *pathRange
}

func (c placeCheck) verified() bool { return c.state == "Verified" && c.span != nil }

type point struct {
	spine, offset int
	hash          string
}

func position(s string) point {
	p := strings.Split(s, ":")
	if len(p) != 5 || p[0] != "sanguine" || p[1] != "1" || !digestOK(p[4]) || len(p[2]) > 18 || len(p[3]) > 18 {
		return point{}
	}
	i, e := strconv.Atoi(p[2])
	j, f := strconv.Atoi(p[3])
	if e != nil || f != nil || i < 0 || j < 0 || strconv.Itoa(i) != p[2] || strconv.Itoa(j) != p[3] {
		return point{}
	}
	return point{i, j, p[4]}
}
func (p point) before(q point) bool {
	return p.spine < q.spine || p.spine == q.spine && p.offset < q.offset
}
func (r pathRange) resume(progress string) string {
	p, a, b := position(progress), position(r.Start), position(r.End)
	if p.hash != "" && !p.before(a) && p.before(b) && (p.spine != a.spine || p.hash == a.hash) && (p.spine != b.spine || p.hash == b.hash) {
		return progress
	}
	return r.Start
}

// Use a private engine, never the reader or its progress. A canceled check
// owns its handle until its last native call returns.
func checkPlaces(ctx context.Context, db *store, font string, nodes []pathNode, stored bool) map[string]placeCheck {
	checks := map[string]placeCheck{}
	groups := map[string][]pathNode{}
	for _, n := range nodes {
		if n.Kind != "reading" {
			continue
		}
		if n.Candidate != nil {
			checks[n.ID] = placeCheck{"Not in library", "A suggested book has no verified copy.", nil}
			continue
		}
		groups[n.Edition] = append(groups[n.Edition], n)
	}
	for digest, group := range groups {
		if ctx.Err() != nil {
			return nil
		}
		if err := db.verify(digest); err != nil {
			for _, n := range group {
				checks[n.ID] = placeCheck{"Not in library", "This copy is missing or changed.", nil}
			}
			continue
		}
		e := newEngine(db.path(digest), font)
		_, err := e.call(object{"op": "open", "width": 400, "height": 600, "size": 24, "margin": 32, "progress": ""})
		var toc page
		if err == nil {
			toc, err = e.call(object{"op": "contents"})
		}
		for _, n := range group {
			if ctx.Err() != nil {
				break
			}
			if err != nil {
				checks[n.ID] = placeCheck{"Unresolved", "Cannot read this copy.", nil}
			} else {
				checks[n.ID] = resolvePlace(ctx, e, toc.Items, n, stored)
			}
		}
		e.close()
	}
	return checks
}
func resolvePlace(ctx context.Context, e engine, toc []heading, n pathNode, stored bool) placeCheck {
	bad := func(reason string) placeCheck { return placeCheck{"Unresolved", reason, nil} }
	locate := func(spine int, fragment string) page {
		p, err := e.call(object{"op": "locate", "spine": spine, "fragment": fragment})
		if err != nil || p.Spine != spine {
			return page{}
		}
		return p
	}
	if stored {
		if n.Range == nil {
			return bad("No stored range.")
		}
		a, b := position(n.Range.Start), position(n.Range.End)
		if a.hash == "" || b.hash == "" || !a.before(b) {
			return bad("Invalid stored range.")
		}
		for _, p := range []point{a, b} {
			end := position(locate(p.spine, "").EndProgress)
			if end.hash != p.hash || p.offset > end.offset {
				return placeCheck{"Changed", "The chapter differs from the saved range.", nil}
			}
		}
		return placeCheck{"Verified", "Checked against this copy.", n.Range}
	}
	if len(n.Contents) == 0 {
		return bad("No place.")
	}
	last := -1
	for _, p := range n.Contents {
		i := slices.IndexFunc(toc, func(h heading) bool { return h.Spine == p.Spine && h.Fragment == p.Fragment })
		if i < 0 {
			return bad("No matching contents entry for “" + p.Label + "”.")
		}
		if toc[i].Label != p.Label {
			return bad("This copy calls that entry “" + toc[i].Label + "”.")
		}
		if i < last {
			return bad("The end comes before the start.")
		}
		last = i
	}
	first := n.Contents[0]
	start := locate(first.Spine, first.Fragment).Progress
	if start == "" {
		return bad("Cannot locate the chapter start.")
	}
	end := ""
	entry := toc[last]
	next := slices.IndexFunc(toc[last+1:], func(h heading) bool { return h.Spine >= 0 && h.Depth <= entry.Depth })
	if next < 0 {
		end = locate(entry.Spine, "").EndProgress
	} else {
		h := toc[last+1+next]
		p := locate(h.Spine, h.Fragment)
		if p.Progress == "" {
			return bad("Cannot locate the next chapter.")
		}
		if p.Offset > 0 {
			end = p.Progress
		} else {
			for i := p.Spine - 1; i >= entry.Spine && end == "" && ctx.Err() == nil; i-- {
				end = locate(i, "").EndProgress
			}
		}
	}
	a, b := position(start), position(end)
	if a.hash == "" || b.hash == "" || !a.before(b) {
		return bad("The range is empty or its end was not found.")
	}
	if n.StartQuote != "" {
		count := 0
		for i := a.spine; i <= b.spine; i++ {
			cursor := ""
			for batch := 0; ; batch++ {
				if ctx.Err() != nil || batch >= 64 {
					return bad("Could not finish checking this quote.")
				}
				p, err := e.call(object{"op": "search", "exact": true, "query": n.StartQuote, "spine": i, "limit": 60, "cursor": cursor})
				if err != nil || len(p.Skipped) > 0 {
					return bad("The quote could not be checked.")
				}
				for _, hit := range p.Hits {
					at := position(hit.Progress)
					if at.hash == "" || at.spine != i {
						return bad("Invalid search result.")
					}
					if !at.before(a) && at.before(b) {
						count++
						if count > 1 {
							return bad("The quote appears more than once in this range.")
						}
					}
				}
				if !p.More {
					break
				}
				if p.Cursor == "" || p.Cursor == cursor {
					return bad("Incomplete quote search.")
				}
				cursor = p.Cursor
			}
		}
		if count != 1 {
			return bad("The quote is not in this range.")
		}
	}
	return placeCheck{"Verified", fmt.Sprintf("Spine %d, byte %d to spine %d, byte %d", a.spine, a.offset, b.spine, b.offset), &pathRange{start, end}}
}
