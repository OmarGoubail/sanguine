package main

import (
	"errors"
	"fmt"
	"maps"
	"os"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

func (a *app) credit(op string, end time.Time) {
	if a.r == nil {
		return
	}
	elapsed := end.Sub(a.last)
	a.last = end
	if a.panel != "" || a.l.Stats.Paused || elapsed <= 0 || elapsed > 120*time.Second {
		return
	}
	switch op {
	case "pointer", "next", "back", "wheel", "view", "library", "close", "panel", "appearance":
	default:
		return
	}
	for at := end.Add(-elapsed); at.Before(end); {
		day := at.Format(time.DateOnly)
		midnight := time.Date(at.Year(), at.Month(), at.Day()+1, 0, 0, 0, 0, at.Location())
		if midnight.After(end) {
			midnight = end
		}
		if a.l.Stats.Days[day] == nil {
			a.l.Stats.Days[day] = map[string]float64{}
		}
		a.l.Stats.Days[day][a.r.digest] += midnight.Sub(at).Seconds()
		at = midnight
	}
}

func (a *app) statistics(m object) rows {
	s := a.l.Stats
	label := "Pause counting"
	if s.Paused {
		label = "Resume counting"
	}
	m["controls"] = rows{{"", label, "pause", "Clear history…", "panel Clear history"}}
	byBook := map[string]float64{}
	total, week := 0., 0.
	days := slices.Sorted(maps.Keys(s.Days))
	slices.Reverse(days)
	start := time.Now().AddDate(0, 0, -6)
	values := map[string]float64{}
	peak := 0.
	history := rows{}
	for _, day := range days {
		sum := 0.
		for d, n := range s.Days[day] {
			sum += n
			byBook[d] += n
		}
		total += sum
		if day >= start.Format(time.DateOnly) && day <= today() {
			week += sum
			values[day] = sum
			peak = max(peak, sum)
		}
		history = append(history, []string{day, "", duration(sum)})
	}
	bars := rows{}
	for i := range 7 {
		day := start.AddDate(0, 0, i)
		n := values[day.Format(time.DateOnly)]
		height := 2.
		if n > 0 {
			height = max(6, 96*n/peak)
		}
		bars = append(bars, []string{day.Format("Mon"), duration(n), fmt.Sprintf("%.1f", height)})
	}
	m["week"] = bars
	m["summary"] = duration(week) + " in the last 7 days"
	unit := "days"
	if len(days) == 1 {
		unit = "day"
	}
	out := rows{{fmt.Sprintf("%s total  ·  %d active %s", duration(total), len(days), unit), "", "Estimated from reading activity. Gaps over two minutes do not count."}}
	for _, b := range a.l.Books {
		if n := byBook[b.Digest]; n > 0 {
			out = append(out, []string{b.Title, "open " + b.Digest, duration(n)})
		}
	}
	return append(out, history...)
}
func duration(n float64) string {
	if n > 0 && n < 1 {
		return "<1s"
	}
	if n >= 3600 {
		return fmt.Sprintf("%dh %dm", int(n)/3600, int(n)/60%60)
	}
	return (time.Duration(n) * time.Second).String()
}

func (a *app) journalAction(op, arg, value, extra string, i int) error {
	switch op {
	case "pause":
		a.l.Stats.Paused = !a.l.Stats.Paused
		return a.save()
	case "clearStats":
		a.l.Stats.Days = map[string]map[string]float64{}
		a.panel = ""
		return a.save()
	case "privacy":
		a.private = !a.private
		return nil
	case "journal":
		if a.l.find(arg) == nil {
			return errors.New("Choose a book")
		}
		a.chosen = arg
		a.panel = "Reading log"
		a.readIndex = len(a.ensureJournal(arg).Reads) - 1
		return nil
	}
	if a.l.find(a.chosen) == nil {
		return errors.New("Choose a book first")
	}
	j := a.ensureJournal(a.chosen)
	if a.readIndex < 0 || a.readIndex >= len(j.Reads) {
		return errors.New("Select a read again")
	}
	r := &j.Reads[a.readIndex]
	switch op {
	case "read":
		if arg == "new" {
			a.readIndex = len(j.Reads)
			j.Reads = append(j.Reads, read{Status: "Reading", Started: today()})
		} else if i >= 0 && i < len(j.Reads) {
			a.readIndex = i
			return nil
		}
	case "status":
		r.Status = arg
		r.Ended = today()
		if arg == "Reading" {
			r.Ended = ""
		}
	case "rate":
		if i >= 0 && i <= 5 {
			r.Rating = i
		}
	case "edit":
		a.panel = arg
		a.private = false
		a.input = ""
		a.extra = ""
		switch arg {
		case "Export":
			a.exportBooks = map[string]bool{a.chosen: true}
			a.plainPreview = false
		case "Review":
			a.input = r.Review
			a.private = r.Private
		case "Impressions":
			a.input = r.Liked
			a.extra = r.Disliked
		case "Dates":
			a.input = r.Started
			a.extra = r.Ended
		}
		return nil
	case "dates":
		for _, v := range []string{value, extra} {
			if _, err := time.Parse(time.DateOnly, v); err != nil && v != "" {
				return errors.New("Use YYYY-MM-DD")
			}
		}
		if extra != "" && (extra < value || r.Status == "Reading") {
			return errors.New("Check status and end date")
		}
		r.Started = value
		r.Ended = extra
	case "saveReview":
		r.Review = value
		r.Private = a.private
	case "details":
		r.Liked = value
		r.Disliked = extra
	case "thought":
		if i >= 0 && i < len(j.Thoughts) {
			v := j.Thoughts[i]
			a.thoughtIndex = i
			a.panel = "Thought"
			a.input = v.Text
			a.extra = v.Chapter
			a.private = v.Private
		}
		return nil
	case "write":
		if strings.TrimSpace(value) == "" {
			return errors.New("Write a thought first")
		}
		if a.thoughtIndex >= 0 && a.thoughtIndex < len(j.Thoughts) {
			v := &j.Thoughts[a.thoughtIndex]
			v.Text = value
			v.Chapter = extra
			v.Private = a.private
		} else {
			v := thought{Read: a.readIndex, Text: value, Chapter: extra, Date: today(), Private: a.private}
			if a.r != nil {
				v.Position = a.r.pages[0].Progress
			}
			j.Thoughts = append(j.Thoughts, v)
		}
	case "place":
		if err := a.open(a.chosen, false); err != nil {
			return err
		}
		return a.move("open", object{"progress": arg})
	case "note":
		a.markID = arg
		a.panel = "Highlight note"
		a.input = j.Notes[arg]
		a.private = j.Private[arg]
		return nil
	case "annotate":
		j.Notes[a.markID] = value
		j.Private[a.markID] = a.private
	case "exportBook":
		a.exportBooks[arg] = !a.exportBooks[arg]
		return nil
	case "export":
		a.plainPreview = arg == "text"
		body := a.selectedExport()
		if body == "" {
			return errors.New("Select at least one book")
		}
		if value == "" {
			a.clipboard = body
			a.notice = "Copied journal"
		} else {
			f, e := os.OpenFile(value, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
			if e != nil {
				return e
			}
			_, e = f.WriteString(body)
			if e == nil {
				e = f.Sync()
			}
			if ce := f.Close(); e == nil {
				e = ce
			}
			if e != nil {
				return e
			}
			a.notice = "Exported journal"
		}
		return nil
	}
	if err := a.save(); err != nil {
		return err
	}
	a.panel = "Reading log"
	if a.r != nil {
		a.panel = ""
		a.notice = "Saved to Journal"
	}
	return nil
}

func (a *app) selectedExport() string {
	var books []string
	for _, b := range a.l.Books {
		if a.exportBooks[b.Digest] {
			books = append(books, b.Digest)
		}
	}
	if len(books) == 0 {
		return ""
	}
	var sections []string
	date := journalDay(today())
	if len(books) > 1 {
		header := "# Reading journal"
		if a.plainPreview {
			header = "READING JOURNAL\n###############"
		}
		sections = append(sections, fmt.Sprintf("%s\n\n%d books, exported from Sanguine on %s.\n", header, len(books), date))
	}
	for _, d := range books {
		sections = append(sections, a.export(d, !a.plainPreview, a.private, len(books) > 1))
	}
	if len(books) == 1 {
		footer := "Exported from Sanguine on " + date + "."
		if !a.plainPreview {
			footer = "*" + footer + "*"
		}
		sections = append(sections, footer+"\n")
	}
	return strings.Join(sections, "\n")
}

func journalDay(date string) string {
	if t, e := time.Parse(time.RFC3339, date); e == nil {
		return t.Local().Format("2 Jan 2006")
	}
	if t, e := time.Parse(time.DateOnly, date); e == nil {
		return t.Format("2 Jan 2006")
	}
	return date
}

var inlineMarkdown = strings.NewReplacer(`\`, `\\`, "`", "\\`", "*", `\*`, "_", `\_`, "[", `\[`, "]", `\]`, "<", `\<`)
var leadingMarkdown = regexp.MustCompile(`(?m)^([ \t]*)([#>+=|-])|^([ \t]*[0-9]+)([.)])`)
var extraLines = regexp.MustCompile(`\n{3,}`)

// Swift numbers reads from one. A date outside all reads stays unassigned.
func (j *journal) readOf(h mark) int {
	if n := j.HighlightReads[h.ID]; n > 0 && n <= len(j.Reads) {
		return n
	}
	created, err := time.Parse(time.RFC3339, h.Created)
	if err != nil {
		return 0
	}
	day := created.Local().Format(time.DateOnly)
	for i := len(j.Reads) - 1; i >= 0; i-- {
		r := j.Reads[i]
		if r.Started != "" && r.Started <= day && (r.Status == "Reading" || r.Status == "Paused" || r.Ended == "" || day <= r.Ended) {
			return i + 1
		}
	}
	return 0
}

func (a *app) export(digest string, markdown, private, batch bool) string {
	j := a.l.Journals[digest]
	if j == nil {
		j = &journal{}
	}
	b := a.l.find(digest)
	var out strings.Builder
	text := func(s string) string {
		s = strings.TrimSpace(strings.ReplaceAll(strings.ReplaceAll(s, "\r\n", "\n"), "\r", "\n"))
		if !markdown {
			return s
		}
		return leadingMarkdown.ReplaceAllString(inlineMarkdown.Replace(s), `$1$3\$2$4`)
	}
	head := func(level int, label string) {
		if markdown {
			if batch {
				level++
			}
			fmt.Fprintf(&out, "%s %s\n\n", strings.Repeat("#", level), label)
		} else if level > 3 {
			fmt.Fprint(&out, label, ":\n\n")
		} else {
			if level < 3 {
				label = strings.ToUpper(label)
			}
			fmt.Fprintln(&out, label)
			fmt.Fprintln(&out, strings.Repeat([]string{"", "=", "-", "."}[level], min(60, len([]rune(label)))))
			if level != 1 {
				fmt.Fprintln(&out)
			}
		}
	}
	fact := func(label, value string) {
		if value == "" {
			return
		}
		if markdown {
			fmt.Fprintf(&out, "- **%s:** %s\n", label, value)
		} else {
			fmt.Fprintf(&out, "%s: %s\n", label, value)
		}
	}
	head(1, text(b.Title))
	if author := text(b.Author); author != "" {
		fmt.Fprintln(&out, "by", author)
	}
	fmt.Fprintln(&out)
	marks := make(map[int][]mark)
	for _, h := range a.l.Highlights[digest] {
		if private || !j.Private[h.ID] {
			n := j.readOf(h)
			marks[n] = append(marks[n], h)
		}
	}
	writeMarks := func(n, level int) {
		if len(marks[n]) == 0 {
			return
		}
		if n == 0 {
			head(level, "Other highlights and notes")
		} else {
			head(level, "Highlights and notes")
		}
		for _, h := range marks[n] {
			location := j.Locations[h.ID]
			if location == "" {
				location = fmt.Sprintf("Section %d", h.Spine+1)
			}
			note := text(j.Notes[h.ID])
			if markdown {
				fmt.Fprintf(&out, "> %s\n\n%s · %s\n\n", strings.ReplaceAll(text(h.Quote), "\n", "\n> "), text(location), journalDay(h.Created))
				if note != "" {
					fmt.Fprint(&out, "**Note:** ", note, "\n\n")
				}
			} else {
				fmt.Fprintf(&out, "%s (%s)\n    %s\n", location, journalDay(h.Created), strings.ReplaceAll(text(h.Quote), "\n", "\n    "))
				if note != "" {
					fmt.Fprintln(&out, "    Note:", strings.ReplaceAll(note, "\n", "\n          "))
				}
				fmt.Fprintln(&out)
			}
		}
	}
	for i := len(j.Reads) - 1; i >= 0; i-- {
		r := j.Reads[i]
		level := 2
		if i < len(j.Reads)-1 {
			if i == len(j.Reads)-2 {
				head(2, "Previous reads")
			}
			span := r.Status
			if r.Started != "" {
				span = "from " + journalDay(r.Started)
			}
			if r.Started != "" && r.Ended != "" {
				span = journalDay(r.Started) + " to " + journalDay(r.Ended)
			}
			head(3, fmt.Sprintf("Read %d: %s", i+1, span))
			level = 4
		}
		fact("Status", r.Status)
		if n := i + 1; level == 2 && n > 1 {
			suffix := "th"
			if n%100 < 11 || n%100 > 13 {
				if n%10 <= 3 {
					suffix = []string{"th", "st", "nd", "rd"}[n%10]
				}
			}
			fact("Read", fmt.Sprintf("%d%s time", n, suffix))
		}
		fact("Started", journalDay(r.Started))
		if r.Status != "Reading" {
			fact(r.Status, journalDay(r.Ended))
		}
		if private || !r.Private {
			if r.Rating > 0 {
				fact("Rating", fmt.Sprintf("%d of 5", r.Rating))
			}
			fact("Liked", text(r.Liked))
			fact("Disliked", text(r.Disliked))
		}
		fmt.Fprintln(&out)
		if (private || !r.Private) && text(r.Review) != "" {
			head(level, "Review")
			fmt.Fprint(&out, text(r.Review), "\n\n")
		}
		first := true
		for _, v := range j.Thoughts {
			if v.Read == i && (private || !v.Private) {
				if first {
					head(level, "Chapter thoughts")
					first = false
				}
				if markdown {
					if v.Chapter != "" {
						head(level+1, text(v.Chapter))
					}
					if v.Date != "" {
						fmt.Fprintf(&out, "*%s*\n\n", journalDay(v.Date))
					}
					fmt.Fprint(&out, text(v.Text), "\n\n")
				} else {
					fmt.Fprintf(&out, "%s (%s)\n    %s\n\n", text(v.Chapter), journalDay(v.Date), strings.ReplaceAll(text(v.Text), "\n", "\n    "))
				}
			}
		}
		writeMarks(i+1, level)
	}
	writeMarks(0, 2)
	return strings.TrimSpace(extraLines.ReplaceAllString(out.String(), "\n\n")) + "\n"
}

func (a *app) journalView(m object) rows {
	privacy := "Mark private"
	if a.private {
		privacy = "Private · undo"
	}
	switch a.panel {
	case "Clear history":
		return rows{{"Clear all reading time on this device", "clearStats", "This cannot be undone."}, {"Cancel", "escape", ""}}
	case "Export":
		m["hint"] = "New file path, or leave blank to copy"
		label := "Private entries: excluded"
		if a.private {
			label = "Private entries: included"
		}
		out := rows{{label, "privacy", "Toggle privacy for this export"}, {"Markdown", "export md", ""}, {"plain text", "export text", ""}}
		for _, b := range a.l.Books {
			state := "Add to export"
			if a.exportBooks[b.Digest] {
				state = "Selected"
			}
			out = append(out, []string{b.Title, "exportBook " + b.Digest, state})
		}
		return out
	case "Dates":
		m["hint"] = "Started · YYYY-MM-DD"
		m["hint2"] = "Ended · YYYY-MM-DD"
		return rows{{"Save dates", "dates", ""}}
	case "Impressions":
		m["hint"] = "Liked"
		m["hint2"] = "Disliked"
		return rows{{"Save impressions", "details", "Uses the review privacy setting"}}
	case "Thought", "Review", "Highlight note":
		m["hint"] = a.panel
		if a.panel == "Thought" {
			m["hint2"] = "Chapter"
		}
		cmd := map[string]string{"Thought": "write", "Review": "saveReview", "Highlight note": "annotate"}[a.panel]
		m["submit"] = cmd
		return rows{{"Save", cmd, ""}, {privacy, "privacy", "Private entries stay out of exports by default."}}
	case "Reading log":
		j := a.l.Journals[a.chosen]
		if j == nil || a.readIndex >= len(j.Reads) {
			return rows{{"Reopen the journal", "escape", ""}}
		}
		r := j.Reads[a.readIndex]
		m["controls"] = rows{{r.Status, "Reading", "status Reading", "Paused", "status Paused", "Finished", "status Finished", "Stopped", "status Stopped"}, {strconv.Itoa(r.Rating), "0", "rate 0", "1", "rate 1", "2", "rate 2", "3", "rate 3", "4", "rate 4", "5", "rate 5"}}
		out := rows{{fmt.Sprintf("Read %d · %s", a.readIndex+1, r.Status), "edit Dates", r.Started + "  " + r.Ended}, {"Review", "edit Review", r.Review}, {"Liked and disliked", "edit Impressions", r.Liked + "  " + r.Disliked}, {"Add a thought", "panel Thought", ""}, {"Export books…", "edit Export", ""}}
		for i, v := range j.Thoughts {
			if v.Read == a.readIndex {
				out = append(out, []string{v.Text, fmt.Sprintf("thought %d", i), v.Date + " · " + v.Chapter})
				if v.Position != "" {
					out = append(out, []string{"Read here", "place " + v.Position, ""})
				}
			}
		}
		for _, h := range a.l.Highlights[a.chosen] {
			if n := j.readOf(h); n != 0 && n != a.readIndex+1 {
				continue
			}
			out = append(out, []string{h.Quote, "note " + h.ID, "Edit note · " + j.Notes[h.ID]}, []string{"Read here", "place " + h.Start, ""})
		}
		for i, v := range j.Reads {
			out = append(out, []string{fmt.Sprintf("Read %d · %s", i+1, v.Status), fmt.Sprintf("read %d", i), v.Started})
		}
		return append(out, []string{"Start a new read", "read new", "Keeps previous entries"})
	}
	out := rows{}
	for _, b := range a.l.Books {
		detail := b.Author
		if j := a.l.Journals[b.Digest]; j != nil && len(j.Reads) > 0 {
			r := j.Reads[len(j.Reads)-1]
			detail = fmt.Sprintf("%s · %s · %d thoughts · %d highlights", r.Status, r.Started, len(j.Thoughts), len(a.l.Highlights[b.Digest]))
			if r.Review != "" {
				detail += " · " + r.Review
			}
		}
		out = append(out, []string{b.Title, "journal " + b.Digest, detail})
	}
	return out
}
