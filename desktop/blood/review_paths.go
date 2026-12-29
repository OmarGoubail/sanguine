package main

import (
	"fmt"
	"slices"
	"strings"
)

type pathPlace struct {
	Label, Fragment string
	Spine           int
}
type pathRange struct{ Start, End string }
type candidate struct {
	Title                string
	Authors, Identifiers []string
}
type requirement struct{ ID, Reason string }
type pathNode struct {
	ID, Kind, Parent, Title, Edition, StartQuote, Note string
	Candidate                                          *candidate
	Requires                                           []requirement
	Contents                                           []pathPlace
	Range                                              *pathRange
}
type pathDraft struct {
	ReviewID, Inbox, ServerAgent, DraftID, Body, Tree, Title, Status string
	BaseRevision                                                     int
	Steps                                                            []pathNode
	AcceptedSteps                                                    []string
}
type readingPath struct {
	Title, Next, AgentDrafts string
	Nodes                    []pathNode
}
type pathRevision struct {
	Revision int
	Path     readingPath
	At, Note string
}
type pathFile struct {
	ID       string
	Revision int
	Path     readingPath
	Marks    map[string]learningMark
	History  []pathRevision
}
type learningMark struct{ Mark, On string }

func (v input) place() pathPlace {
	p := pathPlace{Label: v.get("label").text(120), Spine: v.get("spine").integer(0, 100000)}
	frag, ok := v.get("fragment").value.(string)
	if !ok || len(frag) > 200 || strings.IndexFunc(frag, func(c rune) bool { return c <= 32 || c == 127 }) >= 0 {
		v.get("fragment").invalid("must be the fragment from the book's contents, at most 200 bytes")
	}
	p.Fragment = frag
	return p
}
func (v input) step(l *library) pathNode {
	n := pathNode{ID: v.get("id").text(120), Kind: v.get("kind").str()}
	switch n.Kind {
	case "branch", "choice", "step":
		v.schema("id kind label", "parent requires")
		n.Title = v.get("label").text(120)
	case "reading":
		if v.has("candidate") {
			v.schema("id kind candidate", "label parent requires note")
			c := v.get("candidate")
			c.schema("title authors", "identifiers")
			n.Candidate = &candidate{Title: c.get("title").text(80)}
			n.Title = n.Candidate.Title
			if v.has("label") {
				v.get("label").text(120)
			}
			for _, k := range []string{"authors", "identifiers"} {
				if !c.has(k) {
					continue
				}
				list := c.get(k)
				if list.list == nil {
					list.invalid("must be a list")
				}
				if len(list.list) > 10 {
					list.reject("too_many_items", "must list at most 10 items")
				}
				var vals []string
				for _, item := range list.list {
					vals = append(vals, item.text(120))
				}
				if k == "authors" {
					n.Candidate.Authors = vals
				} else {
					n.Candidate.Identifiers = vals
				}
			}
		} else {
			v.schema("id kind edition label spine fragment", "parent requires quote end note")
			n.Edition = v.get("edition").str()
			if !digestOK(n.Edition) {
				v.get("edition").invalid("must be 64 lowercase hex characters")
			} else if l.find(n.Edition) == nil {
				v.get("edition").reject("unknown_edition", "is not a known edition")
			}
			n.Contents = []pathPlace{v.place()}
			n.Title = n.Contents[0].Label
			if v.has("end") {
				end := v.get("end")
				end.schema("label spine fragment", "")
				n.Contents = append(n.Contents, end.place())
			}
			if v.has("quote") {
				n.StartQuote = v.get("quote").text(200)
			}
		}
		if v.has("note") {
			n.Note = v.get("note").text(280)
		}
	default:
		v.get("kind").invalid("must be reading, branch, choice or step")
	}
	if p := v.get("parent"); p.value != nil {
		n.Parent = p.str()
		if n.Parent == "" {
			p.invalid("must be a step ID")
		}
	}
	if v.has("requires") {
		req := v.get("requires")
		if req.list == nil || len(req.list) > 8 {
			req.invalid("must list at most 8 steps")
		}
		for _, r := range req.list {
			r.schema("id reason", "")
			n.Requires = append(n.Requires, requirement{r.get("id").str(), r.get("reason").text(120)})
		}
	}
	return n
}

