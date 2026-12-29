package syncclient

import (
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"net/url"
	"reflect"
	"slices"
	"strconv"
	"strings"
)

// Heads includes books not yet downloaded. Base records what each local copy
// last saw. The local books and highlights are the unsent queue: there
// is no second local save that can fail and leave a stale queued position.
type snapshot struct {
	LibraryID, Generation, Cursor, DeviceID, LegacyID string
	Books                                             []book
	Collections                                       []collection
	Heads, Base                                       map[string]head
	Pending                                           map[string]operation
	Conflicts                                         map[string]bool
}

type head struct {
	Generation string
	Edition    string
	Revision   int64
	Patch      object // nil only for an explicit tombstone or missing head
}

type operation struct {
	ID       string `json:"operationID"`
	Device   string `json:"deviceID"`
	Entity   string `json:"entityID"`
	Revision int64  `json:"baseRevision"`
	Kind     string `json:"kind"`
	Action   string `json:"action"`
	Edition  string `json:"edition"`
	Patch    object `json:"patch,omitempty"`
}

type change struct {
	Revision                                             int64
	Kind, EntityID, Edition, Device, OperationID, Status string
	ConflictOnly, Deleted                                bool
	Data                                                 object
}

func (s *snapshot) apply(v change) error {
	if v.Kind != "progress" && v.Kind != "annotation" {
		return nil
	}
	if !uuid.MatchString(v.EntityID) || v.Edition == "" || v.Data == nil {
		return badReply
	}
	key := v.Kind + ":" + strings.ToLower(v.EntityID)
	p, waiting := s.Pending[key]
	mine := waiting && p.ID == v.OperationID && p.Device == v.Device && p.Edition == v.Edition
	if v.ConflictOnly || v.Status == "needsReview" {
		if mine {
			s.Conflicts[key] = true
			delete(s.Pending, key)
		}
		return nil
	}
	h := head{s.Generation, v.Edition, v.Revision, v.Data}
	if v.Kind == "progress" {
		chosen, _ := v.Data["chosen"].(object)
		place, _ := chosen["progress"].(string)
		pct, ok := chosen["percentage"].(float64)
		if v.Deleted || !ok || pct < 0 || pct > 1 || place == "" || len(place) > 4096 {
			return badReply
		}
		h.Patch = object{"progress": place, "percentage": pct}
	} else {
		if h.Patch["color"] == nil {
			h.Patch["color"] = "yellow"
		}
		if v.Deleted {
			// A tombstone carries the version the other reader deleted.
			// After restore that reader may never have seen our last edit.
			base := s.Base[key]
			if base.Generation != s.Generation && base.Patch != nil && !reflect.DeepEqual(base.Patch, h.Patch) {
				s.Conflicts[key] = true
			}
			h.Patch = nil
		}
	}
	s.Heads[key] = h
	if mine {
		// Compare the local copy against what we sent, not a server merge
		// that can include extra fields (for example, a peer's note).
		h.Patch = p.Patch
		s.Base[key] = h
		delete(s.Pending, key)
	}
	return nil
}

func (c *connection) pull(s *snapshot) error {
	after := s.Cursor
	var last int64
	if after != "" {
		gen, n, _ := strings.Cut(after, ":")
		var err error
		last, err = strconv.ParseInt(n, 10, 64)
		if err != nil || last < 0 || gen != s.Generation || !uuid.MatchString(s.LibraryID) {
			return badReply
		}
	}
	for pages := 0; pages < 10000; pages++ {
		path := "/v1/changes?limit=100"
		if after != "" {
			path += "&after=" + url.QueryEscape(after)
		}
		var page struct {
			LibraryID, Cursor string
			More              *bool
			Items             []change
		}
		_, err := c.call("GET", path, nil, &page)
		if f, ok := err.(failure); ok && f.status == 410 && pages == 0 && after != "" {
			// Rebuild off disk. Do not synthesize deletions for missing items.
			after, last = "", 0
			s.Heads = map[string]head{}
			continue
		}
		if err != nil {
			return err
		}
		gen, n, _ := strings.Cut(page.Cursor, ":")
		if !uuid.MatchString(gen) || !uuid.MatchString(page.LibraryID) || page.More == nil || page.Items == nil || *page.More && len(page.Items) == 0 {
			return badReply
		}
		if s.LibraryID != "" && s.LibraryID != page.LibraryID || after != "" && gen != s.Generation {
			return errors.New("A different library answered. Reading changes remain local.")
		}
		s.LibraryID, s.Generation = page.LibraryID, gen
		for _, v := range page.Items {
			if v.Revision != last+1 || v.Kind == "" {
				return badReply
			}
			last = v.Revision
			if err = s.apply(v); err != nil {
				return err
			}
		}
		if strconv.FormatInt(last, 10) != n {
			return badReply
		}
		s.Cursor = page.Cursor
		if !*page.More {
			return nil
		}
		after = page.Cursor
	}
	return errors.New("The change log is too large to sync in one pass.")
}

