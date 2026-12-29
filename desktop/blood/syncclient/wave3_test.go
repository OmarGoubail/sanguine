package syncclient

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type reader struct {
	t     *testing.T
	root  string
	state object
}

func newReader(t *testing.T) *reader {
	t.Setenv("SANGUINE_SERVER_CONFIG", "")
	return &reader{t, t.TempDir(), object{"books": []any{}, "highlights": object{}, "sync": object{}}}
}

func (r *reader) legacy(base string) string {
	path := filepath.Join(r.root, "blood-access")
	if err := os.MkdirAll(path, 0700); err != nil {
		r.t.Fatal(err)
	}
	secret := newID()
	file := filepath.Join(path, "token")
	if err := os.WriteFile(file, []byte(secret), 0600); err != nil {
		r.t.Fatal(err)
	}
	if err := writePrivate(filepath.Join(path, "server.json"), object{"url": base, "tokenFile": file}); err != nil {
		r.t.Fatal(err)
	}
	return secret
}

func copyState(t *testing.T, v object) object {
	data, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	var next object
	if err = json.Unmarshal(data, &next); err != nil {
		t.Fatal(err)
	}
	return next
}

func (r *reader) run(op string, args ...string) (object, error) {
	req := map[string]string{"op": op}
	for i := 0; i < len(args); i += 2 {
		req[args[i]] = args[i+1]
	}
	worker := copyState(r.t, r.state)
	return Run(r.root, req, worker, func() error { r.state = copyState(r.t, worker); return nil })
}

func (r *reader) must(op string, args ...string) object {
	r.t.Helper()
	result, err := r.run(op, args...)
	if err != nil {
		r.t.Fatalf("%s: %v", op, err)
	}
	return result
}

func (r *reader) book() object { return r.state["books"].([]any)[0].(object) }
func (r *reader) marks() []any {
	m, _ := r.state["highlights"].(object)[text(r.book()["digest"])].([]any)
	return m
}
func (r *reader) setMarks(m ...any) { r.state["highlights"].(object)[text(r.book()["digest"])] = m }
func (r *reader) move(n int) {
	r.book()["progress"], r.book()["percentage"] = point(n), float64(n)/1000
}
func point(n int) string { return fmt.Sprintf("sanguine:1:1:%d:%s", n, strings.Repeat("a", 64)) }
func highlight(color string) object {
	return object{"id": newID(), "quote": "A passage", "start": point(7), "end": point(18), "spine": 1, "color": color, "extra": object{"note": "keep this note"}}
}