func (v input) pathDraft(l *library, paths map[string]pathFile) pathDraft {
	if len(v.canonical()) > 16384 {
		v.reject("too_large", "is larger than 16 KiB")
	}
	v.schema("format tree baseRevision title steps", "")
	if v.get("format").str() != "sanguine-path/1" {
		v.get("format").invalid("must be sanguine-path/1")
	}
	d := pathDraft{Status: "pending"}
	var base pathFile
	if t := v.get("tree"); t.value != nil {
		d.Tree = t.str()
		base = paths[d.Tree]
		if base.ID == "" {
			t.reject("unknown_tree", "names no path")
		} else if base.Path.AgentDrafts == "locked" {
			t.reject("path_locked", "does not take drafts")
		}
	}
	d.BaseRevision = v.get("baseRevision").integer(0, 1<<30)
	if d.Tree == "" && d.BaseRevision != 0 {
		v.get("baseRevision").invalid("must be 0 for a new path")
	}
	d.Title = v.get("title").text(80)
	steps := v.get("steps")
	if len(steps.list) == 0 {
		steps.invalid("must hold at least one step")
	}
	if len(steps.list) > 20 {
		steps.reject("too_many_steps", "holds more than 20 steps")
	}
	if *v.problem != nil {
		return d
	}
	for _, s := range steps.list {
		d.Steps = append(d.Steps, s.step(l))
	}
	if issue := checkTree(base.Path.Nodes, d.Steps); issue != nil && *v.problem == nil {
		*v.problem = issue
	}
	return d
}

// Check again at accept time: another draft can add a conflicting node while
// this one is waiting. Parent edges and prerequisite edges are separate graphs.
func checkTree(existing, added []pathNode) *refusal {
	byID := map[string]pathNode{}
	for _, n := range existing {
		byID[n.ID] = n
	}
	issue := func(i int, field, message string) *refusal {
		return &refusal{422, "invalid_path", fmt.Sprintf("/path/steps/%d/%s", i, field), message}
	}
	for i, n := range added {
		if _, ok := byID[n.ID]; ok || n.ID == "" {
			e := issue(i, "id", "is used twice")
			e.Code = "duplicate_id"
			return e
		}
		byID[n.ID] = n
	}
	colors := map[string]int{}
	var cycle func(string) bool
	cycle = func(id string) bool {
		if colors[id] != 0 {
			return colors[id] == 1
		}
		colors[id] = 1
		for _, r := range byID[id].Requires {
			if cycle(r.ID) {
				return true
			}
		}
		colors[id] = 2
		return false
	}
	for i, n := range added {
		depth := 1
		for p := n.Parent; p != ""; p = byID[p].Parent {
			depth++
			if depth > 6 {
				return issue(i, "parent", "makes a loop or exceeds 6 levels")
			}
			if k := byID[p].Kind; k != "branch" && k != "choice" {
				return issue(i, "parent", "must name a branch or a choice")
			}
		}
		for j, r := range n.Requires {
			if _, ok := byID[r.ID]; !ok || r.ID == n.ID {
				return issue(i, fmt.Sprintf("requires/%d/id", j), "names no other step")
			}
		}
		if cycle(n.ID) {
			return issue(i, "requires", "makes a cycle")
		}
	}
	return nil
}

type pathRow struct {
	index  int
	number string
	layer  int
}

