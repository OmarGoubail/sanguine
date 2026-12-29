package syncclient

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
)

func TestPrivatePairing(t *testing.T) {
	r := newReader(t)
	for _, addr := range []string{"http://127.example.org", "http://127.0.0.256", "http://user@localhost", "http://[::ffff:127.0.0.1]", "http://localhost.evil", "sanguine://setup?v=1", "http://100.64.0.1"} {
		if _, _, err := address(addr); err == nil {
			t.Fatalf("accepted %q", addr)
		}
	}
	for _, addr := range []string{"http://127.17.0.1", "http://[::1]:8000", "http://localhost"} {
		if _, _, err := address(addr); err != nil {
			t.Fatal(addr, err)
		}
	}
	var calls atomic.Int32
	var base, pin string
	id := newID()
	secret := "sgd_" + id + "_" + strings.Repeat("a", 64)
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) {
		calls.Add(1)
		switch q.URL.Path {
		case "/oauth/device_authorization":
			fmt.Fprint(w, `{"device_code":"private-code","user_code":"BCDF-GHJK","expires_in":600,"interval":5}`)
		case "/oauth/token":
			json.NewEncoder(w).Encode(object{"access_token": secret, "sanguine": object{"device_id": id, "name": "Travel", "role": "reader", "scopes": []string{"books", "sync"}, "library": object{"origins": []string{base}, "pin": pin}}})
		case "/v1/changes":
			if q.Header.Get("Authorization") != "Bearer "+secret {
				t.Error("missing bound credential")
			}
			http.Redirect(w, q, "/leak", 307)
		case "/oauth/revoke":
			if q.Header.Get("Authorization") != "" {
				t.Error("unexpected revoke header")
			}
		default:
			t.Error("unexpected endpoint or redirect")
		}
	}))
	defer srv.Close()
	base, pin = srv.URL, fingerprint(srv.Certificate().RawSubjectPublicKeyInfo)
	r.legacy(base)
	link := "sanguine://library?v=1&o=" + url.QueryEscape(base) + "&pin="
	if _, err := r.run("pair", "value", link+fingerprint([]byte("other key"))); !errors.Is(err, keyChanged) || calls.Load() != 0 {
		t.Fatal("bad pin reached server")
	}
	confirm := r.must("pair", "value", base)["rows"].([]object)[0]
	if confirm["action"] != "trust" || confirm["id"] != pin || calls.Load() != 0 {
		t.Fatal("implicit self-signed trust")
	}
	r.must("trust", "id", pin)
	r.must("cancelPair")
	start := r.must("pair", "value", link+pin)
	paired := r.must("poll")
	devicePath := filepath.Join(r.root, "blood-access", "device.json")
	if info, err := os.Stat(devicePath); err != nil || info.Mode().Perm() != 0600 {
		t.Fatal("access file not private")
	}
	visible, _ := json.Marshal([]object{start, paired, r.state, r.must("status")})
	if bytes.Contains(visible, []byte(secret)) || bytes.Contains(visible, []byte("private-code")) {
		t.Fatal("credential in UI or state")
	}
	if _, err := r.run("sync"); err == nil || calls.Load() != 4 {
		t.Fatal("followed redirect")
	}
	if err := os.Chmod(devicePath, 0644); err != nil {
		t.Fatal(err)
	}
	if _, err := r.run("sync"); err == nil || calls.Load() != 4 {
		t.Fatal("read insecure credential or fell back to legacy")
	}
	if err := os.Chmod(devicePath, 0600); err != nil {
		t.Fatal(err)
	}
	r.must("disconnect")
	if _, err := r.run("sync"); err == nil || calls.Load() != 5 {
		t.Fatal("legacy credential revived after disconnect")
	}
}

func TestApprovalRequiresConfirmation(t *testing.T) {
	owner := newReader(t)
	id := newID()
	var decisions atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) {
		switch q.URL.Path {
		case "/v1/pairings":
			json.NewEncoder(w).Encode(object{"id": id, "name": "Phone", "user_code": "BCDF-GHJK", "via": "public"})
		case "/v1/pairings/" + id + "/approve":
			var body struct {
				Held   bool
				Scopes []string
			}
			if json.NewDecoder(q.Body).Decode(&body) != nil || !body.Held || strings.Join(body.Scopes, ",") != "books,sync" {
				t.Error("unexpected approval")
			}
			decisions.Add(1)
		default:
			t.Error("unexpected endpoint")
		}
	}))
	defer srv.Close()
	owner.legacy(srv.URL)
	for _, args := range [][]string{{"id", id}, {"held", "true"}, {"id", newID(), "held", "true"}} {
		if _, err := owner.run("approve", append(args, "value", "bcdf-ghjk")...); err == nil {
			t.Fatal("approved a public device without confirming this request")
		}
	}
	owner.must("approve", "value", "bcdf-ghjk", "id", id, "held", "true")
	if decisions.Load() != 1 {
		t.Fatal("wrong decision count")
	}
}

