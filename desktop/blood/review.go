package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"sanguine/desktop/syncclient"
	"strconv"
	"strings"
	"time"
)

var chooseAgain = errors.New("Refresh and choose this draft again.")

type draftKey struct{ inbox, draftID string }

type reviewState struct {
	data                     reviewData
	owner                    syncclient.ReviewOwner
	pending                  chan reviewResult
	server                   []jacketDraft
	listed                   map[draftKey]string
	remote                   bool
	filter, message, preview string
	selected                 string
	draft, layered           bool
	node                     int
	left                     map[string]map[string]bool
	checks                   map[string]placeCheck
	checking                 chan map[string]placeCheck
	cancel                   context.CancelFunc
	undo                     func() error
	expires                  time.Time
}
type reviewResult struct {
	q     syncclient.ReviewRequest
	reply syncclient.ReviewReply
	err   error
}

func (a *app) reviewClose() {
	r := &a.review
	if r.cancel != nil {
		r.cancel()
		r.cancel = nil
	}
	r.checking = nil
	r.pending = nil
	r.undo = nil
}
func (a *app) requestReview(q syncclient.ReviewRequest) error {
	r := &a.review
	owner, err := syncclient.OwnerForReview(a.db.root)
	if err != nil {
		return err
	}
	if owner != r.owner {
		return chooseAgain
	}
	if r.pending != nil {
		return errors.New("Wait for the library to finish.")
	}
	done := make(chan reviewResult, 1)
	root := a.db.root
	r.pending = done
	r.message = "Checking the library…"
	go func() { reply, err := owner.Run(root, q); done <- reviewResult{q, reply, err} }()
	return nil
}
func (a *app) reviewPoll() bool {
	r := &a.review
	if a.r != nil || a.screen != "Jackets" && a.screen != "Paths" {
		a.reviewClose()
		r.server = nil
		r.listed = nil
		return false
	}
	if r.undo != nil && time.Now().After(r.expires) {
		r.undo = nil
		return true
	}
	select {
	case r.checks = <-r.checking:
		r.checking = nil
		return true
	case res := <-r.pending:
		r.pending = nil
		r.message = ""
		owner, err := syncclient.OwnerForReview(a.db.root)
		if err != nil || r.owner != owner {
			r.server = nil
			r.listed = nil
			r.undo = nil
			r.message = chooseAgain.Error()
			return true
		}
		if res.err != nil {
			r.message = res.err.Error()
			return true
		}
		if res.q.Kind == "paths" {
			s := r.data.copy()
			listed := make(map[draftKey]string)
			for _, d := range res.reply.Drafts {
				id, _ := json.Marshal(d.DraftID)
				data := []byte(fmt.Sprintf(`{"draftID":%s,"path":%s}`, id, d.Path))
				inbox := "server:" + d.Agent
				s.receive(&a.l, data, inbox, "server", d.ID, d.AgentName)
				listed[draftKey{inbox, d.DraftID}] = d.ID
			}
			if len(res.reply.Drafts) > 0 {
				if err := s.save(a.db.root); err != nil {
					r.message = err.Error()
				} else {
					r.data = s
					r.listed = listed
				}
			}
		} else if res.q.Kind == "jackets" {
			r.server = nil
			for _, item := range res.reply.Drafts {
				d := jacketDraft{ReviewID: item.ID, Book: item.Digest, Status: item.Status, serverID: item.Book, agent: item.AgentName, title: item.Title, authors: item.Authors}
				if d.Book == "" {
					d.issue = &refusal{404, "not_in_scope", "/book", "Unknown library book"}
					d.title = fmt.Sprintf("Library book %d", item.Book)
				} else {
					d.art, d.issue = checkJacket(parseInput(item.Spec, "/spec", 16384), item.Digest)
				}
				r.server = append(r.server, d)
			}
		} else {
			a.notice = "Original cover restored on the library."
			if res.q.Undo != "" {
				a.notice = "Undone on the library."
				if n := len(res.reply.Untouched); n > 0 {
					a.notice += fmt.Sprintf(" Kept %d later changes.", n)
				}
			} else if id := res.reply.DecisionID; id != "" {
				a.notice = "Decision saved on the library."
				r.offer(func() error { return a.requestReview(syncclient.ReviewRequest{Undo: id}) })
			}
			if err := a.requestReview(syncclient.ReviewRequest{Kind: "jackets", Status: r.filter}); err != nil {
				r.message = err.Error()
			}
		}
		return true
	default:
		return false
	}
}
func (r *reviewState) offer(undo func() error) {
	r.expires = time.Now().Add(9 * time.Second)
	r.undo = undo
}