func pathOutline(nodes []pathNode) []pathRow {
	var out []pathRow
	children := map[string][]int{}
	ids := map[string]bool{}
	for _, n := range nodes {
		ids[n.ID] = true
	}
	for i, n := range nodes {
		parent := n.Parent
		if !ids[parent] {
			parent = ""
		}
		children[parent] = append(children[parent], i)
	}
	var walk func(string, string)
	seen := map[int]bool{}
	walk = func(p, prefix string) {
		for i, j := range children[p] {
			if seen[j] {
				continue
			}
			seen[j] = true
			number := fmt.Sprintf("%s%d", prefix, i+1)
			out = append(out, pathRow{j, number, 0})
			walk(nodes[j].ID, number+".")
		}
	}
	walk("", "")
	return out
}
func nodeIndex(nodes []pathNode, id string) int {
	return slices.IndexFunc(nodes, func(n pathNode) bool { return n.ID == id })
}
func prerequisites(n pathNode, nodes []pathNode) []requirement {
	if p := nodeIndex(nodes, n.Parent); p >= 0 && nodes[p].Kind == "choice" {
		return slices.Concat(n.Requires, nodes[p].Requires)
	}
	return n.Requires
}
func pathLayers(nodes []pathNode, outline []pathRow) []pathRow {
	levels := map[int]int{}
	numbers := make([]string, len(nodes))
	for _, r := range outline {
		numbers[r.index] = r.number
	}
	group := func(i int) int {
		if p := nodeIndex(nodes, nodes[i].Parent); p >= 0 && nodes[p].Kind == "choice" {
			return p
		}
		return i
	}
	var level func(int) int
	level = func(i int) int {
		if l, ok := levels[i]; ok {
			return l
		}
		levels[i] = 0
		l := 0
		for _, r := range prerequisites(nodes[i], nodes) {
			if j := nodeIndex(nodes, r.ID); j >= 0 {
				l = max(l, level(group(j))+1)
			}
		}
		levels[i] = l
		return l
	}
	var out []pathRow
	for i, n := range nodes {
		if n.Kind != "branch" && group(i) == i {
			out = append(out, pathRow{i, numbers[i], level(i)})
		}
	}
	slices.SortStableFunc(out, func(a, b pathRow) int { return a.layer - b.layer })
	return out
}
func (f pathFile) nextUp(checks map[string]placeCheck) int {
	nodes := f.Path.Nodes
	ready := func(n pathNode) bool {
		m := f.Marks[n.ID].Mark
		return m != "understood" && m != "skipped" && (n.Kind == "step" || n.Kind == "reading" && n.Range != nil && checks[n.ID].verified())
	}
	if i := nodeIndex(nodes, f.Path.Next); i >= 0 && ready(nodes[i]) {
		return i
	}
	for _, r := range pathOutline(nodes) {
		n := nodes[r.index]
		if !ready(n) {
			continue
		}
		if p := nodeIndex(nodes, n.Parent); p >= 0 && nodes[p].Kind == "choice" && slices.ContainsFunc(nodes, func(k pathNode) bool { return k.Parent == n.Parent && f.Marks[k.ID].Mark == "understood" }) {
			continue
		}
		return r.index
	}
	return -1
}

func (d pathDraft) selection(f pathFile, checks map[string]placeCheck, left map[string]bool) ([]pathNode, []string) {
	names := map[string]string{}
	known := map[string]bool{}
	for _, n := range f.Path.Nodes {
		known[n.ID] = true
	}
	var keep []pathNode
	var dropped []string
	for _, n := range d.Steps {
		names[n.ID] = n.Title
		if left[n.ID] || n.Edition != "" && !checks[n.ID].verified() {
			continue
		}
		n.Range = checks[n.ID].span
		known[n.ID] = true
		keep = append(keep, n)
	}
	for i, n := range keep {
		if n.Parent != "" && !known[n.Parent] {
			dropped = append(dropped, fmt.Sprintf("%q moves to the top level without %q.", n.Title, names[n.Parent]))
			keep[i].Parent = ""
		}
		keep[i].Requires = nil
		for _, r := range n.Requires {
			if known[r.ID] {
				keep[i].Requires = append(keep[i].Requires, r)
			} else {
				dropped = append(dropped, fmt.Sprintf("%q no longer waits for %q.", n.Title, names[r.ID]))
			}
		}
	}
	return keep, dropped
}
