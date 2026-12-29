package main

import (
	"archive/zip"
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"image"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode"
)

type object = map[string]any

type book struct {
	Digest     string  `json:"digest"`
	Title      string  `json:"title"`
	Author     string  `json:"author"`
	Size       int64   `json:"size"`
	Added      string  `json:"added"`
	Opened     string  `json:"opened,omitempty"`
	Progress   string  `json:"progress,omitempty"`
	Percentage float64 `json:"percentage,omitempty"`
	ServerID   int64   `json:"serverID,omitempty"`
}
type mark struct {
	ID      string `json:"id"`
	Start   string `json:"start"`
	End     string `json:"end"`
	Quote   string `json:"quote"`
	Spine   int    `json:"spine"`
	Color   string `json:"color"`
	Created string `json:"created"`
	Updated string `json:"updated"`
	Extra   object `json:"extra,omitempty"`
}
type typography struct {
	Size                                           int
	Family, Spacing, Margins, Align, Columns, Flow string
}
type preferences struct {
	Theme                            string
	Soft, Fine, Round, Quiet, Hidden bool
	Default                          typography
	Overrides                        map[string]typography
	View, Sort                       string
}

func defaults() preferences {
	return preferences{Theme: "Blood", Default: typography{20, "Literata", "Normal", "Normal", "Left", "Auto", "Flip"}, Overrides: map[string]typography{}, View: "Reading", Sort: "Recent"}
}

type library struct {
	Books      []book              `json:"books"`
	Highlights map[string][]mark   `json:"highlights"`
	Sync       object              `json:"sync"`
	Settings   preferences         `json:"settings"`
	Journals   map[string]*journal `json:"journals"`
	Stats      statistics          `json:"stats"`
	Version    int                 `json:"version"`
}

func (l *library) find(d string) *book {
	for i := range l.Books {
		if l.Books[i].Digest == d {
			return &l.Books[i]
		}
	}
	return nil
}
func now() string { return time.Now().UTC().Format(time.RFC3339Nano) }
func uuid() string {
	var b [16]byte
	rand.Read(b[:])
	b[6] = b[6]&15 | 64
	b[8] = b[8]&63 | 128
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[:4], b[4:6], b[6:8], b[8:10], b[10:])
}

// Last durable snapshot, shared by the UI thread and one network worker.
// A worker may checkpoint repeatedly, but can never overwrite an intervening edit.
type store struct {
	root     string
	lock     *os.File
	mu       sync.Mutex
	revision int
	data     []byte
}

