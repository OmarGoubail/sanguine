package main

/*
#include <stddef.h>
*/
import "C"
import (
	"errors"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unsafe"
)

// The native shell can deliver Finder open events before the first frame.
// Keep imports and all mutations on the Blood window thread.
var drops = make(chan string, 16)

//export ink_drop
func ink_drop(ptr unsafe.Pointer, n C.size_t) C.int {
	if n == 0 || n > 65536 {
		return 0
	}
	select {
	case drops <- C.GoStringN((*C.char)(ptr), C.int(n)):
		return 1
	default:
		return 0
	}
}

//export ink_drop_pipe
func ink_drop_pipe(fd C.int) {
	f := os.NewFile(uintptr(fd), "Wayland file drop")
	go func() {
		defer f.Close()
		if f.SetReadDeadline(time.Now().Add(3*time.Second)) != nil {
			return
		}
		if data, err := io.ReadAll(io.LimitReader(f, 65537)); err == nil && len(data) <= 65536 {
			select {
			case drops <- string(data):
			default:
			}
		}
	}()
}

func (a *app) drop(list string) error {
	if a.panel != "" {
		return errors.New("Close the panel before dropping books")
	}
	var failed []error
	for _, line := range strings.Split(list, "\n") {
		line = strings.TrimSuffix(line, "\r")
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		u, err := url.Parse(line)
		if err != nil || u.Scheme != "file" || u.User != nil || u.Host != "" && u.Host != "localhost" || !filepath.IsAbs(u.Path) || !strings.EqualFold(filepath.Ext(u.Path), ".epub") {
			failed = append(failed, errors.New("Drop local EPUB files only"))
			continue
		}
		if info, e := os.Stat(u.Path); e != nil || !info.Mode().IsRegular() {
			failed = append(failed, errors.New("Cannot read dropped file"))
			continue
		}
		if err = a.action("import "+u.Path, "", ""); err != nil {
			failed = append(failed, err)
		}
	}
	return errors.Join(failed...)
}
