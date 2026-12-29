package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"sanguine/desktop/syncclient"
	"strings"
)

type request = map[string]string
type result struct {
	data object
	err  error
}
type network struct {
	pending      chan result
	message      string
	items        []object
	target       request
	name, detail string
}

func (a *app) start(req request) error {
	if a.net.pending != nil {
		return errors.New("Wait for the current request to finish")
	}
	db := a.db
	data, rev := db.snapshot()
	if a.r != nil {
		req["open"] = a.r.digest
	}
	done := make(chan result, 1)
	a.net.pending = done
	a.net.message = "Contacting library…"
	a.net.items = nil
	a.notice = a.net.message
	go func() {
		var state object
		if err := json.Unmarshal(data, &state); err != nil {
			done <- result{nil, err}
			return
		}
		res, err := syncclient.Run(db.root, req, state, func() error { return db.save(state, &rev) })
		done <- result{res, err}
	}()
	return nil
}

func (a *app) poll() bool {
	select {
	case res := <-a.net.pending:
		a.net.pending = nil
		a.reload()
		if res.err != nil {
			a.net.message = res.err.Error()
		} else {
			a.net.message, _ = res.data["message"].(string)
			a.net.items, _ = res.data["rows"].([]object)
		}
		a.notice = a.net.message
		return true
	default:
		return false
	}
}

func (a *app) remote(op, arg, value, extra string, i int) error {
	req := request{"op": arg, "value": value, "extra": extra}
	switch op {
	case "sync":
		req = request{"op": "sync"}
	case "remoteRow":
		if i < 0 || i >= len(a.net.items) {
			return errors.New("Refresh this list first")
		}
		item := a.net.items[i]
		for _, k := range []string{"id", "digest", "value", "extra"} {
			req[k], _ = item[k].(string)
		}
		req["op"], _ = item["action"].(string)
		a.net.name, _ = item["title"].(string)
		a.net.detail, _ = item["detail"].(string)
		switch req["op"] {
		case "deviceDetail", "agentDetail":
			a.net.target = req
			a.panel = "Device"
			if req["op"] == "agentDetail" {
				a.panel = "Agent"
			}
			a.input = ""
			return nil
		case "approve", "deny", "trust", "resolve", "removeBook":
			a.net.target = req
			a.panel = "Confirm"
			return nil
		case "":
			if a.l.find(req["digest"]) != nil {
				return a.open(req["digest"], false)
			}
			return nil
		}
	case "confirm":
		req = a.net.target
		if req == nil {
			return errors.New("Choose the action again")
		}
		if req["op"] == "approve" {
			req["held"] = "true"
		}
	case "memberships":
		req = request{"op": "status", "digest": arg}
	case "grantBook":
		a.panel = "Grant access"
		a.input = ""
		a.extra = "books.details"
		a.net.target = request{"digest": arg}
		return nil
	case "network":
		switch arg {
		case "grant":
			req["digest"] = a.net.target["digest"]
		case "rename":
			req["id"] = a.net.target["id"]
		case "disconnect", "forget", "revoke", "revokeGrant", "discard":
			req["id"] = a.net.target["id"]
			if arg == "disconnect" || arg == "forget" {
				a.net.name = "This device"
				a.net.detail = "Local reading data stays here."
			}
			if arg == "discard" {
				req["op"] = "revokeGrant"
				req["value"] = "discard"
			}
			a.net.target = req
			a.panel = "Confirm"
			return nil
		}
	}
	if err := a.start(req); err != nil {
		return err
	}
	if op != "sync" {
		a.panel = ""
		a.input = ""
		a.extra = ""
	}
	return nil
}

func (a *app) remoteView(m object) rows {
	n := &a.net
	switch a.panel {
	case "Pair":
		m["hint"] = "Library URL or pairing link"
		m["hint2"] = "Device name"
		m["submit"] = "network pair"
		return rows{{"Request pairing code", "network pair", ""}}
	case "Approve":
		m["hint"] = "Eight-letter device code"
		m["submit"] = "network lookup"
		return rows{{"Look up device", "network lookup", ""}, {"Use first-owner setup code", "network setup", ""}}
	case "New collection":
		m["hint"] = "Collection name"
		m["submit"] = "network collection"
		return rows{{"Create collection", "network collection", ""}}
	case "Device":
		m["hint"] = "New device name"
		return rows{{n.name, "", n.detail}, {"Rename", "network rename", ""}, {"Revoke access…", "network revoke", ""}}
	case "Agent":
		return rows{{n.name, "", n.detail}, {"Revoke access…", "network revokeGrant", "Keep drafts"}, {"Revoke and discard drafts…", "network discard", ""}}
	case "Confirm":
		label := map[string]string{"approve": "I hold this device. Approve books and sync", "deny": "Deny request", "revoke": "Revoke device", "revokeGrant": "Revoke agent", "disconnect": "Revoke and disconnect", "forget": "Forget locally only", "trust": "I checked the entire key. Trust it", "resolve": "Save this choice", "removeBook": "Remove from collection"}[n.target["op"]]
		if n.target["value"] == "discard" {
			label = "Revoke agent and discard drafts"
		}
		return rows{{n.name, "", n.detail}, {label, "confirm", ""}, {"Cancel", "escape", ""}}
	case "Grant access":
		m["hint"] = "Agent name"
		m["hint2"] = "Operations, separated by commas"
		return rows{{a.l.find(n.target["digest"]).Title, "", "books.details, books.contents, jackets.draft, paths.draft"}, {"Share this book for one day", "network grant", ""}}
	case "Share book", "Collections":
		out := rows{}
		cmd := "memberships "
		if a.panel == "Share book" {
			cmd = "grantBook "
		}
		for _, b := range a.l.Books {
			out = append(out, []string{b.Title, cmd + b.Digest, b.Author})
		}
		return out
	}
	var out rows
	switch a.screen {
	case "Devices":
		m["controls"] = rows{{"", "Pair", "panel Pair", "Approve", "panel Approve", "Refresh", "network devices"}, {"", "Disconnect…", "network disconnect", "Forget locally…", "network forget"}}
	case "Agents":
		m["controls"] = rows{{"", "Grant access", "panel Share book", "Refresh", "network agents"}}
	case "Server":
		m["controls"] = rows{{"", "Sync now", "sync", "Catalog", "network status"}, {"", "New collection", "panel New collection", "Edit membership", "panel Collections"}}
	}
	if n.message != "" {
		out = append(out, []string{n.message, "", ""})
	}
	for i, item := range n.items {
		name, _ := item["title"].(string)
		detail, _ := item["detail"].(string)
		if item["action"] == "download" {
			detail = "Download · " + detail
		}
		if item["action"] == "trust" {
			detail = strings.ReplaceAll(detail, "/", "/ ")
		}
		out = append(out, []string{name, fmt.Sprintf("remoteRow %d", i), detail})
	}
	return out
}
