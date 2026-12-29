package main

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"slices"
	"strings"
)

// Persist local decisions across refreshes. Never expose an old library's
// pending proposals just because the next library also paired as an owner.
func (r *reviewState) waiting(d pathDraft) bool {
	return d.Status == "pending" && (!strings.HasPrefix(d.Inbox, "server:") || r.listed[draftKey{d.Inbox, d.DraftID}] == d.ReviewID && d.ReviewID != "")
}

func (r *reviewState) proposal() (int, pathDraft) {
	if r.draft {
		for i, d := range r.data.Proposals {
			if d.ReviewID == r.selected && r.waiting(d) {
				return i, d
			}
		}
	}
	return -1, pathDraft{}
}
func (r *reviewState) pathItems() (pathDraft, pathFile, []pathNode) {
	_, d := r.proposal()
	if r.draft {
		f := r.data.Paths[d.Tree]
		return d, f, slices.Concat(f.Path.Nodes, d.Steps)
	}
	f := r.data.Paths[r.selected]
	return d, f, f.Path.Nodes
}
func (a *app) selectPath(id string, draft bool) {
	r := &a.review
	a.reviewClose()
	r.selected = id
	r.draft = draft
	r.node = -1
	r.checks = map[string]placeCheck{}
	if id == "" {
		a.panel = ""
		return
	}
	a.panel = "Path"
	d, f, _ := r.pathItems()
	nodes := f.Path.Nodes
	if draft {
		a.panel = "Path draft"
		nodes = d.Steps
		if r.left[id] == nil {
			r.left[id] = map[string]bool{}
		}
	}
	for _, n := range nodes {
		if n.Kind == "reading" {
			r.checks[n.ID] = placeCheck{state: "Checking…"}
		}
	}
	if len(r.checks) == 0 {
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan map[string]placeCheck, 1)
	r.cancel = cancel
	r.checking = done
	db, font := a.db, a.font
	go func() { done <- checkPlaces(ctx, db, font, nodes, !draft) }()
}
func (r *reviewState) pathIDs() []string {
	ids := slices.Sorted(maps.Keys(r.data.Paths))
	at := func(key string) string {
		if h := r.data.Paths[key].History; len(h) > 0 {
			return h[0].At
		}
		return ""
	}
	slices.SortStableFunc(ids, func(x, y string) int { return strings.Compare(at(x), at(y)) })
	return ids
}
func (a *app) pathAction(op, param string, i int) error {
	r := &a.review
	switch op {
	case "draft":
		if i < 0 || i >= len(r.data.Proposals) {
			return chooseAgain
		}
		d := r.data.Proposals[i]
		if !r.waiting(d) {
			return chooseAgain
		}
		a.selectPath(d.ReviewID, true)
		return nil
	case "path":
		ids := r.pathIDs()
		if i < 0 || i >= len(ids) {
			return chooseAgain
		}
		a.selectPath(ids[i], false)
		return nil
	}
	if !strings.HasPrefix(a.panel, "Path") || r.selected == "" {
		return chooseAgain
	}
	d, f, nodes := r.pathItems()
	switch op {
	case "outline", "map":
		r.layered = op == "map"
		r.node = -1
		return nil
	case "acceptPath", "decline":
		return a.decidePath(op == "decline", param)
	case "node":
		if i < 0 || i >= len(nodes) {
			return chooseAgain
		}
		if i == r.node {
			r.node = -1
		} else {
			r.node = i
		}
		return nil
	case "next":
		i = f.nextUp(r.checks)
	default:
		i = r.node
	}
	if i < 0 || i >= len(nodes) {
		return chooseAgain
	}
	n := nodes[i]
	if r.draft {
		if op != "toggle" || i < len(f.Path.Nodes) || n.Edition != "" && !r.checks[n.ID].verified() {
			return chooseAgain
		}
		left := r.left[d.ReviewID]
		left[n.ID] = !left[n.ID]
		return nil
	}
	if n.Kind != "step" && n.Kind != "reading" {
		return chooseAgain
	}
	if op == "open" || op == "next" && n.Kind == "reading" {
		c := r.checks[n.ID]
		b := a.l.find(n.Edition)
		if b == nil || n.Range == nil || !c.verified() || *c.span != *n.Range {
			return errors.New("This place has not been verified.")
		}
		return a.openAtPosition(n.Edition, n.Range.resume(b.Progress))
	}
	if op == "next" {
		param = "understood"
	} else if op != "mark" {
		return chooseAgain
	}
	if _, ok := markLabels[param]; !ok {
		return chooseAgain
	}
	old := f.Marks[n.ID]
	if err := a.setLearning(f.ID, n.ID, learningMark{param, now()}); err != nil {
		return err
	}
	r.offer(func() error { return a.setLearning(f.ID, n.ID, old) })
	return nil
}