func openStore(root string) (*store, error) {
	if root == "" {
		base, err := os.UserConfigDir()
		if err != nil {
			return nil, err
		}
		root = filepath.Join(base, "Sanguine Blood")
	}
	if err := os.MkdirAll(root, 0700); err != nil {
		return nil, err
	}
	info, err := os.Lstat(root)
	if err != nil || !info.IsDir() || info.Mode().Perm()&0077 != 0 {
		return nil, errors.New("Choose a private Sanguine folder (mode 700)")
	}
	f, err := os.OpenFile(filepath.Join(root, "desktop.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	if syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB) != nil {
		f.Close()
		return nil, errors.New("This library is already open")
	}
	s := &store{root: root, lock: f}
	s.data, err = os.ReadFile(filepath.Join(root, "desktop.json"))
	if os.IsNotExist(err) {
		l := library{Version: 1, Books: []book{}, Highlights: map[string][]mark{}, Sync: object{}, Settings: defaults(), Journals: map[string]*journal{}, Stats: statistics{Days: map[string]map[string]float64{}}}
		// Copy an existing Swift library only on first use. Never modify its files or import credentials.
		if data, e := os.ReadFile(filepath.Join(root, "library.json")); e == nil {
			if err = json.Unmarshal(data, &l.Books); err != nil {
				f.Close()
				return nil, err
			}
			for _, b := range l.Books {
				if !digestOK(b.Digest) {
					f.Close()
					return nil, errors.New("Invalid library digest")
				}
				var log struct {
					Reads []struct {
						read
						ReviewPrivate bool
					}
					Thoughts []struct {
						thought
						IsPrivate bool
					}
					PrivateHighlights []string
					HighlightReads    map[string]int
					Chapters          map[int]string
					Headings          map[int][]struct {
						Offset int
						Label  string
					}
				}
				if e := readOptional(filepath.Join(root, "journal", b.Digest+".json"), &log); e != nil {
					f.Close()
					return nil, e
				}
				j := &journal{Private: map[string]bool{}, Notes: map[string]string{}, HighlightReads: log.HighlightReads, Locations: map[string]string{}}
				for _, v := range log.Reads {
					r := v.read
					r.Private = v.ReviewPrivate
					if r.Status != "" {
						r.Status = strings.ToUpper(r.Status[:1]) + r.Status[1:]
					}
					j.Reads = append(j.Reads, r)
				}
				for _, v := range log.Thoughts {
					t := v.thought
					t.Private = v.IsPrivate
					t.Read = max(0, t.Read-1)
					j.Thoughts = append(j.Thoughts, t)
				}
				for _, id := range log.PrivateHighlights {
					j.Private[id] = true
				}
				l.Journals[b.Digest] = j
				var items []mark
				data, e = os.ReadFile(filepath.Join(root, "highlights", b.Digest+".json"))
				if os.IsNotExist(e) {
					continue
				}
				if e != nil || json.Unmarshal(data, &items) != nil {
					f.Close()
					return nil, errors.New("Cannot read existing highlights")
				}
				for _, h := range items {
					label := log.Chapters[h.Spine]
					if headings, ok := log.Headings[h.Spine]; ok {
						label = ""
						for _, head := range headings {
							if head.Offset <= offset(h.Start) {
								label = head.Label
							}
						}
					}
					j.Locations[h.ID] = label
				}
				l.Highlights[b.Digest] = items
			}
			stats := struct {
				Counting bool
				Days     map[string]map[string]float64
			}{true, l.Stats.Days}
			if e := readOptional(filepath.Join(root, "stats.json"), &stats); e != nil {
				f.Close()
				return nil, e
			}
			l.Stats = statistics{stats.Days, !stats.Counting}
			var settings struct {
				Type                                                    typography
				Books                                                   map[string]json.RawMessage
				Theme, LibraryView                                      string
				SoftContrast, FineRules, RoundedCorners, Quiet, Sidebar bool
			}
			settings.Sidebar = true
			settings.Type = l.Settings.Default
			if e := readOptional(filepath.Join(root, "settings.json"), &settings); e != nil {
				f.Close()
				return nil, e
			}
			p := &l.Settings
			p.Default = settings.Type
			p.Soft = settings.SoftContrast
			p.Fine = settings.FineRules
			p.Round = settings.RoundedCorners
			p.Quiet = settings.Quiet
			p.Hidden = !settings.Sidebar
			if _, ok := themes[settings.Theme]; ok {
				p.Theme = settings.Theme
			}
			switch settings.LibraryView {
			case "covers":
				p.View = "Covers"
			case "index":
				p.View = "Index"
			}
			if p.Default.Family == "sans" {
				p.Default.Family = "Fira Sans"
			} else {
				p.Default.Family = "Literata"
			}
			for d, data := range settings.Books {
				t := p.Default
				if e := json.Unmarshal(data, &t); e != nil {
					f.Close()
					return nil, e
				}
				switch t.Family {
				case "sans":
					t.Family = "Fira Sans"
				case "serif":
					t.Family = "Literata"
				}
				p.Overrides[d] = t
			}
		} else if !os.IsNotExist(e) {
			f.Close()
			return nil, e
		}
		s.data, err = json.Marshal(l)
	}
	if err != nil {
		f.Close()
		return nil, err
	}
	if _, err = decodeLibrary(s.data); err != nil {
		f.Close()
		return nil, err
	}
	return s, nil
}
func readOptional(path string, out any) error {
	data, e := os.ReadFile(path)
	if os.IsNotExist(e) {
		return nil
	}
	if e != nil {
		return e
	}
	if e = json.Unmarshal(data, out); e != nil {
		return fmt.Errorf("Cannot import %s: %w", path, e)
	}
	return nil
}
func digestOK(d string) bool { return len(d) == 64 && strings.Trim(d, "0123456789abcdef") == "" }
func decodeLibrary(data []byte) (library, error) {
	var l library
	if json.Unmarshal(data, &l) != nil || l.Version != 1 || l.Highlights == nil || l.Journals == nil || l.Settings.Overrides == nil || l.Stats.Days == nil || l.Sync == nil {
		return l, errors.New("Cannot read this library version. No changes were made")
	}
	for _, b := range l.Books {
		if !digestOK(b.Digest) {
			return l, errors.New("Invalid edition fingerprint")
		}
	}
	return l, nil
}
func (s *store) snapshot() ([]byte, int) { s.mu.Lock(); defer s.mu.Unlock(); return s.data, s.revision }
func (s *store) save(state any, rev *int) error {
	data, e := json.Marshal(state)
	if e != nil {
		return e
	}
	if _, e = decodeLibrary(data); e != nil {
		return e
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if *rev != s.revision {
		return errors.New("Reading changed. Sync again.")
	}
	f, e := os.CreateTemp(s.root, ".library-*")
	if e != nil {
		return e
	}
	defer os.Remove(f.Name())
	_, e = f.Write(data)
	if e == nil {
		e = f.Sync()
	}
	if ce := f.Close(); e == nil {
		e = ce
	}
	if e != nil {
		return e
	}
	if e = os.Rename(f.Name(), filepath.Join(s.root, "desktop.json")); e != nil {
		return e
	}
	s.data = data
	s.revision++
	*rev = s.revision
	return nil
}

func clean(s string) string {
	r := []rune(strings.Map(func(c rune) rune {
		if unicode.IsControl(c) || unicode.Is(unicode.Cf, c) {
			return -1
		}
		return c
	}, s))
	return strings.Join(strings.Fields(string(r[:min(len(r), 256)])), " ")
}
func metadata(path string, cover []byte) (string, string, error) {
	z, e := zip.OpenReader(path)
	if e != nil {
		return "", "", e
	}
	defer z.Close()
	read := func(name string, v any) error {
		f, e := z.Open(name)
		if e != nil {
			return e
		}
		defer f.Close()
		return xml.NewDecoder(io.LimitReader(f, 2<<20)).Decode(v)
	}
	var container struct {
		Files []struct {
			Path string `xml:"full-path,attr"`
		} `xml:"rootfiles>rootfile"`
	}
	if read("META-INF/container.xml", &container) != nil || len(container.Files) == 0 {
		return "", "", errors.New("Not an EPUB")
	}
	var pkg struct {
		Title  []string   `xml:"metadata>title"`
		Author []string   `xml:"metadata>creator"`
		Spine  []struct{} `xml:"spine>itemref"`
		Meta   []struct {
			Name    string `xml:"name,attr"`
			Content string `xml:"content,attr"`
		} `xml:"metadata>meta"`
		Items []struct {
			ID    string `xml:"id,attr"`
			Href  string `xml:"href,attr"`
			Props string `xml:"properties,attr"`
		} `xml:"manifest>item"`
	}
	if read(container.Files[0].Path, &pkg) != nil || len(pkg.Spine) == 0 {
		return "", "", errors.New("Cannot read EPUB metadata")
	}
	if cover != nil {
		id := ""
		for _, v := range pkg.Meta {
			if v.Name == "cover" {
				id = v.Content
			}
		}
		for _, v := range pkg.Items {
			if !(id != "" && id == v.ID) && !strings.Contains(" "+v.Props+" ", " cover-image ") {
				continue
			}
			name, e := url.PathUnescape(v.Href)
			if e != nil {
				continue
			}
			f, e := z.Open(filepath.Join(filepath.Dir(container.Files[0].Path), name))
			if e != nil {
				continue
			}
			data, e := io.ReadAll(io.LimitReader(f, 8<<20))
			f.Close()
			if e != nil {
				continue
			}
			cfg, _, e := image.DecodeConfig(bytes.NewReader(data))
			if e != nil || cfg.Width < 1 || cfg.Height < 1 || cfg.Width > 16000000/cfg.Height {
				continue
			}
			img, _, e := image.Decode(bytes.NewReader(data))
			if e != nil {
				continue
			}
			for y := range 408 {
				for x := range 290 {
					r, g, b, a := img.At(x*cfg.Width/290, y*cfg.Height/408).RGBA()
					i := (y*290 + x) * 4
					cover[i], cover[i+1], cover[i+2], cover[i+3] = byte(r>>8), byte(g>>8), byte(b>>8), byte(a>>8)
				}
			}
			return "", "", nil
		}
		return "", "", errors.New("No cover image")
	}
	return clean(strings.Join(pkg.Title, " · ")), clean(strings.Join(pkg.Author, ", ")), nil
}
func (s *store) path(d string) string { return filepath.Join(s.root, "books", d, "book.epub") }
func (s *store) verify(d string) error {
	if !digestOK(d) {
		return errors.New("Invalid book fingerprint")
	}
	f, e := os.Open(s.path(d))
	if e != nil {
		return e
	}
	defer f.Close()
	h := sha256.New()
	if _, e = io.Copy(h, f); e != nil {
		return e
	}
	if fmt.Sprintf("%x", h.Sum(nil)) != d {
		return errors.New("The stored copy changed. Import the book again")
	}
	return nil
}
func (s *store) admit(l *library, path string) (string, error) {
	f, e := os.Open(path)
	if e != nil {
		return "", e
	}
	defer f.Close()
	info, e := f.Stat()
	if e != nil || !info.Mode().IsRegular() || info.Size() > 1<<30 {
		return "", errors.New("Choose an EPUB up to 1 GiB")
	}
	out, e := os.CreateTemp(s.root, ".incoming-*")
	if e != nil {
		return "", e
	}
	defer os.Remove(out.Name())
	h := sha256.New()
	n, e := io.Copy(io.MultiWriter(h, out), io.LimitReader(f, 1<<30+1))
	if e == nil {
		e = out.Sync()
	}
	if ce := out.Close(); e == nil {
		e = ce
	}
	if e != nil {
		return "", e
	}
	if n != info.Size() {
		return "", errors.New("The book changed during import")
	}
	d := fmt.Sprintf("%x", h.Sum(nil))
	title, author, e := metadata(out.Name(), nil)
	if e != nil {
		return "", e
	}
	dest := s.path(d)
	if e = os.MkdirAll(filepath.Dir(dest), 0700); e != nil {
		return "", e
	}
	if s.verify(d) != nil {
		if e = os.Chmod(out.Name(), 0444); e != nil {
			return "", e
		}
		if e = os.Rename(out.Name(), dest); e != nil {
			return "", e
		}
	}
	if title == "" {
		title = clean(strings.TrimSuffix(filepath.Base(path), filepath.Ext(path)))
	}
	if l.find(d) == nil {
		l.Books = append(l.Books, book{Digest: d, Title: title, Author: author, Size: n, Added: now()})
	}
	return d, nil
}
