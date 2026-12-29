package syncclient

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
)

// Run works on an isolated JSON snapshot. The caller serializes network jobs,
// but permits local edits. save must atomically reject a stale snapshot and
// advance the worker's expected version only on success. Discard it on error.
func Run(root string, req map[string]string, state map[string]any, save func() error) (map[string]any, error) {
	op := req["op"]
	access := filepath.Join(root, "blood-access")
	if err := os.Mkdir(access, 0700); err != nil && !os.IsExist(err) {
		return nil, err
	}
	if info, err := os.Lstat(access); err != nil || !info.IsDir() || info.Mode().Perm()&0077 != 0 {
		return nil, errors.New("The access folder must be private (mode 700).")
	}
	switch op {
	case "pair", "trust", "poll", "setup", "cancelPair":
		return pair(access, req)
	case "status":
		if _, err := os.Lstat(filepath.Join(access, "pairing.json")); err == nil {
			return pair(access, req)
		}
	}
	d, err := credentials(access)
	if err != nil {
		return nil, err
	}
	if d.Token == "" {
		if op == "status" {
			return reply("Local library. Pair a device to sync."), nil
		}
		return nil, errors.New("Pair a device first.")
	}
	c, err := connect(d.Origins[0], d.Pin, d.Token)
	if err != nil {
		return nil, err
	}
	defer c.client.CloseIdleConnections()
	switch op {
	case "disconnect", "forget":
		if d.DeviceID == "" {
			return nil, errors.New("Remove the legacy server configuration to disconnect.")
		}
		if err = writePrivate(filepath.Join(access, "paired-before"), true); err != nil {
			return nil, err
		}
		if op == "disconnect" {
			c.token = ""
			_, err = c.call("POST", "/oauth/revoke", object{"token": d.Token, "token_type_hint": "access_token", "client_id": clientID}, nil)
			if err != nil {
				return nil, err
			}
		}
		return reply("Disconnected locally. Reading changes remain on this device."), os.Remove(filepath.Join(access, "device.json"))
	case "sync", "status", "download", "resolve", "collection", "addBook", "removeBook":
		return c.library(root, d, req, state, save)
	default:
		if d.Role != "owner" {
			return nil, errors.New("Only an owner can manage devices and agents.")
		}
		return c.owner(req, d.DeviceID)
	}
}

func (c *connection) owner(req map[string]string, self string) (object, error) {
	op, id, value := req["op"], req["id"], req["value"]
	var rows []object
	switch op {
	case "lookup", "approve", "deny":
		uc := code(value)
		if uc == "" {
			return nil, errors.New("Enter the eight letters on the requesting device.")
		}
		var p struct {
			ID, Name, Model, IP, Via string
			Client                   string `json:"client_id"`
			Code                     string `json:"user_code"`
		}
		if _, err := c.call("GET", "/v1/pairings?code="+uc, nil, &p); err != nil {
			return nil, err
		}
		if !uuid.MatchString(p.ID) || code(p.Code) != uc || op != "lookup" && p.ID != id {
			return nil, badReply
		}
		if op == "lookup" {
			detail := clean(p.Name + " · " + p.Model + " · " + p.Client + " · " + p.IP + " · " + p.Via)
			label := "Approve books and sync"
			if p.Via == "public" {
				label = "I hold this device. Approve books and sync"
			}
			a, b := row(label, detail, "approve", p.ID), row("Deny", detail, "deny", p.ID)
			a["value"], a["extra"], b["value"] = uc, "books,sync", uc
			return reply("Check the device and code: "+p.Code, a, b), nil
		}
		body := object{}
		if op == "approve" {
			held := req["held"] == "true"
			if p.Via == "public" && !held {
				return nil, failure{422, "held_required"}
			}
			scopes := []string{"books", "sync"}
			if req["extra"] != "" {
				scopes = strings.Split(req["extra"], ",")
			}
			body = object{"name": p.Name, "held": held, "scopes": scopes}
		}
		_, err := c.call("POST", "/v1/pairings/"+p.ID+"/"+op, body, nil)
		return reply("Pairing decision saved."), err
	case "devices":
		var r struct {
			Devices []struct {
				ID, Name, Model, Role string
				Scopes                []string
				Seen                  string `json:"last_seen_at"`
			}
		}
		if _, err := c.call("GET", "/v1/devices", nil, &r); err != nil {
			return nil, err
		}
		for _, v := range r.Devices {
			if !uuid.MatchString(v.ID) {
				return nil, badReply
			}
			name := clean(v.Name)
			if v.ID == self {
				name += " (this device)"
			}
			rows = append(rows, row(name, clean(v.Model+" · "+v.Role+" · "+strings.Join(v.Scopes, ", ")+" · "+v.Seen), "deviceDetail", v.ID))
		}
		return reply("Devices", rows...), nil
	case "rename", "revoke", "revokeGrant":
		if !uuid.MatchString(id) {
			return nil, errors.New("Select a device or grant first.")
		}
		method, path := "DELETE", "/v1/devices/"+id
		var body any
		switch op {
		case "rename":
			method, body = "PATCH", object{"name": value}
		case "revoke":
			if self == id {
				return nil, errors.New("Use Disconnect to remove this device.")
			}
		case "revokeGrant":
			path = "/v1/agents/" + id
			if value == "discard" {
				path += "?discardDrafts=1"
			}
		}
		_, err := c.call(method, path, body, nil)
		return reply("Access updated."), err
	case "agents":
		var r struct {
			Agents []struct {
				ID, Name, Expires  string
				Editions           int
				Operations         []string
				Revoked, Connected bool
			}
		}
		if _, err := c.call("GET", "/v1/agents", nil, &r); err != nil {
			return nil, err
		}
		for _, g := range r.Agents {
			if !uuid.MatchString(g.ID) {
				return nil, badReply
			}
			status := "Waiting"
			if g.Connected {
				status = "Connected"
			}
			if g.Revoked {
				status = "Revoked"
			}
			rows = append(rows, row(clean(g.Name), clean(fmt.Sprintf("%s · %d books · %s · %s", status, g.Editions, strings.Join(g.Operations, ", "), g.Expires)), "agentDetail", g.ID))
		}
		return reply("Agent access", rows...), nil
	case "grant":
		editions := strings.Split(req["digest"], ",")
		for _, e := range editions {
			if !digest.MatchString(e) {
				return nil, errors.New("Select books to share first.")
			}
		}
		ops := strings.Split(req["extra"], ",")
		for _, o := range ops {
			if !slices.Contains([]string{"books.details", "books.contents", "jackets.draft", "paths.draft"}, o) {
				return nil, errors.New("Select the operations to allow.")
			}
		}
		seconds := 86400
		if id != "" {
			seconds, _ = strconv.Atoi(id)
		}
		var r struct{ Code string }
		_, err := c.call("POST", "/v1/agents", object{"name": value, "operations": ops, "editions": editions, "expires_in": seconds}, &r)
		if err != nil {
			return nil, err
		}
		if code(r.Code) == "" {
			return nil, badReply
		}
		return reply("One-time agent code: " + r.Code + " (10 minutes)"), nil
	}
	return nil, errors.New("Unknown library action.")
}