func (a *app) reviewAction(arg, value, extra string) error {
	r := &a.review
	if a.r != nil || a.screen != "Jackets" && a.screen != "Paths" {
		return chooseAgain
	}
	if arg == "" || arg == "refresh" {
		a.reviewClose()
		a.panel = ""
		r.server = nil
		r.listed = nil
		r.message = ""
		r.selected = ""
		r.node = -1
		data, err := takeDrafts(a.db.root, &a.l)
		if err != nil {
			r.data = reviewData{}
			return err
		}
		r.data = data
		owner, err := syncclient.OwnerForReview(a.db.root)
		if r.filter == "" || r.owner != owner {
			r.remote = err == nil
			r.filter = "pending"
			r.left = map[string]map[string]bool{}
		}
		r.owner = owner
		if a.screen == "Paths" {
			if err == nil {
				return a.requestReview(syncclient.ReviewRequest{Kind: "paths", Status: "pending"})
			}
			return nil
		}
		if r.remote {
			if err != nil {
				r.message = err.Error()
				return nil
			}
			return a.requestReview(syncclient.ReviewRequest{Kind: "jackets", Status: r.filter})
		}
		return nil
	}
	if r.data.Paths == nil {
		return chooseAgain
	}
	if r.owner != (syncclient.ReviewOwner{}) {
		if owner, err := syncclient.OwnerForReview(a.db.root); err != nil || owner != r.owner {
			a.reviewClose()
			a.panel = ""
			r.server = nil
			r.listed = nil
			r.owner = syncclient.ReviewOwner{}
			return chooseAgain
		}
	}
	if r.pending != nil {
		return errors.New("Wait for the library to finish.")
	}
	if arg == "undo" {
		if r.undo == nil || time.Now().After(r.expires) {
			return chooseAgain
		}
		undo := r.undo
		r.undo = nil
		return undo()
	}
	op, param, _ := strings.Cut(arg, " ")
	i, err := strconv.Atoi(param)
	if err != nil {
		i = -1
	}
	if a.screen == "Paths" {
		return a.pathAction(op, param, i)
	}
	switch op {
	case "library", "local", "pending", "accepted", "skipped":
		if op == "library" || op == "local" {
			r.remote = op == "library"
			r.undo = nil
		} else {
			r.filter = op
		}
		r.message = ""
		r.server = nil
		a.panel = ""
		if r.remote {
			if err := a.requestReview(syncclient.ReviewRequest{Kind: "jackets", Status: r.filter}); err != nil {
				r.message = err.Error()
			}
		}
		return nil
	case "preview":
		shown := a.jackets()
		if i < 0 || i >= len(shown) {
			return chooseAgain
		}
		r.preview = shown[i].ReviewID
		a.panel = "Jacket preview"
		return nil
	case "accept", "skip", "original", "acceptAll", "skipAll":
		return a.decideJackets(op)
	}
	return chooseAgain
}
func (a *app) jackets() []jacketDraft {
	r := &a.review
	if r.remote {
		return r.server
	}
	var shown []jacketDraft
	for i := len(r.data.Drafts) - 1; i >= 0; i-- {
		d := r.data.Drafts[i]
		if d.Status != r.filter && !(d.Status == "discarded" && r.filter == "skipped") {
			continue
		}
		d.title = "Book not on this device"
		if b := a.l.find(d.Book); b != nil {
			d.title = b.Title
			d.authors = []string{b.Author}
		}
		shown = append(shown, d)
	}
	return shown
}
func (a *app) decideJackets(op string) error {
	r := &a.review
	all := strings.HasSuffix(op, "All")
	accept := strings.HasPrefix(op, "accept")
	if all && a.panel != "" || !all && a.panel != "Jacket preview" {
		return chooseAgain
	}
	s := r.data.copy()
	q := syncclient.ReviewRequest{}
	changed := map[string]bool{}
	for _, d := range a.jackets() {
		if !all && r.preview != d.ReviewID {
			continue
		}
		if op == "original" {
			if d.Status != "accepted" {
				return chooseAgain
			}
			if r.remote {
				if d.serverID <= 0 {
					return chooseAgain
				}
				q.Original = d.serverID
			} else {
				if s.Jackets[d.Book] != d.ReviewID {
					return chooseAgain
				}
				delete(s.Jackets, d.Book)
			}
			changed[d.ReviewID] = true
			break
		}
		if d.Status != "pending" {
			return chooseAgain
		}
		if accept && d.art == nil {
			if all {
				continue
			}
			return errors.New("This drawing failed its local check.")
		}
		action := "skip"
		if accept {
			action = "accept"
		}
		changed[d.ReviewID] = true
		if r.remote {
			q.Choices = append(q.Choices, syncclient.JacketChoice{Draft: d.ReviewID, Action: action})
			continue
		}
		if accept {
			s.Jackets[d.Book] = d.ReviewID
		}
	}
	if len(changed) == 0 {
		return chooseAgain
	}
	if r.remote {
		if len(q.Choices) > 0 {
			q.DecisionID = uuid()
		}
		if err := a.requestReview(q); err != nil {
			return err
		}
		r.server = nil
		r.undo = nil
	} else {
		if op != "original" {
			for i, d := range s.Drafts {
				if changed[d.ReviewID] {
					s.Drafts[i].Status = "skipped"
					if accept {
						s.Drafts[i].Status = "accepted"
					}
				}
			}
		}
		if err := s.save(a.db.root); err != nil {
			return err
		}
		before := r.data
		r.data = s
		a.notice = fmt.Sprintf("Updated %d jacket drafts on this device.", len(changed))
		r.offer(func() error {
			restored := r.data.copy()
			kept := 0
			for i, d := range before.Drafts {
				if !changed[d.ReviewID] {
					continue
				}
				restored.Drafts[i].Status = d.Status
				if before.Jackets[d.Book] != s.Jackets[d.Book] {
					if r.data.Jackets[d.Book] != s.Jackets[d.Book] {
						kept++
						continue
					}
					if id := before.Jackets[d.Book]; id != "" {
						restored.Jackets[d.Book] = id
					} else {
						delete(restored.Jackets, d.Book)
					}
				}
			}
			if err := restored.save(a.db.root); err != nil {
				return err
			}
			r.data = restored
			a.notice = "Undone."
			if kept > 0 {
				a.notice += " Kept later jacket changes."
			}
			return nil
		})
	}
	a.panel = ""
	return nil
}

