package syncclient

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"time"
	"unicode"
)

const clientID = "sanguine-desktop"

var (
	uuid        = regexp.MustCompile(`^[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}$`)
	digest      = regexp.MustCompile(`^[a-f0-9]{64}$`)
	codePattern = regexp.MustCompile(`^[BCDFGHJKLMNPQRSTVWXZ]{8}$`)
)

func newID() string {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		panic(err)
	}
	b[6] = b[6]&15 | 64
	b[8] = b[8]&63 | 128
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[:4], b[4:6], b[6:8], b[8:10], b[10:])
}

func clean(s string) string {
	s = strings.Map(func(r rune) rune {
		if unicode.IsControl(r) || unicode.Is(unicode.Bidi_Control, r) {
			return -1
		}
		return r
	}, s)
	r := []rune(strings.TrimSpace(s))
	return string(r[:min(256, len(r))])
}

func code(s string) string {
	s = strings.NewReplacer("-", "", " ", "").Replace(strings.ToUpper(s))
	if !codePattern.MatchString(s) {
		return ""
	}
	return s
}

func reply(message string, rows ...object) object {
	if rows == nil {
		rows = []object{}
	}
	return object{"message": message, "rows": rows}
}

func row(title, detail, action, id string) object {
	return object{"title": title, "detail": detail, "action": action, "id": id}
}

// Same file as the original desktop. Never put the token or device code
// in the reader snapshot, a row, an error or a request URL.
type device struct {
	Origins     []string  `json:"origins"`
	Pin         string    `json:"pin,omitempty"`
	LibraryName string    `json:"libraryName"`
	DeviceID    string    `json:"deviceID"`
	Name        string    `json:"name"`
	Role        string    `json:"role"`
	Scopes      []string  `json:"scopes"`
	PairedAt    time.Time `json:"pairedAt"`
	Token       string    `json:"token"`
}

func readPrivate(path string) ([]byte, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 {
		return nil, errors.New("The access file must be private (mode 600).")
	}
	return os.ReadFile(path)
}

func writePrivate(path string, v any) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".access-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	err = json.NewEncoder(f).Encode(v)
	if err == nil {
		err = f.Sync()
	}
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	if err = os.Rename(f.Name(), path); err != nil {
		return err
	}
	dir, err := os.Open(filepath.Dir(path))
	if err != nil {
		return err
	}
	defer dir.Close()
	return dir.Sync()
}

func credentials(root string) (d device, err error) {
	b, err := readPrivate(filepath.Join(root, "device.json"))
	if err == nil {
		if json.Unmarshal(b, &d) != nil || len(d.Origins) == 0 || !uuid.MatchString(d.DeviceID) || !strings.HasPrefix(d.Token, "sgd_"+d.DeviceID+"_") || (d.Role != "reader" && d.Role != "owner") {
			return device{}, errors.New("Cannot read this device's pairing. Pair again.")
		}
		return d, nil
	}
	if !os.IsNotExist(err) {
		return d, err
	}
	if _, err = os.Lstat(filepath.Join(root, "paired-before")); !os.IsNotExist(err) {
		return d, err
	}
	path := os.Getenv("SANGUINE_SERVER_CONFIG")
	if path == "" {
		path = filepath.Join(root, "server.json")
	}
	b, err = os.ReadFile(path)
	if os.IsNotExist(err) {
		return d, nil
	}
	if err != nil {
		return d, err
	}
	var cfg struct{ URL, TokenFile string }
	if json.Unmarshal(b, &cfg) != nil || !filepath.IsAbs(cfg.TokenFile) {
		return d, badAddress
	}
	base, err := origin(cfg.URL)
	if err != nil {
		return d, err
	}
	b, err = readPrivate(cfg.TokenFile)
	if err != nil {
		return d, err
	}
	token := strings.TrimSpace(string(b))
	if token == "" || strings.ContainsAny(token, " \r\n\t") {
		return d, errors.New("Invalid legacy token file.")
	}
	return device{Origins: []string{base}, Token: token, Role: "owner", Scopes: []string{"books", "sync"}, Name: "Legacy owner"}, nil
}

type pairing struct {
	Base, Pin, Name string
	FromLink        bool
	DeviceCode      string `json:"device_code"`
	UserCode        string `json:"user_code"`
	Interval        int64
	Expires, Next   int64
}

func (p pairing) waiting() object {
	if p.DeviceCode == "" {
		return reply("Compare the entire key with the library operator first.", row("Trust this key", p.Pin, "trust", p.Pin), row("Cancel", p.Base, "cancelPair", ""))
	}
	return reply("Pairing code: "+p.UserCode, row("Check approval", p.Base, "poll", ""), row("Cancel pairing", "", "cancelPair", ""))
}

