package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"syscall"
)

const localSource = "Local file, unverified"

var inboxName = regexp.MustCompile(`^[A-Za-z0-9_.:-]{1,40}$`)

type jacketDraft struct {
	ReviewID, Inbox, DraftID, Book, Spec, Body, Status string
	art                                                *jacketArt
	issue                                              *refusal
	serverID                                           int64
	agent, title                                       string
	authors                                            []string
}
type rejection struct {
	refusal
	Inbox, File, DraftID string
}
type reviewData struct {
	Drafts    []jacketDraft
	Jackets   map[string]string
	Proposals []pathDraft
	Paths     map[string]pathFile
	Rejected  []rejection
}

func (s reviewData) copy() reviewData {
	s.Drafts = slices.Clone(s.Drafts)
	s.Jackets = maps.Clone(s.Jackets)
	s.Proposals = slices.Clone(s.Proposals)
	s.Paths = maps.Clone(s.Paths)
	s.Rejected = slices.Clone(s.Rejected)
	return s
}
func (s *reviewData) reject(e *refusal, inbox, file, id string) {
	if file == "server" && slices.ContainsFunc(s.Rejected, func(r rejection) bool { return r.Inbox == inbox && r.DraftID == id }) {
		return
	}
	s.Rejected = append(s.Rejected, rejection{*e, inbox, file, id})
	if len(s.Rejected) > 200 {
		s.Rejected = s.Rejected[len(s.Rejected)-200:]
	}
}

// Copy Swift state only on first use. The replacement writes a single snapshot
// so a decision and the revision it created can never be committed separately.
func loadReview(root string) (reviewData, error) {
	s := reviewData{Jackets: map[string]string{}, Paths: map[string]pathFile{}}
	data, err := os.ReadFile(filepath.Join(root, "blood-review.json"))
	if os.IsNotExist(err) {
		if err = readOptional(filepath.Join(root, "agent", "jackets.json"), &s); err != nil {
			return s, err
		}
		entries, err := os.ReadDir(filepath.Join(root, "paths"))
		if err != nil && !os.IsNotExist(err) {
			return s, err
		}
		for _, entry := range entries {
			if entry.Type().IsRegular() && filepath.Ext(entry.Name()) == ".json" {
				var p pathFile
				if err := readOptional(filepath.Join(root, "paths", entry.Name()), &p); err != nil {
					return s, err
				}
				if p.ID != "" {
					s.Paths[p.ID] = p
				}
			}
		}
		var drafts struct {
			Drafts []struct {
				pathDraft
				Steps []struct {
					pathNode
					Label, Quote string
					Place, End   *pathPlace
				}
			}
			Rejected []rejection
		}
		if err := readOptional(filepath.Join(root, "agent", "paths.json"), &drafts); err != nil {
			return s, err
		}
		for _, old := range drafts.Drafts {
			d := old.pathDraft
			for _, step := range old.Steps {
				n := step.pathNode
				n.Title = step.Label
				n.StartQuote = step.Quote
				if n.Candidate != nil {
					n.Title = n.Candidate.Title
				}
				if step.Place != nil {
					n.Contents = append(n.Contents, *step.Place)
				}
				if step.End != nil {
					n.Contents = append(n.Contents, *step.End)
				}
				d.Steps = append(d.Steps, n)
			}
			s.Proposals = append(s.Proposals, d)
		}
		s.Rejected = append(s.Rejected, drafts.Rejected...)
	} else if err != nil {
		return s, err
	} else if err = json.Unmarshal(data, &s); err != nil {
		return s, err
	}
	if s.Jackets == nil || s.Paths == nil {
		return s, errors.New("Cannot read review state")
	}
	for i := range s.Drafts {
		d := &s.Drafts[i]
		d.art, d.issue = checkJacket(parseInput([]byte(d.Spec), "/spec", 16384), d.Book)
	}
	return s, nil
}
func (s reviewData) save(root string) error {
	f, err := os.CreateTemp(root, ".review-")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	err = json.NewEncoder(f).Encode(s)
	if err == nil {
		err = f.Sync()
	}
	if e := f.Close(); err == nil {
		err = e
	}
	if err != nil {
		return err
	}
	return os.Rename(f.Name(), filepath.Join(root, "blood-review.json"))
}