func (a *app) reviewCover(key string, out []byte) bool {
	r := &a.review
	if strings.HasPrefix(key, "original:") {
		return false
	}
	if r.data.Jackets == nil {
		data, err := loadReview(a.db.root)
		if err != nil {
			return false
		}
		r.data = data
	}
	if id, preview := strings.CutPrefix(key, "jacket:"); preview {
		for _, d := range a.jackets() {
			if d.ReviewID == id && d.art != nil {
				return d.art.paint(out, a.font, a.prefs().Theme, d.title, d.authors)
			}
		}
		return false
	}
	if id := r.data.Jackets[key]; id != "" {
		for _, d := range r.data.Drafts {
			if d.ReviewID == id && d.Book == key && d.Status == "accepted" && d.art != nil {
				if b := a.l.find(key); b != nil {
					return d.art.paint(out, a.font, a.prefs().Theme, b.Title, []string{b.Author})
				}
			}
		}
	}
	return false
}

func (a *app) reviewView(m object) rows {
	r := &a.review
	var controls rows
	if r.undo != nil && time.Now().Before(r.expires) && r.pending == nil {
		controls = append(controls, []string{"Undo", "Undo", "review undo"})
	}
	if a.screen == "Paths" {
		return a.pathView(m, controls)
	}
	var out rows
	shown := a.jackets()
	if a.panel == "Jacket preview" {
		for _, d := range shown {
			if d.ReviewID == r.preview {
				m["title"] = d.title
				m["original"] = "original:" + d.Book
				m["jacket"] = "jacket:" + d.ReviewID
				if d.Status == "pending" {
					actions := []string{"Accept"}
					if d.art != nil {
						actions = append(actions, "Accept", "review accept")
					}
					controls = append(controls, append(actions, "Skip", "review skip"))
				} else if d.Status == "accepted" && (r.remote || r.data.Jackets[d.Book] == d.ReviewID) {
					controls = append(controls, []string{"", "Use original cover", "review original"})
				}
				out = append(out, []string{d.source(), "", d.description(r)})
			}
		}
	} else {
		source := "On this device"
		if r.remote {
			source = "On the library"
		}
		filter := map[string]string{"pending": "Waiting", "accepted": "Accepted", "skipped": "Skipped"}[r.filter]
		controls = append(controls, []string{source, "On this device", "review local", "On the library", "review library", "Check for drafts", "review refresh"}, []string{filter, "Waiting", "review pending", "Accepted", "review accepted", "Skipped", "review skipped"})
		ready := 0
		for i, d := range shown {
			if d.art != nil {
				ready++
			}
			out = append(out, []string{d.title, fmt.Sprintf("review preview %d", i), d.source() + " · " + d.description(r)})
		}
		if r.filter == "pending" && len(shown) > 1 {
			buttons := []string{""}
			if ready > 0 {
				buttons = append(buttons, fmt.Sprintf("Accept all %d", ready), "review acceptAll")
			}
			controls = append(controls, append(buttons, "Skip all", "review skipAll"))
		}
		if r.message != "" {
			out = append(out, []string{r.message, "", ""})
		} else if len(shown) == 0 {
			out = append(out, []string{"No jackets here", "", "Agent drafts wait for your approval. The original stays with the book."})
		}
		if !r.remote {
			out = append(out, r.refusals()...)
		}
	}
	theme := a.prefs().Theme
	m["controls"] = append(controls, []string{theme, "Blood", "theme Blood", "Ink", "theme Ink", "Linen", "theme Linen"}, []string{theme, "Sage", "theme Sage", "Slate", "theme Slate", "Ember", "theme Ember", "Night", "theme Night"})
	return out
}
func (d jacketDraft) source() string {
	if d.serverID != 0 {
		return "Agent “" + d.agent + "”"
	}
	return localSource
}
func (d jacketDraft) description(r *reviewState) string {
	if d.issue != nil {
		return "Refused: " + d.issue.Error()
	}
	status := d.Status
	if !r.remote && status == "accepted" {
		status = "Replaced"
		if r.data.Jackets[d.Book] == d.ReviewID {
			status = "In use"
		}
	}
	return fmt.Sprintf("%s · %d shapes · checked on this device", status, d.art.count)
}
func (r *reviewState) refusals() rows {
	var out rows
	for i := len(r.data.Rejected) - 1; i >= 0 && len(out) < 8; i-- {
		x := r.data.Rejected[i]
		if strings.HasPrefix(x.Inbox, "server:") && r.listed[draftKey{x.Inbox, x.DraftID}] == "" {
			continue
		}
		out = append(out, []string{fmt.Sprintf("Refused · %d %s", x.Status, x.Code), "", clean(x.Error())})
	}
	return out
}