func pair(root string, req map[string]string) (object, error) {
	path := filepath.Join(root, "pairing.json")
	op := req["op"]
	var p pairing
	now := time.Now().Unix()
	if op == "pair" {
		base, pin, err := address(req["value"])
		if err != nil {
			return nil, err
		}
		p = pairing{Base: base, Pin: pin, FromLink: pin != "", Name: req["extra"]}
	} else {
		b, err := readPrivate(path)
		if err != nil || json.Unmarshal(b, &p) != nil {
			return nil, errors.New("Start pairing first.")
		}
		if op == "cancelPair" || p.Expires <= now {
			if err = os.Remove(path); err != nil {
				return nil, err
			}
			return reply("Pairing ended."), nil
		}
		if op == "status" {
			return p.waiting(), nil
		}
		if (op == "trust" && (p.Pin == "" || req["id"] != p.Pin)) || (op == "trust") != (p.DeviceCode == "") {
			return nil, keyChanged
		}
	}
	c, err := connect(p.Base, p.Pin, "")
	if err != nil {
		return nil, err
	}
	defer c.client.CloseIdleConnections()
	switch op {
	case "pair", "trust":
		var start struct {
			DeviceCode string `json:"device_code"`
			UserCode   string `json:"user_code"`
			Interval   int64
			ExpiresIn  int64 `json:"expires_in"`
		}
		_, err = c.call("POST", "/oauth/device_authorization", object{"client_id": clientID, "device_name": p.Name, "device_model": runtime.GOOS}, &start)
		if err != nil {
			u, _ := url.Parse(c.base)
			host := u.Hostname()
			ip, _ := netip.ParseAddr(host)
			private := host == "localhost" || strings.HasSuffix(host, ".local") || ip.IsLoopback() || ip.Is4() && ip.IsPrivate()
			if err != untrusted || p.Pin != "" || !private {
				return nil, err
			}
			p.Pin, p.Expires = c.peer, now+600
		} else {
			if code(start.UserCode) == "" || start.DeviceCode == "" || start.ExpiresIn <= 0 {
				return nil, badReply
			}
			p.UserCode, p.DeviceCode = start.UserCode, start.DeviceCode
			p.Interval, p.Expires = max(1, min(600, start.Interval)), now+min(600, start.ExpiresIn)
		}
		return p.waiting(), writePrivate(path, p)
	case "setup":
		sc := code(req["value"])
		if sc == "" {
			return nil, errors.New("Enter the eight letters from the server terminal.")
		}
		_, err = c.call("POST", "/v1/setup", object{"setup_code": sc, "user_code": code(p.UserCode)}, nil)
		return p.waiting(), err
	}
	if now < p.Next {
		return p.waiting(), nil
	}
	p.Next = now + p.Interval
	if err = writePrivate(path, p); err != nil {
		return nil, err
	}
	var token struct {
		Access   string `json:"access_token"`
		Sanguine struct {
			ID         string `json:"device_id"`
			Name, Role string
			Scopes     []string
			Library    struct {
				Name, Pin string
				Origins   []string
			}
		}
	}
	_, err = c.call("POST", "/oauth/token", object{"client_id": clientID, "device_code": p.DeviceCode, "grant_type": "urn:ietf:params:oauth:grant-type:device_code"}, &token)
	if f, ok := err.(failure); ok {
		switch f.code {
		case "authorization_pending":
			return p.waiting(), nil
		case "slow_down":
			p.Interval += 5
			p.Next = now + p.Interval
			return p.waiting(), writePrivate(path, p)
		case "expired_token", "access_denied", "invalid_grant":
			return reply("Pairing expired or was denied."), os.Remove(path)
		}
	}
	if err != nil {
		return nil, err
	}
	s := token.Sanguine
	if !uuid.MatchString(s.ID) || !strings.HasPrefix(token.Access, "sgd_"+s.ID+"_") || (s.Role != "owner" && s.Role != "reader") || !slices.Contains(s.Scopes, "books") {
		return nil, badReply
	}
	pin := s.Library.Pin
	if pin != "" {
		pin, err = parsePin(pin)
		if err != nil || pin != c.peer {
			return nil, keyChanged
		}
	}
	if p.Pin != "" && p.Pin != pin {
		return nil, keyChanged
	}
	if p.FromLink && !slices.ContainsFunc(s.Library.Origins, func(v string) bool { o, _ := origin(v); return o == c.base }) {
		return nil, badAddress
	}
	d := device{[]string{c.base}, pin, clean(s.Library.Name), s.ID, clean(s.Name), s.Role, s.Scopes, time.Now().UTC().Truncate(time.Second), token.Access}
	if err = writePrivate(filepath.Join(root, "paired-before"), true); err != nil {
		return nil, err
	}
	if err = writePrivate(filepath.Join(root, "device.json"), d); err != nil {
		return nil, err
	}
	return reply("Paired as "+d.Name+" ("+d.Role+").", row("Sync now", c.base, "sync", "")), os.Remove(path)
}