func (s *reviewData) receive(l *library, data []byte, inbox, file, reviewID, agent string) {
	v := parseInput(data, "", 65536)
	id := v.get("draftID").str()
	path := v.has("path")
	defer func() {
		if e := *v.problem; e != nil {
			s.reject(e, inbox, file, id)
		}
	}()
	if *v.problem != nil {
		return
	}
	if path {
		v.schema("draftID path", "")
	} else {
		if len(data) > 16384 {
			v.reject("too_large", "is larger than 16 KiB")
		}
		v.schema("draftID book spec", "")
	}
	if !draftIDPattern.MatchString(id) {
		v.get("draftID").reject("invalid_draft_id", "must be a lowercase UUID")
	}
	if *v.problem != nil {
		return
	}
	body := v.canonical()
	if *v.problem != nil {
		return
	}
	replay := func(prev string) {
		if prev != body {
			v.get("draftID").reject("draft_id_reused", "was used for another draft")
		}
	}
	if path {
		for _, old := range s.Proposals {
			if old.Inbox == inbox && old.DraftID == id {
				replay(old.Body)
				return
			}
			if old.ReviewID == reviewID {
				v.reject("review_id_reused", "duplicate review ID")
				return
			}
		}
		d := v.get("path").pathDraft(l, s.Paths)
		if *v.problem != nil {
			return
		}
		d.Inbox, d.DraftID, d.Body, d.ReviewID, d.ServerAgent = inbox, id, body, reviewID, agent
		s.Proposals = append(s.Proposals, d)
		return
	}
	for _, old := range s.Drafts {
		if old.Inbox == inbox && old.DraftID == id {
			replay(old.Body)
			return
		}
	}
	key := v.get("book").str()
	b := l.find(key)
	if b == nil {
		for i := range l.Books {
			if l.Books[i].ServerID > 0 && strconv.FormatInt(l.Books[i].ServerID, 10) == key {
				b = &l.Books[i]
				break
			}
		}
	}
	if b == nil {
		v.get("book").reject("not_in_scope", "is not in scope")
		return
	}
	spec := v.get("spec")
	art, issue := checkJacket(spec, b.Digest)
	if issue != nil {
		return
	}
	s.Drafts = append(s.Drafts, jacketDraft{ReviewID: reviewID, Inbox: inbox, DraftID: id, Book: b.Digest, Spec: spec.canonical(), Body: body, Status: "pending", art: art})
}

func takeDrafts(root string, l *library) (reviewData, error) {
	s, err := loadReview(root)
	if err != nil {
		return s, err
	}
	dir := root
	for _, part := range []string{"agent", "inbox"} {
		dir = filepath.Join(dir, part)
		if err = os.Mkdir(dir, 0700); err != nil && !os.IsExist(err) {
			return s, err
		}
		if info, e := os.Lstat(dir); e != nil || !info.IsDir() {
			return s, errors.New("Invalid draft inbox")
		}
	}
	folders, err := os.ReadDir(dir)
	if err != nil {
		return s, err
	}
	var taken []string
	for _, folder := range folders {
		if !folder.IsDir() {
			continue
		}
		name := folder.Name()
		base := filepath.Join(dir, name)
		files, e := os.ReadDir(base)
		if e != nil {
			return s, e
		}
		for _, file := range files {
			if file.IsDir() || !strings.HasSuffix(file.Name(), ".json") {
				continue
			}
			p := filepath.Join(base, file.Name())
			taken = append(taken, p)
			if !inboxName.MatchString(name) || strings.HasPrefix(name, "server:") {
				s.reject(&refusal{400, "bad_folder", "/", "Unusable inbox folder"}, "-", file.Name(), "")
				continue
			}
			info, e := file.Info()
			if e != nil {
				return s, e
			}
			if !info.Mode().IsRegular() || info.Size() > 65536 {
				s.reject(&refusal{413, "too_large", "/", "Not a plain file or larger than 64 KiB"}, name, file.Name(), "")
				continue
			}
			f, e := os.OpenFile(p, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
			if e != nil {
				return s, e
			}
			data, e := io.ReadAll(io.LimitReader(f, 65537))
			f.Close()
			if e != nil {
				return s, e
			}
			s.receive(l, data, name, file.Name(), uuid(), "")
		}
	}
	if len(taken) > 0 {
		if err = s.save(root); err != nil {
			return s, err
		}
		for _, p := range taken {
			if err = os.Remove(p); err != nil {
				return s, fmt.Errorf("Cannot remove processed draft: %w", err)
			}
		}
	}
	return s, nil
}
