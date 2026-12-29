package syncclient

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"reflect"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

var position = regexp.MustCompile(`^sanguine:1:(0|[1-9][0-9]{0,17}):(0|[1-9][0-9]{0,17}):([a-f0-9]{64})$`)

func text(v any) string { s, _ := v.(string); return s }

// Do not import (or infer a delete for) a Calibre bookmark, CFI or another
// reader's locator. Sanguine highlights always cover one nonempty span.
func validHighlight(p object) bool {
	loc, _ := p["locator"].(object)
	a, b := position.FindStringSubmatch(text(loc["start"])), position.FindStringSubmatch(text(loc["end"]))
	if loc["sanguine"] != float64(1) || a == nil || b == nil || a[1] != b[1] || a[3] != b[3] {
		return false
	}
	start, _ := strconv.ParseUint(a[2], 10, 64)
	end, _ := strconv.ParseUint(b[2], 10, 64)
	spine, _ := strconv.ParseFloat(a[1], 64)
	quote := text(p["quote"])
	return end > start && spine == p["spine"] && len(quote) > 0 && len(quote) <= 4096 && slices.Contains([]string{"yellow", "blue", "green", "red", "purple"}, text(p["color"]))
}

type entity struct {
	book                book
	record, mark, local object
}

func (s *snapshot) entities(state object) (map[string]*entity, int, error) {
	books := map[string]book{}
	for _, b := range s.Books {
		books[b.Digest] = b
	}
	byEdition := map[string]entity{}
	items := map[string]*entity{}
	marks, ok := state["highlights"].(object)
	if !ok {
		return nil, 0, errors.New("Cannot read saved highlights.")
	}
	missing := 0
	records, _ := state["books"].([]any)
	for _, item := range records {
		rec, _ := item.(object)
		b, linked := books[text(rec["digest"])]
		if !linked {
			if rec["serverID"] != nil {
				missing++
			}
			continue
		}
		e := entity{book: b, record: rec}
		byEdition[b.Edition] = e
		if p := text(rec["progress"]); p != "" {
			pct, _ := rec["percentage"].(float64)
			if pct < 0 || pct > 1 || len(p) > 4096 {
				return nil, 0, errors.New("Invalid local position.")
			}
			e.local = object{"progress": p, "percentage": pct}
		}
		items["progress:"+b.ProgressID] = &e
		list, ok := marks[b.Digest].([]any)
		if !ok && marks[b.Digest] != nil {
			return nil, 0, errors.New("Invalid saved highlight list.")
		}
		for _, m := range list {
			h, _ := m.(object)
			id := strings.ToLower(text(h["id"]))
			key := "annotation:" + id
			patch := object{}
			extra, _ := h["extra"].(object)
			maps.Copy(patch, extra)
			patch["quote"], patch["spine"], patch["color"] = h["quote"], h["spine"], h["color"]
			patch["locator"] = object{"sanguine": float64(1), "start": h["start"], "end": h["end"]}
			if !uuid.MatchString(id) || items[key] != nil || !validHighlight(patch) {
				return nil, 0, errors.New("Invalid local highlight. No changes sent.")
			}
			items[key] = &entity{b, rec, h, patch}
		}
	}
	// Include tombstones and highlights removed while offline. Without a
	// previous base, absence locally means a new download, never a delete.
	for _, index := range []map[string]head{s.Base, s.Heads} {
		for key, h := range index {
			if e := items[key]; e != nil && e.book.Edition != h.Edition {
				return nil, 0, badReply
			}
			if e, ok := byEdition[h.Edition]; ok && items[key] == nil && strings.HasPrefix(key, "annotation:") {
				items[key] = &e
			}
		}
	}
	// A newly created highlight can be removed before its first POST succeeds.
	// Reconcile that pending ID too, even though neither side has a head yet.
	for key, p := range s.Pending {
		if e, ok := byEdition[p.Edition]; ok && items[key] == nil && p.Kind == "annotation" {
			items[key] = &e
		}
	}
	return items, missing, nil
}

