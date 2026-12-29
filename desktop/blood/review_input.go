package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

var draftIDPattern = regexp.MustCompile(`^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$`)

type refusal struct {
	Status                 int
	Code, Pointer, Message string
}

func (e refusal) Error() string { return e.Pointer + " " + e.Message }

// Keep object order and duplicate keys. Ordinary map decoding would silently
// pick the last value and could approve a different drawing than the server.
type input struct {
	path    string
	value   any
	keys    []string
	fields  map[string]input
	list    []input
	problem **refusal
}

func parseInput(data []byte, prefix string, limit int) input {
	var problem *refusal
	root := input{path: prefix, problem: &problem}
	if len(data) > limit {
		root.reject("too_large", fmt.Sprintf("is larger than %d KiB", limit/1024))
		return root
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.UseNumber()
	if !utf8.Valid(data) || root.read(dec, 0) != nil {
		root.reject("jacket_invalid", "is not valid JSON")
	} else if _, err := dec.Token(); err != io.EOF {
		root.reject("jacket_invalid", "is not valid JSON")
	}
	return root
}
func (v *input) read(dec *json.Decoder, depth int) error {
	if depth > 64 {
		return errors.New("too deep")
	}
	tok, err := dec.Token()
	if err != nil {
		return err
	}
	v.value = tok
	switch tok {
	case json.Delim('{'):
		v.fields = map[string]input{}
		for dec.More() {
			k, err := dec.Token()
			if err != nil {
				return err
			}
			key, ok := k.(string)
			if !ok {
				return errors.New("invalid key")
			}
			child := v.child(key)
			if err = child.read(dec, depth+1); err != nil {
				return err
			}
			v.keys = append(v.keys, key)
			v.fields[key] = child
		}
	case json.Delim('['):
		v.list = []input{}
		for dec.More() {
			child := v.child(strconv.Itoa(len(v.list)))
			if err = child.read(dec, depth+1); err != nil {
				return err
			}
			v.list = append(v.list, child)
		}
	default:
		return nil
	}
	_, err = dec.Token()
	return err
}
func (v input) child(k string) input {
	return input{path: v.path + "/" + strings.ReplaceAll(strings.ReplaceAll(k, "~", "~0"), "/", "~1"), problem: v.problem}
}
func (v input) get(k string) input {
	if x, ok := v.fields[k]; ok {
		return x
	}
	return v.child(k)
}
func (v input) has(k string) bool { _, ok := v.fields[k]; return ok }
func (v input) reject(code, message string) {
	if *v.problem != nil {
		return
	}
	status := 422
	switch code {
	case "too_large":
		status = 413
	case "edition_mismatch", "draft_id_reused", "path_locked":
		status = 409
	case "not_in_scope":
		status = 404
	case "bad_folder":
		status = 400
	}
	p := v.path
	if p == "" {
		p = "/"
	}
	*v.problem = &refusal{status, code, p, message}
}
func (v input) invalid(msg string) { v.reject("jacket_invalid", msg) }
func (v input) schema(required, optional string) {
	if v.fields == nil {
		v.invalid("must be an object")
		return
	}
	keys := strings.Fields(required + " " + optional)
	for i, k := range v.keys {
		if !slices.Contains(keys, k) || slices.Contains(v.keys[:i], k) {
			v.child(k).reject("not_allowed", "is not allowed")
			return
		}
	}
	for _, k := range strings.Fields(required) {
		if !v.has(k) {
			v.child(k).invalid("is required")
			return
		}
	}
}
func (v input) str() string { s, _ := v.value.(string); return s }
func (v input) text(limit int) string {
	s, ok := v.value.(string)
	if !ok {
		v.invalid("must be a string")
		return ""
	}
	if utf8.RuneCountInString(s) > limit {
		v.reject("invalid_text", fmt.Sprintf("is longer than %d characters", limit))
	}
	visible := false
	for _, c := range s {
		if c == '\u200c' || c == '\u200d' {
			continue
		}
		if unicode.IsControl(c) || unicode.Is(unicode.Cf, c) || strings.ContainsRune("<>\u2028\u2029", c) {
			v.reject("invalid_text", "holds a control or direction character")
		}
		visible = visible || !unicode.IsSpace(c)
	}
	if !visible {
		v.reject("invalid_text", "has nothing visible")
	}
	return s
}
func (v input) integer(lo, hi int) int {
	n, ok := v.value.(json.Number)
	f, err := n.Float64()
	if !ok || err != nil || f != math.Trunc(f) {
		v.invalid("must be a whole number")
		return 0
	}
	if f < float64(lo) || f > float64(hi) {
		code := "jacket_invalid"
		if hi == 24 && f > 24 {
			code = "too_many_shapes"
		}
		v.reject(code, fmt.Sprintf("must be from %d to %d", lo, hi))
		return 0
	}
	return int(f)
}

// Canonical replay identity uses the agent's key order, as in AgentJSON.
func (v input) canonical() string {
	var b strings.Builder
	var write func(input)
	write = func(x input) {
		switch {
		case x.fields != nil:
			b.WriteByte('{')
			for i, k := range x.keys {
				if slices.Contains(x.keys[:i], k) {
					x.child(k).reject("not_allowed", "is not allowed")
					return
				}
				if i > 0 {
					b.WriteByte(',')
				}
				q, _ := json.Marshal(k)
				b.Write(q)
				b.WriteByte(':')
				write(x.fields[k])
			}
			b.WriteByte('}')
		case x.list != nil:
			b.WriteByte('[')
			for i, child := range x.list {
				if i > 0 {
					b.WriteByte(',')
				}
				write(child)
			}
			b.WriteByte(']')
		default:
			if n, ok := x.value.(json.Number); ok {
				if f, e := n.Float64(); e == nil {
					x.value = f
				}
			}
			q, _ := json.Marshal(x.value)
			b.Write(q)
		}
	}
	write(v)
	return b.String()
}