// Set SANGUINE_TEST_SERVER to the Wave 3 executable. It gets only generated
// credentials, a controlled EPUB, a loopback listener and a bounded lifetime.
func TestWave3(t *testing.T) {
	bin := os.Getenv("SANGUINE_TEST_SERVER")
	if bin == "" {
		t.Skip("set SANGUINE_TEST_SERVER to run the real server")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 35*time.Second)
	defer cancel()
	owner, other := newReader(t), newReader(t)
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := listener.Addr().String()
	listener.Close()
	base := "http://" + addr
	token := owner.legacy(base)
	workspace := t.TempDir()
	data, backup, restored := filepath.Join(workspace, "data"), filepath.Join(workspace, "backup"), filepath.Join(workspace, "restored")
	command := func(args ...string) *exec.Cmd {
		cmd := exec.CommandContext(ctx, bin, args...)
		cmd.Env = []string{"SANGUINE_DATA=" + data, "SANGUINE_TOKEN=" + token, "SANGUINE_ADDR=127.0.0.1", "SANGUINE_PORT=" + strings.Split(addr, ":")[1]}
		return cmd
	}
	tool := func(args ...string) {
		t.Helper()
		if out, err := command(args...).CombinedOutput(); err != nil {
			t.Fatalf("%s: %s: %v", args[0], out, err)
		}
	}
	start := func() func() {
		cmd := command("serve")
		if err := cmd.Start(); err != nil {
			t.Fatal(err)
		}
		stop := func() { cmd.Process.Kill(); cmd.Wait() }
		for i := 0; i < 100; i++ {
			if conn, err := net.DialTimeout("tcp4", addr, 50*time.Millisecond); err == nil {
				conn.Close()
				return stop
			}
			time.Sleep(20 * time.Millisecond)
		}
		stop()
		t.Fatal("server did not start")
		return nil
	}
	tool("import", "../../../engine/bench/controlled/hiawatha.epub")
	stop := start()
	defer func() { stop() }()
	pairReader := func() string {
		t.Helper()
		p := other.must("pair", "value", base, "extra", "Other device")
		uc := strings.TrimPrefix(text(p["message"]), "Pairing code: ")
		lookup := owner.must("lookup", "value", uc)["rows"].([]object)[0]
		owner.must("approve", "value", uc, "id", text(lookup["id"]))
		other.must("poll")
		if _, err := other.run("devices"); err == nil {
			t.Fatal("reader gained owner access")
		}
		devices := owner.must("devices")["rows"].([]object)
		return text(devices[len(devices)-1]["id"])
	}
	owner.must("sync")
	owner.must("download", "id", "1")
	d := text(owner.book()["digest"])
	owner.must("collection", "value", "On the train")
	owner.must("addBook", "id", "1", "digest", d)
	if rows := owner.must("status", "id", "1")["rows"].([]object); len(rows) != 1 || rows[0]["digest"] != d {
		t.Fatal("membership missing")
	}
	owner.must("removeBook", "id", "1", "digest", d)
	if len(owner.must("status", "id", "1")["rows"].([]object)) != 0 {
		t.Fatal("membership retained")
	}
	owner.must("grant", "digest", d, "value", "Test agent", "extra", "books.details")
	grant := owner.must("agents")["rows"].([]object)[0]
	owner.must("revokeGrant", "id", text(grant["id"]))
	owner.setMarks(highlight("yellow"))
	owner.must("sync")
	tool("backup", backup)
	unchanged := reader{t, owner.root, copyState(t, owner.state)}
	owner.marks()[0].(object)["extra"].(object)["note"] = "written after backup"
	owner.must("sync")
	noteOnly := reader{t, owner.root, copyState(t, owner.state)}
	owner.marks()[0].(object)["extra"].(object)["note"] = "keep this note"
	owner.must("sync")
	id := pairReader()
	owner.must("rename", "id", id, "value", "Travel")
	other.must("sync")
	other.must("download", "id", "1")
	if len(other.marks()) != 1 || other.marks()[0].(object)["extra"].(object)["note"] != "keep this note" {
		t.Fatal("reader missed note")
	}
	owner.move(150)
	other.move(250)
	owner.marks()[0].(object)["color"] = "blue"
	other.marks()[0].(object)["color"] = "green"
	owner.must("sync")
	choices := other.must("sync")["rows"].([]object)
	if len(choices) != 5 || other.book()["progress"] != point(250) {
		t.Fatalf("expected two pairs of choices and one book: %v", choices)
	}
	other.move(260)
	for _, v := range choices {
		if strings.HasPrefix(text(v["id"]), "progress:") && v["value"] == "server" {
			for _, token := range []string{"", text(v["extra"])} {
				if _, err := other.run("resolve", "id", text(v["id"]), "value", "server", "extra", token); err == nil || other.book()["progress"] != point(260) {
					t.Fatal("stale choice overwrote a later turn")
				}
			}
		}
	}
	choices = other.must("status")["rows"].([]object)
	for _, v := range choices {
		if v["action"] == "resolve" && v["value"] == "local" {
			other.must("resolve", "id", text(v["id"]), "value", "local", "extra", text(v["extra"]))
		}
	}
	other.setMarks(other.marks()[0], highlight("purple"))
	other.must("sync")
	owner.must("sync")
	if owner.book()["progress"] != point(260) || len(owner.marks()) != 2 || owner.marks()[0].(object)["color"] != "green" {
		t.Fatal("local choice did not propagate")
	}
	stop()
	tool("restore", backup, restored)
	data = restored
	stop = start()
	var f failure
	if _, err := other.run("sync"); !errors.As(err, &f) || f.status != 401 {
		t.Fatalf("restore should remove post-backup device: %v", err)
	}
	id = pairReader()
	choices = other.must("sync")["rows"].([]object)
	if len(choices) != 7 || len(other.marks()) != 2 || other.book()["progress"] != point(260) || other.marks()[0].(object)["color"] != "green" {
		t.Fatalf("restore rewound local work: %v", choices)
	}
	for _, v := range choices {
		if v["action"] == "resolve" && v["value"] == "server" {
			other.must("resolve", "id", text(v["id"]), "value", "server", "extra", text(v["extra"]))
		}
	}
	other.must("sync")
	if len(other.marks()) != 1 || other.marks()[0].(object)["color"] != "yellow" || other.book()["progress"] != nil {
		t.Fatal("explicit server choices not applied")
	}
	other.setMarks()
	other.must("sync")
	// Replay the same deletion against three confirmed snapshots: the
	// backed-up version, a note-only edit, and a color-only edit.
	if rows := unchanged.must("sync")["rows"].([]object); len(unchanged.marks()) != 0 || len(rows) != 2 {
		t.Fatal("unchanged highlight survived an explicit deletion")
	}
	choices = noteOnly.must("sync")["rows"].([]object)
	if len(choices) != 4 || len(noteOnly.marks()) != 1 || !strings.Contains(text(choices[0]["detail"]), "written after backup") || choices[1]["value"] != "server" {
		t.Fatal("restored deletion discarded a note-only edit")
	}
	noteOnly.must("resolve", "id", text(choices[1]["id"]), "value", "server", "extra", text(choices[1]["extra"]))
	if len(noteOnly.marks()) != 0 {
		t.Fatal("explicit server choice did not remove the edited note")
	}
	choices = owner.must("sync")["rows"].([]object)
	if len(choices) != 8 || len(owner.marks()) != 2 || owner.marks()[0].(object)["color"] != "green" || owner.book()["progress"] != point(260) {
		t.Fatalf("restored deletion discarded newer work: %v", choices)
	}
	other.must("sync")
	if len(other.marks()) != 0 {
		t.Fatal("a deleted highlight returned before a local choice")
	}
	for _, v := range choices {
		if v["action"] == "resolve" && v["value"] == "local" {
			owner.must("resolve", "id", text(v["id"]), "value", "local", "extra", text(v["extra"]))
		}
	}
	owner.must("sync")
	other.must("sync")
	if len(other.marks()) != 2 || other.book()["progress"] != point(260) {
		t.Fatal("missing work did not recover after local choices")
	}
	notes := map[string]any{}
	for _, item := range other.marks() {
		m := item.(object)
		notes[text(m["color"])] = m["extra"].(object)["note"]
	}
	if notes["green"] != "keep this note" || notes["purple"] != "keep this note" {
		t.Fatal("local choices did not recover both notes")
	}
	// A refused local removal must not turn into a server deletion.
	worker := copyState(t, owner.state)
	worker["highlights"].(object)[d] = []any{}
	fail := errors.New("cannot commit snapshot")
	_, err = Run(owner.root, map[string]string{"op": "sync"}, worker, func() error { return fail })
	if !errors.Is(err, fail) {
		t.Fatalf("save error lost: %v", err)
	}
	other.must("sync")
	if len(other.marks()) != 2 {
		t.Fatal("uncommitted removal reached the server")
	}
	owner.move(0)
	owner.state["highlights"].(object)[d] = []any{}
	owner.must("sync", "open", d)
	choices = other.must("sync", "open", d)["rows"].([]object)
	if len(choices) != 3 || choices[1]["value"] != "server" || other.book()["progress"] != point(260) || len(other.marks()) != 0 {
		t.Fatal("open book moved without a choice or empty highlights did not propagate")
	}
	other.must("resolve", "open", d, "id", text(choices[1]["id"]), "value", "server", "extra", text(choices[1]["extra"]))
	if other.book()["percentage"] != float64(0) || other.book()["progress"] != point(0) {
		t.Fatal("zero percent was not preserved")
	}
	owner.must("revoke", "id", id)
	if _, err := other.run("sync"); err == nil {
		t.Fatal("revoked device still active")
	}
	other.must("forget")
	// Same endpoint, credential, book number and EPUB, different library.
	stop()
	data = filepath.Join(workspace, "unrelated")
	tool("import", "../../../engine/bench/controlled/hiawatha.epub")
	stop = start()
	owner.move(700)
	if _, err := owner.run("sync"); err == nil {
		t.Fatal("unrelated library adopted")
	}
	if owner.book()["progress"] != point(700) {
		t.Fatal("unrelated library rewound the book")
	}
}