func (e *entity) adopt(state object, key string, p object) {
	kind, id, _ := strings.Cut(key, ":")
	if kind == "progress" {
		if p == nil {
			delete(e.record, "progress")
			delete(e.record, "percentage")
		} else {
			e.record["progress"], e.record["percentage"] = p["progress"], p["percentage"]
		}
		return
	}
	marks := state["highlights"].(object)
	list, _ := marks[e.book.Digest].([]any)
	if p == nil {
		marks[e.book.Digest] = slices.DeleteFunc(list, func(m any) bool { return strings.EqualFold(text(m.(object)["id"]), id) })
		return
	}
	now := time.Now().UTC().Format(time.RFC3339)
	h := e.mark
	if h == nil {
		h = object{"id": id, "created": now}
		marks[e.book.Digest] = append(list, h)
	}
	loc := p["locator"].(object)
	h["start"], h["end"], h["updated"] = loc["start"], loc["end"], now
	extra := maps.Clone(p)
	delete(extra, "locator")
	for _, k := range []string{"quote", "spine", "color"} {
		h[k] = p[k]
		delete(extra, k)
	}
	h["extra"] = extra
}

func vote(local object, remote head) string {
	b, _ := json.Marshal([]any{local, remote})
	return fmt.Sprintf("%x", sha256.Sum256(b))
}

func (s *snapshot) merge(state object, req map[string]string) error {
	items, _, err := s.entities(state)
	if err != nil {
		return err
	}
	if req["op"] == "resolve" && items[req["id"]] == nil {
		return errors.New("This book is unavailable. Refresh the library.")
	}
	for key, e := range items {
		// Only sync has pulled the receipt log. An unrelated offline choice
		// or download must not retire an operation whose reply was lost.
		if req["op"] == "resolve" && req["id"] != key {
			continue
		}
		if req["op"] == "download" && (req["id"] != strconv.FormatInt(e.book.ID, 10) || s.Pending[key].ID != "") {
			continue
		}
		e.record["serverID"] = e.book.ID
		kind, id, _ := strings.Cut(key, ":")
		base, remote := s.Base[key], s.Heads[key]
		if kind == "annotation" && remote.Patch != nil && !validHighlight(remote.Patch) {
			if e.local != nil || base.Revision != 0 {
				return errors.New("A highlight has an unsupported locator. Both versions were kept.")
			}
			continue
		}
		p := s.Pending[key]
		delete(s.Pending, key)
		localChanged := !reflect.DeepEqual(e.local, base.Patch)
		remoteChanged := !reflect.DeepEqual(remote.Patch, base.Patch)
		same := reflect.DeepEqual(e.local, remote.Patch)
		openBook := kind == "progress" && req["open"] == e.book.Digest
		// A replay can reuse or overtake the old revision numbers. A real
		// tombstone still applies to a clean copy; absence is not a deletion.
		deleted := remote.Revision > 0 && remote.Patch == nil
		rollback := base.Revision > 0 && remoteChanged && !deleted && (base.Generation != remote.Generation || remote.Revision < base.Revision)
		if req["op"] == "resolve" {
			if req["extra"] != vote(e.local, remote) {
				return errors.New("This choice changed. Check the latest versions first.")
			}
			localChanged = req["value"] == "local"
		} else if !same && (s.Conflicts[key] || rollback || openBook && remoteChanged || localChanged && (remoteChanged || deleted)) {
			s.Conflicts[key] = true
			continue
		}
		delete(s.Conflicts, key)
		if remote.Revision == 0 {
			delete(s.Base, key)
		} else {
			s.Base[key] = remote
		}
		if same {
			continue
		}
		if !localChanged {
			e.adopt(state, key, remote.Patch)
			continue
		}
		if kind == "progress" && e.local == nil {
			// Keeping an open first page before the first turn is not a
			// server delete. The next turn will use the chosen base.
			continue
		}
		if deleted {
			// The server never resurrects a deleted annotation ID. An explicit
			// local choice creates a new highlight with the same content.
			id = newID()
			e.mark["id"] = id
			key = "annotation:" + id
			remote = head{}
		}
		if p.ID == "" || p.Device != s.DeviceID || p.Edition != e.book.Edition || p.Revision != remote.Revision || !reflect.DeepEqual(p.Patch, e.local) {
			action := "upsert"
			if e.local == nil {
				action = "delete"
			}
			p = operation{newID(), s.DeviceID, id, remote.Revision, kind, action, e.book.Edition, e.local}
		}
		s.Pending[key] = p
	}
	return nil
}

