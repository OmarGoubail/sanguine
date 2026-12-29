// Package syncclient talks to one Sanguine library from the desktop worker.
package syncclient

import (
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strings"
	"time"
)

type object = map[string]any

var (
	badReply   = errors.New("The library returned invalid data.")
	badAddress = errors.New("Use an HTTPS library address or a trusted library link. HTTP works only on loopback.")
	keyChanged = errors.New("The library key does not match. Check the library link before pairing again.")
	untrusted  = errors.New("The certificate is not trusted. Ask the operator for a library link.")
)

func origin(text string) (string, error) {
	text = strings.TrimSpace(text)
	if !strings.Contains(text, "://") {
		text = "https://" + text
	}
	u, err := url.Parse(text)
	if err != nil || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" || (u.Path != "" && u.Path != "/") {
		return "", badAddress
	}
	addr, _ := netip.ParseAddr(u.Hostname())
	loopback := strings.EqualFold(u.Hostname(), "localhost") || addr == netip.IPv6Loopback() || addr.Is4() && addr.IsLoopback()
	if u.Scheme != "https" && !(u.Scheme == "http" && loopback) {
		return "", badAddress
	}
	return u.Scheme + "://" + strings.ToLower(u.Host), nil
}

func parsePin(s string) (string, error) {
	s = strings.TrimPrefix(strings.TrimPrefix(s, "sha256:"), "sha256/")
	s = strings.NewReplacer("+", "-", "/", "_").Replace(strings.TrimSuffix(s, "="))
	b, err := base64.RawURLEncoding.Strict().DecodeString(s)
	if err != nil || len(b) != 32 {
		return "", keyChanged
	}
	return "sha256:" + s, nil
}

func address(text string) (base, pin string, err error) {
	text = strings.TrimSpace(text)
	if !strings.HasPrefix(strings.ToLower(text), "sanguine:") {
		base, err = origin(text)
		return
	}
	u, e := url.Parse(text)
	if e != nil || u.User != nil || u.Path != "" || (u.Host != "pair" && u.Host != "library") {
		return "", "", badAddress
	}
	q, e := url.ParseQuery(u.RawQuery)
	if e != nil || len(q["o"]) != 1 || len(q["pin"]) != 1 || len(q["v"]) != 1 || q.Get("v") != "1" {
		return "", "", badAddress
	}
	base, e = origin(q.Get("o"))
	if e != nil || !strings.HasPrefix(base, "https://") {
		return "", "", badAddress
	}
	pin, err = parsePin(q.Get("pin"))
	return
}

func fingerprint(spki []byte) string {
	h := sha256.Sum256(spki)
	return "sha256:" + base64.RawURLEncoding.EncodeToString(h[:])
}

type connection struct {
	base, token string
	client      *http.Client
	peer        string
}

func connect(base, pin, token string) (*connection, error) {
	base, err := origin(base)
	if err != nil {
		return nil, err
	}
	tr := &http.Transport{TLSHandshakeTimeout: 10 * time.Second, ResponseHeaderTimeout: 20 * time.Second, MaxResponseHeaderBytes: 64 << 10}
	if strings.HasPrefix(base, "http://localhost") {
		// Never resolve a cleartext name through DNS or an HTTP proxy.
		tr.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
			_, port, err := net.SplitHostPort(address)
			if err != nil {
				return nil, err
			}
			return (&net.Dialer{}).DialContext(ctx, "tcp4", "127.0.0.1:"+port)
		}
	}
	if pin != "" {
		if !strings.HasPrefix(base, "https://") {
			return nil, keyChanged
		}
		if pin, err = parsePin(pin); err != nil {
			return nil, err
		}
		// An operator pin replaces PKI, including for a self-signed leaf. Check
		// it during the handshake, before any request headers leave this device.
		tr.TLSClientConfig = &tls.Config{InsecureSkipVerify: true, VerifyConnection: func(c tls.ConnectionState) error {
			if len(c.PeerCertificates) == 0 || fingerprint(c.PeerCertificates[0].RawSubjectPublicKeyInfo) != pin {
				return keyChanged
			}
			return nil
		}}
	}
	client := &http.Client{Transport: tr, Timeout: 20 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	return &connection{base: base, token: token, client: client}, nil
}

type failure struct {
	status int
	code   string
}

func (e failure) Error() string {
	switch e.code {
	case "last_owner":
		return "Add another owner before removing the last one."
	case "setup_required":
		return "Start owner setup at the library server first."
	case "invalid_code":
		return "Check the setup code on the server."
	case "local_only":
		return "Only the local library owner can do this."
	case "held_required":
		return "Confirm that you hold the requesting device."
	}
	switch e.status {
	case 401:
		return "The library no longer accepts this device. Pair again."
	case 403:
		return "This device does not have permission."
	case 404:
		return "The library could not find that item."
	case 409, 410, 412:
		return "The library changed. Refresh and try again."
	case 429:
		return "Too many requests. Wait and try again."
	}
	return fmt.Sprintf("The library refused the request (HTTP %d).", e.status)
}

func (c *connection) request(method, path string, body any) (*http.Response, error) {
	var data []byte
	var err error
	if body != nil {
		data, err = json.Marshal(body)
		if err != nil {
			return nil, err
		}
	}
	req, err := http.NewRequest(method, c.base+path, bytes.NewReader(data))
	if err != nil {
		return nil, badAddress
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}
	resp, err := c.client.Do(req)
	if err != nil {
		var cert *tls.CertificateVerificationError
		if errors.As(err, &cert) && len(cert.UnverifiedCertificates) > 0 {
			c.peer = fingerprint(cert.UnverifiedCertificates[0].RawSubjectPublicKeyInfo)
			return nil, untrusted
		}
		if errors.Is(err, keyChanged) {
			return nil, keyChanged
		}
		return nil, errors.New("Cannot reach the library. Your local changes are still here.")
	}
	if resp.TLS != nil {
		c.peer = fingerprint(resp.TLS.PeerCertificates[0].RawSubjectPublicKeyInfo)
	}
	if resp.StatusCode/100 != 2 {
		defer resp.Body.Close()
		var problem struct{ Error, Code string }
		_ = json.NewDecoder(io.LimitReader(resp.Body, 4096)).Decode(&problem)
		if problem.Code == "" {
			problem.Code = problem.Error
		}
		return nil, failure{resp.StatusCode, problem.Code}
	}
	return resp, nil
}

func (c *connection) call(method, path string, body, result any) (http.Header, error) {
	r, err := c.request(method, path, body)
	if err != nil {
		return nil, err
	}
	defer r.Body.Close()
	const limit = 8 << 20
	b, err := io.ReadAll(io.LimitReader(r.Body, limit+1))
	if err != nil || len(b) > limit || result != nil && json.Unmarshal(b, result) != nil {
		return nil, badReply
	}
	return r.Header, nil
}
