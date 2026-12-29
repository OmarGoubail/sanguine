package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestReviewOwnerOnly(t *testing.T) {
	a := openFixture(t)
	defer a.reviewClose()
	device, agent, valid, bad, clientID, pathID := uuid(), uuid(), uuid(), uuid(), uuid(), uuid()
	token := "sgd_" + device + "_test"
	spec := jacketCases(t)[0].Body
	ed := parseInput([]byte(spec), "", 16384).get("edition").str()
	var calls, writes atomic.Int32
	decision := make(chan string, 1)
	var delay atomic.Bool
	started, release := make(chan struct{}), make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		calls.Add(1)
		if req.Header.Get("Authorization") != "Bearer "+token {
			t.Error("unbound request")
		}
		if req.Method != "GET" {
			writes.Add(1)
		}
		switch req.URL.Path {
		case "/v1/books":
			fmt.Fprintf(w, `{"offset":0,"total":1,"items":[{"id":8,"digest":%q,"title":"Sea"}]}`, ed)
		case "/v1/jackets/drafts":
			if delay.Load() {
				close(started)
				select {
				case <-release:
				case <-time.After(5 * time.Second):
					t.Error("timed out waiting for pairing change")
				}
			}
			fmt.Fprintf(w, `{"drafts":[{"id":%q,"draftID":%q,"agent":%q,"agentName":"Artist","book":8,"spec":%s,"status":"pending"},{"id":%q,"draftID":%q,"agent":%q,"agentName":"Artist","book":8,"spec":{},"status":"pending"}]}`, valid, clientID, agent, spec, bad, uuid(), agent)
		case "/v1/jackets/decisions":
			var q struct {
				DecisionID string
				Items      []struct{ Draft, Action string }
			}
			if json.NewDecoder(req.Body).Decode(&q) != nil || len(q.Items) != 1 || q.Items[0].Draft != valid || q.Items[0].Action != "accept" || !draftIDPattern.MatchString(q.DecisionID) {
				t.Error("sent unchecked drawing or wrong ID")
			}
			decision <- q.DecisionID
			fmt.Fprintf(w, `{"decisionID":%q}`, q.DecisionID)
		case "/v1/paths/drafts":
			fmt.Fprintf(w, `{"drafts":[{"id":%q,"agent":%q,"draftID":%q,"agentName":"Guide","status":"pending","path":{"format":"sanguine-path/1","baseRevision":0,"tree":null,"title":"A private proposal","steps":[{"kind":"step","label":"Read","id":"x"}]}}]}`, pathID, agent, clientID)
		default:
			select {
			case id := <-decision:
				if req.URL.Path != "/v1/jackets/decisions/"+id+"/undo" {
					t.Error("wrong undo route")
				}
				fmt.Fprintf(w, `{"decisionID":%q,"untouched":[8]}`, id)
			default:
				t.Error("unexpected review route", req.URL.Path)
				http.Error(w, "unexpected", 400)
			}
		}
	}))
	defer srv.Close()
	dir := filepath.Join(a.db.root, "blood-access")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	pair := func(role, secret string) {
		data, _ := json.Marshal(object{"deviceID": device, "role": role, "origins": []string{srv.URL}, "token": secret})
		if err := os.WriteFile(filepath.Join(dir, "device.json"), data, 0600); err != nil {
			t.Fatal(err)
		}
	}
	pair("reader", token)
	reviewSteps(t, a, "view Jackets", "review library", "view Paths")
	if calls.Load() != 0 {
		t.Fatal("reader contacted owner endpoint")
	}
	pair("owner", token)
	reviewSteps(t, a, "view Jackets", "review preview 1")
	if a.action("review accept", "", "") == nil || writes.Load() != 0 {
		t.Fatal("accepted invalid jacket")
	}
	reviewSteps(t, a, "escape", "review acceptAll", "review undo")
	if writes.Load() != 2 || !strings.Contains(a.notice, "Kept 1") {
		t.Fatal("server undo", a.notice)
	}
	reviewSteps(t, a, "view Paths", "review draft 0", "review acceptPath", "view Paths")
	if writes.Load() != 2 || len(a.review.data.Proposals) != 1 || a.review.data.Proposals[0].Status != "accepted" {
		t.Fatal("path decision did not stay local")
	}
	reviewSteps(t, a, "view Jackets", "review preview 0")
	pair("owner", token+"2")
	if a.action("review accept", "", "") == nil || writes.Load() != 2 {
		t.Fatal("decision crossed pairings")
	}
	pair("owner", token)
	delay.Store(true)
	if err := a.action("view Jackets", "", ""); err != nil {
		t.Fatal(err)
	}
	select {
	case <-started:
	case <-time.After(5 * time.Second):
		t.Fatal("library not contacted")
	}
	pair("reader", token)
	close(release)
	reviewSteps(t, a, "resize 1100 780")
	if len(a.review.server) != 0 {
		t.Fatal("late reply exposed owner drafts")
	}
}