func describe(p object) string {
	if p == nil {
		return "Absent"
	}
	if progress := text(p["progress"]); progress != "" {
		pct, _ := p["percentage"].(float64)
		return fmt.Sprintf("%.1f%% · %s", pct*100, clean(progress))
	}
	return clean(text(p["color"]) + " · " + text(p["quote"]) + " · " + text(p["note"]))
}

func (s *snapshot) rows(state object, req map[string]string, message string) (object, error) {
	items, missing, err := s.entities(state)
	if err != nil {
		return nil, err
	}
	if missing > 0 {
		message += fmt.Sprintf(" Books missing from the server: %d. Their reading data stays local.", missing)
	}
	var rows []object
	for _, key := range slices.Sorted(maps.Keys(s.Conflicts)) {
		e := items[key]
		if e == nil {
			continue
		}
		h := s.Heads[key]
		for _, side := range []string{"local", "server"} {
			p := e.local
			if side == "server" {
				p = h.Patch
			}
			detail := describe(p)
			if p == nil && strings.HasPrefix(key, "progress:") {
				detail = "Start of book"
			}
			r := row("Keep "+side+" · "+e.book.Title, detail, "resolve", key)
			r["value"], r["extra"] = side, vote(e.local, h)
			rows = append(rows, r)
		}
	}
	if n := len(s.Conflicts); n > 0 {
		message += fmt.Sprintf(" %d choices waiting.", n)
	}
	waiting := len(s.Pending)
	for key, e := range items {
		if e.local == nil && strings.HasPrefix(key, "progress:") {
			continue
		}
		if !s.Conflicts[key] && s.Pending[key].ID == "" && !reflect.DeepEqual(e.local, s.Base[key].Patch) {
			waiting++
		}
	}
	if waiting > 0 {
		message += fmt.Sprintf(" %d changes waiting.", waiting)
	}
	var filter []int64
	for _, v := range s.Collections {
		id := strconv.FormatInt(v.ID, 10)
		if req["id"] != "" {
			if req["id"] == id {
				filter = v.Books
				message = clean(v.Name)
			}
			continue
		}
		r := row(clean(v.Name), fmt.Sprintf("%d books", len(v.Books)), "status", id)
		if req["digest"] != "" {
			for _, b := range s.Books {
				if b.Digest != req["digest"] {
					continue
				}
				r["digest"], r["action"], r["detail"] = b.Digest, "addBook", "Add book"
				if slices.Contains(v.Books, b.ID) {
					r["action"], r["detail"] = "removeBook", "Remove book"
				}
			}
		}
		rows = append(rows, r)
	}
	for _, b := range s.Books {
		if req["id"] != "" && !slices.Contains(filter, b.ID) {
			continue
		}
		r := row(b.Title, strings.Join(b.Authors, ", "), "download", strconv.FormatInt(b.ID, 10))
		r["digest"] = b.Digest
		if items["progress:"+b.ProgressID] != nil {
			r["detail"] = "Downloaded · " + text(r["detail"])
			r["action"] = ""
		}
		rows = append(rows, r)
	}
	return reply(message, rows...), nil
}