var markLabels = map[string]string{"none": "Not started", "learning": "Learning", "understood": "Understood", "skipped": "Skipped"}

func (a *app) setLearning(id, node string, m learningMark) error {
	r := &a.review
	s := r.data.copy()
	f := s.Paths[id]
	if nodeIndex(f.Path.Nodes, node) < 0 {
		return chooseAgain
	}
	f.Marks = maps.Clone(f.Marks)
	if f.Marks == nil {
		f.Marks = map[string]learningMark{}
	}
	if m.Mark == "none" || m.Mark == "" {
		delete(f.Marks, node)
	} else {
		f.Marks[node] = m
	}
	s.Paths[id] = f
	if err := s.save(a.db.root); err != nil {
		return err
	}
	r.data = s
	a.notice = "Learning mark saved. Reading progress is separate."
	return nil
}
func (a *app) decidePath(decline bool, confirm string) error {
	r := &a.review
	i, d := r.proposal()
	if i < 0 {
		return chooseAgain
	}
	s := r.data.copy()
	before := s.Paths[d.Tree]
	f := before
	message := "Declined on this device only."
	s.Proposals[i].Status = "declined"
	if !decline {
		if r.checking != nil {
			return errors.New("Wait for chapter checks.")
		}
		if d.Tree == "" {
			f = pathFile{ID: uuid(), Path: readingPath{Title: d.Title, AgentDrafts: "allowed"}}
		} else if f.ID == "" || f.Path.AgentDrafts == "locked" {
			return chooseAgain
		}
		if f.Revision != d.BaseRevision && confirm != fmt.Sprint(f.Revision) {
			return fmt.Errorf("Review revision %d before accepting.", f.Revision)
		}
		keep, dropped := d.selection(f, r.checks, r.left[d.ReviewID])
		if len(keep) == 0 {
			return errors.New("Choose at least one verified step.")
		}
		if issue := checkTree(f.Path.Nodes, keep); issue != nil {
			return issue
		}
		f.Path.Nodes = slices.Concat(f.Path.Nodes, keep)
		f.Revision++
		message = fmt.Sprintf("Accepted %d of %d steps on this device only.", len(keep), len(d.Steps))
		if len(dropped) > 0 {
			message += fmt.Sprintf(" Removed %d links.", len(dropped))
		}
		f.History = append(slices.Clip(f.History), pathRevision{f.Revision, f.Path, now(), message})
		s.Paths[f.ID] = f
		s.Proposals[i].Status = "accepted"
		if len(keep) != len(d.Steps) {
			s.Proposals[i].Status = "partlyAccepted"
		}
		for _, n := range keep {
			s.Proposals[i].AcceptedSteps = append(s.Proposals[i].AcceptedSteps, n.ID)
		}
	}
	if err := s.save(a.db.root); err != nil {
		return err
	}
	r.data = s
	if decline {
		a.selectPath("", false)
	} else {
		a.selectPath(f.ID, false)
	}
	if d.ServerAgent != "" {
		message += " The library still lists this as pending."
	}
	a.notice = message
	r.offer(func() error {
		restored := r.data.copy()
		if !decline {
			current := restored.Paths[f.ID]
			if current.Revision != f.Revision {
				return errors.New("The path changed. Nothing was undone.")
			}
			if before.ID == "" {
				delete(restored.Paths, f.ID)
			} else {
				before.Marks = current.Marks
				restored.Paths[f.ID] = before
			}
		}
		restored.Proposals[i] = d
		if err := restored.save(a.db.root); err != nil {
			return err
		}
		r.data = restored
		a.selectPath(d.ReviewID, true)
		a.notice = "Undone on this device. The draft is waiting again."
		return nil
	})
	return nil
}