func (c *connection) library(root string, d device, req map[string]string, state object, save func() error) (object, error) {
	s := snapshot{Heads: map[string]head{}, Base: map[string]head{}, Pending: map[string]operation{}, Conflicts: map[string]bool{}}
	if raw := state["sync"]; raw != nil {
		data, err := json.Marshal(raw)
		if err != nil || json.Unmarshal(data, &s) != nil || s.Heads == nil || s.Base == nil || s.Conflicts == nil || s.Pending == nil {
			return nil, errors.New("Cannot read the saved sync state.")
		}
	}
	checkpoint := func() error {
		data, err := json.Marshal(s)
		if err != nil {
			return err
		}
		var next object
		if err = json.Unmarshal(data, &next); err != nil {
			return err
		}
		state["sync"] = next
		return save()
	}
	if d.DeviceID == "" {
		if s.LegacyID == "" {
			s.LegacyID = "desktop-" + newID()
		}
		d.DeviceID = s.LegacyID
	}
	op := req["op"]
	canSync := slices.Contains(d.Scopes, "sync")
	if op == "status" {
		if d.DeviceID != s.DeviceID {
			return reply(d.Name+" · "+d.Role, row("Refresh library", c.base, "sync", "")), nil
		}
		return s.rows(state, req, d.Name+" · "+d.Role)
	}
	if op != "sync" && s.DeviceID != d.DeviceID {
		return nil, errors.New("Refresh the library with this device first.")
	}
	message := "Library refreshed."
	switch op {
	case "sync":
		if canSync {
			if err := c.pull(&s); err != nil {
				return nil, err
			}
		} else {
			message = "Books only. Positions and highlights stay local."
		}
		if err := c.catalog(&s, d.Role == "owner"); err != nil {
			return nil, err
		}
		s.DeviceID = d.DeviceID
	case "download":
		i := slices.IndexFunc(s.Books, func(b book) bool {
			return strconv.FormatInt(b.ID, 10) == req["id"] && (req["digest"] == "" || req["digest"] == b.Digest)
		})
		if i < 0 {
			return nil, errors.New("Refresh the book list first.")
		}
		if err := c.download(root, s.Books[i], state); err != nil {
			return nil, err
		}
		message = "Book verified and downloaded."
	case "resolve":
		if !canSync || !s.Conflicts[req["id"]] || (req["value"] != "local" && req["value"] != "server") {
			return nil, errors.New("Select a current conflict and which version to keep.")
		}
		message = "Choice saved. Sync to send local changes."
	default:
		if d.Role != "owner" || !uuid.MatchString(s.Generation) {
			return nil, failure{403, "local_only"}
		}
		if err := c.editCollection(&s, req); err != nil {
			return nil, err
		}
		if err := checkpoint(); err != nil {
			return nil, err
		}
		return s.rows(state, nil, "Collection saved.")
	}
	if canSync {
		if err := s.merge(state, req); err != nil {
			return nil, err
		}
	}
	if err := checkpoint(); err != nil {
		return nil, err
	}
	if op == "sync" && canSync && len(s.Pending) > 0 {
		// Every body is durable before its first POST. The change log is
		// also the receipt journal if the server committed and then hung.
		sent := map[string]string{}
		for _, key := range slices.Sorted(maps.Keys(s.Pending)) {
			p := s.Pending[key]
			if !slices.ContainsFunc(s.Books, func(b book) bool { return b.Edition == p.Edition }) {
				continue
			}
			if p.Device != d.DeviceID || s.Conflicts[key] {
				continue
			}
			var receipt change
			_, err := c.call("POST", "/v1/libraries/"+s.Generation+"/operations", p, &receipt)
			if err != nil {
				return nil, err
			}
			if receipt.OperationID != p.ID || receipt.Revision <= 0 || receipt.Device != p.Device || receipt.EntityID != p.Entity || receipt.Kind != p.Kind {
				return nil, badReply
			}
			sent[key] = p.ID
		}
		if err := c.pull(&s); err != nil {
			return nil, err
		}
		if err := s.merge(state, req); err != nil {
			return nil, err
		}
		if err := checkpoint(); err != nil {
			return nil, err
		}
		for key, id := range sent {
			if s.Pending[key].ID == id {
				return nil, fmt.Errorf("The library has not confirmed %d changes. Sync again.", len(s.Pending))
			}
		}
	}
	return s.rows(state, nil, message)
}