// The fake hub can drop a reply on either side of the commit. Each invocation
// round-trips the worker snapshot through JSON, like a fresh process.
func TestSaveAndRetry(t *testing.T) {
	r := newReader(t)
	gen, lib, pid := newID(), newID(), newID()
	d := fmt.Sprintf("%x", sha256.Sum256([]byte("good")))
	b := book{ID: 1, UUID: newID(), Title: "Test", Digest: d, ProgressID: pid, Size: 4}
	b.Edition = "sanguine:" + b.UUID + ":EPUB:" + d
	var attempts atomic.Int32
	var missing atomic.Bool
	var log []change
	var retry []byte
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) {
		out := json.NewEncoder(w)
		switch q.URL.Path {
		case "/v1/books":
			if missing.Load() {
				out.Encode(object{"total": 0, "offset": 0, "items": []book{}})
				return
			}
			out.Encode(object{"total": 1, "offset": 0, "items": []book{b}})
		case "/v1/books/1/epub":
			fmt.Fprint(w, "evil")
		case "/v1/collections":
			w.Header().Set("X-Sanguine-Collection-Generation", gen)
			fmt.Fprint(w, "[]")
		case "/v1/changes":
			_, n, _ := strings.Cut(q.URL.Query().Get("after"), ":")
			after, _ := strconv.Atoi(n)
			out.Encode(object{"libraryID": lib, "cursor": fmt.Sprintf("%s:%d", gen, len(log)), "more": false, "items": append([]change{}, log[after:]...)})
		case "/v1/libraries/" + gen + "/operations":
			data, _ := io.ReadAll(q.Body)
			var p operation
			if json.Unmarshal(data, &p) != nil {
				t.Error("bad operation")
			}
			n := attempts.Add(1)
			switch n {
			case 1:
				retry = data
				w.WriteHeader(503)
				return
			case 2:
				if !bytes.Equal(data, retry) {
					t.Error("retry changed bytes")
				}
			case 3:
				if p.Patch["progress"] != point(303) || p.Revision != 1 {
					t.Error("stale place replayed after lost reply")
				}
			case 4:
				w.WriteHeader(503)
				return
			case 5:
				if p.Patch["progress"] != point(404) || p.Revision != 2 {
					t.Error("unexpected operation before intervening turn")
				}
			case 6:
				if p.Patch["progress"] != point(505) || p.Revision != 3 {
					t.Error("late receipt overwrote intervening turn")
				}
			default:
				t.Error("sent a superseded change")
			}
			v := change{Revision: int64(len(log) + 1), Kind: p.Kind, Device: p.Device, OperationID: p.ID, EntityID: p.Entity, Edition: p.Edition, Data: object{"chosen": p.Patch}}
			log = append(log, v)
			if n == 2 {
				w.WriteHeader(503)
				return
			}
			out.Encode(v)
		default:
			t.Error("unexpected request")
			w.WriteHeader(404)
		}
	}))
	defer srv.Close()
	r.legacy(srv.URL)
	r.must("sync")
	if _, err := r.run("download", "id", "1"); err == nil || len(r.state["books"].([]any)) != 0 {
		t.Fatal("corrupt download admitted")
	}
	r.state["books"] = []any{object{"digest": d}}
	r.move(101)
	fail := errors.New("snapshot refused")
	_, err := Run(r.root, map[string]string{"op": "sync"}, copyState(t, r.state), func() error { return fail })
	if !errors.Is(err, fail) || attempts.Load() != 0 {
		t.Fatal("write before durable checkpoint")
	}
	r.move(202)
	for i := 0; i < 2; i++ {
		if _, err := r.run("sync"); err == nil {
			t.Fatal("ignored failed request")
		}
	}
	r.move(303)
	r.must("sync")
	if attempts.Load() != 3 || r.book()["progress"] != point(303) {
		t.Fatal("later turn lost")
	}
	r.setMarks(highlight("red"))
	if _, err := r.run("sync"); err == nil {
		t.Fatal("expected failed creation")
	}
	r.setMarks()
	r.must("sync")
	if attempts.Load() != 4 {
		t.Fatal("sent canceled highlight")
	}
	// A local turn commits between the outbox checkpoint and the receipt.
	// Reject that worker's stale snapshot, then restart on the durable one.
	r.move(404)
	worker := copyState(t, r.state)
	first := true
	_, err = Run(r.root, map[string]string{"op": "sync"}, worker, func() error {
		if !first {
			return fail
		}
		first = false
		r.state = copyState(t, worker)
		r.move(505)
		return nil
	})
	if !errors.Is(err, fail) || attempts.Load() != 5 {
		t.Fatal("failed to reject late receipt")
	}
	r.must("sync")
	if r.book()["progress"] != point(505) || attempts.Load() != 6 {
		t.Fatal("later turn lost after restart")
	}
	missing.Store(true)
	r.move(606)
	r.setMarks(highlight("green"))
	for _, op := range []string{"sync", "status"} {
		msg := text(r.must(op)["message"])
		if !strings.Contains(msg, "missing from the server") || r.book()["progress"] != point(606) || len(r.marks()) != 1 || attempts.Load() != 6 {
			t.Fatalf("missing book or its local edits went unnoticed: %s", msg)
		}
	}
}
