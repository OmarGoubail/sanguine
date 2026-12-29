package syncclient

import (
	"archive/zip"
	"crypto/sha256"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"
)

type book struct {
	ID                                       int64
	UUID, Title, Digest, Edition, ProgressID string
	Authors                                  []string
	Size                                     int64
	Trashed                                  bool
}

type collection struct {
	ID, Revision int64
	Name         string
	Books        []int64
	Trashed      bool
}

func (c *connection) catalog(s *snapshot, owner bool) error {
	var books []book
	ids, seen := map[int64]bool{}, map[string]bool{}
	total := -1
	for len(books) != total {
		page := struct {
			Items         []book
			Offset, Total int
		}{Offset: -1, Total: -1}
		_, err := c.call("GET", fmt.Sprintf("/v1/books?limit=100&offset=%d", len(books)), nil, &page)
		if err != nil {
			return err
		}
		if page.Offset != len(books) || page.Total > 100000 || page.Total < page.Offset+len(page.Items) || total >= 0 && total != page.Total || page.Items == nil || len(page.Items) == 0 && page.Total != 0 {
			return badReply
		}
		total = page.Total
		for _, b := range page.Items {
			if b.ID <= 0 || ids[b.ID] || seen[b.Digest] || seen[b.ProgressID] || !digest.MatchString(b.Digest) || !uuid.MatchString(b.ProgressID) || b.Edition != "sanguine:"+b.UUID+":EPUB:"+b.Digest || b.Trashed || b.Size <= 0 {
				return badReply
			}
			ids[b.ID], seen[b.Digest], seen[b.ProgressID] = true, true, true
			b.Title = clean(b.Title)
			b.Authors = b.Authors[:min(8, len(b.Authors))]
			for i, a := range b.Authors {
				b.Authors[i] = clean(a)
			}
			books = append(books, b)
		}
	}
	var collections []collection
	if owner {
		h, err := c.call("GET", "/v1/collections", nil, &collections)
		if err != nil {
			return err
		}
		if collections == nil || h.Get("X-Sanguine-Collection-Generation") != s.Generation {
			return badReply
		}
		known := map[int64]bool{}
		for i, v := range collections {
			if v.ID <= 0 || known[v.ID] || v.Trashed || v.Revision <= 0 || v.Books == nil {
				return badReply
			}
			for _, id := range v.Books {
				if !ids[id] {
					return badReply
				}
			}
			known[v.ID] = true
			collections[i].Name = clean(v.Name)
		}
	}
	s.Books, s.Collections = books, collections
	return nil
}

func (c *connection) editCollection(s *snapshot, req map[string]string) error {
	if !strings.HasPrefix(c.base, "http://127.0.0.1:") && !strings.HasPrefix(c.base, "http://localhost:") {
		return failure{403, "local_only"}
	}
	var result collection
	path := "/v1/libraries/" + s.Generation + "/collections"
	if req["op"] == "collection" {
		_, err := c.call("POST", path, object{"name": req["value"]}, &result)
		if err != nil {
			return err
		}
		if result.ID <= 0 || result.Trashed || result.Revision <= 0 {
			return badReply
		}
		s.Collections = append(s.Collections, result)
		return nil
	}
	for i, v := range s.Collections {
		if strconv.FormatInt(v.ID, 10) != req["id"] {
			continue
		}
		for _, b := range s.Books {
			if b.Digest != req["digest"] {
				continue
			}
			add := req["op"] == "addBook"
			method := "DELETE"
			if add {
				method = "PUT"
			}
			_, err := c.call(method, fmt.Sprintf("%s/%d/books/%d", path, v.ID, b.ID), nil, &result)
			if err != nil {
				return err
			}
			if result.ID != v.ID || result.Trashed || result.Revision < v.Revision || slices.Contains(result.Books, b.ID) != add {
				return badReply
			}
			s.Collections[i] = result
			return nil
		}
	}
	return errors.New("Select a current collection and book.")
}

func epub(path string) bool {
	z, err := zip.OpenReader(path)
	if err != nil {
		return false
	}
	defer z.Close()
	read := func(name string, limit int64, out any) bool {
		f, err := z.Open(name)
		if err != nil {
			return false
		}
		defer f.Close()
		data, err := io.ReadAll(io.LimitReader(f, limit+1))
		return err == nil && int64(len(data)) <= limit && xml.Unmarshal(data, out) == nil
	}
	var container struct {
		Root []struct {
			Path string `xml:"full-path,attr"`
		} `xml:"rootfiles>rootfile"`
	}
	var pkg struct {
		XMLName xml.Name   `xml:"package"`
		Items   []struct{} `xml:"spine>itemref"`
	}
	return read("META-INF/container.xml", 1<<20, &container) && len(container.Root) > 0 && read(container.Root[0].Path, 8<<20, &pkg) && len(pkg.Items) > 0
}

func (c *connection) download(root string, b book, state object) error {
	if !digest.MatchString(b.Digest) || b.Size <= 0 || b.Size > 1<<30 {
		return errors.New("This book has an invalid size or digest.")
	}
	dir := filepath.Join(root, "books", b.Digest)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".download-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	defer f.Close()
	c.client.Timeout = 10 * time.Minute
	r, err := c.request("GET", fmt.Sprintf("/v1/books/%d/epub", b.ID), nil)
	if err != nil {
		return err
	}
	defer r.Body.Close()
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(f, h), io.LimitReader(r.Body, b.Size+1))
	if err != nil || n != b.Size || fmt.Sprintf("%x", h.Sum(nil)) != b.Digest {
		return errors.New("Download incomplete or fingerprint changed. Sync and try again.")
	}
	if err = f.Chmod(0400); err != nil {
		return err
	}
	if err = f.Sync(); err != nil {
		return err
	}
	if err = f.Close(); err != nil {
		return err
	}
	if !epub(f.Name()) {
		return errors.New("The download is not a readable EPUB.")
	}
	if err = os.Rename(f.Name(), filepath.Join(dir, "book.epub")); err != nil {
		return err
	}
	books, _ := state["books"].([]any)
	for _, item := range books {
		if rec, ok := item.(object); ok && rec["digest"] == b.Digest {
			return nil
		}
	}
	state["books"] = append(books, object{"digest": b.Digest, "title": b.Title, "author": strings.Join(b.Authors, ", "), "added": time.Now().UTC().Format(time.RFC3339), "size": b.Size, "serverID": b.ID})
	return nil
}