func (d pathDraft) source() string {
	if d.ServerAgent != "" {
		return "Agent “" + d.ServerAgent + "”"
	}
	return localSource
}
func (a *app) pathView(m object, controls rows) rows {
	r := &a.review
	var out rows
	if a.panel == "" {
		m["controls"] = append(controls, []string{"", "Check for drafts", "review refresh"})
		if r.message != "" {
			out = append(out, []string{r.message, "", ""})
		}
		for i, d := range r.data.Proposals {
			if !r.waiting(d) {
				continue
			}
			out = append(out, []string{d.Title, fmt.Sprintf("review draft %d", i), fmt.Sprintf("Draft · %s · %d steps", d.source(), len(d.Steps))})
		}
		for i, id := range r.pathIDs() {
			f := r.data.Paths[id]
			out = append(out, []string{f.Path.Title, fmt.Sprintf("review path %d", i), fmt.Sprintf("Revision %d · %d steps", f.Revision, len(f.Path.Nodes))})
		}
		if len(out) == 0 {
			out = append(out, []string{"Read toward a goal", "", "An agent can suggest a path. You choose which steps to keep."})
		}
		return append(out, r.refusals()...)
	}
	d, f, nodes := r.pathItems()
	summary := []string{f.Path.Title}
	next := -1
	if r.draft {
		if f.ID == "" {
			summary[0] = d.Title
		}
		summary = append(summary, "Draft · "+d.source())
		if d.ServerAgent != "" {
			summary = append(summary, "Your decision stays here. The library still counts this draft toward the agent’s 200 waiting drafts.")
		} else {
			summary = append(summary, "Any local app could have written this file. No grant verifies it.")
		}
		keep, dropped := d.selection(f, r.checks, r.left[r.selected])
		label := fmt.Sprintf("Accept %d of %d", len(keep), len(d.Steps))
		cmd := "review acceptPath"
		if d.BaseRevision != f.Revision {
			summary = append(summary, fmt.Sprintf("Written for revision %d. Check the current revision %d below.", d.BaseRevision, f.Revision))
			label = fmt.Sprintf("Accept into revision %d", f.Revision)
			cmd += fmt.Sprint(" ", f.Revision)
		}
		if r.checking != nil {
			summary = append(summary, "Checking chapters against your copies…")
		} else if len(keep) > 0 {
			controls = append(controls, []string{label, label, cmd})
		}
		controls = append(controls, []string{"", "Decline on this device", "review decline"})
		summary = append(summary, dropped...)
	} else {
		total, done := 0, 0
		for _, n := range nodes {
			if n.Kind == "reading" {
				total++
				if f.Marks[n.ID].Mark == "understood" {
					done++
				}
			}
		}
		summary = append(summary, fmt.Sprintf("Revision %d · %d of %d readings understood", f.Revision, done, total))
		waiting := slices.IndexFunc(r.data.Proposals, func(x pathDraft) bool {
			return x.Tree == f.ID && r.waiting(x)
		})
		if waiting >= 0 {
			controls = append(controls, []string{"", "Review waiting draft", fmt.Sprintf("review draft %d", waiting)})
		} else if next = f.nextUp(r.checks); next >= 0 {
			n := nodes[next]
			summary = append(summary, "Next up: "+n.Title)
			label := "Mark done"
			if n.Kind == "reading" {
				label = "Start reading"
				if b := a.l.find(n.Edition); b != nil && n.Range.resume(b.Progress) == b.Progress {
					label = "Continue reading"
				}
			}
			controls = append(controls, []string{label, label, "review next"})
		} else if r.checking != nil {
			summary = append(summary, "Checking your copies…")
		} else {
			summary = append(summary, "Nothing can start yet. Steps are marked or need a verified book.")
		}
	}
	mode := "Outline"
	list := pathOutline(nodes)
	if r.layered {
		mode = "Map"
		list = pathLayers(nodes, list)
	}
	controls = append(controls, []string{mode, "Outline", "review outline", "Map", "review map"})
	if r.node >= 0 && r.node < len(nodes) {
		n := nodes[r.node]
		summary = append(summary, "", n.Title)
		c := r.checks[n.ID]
		if n.Kind == "reading" {
			summary = append(summary, c.state+" · "+c.reason)
			if b := a.l.find(n.Edition); b != nil {
				summary = append(summary, b.Title)
			}
			for _, p := range n.Contents {
				summary = append(summary, p.Label)
			}
			if n.Candidate != nil {
				summary = append(summary, strings.Join(n.Candidate.Authors, ", "))
			}
		}
		if n.StartQuote != "" {
			summary = append(summary, "Starts near: “"+n.StartQuote+"”")
		}
		if n.Note != "" {
			summary = append(summary, "AI says: "+n.Note)
		}
		for _, req := range prerequisites(n, nodes) {
			if j := nodeIndex(nodes, req.ID); j >= 0 {
				summary = append(summary, "After “"+nodes[j].Title+"”: "+req.Reason)
			}
		}
		if r.draft && r.node >= len(f.Path.Nodes) && (n.Edition == "" || c.verified()) {
			label := "Leave out"
			if r.left[r.selected][n.ID] {
				label = "Include"
			}
			controls = append(controls, []string{"", label, "review toggle"})
		}
		if !r.draft && (n.Kind == "step" || n.Kind == "reading") {
			mark := markLabels[f.Marks[n.ID].Mark]
			if mark == "" {
				mark = "Not started"
			}
			controls = append(controls, []string{mark, "Not started", "review mark none", "Learning", "review mark learning"}, []string{mark, "Understood", "review mark understood", "Skipped", "review mark skipped"})
			if c.verified() {
				controls = append(controls, []string{"", "Open at this step", "review open"})
			}
		}
		m["active"] = fmt.Sprintf("review node %d", r.node)
	}
	summary = append(summary, "", mode)
	last := -1
	for _, row := range list {
		n := nodes[row.index]
		c := r.checks[n.ID]
		status := n.Kind
		if n.Kind == "choice" {
			status = "Read one of these"
		}
		if r.layered && row.layer != last {
			last = row.layer
			summary = append(summary, fmt.Sprintf("Layer %d", last+1))
		}
		if r.draft && row.index >= len(f.Path.Nodes) {
			if n.Edition != "" && !c.verified() {
				status = c.state
			} else if r.left[r.selected][n.ID] {
				status = "Left out"
			} else {
				status = "Included · " + status
			}
		} else if n.Kind == "reading" || n.Kind == "step" {
			status = markLabels[f.Marks[n.ID].Mark]
			if status == "" {
				status = "Not started"
			}
			if n.Kind == "reading" && c.state != "" && !c.verified() {
				status = c.state
			}
		}
		if row.index == next {
			status = "Next up · " + status
		}
		title := row.number + "  " + n.Title
		summary = append(summary, title+" · "+status)
		out = append(out, []string{title, fmt.Sprintf("review node %d", row.index), status})
		if r.layered {
			for _, k := range nodes {
				if k.Parent == n.ID && n.Kind == "choice" {
					summary = append(summary, "    "+k.Title)
				}
			}
			for _, req := range n.Requires {
				if j := nodeIndex(nodes, req.ID); j >= 0 {
					summary = append(summary, "After “"+nodes[j].Title+"”: "+req.Reason)
				}
			}
		}
	}
	m["controls"] = controls
	m["summary"] = strings.Join(summary, "\n")
	return out
}
